import Foundation
@testable import KnotCore
import Testing

@Suite("MemoryTrash")
struct MemoryTrashTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-trash-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fixedDate(day: Int = 15, hour: Int = 10, minute: Int = 0) -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = 2026
        c.month = 12
        c.day = day
        c.hour = hour
        c.minute = minute
        c.second = 0
        return c.date!
    }

    /// Moves trashed files into `<root>/.trash-test/` so tests never touch the system Trash.
    private func makeTrashHandler(in root: URL) -> (trashDir: URL, handler: (URL) throws -> Void) {
        let trashDir = root.appendingPathComponent(".trash-test", isDirectory: true)
        let handler: (URL) throws -> Void = { url in
            let fm = FileManager.default
            try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
            var destination = trashDir.appendingPathComponent(url.lastPathComponent, isDirectory: false)
            var suffix = 2
            while fm.fileExists(atPath: destination.path) {
                let ext = url.pathExtension
                let stem = url.deletingPathExtension().lastPathComponent
                let name = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                destination = trashDir.appendingPathComponent(name, isDirectory: false)
                suffix += 1
            }
            try fm.moveItem(at: url, to: destination)
        }
        return (trashDir, handler)
    }

    @Test("Trashes a memory, removes it from its folder and INDEX.md, and reports relativePath")
    func trashMemoryAndRebuildsIndex() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate() },
            timeZone: utcPlus8,
            randomHex: { "1001" }
        )

        let toDelete = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "待删除的示例记忆",
                category: "生活",
                tags: ["示例"],
                summary: "测试移到废纸篓",
                body: "这条记忆会被移走。",
                rawInput: "测试移到废纸篓"
            ),
            taxonomy: taxonomy,
            language: .zhHans
        ).saved

        let toKeep = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "保留的示例记忆",
                category: "工作",
                tags: ["示例"],
                summary: "应当留在索引中",
                body: "这条记忆保持不动。",
                rawInput: "应当留在索引中"
            ),
            taxonomy: taxonomy,
            language: .zhHans
        ).saved

        let indexURL = root.appendingPathComponent("INDEX.md", isDirectory: false)
        let indexBefore = try String(contentsOf: indexURL, encoding: .utf8)
        #expect(indexBefore.contains("待删除的示例记忆"))
        #expect(indexBefore.contains("保留的示例记忆"))

        let (trashDir, trashHandler) = makeTrashHandler(in: root)
        let result = try store.trashMemoryAndRebuildIndex(
            relativePath: toDelete.relativePath,
            taxonomy: taxonomy,
            language: .zhHans,
            trash: trashHandler
        )

        #expect(result.relativePath == toDelete.relativePath)
        #expect(result.trashedAttachmentPaths.isEmpty)
        #expect(result.didRebuildIndex)
        #expect(!FileManager.default.fileExists(atPath: toDelete.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent(toDelete.fileURL.lastPathComponent).path))
        #expect(FileManager.default.fileExists(atPath: toKeep.fileURL.path))

        let indexAfter = try String(contentsOf: indexURL, encoding: .utf8)
        #expect(!indexAfter.contains("待删除的示例记忆"))
        #expect(indexAfter.contains("保留的示例记忆"))
    }

    @Test("Trashes exclusive attachments including %20-encoded space names while keeping shared ones")
    func trashHandlesExclusiveSharedAndSpacedAttachments() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let exclusiveFile = sourceDir.appendingPathComponent("solo.png")
        let sharedFile = sourceDir.appendingPathComponent("shared.png")
        let spacedFile = sourceDir.appendingPathComponent("sample shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x01]).write(to: exclusiveFile)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x02]).write(to: sharedFile)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x03]).write(to: spacedFile)

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate() },
            timeZone: utcPlus8,
            randomHex: { "2002" }
        )

        let exclusiveRef = try store.importAttachment(from: exclusiveFile)
        let sharedRef = try store.importAttachment(from: sharedFile)
        let spacedRef = try store.importAttachment(from: spacedFile)

        let noteA = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "带多附件的记忆",
                category: "研发",
                body: "包含独占图片、共享图片和空格文件名图片。",
                rawInput: "附件测试",
                attachments: [exclusiveRef, sharedRef, spacedRef]
            ),
            taxonomy: taxonomy,
            language: .zhHans
        ).saved

        _ = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "共享附件的另一条记忆",
                category: "研发",
                body: "也引用了同一张共享图片。",
                rawInput: "共享附件",
                attachments: [sharedRef]
            ),
            taxonomy: taxonomy,
            language: .zhHans
        ).saved

        let noteAContent = try String(contentsOf: noteA.fileURL, encoding: .utf8)
        #expect(noteAContent.contains("../assets/2026-12/sample%20shot.png"))

        let (trashDir, trashHandler) = makeTrashHandler(in: root)
        let result = try store.trashMemoryAndRebuildIndex(
            relativePath: noteA.relativePath,
            taxonomy: taxonomy,
            language: .zhHans,
            trash: trashHandler
        )

        #expect(result.didRebuildIndex)
        #expect(Set(result.trashedAttachmentPaths) == Set([exclusiveRef.relativePath, spacedRef.relativePath]))

        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(exclusiveRef.relativePath).path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(spacedRef.relativePath).path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(sharedRef.relativePath).path))

        #expect(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent("solo.png").path))
        #expect(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent("sample shot.png").path))
        #expect(!FileManager.default.fileExists(atPath: trashDir.appendingPathComponent("shared.png").path))
    }

    @Test("Rejects invalid relative paths with MemoryTrashError.invalidPath")
    func rejectsInvalidPaths() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(rootDirectory: root, now: { fixedDate() }, timeZone: utcPlus8)
        let (_, trashHandler) = makeTrashHandler(in: root)

        let invalidPaths = [
            "INDEX.md",
            "../x.md",
            "/abs/x.md",
            "assets/a.md",
            "生活/../x.md",
            "生活/a.txt",
        ]

        for badPath in invalidPaths {
            #expect(throws: MemoryTrashError.invalidPath(badPath)) {
                _ = try store.trashMemoryAndRebuildIndex(
                    relativePath: badPath,
                    taxonomy: taxonomy,
                    language: .zhHans,
                    trash: trashHandler
                )
            }
        }
    }

    @Test("Throws MemoryTrashError.notFound when target memory does not exist")
    func throwsNotFoundForMissingFile() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(rootDirectory: root, now: { fixedDate() }, timeZone: utcPlus8)
        let (_, trashHandler) = makeTrashHandler(in: root)

        let missingPath = "生活/不存在.md"
        #expect(throws: MemoryTrashError.notFound(missingPath)) {
            _ = try store.trashMemoryAndRebuildIndex(
                relativePath: missingPath,
                taxonomy: taxonomy,
                language: .zhHans,
                trash: trashHandler
            )
        }
    }

    @Test("referencedAttachmentPaths recognizes both ../assets/ and assets/ links and deduplicates")
    func referencedAttachmentPathsParsingAndDeduplication() {
        let markdown = """
        这里有一张图 ![图一](../assets/2026-12/diagram.png)
        还有一份文档 [说明](assets/2026-12/spec.pdf)
        再次引用同一张图 ![重复图一](assets/2026-12/diagram.png)
        带空格链接 ![截图](../assets/2026-12/screen%20shot.png)
        同样带空格 ![重复截图](assets/2026-12/screen%20shot.png)
        普通外部链接 [示例](https://example.com/assets/2026-12/ignore.png)
        """

        let paths = MemoryStore.referencedAttachmentPaths(in: markdown)
        #expect(paths == [
            "assets/2026-12/diagram.png",
            "assets/2026-12/spec.pdf",
            "assets/2026-12/screen shot.png",
        ])
    }

    @Test("AttachmentLinks encodes special characters, round-trips, and recognizes parenthesized filenames")
    func attachmentLinksEncodingDecodingAndRecognition() throws {
        // encodePath & round-trip decodePath
        let samples: [(raw: String, encoded: String)] = [
            ("C# 入门", "C%23%20入门"),
            ("100% 完成", "100%25%20完成"),
            ("括号(未闭合", "括号%28未闭合"),
            ("a [b].md", "a%20%5Bb%5D.md"),
            ("assets/2026-12/image (1).png", "assets/2026-12/image%20%281%29.png"),
        ]
        for sample in samples {
            #expect(AttachmentLinks.encodePath(sample.raw) == sample.encoded)
            #expect(AttachmentLinks.decodePath(sample.encoded) == sample.raw)
        }

        // Recognizes balanced parens (both raw, %20-encoded, and fully encoded) and rejects traversal
        let markdown = """
        ![image (1).png](../assets/2026-12/image (1).png)
        [合同(终版).pdf](../assets/2026-12/合同(终版).pdf)
        ![alt](./assets/2026-12/image%20(1).png)
        ![alt2](assets/2026-12/合同%28终版%29.pdf)
        ![bad](../assets/2026-12/../../secret.png)
        ![bad2](../assets/2026-12/%2E%2E/secret.png)
        """
        let refs = AttachmentLinks.referencedPaths(in: markdown)
        #expect(refs == [
            "assets/2026-12/image (1).png",
            "assets/2026-12/合同(终版).pdf",
        ])

        // imageLinks returns full ranges for image links only
        let line = "前文 ![a \\[b\\].png](../assets/2026-12/image (1).png) 中间 [doc](assets/2026-12/合同(终版).pdf) 后文"
        let imgLinks = AttachmentLinks.imageLinks(in: line)
        #expect(imgLinks.count == 1)
        #expect(imgLinks[0].path == "assets/2026-12/image (1).png")
        #expect(String(line[imgLinks[0].range]) == #"![a \[b\].png](../assets/2026-12/image (1).png)"#)
    }

    @Test("trashMemoryAndRebuildIndex succeeds even when moving an attachment to Trash throws")
    func trashSucceedsWhenAttachmentTrashFails() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let imgFile = sourceDir.appendingPathComponent("image (1).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imgFile)

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(rootDirectory: root, now: { fixedDate() }, timeZone: utcPlus8, randomHex: { "3003" })
        let imgRef = try store.importAttachment(from: imgFile)

        let saved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "附件删除失败测试",
                category: "生活",
                body: "带一张图片。",
                rawInput: "测试",
                attachments: [imgRef]
            ),
            taxonomy: taxonomy
        ).saved

        struct SimulatedTrashError: Error {}
        let (trashDir, baseTrash) = makeTrashHandler(in: root)
        let flakyTrash: (URL) throws -> Void = { url in
            if url.pathExtension.lowercased() == "png" {
                throw SimulatedTrashError()
            }
            try baseTrash(url)
        }

        let result = try store.trashMemoryAndRebuildIndex(
            relativePath: saved.relativePath,
            taxonomy: taxonomy,
            language: .zhHans,
            trash: flakyTrash
        )
        #expect(result.relativePath == saved.relativePath)
        #expect(result.trashedAttachmentPaths.isEmpty)
        #expect(result.didRebuildIndex)
        #expect(!FileManager.default.fileExists(atPath: saved.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent(saved.fileURL.lastPathComponent).path))
        // Attachment remained untouched on disk rather than failing the whole trash operation
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(imgRef.relativePath).path))
    }

    @Test("Preserves attachments referenced via wiki links, percent-encoded Chinese, root/nested notes, or unreadable notes; removes unreferenced ones")
    func reliableAttachmentReferenceDetection() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let fileWikiName = sourceDir.appendingPathComponent("图.png")
        let fileWikiSub = sourceDir.appendingPathComponent("子路径图.png")
        let filePercent = sourceDir.appendingPathComponent("架构图.png")
        let fileRootNote = sourceDir.appendingPathComponent("看板图.png")
        let fileNestedNote = sourceDir.appendingPathComponent("深层图.png")
        let fileUnused = sourceDir.appendingPathComponent("孤儿图.png")
        for (idx, f) in [fileWikiName, fileWikiSub, filePercent, fileRootNote, fileNestedNote, fileUnused].enumerated() {
            try Data([0x89, 0x50, 0x4E, 0x47, UInt8(idx)]).write(to: f)
        }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(rootDirectory: root, now: { fixedDate() }, timeZone: utcPlus8, randomHex: { "4004" })

        let refWikiName = try store.importAttachment(from: fileWikiName)
        let refWikiSub = try store.importAttachment(from: fileWikiSub)
        let refPercent = try store.importAttachment(from: filePercent)
        let refRootNote = try store.importAttachment(from: fileRootNote)
        let refNestedNote = try store.importAttachment(from: fileNestedNote)
        let refUnused = try store.importAttachment(from: fileUnused)

        // Verify public wikiLinkTargets & wikiEmbedTargets helpers
        let wikiSample = "![[图.png|300]] 和 ![[2026-12/子路径图.png]] 以及 [[合同.pdf|合同]] 和 [[笔记#章节]]"
        #expect(AttachmentLinks.wikiEmbedTargets(in: wikiSample) == ["图.png", "2026-12/子路径图.png"])
        #expect(AttachmentLinks.wikiLinkTargets(in: wikiSample) == ["图.png", "2026-12/子路径图.png", "合同.pdf", "笔记"])

        // Create notes referencing each attachment in different ways:
        // 1. Category note using ![[图.png]], ![[2026-12/子路径图.png]], and percent-encoded Chinese Markdown link
        let encodedChinese = refPercent.relativePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        _ = try store.save(
            draft: MemoryDraft(
                title: "引用汇总",
                category: "研发",
                body: """
                ![[图.png]]
                ![[2026-12/子路径图.png]]
                ![架构](../\(encodedChinese))
                """,
                rawInput: "引用汇总"
            ),
            taxonomy: taxonomy
        )

        // 2. Root-level Markdown file (看板.md) referencing refRootNote
        try "![看板](assets/2026-12/看板图.png)\n".write(
            to: root.appendingPathComponent("看板.md", isDirectory: false),
            atomically: true,
            encoding: .utf8
        )

        // 3. Multi-level nested Markdown file (工作/项目A/方案.md) referencing refNestedNote via ../../assets/
        let nestedDir = root.appendingPathComponent("工作/项目A", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try "![方案](../../assets/2026-12/深层图.png)\n".write(
            to: nestedDir.appendingPathComponent("方案.md", isDirectory: false),
            atomically: true,
            encoding: .utf8
        )

        // Save a note that lists ALL 6 attachments, then trash it
        let toTrash = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "待删除含多图",
                category: "生活",
                body: "含所有测试图片。",
                rawInput: "测试",
                attachments: [refWikiName, refWikiSub, refPercent, refRootNote, refNestedNote, refUnused]
            ),
            taxonomy: taxonomy
        ).saved

        let (_, trashHandler) = makeTrashHandler(in: root)
        let result = try store.trashMemoryAndRebuildIndex(
            relativePath: toTrash.relativePath,
            taxonomy: taxonomy,
            trash: trashHandler
        )

        // Only the truly unreferenced attachment should be trashed; all 5 referenced ones stay
        #expect(result.trashedAttachmentPaths == [refUnused.relativePath])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(refUnused.relativePath).path))
        for kept in [refWikiName, refWikiSub, refPercent, refRootNote, refNestedNote] {
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(kept.relativePath).path))
        }

        // Now place an unreadable (non-UTF-8) .md file in the vault and verify deleteUnreferencedAttachments keeps everything
        let unreadableURL = root.appendingPathComponent("生活/损坏笔记.md", isDirectory: false)
        try Data([0xFF, 0xFE, 0x80]).write(to: unreadableURL)

        let freshUnused = try store.importAttachment(data: Data([1, 2, 3]), fileExtension: "png")
        let deletedWithUnreadable = try store.deleteUnreferencedAttachments([freshUnused])
        #expect(deletedWithUnreadable.isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(freshUnused.relativePath).path))

        // After removing the unreadable file, the truly unreferenced attachment is deleted cleanly
        try FileManager.default.removeItem(at: unreadableURL)
        let deletedAfterFix = try store.deleteUnreferencedAttachments([freshUnused])
        #expect(deletedAfterFix == [freshUnused])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(freshUnused.relativePath).path))
    }
}
