import CryptoKit
import Foundation

public enum MemoryHistoryAction: String, CaseIterable, Sendable {
    case update, edit, supplement, append, restore
}

/// Labels the version that is about to be replaced.
public struct MemoryHistoryContext: Equatable, Sendable {
    public let action: MemoryHistoryAction
    public let actor: String

    public init(action: MemoryHistoryAction, actor: String = "knot") {
        self.action = action
        self.actor = actor
    }

    /// Lowercase letters and digits (any script) separated by single `-`, at most 32 scalars,
    /// so the name is safe inside a file name and never contains the `_` field separator.
    public static func sanitizedActor(_ raw: String?, fallback: String = "agent") -> String {
        func clean(_ text: String) -> String {
            var scalars = String.UnicodeScalarView()
            for scalar in text.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars {
                if CharacterSet.alphanumerics.contains(scalar) {
                    scalars.append(scalar)
                } else if let last = scalars.last, last != "-" {
                    scalars.append("-")
                }
            }
            var result = String.UnicodeScalarView(scalars.prefix(32))
            while result.last == "-" {
                result.removeLast()
            }
            return String(result)
        }
        let cleaned = clean(raw ?? "")
        if !cleaned.isEmpty {
            return cleaned
        }
        let cleanedFallback = clean(fallback)
        return cleanedFallback.isEmpty ? "agent" : cleanedFallback
    }
}

public struct MemoryHistoryVersion: Equatable, Sendable, Identifiable {
    public let fileName: String
    public let date: Date
    public let action: MemoryHistoryAction
    public let actor: String
    public var id: String { fileName }
}

public extension MemoryStore {
    static let historyRelativeRoot = ".knot/history"
    static let maxHistoryVersions = 30

    var historyDirectoryURL: URL {
        rootDirectory
            .appendingPathComponent(".knot", isDirectory: true)
            .appendingPathComponent("history", isDirectory: true)
    }

    /// Newest first; empty when nothing was kept.
    func historyVersions(noteID: String, relativePath: String) -> [MemoryHistoryVersion] {
        let directory = historyDirectory(forKey: Self.historyKey(noteID: noteID, relativePath: relativePath))
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .compactMap(Self.parseHistoryFileName)
            .sorted { ($0.date, $0.fileName) > ($1.date, $1.fileName) }
    }

    /// When each memory was last changed, by relative path; memories without kept versions are absent.
    func latestHistoryDates(for entries: [StoredMemoryEntry]) -> [String: Date] {
        // One listing up front, so a library with hardly any history costs next to nothing.
        let keys = Set((try? fileManager.contentsOfDirectory(atPath: historyDirectoryURL.path)) ?? [])
        guard !keys.isEmpty else { return [:] }
        var dates: [String: Date] = [:]
        for entry in entries {
            let key = Self.historyKey(noteID: entry.note.id, relativePath: entry.relativePath)
            guard keys.contains(key) else { continue }
            // Names start with a fixed-width UTC stamp, so the last valid name is the newest version.
            let names = (try? fileManager.contentsOfDirectory(atPath: historyDirectory(forKey: key).path)) ?? []
            dates[entry.relativePath] = names.sorted(by: >).lazy.compactMap(Self.parseHistoryFileName).first?.date
        }
        return dates
    }

    func loadHistoryVersion(
        _ version: MemoryHistoryVersion,
        noteID: String,
        relativePath: String
    ) throws -> MemoryNote {
        let key = Self.historyKey(noteID: noteID, relativePath: relativePath)
        // Parsing again rejects a hand-built name that could point outside the history folder.
        guard Self.parseHistoryFileName(version.fileName) != nil else {
            throw MemoryTrashError.invalidPath(version.fileName)
        }
        let url = historyDirectory(forKey: key).appendingPathComponent(version.fileName, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else {
            throw MemoryTrashError.notFound("\(Self.historyRelativeRoot)/\(key)/\(version.fileName)")
        }
        return try readNote(at: url).note
    }

    /// Brings back the title, tags, summary and body of `version`. The original record, importance,
    /// custom fields and the other front matter stay as they are now.
    func restoreHistoryVersionAndRebuildIndex(
        _ version: MemoryHistoryVersion,
        relativePath: String,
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
            let current = try readNote(at: noteURL)
            let old = try loadHistoryVersion(version, noteID: current.note.id, relativePath: relativePath)

            var note = current.note
            if !old.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                note.title = old.title
            }
            note.tags = old.tags
            note.summary = old.summary
            note.body = MemoryBodyEditor.restoring(old.body, over: current.note.body)
            // Splicing must not let the current record be swallowed or split by the old text.
            if note.body != old.body,
               MemoryBodyEditor.joinedRawRecords(note.body)
                    != MemoryBodyEditor.joinedRawRecords(current.note.body) {
                throw MemoryBodyEditError.rawRecordChanged
            }

            guard Self.contentDiffers(current.note, note) else {
                return UpdateMemoryResult(
                    note: current.note,
                    fileURL: noteURL,
                    relativePath: relativePath,
                    entry: makeStoredEntry(
                        relativePath: relativePath,
                        fileURL: noteURL,
                        text: current.text,
                        note: current.note
                    )
                )
            }

            let timestamp = now()
            note.updated = timestamp
            note = MemoryImportancePolicy.extendingExpiry(
                of: note,
                now: timestamp,
                retentionDays: retentionDays,
                timeZone: timeZone
            )
            let markdown = FrontMatterCodec.applying(
                note,
                to: Self.textKeepingBOM(current.text, data: current.data),
                fallbackDate: current.fallbackDate,
                timeZone: timeZone
            )
            try requireRoundTrip(of: note, in: markdown)
            try writeKeepingHistory(
                markdown,
                to: noteURL,
                relativePath: relativePath,
                originalData: current.data,
                originalNote: current.note,
                updatedNote: note,
                history: MemoryHistoryContext(action: .restore, actor: "knot")
            )

            let capturedIndexError = rebuildIndexCapturingError(
                taxonomy: taxonomy,
                language: language,
                indexBuilder: indexBuilder
            )
            return UpdateMemoryResult(
                note: note,
                fileURL: noteURL,
                relativePath: relativePath,
                entry: makeStoredEntry(relativePath: relativePath, fileURL: noteURL, text: markdown, note: note),
                indexError: capturedIndexError
            )
        }
    }
}

extension MemoryStore {
    /// Folder name under `.knot/history/`; never contains path separators or dots.
    static func historyKey(noteID: String, relativePath: String) -> String {
        let id = noteID.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty {
            let path = relativePath
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .precomposedStringWithCanonicalMapping
                .lowercased()
            return "path-" + hexDigest(of: Data(path.utf8), length: 16)
        }
        let isPlain = id.utf8.count <= 80 && id.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte == 0x2D
        }
        return isPlain ? id : "id-" + hexDigest(of: Data(id.utf8), length: 16)
    }

    static func hexDigest(of data: Data, length: Int) -> String {
        String(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(length))
    }

    func historyDirectory(forKey key: String) -> URL {
        historyDirectoryURL.appendingPathComponent(key, isDirectory: true)
    }

    /// Writes `originalData` as a new version that is strictly newer than every existing one.
    func writeHistoryVersion(
        _ originalData: Data,
        key: String,
        context: MemoryHistoryContext,
        existing: [MemoryHistoryVersion]
    ) throws -> URL {
        var milliseconds = Int64((now().timeIntervalSince1970 * 1000).rounded(.down))
        if let newest = existing.first {
            milliseconds = max(milliseconds, Int64((newest.date.timeIntervalSince1970 * 1000).rounded()) + 1)
        }
        let actor = MemoryHistoryContext.sanitizedActor(context.actor)
        let name = "\(Self.historyStamp(milliseconds))_\(context.action.rawValue)_\(actor).md"

        let directory = historyDirectory(forKey: key)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name, isDirectory: false)
        let temporary = directory.appendingPathComponent(".knot-tmp-\(UUID().uuidString)", isDirectory: false)
        do {
            try originalData.write(to: temporary)
            try fileManager.moveItem(at: temporary, to: url) // fails rather than overwrites
        } catch {
            try? fileManager.removeItem(at: temporary)
            removeHistoryDirectoryIfEmpty(directory)
            throw error
        }
        return url
    }

    func removeHistoryDirectoryIfEmpty(_ directory: URL) {
        // `rmdir` refuses to remove a folder that still has anything in it.
        _ = rmdir(directory.path)
    }

    /// Drops a duplicate left by an earlier failed write, then trims to the limit, always keeping the oldest.
    func pruneHistory(key: String, previousNewest: MemoryHistoryVersion?, keptData: Data) {
        let directory = historyDirectory(forKey: key)
        if let previousNewest {
            let url = directory.appendingPathComponent(previousNewest.fileName, isDirectory: false)
            if (try? Data(contentsOf: url)) == keptData {
                try? fileManager.removeItem(at: url)
            }
        }
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        let oldestFirst = names
            .compactMap(Self.parseHistoryFileName)
            .sorted { ($0.date, $0.fileName) < ($1.date, $1.fileName) }
        let excess = oldestFirst.count - Self.maxHistoryVersions
        guard excess > 0 else { return }
        for version in oldestFirst.dropFirst().prefix(excess) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(version.fileName, isDirectory: false))
        }
    }

    private static let historyStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return formatter
    }()

    /// `yyyyMMdd'T'HHmmss.SSS'Z'`. Milliseconds are handled as integers so names round-trip exactly.
    private static func historyStamp(_ milliseconds: Int64) -> String {
        let seconds = Date(timeIntervalSince1970: TimeInterval(milliseconds / 1000))
        return historyStampFormatter.string(from: seconds) + String(format: ".%03dZ", Int(milliseconds % 1000))
    }

    static func parseHistoryFileName(_ name: String) -> MemoryHistoryVersion? {
        guard name.hasSuffix(".md"), !name.contains("/") else { return nil }
        let parts = name.dropLast(3).split(separator: "_", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let action = MemoryHistoryAction(rawValue: parts[1]),
              !parts[2].isEmpty else { return nil }
        let stamp = parts[0]
        guard stamp.utf8.count == 20,
              let seconds = historyStampFormatter.date(from: String(stamp.prefix(15))),
              let fraction = Int64(stamp.dropFirst(16).prefix(3)),
              fraction >= 0 else { return nil }
        let milliseconds = Int64(seconds.timeIntervalSince1970.rounded()) * 1000 + fraction
        guard milliseconds >= 0, historyStamp(milliseconds) == stamp else { return nil }
        return MemoryHistoryVersion(
            fileName: name,
            date: Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000),
            action: action,
            actor: parts[2]
        )
    }

    /// Markdown files of every kept version; `hadUnreadable` when some could not be checked.
    func historyMarkdownFiles(excludingKeys: Set<String>) -> (files: [URL], hadUnreadable: Bool) {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: historyDirectoryURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return ([], false) }
        guard let keys = try? fileManager.contentsOfDirectory(atPath: historyDirectoryURL.path) else {
            return ([], true)
        }
        let excluded = Set(excludingKeys.map { $0.lowercased() })
        var files: [URL] = []
        var hadUnreadable = false
        for key in keys where !key.hasPrefix(".") && !excluded.contains(key.lowercased()) {
            let directory = historyDirectory(forKey: key)
            var isKeyDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: directory.path, isDirectory: &isKeyDirectory),
                  isKeyDirectory.boolValue else { continue }
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
                hadUnreadable = true
                continue
            }
            for name in names where !name.hasPrefix(".") && name.lowercased().hasSuffix(".md") {
                files.append(directory.appendingPathComponent(name, isDirectory: false))
            }
        }
        return (files, hadUnreadable)
    }

    /// History keys (lowercased: the default macOS volume ignores case) of every memory in the library,
    /// optionally including archived ones. Returns `nil` when some file cannot be checked.
    func historyKeysInUse(includingArchive: Bool) -> Set<String>? {
        var keys: Set<String> = []
        var roots: [URL] = [rootDirectory]
        if includingArchive, fileManager.fileExists(atPath: archiveDirectoryURL.path) {
            roots.append(archiveDirectoryURL)
        }
        for (rootIndex, root) in roots.enumerated() {
            guard let folders = try? fileManager.contentsOfDirectory(atPath: root.path) else { return nil }
            for folder in folders where !folder.hasPrefix(".") && folder.lowercased() != "assets" {
                let directory = root.appendingPathComponent(folder, isDirectory: true)
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { continue }
                guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return nil }
                for name in names where !name.hasPrefix(".") && name.lowercased().hasSuffix(".md") {
                    let url = directory.appendingPathComponent(name, isDirectory: false)
                    guard let note = try? readNote(at: url).note else { return nil }
                    var paths = ["\(folder)/\(name)"]
                    // Archiving adds " (2)" on a name clash, while the history stays under the old name.
                    if rootIndex > 0,
                       let suffix = name.range(of: #" \(\d+\)(?=\.[^.]+$)"#, options: .regularExpression) {
                        paths.append("\(folder)/\(name.replacingCharacters(in: suffix, with: ""))")
                    }
                    for path in paths {
                        keys.insert(Self.historyKey(noteID: note.id, relativePath: path).lowercased())
                    }
                }
            }
        }
        return keys
    }

    /// Follows renamed attachments in the kept versions. Failures are ignored.
    func rewriteHistoryAssetLinks(key: String, renames: [String: String]) {
        let directory = historyDirectory(forKey: key)
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where Self.parseHistoryFileName(name) != nil {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            guard let data = try? Data(contentsOf: url),
                  let decoded = String(data: data, encoding: .utf8) else { continue }
            let rewritten = AttachmentLinks.rewritingAssetLinks(in: decoded, renames: renames)
            guard rewritten != decoded else { continue }
            try? Data(Self.textKeepingBOM(rewritten, data: data).utf8).write(to: url, options: .atomic)
        }
    }
}
