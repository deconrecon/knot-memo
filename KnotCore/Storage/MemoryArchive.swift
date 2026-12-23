import Foundation

public struct ArchivedAttachmentMove: Codable, Equatable, Sendable {
    public let from: String
    public let to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct ArchivedMemoryItem: Codable, Equatable, Sendable {
    public let originalPath: String
    public let archivedPath: String
    public let title: String

    public init(originalPath: String, archivedPath: String, title: String) {
        self.originalPath = originalPath
        self.archivedPath = archivedPath
        self.title = title
    }
}

public struct ArchiveFailureItem: Codable, Equatable, Sendable {
    public let originalPath: String
    public let reason: String

    public init(originalPath: String, reason: String) {
        self.originalPath = originalPath
        self.reason = reason
    }
}

public enum ArchiveReason: String, Codable, Equatable, Sendable {
    case expired
    case manual
}

/// Persistent log record written to `.knot/cleanup-log.json` for each archive run.
public struct ArchiveLogEntry: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let items: [ArchivedMemoryItem]
    public let attachments: [ArchivedAttachmentMove]
    public let failures: [ArchiveFailureItem]
    public let reason: ArchiveReason?

    public init(
        timestamp: Date,
        items: [ArchivedMemoryItem],
        attachments: [ArchivedAttachmentMove] = [],
        failures: [ArchiveFailureItem] = [],
        reason: ArchiveReason? = .expired
    ) {
        self.timestamp = timestamp
        self.items = items
        self.attachments = attachments
        self.failures = failures
        self.reason = reason
    }
}

/// Result of `MemoryStore.archiveMemoriesAndRebuildIndex`.
public struct ArchiveRunResult: Sendable {
    public let timestamp: Date
    public let items: [ArchivedMemoryItem]
    public let attachments: [ArchivedAttachmentMove]
    public let failures: [ArchiveFailureItem]
    public let indexError: Error?
    public let reason: ArchiveReason
    public let logError: Error?

    public var didRebuildIndex: Bool {
        indexError == nil
    }

    public var logEntry: ArchiveLogEntry {
        ArchiveLogEntry(
            timestamp: timestamp,
            items: items,
            attachments: attachments,
            failures: failures,
            reason: reason
        )
    }

    public init(
        timestamp: Date,
        items: [ArchivedMemoryItem],
        attachments: [ArchivedAttachmentMove] = [],
        failures: [ArchiveFailureItem] = [],
        indexError: Error? = nil,
        reason: ArchiveReason = .expired,
        logError: Error? = nil
    ) {
        self.timestamp = timestamp
        self.items = items
        self.attachments = attachments
        self.failures = failures
        self.indexError = indexError
        self.reason = reason
        self.logError = logError
    }

    /// The part of this run that still can be restored after `result` (failed but present), or nil if nothing is left.
    public func remaining(after result: RestoreResult) -> ArchiveRunResult? {
        let restoredItemPaths = Set(result.items.map(\.archivedPath))
        let missingPaths = Set(result.failures.filter(\.isMissing).map(\.path))

        let remainingItems = items.filter {
            !restoredItemPaths.contains($0.archivedPath) && !missingPaths.contains($0.archivedPath)
        }

        let restoredAttachmentArchivedPaths = Set(result.attachments.map(\.from))
        let remainingAttachments = attachments.filter {
            !restoredAttachmentArchivedPaths.contains($0.to) && !missingPaths.contains($0.to)
        }

        guard !remainingItems.isEmpty || !remainingAttachments.isEmpty else {
            return nil
        }

        return ArchiveRunResult(
            timestamp: timestamp,
            items: remainingItems,
            attachments: remainingAttachments,
            failures: [],
            indexError: nil,
            reason: reason,
            logError: nil
        )
    }
}

public struct RestoredMemoryItem: Equatable, Sendable {
    public let archivedPath: String
    public let restoredPath: String
    public let title: String

    public init(archivedPath: String, restoredPath: String, title: String) {
        self.archivedPath = archivedPath
        self.restoredPath = restoredPath
        self.title = title
    }
}

public struct RestoreFailureItem: Equatable, Sendable {
    public let path: String
    public let reason: String
    public let isMissing: Bool

    public init(path: String, reason: String, isMissing: Bool = false) {
        self.path = path
        self.reason = reason
        self.isMissing = isMissing
    }
}

/// Result of `MemoryStore.restoreArchivedRun`.
public struct RestoreResult: Sendable {
    public let items: [RestoredMemoryItem]
    public let attachments: [ArchivedAttachmentMove]
    public let failures: [RestoreFailureItem]
    public let indexError: Error?

    public var didRebuildIndex: Bool {
        indexError == nil
    }

    public init(
        items: [RestoredMemoryItem],
        attachments: [ArchivedAttachmentMove] = [],
        failures: [RestoreFailureItem] = [],
        indexError: Error? = nil
    ) {
        self.items = items
        self.attachments = attachments
        self.failures = failures
        self.indexError = indexError
    }
}

public extension MemoryStore {
    static let archiveRelativeRoot = ".knot/archive"
    static let cleanupLogRelativePath = ".knot/cleanup-log.json"
    static let maxCleanupLogEntries = 50

    var archiveDirectoryURL: URL {
        rootDirectory
            .appendingPathComponent(".knot", isDirectory: true)
            .appendingPathComponent("archive", isDirectory: true)
    }

    var cleanupLogFileURL: URL {
        rootDirectory
            .appendingPathComponent(".knot", isDirectory: true)
            .appendingPathComponent("cleanup-log.json", isDirectory: false)
    }

    /// Reads archived cleanup run records from `.knot/cleanup-log.json` (returns `[]` if absent).
    func loadCleanupLog() throws -> [ArchiveLogEntry] {
        guard fileManager.fileExists(atPath: cleanupLogFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: cleanupLogFileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([ArchiveLogEntry].self, from: data)
    }

    /// Moves the specified memories and their unreferenced attachments under `.knot/archive/`,
    /// preserving vault-relative layout so `../assets/...` links stay valid, rebuilds the index once,
    /// and appends the run to `.knot/cleanup-log.json` (keeping the most recent 50 runs).
    func archiveMemoriesAndRebuildIndex(
        relativePaths: [String],
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        now runDate: Date? = nil,
        indexBuilder: IndexBuilder? = nil,
        reason: ArchiveReason = .expired
    ) throws -> ArchiveRunResult {
        let timestamp = runDate ?? self.now()
        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)

        return try lock.withLock {
            var seenPaths: Set<String> = []
            var archivedItems: [ArchivedMemoryItem] = []
            var archivedAttachments: [ArchivedAttachmentMove] = []
            var failures: [ArchiveFailureItem] = []
            var candidateAttachmentPaths: [String] = []
            var seenAttachmentPaths: Set<String> = []
            var archivedHistoryKeys: Set<String> = []

            for rawPath in relativePaths {
                let normalizedRel = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard seenPaths.insert(normalizedRel).inserted else {
                    continue
                }

                do {
                    let noteURL = try validatedMemoryURL(relativePath: normalizedRel)
                    guard fileManager.fileExists(atPath: noteURL.path) else {
                        failures.append(ArchiveFailureItem(
                            originalPath: normalizedRel,
                            reason: MemoryTrashError.notFound(normalizedRel).localizedDescription
                        ))
                        continue
                    }

                    let noteContent = (try? String(contentsOf: noteURL, encoding: .utf8)) ?? ""
                    let fallbackDate = (try? noteURL.resourceValues(forKeys: [.creationDateKey]).creationDate)
                        ?? Date(timeIntervalSince1970: 0)
                    let decodedNote = FrontMatterCodec.decode(noteContent, fallbackDate: fallbackDate)
                    let trimmedTitle = decodedNote.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = trimmedTitle.isEmpty
                        ? noteURL.deletingPathExtension().lastPathComponent
                        : trimmedTitle

                    let parts = normalizedRel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                    let categoryFolder = parts[0]
                    let fileName = parts[1]

                    let destDir = archiveDirectoryURL.appendingPathComponent(categoryFolder, isDirectory: true)
                    try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)

                    let primaryDest = destDir.appendingPathComponent(fileName, isDirectory: false)
                    let destURL = resolveArchiveCollisionFreeURL(for: primaryDest)
                    try fileManager.moveItem(at: noteURL, to: destURL)
                    archivedHistoryKeys.insert(
                        Self.historyKey(noteID: decodedNote.id, relativePath: normalizedRel).lowercased()
                    )

                    let archivedRelPath = "\(Self.archiveRelativeRoot)/\(categoryFolder)/\(destURL.lastPathComponent)"
                    archivedItems.append(ArchivedMemoryItem(
                        originalPath: normalizedRel,
                        archivedPath: archivedRelPath,
                        title: title
                    ))

                    for attPath in Self.referencedAttachmentPaths(in: noteContent) {
                        if seenAttachmentPaths.insert(attPath).inserted {
                            candidateAttachmentPaths.append(attPath)
                        }
                    }
                } catch {
                    failures.append(ArchiveFailureItem(
                        originalPath: normalizedRel,
                        reason: error.localizedDescription
                    ))
                }
            }

            if !candidateAttachmentPaths.isEmpty {
                // The archived memories' own versions must not hold their attachments back. A key that a
                // remaining memory shares (or might share) still counts.
                let excludedKeys = historyKeysInUse(includingArchive: false)
                    .map { archivedHistoryKeys.subtracting($0) } ?? []
                let scan = collectReferencingMarkdown(excludingHistoryKeys: excludedKeys)
                let referenceIndex = AttachmentReferenceIndex(
                    contents: scan.contents,
                    hadUnreadable: scan.hadUnreadable
                )
                let canonicalRoot = rootDirectory.standardizedFileURL.path

                for attPath in candidateAttachmentPaths {
                    guard attPath.hasPrefix("assets/"),
                          !attPath.contains(".."),
                          !attPath.hasPrefix("/") else {
                        continue
                    }
                    guard !referenceIndex.isReferenced(attPath) else { continue }

                    let sourceURL = rootDirectory.appendingPathComponent(attPath, isDirectory: false).standardizedFileURL
                    guard sourceURL.path.hasPrefix(canonicalRoot + "/assets/"),
                          fileManager.fileExists(atPath: sourceURL.path) else {
                        continue
                    }

                    do {
                        let primaryDest = archiveDirectoryURL.appendingPathComponent(attPath, isDirectory: false)
                        let destDir = primaryDest.deletingLastPathComponent()
                        try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)

                        let destURL = resolveArchiveCollisionFreeURL(for: primaryDest)
                        try fileManager.moveItem(at: sourceURL, to: destURL)

                        let parentRel = (attPath as NSString).deletingLastPathComponent
                        let archivedAttRelPath = parentRel.isEmpty
                            ? "\(Self.archiveRelativeRoot)/\(destURL.lastPathComponent)"
                            : "\(Self.archiveRelativeRoot)/\(parentRel)/\(destURL.lastPathComponent)"
                        archivedAttachments.append(ArchivedAttachmentMove(
                            from: attPath,
                            to: archivedAttRelPath
                        ))
                    } catch {
                        failures.append(ArchiveFailureItem(
                            originalPath: attPath,
                            reason: error.localizedDescription
                        ))
                    }
                }
            }

            let capturedIndexError = rebuildIndexCapturingError(
                taxonomy: taxonomy,
                language: language,
                indexBuilder: indexBuilder
            )

            let logEntry = ArchiveLogEntry(
                timestamp: timestamp,
                items: archivedItems,
                attachments: archivedAttachments,
                failures: failures,
                reason: reason
            )
            var capturedLogError: Error?
            do {
                try appendCleanupLogEntry(logEntry, now: timestamp)
            } catch {
                capturedLogError = error
            }

            return ArchiveRunResult(
                timestamp: timestamp,
                items: archivedItems,
                attachments: archivedAttachments,
                failures: failures,
                indexError: capturedIndexError,
                reason: reason,
                logError: capturedLogError
            )
        }
    }

    /// Restores memories and attachments archived in `run` back to their original vault locations,
    /// resetting `.expired` runs to `.normal` (removing `expires` and updating `updated`) while leaving
    /// `.manual` runs verbatim, and rebuilds the index once.
    func restoreArchivedRun(
        _ run: ArchiveRunResult,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        retentionDays: Int = MemoryImportancePolicy.defaultRetentionDays,
        indexBuilder: IndexBuilder? = nil
    ) throws -> RestoreResult {
        try restoreArchivedRun(
            run.logEntry,
            taxonomy: taxonomy,
            language: language,
            retentionDays: retentionDays,
            indexBuilder: indexBuilder
        )
    }

    /// Restores memories and attachments recorded in `entry` back to their original vault locations,
    /// resetting `.expired` (or legacy `nil`) runs to `.normal` (removing `expires` and updating `updated`)
    /// while leaving `.manual` runs verbatim, and rebuilds the index once.
    func restoreArchivedRun(
        _ entry: ArchiveLogEntry,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans,
        retentionDays: Int = MemoryImportancePolicy.defaultRetentionDays,
        indexBuilder: IndexBuilder? = nil
    ) throws -> RestoreResult {
        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)

        return try lock.withLock {
            let timestamp = self.now()
            let canonicalRoot = rootDirectory.standardizedFileURL.path
            let canonicalArchiveRoot = archiveDirectoryURL.standardizedFileURL.path
            let effectiveReason = entry.reason ?? .expired

            var restoredItems: [RestoredMemoryItem] = []
            var restoredAttachments: [ArchivedAttachmentMove] = []
            var failures: [RestoreFailureItem] = []
            var renamedAttachments: [String: String] = [:]
            var restoredHistoryKeys: [String] = []

            // Restore attachments first so any collision renames can be reflected in the restored notes' links.
            for att in entry.attachments {
                do {
                    let sourceURL = try validatedArchivedURL(
                        archivedPath: att.to,
                        canonicalArchiveRoot: canonicalArchiveRoot
                    )
                    guard fileManager.fileExists(atPath: sourceURL.path) else {
                        failures.append(RestoreFailureItem(
                            path: att.to,
                            reason: MemoryTrashError.notFound(att.to).localizedDescription,
                            isMissing: true
                        ))
                        continue
                    }

                    let origRel = att.from.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard origRel.hasPrefix("assets/"),
                          !origRel.contains(".."),
                          !origRel.hasPrefix("/") else {
                        throw MemoryTrashError.invalidPath(att.from)
                    }
                    let primaryTarget = URL(fileURLWithPath: canonicalRoot, isDirectory: true)
                        .appendingPathComponent(origRel, isDirectory: false).standardizedFileURL // see validatedMemoryURL: avoid "/private" mismatch for not-yet-existing targets
                    guard primaryTarget.path.hasPrefix(canonicalRoot + "/assets/") else {
                        throw MemoryTrashError.invalidPath(att.from)
                    }

                    let targetDir = primaryTarget.deletingLastPathComponent()
                    try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)

                    let targetURL = resolveArchiveCollisionFreeURL(for: primaryTarget)
                    try fileManager.moveItem(at: sourceURL, to: targetURL)

                    let parentRel = (origRel as NSString).deletingLastPathComponent
                    let restoredRelPath = parentRel.isEmpty
                        ? targetURL.lastPathComponent
                        : "\(parentRel)/\(targetURL.lastPathComponent)"
                    restoredAttachments.append(ArchivedAttachmentMove(
                        from: att.to,
                        to: restoredRelPath
                    ))
                    if restoredRelPath != origRel {
                        renamedAttachments[origRel] = restoredRelPath
                    }
                } catch {
                    failures.append(RestoreFailureItem(
                        path: att.to,
                        reason: error.localizedDescription
                    ))
                }
            }

            for item in entry.items {
                do {
                    let sourceURL = try validatedArchivedURL(
                        archivedPath: item.archivedPath,
                        canonicalArchiveRoot: canonicalArchiveRoot
                    )
                    guard fileManager.fileExists(atPath: sourceURL.path) else {
                        failures.append(RestoreFailureItem(
                            path: item.archivedPath,
                            reason: MemoryTrashError.notFound(item.archivedPath).localizedDescription,
                            isMissing: true
                        ))
                        continue
                    }

                    let primaryTarget = try validatedMemoryURL(relativePath: item.originalPath)
                    let targetDir = primaryTarget.deletingLastPathComponent()
                    try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)

                    let targetURL = resolveArchiveCollisionFreeURL(for: primaryTarget)
                    try fileManager.moveItem(at: sourceURL, to: targetURL)

                    let restoredTitle: String
                    switch effectiveReason {
                    case .expired:
                        let (originalText, decodedNote, fallbackDate, _) = try readNote(at: targetURL)
                        var note = decodedNote
                        note = MemoryImportancePolicy.applying(
                            .normal,
                            to: note,
                            now: timestamp,
                            retentionDays: retentionDays,
                            timeZone: timeZone
                        )
                        note.updated = timestamp
                        if !renamedAttachments.isEmpty {
                            note.body = AttachmentLinks.rewritingAssetLinks(
                                in: note.body,
                                renames: renamedAttachments
                            )
                        }

                        let markdown = FrontMatterCodec.applying(
                            note,
                            to: originalText,
                            fallbackDate: fallbackDate,
                            timeZone: timeZone
                        )
                        try replaceFileContents(at: targetURL, with: markdown)

                        let trimmed = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        restoredTitle = trimmed.isEmpty ? item.title : trimmed

                    case .manual:
                        if !renamedAttachments.isEmpty {
                            let (originalText, decodedNote, fallbackDate, _) = try readNote(at: targetURL)
                            let updatedBody = AttachmentLinks.rewritingAssetLinks(
                                in: decodedNote.body,
                                renames: renamedAttachments
                            )
                            if updatedBody != decodedNote.body {
                                var note = decodedNote
                                note.body = updatedBody
                                let markdown = FrontMatterCodec.applying(
                                    note,
                                    to: originalText,
                                    fallbackDate: fallbackDate,
                                    timeZone: timeZone
                                )
                                try replaceFileContents(at: targetURL, with: markdown)
                            }
                        }
                        restoredTitle = item.title
                    }

                    let categoryFolder = targetDir.lastPathComponent
                    let restoredRelPath = "\(categoryFolder)/\(targetURL.lastPathComponent)"
                    if !renamedAttachments.isEmpty, let note = try? readNote(at: targetURL).note {
                        restoredHistoryKeys.append(
                            Self.historyKey(noteID: note.id, relativePath: item.originalPath)
                        )
                    }
                    restoredItems.append(RestoredMemoryItem(
                        archivedPath: item.archivedPath,
                        restoredPath: restoredRelPath,
                        title: restoredTitle
                    ))
                } catch {
                    failures.append(RestoreFailureItem(
                        path: item.archivedPath,
                        reason: error.localizedDescription
                    ))
                }
            }

            // A key shared with a memory that was not restored keeps its links: they may mean the other file.
            if !restoredHistoryKeys.isEmpty {
                let restoredPaths = Set(restoredItems.map(\.restoredPath))
                let otherKeys = Set(((try? loadAllMemories()) ?? [])
                    .filter { !restoredPaths.contains($0.relativePath) }
                    .map { Self.historyKey(noteID: $0.note.id, relativePath: $0.relativePath).lowercased() })
                for key in restoredHistoryKeys where !otherKeys.contains(key.lowercased()) {
                    rewriteHistoryAssetLinks(key: key, renames: renamedAttachments)
                }
            }

            let capturedIndexError = rebuildIndexCapturingError(
                taxonomy: taxonomy,
                language: language,
                indexBuilder: indexBuilder
            )

            return RestoreResult(
                items: restoredItems,
                attachments: restoredAttachments,
                failures: failures,
                indexError: capturedIndexError
            )
        }
    }

    // MARK: - Private Helpers

    private func validatedArchivedURL(archivedPath: String, canonicalArchiveRoot: String) throws -> URL {
        let rel = archivedPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard rel.hasPrefix("\(Self.archiveRelativeRoot)/"),
              !rel.hasPrefix("/"),
              !rel.split(separator: "/").contains("..") else {
            throw MemoryTrashError.invalidPath(archivedPath)
        }
        let url = rootDirectory.appendingPathComponent(rel, isDirectory: false).standardizedFileURL
        guard url.path.hasPrefix(canonicalArchiveRoot + "/") else {
            throw MemoryTrashError.invalidPath(archivedPath)
        }
        return url
    }

    private func resolveArchiveCollisionFreeURL(for targetURL: URL) -> URL {
        if !fileManager.fileExists(atPath: targetURL.path) {
            return targetURL
        }
        let dir = targetURL.deletingLastPathComponent()
        let ext = targetURL.pathExtension
        let stem = ext.isEmpty
            ? targetURL.lastPathComponent
            : targetURL.deletingPathExtension().lastPathComponent

        var counter = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName, isDirectory: false)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }

    private func appendCleanupLogEntry(_ entry: ArchiveLogEntry, now timestamp: Date) throws {
        let metaDir = cleanupLogFileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: metaDir, withIntermediateDirectories: true)

        var existing: [ArchiveLogEntry] = []
        if fileManager.fileExists(atPath: cleanupLogFileURL.path) {
            do {
                existing = try loadCleanupLog()
            } catch {
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = timeZone
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                let stamp = formatter.string(from: timestamp)
                let primaryBackupURL = metaDir.appendingPathComponent(
                    "cleanup-log.corrupt-\(stamp).json",
                    isDirectory: false
                )
                let backupURL = resolveArchiveCollisionFreeURL(for: primaryBackupURL)
                try fileManager.moveItem(at: cleanupLogFileURL, to: backupURL)
                existing = []
            }
        }

        existing.append(entry)
        if existing.count > Self.maxCleanupLogEntries {
            existing = Array(existing.suffix(Self.maxCleanupLogEntries))
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(existing)
        try data.write(to: cleanupLogFileURL, options: .atomic)
    }
}
