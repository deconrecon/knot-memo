import Foundation
import Testing
@testable import KnotCore

@Suite("Memory history diff")
struct MemoryHistoryDiffTests {
    private func note(
        _ body: String,
        title: String = "标题",
        tags: [String] = [],
        summary: String = ""
    ) -> MemoryNote {
        var note = FrontMatterCodec.decode("")
        note.title = title
        note.tags = tags
        note.summary = summary
        note.body = body
        return note
    }

    private func diff(_ current: String, _ version: String) -> MemoryHistoryDiff {
        MemoryHistoryDiff.make(current: note(current), version: note(version))
    }

    private func part(_ line: MemoryHistoryDiff.Line) -> String? {
        line.emphasis.map { String(Array(line.text)[$0]) }
    }

    @Test("A changed sentence is paired and only the differing part is marked")
    func changedSentence() throws {
        let result = diff("开头\n\n每天备份一次，保留 30 天。\n结尾", "开头\n\n每天备份一次，保留 7 天。\n结尾")
        let lines = try #require(result.hunks.first)
        #expect(result.hunks.count == 1)
        #expect(lines.map(\.kind) == [.returns, .goes])
        #expect(lines.map(part) == ["7", "30"])
        #expect(result.unchangedLineCount == 2)
        #expect(!result.isEmpty)
    }

    @Test("Added and removed sections are whole lines")
    func sections() throws {
        let short = "正文"
        let long = "正文\n\n## 待办\n\n- [ ] 事项"
        let added = diff(long, short)
        #expect(added.hunks.first?.map(\.text) == ["## 待办", "- [ ] 事项"])
        #expect(added.hunks.first?.allSatisfy { $0.kind == .goes && $0.emphasis == nil } == true)
        let removed = diff(short, long)
        #expect(removed.hunks.first?.allSatisfy { $0.kind == .returns && $0.emphasis == nil } == true)
    }

    @Test("Title, tags and summary changes; an empty old title is ignored")
    func fields() {
        let current = note("正文", title: "新", tags: ["a"], summary: "现在")
        let result = MemoryHistoryDiff.make(
            current: current,
            version: note("正文", title: "旧", tags: ["a", "b"], summary: "从前")
        )
        #expect(result.fieldChanges.map(\.field) == [.title, .tags, .summary])
        #expect(result.fieldChanges[1].current == "#a")
        #expect(result.fieldChanges[1].restored == "#a #b")
        #expect(result.hunks.isEmpty)

        let untitled = MemoryHistoryDiff.make(current: current, version: note("正文", title: " ", tags: ["a"], summary: "现在"))
        #expect(untitled.isEmpty)
    }

    @Test("The original record is kept by a restore, so it is not a difference")
    func rawRecord() {
        let heading = MemorySupplement.quotedOriginalSection("后来的原话", language: .zhHans)
        let result = diff("正文\n\n" + heading, "正文")
        #expect(result.isEmpty)
        #expect(!result.onlyWhitespaceDiffers)
    }

    @Test("Blank lines and trailing spaces only; identical bodies")
    func whitespace() {
        let spaced = diff("一\n二", "一  \n\n二")
        #expect(spaced.isEmpty)
        #expect(spaced.onlyWhitespaceDiffers)
        let same = diff("一\n二", "一\n二\n")
        #expect(same.isEmpty)
        #expect(!same.onlyWhitespaceDiffers)
    }

    @Test("Emoji are never split")
    func emoji() throws {
        let result = diff("状态：👨‍👩‍👧 到齐了", "状态：👨‍👩‍👦 到齐了")
        let lines = try #require(result.hunks.first)
        #expect(lines.map(part) == ["👨‍👩‍👦", "👨‍👩‍👧"])
    }

    @Test("Separate changes make separate hunks")
    func twoHunks() {
        let result = diff("甲\n不变\n乙", "丙\n不变\n丁")
        #expect(result.hunks.count == 2)
        #expect(result.unchangedLineCount == 1)
    }

    @Test("Latest history dates list only memories with kept versions")
    func latestDates() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-history-dates-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("分类"), withIntermediateDirectories: true)
        for name in ["a", "b"] {
            try "---\nid: \(name)\ntitle: \(name)\n---\n\n正文\n".write(
                to: root.appendingPathComponent("分类/\(name).md"), atomically: true, encoding: .utf8
            )
        }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let store = MemoryStore(rootDirectory: root, now: { date })
        let entries = try store.loadAllMemories()
        #expect(store.latestHistoryDates(for: entries).isEmpty)

        _ = try store.updateMemoryAndRebuildIndex(
            relativePath: "分类/a.md",
            expectedBody: try store.loadMemory(relativePath: "分类/a.md").note.body,
            newTitle: nil,
            newBody: "改过的正文",
            taxonomy: Taxonomy.defaultTaxonomy(for: .zhHans),
            history: MemoryHistoryContext(action: .edit)
        )
        #expect(store.latestHistoryDates(for: entries) == ["分类/a.md": date])
    }
}
