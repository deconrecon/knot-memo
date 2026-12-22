import Foundation
import KnotCore
import Testing

@Suite("MemoryStore")
struct MemoryStoreTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fixedDate(day: Int = 15, hour: Int = 14, minute: Int = 23, second: Int = 1) -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = 2026
        c.month = 12
        c.day = day
        c.hour = hour
        c.minute = minute
        c.second = second
        return c.date!
    }

    @Test("Sanitizes forbidden filename characters, newlines, and truncates to 40 chars")
    func sanitizeTitle() {
        let dirty = "a/b\\c:d*e?f\"g<h>i|j\n第二行"
        let cleaned = MemoryStore.sanitizeTitleForFilename(dirty)
        #expect(cleaned == "abcdefghij第二行")

        let longTitle = String(repeating: "测", count: 55)
        let truncated = MemoryStore.sanitizeTitleForFilename(longTitle)
        #expect(truncated.count == 40)

        let onlyForbidden = "///:::***\n"
        #expect(MemoryStore.sanitizeTitleForFilename(onlyForbidden) == "untitled")
    }

    @Test("Generates deterministic IDs and deduplicates colliding filenames with (2), (3)")
    func saveAndDeduplicateFilenames() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let date = fixedDate()
        let store = MemoryStore(
            rootDirectory: root,
            now: { date },
            timeZone: utcPlus8,
            randomHex: { "7f3a" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        let draft = MemoryDraft(
            title: "端口分工：8000 只查状态",
            category: "工作",
            tags: ["#本地模型", "网关", "本地模型"],
            summary: "一句话摘要",
            body: "整理后的正文。",
            rawInput: "8000只查状态，推理走网关",
            qaHistory: [QATurn(question: "网关端口是多少？", answer: "默认本地转发端口")],
            status: .organized,
            model: "sample-model"
        )

        let first = try store.save(draft: draft, taxonomy: taxonomy)
        let second = try store.save(draft: draft, taxonomy: taxonomy)
        let third = try store.save(draft: draft, taxonomy: taxonomy)

        #expect(first.note.id == "knot-20261215-142301-7f3a")
        #expect(first.relativePath == "工作/端口分工：8000 只查状态.md")
        #expect(second.relativePath == "工作/端口分工：8000 只查状态 (2).md")
        #expect(third.relativePath == "工作/端口分工：8000 只查状态 (3).md")
        #expect(first.note.tags == ["本地模型", "网关"])
        #expect(first.note.model == "sample-model")

        let savedText = try String(contentsOf: first.fileURL, encoding: .utf8)
        #expect(!savedText.contains("privacy:"))
        #expect(savedText.contains("model: sample-model"))
        #expect(savedText.contains("## 原始记录"))
        #expect(savedText.contains("> 8000只查状态，推理走网关"))
        #expect(savedText.contains("- 问：网关端口是多少？\n  答：默认本地转发端口"))
    }

    @Test("Falls back unknown category to Inbox, omits privacy line, and clears model for raw notes")
    func unknownCategoryAndRawNoteFields() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate() },
            timeZone: utcPlus8,
            randomHex: { "12ab" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        let rawDraft = MemoryDraft(
            title: "临时想法",
            category: "不存在的类目",
            body: "原样记一条",
            rawInput: "原样记一条",
            status: .raw,
            model: "some-model"
        )

        let saved = try store.save(draft: rawDraft, taxonomy: taxonomy)
        #expect(saved.note.category == "收件箱")
        #expect(saved.relativePath.hasPrefix("收件箱/"))
        #expect(saved.note.model == nil)

        let rawText = try String(contentsOf: saved.fileURL, encoding: .utf8)
        #expect(!rawText.contains("privacy:"))
        #expect(!rawText.contains("model:"))
    }

    @Test("Imports attachments into assets/YYYY-MM/ and computes topTags by frequency")
    func attachmentsAndTopTags() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let sampleImage = sourceDir.appendingPathComponent("diagram.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: sampleImage)

        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate() },
            timeZone: utcPlus8,
            randomHex: { "abcd" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        let ref1 = try store.importAttachment(from: sampleImage)
        let ref2 = try store.importAttachment(from: sampleImage)
        #expect(ref1.relativePath == "assets/2026-12/diagram.png")
        #expect(ref2.relativePath == "assets/2026-12/diagram-2.png")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(ref1.relativePath).path))

        let d1 = MemoryDraft(title: "笔记一", category: "研发", tags: ["Swift", "缓存"], body: "内容一", rawInput: "内容一", attachments: [ref1])
        let d2 = MemoryDraft(title: "笔记二", category: "研发", tags: ["Swift", "测试"], body: "内容二", rawInput: "内容二")
        let saved1 = try store.save(draft: d1, taxonomy: taxonomy)
        _ = try store.save(draft: d2, taxonomy: taxonomy)

        let markdown1 = try String(contentsOf: saved1.fileURL, encoding: .utf8)
        #expect(markdown1.contains("![diagram.png](../assets/2026-12/diagram.png)"))

        let tags = try store.topTags(limit: 30)
        #expect(tags.first == "Swift")
        #expect(tags.count == 3)
    }

    @Test("Deletes unreferenced attachments while preserving files referenced by saved notes")
    func deleteUnreferencedAttachmentsSafety() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let usedFile = sourceDir.appendingPathComponent("used.png")
        let orphanFile = sourceDir.appendingPathComponent("orphan image.png")
        try Data([0x01, 0x02]).write(to: usedFile)
        try Data([0x03, 0x04]).write(to: orphanFile)

        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate() },
            timeZone: utcPlus8,
            randomHex: { "55aa" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        let usedRef = try store.importAttachment(from: usedFile)
        let orphanRef = try store.importAttachment(from: orphanFile)

        // Save a note referencing only `usedRef`
        let draft = MemoryDraft(
            title: "引用附件的笔记",
            category: "工作",
            body: "包含一张图。",
            rawInput: "包含一张图。",
            attachments: [usedRef]
        )
        _ = try store.save(draft: draft, taxonomy: taxonomy)

        // Attempt to delete both, plus a traversal path that must be ignored
        let unsafeRef = AttachmentRef(relativePath: "../escape.txt", originalFilename: "escape.txt")
        let deleted = try store.deleteUnreferencedAttachments([usedRef, orphanRef, unsafeRef])

        #expect(deleted == [orphanRef])
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(usedRef.relativePath).path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(orphanRef.relativePath).path))
    }

    @Test("Renders Original Record heading and Q/A labels in English when interface language is English")
    func saveInEnglishLocalization() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate() },
            timeZone: utcPlus8,
            randomHex: { "99cc" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .en)

        let draft = MemoryDraft(
            title: "",
            category: "Work",
            tags: ["sync"],
            summary: "Weekly sync note",
            body: "Decided on timeout value.",
            rawInput: "timeout 120s",
            qaHistory: [QATurn(question: "Which service?", answer: "Gateway")],
            status: .organized,
            model: "sample-model"
        )

        let saved = try store.save(draft: draft, taxonomy: taxonomy, language: .en)
        #expect(saved.note.title == "Untitled Memory")

        let content = try String(contentsOf: saved.fileURL, encoding: .utf8)
        #expect(content.contains("## Original Record"))
        #expect(content.contains("- Q: Which service?\n  A: Gateway"))
        #expect(!content.contains("## 原始记录"))
        #expect(!content.contains("问："))
        #expect(!content.contains("答："))
    }

    @Test("plannedRelativePath matches subsequent save relativePath including collision suffixes")
    func plannedRelativePathMatchesSaveIncludingCollisions() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let date = fixedDate()
        let store = MemoryStore(
            rootDirectory: root,
            now: { date },
            timeZone: utcPlus8,
            randomHex: { "a1b2" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        let draft = MemoryDraft(
            title: "2026-12-23 洗牙",
            category: "生活",
            tags: ["牙医"],
            summary: "周三下午三点洗牙",
            body: "周三下午三点去诊所洗牙。",
            rawInput: "周三 牙医"
        )

        let planned1 = store.plannedRelativePath(for: draft, taxonomy: taxonomy)
        let saved1 = try store.save(draft: draft, taxonomy: taxonomy)
        #expect(planned1 == "生活/2026-12-23 洗牙.md")
        #expect(planned1 == saved1.relativePath)

        let planned2 = store.plannedRelativePath(for: draft, taxonomy: taxonomy)
        let saved2 = try store.save(draft: draft, taxonomy: taxonomy)
        #expect(planned2 == "生活/2026-12-23 洗牙 (2).md")
        #expect(planned2 == saved2.relativePath)

        let planned3 = store.plannedRelativePath(for: draft, taxonomy: taxonomy)
        let saved3 = try store.save(draft: draft, taxonomy: taxonomy)
        #expect(planned3 == "生活/2026-12-23 洗牙 (3).md")
        #expect(planned3 == saved3.relativePath)

        // Unknown category falls back to Inbox consistently
        let unknownCatDraft = MemoryDraft(
            title: "",
            category: "未知类目",
            body: "内容",
            rawInput: "内容"
        )
        let plannedFallback = store.plannedRelativePath(for: unknownCatDraft, taxonomy: taxonomy)
        let savedFallback = try store.save(draft: unknownCatDraft, taxonomy: taxonomy)
        #expect(plannedFallback == "收件箱/未命名记忆.md")
        #expect(plannedFallback == savedFallback.relativePath)
    }

    @Test("Imports pasted raw attachment data into assets/YYYY-MM/pasted-YYYYMMDD-HHmmss.<ext> with collision suffixes")
    func importAttachmentFromData() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let date = fixedDate(day: 15, hour: 14, minute: 23, second: 1)
        let store = MemoryStore(
            rootDirectory: root,
            now: { date },
            timeZone: utcPlus8,
            randomHex: { "cafe" }
        )

        let payload1 = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
        let payload2 = Data([0x89, 0x50, 0x4E, 0x47, 0x02])
        let payload3 = Data([0x89, 0x50, 0x4E, 0x47, 0x03])

        let ref1 = try store.importAttachment(data: payload1, fileExtension: "png")
        let ref2 = try store.importAttachment(data: payload2, fileExtension: ".PNG")
        let ref3 = try store.importAttachment(data: payload3, fileExtension: "png")

        #expect(ref1.relativePath == "assets/2026-12/pasted-20261215-142301.png")
        #expect(ref1.originalFilename == "pasted-20261215-142301.png")
        #expect(ref1.isImage == true)

        #expect(ref2.relativePath == "assets/2026-12/pasted-20261215-142301-2.png")
        #expect(ref2.originalFilename == "pasted-20261215-142301-2.png")
        #expect(ref2.isImage == true)

        #expect(ref3.relativePath == "assets/2026-12/pasted-20261215-142301-3.png")
        #expect(ref3.originalFilename == "pasted-20261215-142301-3.png")

        let file1 = root.appendingPathComponent(ref1.relativePath)
        let file2 = root.appendingPathComponent(ref2.relativePath)
        let file3 = root.appendingPathComponent(ref3.relativePath)
        #expect(try Data(contentsOf: file1) == payload1)
        #expect(try Data(contentsOf: file2) == payload2)
        #expect(try Data(contentsOf: file3) == payload3)
    }

    @Test("New memory filename equals title without date prefix and deduplicates with (2), (3)")
    func titleOnlyFilenameAndParenthesizedCollisions() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate(day: 15) },
            timeZone: utcPlus8,
            randomHex: { "1111" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let draft = MemoryDraft(
            title: "项目周会纪要",
            category: "工作",
            body: "周会内容。",
            rawInput: "周会内容。"
        )

        let first = try store.save(draft: draft, taxonomy: taxonomy)
        let second = try store.save(draft: draft, taxonomy: taxonomy)
        let third = try store.save(draft: draft, taxonomy: taxonomy)

        #expect(first.relativePath == "工作/项目周会纪要.md")
        #expect(first.fileURL.lastPathComponent == "项目周会纪要.md")
        #expect(second.relativePath == "工作/项目周会纪要 (2).md")
        #expect(third.relativePath == "工作/项目周会纪要 (3).md")
    }

    @Test("Strips leading dots/spaces to avoid hidden files and falls back for dot-only or blank titles")
    func leadingDotsAndFallbackFilename() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate(day: 15) },
            timeZone: utcPlus8,
            randomHex: { "2222" }
        )
        let zhTaxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        // Leading dot title becomes non-hidden and stays discoverable by loadAllMemories()
        let dotTitleSaved = try store.save(
            draft: MemoryDraft(
                title: ".zshrc 配置",
                category: "研发",
                body: "导出 PATH 配置。",
                rawInput: ".zshrc 配置"
            ),
            taxonomy: zhTaxonomy,
            language: .zhHans
        )
        #expect(dotTitleSaved.relativePath == "研发/zshrc 配置.md")
        #expect(!dotTitleSaved.fileURL.lastPathComponent.hasPrefix("."))

        let loaded = try store.loadAllMemories()
        #expect(loaded.contains(where: { $0.relativePath == "研发/zshrc 配置.md" }))

        // Dot-only and whitespace-only titles fall back to localized untitled name
        let dotsOnlySaved = try store.save(
            draft: MemoryDraft(
                title: " . . . ",
                category: "收件箱",
                body: "全是点",
                rawInput: "全是点"
            ),
            taxonomy: zhTaxonomy,
            language: .zhHans
        )
        #expect(dotsOnlySaved.relativePath == "收件箱/未命名记忆.md")

        let spacesOnlySaved = try store.save(
            draft: MemoryDraft(
                title: "   ",
                category: "收件箱",
                body: "全是空白",
                rawInput: "全是空白"
            ),
            taxonomy: zhTaxonomy,
            language: .zhHans
        )
        #expect(spacesOnlySaved.relativePath == "收件箱/未命名记忆 (2).md")

        // English fallback name for dot-only title
        let enTaxonomy = Taxonomy.defaultTaxonomy(for: .en)
        let enDotsSaved = try store.save(
            draft: MemoryDraft(
                title: "...",
                category: "Inbox",
                body: "Dots only",
                rawInput: "Dots only"
            ),
            taxonomy: enTaxonomy,
            language: .en
        )
        #expect(enDotsSaved.relativePath == "Inbox/Untitled Memory.md")
    }

    @Test("Preserves date inside title verbatim without stripping or prepending another date")
    func titleWithDateIsPreservedVerbatim() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate(day: 15) },
            timeZone: utcPlus8,
            randomHex: { "3333" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        let saved = try store.save(
            draft: MemoryDraft(
                title: "2026-12-23 洗牙",
                category: "生活",
                body: "下周三下午三点洗牙。",
                rawInput: "下周三洗牙"
            ),
            taxonomy: taxonomy,
            language: .zhHans
        )
        #expect(saved.relativePath == "生活/2026-12-23 洗牙.md")
        #expect(saved.fileURL.lastPathComponent == "2026-12-23 洗牙.md")
    }

    @Test("Concurrent attachment imports at the same timestamp produce distinct files and failed imports leave no temp files")
    func lockedAttachmentImportAndTempCleanup() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fixed = fixedDate(day: 15, hour: 14, minute: 23, second: 1)
        let store = MemoryStore(rootDirectory: root, now: { fixed }, timeZone: utcPlus8)

        let payloadA = Data([0x89, 0x50, 0x4E, 0x47, 0x0A])
        let payloadB = Data([0x89, 0x50, 0x4E, 0x47, 0x0B])

        async let firstImport = Task.detached {
            try store.importAttachment(data: payloadA, fileExtension: "png")
        }.value
        async let secondImport = Task.detached {
            try store.importAttachment(data: payloadB, fileExtension: "png")
        }.value

        let (refA, refB) = try await (firstImport, secondImport)
        #expect(refA.relativePath != refB.relativePath)
        #expect(Set([refA.relativePath, refB.relativePath]) == Set([
            "assets/2026-12/pasted-20261215-142301.png",
            "assets/2026-12/pasted-20261215-142301-2.png",
        ]))
        #expect(try Data(contentsOf: root.appendingPathComponent(refA.relativePath)) == payloadA)
        #expect(try Data(contentsOf: root.appendingPathComponent(refB.relativePath)) == payloadB)

        // Failed import from missing source URL must not leave any `.knot-tmp-*` files
        let missingSource = root.appendingPathComponent("does-not-exist.png")
        #expect(throws: (any Error).self) {
            _ = try store.importAttachment(from: missingSource)
        }
        let monthDir = root.appendingPathComponent("assets/2026-12", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: monthDir.path)
        #expect(!files.contains(where: { $0.hasPrefix(".knot-tmp-") }))
    }

    @Test("loadMemory and UpdateMemoryResult.entry normalize category and fallback title consistently with loadAllMemories")
    func loadMemoryAndUpdateResultEntryConsistency() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dir = root.appendingPathComponent("生活", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let noteURL = dir.appendingPathComponent("手写清单.md", isDirectory: false)
        try "- [ ] 买牛奶\n".write(to: noteURL, atomically: true, encoding: .utf8)

        let store = MemoryStore(rootDirectory: root, now: { fixedDate() }, timeZone: utcPlus8)
        let loadedSingle = try store.loadMemory(relativePath: "生活/手写清单.md")
        let loadedAll = try store.loadAllMemories()
        #expect(loadedAll == [loadedSingle])
        #expect(loadedSingle.categoryFolder == "生活")
        #expect(loadedSingle.note.category == "生活")
        #expect(loadedSingle.note.title == "手写清单")

        let toggled = try store.toggleTaskAndRebuildIndex(
            relativePath: "生活/手写清单.md",
            taskIndex: 0,
            expectedText: "买牛奶",
            done: true,
            taxonomy: .defaultTaxonomy(for: .zhHans)
        )
        #expect(toggled.entry.categoryFolder == "生活")
        #expect(toggled.entry.note.category == "生活")
        #expect(toggled.entry.note.title == "手写清单")
    }
}
