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
        var referrers: [ReferrerSnapshot] = []

        for entry in entries {
            if MemoryImportancePolicy.isExpired(entry.note, today: canonicalToday) {
                candidates.append(entry)
            } else {
                referrers.append(ReferrerSnapshot(entry: entry))
            }
        }

        var protectedByPath: [String: ProtectionReason] = [:]
        var remaining: [StoredMemoryEntry] = []

        // Pass 1: openTasks and futureDue protections.
        for candidate in candidates {
            let tasks = MemoryTasks.parse(body: candidate.note.body)
            if tasks.contains(where: { !$0.isDone }) {
                protectedByPath[candidate.relativePath] = .openTasks
                referrers.append(ReferrerSnapshot(entry: candidate))
                continue
            }

            if tasks.contains(where: { task in
                guard let dueDate = task.due.flatMap(MemoryImportancePolicy.canonicalDateString) else {
                    return false
                }
                return dueDate > canonicalToday
            }) {
                protectedByPath[candidate.relativePath] = .futureDue
                referrers.append(ReferrerSnapshot(entry: candidate))
                continue
            }

            remaining.append(candidate)
        }

        // Pass 2: direct reference protection from non-expired and task-protected entries,
        // preserving `.referenced` precedence over `.excluded`.
        var afterDirectRef: [StoredMemoryEntry] = []
        for candidate in remaining {
            if isReferenced(candidate, in: referrers) {
                protectedByPath[candidate.relativePath] = .referenced
                referrers.append(ReferrerSnapshot(entry: candidate))
            } else {
                afterDirectRef.append(candidate)
            }
        }

        // Pass 3: excluded entries (e.g. currently being edited) also become active referrers.
        var unguarded: [StoredMemoryEntry] = []
        for candidate in afterDirectRef {
            if excludedPaths.contains(candidate.relativePath) {
                protectedByPath[candidate.relativePath] = .excluded
                referrers.append(ReferrerSnapshot(entry: candidate))
            } else {
                unguarded.append(candidate)
            }
        }

        // Pass 4: fixed-point transitive reference propagation until no new entries are protected.
        var changed = true
        while changed && !unguarded.isEmpty {
            changed = false
            var nextUnguarded: [StoredMemoryEntry] = []
            for candidate in unguarded {
                if isReferenced(candidate, in: referrers) {
                    protectedByPath[candidate.relativePath] = .referenced
                    referrers.append(ReferrerSnapshot(entry: candidate))
                    changed = true
                } else {
                    nextUnguarded.append(candidate)
                }
            }
            unguarded = nextUnguarded
        }

        // Preserve original candidate order in `due` and `protected`.
        var due: [StoredMemoryEntry] = []
        var protected: [ProtectedEntry] = []
        for candidate in candidates {
            if let reason = protectedByPath[candidate.relativePath] {
                protected.append(ProtectedEntry(entry: candidate, reason: reason))
            } else {
                due.append(candidate)
            }
        }

        return CleanupPlan(due: due, protected: protected)
    }

    private struct ReferrerSnapshot {
        let combinedText: String
        let normalizedTargets: Set<String>

        init(entry: StoredMemoryEntry) {
            let combined: String
            if entry.frontMatterText.isEmpty {
                combined = entry.note.body
            } else {
                combined = entry.frontMatterText + "\n" + entry.note.body
            }
            self.combinedText = combined
            self.normalizedTargets = Set(
                AttachmentLinks.allNormalizedLinkTargets(in: combined).map { $0.lowercased() }
            )
        }
    }

    private static func isReferenced(_ entry: StoredMemoryEntry, in referrers: [ReferrerSnapshot]) -> Bool {
        let relativePath = entry.relativePath
        let fileName = (relativePath as NSString).lastPathComponent
        guard !fileName.isEmpty else { return false }

        let stem: String
        if fileName.lowercased().hasSuffix(".md") {
            stem = String(fileName.dropLast(3))
        } else {
            stem = fileName
        }

        let relLower = relativePath.lowercased()
        let relNoExtLower = relLower.hasSuffix(".md") ? String(relLower.dropLast(3)) : relLower
        let fileNameLower = fileName.lowercased()
        let stemLower = stem.lowercased()

        // Fallback literal needles (matched with a non-word leading boundary).
        var literalNeedles: [String] = []
        var seenNeedles: Set<String> = []
        func addNeedle(_ value: String) {
            guard !value.isEmpty, seenNeedles.insert(value).inserted else { return }
            literalNeedles.append(value)
        }
        addNeedle(relativePath)
        addNeedle(relativePath.replacingOccurrences(of: " ", with: "%20"))
        addNeedle(AttachmentLinks.encodePath(relativePath))
        addNeedle(fileName)
        addNeedle(fileName.replacingOccurrences(of: " ", with: "%20"))
        addNeedle(AttachmentLinks.encodePath(fileName))

        for referrer in referrers {
            for target in referrer.normalizedTargets {
                if target == relLower
                    || target == relNoExtLower
                    || target == fileNameLower
                    || target == stemLower
                    || relLower.hasSuffix("/" + target)
                    || relNoExtLower.hasSuffix("/" + target) {
                    return true
                }
            }
            for needle in literalNeedles {
                if containsWithLeadingBoundary(needle, in: referrer.combinedText) {
                    return true
                }
            }
        }
        return false
    }

    private static func containsWithLeadingBoundary(_ needle: String, in text: String) -> Bool {
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: needle, range: searchStart..<text.endIndex) {
            if range.lowerBound == text.startIndex {
                return true
            }
            let prev = text[text.index(before: range.lowerBound)]
            if !prev.isLetter && !prev.isNumber {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }
}
