import Foundation
@testable import KnotCore
import Testing

@Suite("FrontMatterPreservation")
struct FrontMatterPreservationTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir(_ prefix: String = "knot-fm-preserve") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDate(
        year: Int = 2026,
        month: Int = 12,
        day: Int = 15,
        hour: Int = 10,
        minute: Int = 0,
        second: Int = 0
    ) -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = year
        c.month = month
        c.day = day
        c.hour = hour
        c.minute = minute
        c.second = second
        return c.date!
    }

    @Test("Toggling a task preserves Obsidian YAML frontmatter character-for-character except updated and the task line")
    func toggleTaskPreservesComplexObsidianFrontMatterVerbatim() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let categoryDir = root.appendingPathComponent("工作", isDirectory: true)
        try FileManager.default.createDirectory(at: categoryDir, withIntermediateDirectories: true)

        let originalText = """
        ---
        # 用户自定义注释
        title: "自定义标题：保留引号"
        aliases:
          - 别名一
          - 别名二
        cssclasses: [wide, dark]
        publish: true
        description: |
          第一行多行说明
          第二行多行说明
        nested:
          owner: alice
          priority: 1
        tags:
          - 架构
          - 笔记
        created: 2026-12-15T10:00:00+08:00
        updated: 2026-12-15T10:00:00+08:00
        status: organized
        source: knot
        ---

        正文第一段。

        - [ ] 完成设计评审 📅 2026-12-20
        - [ ] 整理会议纪要
        """ + "\n"

        let noteURL = categoryDir.appendingPathComponent("评审笔记.md", isDirectory: false)
        try originalText.write(to: noteURL, atomically: true, encoding: .utf8)

        let toggleTime = makeDate(day: 16, hour: 11, minute: 30, second: 45)
        let store = MemoryStore(rootDirectory: root, now: { toggleTime }, timeZone: utcPlus8)
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        let result = try store.toggleTaskAndRebuildIndex(
            relativePath: "工作/评审笔记.md",
            taskIndex: 0,
            expectedText: "完成设计评审",
            done: true,
            taxonomy: taxonomy
        )
        #expect(result.didRebuildIndex)

        let rewritten = try String(contentsOf: noteURL, encoding: .utf8)
        let expected = originalText
            .replacingOccurrences(
                of: "updated: 2026-12-15T10:00:00+08:00",
                with: "updated: 2026-12-16T11:30:45+08:00"
            )
            .replacingOccurrences(
                of: "- [ ] 完成设计评审 📅 2026-12-20",
                with: "- [x] 完成设计评审 📅 2026-12-20 ✅ 2026-12-16"
            )
        #expect(rewritten == expected)
    }

    @Test("Changing importance touches only importance, expires, and updated; reverting to normal deletes expires line")
    func setImportanceAndRevertDeletesExpires() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let categoryDir = root.appendingPathComponent("研发", isDirectory: true)
        try FileManager.default.createDirectory(at: categoryDir, withIntermediateDirectories: true)

        let originalText = """
        ---
        title: "保持原样"
        aliases:
          - 别名
        importance: normal
        updated: 2026-12-15T10:00:00+08:00
        # 尾部注释
        ---

        正文内容。
        """ + "\n"

        let noteURL = categoryDir.appendingPathComponent("分级测试.md", isDirectory: false)
        try originalText.write(to: noteURL, atomically: true, encoding: .utf8)

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let t1 = makeDate(day: 16, hour: 9, minute: 0, second: 0)
        let store1 = MemoryStore(rootDirectory: root, now: { t1 }, timeZone: utcPlus8)

        // normal -> low: importance changes, expires inserted right after importance, updated changes
        _ = try store1.setImportanceAndRebuildIndex(
            relativePath: "研发/分级测试.md",
            importance: .low,
            retentionDays: 14,
            taxonomy: taxonomy
        )
        let afterLow = try String(contentsOf: noteURL, encoding: .utf8)
        let expectedLow = """
        ---
        title: "保持原样"
        aliases:
          - 别名
        importance: low
        expires: 2026-12-30
        updated: 2026-12-16T09:00:00+08:00
        # 尾部注释
        ---

        正文内容。
        """ + "\n"
        #expect(afterLow == expectedLow)

        // low -> normal: expires line completely removed
        let t2 = makeDate(day: 17, hour: 12, minute: 0, second: 0)
        let store2 = MemoryStore(rootDirectory: root, now: { t2 }, timeZone: utcPlus8)
        _ = try store2.setImportanceAndRebuildIndex(
            relativePath: "研发/分级测试.md",
            importance: .normal,
            taxonomy: taxonomy
        )
        let afterNormal = try String(contentsOf: noteURL, encoding: .utf8)
        let expectedNormal = """
        ---
        title: "保持原样"
        aliases:
          - 别名
        importance: normal
        updated: 2026-12-17T12:00:00+08:00
        # 尾部注释
        ---

        正文内容。
        """ + "\n"
        #expect(afterNormal == expectedNormal)
    }

    @Test("Frontmatter-less notes stay headerless when toggling tasks and get minimal headers when changing importance")
    func frontMatterlessNotesStayMinimal() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let categoryDir = root.appendingPathComponent("生活", isDirectory: true)
        try FileManager.default.createDirectory(at: categoryDir, withIntermediateDirectories: true)

        let plainText = "# 手写清单\n\n- [ ] 买牛奶\n"
        let noteURL = categoryDir.appendingPathComponent("手写清单.md", isDirectory: false)
        try plainText.write(to: noteURL, atomically: true, encoding: .utf8)

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let t1 = makeDate(day: 16, hour: 8, minute: 0, second: 0)
        let store1 = MemoryStore(rootDirectory: root, now: { t1 }, timeZone: utcPlus8)

        // 1. Toggle task -> still no frontmatter
        _ = try store1.toggleTaskAndRebuildIndex(
            relativePath: "生活/手写清单.md",
            taskIndex: 0,
            expectedText: "买牛奶",
            done: true,
            taxonomy: taxonomy
        )
        let afterToggle = try String(contentsOf: noteURL, encoding: .utf8)
        #expect(!afterToggle.hasPrefix("---"))
        #expect(afterToggle == "# 手写清单\n\n- [x] 买牛奶 ✅ 2026-12-16\n")

        // 2. Change importance to high -> minimal frontmatter with only updated & importance
        let t2 = makeDate(day: 16, hour: 9, minute: 0, second: 0)
        let store2 = MemoryStore(rootDirectory: root, now: { t2 }, timeZone: utcPlus8)
        _ = try store2.setImportanceAndRebuildIndex(
            relativePath: "生活/手写清单.md",
            importance: .high,
            taxonomy: taxonomy
        )
        let afterHigh = try String(contentsOf: noteURL, encoding: .utf8)
        #expect(afterHigh == """
        ---
        updated: 2026-12-16T09:00:00+08:00
        importance: high
        ---

        # 手写清单

        - [x] 买牛奶 ✅ 2026-12-16
        """ + "\n")

        // 3. Another frontmatter-less note set to temporary (.low) -> updated, importance, expires only
        let tempNoteURL = categoryDir.appendingPathComponent("临时手写.md", isDirectory: false)
        try "临时备忘\n".write(to: tempNoteURL, atomically: true, encoding: .utf8)
        _ = try store2.setImportanceAndRebuildIndex(
            relativePath: "生活/临时手写.md",
            importance: .low,
            retentionDays: 7,
            taxonomy: taxonomy
        )
        let afterLow = try String(contentsOf: tempNoteURL, encoding: .utf8)
        #expect(afterLow == """
        ---
        updated: 2026-12-16T09:00:00+08:00
        importance: low
        expires: 2026-12-23
        ---

        临时备忘
        """ + "\n")
        #expect(!afterLow.contains("id:"))
        #expect(!afterLow.contains("title:"))
        #expect(!afterLow.contains("category:"))
    }

    @Test("Preserves CRLF, UTF-8 BOM, zero-indent YAML lists, duplicate keys, and missing blank line after frontmatter")
    func preservesCRLF_BOM_ZeroIndentList_DuplicateKeys_AndNoBlankSeparator() {
        let original = "\u{FEFF}"
            + "---\r\n"
            + "aliases:\r\n"
            + "- 别名一\r\n"
            + "- 别名二\r\n"
            + "title: 第一次标题\r\n"
            + "title: 第二次标题\r\n"
            + "updated: 2026-12-15T10:00:00+08:00\r\n"
            + "---\r\n"
            + "紧贴文件头的正文\r\n"

        let fallback = makeDate(day: 1, hour: 0)
        var note = FrontMatterCodec.decode(original, fallbackDate: fallback)
        #expect(note.title == "第二次标题")

        note.title = "修改后的标题"
        note.updated = makeDate(day: 16, hour: 15, minute: 0, second: 0)

        let rewritten = FrontMatterCodec.applying(
            note,
            to: original,
            fallbackDate: fallback,
            timeZone: utcPlus8
        )

        #expect(rewritten.hasPrefix("\u{FEFF}"))
        #expect(rewritten.contains("\r\n"))
        let expected = "\u{FEFF}"
            + "---\r\n"
            + "aliases:\r\n"
            + "- 别名一\r\n"
            + "- 别名二\r\n"
            + "title: 第一次标题\r\n"
            + "title: 修改后的标题\r\n"
            + "updated: 2026-12-16T15:00:00+08:00\r\n"
            + "---\r\n"
            + "紧贴文件头的正文\r\n"
        #expect(rewritten == expected)
    }

    @Test("Rewriting an existing memory preserves its filesystem creation date")
    func rewritePreservesFileCreationDate() throws {
        let root = try makeTempDir("knot-creation-date")
        defer { try? FileManager.default.removeItem(at: root) }

        let categoryDir = root.appendingPathComponent("工作", isDirectory: true)
        try FileManager.default.createDirectory(at: categoryDir, withIntermediateDirectories: true)

        let noteURL = categoryDir.appendingPathComponent("保留创建时间.md", isDirectory: false)
        try "# 原始手写笔记\n\n- [ ] 待办项\n".write(to: noteURL, atomically: true, encoding: .utf8)

        let oldCreationDate = makeDate(year: 2024, month: 5, day: 1, hour: 8, minute: 30, second: 0)
        try FileManager.default.setAttributes([.creationDate: oldCreationDate], ofItemAtPath: noteURL.path)

        let beforeAttrs = try noteURL.resourceValues(forKeys: [.creationDateKey])
        let beforeCreation = try #require(beforeAttrs.creationDate)
        #expect(abs(beforeCreation.timeIntervalSince(oldCreationDate)) < 2.0)

        let store = MemoryStore(rootDirectory: root, now: { makeDate(day: 16, hour: 10) }, timeZone: utcPlus8)
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        _ = try store.toggleTaskAndRebuildIndex(
            relativePath: "工作/保留创建时间.md",
            taskIndex: 0,
            expectedText: "待办项",
            done: true,
            taxonomy: taxonomy
        )

        let afterToggleAttrs = try noteURL.resourceValues(forKeys: [.creationDateKey])
        let afterToggleCreation = try #require(afterToggleAttrs.creationDate)
        #expect(abs(afterToggleCreation.timeIntervalSince(oldCreationDate)) < 2.0)

        _ = try store.setImportanceAndRebuildIndex(
            relativePath: "工作/保留创建时间.md",
            importance: .high,
            taxonomy: taxonomy
        )

        let afterImpAttrs = try noteURL.resourceValues(forKeys: [.creationDateKey])
        let afterImpCreation = try #require(afterImpAttrs.creationDate)
        #expect(abs(afterImpCreation.timeIntervalSince(oldCreationDate)) < 2.0)
    }
}
