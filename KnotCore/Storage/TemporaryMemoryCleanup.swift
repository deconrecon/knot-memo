import Foundation

/// Pure planner that selects expired temporary (`low`) memories eligible for archiving
/// while protecting entries with open tasks, future due dates, incoming references, or active edits.
///
/// Note on iCloud placeholders: undownloaded iCloud placeholder files are hidden files prefixed with `.`
/// (e.g. `.2026-12-15-note.md.icloud`), which `MemoryStore.loadAllMemories()` already skips via
/// `[.skipsHiddenFiles]`, so they never enter `entries` and cannot be archived by mistake.
public enum TemporaryMemoryCleanup {
    public static let confirmationThreshold = 5

    public enum ProtectionReason: String, Codable, Equatable, Hashable, Sendable {
        case openTasks
        case futureDue
        case referenced
        case excluded
    }

    public struct ProtectedEntry: Equatable, Sendable {
        public let entry: StoredMemoryEntry
        public let reason: ProtectionReason

        public init(entry: StoredMemoryEntry, reason: ProtectionReason) {
            self.entry = entry
            self.reason = reason
        }
    }

    public struct CleanupPlan: Equatable, Sendable {
        public let due: [StoredMemoryEntry]
        public let protected: [ProtectedEntry]

        public var requiresConfirmation: Bool {
            due.count >= TemporaryMemoryCleanup.confirmationThreshold
        }

        public init(due: [StoredMemoryEntry], protected: [ProtectedEntry]) {
            self.due = due
            self.protected = protected
        }
    }

    /// Evaluates `entries` against `today` (`yyyy-MM-dd`) and returns expired entries split into
    /// archivable `due` items and `protected` items with their protection reason.
    public static func plan(
        entries: [StoredMemoryEntry],
        today: String,
        excludedPaths: Set<String> = []
    ) -> CleanupPlan {
        guard let canonicalToday = MemoryImportancePolicy.canonicalDateString(today) else {
            return CleanupPlan(due: [], protected: [])
        }

        var candidates: [StoredMemoryEntry] = []
        var nonCandidateBodies: [String] = []

        for entry in entries {
            if MemoryImportancePolicy.isExpired(entry.note, today: canonicalToday) {
                candidates.append(entry)
            } else {
                nonCandidateBodies.append(entry.note.body)
            }
        }

        var due: [StoredMemoryEntry] = []
        var protected: [ProtectedEntry] = []

        for candidate in candidates {
            let tasks = MemoryTasks.parse(body: candidate.note.body)
            if tasks.contains(where: { !$0.isDone }) {
                protected.append(ProtectedEntry(entry: candidate, reason: .openTasks))
                continue
            }

            if tasks.contains(where: { task in
                guard let dueDate = task.due.flatMap(MemoryImportancePolicy.canonicalDateString) else {
                    return false
                }
                return dueDate > canonicalToday
            }) {
                protected.append(ProtectedEntry(entry: candidate, reason: .futureDue))
                continue
            }

            if isReferenced(candidate, in: nonCandidateBodies) {
                protected.append(ProtectedEntry(entry: candidate, reason: .referenced))
                continue
            }

            if excludedPaths.contains(candidate.relativePath) {
                protected.append(ProtectedEntry(entry: candidate, reason: .excluded))
                continue
            }

            due.append(candidate)
        }

        return CleanupPlan(due: due, protected: protected)
    }

    private static func isReferenced(_ entry: StoredMemoryEntry, in otherBodies: [String]) -> Bool {
        let relativePath = entry.relativePath
        let fileName = (relativePath as NSString).lastPathComponent
        guard !fileName.isEmpty else { return false }

        let stem: String
        if fileName.lowercased().hasSuffix(".md") {
            stem = String(fileName.dropLast(3))
        } else {
            stem = fileName
        }

        var needles: [String] = []
        if !stem.isEmpty {
            needles.append("[[\(stem)]]")
            needles.append("[[\(stem)|")
        }
        if !relativePath.isEmpty {
            needles.append(relativePath)
            let encodedRel = relativePath.replacingOccurrences(of: " ", with: "%20")
            if encodedRel != relativePath {
                needles.append(encodedRel)
            }
        }
        needles.append(fileName)
        let encodedFile = fileName.replacingOccurrences(of: " ", with: "%20")
        if encodedFile != fileName {
            needles.append(encodedFile)
        }

        return otherBodies.contains { body in
            needles.contains { needle in
                body.contains(needle)
            }
        }
    }
}
