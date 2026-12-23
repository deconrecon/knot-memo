import Foundation
@testable import KnotCore
import Testing

@Suite("MemoryBodyEditor")
struct MemoryBodyEditorTests {
    private let record = "## 原始记录\n\n> alpha words\n> beta\n"
    private var withRecord: String { "intro alpha\n\nsecond line\n\n" + record }

    private func edit(_ old: String, _ new: String) -> MemoryTextEdit {
        MemoryTextEdit(oldText: old, newText: new)
    }

    private func apply(_ edits: [MemoryTextEdit], to body: String, append: String? = nil) throws -> String {
        try MemoryBodyEditor.applying(edits: edits, append: append, to: body)
    }

    private func expectFailure(
        _ error: MemoryBodyEditError,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () throws -> String
    ) {
        #expect(throws: error, sourceLocation: sourceLocation) { _ = try body() }
    }

    @Test("Raw record ranges follow heading levels and ignore code blocks")
    func ranges() {
        func texts(_ body: String) -> [String] {
            MemoryBodyEditor.rawRecordRanges(in: body).map { (body as NSString).substring(with: $0) }
        }
        #expect(texts("a\n\n```\n## 原始记录\n```\n").isEmpty)
        #expect(texts("a\n## Original Record\n\n> x\n\n### sub\ny\n## Next\nz") == ["## Original Record\n\n> x\n\n### sub\ny\n"])
        #expect(texts("### 原始记录\nx\n## 原始记录\ny\n### 原始记录\nz\n# End")
                == ["### 原始记录\nx\n", "## 原始记录\ny\n### 原始记录\nz\n"])
        #expect(texts("😀\n## 原始记录\nx") == ["## 原始记录\nx"])
    }

    @Test("Replaces one or several places; a single failure changes nothing")
    func replacing() throws {
        #expect(try apply([edit("second", "2nd")], to: withRecord)
                == "intro alpha\n\n2nd line\n\n" + record)
        #expect(try apply([edit("second", "2nd"), edit("intro", "start")], to: withRecord)
                == "start alpha\n\n2nd line\n\n" + record)
        expectFailure(.notFound(2)) { try apply([edit("intro", "x"), edit("missing", "y")], to: withRecord) }
        expectFailure(.emptyOldText(1)) { try apply([edit("", "y")], to: withRecord) }
        expectFailure(.ambiguous(1, count: 2)) { try apply([edit("x", "y")], to: "x x") }
        expectFailure(.ambiguous(1, count: 2)) { try apply([edit("aa", "b")], to: "aaa") }
        expectFailure(.overlapping(1, 2)) { try apply([edit("abc", "1"), edit("cde", "2")], to: "abcde") }
        expectFailure(.overlapping(1, 2)) { try apply([edit("abc", "1"), edit("abc", "2")], to: "abcde") }
        #expect(try apply([edit("abc", "1"), edit("de", "2")], to: "abcde") == "12")
    }

    @Test("Text in the original record cannot be edited, but does not make a body match ambiguous")
    func rawRecordProtection() throws {
        expectFailure(.onlyInRawRecord(1)) { try apply([edit("words", "x")], to: withRecord) }
        #expect(try apply([edit("alpha", "gamma")], to: withRecord)
                == "intro gamma\n\nsecond line\n\n" + record)
        expectFailure(.onlyInRawRecord(1)) { try apply([edit("line\n\n## 原始记录", "x")], to: withRecord) }

        expectFailure(.rawRecordChanged) { try apply([edit("second", "## 原始记录\nnew")], to: withRecord) }
        expectFailure(.rawRecordChanged) { try apply([edit("second", "```\nopen")], to: withRecord) }
        expectFailure(.rawRecordChanged) { try apply([], to: withRecord, append: "```\nopen") }
        expectFailure(.rawRecordChanged) { try apply([], to: "text", append: "## Original Record\nfake") }
        let later = "main\n\n## 原始记录\n\n> a\n\n## Later\n\nmine"
        expectFailure(.rawRecordChanged) { try apply([edit("## Later", "### Later")], to: later) }
        expectFailure(.rawRecordChanged) { try apply([edit("main\n\n", "main ")], to: later) }
        expectFailure(.emptyBody) { try apply([edit("intro alpha\n\nsecond line", "")], to: withRecord) }
    }

    @Test("Append goes before the original record with exactly one blank line")
    func appending() throws {
        for head in ["text", "text\n", "text\n\n"] {
            #expect(try apply([], to: head, append: "\nmore\n\n") == "text\n\nmore" + (head.hasSuffix("\n") ? "\n" : ""))
        }
        for head in ["text\n", "text\n\n"] {
            #expect(try apply([], to: head + record, append: "more") == "text\n\nmore\n\n" + record)
        }
        #expect(try apply([], to: "a\n\n\n\n" + record, append: "more") == "a\n\n\n\nmore\n\n" + record)
        #expect(try apply([], to: record, append: "more") == "more\n\n" + record)
        let later = "main\n\n" + record + "\n## Later\n\nmine\n"
        #expect(try apply([], to: later, append: "more")
                == "main\n\nmore\n\n" + record + "\n## Later\n\nmine\n")
        #expect(try apply([], to: "text", append: " \n \n") == "text")
        #expect(try apply([edit("text", "new")], to: "text", append: "more") == "new\n\nmore")
    }

    @Test("Replacing the whole body keeps the original record verbatim")
    func replacingMain() throws {
        #expect(try MemoryBodyEditor.replacingMain(of: withRecord, with: "\n\nfresh\r\ntext\n\n")
                == "fresh\ntext\n\n" + record)
        #expect(try MemoryBodyEditor.replacingMain(of: "old\n", with: "new") == "new\n")
        #expect(try MemoryBodyEditor.replacingMain(of: "old", with: "---\nnew") == "---\nnew")
        #expect(try MemoryBodyEditor.replacingMain(of: "old", with: "---\nnote: fine\n---\nnew")
                == "---\nnote: fine\n---\nnew")
        // Same text: the blank-line layout is left alone.
        let spaced = "text\n\n\n\n" + record
        #expect(try MemoryBodyEditor.replacingMain(of: spaced, with: "text") == spaced)

        func replace(_ body: String, _ content: String) throws -> String {
            try MemoryBodyEditor.replacingMain(of: body, with: content)
        }
        expectFailure(.emptyBody) { try replace("old", " \n ") }
        expectFailure(.containsFrontMatter) { try replace("old", "---\ntitle: x\n---\nnew") }
        expectFailure(.containsRawRecord) { try replace(withRecord, "new\n\n## 原始记录\n\n> x") }
        expectFailure(.rawRecordChanged) { try replace(withRecord, "```\nopen") }
        expectFailure(.sectionsAfterRawRecord) { try replace("a\n\n" + record + "\n## Mine\n\nb", "new") }

        let attached = "see ![p](../assets/2026-12/a%20b.png) and ![[sketch.png]]\n\n" + record
        expectFailure(.droppedAttachments(["assets/2026-12/a b.png", "sketch.png"])) {
            try replace(attached, "nothing")
        }
        #expect(try replace(attached, "![q](../assets/2026-12/a%20b.png) ![[sketch.png|200]]").hasSuffix(record))
    }

    @Test("Emoji, combining characters and CRLF input")
    func unicode() throws {
        #expect(try apply([edit("😀b", "🎉")], to: "a😀bc") == "a🎉c")
        let composed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"
        expectFailure(.notFound(1)) { try apply([edit(composed, "x")], to: decomposed) }
        expectFailure(.notFound(1)) { try apply([edit(decomposed, "x")], to: composed) }
        #expect(try apply([edit(composed, "x")], to: composed + " " + decomposed).utf16.elementsEqual(("x " + decomposed).utf16))
        #expect(try apply([edit("one\r\ntwo", "1\r\n2")], to: "one\ntwo") == "1\n2")
    }

    @Test("Quoting the original wording and restoring over a later record")
    func quotingAndRestoring() throws {
        let quoted = try MemoryBodyEditor.quotingOriginal("  my words\nmore \n", in: "rewritten\n", language: .zhHans)
        #expect(quoted == "rewritten\n\n## 原始记录\n\n> my words\n> more\n")
        expectFailure(.unclosedCodeBlock) {
            try MemoryBodyEditor.quotingOriginal("mine", in: "```\nopen", language: .en)
        }

        #expect(MemoryBodyEditor.restoring("my words\nmore\n", over: quoted) == "my words\nmore\n")
        #expect(MemoryBodyEditor.restoring("old", over: "new") == "old")

        let grown = quoted + "\n**supplement**\n> extra\n"
        let restored = MemoryBodyEditor.restoring("my words\nmore\n", over: grown)
        #expect(restored.hasPrefix("my words\nmore\n\n## 原始记录\n\n> my words"))
        #expect(restored.contains("> extra"))

        let old = "old main\n\n## 原始记录\n\n> one\n\n## Mine\n\nkeep\n"
        let now = "new main\n\n## 原始记录\n\n> one\n\n> two\n"
        #expect(MemoryBodyEditor.restoring(old, over: now)
                == "old main\n\n## 原始记录\n\n> one\n\n> two\n\n## Mine\n\nkeep\n")

        // An unclosed fence in the old body must not swallow the record.
        let fenced = MemoryBodyEditor.restoring("```\ncode", over: "x\n\n" + record)
        #expect(fenced.hasPrefix("```\ncode\n```\n\n## 原始记录"))
        #expect(MemoryBodyEditor.rawRecordRanges(in: fenced).count == 1)
    }

    @Test("Error messages say that nothing was changed")
    func messages() {
        #expect(MemoryBodyEditError.ambiguous(1, count: 3).errorDescription
                == "edits[1].old_text appears 3 times in the body. Include more of the surrounding text so it matches exactly once. Nothing was changed.")
        #expect(MemoryBodyEditError.notFound(2).errorDescription?.hasSuffix("Nothing was changed.") == true)
    }
}
