import Foundation
import KnotCore
import Testing

@Suite("SaveAndReindex & FileLock")
struct SaveAndReindexTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-save-idx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fixedDate() -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = 2026
        c.month = 12
        c.day = 15
        c.hour = 16
        c.minute = 30
        c.second = 0
        return c.date!
    }

    @Test("KnotFileLock creates .knot/.lock, executes closure, and returns value")
    func fileLockCreatesLockFile() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let lock = KnotFileLock(rootDirectory: root)
        let value = try lock.withLock {
            #expect(FileManager.default.fileExists(atPath: lock.lockFileURL.path))
            return 42
        }
        #expect(value == 42)
    }

    @Test("saveAndRebuildIndex succeeds for both note file and INDEX.md / AGENTS.md under lock")
    func saveAndRebuildIndexSuccess() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate() },
            timeZone: utcPlus8,
            randomHex: { "cafe" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let draft = MemoryDraft(
            title: "索引联动测试",
            category: "研发",
            tags: ["存储", "锁"],
            summary: "保存并同步重建索引",
            body: "确认文件锁与索引更新一致。",
            rawInput: "原始输入",
            status: .organized,
            model: "sample-agent"
        )

        let outcome = try store.saveAndRebuildIndex(
            draft: draft,
            taxonomy: taxonomy,
            language: .zhHans,
            source: "sample-agent",
            includeRawRecord: false
        )

        #expect(outcome.didRebuildIndex)
        #expect(outcome.indexError == nil)
        #expect(outcome.saved.note.source == "sample-agent")
        #expect(outcome.saved.note.model == "sample-agent")
        #expect(FileManager.default.fileExists(atPath: outcome.saved.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(".knot/.lock").path))

        let savedText = try String(contentsOf: outcome.saved.fileURL, encoding: .utf8)
        #expect(savedText.contains("source: sample-agent"))
        #expect(savedText.contains("model: sample-agent"))
        #expect(!savedText.contains("## 原始记录"))

        let indexText = try String(contentsOf: root.appendingPathComponent("INDEX.md"), encoding: .utf8)
        #expect(indexText.contains("索引联动测试"))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("AGENTS.md").path))
    }

    @Test("saveAndRebuildIndex distinguishes saved note from index rebuild failure")
    func saveSucceedsWhenIndexRebuildFails() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        // Turn INDEX.md into a non-empty directory so writing INDEX.md deterministically fails.
        let blockingIndexDir = root.appendingPathComponent("INDEX.md", isDirectory: true)
        try FileManager.default.createDirectory(at: blockingIndexDir, withIntermediateDirectories: true)
        try "blocker".write(
            to: blockingIndexDir.appendingPathComponent("keep.txt"),
            atomically: true,
            encoding: .utf8
        )

        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate() },
            timeZone: utcPlus8,
            randomHex: { "beef" }
        )
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let draft = MemoryDraft(
            title: "索引失败但保存成功",
            category: "工作",
            tags: ["健壮性"],
            summary: "文件落盘不能回滚",
            body: "即使 INDEX.md 不可写，笔记文件也应保存成功。",
            rawInput: "",
            status: .organized,
            model: "sample-model"
        )

        let outcome = try store.saveAndRebuildIndex(
            draft: draft,
            taxonomy: taxonomy,
            language: .zhHans
        )

        #expect(FileManager.default.fileExists(atPath: outcome.saved.fileURL.path))
        #expect(outcome.saved.relativePath == "工作/2026-12-15-索引失败但保存成功.md")
        #expect(!outcome.didRebuildIndex)
        #expect(outcome.indexError != nil)
    }
}
