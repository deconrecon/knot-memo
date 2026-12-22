import Foundation
import KnotCore
import Testing

@Suite("MemorySearch")
struct MemorySearchTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDate(day: Int, hour: Int) -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = 2026
        c.month = 12
        c.day = day
        c.hour = hour
        c.minute = 0
        c.second = 0
        return c.date!
    }

    private func saveSample(
        root: URL,
        date: Date,
        title: String,
        category: String,
        tags: [String] = [],
        summary: String = "",
        body: String
    ) throws -> SavedMemoryResult {
        let store = MemoryStore(
            rootDirectory: root,
            now: { date },
            timeZone: utcPlus8,
            randomHex: { "aa11" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let draft = MemoryDraft(
            title: title,
            category: category,
            tags: tags,
            summary: summary,
            body: body,
            rawInput: "",
            status: .organized,
            model: "sample-model"
        )
        return try store.save(draft: draft, taxonomy: taxonomy, includeRawRecord: false)
    }

    @Test("Matches two-character Chinese substrings and multi-term AND queries case-insensitively")
    func chineseTwoCharAndMultiTermMatching() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 10),
            title: "下周三预约",
            category: "生活",
            tags: ["日程"],
            summary: "下周三下午三点去诊所洗牙",
            body: "2026-12-23 下午三点去牙科诊所洗牙，记得带医保卡。"
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 11),
            title: "Swift 并发说明",
            category: "研发",
            tags: ["Swift", "Gateway"],
            summary: "本地网关超时配置",
            body: "Swift client uses timeout 120s for Gateway requests."
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 12),
            title: "仅含 Swift 的笔记",
            category: "研发",
            tags: ["Swift"],
            summary: "没有提到网关",
            body: "只讨论语言特性。"
        )

        let searcher: any MemorySearching = MemorySearch(rootDirectory: root)

        // Two-character Chinese substring match ("洗牙")
        let dental = try searcher.search(query: "洗牙")
        #expect(dental.count == 1)
        #expect(dental[0].title == "下周三预约")
        #expect(dental[0].category == "生活")
        #expect(dental[0].tags == ["日程"])
        #expect(dental[0].snippet.contains("洗牙"))

        // Multi-term AND + case-insensitive ("swift gateway")
        let both = try searcher.search(query: "swift GATEWAY")
        #expect(both.count == 1)
        #expect(both[0].title == "Swift 并发说明")

        // Missing one term in AND query returns empty
        let noMatch = try searcher.search(query: "洗牙 网关")
        #expect(noMatch.isEmpty)
    }

    @Test("Ranks matches by weight (title > tags > summary > body) and breaks ties by newest created date")
    func weightOrderingAndRecencyTieBreak() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let baseDate = makeDate(day: 10, hour: 9)

        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 12),
            title: "普通记录",
            category: "研发",
            tags: ["其他"],
            summary: "普通摘要",
            body: "这里在正文里提到了核心关键词：索引策略。"
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 14, hour: 12),
            title: "另一条记录",
            category: "研发",
            tags: ["其他"],
            summary: "摘要提到索引策略",
            body: "正文不包含该词。"
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 13, hour: 12),
            title: "标签命中记录",
            category: "研发",
            tags: ["索引策略"],
            summary: "无",
            body: "正文不含。"
        )
        _ = try saveSample(
            root: root,
            date: baseDate,
            title: "索引策略设计",
            category: "研发",
            tags: ["笔记"],
            summary: "无",
            body: "正文不含。"
        )

        let searcher = MemorySearch(rootDirectory: root)
        let ranked = try searcher.search(query: "索引策略", limit: 10)
        #expect(ranked.map(\.title) == [
            "索引策略设计",
            "标签命中记录",
            "另一条记录",
            "普通记录",
        ])

        // Same score tie-breaking: newer created date comes first
        let tieRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tieRoot) }

        _ = try saveSample(
            root: tieRoot,
            date: makeDate(day: 10, hour: 8),
            title: "旧记录",
            category: "工作",
            body: "包含相同的检索词：排查步骤。"
        )
        _ = try saveSample(
            root: tieRoot,
            date: makeDate(day: 16, hour: 18),
            title: "新记录",
            category: "工作",
            body: "包含相同的检索词：排查步骤。"
        )

        let tieResults = try MemorySearch(rootDirectory: tieRoot).search(query: "排查步骤", limit: 10)
        #expect(tieResults.map(\.title) == ["新记录", "旧记录"])
    }

    @Test("Filters by category, enforces limit, and excludes INDEX.md, AGENTS.md, and .knot/ files")
    func categoryFilterAndExcludedFiles() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 10),
            title: "工作里的配置",
            category: "工作",
            body: "特殊标记词：alpha-token"
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 11),
            title: "研发里的配置",
            category: "研发",
            body: "特殊标记词：alpha-token"
        )

        // Write INDEX.md, AGENTS.md, and a .knot/ file containing an exclusive keyword
        try "# Index\nexclusive-index-only-term".write(
            to: root.appendingPathComponent("INDEX.md"),
            atomically: true,
            encoding: .utf8
        )
        try "# Agents\nexclusive-agents-only-term".write(
            to: root.appendingPathComponent("AGENTS.md"),
            atomically: true,
            encoding: .utf8
        )
        let dotKnot = root.appendingPathComponent(".knot", isDirectory: true)
        try FileManager.default.createDirectory(at: dotKnot, withIntermediateDirectories: true)
        try "# Internal\nexclusive-dotknot-term".write(
            to: dotKnot.appendingPathComponent("internal.md"),
            atomically: true,
            encoding: .utf8
        )

        let searcher = MemorySearch(rootDirectory: root)

        let filtered = try searcher.search(query: "alpha-token", limit: 10, category: "工作")
        #expect(filtered.count == 1)
        #expect(filtered[0].category == "工作")

        let limited = try searcher.search(query: "alpha-token", limit: 1)
        #expect(limited.count == 1)

        #expect(try searcher.search(query: "exclusive-index-only-term").isEmpty)
        #expect(try searcher.search(query: "exclusive-agents-only-term").isEmpty)
        #expect(try searcher.search(query: "exclusive-dotknot-term").isEmpty)
    }

    @Test("Extracts snippets with ~40 characters around the match and adds ellipsis only when truncated")
    func snippetTruncation() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let before = String(repeating: "前", count: 60)
        let after = String(repeating: "后", count: 60)
        let longBody = "\(before)洗牙预约\(after)"

        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 10),
            title: "长正文记录",
            category: "生活",
            body: longBody
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 11),
            title: "短正文记录",
            category: "生活",
            body: "短文本包含关键词咖啡豆。"
        )

        let searcher = MemorySearch(rootDirectory: root)

        let longHits = try searcher.search(query: "洗牙")
        #expect(longHits.count == 1)
        let longSnippet = longHits[0].snippet
        #expect(longSnippet.hasPrefix("…"))
        #expect(longSnippet.hasSuffix("…"))
        #expect(longSnippet.contains("洗牙"))
        // 40 chars before + 2 chars match + 40 chars after + 2 ellipsis = 84 chars
        #expect(longSnippet.count >= 80 && longSnippet.count <= 90)

        let shortHits = try searcher.search(query: "咖啡豆")
        #expect(shortHits.count == 1)
        #expect(shortHits[0].snippet == "短文本包含关键词咖啡豆。")
        #expect(!shortHits[0].snippet.contains("…"))
    }

    @Test("In-memory search(_:in:) matches disk-backed search(_:) identically across queries, categories, and limits")
    func snapshotSearchMatchesDiskSearch() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 15),
            title: "2026-12-23 洗牙",
            category: "生活",
            tags: ["牙医", "日程"],
            summary: "下周三下午三点诊所洗牙",
            body: "预约了市中心诊所洗牙，提前十分钟到。"
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 14, hour: 10),
            title: "洗牙后注意事项",
            category: "生活",
            tags: ["健康"],
            summary: "洗牙后少喝咖啡",
            body: "两天内避免深色饮品。"
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 13, hour: 9),
            title: "Gateway Timeout Notes",
            category: "研发",
            tags: ["Swift", "Network"],
            summary: "Local gateway retry rules",
            body: "Use 120s timeout for Local Gateway requests."
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 12, hour: 8),
            title: "项目周会记录",
            category: "工作",
            tags: ["周会"],
            summary: "本周排期与风险",
            body: "讨论了洗牙福利报销流程和下周交付节点。"
        )

        let store = MemoryStore(rootDirectory: root)
        let entries = try store.loadAllMemories()
        let searcher = MemorySearch(store: store)

        let queries: [MemorySearchQuery] = [
            MemorySearchQuery(text: "洗牙", limit: 50, category: nil),
            MemorySearchQuery(text: "洗牙", limit: 1, category: nil),
            MemorySearchQuery(text: "洗牙", limit: 50, category: "生活"),
            MemorySearchQuery(text: "洗牙", limit: 50, category: "工作"),
            MemorySearchQuery(text: "gateway SWIFT", limit: 10, category: nil),
            MemorySearchQuery(text: "LOCAL timeout", limit: 10, category: "研发"),
            MemorySearchQuery(text: "不存在的词", limit: 10, category: nil),
            MemorySearchQuery(text: "   ", limit: 10, category: nil),
        ]

        for query in queries {
            let fromDisk = try searcher.search(query)
            let fromSnapshot = searcher.search(query, in: entries)
            #expect(fromSnapshot == fromDisk)
        }

        // Verify Chinese 2-char and English case-insensitive matches explicitly on snapshot
        let dentalHits = searcher.search(MemorySearchQuery(text: "洗牙", limit: 50), in: entries)
        #expect(dentalHits.count == 3)
        #expect(dentalHits[0].title == "2026-12-23 洗牙")

        let englishHits = searcher.search(MemorySearchQuery(text: "gAtEwAy sWiFt", limit: 50), in: entries)
        #expect(englishHits.count == 1)
        #expect(englishHits[0].title == "Gateway Timeout Notes")
    }

    @Test("recent(limit:category:in:) orders newest-first, filters by category, caps count, and builds fallback snippets")
    func recentSortingCategoryLimitAndFallbackSnippet() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let longBodyFirstLine = String(repeating: "甲", count: 95)

        _ = try saveSample(
            root: root,
            date: makeDate(day: 10, hour: 9),
            title: "最早的工作记录",
            category: "工作",
            summary: "带摘要的记录",
            body: "正文第一行"
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 12, hour: 12),
            title: "无摘要空行开头",
            category: "研发",
            summary: "",
            body: "\n   \n   正文首行非空内容\n第二行内容"
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 14, hour: 15),
            title: "超长正文首行截断",
            category: "研发",
            summary: "",
            body: "\(longBodyFirstLine)\n第二行"
        )
        _ = try saveSample(
            root: root,
            date: makeDate(day: 15, hour: 18),
            title: "最新的生活记录",
            category: "生活",
            summary: "最新一条摘要",
            body: "正文"
        )

        let store = MemoryStore(rootDirectory: root)
        let entries = try store.loadAllMemories()
        let searcher = MemorySearch(store: store)

        // Ordering newest-first & limit cap
        let topTwo = searcher.recent(limit: 2, category: nil, in: entries)
        #expect(topTwo.map(\.title) == ["最新的生活记录", "超长正文首行截断"])

        // Category filtering
        let devOnly = searcher.recent(limit: 8, category: "研发", in: entries)
        #expect(devOnly.map(\.title) == ["超长正文首行截断", "无摘要空行开头"])

        // Summary empty falls back to first non-empty body line
        #expect(devOnly[1].snippet == "正文首行非空内容")

        // Truncated to <= 80 chars with ellipsis
        #expect(devOnly[0].snippet.count <= 80)
        #expect(devOnly[0].snippet.hasSuffix("…"))

        // Summary present uses summary verbatim
        let allRecent = searcher.recent(limit: 8, category: nil, in: entries)
        #expect(allRecent.first?.snippet == "最新一条摘要")
        #expect(allRecent.last?.snippet == "带摘要的记录")

        // Non-positive limit returns empty
        #expect(searcher.recent(limit: 0, category: nil, in: entries).isEmpty)
    }

    @Test("Find mode L10n keys have both Chinese and English text")
    func findModeL10nKeysPresent() {
        let keys: [L10n] = [
            .modeFind,
            .findSearchPlaceholder,
            .findResultCount,
            .findRecentCount,
            .findCategoryAll,
            .findMetaCreatedAt,
            .findActionOpen,
            .findActionCopyBody,
            .findActionCopyPath,
            .findActionBackToCapture,
            .findCreateNoteAction,
            .findEmptyVaultMessage,
            .findEmptyCategoryMessage,
            .findNoRootDirectoryMessage,
            .findCopiedBody,
            .findCopiedPath,
            .findLoadFailed,
        ]
        for key in keys {
            #expect(!key.text(.zhHans).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!key.text(.en).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @Test("Search ranking and limit truncation match full sorted results, and loadAllMemories uses folder name for category")
    func searchTruncationConsistencyAndFolderCategoryOverride() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        // Create 10 entries with varied scores and timestamps
        for idx in 1...10 {
            let isTitleMatch = idx % 3 == 0
            let isTagMatch = idx % 2 == 0
            _ = try saveSample(
                root: root,
                date: makeDate(day: idx, hour: 10),
                title: isTitleMatch ? "缓存策略 \(idx)" : "普通标题 \(idx)",
                category: "研发",
                tags: isTagMatch ? ["缓存策略"] : ["常规"],
                summary: "摘要 \(idx)",
                body: "正文提到缓存策略用于测试排序与截断 \(idx)。"
            )
        }

        let store = MemoryStore(rootDirectory: root)
        let entries = try store.loadAllMemories()
        let full = MemorySearch.search(MemorySearchQuery(text: "缓存策略", limit: 100), in: entries)
        let top4 = MemorySearch.search(MemorySearchQuery(text: "缓存策略", limit: 4), in: entries)
        #expect(full.count == 10)
        #expect(top4 == Array(full.prefix(4)))

        // Move a file whose frontmatter says `category: 工作` into folder `研发`
        let devDir = root.appendingPathComponent("研发", isDirectory: true)
        let movedURL = devDir.appendingPathComponent("跨目录移动.md", isDirectory: false)
        let staleContent = """
        ---
        id: knot-20261215-100000-move
        title: 跨目录移动的笔记
        category: 工作
        tags: []
        summary: 测试目录优先
        created: 2026-12-15T10:00:00+08:00
        updated: 2026-12-15T10:00:00+08:00
        status: organized
        source: knot
        ---

        正文。
        """ + "\n"
        try staleContent.write(to: movedURL, atomically: true, encoding: .utf8)

        let reloaded = try store.loadAllMemories()
        let movedEntry = try #require(reloaded.first { $0.relativePath == "研发/跨目录移动.md" })
        #expect(movedEntry.categoryFolder == "研发")
        #expect(movedEntry.note.category == "研发")
        // File on disk must not be modified by loadAllMemories
        #expect(try String(contentsOf: movedURL, encoding: .utf8) == staleContent)
    }
}
