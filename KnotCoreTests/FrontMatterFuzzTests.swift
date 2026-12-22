import Foundation
import Testing
@testable import KnotCore

/// Randomized check of the promise that matters most for user data: rewriting a memory touches only
/// what changed. Headers are assembled from the shapes people write by hand in Obsidian (lists,
/// comments, block scalars, nested values, odd quoting, CRLF, BOM) with a fixed seed.
@Suite("Front matter rewrite, randomized")
struct FrontMatterFuzzTests {
    private struct XorShift: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
    }

    private struct Sample {
        var text: String
        /// Header lines in order, with the top-level key they belong to (nil for comments and blanks).
        var blocks: [(key: String?, lines: [String])]
        var hasHeader: Bool
    }

    private static let words = [
        "会议", "C# 入门", "100%", "a: b", "引号\"内\"", "it's", "#标签", "空 格", "-3", "3.10", "null",
        "yes", "[括号]", "逗,号", "反\\斜", "emoji😀", "12:30", "~", "2026-12-23", ">x", "|", "*",
    ]

    private static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func makeSample(using rng: inout XorShift) -> Sample {
        func chance(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &rng) < p }
        func word() -> String { words.randomElement(using: &rng)! }

        var blocks: [(key: String?, lines: [String])] = []
        for key in ["id", "title", "category", "summary", "status", "model", "source", "importance", "created", "updated"]
        where chance(0.6) {
            let value: String
            switch key {
            case "status": value = ["organized", "raw", "\"organized\""].randomElement(using: &rng)!
            case "importance": value = ["high", "normal", "low", "urgent"].randomElement(using: &rng)!
            case "created", "updated":
                value = ["2026-12-15T14:03:59+08:00", "2026-12-15T14:03:59", "2026-12-15", "乱写的"].randomElement(using: &rng)!
            default: value = quoted(word())
            }
            blocks.append((key, ["\(key): \(value)\(chance(0.15) ? "  # 注" : "")"]))
        }
        if chance(0.7) {
            blocks.append(("tags", chance(0.5) ? ["tags: [甲, \(quoted(word()))]"] : ["tags:", "  - 甲", "  - \(quoted(word()))"]))
        }
        for key in ["aliases", "cssclasses", "related", "描述"] where chance(0.6) {
            let shapes = [
                ["\(key):", "  - \(quoted(word()))", "  - 乙"],
                ["\(key):", "- 甲", "- 乙"],
                ["\(key): |", "  第一行 # 不是注释", "", "  第三行: 有冒号"],
                ["\(key):", "  sub: 1", "  list:", "    - x"],
                ["\(key): [甲, \(quoted(word()))]"],
                ["\(key): true  # 行尾注释"],
            ]
            blocks.append((key, shapes.randomElement(using: &rng)!))
        }
        blocks.append((nil, ["# 手写的注释"]))
        blocks.shuffle(using: &rng)

        let body = ["正文\n- [ ] 事\n", "", "没有换行结尾", "\n\n前面有空行\n", "```\n---\n```\n"].randomElement(using: &rng)!
        let hasHeader = !chance(0.1)
        var text = body
        if hasHeader {
            text = (["---"] + blocks.flatMap(\.lines) + ["---"]).joined(separator: "\n") + (chance(0.5) ? "\n" : "\n\n") + body
        }
        if chance(0.2) { text = text.replacingOccurrences(of: "\n", with: "\r\n") }
        if chance(0.1) { text = "\u{FEFF}" + text }
        return Sample(text: text, blocks: blocks, hasHeader: hasHeader)
    }

    @Test("Unchanged header lines survive verbatim and changed values read back", arguments: [42, 20_261_222])
    func rewriteTouchesOnlyWhatChanged(seed: Int) {
        var rng = XorShift(state: UInt64(seed))
        let fallback = Date(timeIntervalSince1970: 1_700_000_000)

        for _ in 0..<400 {
            let sample = Self.makeSample(using: &rng)
            let note = FrontMatterCodec.decode(sample.text, fallbackDate: fallback)

            let untouched = FrontMatterCodec.applying(note, to: sample.text, fallbackDate: fallback)
            #expect(untouched == sample.text || untouched == sample.text + "\n" || untouched == sample.text + "\r\n")

            var updated = note
            var changed: Set<String> = []
            func change(_ key: String, _ apply: (inout MemoryNote) -> Void) {
                guard Bool.random(using: &rng) else { return }
                apply(&updated)
                changed.insert(key)
            }
            change("title") { $0.title = Self.words.randomElement(using: &rng)! + "新" }
            change("importance") { $0.importance = [.high, .normal, .low].randomElement(using: &rng)! }
            change("expires") { $0.expires = "2027-02-02" }
            change("tags") { $0.tags = [Self.words.randomElement(using: &rng)!, "新标签"] }
            change("updated") { $0.updated = Date(timeIntervalSince1970: 1_800_000_000) }
            change("body") { $0.body = "全新正文\n" }

            let output = FrontMatterCodec.applying(updated, to: sample.text, fallbackDate: fallback)
            let reread = FrontMatterCodec.decode(output, fallbackDate: fallback)
            #expect(reread.title == updated.title, "\(sample.text)")
            #expect(reread.tags == updated.tags, "\(sample.text)")
            #expect(reread.importance == updated.importance, "\(sample.text)")
            #expect(reread.expires == updated.expires, "\(sample.text)")
            #expect(reread.created == updated.created, "\(sample.text)")
            #expect(reread.summary == updated.summary && reread.source == updated.source, "\(sample.text)")
            #expect(output.hasPrefix("\u{FEFF}") == sample.text.hasPrefix("\u{FEFF}"))
            #expect(FrontMatterCodec.applying(updated, to: output, fallbackDate: fallback) == output)

            guard sample.hasHeader else { continue }
            let lines = output
                .replacingOccurrences(of: "\u{FEFF}", with: "")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")
            var position = 0
            for block in sample.blocks where !(block.key.map(changed.contains) ?? false) {
                for line in block.lines {
                    guard let index = lines[position...].firstIndex(of: line) else {
                        Issue.record("Lost or moved line: \(line)\n--- before\n\(sample.text)\n--- after\n\(output)")
                        return
                    }
                    position = index + 1
                }
            }
        }
    }
}
