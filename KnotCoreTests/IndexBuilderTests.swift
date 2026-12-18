import Foundation
import KnotCore
import Testing

@Suite("IndexBuilder")
struct IndexBuilderTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-idx-\(UUID().uuidString)", isDirectory: true)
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

    @Test("Rebuilds INDEX.md grouped by category and sorted newest to oldest")
    func rebuildIndexFormatAndOrdering() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        let olderStore = MemoryStore(rootDirectory: root, now: { makeDate(day: 10, hour: 9) }, timeZone: utcPlus8, randomHex: { "0001" })
        let newerStore = MemoryStore(rootDirectory: root, now: { makeDate(day: 15, hour: 18) }, timeZone: utcPlus8, randomHex: { "0002" })
        let inboxStore = MemoryStore(rootDirectory: root, now: { makeDate(day: 14, hour: 12) }, timeZone: utcPlus8, randomHex: { "0003" })

        _ = try olderStore.save(
            draft: MemoryDraft(
                title: "旧条目",
                category: "工作",
                tags: ["周会"],
                summary: "上周会议记录",
                body: "旧内容",
                rawInput: "旧内容"
            ),
            taxonomy: taxonomy
        )
        _ = try newerStore.save(
            draft: MemoryDraft(
                title: "新条目",
                category: "工作",
                tags: ["本地模型", "网关"],
                summary: "端口分工说明",
                body: "新内容",
                rawInput: "新内容"
            ),
            taxonomy: taxonomy
        )
        _ = try inboxStore.save(
            draft: MemoryDraft(
                title: "待整理事项",
                category: "收件箱",
                tags: [],
                summary: "随手记下",
                body: "内容",
                rawInput: "内容",
                status: .raw
            ),
            taxonomy: taxonomy
        )

        let builder = IndexBuilder(rootDirectory: root, timeZone: utcPlus8)
        try builder.rebuildAll(store: newerStore, taxonomy: taxonomy)

        let indexText = try String(contentsOf: builder.indexFileURL, encoding: .utf8)
        #expect(indexText.contains("## 工作"))
        #expect(indexText.contains("## 收件箱"))
        #expect(indexText.contains("- 2026-12-15 [新条目](工作/新条目.md) #本地模型 #网关 — 端口分工说明"))
        #expect(indexText.contains("- 2026-12-10 [旧条目](工作/旧条目.md) #周会 — 上周会议记录"))
        #expect(indexText.contains("- 2026-12-14 [待整理事项](收件箱/待整理事项.md) — 随手记下"))

        // Verify newest comes before oldest inside 工作
        let newerRange = try #require(indexText.range(of: "新条目"))
        let olderRange = try #require(indexText.range(of: "旧条目"))
        #expect(newerRange.lowerBound < olderRange.lowerBound)

        // Verify taxonomy ordering: 工作 appears before 收件箱
        let workRange = try #require(indexText.range(of: "## 工作"))
        let inboxRange = try #require(indexText.range(of: "## 收件箱"))
        #expect(workRange.lowerBound < inboxRange.lowerBound)
    }

    @Test("Creates AGENTS.md when missing and preserves user text outside marker block on update")
    func agentsMarkerPreservation() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let builder = IndexBuilder(rootDirectory: root, timeZone: utcPlus8)
        var taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        // 1. File does not exist -> creates with markers and key documentation
        try builder.updateAgentsFile(taxonomy: taxonomy)
        let created = try String(contentsOf: builder.agentsFileURL, encoding: .utf8)
        #expect(created.contains(IndexBuilder.beginMarker))
        #expect(created.contains(IndexBuilder.endMarker))
        #expect(created.contains("INDEX.md"))
        #expect(!created.contains("privacy"))
        #expect(created.contains("status"))
        #expect(created.contains("model"))
        #expect(created.contains("默认只读"))
        #expect(created.contains("<类目>/标题.md"))
        #expect(!created.contains("YYYY-MM-DD-标题.md"))

        // 2. Add user text before and after markers, then update taxonomy
        let userPrefix = "# 我的自定义前置说明\n\n不要动这里。\n\n"
        let userSuffix = "\n\n## 我的自定义附录\n- 保留此条目\n"
        let customized = userPrefix + created.trimmingCharacters(in: .whitespacesAndNewlines) + userSuffix
        try customized.write(to: builder.agentsFileURL, atomically: true, encoding: .utf8)

        try taxonomy.addCategory(name: "读书", description: "书籍摘录")
        try builder.updateAgentsFile(taxonomy: taxonomy)

        let updated = try String(contentsOf: builder.agentsFileURL, encoding: .utf8)
        #expect(updated.hasPrefix(userPrefix))
        #expect(updated.hasSuffix(userSuffix))
        #expect(updated.contains("`读书/`：书籍摘录"))
    }

    @Test("Preserves pre-existing AGENTS.md without markers by appending managed block")
    func agentsWithoutExistingMarkers() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let builder = IndexBuilder(rootDirectory: root, timeZone: utcPlus8)
        let existing = "# Existing Vault Notes\nKeep all of this."
        try existing.write(to: builder.agentsFileURL, atomically: true, encoding: .utf8)

        try builder.updateAgentsFile(taxonomy: Taxonomy.defaultTaxonomy(for: .zhHans))
        let merged = try String(contentsOf: builder.agentsFileURL, encoding: .utf8)
        #expect(merged.hasPrefix(existing))
        #expect(merged.contains(IndexBuilder.beginMarker))
        #expect(merged.contains(IndexBuilder.endMarker))
    }

    @Test("Renders INDEX.md and AGENTS.md headings in English when language is English")
    func englishHeadingsForIndexAndAgents() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .en)
        let store = MemoryStore(rootDirectory: root, now: { makeDate(day: 15, hour: 10) }, timeZone: utcPlus8, randomHex: { "1111" })
        let builder = IndexBuilder(rootDirectory: root, timeZone: utcPlus8)

        // Empty vault in English
        try builder.rebuildAll(store: store, taxonomy: taxonomy, language: .en)
        let emptyIndex = try String(contentsOf: builder.indexFileURL, encoding: .utf8)
        #expect(emptyIndex.contains("# Memory Index (INDEX)"))
        #expect(emptyIndex.contains("_No memories yet._"))
        #expect(!emptyIndex.contains("# 记忆索引"))

        let agents = try String(contentsOf: builder.agentsFileURL, encoding: .utf8)
        #expect(agents.contains("# Knot Memory Vault Guide"))
    }
}
