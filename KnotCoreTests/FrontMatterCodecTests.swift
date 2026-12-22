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

    @Test("Decodes YAML block scalars (|, |-, |+, >, >-, >+) for known scalar fields")
    func decodesBlockScalars() {
        let markdown = """
        ---
        id: knot-20261215-100000-0001
        title: >-
          多行折叠
          标题内容
        category: 研发
        summary: |
          第一行摘要
          第二行摘要
        created: 2026-12-15T10:00:00+08:00
        status: organized
        ---

        正文。
        """

        let note = FrontMatterCodec.decode(markdown)
        #expect(note.title == "多行折叠 标题内容")
        #expect(note.summary == "第一行摘要\n第二行摘要")

        let foldedClip = """
        ---
        summary: >
          第一段第一行
          第一段第二行

          第二段
        ---
        """
        let note2 = FrontMatterCodec.decode(foldedClip)
        #expect(note2.summary == "第一段第一行 第一段第二行\n第二段")
    }

    @Test("parseDate supports timezone-less local datetimes, local date-only, fast path parity over 500 dates, and rejects invalid dates")
    func parseDateFormatsFastPathAndValidation() throws {
        var localCal = Calendar(identifier: .gregorian)
        localCal.timeZone = .current

        func localDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> Date {
            var comps = DateComponents()
            comps.calendar = localCal
            comps.timeZone = .current
            comps.year = year
            comps.month = month
            comps.day = day
            comps.hour = hour
            comps.minute = minute
            comps.second = second
            return comps.date!
        }

        // 1. Four timezone-less local datetime formats
        #expect(FrontMatterCodec.parseDate("2026-12-15T14:03:59") == localDate(year: 2026, month: 12, day: 15, hour: 14, minute: 3, second: 59))
        #expect(FrontMatterCodec.parseDate("2026-12-15T14:03") == localDate(year: 2026, month: 12, day: 15, hour: 14, minute: 3, second: 0))
        #expect(FrontMatterCodec.parseDate("2026-12-15 14:03:59") == localDate(year: 2026, month: 12, day: 15, hour: 14, minute: 3, second: 59))
        #expect(FrontMatterCodec.parseDate("2026-12-15 14:03") == localDate(year: 2026, month: 12, day: 15, hour: 14, minute: 3, second: 0))

        // 2. Date-only uses local midnight
        #expect(FrontMatterCodec.parseDate("2026-12-15") == localDate(year: 2026, month: 12, day: 15, hour: 0, minute: 0, second: 0))

        // 3. Fast path matches ISO8601DateFormatter over 500 deterministic pseudo-random timestamps
        let refFormatter = ISO8601DateFormatter()
        refFormatter.formatOptions = [.withInternetDateTime]

        let offsets: [Int] = [0, 8 * 3600, -5 * 3600, 9 * 3600 + 1800, -3 * 3600 - 1800, 14 * 3600, -12 * 3600]
        var state: UInt64 = 0x5EED_CAFE_1234_5678
        func nextRand() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 16
        }

        for i in 0..<500 {
            // Range roughly from 1950 to 2120 (covers pre-1970, leap years, century years 2000/2100)
            let spanSeconds: Int64 = 5_400_000_000
            let rawSec = Int64(nextRand() % UInt64(spanSeconds)) - 631_152_000
            let sampleDate = Date(timeIntervalSince1970: TimeInterval(rawSec))
            let tz = TimeZone(secondsFromGMT: offsets[i % offsets.count])!

            refFormatter.timeZone = tz
            let isoString = refFormatter.string(from: sampleDate)
            let fastFormatted = FrontMatterCodec.formatISO8601(sampleDate, timeZone: tz)
            #expect(fastFormatted == isoString)

            let parsed = try #require(FrontMatterCodec.parseDate(isoString))
            let expected = try #require(refFormatter.date(from: isoString))
            #expect(Int64(parsed.timeIntervalSince1970) == Int64(expected.timeIntervalSince1970))
        }

        // 4. Invalid dates return nil
        #expect(FrontMatterCodec.parseDate("2026-13-01T10:00:00Z") == nil)
        #expect(FrontMatterCodec.parseDate("2026-02-30T10:00:00Z") == nil)
        #expect(FrontMatterCodec.parseDate("2026-02-29T10:00:00+08:00") == nil)
        #expect(FrontMatterCodec.parseDate("2026-13-01") == nil)
        #expect(FrontMatterCodec.parseDate("2026-02-30") == nil)
        #expect(FrontMatterCodec.parseDate("2026-12-15T25:00:00Z") == nil)
    }

    @Test("Treats unquoted YAML null/~ as empty while quoting numeric and YAML keyword values on encode")
    func yamlNullAndNumericQuoting() {
        let withNulls = """
        ---
        title: ~
        summary: NULL
        tags: null
        model: Null
        ---

        正文
        """
        let decodedNulls = FrontMatterCodec.decode(withNulls)
        #expect(decodedNulls.title == "")
        #expect(decodedNulls.summary == "")
        #expect(decodedNulls.tags.isEmpty)
        #expect(decodedNulls.model == nil)

        let flowNulls = """
        ---
        tags: [null, ~, "null", 有效标签]
        ---
        """
        #expect(FrontMatterCodec.decode(flowNulls).tags == ["null", "有效标签"])

        let now = makeDate(year: 2026, month: 12, day: 15, hour: 10, minute: 0, second: 0)
        let numericNote = MemoryNote(
            id: "knot-20261215-100000-0001",
            title: "007",
            category: "研发",
            tags: ["3.10", "007", "1e5", "-3", ".5", "0x1F", "on", "off", "y", "n", ".inf", ".nan"],
            summary: "3.10",
            created: now,
            updated: now,
            status: .organized,
            body: "测试数值与关键字加引号",
            extraFields: ["importance": "low", "expires": "2027-01-17"]
        )
        let encoded = FrontMatterCodec.encode(numericNote, timeZone: utcPlus8)
        #expect(encoded.contains(#"title: "007""#))
        #expect(encoded.contains(#"summary: "3.10""#))
        #expect(encoded.contains(#""3.10""#))
        #expect(encoded.contains(#""007""#))
        #expect(encoded.contains(#""1e5""#))
        #expect(encoded.contains(#""-3""#))
        #expect(encoded.contains(#"".5""#))
        #expect(encoded.contains(#""0x1F""#))
        #expect(encoded.contains(#""on""#))
        #expect(encoded.contains(#""off""#))
        #expect(encoded.contains(#""y""#))
        #expect(encoded.contains(#""n""#))
        #expect(encoded.contains(#"".inf""#))
        #expect(encoded.contains(#"".nan""#))
        // Date value stays unquoted
        #expect(encoded.contains("expires: 2027-01-17"))

        let roundTripped = FrontMatterCodec.decode(encoded)
        #expect(roundTripped.title == "007")
        #expect(roundTripped.summary == "3.10")
        #expect(roundTripped.tags == numericNote.tags)
        #expect(roundTripped.expires == "2027-01-17")
    }
}
