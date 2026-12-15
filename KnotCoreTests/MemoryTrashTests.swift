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

        let missingPath = "生活/2026-12-15-不存在.md"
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
}
