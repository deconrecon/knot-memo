import Foundation

public struct SavedMemoryResult: Equatable, Sendable {
    public let note: MemoryNote
    public let fileURL: URL
    /// Relative path under the memory root directory (e.g. `工作/标题.md`).
    public let relativePath: String

    public init(note: MemoryNote, fileURL: URL, relativePath: String) {
        self.note = note
        self.fileURL = fileURL
        self.relativePath = relativePath
    }
}

/// Result of an atomic save-and-reindex operation.
/// When the Markdown file was saved successfully but rebuilding `INDEX.md`/`AGENTS.md` failed,
/// `saved` is populated and `indexError` carries the index failure instead of failing the save.
public struct SaveAndReindexResult: Sendable {
    public let saved: SavedMemoryResult
    public let indexError: Error?

    public var didRebuildIndex: Bool {
        indexError == nil
    }

    public init(saved: SavedMemoryResult, indexError: Error? = nil) {
        self.saved = saved
        self.indexError = indexError
    }
}

public struct StoredMemoryEntry: Equatable, Sendable {
    public let relativePath: String
    public let categoryFolder: String
    public let note: MemoryNote
    public let frontMatterText: String

    public init(
        relativePath: String,
        categoryFolder: String,
        note: MemoryNote,
        frontMatterText: String = ""
    ) {
        self.relativePath = relativePath
        self.categoryFolder = categoryFolder
        self.note = note
        self.frontMatterText = frontMatterText
    }
}

/// Result of moving one memory to the Trash (see `MemoryStore.trashMemoryAndRebuildIndex`).
public struct TrashMemoryResult: Sendable {
    public let relativePath: String
    /// Attachments under `assets/` that only this memory used and that were moved to the Trash too.
    public let trashedAttachmentPaths: [String]
    /// Set when the memory was trashed but rebuilding `INDEX.md` failed.
    public let indexError: Error?

    public var didRebuildIndex: Bool { indexError == nil }
}

public enum MemoryTrashError: Error, LocalizedError, Equatable, Sendable {
    /// The path is not a memory file inside a category folder of the root.
    case invalidPath(String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let path): return "Not a memory file: \(path)"
        case .notFound(let path): return "Memory file not found: \(path)"
        }
    }
}

/// Result of updating an existing memory file in place and rebuilding `INDEX.md`.
public struct UpdateMemoryResult: Sendable {
    public let note: MemoryNote
    public let fileURL: URL
    public let relativePath: String
    public let entry: StoredMemoryEntry
    /// Set when the memory was updated on disk but rebuilding `INDEX.md` failed.
    public let indexError: Error?

    public var didRebuildIndex: Bool { indexError == nil }

    public init(
        note: MemoryNote,
        fileURL: URL,
        relativePath: String,
        entry: StoredMemoryEntry? = nil,
        indexError: Error? = nil
    ) {
        self.note = note
        self.fileURL = fileURL
        self.relativePath = relativePath
        if let entry {
            self.entry = entry
        } else {
            let folder = relativePath.split(separator: "/").first.map(String.init) ?? ""
            var normalized = note
            if !folder.isEmpty {
                normalized.category = folder
            }
            if normalized.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                normalized.title = fileURL.deletingPathExtension().lastPathComponent
            }
            self.entry = StoredMemoryEntry(
                relativePath: relativePath,
                categoryFolder: folder,
                note: normalized
            )
        }
        self.indexError = indexError
    }
}

public enum MemoryUpdateError: Error, LocalizedError, Equatable, Sendable {
    case changedOnDisk
    case staleRevision(current: String)
    case historyNotSaved(String)
    case invalidRequest(String)

    public var errorDescription: String? {
        switch self {
        case .changedOnDisk:
            return "Memory file was modified on disk"
        case .staleRevision(let current):
            return "The memory changed since it was read (current revision: \(current)). Read it again and redo the change. Nothing was changed."
        case .historyNotSaved(let reason):
            var cause = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            while cause.hasSuffix(".") || cause.hasSuffix("。") {
                cause.removeLast()
            }
            return "The previous version could not be kept in .knot/history: \(cause). Check that the folder is writable, then retry. Nothing was changed."
        case .invalidRequest(let explanation):
            return "\(explanation) Nothing was changed."
        }
    }
}

/// An AI's change to an existing memory. Only the fields that are given are changed.
public struct MemoryAgentUpdate: Sendable {
    public var relativePath: String
    public var edits: [MemoryTextEdit]
    public var append: String?
    public var content: String?
    public var title: String?
    public var tags: [String]?
    public var summary: String?
    public var importance: MemoryImportance?
    public var expectedRevision: String?
    public var actor: String

    public init(
        relativePath: String,
        edits: [MemoryTextEdit] = [],
        append: String? = nil,
        content: String? = nil,
        title: String? = nil,
        tags: [String]? = nil,
        summary: String? = nil,
        importance: MemoryImportance? = nil,
        expectedRevision: String? = nil,
        actor: String
    ) {
        self.relativePath = relativePath
        self.edits = edits
        self.append = append
        self.content = content
        self.title = title
        self.tags = tags
        self.summary = summary
        self.importance = importance
        self.expectedRevision = expectedRevision
        self.actor = actor
    }
}

public struct MemoryAgentUpdateResult: Sendable {
    public enum Field: String, Sendable { case title, body, tags, summary, importance }
    public let relativePath: String
    public let revision: String
    /// Empty when the memory already had this content and nothing was written.
    public let changedFields: [Field]
    public let keptPreviousVersion: Bool
    public let note: MemoryNote
    public let indexError: Error?
}

/// What `saveAndRebuildIndex` does when the category already has a memory with the same title.
public enum ExistingTitlePolicy: Sendable { case addSuffix, refuse }

public enum MemorySaveError: Error, LocalizedError, Equatable, Sendable {
    case titleExists(relativePath: String, title: String)

    public var errorDescription: String? {
        switch self {
        case .titleExists(let relativePath, let title):
            return "A memory titled \"\(title)\" already exists at \(relativePath). Update that memory, or use a more specific title. Nothing was saved."
        }
    }
}

/// Manages saving, naming, deduplicating, attachment import, and reading Markdown memories.
public final class MemoryStore: @unchecked Sendable {
    public let rootDirectory: URL
    let fileManager: FileManager
    let now: @Sendable () -> Date
    public let timeZone: TimeZone
    private let randomHex: @Sendable () -> String

    public init(
        rootDirectory: URL,
        fileManager: FileManager = .default,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current,
        randomHex: @escaping @Sendable () -> String = MemoryStore.defaultRandomHex
    ) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
        self.now = now
        self.timeZone = timeZone
        self.randomHex = randomHex
    }

    /// Returns `true` when `rootDirectory` exists on disk and is a directory.
    public var libraryExists: Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: rootDirectory.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// Rebuilds INDEX.md and AGENTS.md while holding the library lock. Returns the number of memories.
    public func rebuildIndex(taxonomy: Taxonomy, language: ResolvedLanguage = .zhHans) throws -> Int {
        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
        return try lock.withLock {
            let entries = try loadAllMemories()
            let builder = IndexBuilder(
                rootDirectory: rootDirectory,
                fileManager: fileManager,
                timeZone: timeZone
            )
            try builder.rebuildAll(entries: entries, taxonomy: taxonomy, language: language)
            return entries.count
        }
    }

    public static func defaultRandomHex() -> String {
        let value = UInt16.random(in: 0...UInt16.max)
        return String(format: "%04x", value)
    }

    /// Generates an ID like `knot-20261215-142301-7f3a`.
    public func generateID(date: Date? = nil) -> String {
        let timestamp = date ?? now()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: timestamp)
        let suffix = randomHex().lowercased()
        return "knot-\(stamp)-\(suffix)"
    }

    /// Strips forbidden path characters (`/\:*?"<>|` and newlines), removes leading dots/whitespace
    /// so files are never hidden, and truncates to `maxLength` characters. Falls back to `fallback`
    /// (default `"untitled"`) when the cleaned result is empty.
    public static func sanitizeTitleForFilename(
        _ title: String,
        maxLength: Int = 40,
        fallback: String = "untitled"
    ) -> String {
        let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\n", "\r", "\0"]
        var filtered = ""
        filtered.reserveCapacity(title.count)
        for ch in title {
            if ch == "\n" || ch == "\r" || ch == "\t" {
                continue
            }
            if forbidden.contains(ch) {
                continue
            }
            filtered.append(ch)
        }

        // Collapse multiple spaces into a single space.
        let parts = filtered.split(whereSeparator: { $0 == " " })
        var cleaned = parts.joined(separator: " ")

        // Strip leading/trailing spaces and leading dots so we never create hidden files.
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if cleaned.count > maxLength {
            cleaned = String(cleaned.prefix(maxLength))
        }

        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".-")))
        if cleaned.isEmpty {
            var cleanedFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
            while cleanedFallback.hasPrefix(".") {
                cleanedFallback.removeFirst()
                cleanedFallback = cleanedFallback.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            cleanedFallback = cleanedFallback.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".-")))
            return cleanedFallback.isEmpty ? "untitled" : cleanedFallback
        }
        return cleaned
    }

    /// Resolves a collision-free file URL: `标题.md`, appending ` (2)`, ` (3)`, ... on conflict.
    public func resolveUniqueFileURL(
        in categoryDirectory: URL,
        sanitizedTitle: String
    ) -> URL {
        let primary = categoryDirectory.appendingPathComponent("\(sanitizedTitle).md", isDirectory: false)
        if !fileManager.fileExists(atPath: primary.path) {
            return primary
        }

        var counter = 2
        while true {
            let candidate = categoryDirectory.appendingPathComponent("\(sanitizedTitle) (\(counter)).md", isDirectory: false)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }

    /// Copies an attachment into `<root>/assets/YYYY-MM/` with collision-safe naming.
    /// Stages data into a temporary file outside the library lock, then picks a unique filename
    /// and moves it into place while holding the lock.
    public func importAttachment(from sourceURL: URL, date: Date? = nil) throws -> AttachmentRef {
        let timestamp = date ?? now()
        let monthFolder = Self.monthFolderString(for: timestamp, timeZone: timeZone)

        let assetsDir = rootDirectory
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(monthFolder, isDirectory: true)
        try fileManager.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        let originalName = sourceURL.lastPathComponent
        let ext = sourceURL.pathExtension
        let stemRaw = ext.isEmpty
            ? originalName
            : String(originalName.dropLast(ext.count + 1))
        let safeStem = Self.sanitizeTitleForFilename(stemRaw, maxLength: 60)
        let safeExt = Self.sanitizeExtension(ext)

        let tempURL = assetsDir.appendingPathComponent(".knot-tmp-\(UUID().uuidString)", isDirectory: false)
        do {
            try fileManager.copyItem(at: sourceURL, to: tempURL)
            let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
            let targetURL: URL = try lock.withLock {
                var candidate = makeAttachmentURL(in: assetsDir, stem: safeStem, ext: safeExt, suffix: nil)
                var counter = 2
                while fileManager.fileExists(atPath: candidate.path) {
                    candidate = makeAttachmentURL(in: assetsDir, stem: safeStem, ext: safeExt, suffix: counter)
                    counter += 1
                }
                try fileManager.moveItem(at: tempURL, to: candidate)
                return candidate
            }
            let relPath = "assets/\(monthFolder)/\(targetURL.lastPathComponent)"
            return AttachmentRef(relativePath: relPath, originalFilename: originalName)
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }
    }

    /// Writes raw attachment data (e.g. a pasted image) into `<root>/assets/YYYY-MM/`
    /// named `pasted-YYYYMMDD-HHmmss.<ext>`, appending `-2`, `-3`, ... on collision.
    /// Writes to a temporary file outside the lock, then moves to a unique name inside the lock.
    public func importAttachment(
        data: Data,
        fileExtension: String,
        date: Date? = nil
    ) throws -> AttachmentRef {
        let timestamp = date ?? now()
        let monthFolder = Self.monthFolderString(for: timestamp, timeZone: timeZone)

        let stampFormatter = DateFormatter()
        stampFormatter.locale = Locale(identifier: "en_US_POSIX")
        stampFormatter.timeZone = timeZone
        stampFormatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = stampFormatter.string(from: timestamp)

        let assetsDir = rootDirectory
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(monthFolder, isDirectory: true)
        try fileManager.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        let stem = "pasted-\(stamp)"
        let safeExt = Self.sanitizeExtension(fileExtension)

        let tempURL = assetsDir.appendingPathComponent(".knot-tmp-\(UUID().uuidString)", isDirectory: false)
        do {
            try data.write(to: tempURL, options: [])
            let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
            let targetURL: URL = try lock.withLock {
                var candidate = makeAttachmentURL(in: assetsDir, stem: stem, ext: safeExt, suffix: nil)
                var counter = 2
                while fileManager.fileExists(atPath: candidate.path) {
                    candidate = makeAttachmentURL(in: assetsDir, stem: stem, ext: safeExt, suffix: counter)
                    counter += 1
                }
                try fileManager.moveItem(at: tempURL, to: candidate)
                return candidate
            }
            let filename = targetURL.lastPathComponent
            let relPath = "assets/\(monthFolder)/\(filename)"
            return AttachmentRef(relativePath: relPath, originalFilename: filename)
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }
    }

    /// Deletes attachment files under `<root>/assets/` that are not referenced by any saved Markdown memory.
    @discardableResult
    public func deleteUnreferencedAttachments(_ attachments: [AttachmentRef]) throws -> [AttachmentRef] {
        guard !attachments.isEmpty, fileManager.fileExists(atPath: rootDirectory.path) else {
            return []
        }

        // Deduplicate by relativePath and keep only safe paths inside `assets/`.
        var seenPaths: Set<String> = []
        var safeCandidates: [AttachmentRef] = []
        for ref in attachments {
            let rel = ref.relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rel.isEmpty,
                  rel.hasPrefix("assets/"),
                  !rel.contains(".."),
                  !rel.hasPrefix("/"),
                  !seenPaths.contains(rel) else {
                continue
            }
            seenPaths.insert(rel)
            safeCandidates.append(ref)
        }
        guard !safeCandidates.isEmpty else { return [] }

        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
        return try lock.withLock {
            let scan = collectReferencingMarkdown()
            let referenceIndex = AttachmentReferenceIndex(
                contents: scan.contents,
                hadUnreadable: scan.hadUnreadable
            )
            let canonicalRoot = rootDirectory.standardizedFileURL.path
            var deleted: [AttachmentRef] = []

            for ref in safeCandidates {
                guard !referenceIndex.isReferenced(ref.relativePath) else { continue }

                let targetURL = rootDirectory
                    .appendingPathComponent(ref.relativePath, isDirectory: false)
                    .standardizedFileURL
                guard targetURL.path.hasPrefix(canonicalRoot + "/assets/") else {
                    continue
                }
                if fileManager.fileExists(atPath: targetURL.path) {
                    try fileManager.removeItem(at: targetURL)
                    deleted.append(ref)
                }
            }

            return deleted
        }
    }

    /// Moves one memory (`<category>/<file>.md`) to the Trash, then any attachments under `assets/`
    /// that no other memory references, and rebuilds `INDEX.md`. Trashing (rather than deleting)
    /// keeps the files recoverable. `trash` is injectable so tests do not touch the user's Trash.
    public func trashMemoryAndRebuildIndex(
        relativePath: String,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        indexBuilder: IndexBuilder? = nil,
        trash: ((URL) throws -> Void)? = nil
    ) throws -> TrashMemoryResult {
        let moveToTrash: (URL) throws -> Void = trash ?? { [fileManager] url in
            try fileManager.trashItem(at: url, resultingItemURL: nil)
        }
        let noteURL = try validatedMemoryURL(relativePath: relativePath)

        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
        return try lock.withLock {
            guard fileManager.fileExists(atPath: noteURL.path) else {
                throw MemoryTrashError.notFound(relativePath)
            }
            let noteContent = (try? String(contentsOf: noteURL, encoding: .utf8)) ?? ""
            // Without a readable note its history key is unknown, so the history is left alone.
            let historyKey = (try? readNote(at: noteURL)).map {
                Self.historyKey(noteID: $0.note.id, relativePath: relativePath)
            }
            try moveToTrash(noteURL)

            // Post-move steps must not throw: the memory itself is already trashed.
            var trashedAttachments: [String] = []
            var candidates = Self.referencedAttachmentPaths(in: noteContent)
            if let historyKey {
                let directory = historyDirectory(forKey: historyKey)
                if fileManager.fileExists(atPath: directory.path),
                   let keysInUse = historyKeysInUse(includingArchive: true),
                   !keysInUse.contains(historyKey.lowercased()) {
                    let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
                    for name in names.sorted() where name.lowercased().hasSuffix(".md") {
                        let url = directory.appendingPathComponent(name, isDirectory: false)
                        guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                        for path in Self.referencedAttachmentPaths(in: text) where !candidates.contains(path) {
                            candidates.append(path)
                        }
                    }
                    // If this fails, the versions stay and keep their attachments referenced below.
                    try? moveToTrash(directory)
                }
            }
            if !candidates.isEmpty {
                let scan = collectReferencingMarkdown()
                let referenceIndex = AttachmentReferenceIndex(
                    contents: scan.contents,
                    hadUnreadable: scan.hadUnreadable
                )
                let canonicalRoot = rootDirectory.standardizedFileURL.path
                for path in candidates {
                    guard !referenceIndex.isReferenced(path) else { continue }
                    let url = rootDirectory.appendingPathComponent(path, isDirectory: false).standardizedFileURL
                    guard url.path.hasPrefix(canonicalRoot + "/assets/"),
                          fileManager.fileExists(atPath: url.path) else { continue }
                    do {
                        try moveToTrash(url)
                        trashedAttachments.append(path)
                    } catch {
                        // Ignore attachment trash failure after the note has already been moved.
                    }
                }
            }

            let capturedIndexError = rebuildIndexCapturingError(
                taxonomy: taxonomy,
                language: language,
                indexBuilder: indexBuilder
            )
            return TrashMemoryResult(
                relativePath: relativePath,
                trashedAttachmentPaths: trashedAttachments,
                indexError: capturedIndexError
            )
        }
    }

    // KNOT-HOOK: in-place memory update with optimistic body concurrency check and index rebuild
    public func updateMemoryAndRebuildIndex(
        relativePath: String,
        expectedBody: String,
        newTitle: String?,
        newBody: String,
        newSummary: String? = nil,
        extendTemporaryExpiry: Bool = false,
        retentionDays: Int = MemoryImportancePolicy.defaultRetentionDays,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        indexBuilder: IndexBuilder? = nil,
        history: MemoryHistoryContext? = nil
    ) throws -> UpdateMemoryResult {
        let noteURL = try validatedMemoryURL(relativePath: relativePath)

        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
        return try lock.withLock {
            guard fileManager.fileExists(atPath: noteURL.path) else {
                throw MemoryTrashError.notFound(relativePath)
            }

            let (originalText, decodedNote, fallbackDate, originalData) = try readNote(at: noteURL)
            var note = decodedNote

            guard Self.bodiesMatch(note.body, expected: expectedBody) else {
                throw MemoryUpdateError.changedOnDisk
            }

            if let newTitle {
                let trimmedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedTitle.isEmpty {
                    note.title = trimmedTitle
                }
            }
            note.body = newBody
            if let newSummary {
                note.summary = newSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let timestamp = now()
            note.updated = timestamp
            if extendTemporaryExpiry {
                note = MemoryImportancePolicy.extendingExpiry(
                    of: note,
                    now: timestamp,
                    retentionDays: retentionDays,
                    timeZone: timeZone
                )
            }

            let markdown = FrontMatterCodec.applying(
                note,
                to: originalText,
                fallbackDate: fallbackDate,
                timeZone: timeZone
            )
            try writeKeepingHistory(
                markdown,
                to: noteURL,
                relativePath: relativePath,
                originalData: originalData,
                originalNote: decodedNote,
                updatedNote: note,
                history: history
            )

            let capturedIndexError = rebuildIndexCapturingError(
                taxonomy: taxonomy,
                language: language,
                indexBuilder: indexBuilder
            )

            let entry = makeStoredEntry(
                relativePath: relativePath,
                fileURL: noteURL,
                text: markdown,
                note: note
            )
            return UpdateMemoryResult(
                note: note,
                fileURL: noteURL,
                relativePath: relativePath,
                entry: entry,
                indexError: capturedIndexError
            )
        }
    }

    // KNOT-HOOK: toggle one Markdown task checkbox and rebuild index using the store's time zone for `today`
    public func toggleTaskAndRebuildIndex(
        relativePath: String,
        taskIndex: Int,
        expectedText: String,
        done: Bool,
        retentionDays: Int = MemoryImportancePolicy.defaultRetentionDays,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        indexBuilder: IndexBuilder? = nil
    ) throws -> UpdateMemoryResult {
        let noteURL = try validatedMemoryURL(relativePath: relativePath)
        guard fileManager.fileExists(atPath: noteURL.path) else {
            throw MemoryTrashError.notFound(relativePath)
        }

        let existingNote = try readNote(at: noteURL).note

        let today = MemoryTasks.formatDate(now(), timeZone: timeZone)
        let updatedBody = try MemoryTasks.toggling(
            body: existingNote.body,
            taskIndex: taskIndex,
            expectedText: expectedText,
            done: done,
            today: today
        )

        return try updateMemoryAndRebuildIndex(
            relativePath: relativePath,
            expectedBody: existingNote.body,
            newTitle: nil,
            newBody: updatedBody,
            extendTemporaryExpiry: true,
            retentionDays: retentionDays,
            taxonomy: taxonomy,
            language: language,
            indexBuilder: indexBuilder
        )
    }

    /// Updates a memory's importance level in place (setting or clearing `expires` accordingly),
    /// refreshes `updated`, and rebuilds `INDEX.md` and `AGENTS.md`.
    public func setImportanceAndRebuildIndex(
        relativePath: String,
        importance: MemoryImportance,
        retentionDays: Int = MemoryImportancePolicy.defaultRetentionDays,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        indexBuilder: IndexBuilder? = nil
    ) throws -> UpdateMemoryResult {
        let noteURL = try validatedMemoryURL(relativePath: relativePath)

        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
        return try lock.withLock {
            guard fileManager.fileExists(atPath: noteURL.path) else {
                throw MemoryTrashError.notFound(relativePath)
            }

            let (originalText, decodedNote, fallbackDate, originalData) = try readNote(at: noteURL)
            var note = decodedNote

            let timestamp = now()
            note = MemoryImportancePolicy.applying(
                importance,
                to: note,
                now: timestamp,
                retentionDays: retentionDays,
                timeZone: timeZone
            )
            note.updated = timestamp

            let markdown = FrontMatterCodec.applying(
                note,
                to: originalText,
                fallbackDate: fallbackDate,
                timeZone: timeZone
            )
            try writeKeepingHistory(
                markdown,
                to: noteURL,
                relativePath: relativePath,
                originalData: originalData,
                originalNote: decodedNote,
                updatedNote: note,
                history: nil
            )

            let capturedIndexError = rebuildIndexCapturingError(
                taxonomy: taxonomy,
                language: language,
                indexBuilder: indexBuilder
            )

            let entry = makeStoredEntry(
                relativePath: relativePath,
                fileURL: noteURL,
                text: markdown,
                note: note
            )
            return UpdateMemoryResult(
                note: note,
                fileURL: noteURL,
                relativePath: relativePath,
                entry: entry,
                indexError: capturedIndexError
            )
        }
    }

    // MARK: - AI updates

    /// Short content fingerprint of a memory file, used to detect changes since it was read.
    public static func revision(of data: Data) -> String {
        hexDigest(of: data, length: 12)
    }

    /// Applies an AI's change in place, keeping the previous version. Either everything in `update`
    /// is applied or nothing is written.
    public func updateMemoryFromAgentAndRebuildIndex(
        _ update: MemoryAgentUpdate,
        retentionDays: Int = MemoryImportancePolicy.defaultRetentionDays,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        indexBuilder: IndexBuilder? = nil
    ) throws -> MemoryAgentUpdateResult {
        let relativePath = update.relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteURL = try validatedMemoryURL(relativePath: relativePath)

        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
        return try lock.withLock {
            guard fileManager.fileExists(atPath: noteURL.path) else {
                throw MemoryTrashError.notFound(relativePath)
            }
            let (originalText, original, fallbackDate, originalData) = try readNote(at: noteURL)
            let currentRevision = Self.revision(of: originalData)
            if let expected = update.expectedRevision, expected != currentRevision {
                throw MemoryUpdateError.staleRevision(current: currentRevision)
            }

            var note = original
            if let content = update.content {
                guard update.edits.isEmpty, update.append == nil else {
                    throw MemoryUpdateError.invalidRequest("content cannot be combined with edits or append.")
                }
                guard update.expectedRevision != nil else {
                    throw MemoryUpdateError.invalidRequest("content needs the revision returned when the memory was read.")
                }
                note.body = try MemoryBodyEditor.replacingMain(of: original.body, with: content)
            } else if !update.edits.isEmpty
                || !(update.append ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                note.body = try MemoryBodyEditor.applying(
                    edits: update.edits,
                    append: update.append,
                    to: original.body
                )
            }
            let bodyChanged = !Self.sameBody(original.body, note.body)
            if !bodyChanged {
                note.body = original.body
            } else if FrontMatterCodec.declaresRawStatus(originalText),
                      MemoryBodyEditor.rawRecordRanges(in: original.body).isEmpty {
                note.body = try MemoryBodyEditor.quotingOriginal(original.body, in: note.body, language: language)
            }

            if let title = update.title {
                let singleLine = title
                    .components(separatedBy: .newlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !singleLine.isEmpty else {
                    throw MemoryUpdateError.invalidRequest("title cannot be empty.")
                }
                note.title = singleLine
            }
            if let tags = update.tags {
                note.tags = normalizeTags(tags)
            }
            if let summary = update.summary {
                note.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            var changed: [MemoryAgentUpdateResult.Field] = []
            if note.title != original.title { changed.append(.title) }
            if bodyChanged { changed.append(.body) }
            if note.tags != original.tags { changed.append(.tags) }
            if note.summary != original.summary { changed.append(.summary) }
            let newImportance = update.importance.flatMap { $0 == original.importance ? nil : $0 }
            if newImportance != nil { changed.append(.importance) }

            guard !changed.isEmpty else {
                return MemoryAgentUpdateResult(
                    relativePath: relativePath,
                    revision: currentRevision,
                    changedFields: [],
                    keptPreviousVersion: false,
                    note: makeStoredEntry(
                        relativePath: relativePath,
                        fileURL: noteURL,
                        text: originalText,
                        note: original
                    ).note,
                    indexError: nil
                )
            }

            let timestamp = now()
            note.updated = timestamp
            if let newImportance {
                note = MemoryImportancePolicy.applying(
                    newImportance,
                    to: note,
                    now: timestamp,
                    retentionDays: retentionDays,
                    timeZone: timeZone
                )
            } else {
                note = MemoryImportancePolicy.extendingExpiry(
                    of: note,
                    now: timestamp,
                    retentionDays: retentionDays,
                    timeZone: timeZone
                )
            }

            let markdown = FrontMatterCodec.applying(
                note,
                to: Self.textKeepingBOM(originalText, data: originalData),
                fallbackDate: fallbackDate,
                timeZone: timeZone
            )
            try requireRoundTrip(of: note, in: markdown)
            let kept = try writeKeepingHistory(
                markdown,
                to: noteURL,
                relativePath: relativePath,
                originalData: originalData,
                originalNote: original,
                updatedNote: note,
                history: MemoryHistoryContext(action: .update, actor: update.actor)
            )

            let capturedIndexError = rebuildIndexCapturingError(
                taxonomy: taxonomy,
                language: language,
                indexBuilder: indexBuilder
            )
            let written = FrontMatterCodec.decode(markdown, fallbackDate: fallbackDate)
            return MemoryAgentUpdateResult(
                relativePath: relativePath,
                revision: Self.revision(of: Data(markdown.utf8)),
                changedFields: changed,
                keptPreviousVersion: kept,
                note: makeStoredEntry(
                    relativePath: relativePath,
                    fileURL: noteURL,
                    text: markdown,
                    note: written
                ).note,
                indexError: capturedIndexError
            )
        }
    }

    // MARK: - Writing with history

    /// The one way an existing memory is rewritten (caller holds the lock). With `history`, the old bytes
    /// are saved first whenever title, tags, summary or body change; if that fails the memory is not touched.
    /// Returns whether a version was kept.
    @discardableResult
    func writeKeepingHistory(
        _ markdown: String,
        to url: URL,
        relativePath: String,
        originalData: Data,
        originalNote: MemoryNote,
        updatedNote: MemoryNote,
        history: MemoryHistoryContext?
    ) throws -> Bool {
        guard let history, Self.contentDiffers(originalNote, updatedNote) else {
            try replaceFileContents(at: url, with: markdown)
            return false
        }

        let key = Self.historyKey(noteID: originalNote.id, relativePath: relativePath)
        let existing = historyVersions(noteID: originalNote.id, relativePath: relativePath)
        let versionURL: URL
        do {
            versionURL = try writeHistoryVersion(originalData, key: key, context: history, existing: existing)
        } catch {
            throw MemoryUpdateError.historyNotSaved(error.localizedDescription)
        }
        do {
            try replaceFileContents(at: url, with: markdown)
        } catch {
            try? fileManager.removeItem(at: versionURL)
            removeHistoryDirectoryIfEmpty(versionURL.deletingLastPathComponent())
            throw error
        }
        pruneHistory(key: key, previousNewest: existing.first, keptData: originalData)
        return true
    }

    /// Refuses a write that would read back differently, e.g. a body that starts to look like front matter.
    func requireRoundTrip(of note: MemoryNote, in markdown: String) throws {
        let decoded = FrontMatterCodec.decode(markdown)
        guard decoded.title == note.title,
              decoded.tags == note.tags,
              decoded.summary == note.summary,
              Self.trimmingOuterNewlines(decoded.body) == Self.trimmingOuterNewlines(note.body) else {
            throw MemoryUpdateError.invalidRequest(
                "The file would not read back as written (for example because the body starts like front matter)."
            )
        }
    }

    static func contentDiffers(_ old: MemoryNote, _ new: MemoryNote) -> Bool {
        old.title != new.title || old.tags != new.tags || old.summary != new.summary
            || !sameBody(old.body, new.body)
    }

    /// Compares code units, so a change between Unicode-equivalent spellings still counts.
    private static func sameBody(_ lhs: String, _ rhs: String) -> Bool {
        func canonical(_ body: String) -> Substring.UTF16View {
            var text = Substring(FrontMatterCodec.normalizeNewlines(body))
            while text.utf16.last == 10 {
                text = Substring(text.unicodeScalars.dropLast())
            }
            return text.utf16
        }
        return canonical(lhs).elementsEqual(canonical(rhs))
    }

    private static func trimmingOuterNewlines(_ text: String) -> String {
        FrontMatterCodec.normalizeNewlines(text).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
    }

    /// Decoding drops a UTF-8 byte order mark; put it back so rewriting the file keeps it.
    static func textKeepingBOM(_ text: String, data: Data) -> String {
        guard data.starts(with: [0xEF, 0xBB, 0xBF]), !text.hasPrefix("\u{FEFF}") else { return text }
        return "\u{FEFF}" + text
    }

    private static func bodiesMatch(_ diskBody: String, expected: String) -> Bool {
        let normalizedDisk = FrontMatterCodec.normalizeNewlines(diskBody)
        let normalizedExpected = FrontMatterCodec.normalizeNewlines(expected)
        if normalizedDisk == normalizedExpected {
            return true
        }
        if !normalizedExpected.hasSuffix("\n") && normalizedDisk == normalizedExpected + "\n" {
            return true
        }
        return false
    }

    /// `<category>/<file>.md`: no `..`, no absolute paths, not the root-level INDEX.md / AGENTS.md,
    /// not inside `assets/` or hidden folders.
    public static func isMemoryRelativePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2
            && !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
            && !parts[0].hasPrefix(".")
            && parts[0].lowercased() != "assets"
            && parts[1].lowercased().hasSuffix(".md")
    }

    /// Accepts only memory paths (see `isMemoryRelativePath`) that stay inside the root.
    func validatedMemoryURL(relativePath: String) throws -> URL {
        let rel = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isMemoryRelativePath(rel) else {
            throw MemoryTrashError.invalidPath(relativePath)
        }
        // Build the child from the already-standardized root: standardizing strips a leading
        // "/private" only for paths that exist, so a not-yet-existing target (e.g. restoring from
        // the archive) would otherwise keep "/private" and fail the prefix check.
        let canonicalRoot = rootDirectory.standardizedFileURL.path
        let url = URL(fileURLWithPath: canonicalRoot, isDirectory: true)
            .appendingPathComponent(rel, isDirectory: false)
            .standardizedFileURL
        guard url.path.hasPrefix(canonicalRoot + "/") else {
            throw MemoryTrashError.invalidPath(relativePath)
        }
        return url
    }

    /// `assets/…` paths linked from a memory's Markdown (`](../assets/…)`, `](./assets/…)`, or `](assets/…)`), decoded.
    static func referencedAttachmentPaths(in markdown: String) -> [String] {
        AttachmentLinks.referencedPaths(in: markdown)
    }

    /// Reads and decodes a single memory file along with its creation-date fallback and raw bytes.
    func readNote(at url: URL) throws -> (text: String, note: MemoryNote, fallbackDate: Date, data: Data) {
        let data = try Data(contentsOf: url)
        // Decoding the bytes keeps the version bytes and the text from the same read. When they are
        // not UTF-8, `String(contentsOf:)` throws the error callers already know.
        let text = try String(data: data, encoding: .utf8) ?? String(contentsOf: url, encoding: .utf8)
        let fallbackDate = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate)
            ?? Date(timeIntervalSince1970: 0)
        let note = FrontMatterCodec.decode(text, fallbackDate: fallbackDate)
        return (text: text, note: note, fallbackDate: fallbackDate, data: data)
    }

    /// Replaces the contents of an existing file via a same-directory temporary file and `replaceItemAt`
    /// so file creation date and Finder metadata are preserved. Writes atomically when target is absent.
    func replaceFileContents(at url: URL, with text: String) throws {
        guard fileManager.fileExists(atPath: url.path) else {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return
        }

        let dir = url.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".knot-tmp-\(UUID().uuidString)", isDirectory: false)
        do {
            try text.write(to: tempURL, atomically: false, encoding: .utf8)
            _ = try fileManager.replaceItemAt(url, withItemAt: tempURL)
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }
    }

    /// Rebuilds `INDEX.md` and `AGENTS.md` (caller must already hold `KnotFileLock`), returning any error.
    func rebuildIndexCapturingError(
        taxonomy: Taxonomy,
        language: ResolvedLanguage,
        indexBuilder: IndexBuilder?
    ) -> Error? {
        let builder = indexBuilder ?? IndexBuilder(
            rootDirectory: rootDirectory,
            fileManager: fileManager,
            timeZone: timeZone
        )
        do {
            try builder.rebuildAll(store: self, taxonomy: taxonomy, language: language)
            return nil
        } catch {
            return error
        }
    }

    /// Conservative lookup for whether an `assets/…` path is still referenced by any remaining memory.
    struct AttachmentReferenceIndex {
        private let rawContents: [String]
        private let normalizedTargetsLower: Set<String>
        private let hadUnreadable: Bool

        init(contents: [String], hadUnreadable: Bool = false) {
            self.rawContents = contents
            self.hadUnreadable = hadUnreadable
            if hadUnreadable {
                self.normalizedTargetsLower = []
            } else {
                var targets: Set<String> = []
                for content in contents {
                    for target in AttachmentLinks.allNormalizedLinkTargets(in: content) {
                        targets.insert(target.lowercased())
                    }
                }
                self.normalizedTargetsLower = targets
            }
        }

        func isReferenced(_ path: String) -> Bool {
            if hadUnreadable {
                return true
            }
            let pathLower = path.lowercased()
            for target in normalizedTargetsLower {
                if pathLower == target || pathLower.hasSuffix("/" + target) {
                    return true
                }
            }
            let spaceEncoded = path.replacingOccurrences(of: " ", with: "%20")
            let fullEncoded = AttachmentLinks.encodePath(path)
            return rawContents.contains { content in
                content.contains(path)
                    || (spaceEncoded != path && content.contains(spaceEncoded))
                    || (fullEncoded != path && fullEncoded != spaceEncoded && content.contains(fullEncoded))
            }
        }
    }

    private struct PlannedSaveTarget {
        let resolvedCategory: String
        let effectiveTitle: String
        let categoryDir: URL
        let fileURL: URL
        let relativePath: String
    }

    private func resolveSaveTarget(
        for draft: MemoryDraft,
        taxonomy: Taxonomy,
        language: ResolvedLanguage
    ) -> PlannedSaveTarget {
        let resolvedCategory = taxonomy.resolveCategory(draft.category)
        let categoryDir = rootDirectory.appendingPathComponent(resolvedCategory, isDirectory: true)

        let untitled = L10n.untitledNote.text(language)
        let trimmedTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = trimmedTitle.isEmpty ? untitled : trimmedTitle
        let sanitizedTitle = Self.sanitizeTitleForFilename(effectiveTitle, fallback: untitled)
        let fileURL = resolveUniqueFileURL(
            in: categoryDir,
            sanitizedTitle: sanitizedTitle
        )
        let relativePath = "\(resolvedCategory)/\(fileURL.lastPathComponent)"
        return PlannedSaveTarget(
            resolvedCategory: resolvedCategory,
            effectiveTitle: effectiveTitle,
            categoryDir: categoryDir,
            fileURL: fileURL,
            relativePath: relativePath
        )
    }

    /// Returns the relative path where `draft` would be saved right now, including collision suffixes (` (2)`, ` (3)`, ...).
    public func plannedRelativePath(
        for draft: MemoryDraft,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans
    ) -> String {
        resolveSaveTarget(
            for: draft,
            taxonomy: taxonomy,
            language: language
        ).relativePath
    }

    /// Saves a `MemoryDraft` as a Markdown file with YAML frontmatter under `<root>/<category>/`.
    public func save(
        draft: MemoryDraft,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        source: String = "knot",
        includeRawRecord: Bool = true,
        retentionDays: Int = MemoryImportancePolicy.defaultRetentionDays
    ) throws -> SavedMemoryResult {
        let timestamp = now()
        let target = resolveSaveTarget(
            for: draft,
            taxonomy: taxonomy,
            language: language
        )
        try fileManager.createDirectory(at: target.categoryDir, withIntermediateDirectories: true)

        let renderedBody = renderBody(
            for: draft,
            language: language,
            includeRawRecord: includeRawRecord
        )
        let effectiveModel: String? = (draft.status == .raw) ? nil : draft.model
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSource = trimmedSource.isEmpty ? "knot" : trimmedSource

        let baseNote = MemoryNote(
            id: generateID(date: timestamp),
            title: target.effectiveTitle,
            category: target.resolvedCategory,
            tags: normalizeTags(draft.tags),
            summary: draft.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            created: timestamp,
            updated: timestamp,
            status: draft.status,
            model: effectiveModel,
            source: effectiveSource,
            body: renderedBody
        )
        let note = MemoryImportancePolicy.applying(
            draft.importance,
            to: baseNote,
            now: timestamp,
            retentionDays: retentionDays,
            timeZone: timeZone
        )

        var markdown = FrontMatterCodec.encode(note, timeZone: timeZone)
        if !markdown.hasSuffix("\n") {
            markdown += "\n" // POSIX text files end with a newline; some tools drop the last line otherwise
        }
        try markdown.write(to: target.fileURL, atomically: true, encoding: .utf8)

        return SavedMemoryResult(note: note, fileURL: target.fileURL, relativePath: target.relativePath)
    }

    /// Acquires `<root>/.knot/.lock`, saves the draft, rebuilds `INDEX.md` and `AGENTS.md`,
    /// then releases the lock. Rebuilding the index failing does not fail the save; the error
    /// is returned on `SaveAndReindexResult.indexError`.
    public func saveAndRebuildIndex(
        draft: MemoryDraft,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        source: String = "knot",
        includeRawRecord: Bool = true,
        retentionDays: Int = MemoryImportancePolicy.defaultRetentionDays,
        indexBuilder: IndexBuilder? = nil,
        onExistingTitle: ExistingTitlePolicy = .addSuffix
    ) throws -> SaveAndReindexResult {
        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
        return try lock.withLock {
            if onExistingTitle == .refuse {
                try refuseExistingTitle(of: draft, taxonomy: taxonomy, language: language)
            }
            let saved = try save(
                draft: draft,
                taxonomy: taxonomy,
                language: language,
                source: source,
                includeRawRecord: includeRawRecord,
                retentionDays: retentionDays
            )
            let capturedIndexError = rebuildIndexCapturingError(
                taxonomy: taxonomy,
                language: language,
                indexBuilder: indexBuilder
            )
            return SaveAndReindexResult(saved: saved, indexError: capturedIndexError)
        }
    }

    /// Scans all category subdirectories under `rootDirectory` and decodes `.md` files.
    public func loadAllMemories() throws -> [StoredMemoryEntry] {
        guard fileManager.fileExists(atPath: rootDirectory.path) else {
            return []
        }

        let topLevel = try fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        var entries: [StoredMemoryEntry] = []

        for dirURL in topLevel.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let folderName = dirURL.lastPathComponent
            if folderName.hasPrefix(".") || folderName.lowercased() == "assets" {
                continue
            }
            let values = try? dirURL.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else { continue }

            entries.append(contentsOf: loadMemories(in: dirURL, folderName: folderName))
        }

        return entries
    }

    private func loadMemories(in dirURL: URL, folderName: String) -> [StoredMemoryEntry] {
        let files = (try? fileManager.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var entries: [StoredMemoryEntry] = []
        for fileURL in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard fileURL.pathExtension.lowercased() == "md" else { continue }
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }

            let fallbackDate = (try? fileURL.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? Date(timeIntervalSince1970: 0)
            let note = FrontMatterCodec.decode(content, fallbackDate: fallbackDate)
            let relPath = "\(folderName)/\(fileURL.lastPathComponent)"
            entries.append(makeStoredEntry(
                relativePath: relPath,
                fileURL: fileURL,
                text: content,
                note: note
            ))
        }
        return entries
    }

    private func refuseExistingTitle(
        of draft: MemoryDraft,
        taxonomy: Taxonomy,
        language: ResolvedLanguage
    ) throws {
        func key(_ title: String) -> String {
            title.trimmingCharacters(in: .whitespacesAndNewlines)
                .precomposedStringWithCanonicalMapping
                .lowercased()
        }
        let target = resolveSaveTarget(for: draft, taxonomy: taxonomy, language: language)
        let wanted = key(target.effectiveTitle)
        let existing = loadMemories(in: target.categoryDir, folderName: target.resolvedCategory)
        if let match = existing.first(where: { key($0.note.title) == wanted }) {
            throw MemorySaveError.titleExists(relativePath: match.relativePath, title: match.note.title)
        }
    }

    /// Loads a single memory by relative path (`<category>/<file>.md`), following the same
    /// category/title normalization rules as `loadAllMemories()`.
    public func loadMemory(relativePath: String) throws -> StoredMemoryEntry {
        let noteURL = try validatedMemoryURL(relativePath: relativePath)
        guard fileManager.fileExists(atPath: noteURL.path) else {
            throw MemoryTrashError.notFound(relativePath)
        }
        let (text, note, _, _) = try readNote(at: noteURL)
        let normalizedRel = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        return makeStoredEntry(relativePath: normalizedRel, fileURL: noteURL, text: text, note: note)
    }

    /// Returns up to `limit` most frequently used tags across existing memories.
    public func topTags(limit: Int = 30) throws -> [String] {
        guard limit > 0 else { return [] }
        let entries = try loadAllMemories()
        var counts: [String: Int] = [:]
        for entry in entries {
            for tag in entry.note.tags {
                let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                counts[cleaned, default: 0] += 1
            }
        }
        return counts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value {
                    return lhs.value > rhs.value
                }
                return lhs.key < rhs.key
            }
            .prefix(limit)
            .map(\.key)
    }

    // MARK: - Internal / Private Helpers

    func makeStoredEntry(
        relativePath: String,
        fileURL: URL,
        text: String,
        note: MemoryNote
    ) -> StoredMemoryEntry {
        let folderName = relativePath.split(separator: "/").first.map(String.init) ?? ""
        var normalized = note
        if !folderName.isEmpty {
            normalized.category = folderName
        }
        if normalized.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            normalized.title = fileURL.deletingPathExtension().lastPathComponent
        }
        let fmText = FrontMatterCodec.frontMatterText(of: text) ?? ""
        return StoredMemoryEntry(
            relativePath: relativePath,
            categoryFolder: folderName,
            note: normalized,
            frontMatterText: fmText
        )
    }

    /// Recursively collects Markdown contents across the vault for attachment reference scanning.
    /// Skips hidden files/folders, root-level `assets/`, and root-level `INDEX.md`.
    /// Kept versions under `.knot/history/` count too, except those of `excludingHistoryKeys`.
    /// Sets `hadUnreadable = true` if any directory cannot be enumerated or any `.md` file cannot be read.
    func collectReferencingMarkdown(
        excludingHistoryKeys: Set<String> = []
    ) -> (contents: [String], hadUnreadable: Bool) {
        guard fileManager.fileExists(atPath: rootDirectory.path) else {
            return ([], false)
        }

        var contents: [String] = []
        var hadUnreadable = false

        func scan(directory: URL, isRoot: Bool) {
            let items: [URL]
            do {
                items = try fileManager.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                hadUnreadable = true
                return
            }

            for itemURL in items {
                let name = itemURL.lastPathComponent
                if name.hasPrefix(".") {
                    continue
                }

                let values: URLResourceValues
                do {
                    values = try itemURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                } catch {
                    hadUnreadable = true
                    continue
                }

                if values.isDirectory == true {
                    if isRoot && name.lowercased() == "assets" {
                        continue
                    }
                    if values.isSymbolicLink == true {
                        continue
                    }
                    scan(directory: itemURL, isRoot: false)
                    continue
                }

                guard itemURL.pathExtension.lowercased() == "md" else {
                    continue
                }
                if isRoot && name == "INDEX.md" {
                    continue
                }

                do {
                    let text = try String(contentsOf: itemURL, encoding: .utf8)
                    contents.append(text)
                } catch {
                    hadUnreadable = true
                }
            }
        }

        scan(directory: rootDirectory, isRoot: true)

        let history = historyMarkdownFiles(excludingKeys: excludingHistoryKeys)
        hadUnreadable = hadUnreadable || history.hadUnreadable
        for url in history.files {
            do {
                contents.append(try String(contentsOf: url, encoding: .utf8))
            } catch {
                hadUnreadable = true
            }
        }
        return (contents, hadUnreadable)
    }

    private static func monthFolderString(for date: Date, timeZone: TimeZone) -> String {
        String(FrontMatterCodec.formatLocalDate(date, timeZone: timeZone).prefix(7))
    }

    private func renderBody(
        for draft: MemoryDraft,
        language: ResolvedLanguage,
        includeRawRecord: Bool
    ) -> String {
        var sections: [String] = []

        let mainBody = draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mainBody.isEmpty {
            sections.append(mainBody)
        }

        if !draft.attachments.isEmpty {
            let links = draft.attachments.map { ref -> String in
                let encodedPath = AttachmentLinks.encodePath(ref.relativePath)
                let safeName = AttachmentLinks.escapeLinkText(ref.originalFilename)
                if ref.isImage {
                    return "![\(safeName)](../\(encodedPath))"
                }
                return "[\(safeName)](../\(encodedPath))"
            }
            sections.append(links.joined(separator: "\n"))
        }

        if includeRawRecord && draft.status == .organized {
            let trimmedRaw = draft.rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedRaw.isEmpty || !draft.qaHistory.isEmpty {
                var rawBlock: [String] = ["## \(L10n.noteRawRecordHeading.text(language))"]
                if !trimmedRaw.isEmpty {
                    let quoted = trimmedRaw
                        .replacingOccurrences(of: "\r\n", with: "\n")
                        .components(separatedBy: "\n")
                        .map { "> \($0)" }
                        .joined(separator: "\n")
                    rawBlock.append(quoted)
                }
                if !draft.qaHistory.isEmpty {
                    let qPrefix = L10n.noteQuestionPrefix.text(language)
                    let aPrefix = L10n.noteAnswerPrefix.text(language)
                    let qaLines = draft.qaHistory.map { turn in
                        "- \(qPrefix)\(turn.question)\n  \(aPrefix)\(turn.answer)"
                    }.joined(separator: "\n")
                    rawBlock.append(qaLines)
                }
                sections.append(rawBlock.joined(separator: "\n\n"))
            }
        }

        return sections.joined(separator: "\n\n")
    }

    private func normalizeTags(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in tags {
            var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while cleaned.hasPrefix("#") {
                cleaned.removeFirst()
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            let key = cleaned.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                result.append(cleaned)
            }
        }
        return result
    }

    private static func sanitizeExtension(_ ext: String) -> String {
        let allowed = ext.filter { $0.isLetter || $0.isNumber }
        return allowed.lowercased()
    }

    private func makeAttachmentURL(in dir: URL, stem: String, ext: String, suffix: Int?) -> URL {
        let nameStem = suffix.map { "\(stem)-\($0)" } ?? stem
        let filename = ext.isEmpty ? nameStem : "\(nameStem).\(ext)"
        return dir.appendingPathComponent(filename, isDirectory: false)
    }
}
