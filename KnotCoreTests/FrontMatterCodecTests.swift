import Foundation
import KnotCore
import Testing

@Suite("FrontMatterCodec")
struct FrontMatterCodecTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = utcPlus8
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return components.date!
    }

    @Test("Round-trips colons, quotes, hashes, Chinese, whitespace, and newlines")
    func roundTripSpecialCharacters() {
        let created = makeDate(year: 2026, month: 12, day: 15, hour: 14, minute: 23, second: 1)
        let updated = makeDate(year: 2026, month: 12, day: 15, hour: 15, minute: 0, second: 0)

        let original = MemoryNote(
            id: "knot-20261215-142301-7f3a",
            title: "  Port: 8000 #status \"quoted\" 'single'：中文标题  ",
            category: "工作",
            tags: ["本地模型", "tag: with, comma", "#hash", " spaced "],
            summary: "第一行摘要：含 #标签\n第二行摘要",
            created: created,
            updated: updated,
            status: .organized,
            model: "example-model",
            source: "knot",
            body: "这是正文。\n\n## 原始记录\n\n> 原话内容",
            extraFields: ["custom_note": "extra: #1"]
        )

        let encoded = FrontMatterCodec.encode(original, timeZone: utcPlus8)
        let decoded = FrontMatterCodec.decode(encoded)

        #expect(!encoded.contains("privacy:"))
        #expect(decoded.id == original.id)
        #expect(decoded.title == original.title)
        #expect(decoded.category == original.category)
        #expect(decoded.tags == original.tags)
        #expect(decoded.summary == original.summary)
        #expect(Int(decoded.created.timeIntervalSince1970) == Int(original.created.timeIntervalSince1970))
        #expect(Int(decoded.updated.timeIntervalSince1970) == Int(original.updated.timeIntervalSince1970))
        #expect(decoded.status == .organized)
        #expect(decoded.model == "example-model")
        #expect(decoded.source == "knot")
        #expect(decoded.body == original.body)
        #expect(decoded.extraFields == original.extraFields)
        #expect(encoded.contains("created: 2026-12-15T14:23:01+08:00"))
    }

    @Test("Tolerates manually edited frontmatter: reordered, missing fields, block tags, comments, extras")
    func tolerantDecodeHandEditedFile() {
        let handEdited = """
        ---
        # 用户手动调整顺序并添加了注释
        category: 研发
        title: "手动标题: 含冒号 #1" # trailing comment
        status: organized   # organized | raw
        tags:
          - 架构
          - "避坑: 缓存"
        created: 2026-12-15
        owner_hint: keep-me
        ---

        手动编辑的正文内容。
        """

        let note = FrontMatterCodec.decode(handEdited)
        #expect(note.category == "研发")
        #expect(note.title == "手动标题: 含冒号 #1")
        #expect(note.status == .organized)
        #expect(note.source == "knot")  // defaulted when missing
        #expect(note.tags == ["架构", "避坑: 缓存"])
        #expect(note.extraFields["owner_hint"] == "keep-me")
        #expect(note.body == "手动编辑的正文内容。")
    }

    @Test("Handles Markdown without frontmatter without crashing")
    func decodesPlainMarkdown() {
        let plain = "# 普通笔记\n\n没有 frontmatter 的文件。"
        let fallback = makeDate(year: 2026, month: 1, day: 1, hour: 0, minute: 0, second: 0)
        let note = FrontMatterCodec.decode(plain, fallbackDate: fallback)

        #expect(note.id.isEmpty)
        #expect(note.status == .raw)
        #expect(note.created == fallback)
        #expect(note.body == plain)
    }

    @Test("Round-trips empty body cleanly")
    func roundTripEmptyBody() {
        let now = makeDate(year: 2026, month: 12, day: 15, hour: 9, minute: 0, second: 0)
        let note = MemoryNote(
            id: "knot-20261215-090000-abcd",
            title: "空正文",
            category: "收件箱",
            created: now,
            status: .raw,
            body: ""
        )

        let encoded = FrontMatterCodec.encode(note, timeZone: utcPlus8)
        let decoded = FrontMatterCodec.decode(encoded)
        #expect(!encoded.contains("privacy:"))
        #expect(decoded.body == "")
        #expect(decoded.title == "空正文")
    }

    @Test("Preserves legacy privacy field in extraFields across decode/encode round-trip")
    func preservesLegacyPrivacyFieldOnRoundTrip() {
        let legacyMarkdown = """
        ---
        id: knot-20261215-100000-beef
        title: 旧格式笔记
        category: 工作
        tags: [归档]
        summary: 含旧 privacy 字段
        created: 2026-12-15T10:00:00+08:00
        updated: 2026-12-15T10:00:00+08:00
        status: organized
        privacy: local
        model: legacy-model
        source: knot
        ---

        旧文件内容。
        """

        let decoded = FrontMatterCodec.decode(legacyMarkdown)
        #expect(decoded.extraFields["privacy"] == "local")
        #expect(decoded.model == "legacy-model")

        let reencoded = FrontMatterCodec.encode(decoded, timeZone: utcPlus8)
        #expect(reencoded.contains("privacy: local"))

        let decodedAgain = FrontMatterCodec.decode(reencoded)
        #expect(decodedAgain.extraFields["privacy"] == "local")
        #expect(decodedAgain.body == "旧文件内容。")
    }
}
