import Foundation

public struct MemorySearchQuery: Equatable, Sendable {
    public var text: String
    public var limit: Int
    public var category: String?
    public var importance: MemoryImportance?

    public init(
        text: String,
        limit: Int = 10,
        category: String? = nil,
        importance: MemoryImportance? = nil
    ) {
        self.text = text
        self.limit = limit
        self.category = category
        self.importance = importance
    }
}

public struct MemorySearchResult: Equatable, Sendable {
    public let relativePath: String
    public let title: String
    public let category: String
    public let tags: [String]
    public let summary: String
    public let created: Date
    public let snippet: String
    public let score: Int
    public let importance: MemoryImportance
    public let expires: String?

    public init(
        relativePath: String,
        title: String,
        category: String,
        tags: [String],
        summary: String,
        created: Date,
        snippet: String,
        score: Int = 0,
        importance: MemoryImportance = .normal,
        expires: String? = nil
    ) {
        self.relativePath = relativePath
        self.title = title
        self.category = category
        self.tags = tags
        self.summary = summary
        self.created = created
        self.snippet = snippet
        self.score = score
        self.importance = importance
        self.expires = expires
    }
}

/// Abstract search interface so callers are decoupled from the underlying index implementation
/// (linear scan today, SQLite FTS5 or hybrid index later).
public protocol MemorySearching: Sendable {
    func search(_ query: MemorySearchQuery) throws -> [MemorySearchResult]
}

public extension MemorySearching {
    func search(
        query: String,
        limit: Int = 10,
        category: String? = nil,
        importance: MemoryImportance? = nil
    ) throws -> [MemorySearchResult] {
        try search(MemorySearchQuery(
            text: query,
            limit: limit,
            category: category,
            importance: importance
        ))
    }
}

/// Linear in-memory search over Markdown memories loaded via `MemoryStore.loadAllMemories()`.
public final class MemorySearch: MemorySearching, @unchecked Sendable {
    public static let titleWeight = 100
    public static let tagWeight = 40
    public static let summaryWeight = 20
    public static let bodyWeight = 10
    public static let defaultSnippetRadius = 40
    public static let recentSnippetMaxLength = 80

    private let store: MemoryStore
    private let snippetRadius: Int

    public init(store: MemoryStore, snippetRadius: Int = MemorySearch.defaultSnippetRadius) {
        self.store = store
        self.snippetRadius = max(1, snippetRadius)
    }

    public convenience init(
        rootDirectory: URL,
        snippetRadius: Int = MemorySearch.defaultSnippetRadius
    ) {
        self.init(store: MemoryStore(rootDirectory: rootDirectory), snippetRadius: snippetRadius)
    }

    public func search(_ query: MemorySearchQuery) throws -> [MemorySearchResult] {
        guard query.limit > 0 else { return [] }

        let terms = Self.tokenize(query.text)
        guard !terms.isEmpty else { return [] }

        let entries = try store.loadAllMemories()
        return search(query, in: entries)
    }

    /// Searches over an already-loaded in-memory snapshot of `StoredMemoryEntry`.
    public func search(
        _ query: MemorySearchQuery,
        in entries: [StoredMemoryEntry]
    ) -> [MemorySearchResult] {
        Self.search(query, in: entries, snippetRadius: snippetRadius)
    }

    /// Returns up to `limit` most recently created memories from `entries`, optionally filtered by `category` and `importance`.
    public func recent(
        limit: Int,
        category: String? = nil,
        importance: MemoryImportance? = nil,
        in entries: [StoredMemoryEntry]
    ) -> [MemorySearchResult] {
        Self.recent(limit: limit, category: category, importance: importance, in: entries)
    }

    /// Static in-memory search over `entries` (no disk I/O).
    public static func search(
        _ query: MemorySearchQuery,
        in entries: [StoredMemoryEntry],
        snippetRadius: Int = MemorySearch.defaultSnippetRadius
    ) -> [MemorySearchResult] {
        guard query.limit > 0 else { return [] }

        let terms = tokenize(query.text)
        guard !terms.isEmpty else { return [] }

        let radius = snippetRadius
        let categoryFilter = normalizedCategoryFilter(query.category)

        struct ScoredCandidate {
            let entry: StoredMemoryEntry
            let score: Int
            let importance: MemoryImportance
        }

        var candidates: [ScoredCandidate] = []
        candidates.reserveCapacity(min(entries.count, query.limit))

        for entry in entries {
            guard isSearchableRelativePath(entry.relativePath) else {
                continue
            }

            if let filter = categoryFilter, !matchesCategory(entry: entry, filter: filter) {
                continue
            }

            let noteImportance = entry.note.importance
            if let importanceFilter = query.importance, noteImportance != importanceFilter {
                continue
            }

            guard let baseScore = score(entry: entry, terms: terms) else {
                continue
            }

            let weightedScore = baseScore * noteImportance.searchMultiplierPercent / 100
            candidates.append(ScoredCandidate(
                entry: entry,
                score: weightedScore,
                importance: noteImportance
            ))
        }

        candidates.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.importance.sortRank != rhs.importance.sortRank {
                return lhs.importance.sortRank > rhs.importance.sortRank
            }
            if lhs.entry.note.created != rhs.entry.note.created {
                return lhs.entry.note.created > rhs.entry.note.created
            }
            return lhs.entry.relativePath < rhs.entry.relativePath
        }

        let limited = candidates.prefix(query.limit)
        return limited.map { candidate in
            let entry = candidate.entry
            let snippet = makeSnippet(for: entry.note, terms: terms, radius: radius)
            return MemorySearchResult(
                relativePath: entry.relativePath,
                title: entry.note.title,
                category: entry.note.category,
                tags: entry.note.tags,
                summary: entry.note.summary,
                created: entry.note.created,
                snippet: snippet,
                score: candidate.score,
                importance: candidate.importance,
                expires: entry.note.expires
            )
        }
    }

    /// Static in-memory recent query over `entries`, sorted newest-first by `created`.
    /// Snippet uses `summary`, or the first non-empty line of `body` when `summary` is empty, capped to 80 chars.
    public static func recent(
        limit: Int,
        category: String? = nil,
        importance: MemoryImportance? = nil,
        in entries: [StoredMemoryEntry]
    ) -> [MemorySearchResult] {
        guard limit > 0 else { return [] }

        let categoryFilter = normalizedCategoryFilter(category)
        var matched: [(entry: StoredMemoryEntry, importance: MemoryImportance)] = []
        matched.reserveCapacity(min(entries.count, limit))

        for entry in entries {
            guard isSearchableRelativePath(entry.relativePath) else {
                continue
            }

            if let filter = categoryFilter, !matchesCategory(entry: entry, filter: filter) {
                continue
            }

            let noteImportance = entry.note.importance
            if let importanceFilter = importance, noteImportance != importanceFilter {
                continue
            }

            matched.append((entry: entry, importance: noteImportance))
        }

        matched.sort { lhs, rhs in
            if lhs.entry.note.created != rhs.entry.note.created {
                return lhs.entry.note.created > rhs.entry.note.created
            }
            return lhs.entry.relativePath < rhs.entry.relativePath
        }

        return matched.prefix(limit).map { item in
            let entry = item.entry
            let snippet = makeRecentSnippet(for: entry.note, maxLength: recentSnippetMaxLength)
            return MemorySearchResult(
                relativePath: entry.relativePath,
                title: entry.note.title,
                category: entry.note.category,
                tags: entry.note.tags,
                summary: entry.note.summary,
                created: entry.note.created,
                snippet: snippet,
                score: 0,
                importance: item.importance,
                expires: entry.note.expires
            )
        }
    }

    // MARK: - Helpers

    public static func tokenize(_ raw: String) -> [String] {
        let parts = raw.split(whereSeparator: { $0.isWhitespace })
        var seen: Set<String> = []
        var tokens: [String] = []
        for part in parts {
            let token = String(part)
            let lowered = token.lowercased()
            guard !lowered.isEmpty, !seen.contains(lowered) else { continue }
            seen.insert(lowered)
            tokens.append(lowered)
        }
        return tokens
    }

    private static func normalizedCategoryFilter(_ category: String?) -> String? {
        guard let raw = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private static func matchesCategory(entry: StoredMemoryEntry, filter: String) -> Bool {
        let noteCat = entry.note.category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let folderCat = entry.categoryFolder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return noteCat == filter || folderCat == filter
    }

    private static func makeRecentSnippet(for note: MemoryNote, maxLength: Int) -> String {
        let normalizedSummary = normalizeForSnippet(note.summary)
        let rawLine: String
        if !normalizedSummary.isEmpty {
            rawLine = normalizedSummary
        } else {
            let normalizedNewlines = note.body
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let firstNonEmpty = normalizedNewlines
                .components(separatedBy: "\n")
                .lazy
                .map { normalizeForSnippet($0) }
                .first(where: { !$0.isEmpty }) ?? ""
            rawLine = firstNonEmpty
        }

        guard !rawLine.isEmpty else { return "" }
        if rawLine.count <= maxLength {
            return rawLine
        }
        let prefixLen = max(1, maxLength - 1)
        return String(rawLine.prefix(prefixLen)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func isSearchableRelativePath(_ relativePath: String) -> Bool {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed == "INDEX.md" || trimmed == "AGENTS.md" {
            return false
        }
        if trimmed.hasPrefix(".knot/") || trimmed.hasPrefix(".") {
            return false
        }
        return trimmed.lowercased().hasSuffix(".md")
    }

    /// Returns the relevance score if ALL `terms` match at least one field, otherwise `nil`.
    /// Weights are chosen so that per term: title (100) > tag (40) > summary (20) > body (10).
    private static func score(entry: StoredMemoryEntry, terms: [String]) -> Int? {
        let titleLower = entry.note.title.lowercased()
        let tagsLower = entry.note.tags.map { $0.lowercased() }
        let summaryLower = entry.note.summary.lowercased()
        let bodyLower = entry.note.body.lowercased()

        var totalScore = 0
        for term in terms {
            var termScore = 0
            if titleLower.contains(term) {
                termScore += titleWeight
            }
            if tagsLower.contains(where: { $0.contains(term) }) {
                termScore += tagWeight
            }
            if summaryLower.contains(term) {
                termScore += summaryWeight
            }
            if bodyLower.contains(term) {
                termScore += bodyWeight
            }
            guard termScore > 0 else {
                return nil
            }
            totalScore += termScore
        }
        return totalScore
    }

    /// Extracts a single-line snippet of ~`radius` characters before and after the earliest match.
    static func makeSnippet(for note: MemoryNote, terms: [String], radius: Int) -> String {
        let candidates: [String] = [
            note.body,
            note.summary,
            note.title,
            note.tags.map { "#\($0)" }.joined(separator: " "),
        ]

        for rawCandidate in candidates {
            let normalized = normalizeForSnippet(rawCandidate)
            guard !normalized.isEmpty else { continue }
            if let range = earliestMatchRange(in: normalized, terms: terms) {
                return sliceSnippet(in: normalized, around: range, radius: radius)
            }
        }

        let fallback = normalizeForSnippet(note.summary.isEmpty ? note.body : note.summary)
        guard !fallback.isEmpty else { return "" }
        let maxLen = radius * 2
        if fallback.count <= maxLen {
            return fallback
        }
        return String(fallback.prefix(maxLen)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func normalizeForSnippet(_ text: String) -> String {
        let singleLine = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        let collapsed = singleLine.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func earliestMatchRange(in text: String, terms: [String]) -> Range<String.Index>? {
        var earliest: Range<String.Index>?
        for term in terms {
            if let range = text.range(of: term, options: [.caseInsensitive]) {
                if let current = earliest {
                    if range.lowerBound < current.lowerBound {
                        earliest = range
                    }
                } else {
                    earliest = range
                }
            }
        }
        return earliest
    }

    private static func sliceSnippet(
        in text: String,
        around matchRange: Range<String.Index>,
        radius: Int
    ) -> String {
        let start = text.index(matchRange.lowerBound, offsetBy: -radius, limitedBy: text.startIndex)
            ?? text.startIndex
        let end = text.index(matchRange.upperBound, offsetBy: radius, limitedBy: text.endIndex)
            ?? text.endIndex

        let rawSlice = String(text[start..<end]).trimmingCharacters(in: .whitespaces)
        let prefix = start > text.startIndex ? "…" : ""
        let suffix = end < text.endIndex ? "…" : ""
        return "\(prefix)\(rawSlice)\(suffix)"
    }
}
