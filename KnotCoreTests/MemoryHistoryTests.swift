import Foundation
@testable import KnotCore
import Testing

@Suite("MemoryHistory")
final class MemoryHistoryTests {
    private let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("knot-history-tests-\(UUID().uuidString)", isDirectory: true)
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
    private static let start = Date(timeIntervalSince1970: 1_800_000_000.412)

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    private final class Clock: @unchecked Sendable {
        var date = MemoryHistoryTests.start
    }

    private struct Library {
        let root: URL
        let store: MemoryStore
        let clock: Clock

        func url(_ path: String) -> URL { root.appendingPathComponent(path) }
        func data(_ path: String) throws -> Data { try Data(contentsOf: url(path)) }
        func text(_ path: String) throws -> String { String(decoding: try data(path), as: UTF8.self) }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }

        @discardableResult
        func write(_ path: String, _ text: String) throws -> String {
            try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url(path))
            return path
        }

        var trash: (URL) throws -> Void {
            let destination = url(".trash-test")
            return { source in
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: source, to: destination.appendingPathComponent(source.lastPathComponent))
            }
        }
    }

    private func makeLibrary() throws -> Library {
        let root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let clock = Clock()
        let store = MemoryStore(rootDirectory: root, now: { clock.date }, timeZone: utc, randomHex: { "abcd" })
        return Library(root: root, store: store, clock: clock)
    }

    private func note(
        id: String? = "knot-1", title: String = "Sample", status: String = "organized",
        extra: String = "", body: String = "first line\nsecond line\n"
    ) -> String {
        let idLine = id.map { "id: \($0)\n" } ?? ""
        return """
        ---
        \(idLine)title: \(title)
        category: 工作
        tags: [a, b]
        summary: short
        created: 2026-12-01T00:00:00Z
        updated: 2026-12-01T00:00:00Z
        status: \(status)
        source: knot
        my_field: "keep me"   # comment
        \(extra)---

        \(body)
        """
    }

    @discardableResult
    private func update(_ library: Library, _ change: MemoryAgentUpdate) throws -> MemoryAgentUpdateResult {
        try library.store.updateMemoryFromAgentAndRebuildIndex(change, taxonomy: taxonomy)
    }

    private func replace(_ path: String, _ old: String, _ new: String) -> MemoryAgentUpdate {
        MemoryAgentUpdate(relativePath: path, edits: [MemoryTextEdit(oldText: old, newText: new)], actor: "claude-code")
    }

    private func versions(_ library: Library, _ path: String) throws -> [MemoryHistoryVersion] {
        let entry = try library.store.loadMemory(relativePath: path)
        return library.store.historyVersions(noteID: entry.note.id, relativePath: path)
    }

    private func versionPath(_ version: MemoryHistoryVersion, _ key: String = "knot-1") -> String {
        ".knot/history/\(key)/\(version.fileName)"
    }

    // MARK: - Updating

    @Test("Only the edited sentence and the updated line change, whatever the file looks like")
    func bytePreservation() throws {
        let plain = note()
        let samples = [
            plain,
            plain.replacingOccurrences(of: "\n", with: "\r\n"),
            "\u{FEFF}" + plain,
            note(id: nil),
        ]
        for original in samples {
            let library = try makeLibrary()
            let path = try library.write("工作/a.md", original)
            let result = try update(library, replace(path, "second line", "2nd line"))
            let expected = original
                .replacingOccurrences(of: "second line", with: "2nd line")
                .replacingOccurrences(of: "updated: 2026-12-01T00:00:00Z", with: "updated: 2027-01-15T08:00:00Z")
            #expect(try library.data(path) == Data(expected.utf8))
            #expect(result.changedFields == [.body])
            #expect(result.keptPreviousVersion)
            #expect(result.revision == MemoryStore.revision(of: try library.data(path)))

            let kept = try versions(library, path)
            #expect(kept.count == 1)
            let key = MemoryStore.historyKey(noteID: result.note.id, relativePath: path)
            #expect(try library.data(versionPath(kept[0], key)) == Data(original.utf8))
        }
    }

    @Test("A handwritten note without front matter or status is not quoted: only the sentence changes")
    func withoutFrontMatter() throws {
        let noStatus = note().replacingOccurrences(of: "status: organized\n", with: "")
        #expect(!noStatus.contains("status:"))
        for original in ["first line\nsecond line\n", noStatus] {
            let library = try makeLibrary()
            let path = try library.write("工作/a.md", original)
            try update(library, replace(path, "second line", "2nd line"))
            let expected = original
                .replacingOccurrences(of: "second line", with: "2nd line")
                .replacingOccurrences(of: "updated: 2026-12-01T00:00:00Z", with: "updated: 2027-01-15T08:00:00Z")
            #expect(try library.data(path) == Data(expected.utf8))
        }
    }

    @Test("A quoted, commented or capitalised raw status still counts as written")
    func explicitRawStatus() throws {
        for status in ["\"raw\"  # 注释", "RAW", "'raw'"] {
            let library = try makeLibrary()
            let path = try library.write("工作/a.md", note(status: status))
            try update(library, replace(path, "second line", "2nd line"))
            #expect((try library.text(path)).hasSuffix("## 原始记录\n\n> first line\n> second line\n"))
        }
    }

    @Test("A verbatim memory is quoted once, on its first body change")
    func rawStatus() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note(status: "raw"))
        try update(library, MemoryAgentUpdate(relativePath: path, title: "Renamed", actor: "x"))
        #expect(!(try library.text(path)).contains("原始记录"))
        try update(library, replace(path, "second line", "2nd line"))
        try update(library, replace(path, "2nd line", "third"))
        let text = try library.text(path)
        #expect(text.hasSuffix("first line\nthird\n\n## 原始记录\n\n> first line\n> second line\n"))
    }

    @Test("Stale revisions and invalid requests are refused")
    func refusals() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note())
        let current = MemoryStore.revision(of: try library.data(path))
        #expect(current.count == 12)

        var stale = replace(path, "first", "1st")
        stale.expectedRevision = "000000000000"
        #expect(throws: MemoryUpdateError.staleRevision(current: current)) { try update(library, stale) }

        var noRevision = MemoryAgentUpdate(relativePath: path, content: "new", actor: "x")
        #expect(throws: MemoryUpdateError.self) { try update(library, noRevision) }
        noRevision.expectedRevision = current
        noRevision.append = "more"
        #expect(throws: MemoryUpdateError.self) { try update(library, noRevision) }
        #expect(throws: MemoryUpdateError.self) {
            try update(library, MemoryAgentUpdate(relativePath: path, title: " \n ", actor: "x"))
        }
        #expect(try library.data(path) == Data(note().utf8))
        #expect(try versions(library, path).isEmpty)

        noRevision.append = nil
        let result = try update(library, noRevision)
        #expect(result.note.body == "new\n")
    }

    @Test("Unchanged content writes nothing")
    func unchanged() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note())
        let past = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: library.url(path).path)

        var change = replace(path, "first", "first")
        change.title = "Sample"
        change.tags = ["#a", "b"]
        change.summary = " short "
        change.importance = .normal
        change.append = "\n"
        let result = try update(library, change)
        #expect(result.changedFields.isEmpty)
        #expect(!result.keptPreviousVersion)
        #expect(result.revision == MemoryStore.revision(of: Data(note().utf8)))
        let modified = try FileManager.default.attributesOfItem(atPath: library.url(path).path)[.modificationDate] as? Date
        #expect(modified == past)
        #expect(!library.exists(".knot/history"))
        #expect(!library.exists("INDEX.md"))
    }

    @Test("Title, tags, importance and temporary expiry")
    func metadata() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note())

        let cleared = try update(library, MemoryAgentUpdate(relativePath: path, title: "New\r\nname", tags: [], actor: "x"))
        #expect(cleared.changedFields == [.title, .tags])
        #expect(cleared.note.title == "New name")
        #expect(cleared.note.tags.isEmpty)
        #expect(library.exists(path))
        #expect(try versions(library, path).count == 1)

        let low = try update(library, MemoryAgentUpdate(relativePath: path, importance: .low, actor: "x"))
        #expect(low.changedFields == [.importance])
        #expect(!low.keptPreviousVersion)
        #expect(low.note.expires == "2027-02-14")

        library.clock.date += 10 * 86_400
        let edited = try update(library, replace(path, "first", "1st"))
        #expect(edited.note.expires == "2027-02-24")

        let normal = try update(library, MemoryAgentUpdate(relativePath: path, importance: .normal, actor: "x"))
        #expect(normal.note.expires == nil)
        #expect(!(try library.text(path)).contains("expires"))
        #expect(try versions(library, path).count == 2)
    }

    @Test("A body that would read back as front matter is refused")
    func roundTripCheck() throws {
        let library = try makeLibrary()
        let original = "## 原始记录\n\n> x\n"
        let path = try library.write("工作/a.md", "hello\n\n" + original)
        #expect(throws: MemoryUpdateError.self) {
            try update(library, replace(path, "hello", "---\ntitle: fake\n---"))
        }
        #expect(try library.text(path) == "hello\n\n" + original)
        #expect(!library.exists(".knot/history"))
    }

    // MARK: - History

    @Test("Actor names are safe in file names")
    func actors() throws {
        #expect(MemoryHistoryContext.sanitizedActor("Claude Code/2_1 ") == "claude-code-2-1")
        #expect(MemoryHistoryContext.sanitizedActor("../助手 A") == "助手-a")
        #expect(MemoryHistoryContext.sanitizedActor("  _/ ") == "agent")
        #expect(MemoryHistoryContext.sanitizedActor(nil, fallback: "knot") == "knot")
        #expect(MemoryHistoryContext.sanitizedActor(String(repeating: "a", count: 50)).count == 32)

        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note())
        var change = replace(path, "first", "1st")
        change.actor = "my/agent_x 助手"
        try update(library, change)
        let version = try #require(try versions(library, path).first)
        #expect(version.actor == "my-agent-x-助手")
        #expect(version.action == .update)
        #expect(version.date == Self.start)
        #expect(version.fileName == "20270115T080000.412Z_update_my-agent-x-助手.md")
    }

    @Test("Versions written within the same millisecond stay ordered")
    func sameMillisecond() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note())
        try update(library, replace(path, "first", "v1"))
        try update(library, replace(path, "v1", "v2"))
        let kept = try versions(library, path)
        #expect(kept.count == 2)
        #expect(kept[0].date > kept[1].date)
        let newest = try library.store.loadHistoryVersion(kept[0], noteID: "knot-1", relativePath: path)
        #expect(newest.body.hasPrefix("v1"))
    }

    @Test("When the version cannot be saved the memory is not touched")
    func historyFailure() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note())
        try library.write(".knot/history", "not a folder")
        #expect {
            try update(library, replace(path, "first", "1st"))
        } throws: { error in
            if case .historyNotSaved = error as? MemoryUpdateError { return true }
            return false
        }
        for reason in ["Disk is full.", "磁盘已满。", "Disk is full"] {
            let message = try #require(MemoryUpdateError.historyNotSaved(reason).errorDescription)
            #expect(!message.contains("..") && !message.contains("。."))
            #expect(message.contains("full. Check") || message.contains("已满. Check"))
        }
        #expect(try library.data(path) == Data(note().utf8))
    }

    @Test("At most 30 versions; the oldest and unrecognised files stay")
    func limit() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note(body: "v0\n"))
        try library.write(".knot/history/knot-1/notes.md", "mine")
        try library.write(".knot/history/knot-1/20270101T000000.000Z_unknown_x.md", "mine")
        for index in 1...35 {
            library.clock.date += 1
            try update(library, replace(path, "v\(index - 1)\n", "v\(index)\n"))
        }
        let kept = try versions(library, path)
        #expect(kept.count == 30)
        let bodies = try kept.map {
            try library.store.loadHistoryVersion($0, noteID: "knot-1", relativePath: path).body
        }
        #expect(bodies.first == "v34\n")
        #expect(bodies.last == "v0\n")
        #expect(bodies[28] == "v6\n")
        #expect(library.exists(".knot/history/knot-1/notes.md"))
        #expect(library.exists(".knot/history/knot-1/20270101T000000.000Z_unknown_x.md"))
    }

    @Test("A duplicate left by an interrupted write is dropped")
    func duplicate() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note())
        try library.write(".knot/history/knot-1/20260101T000000.000Z_edit_knot.md", note())
        try update(library, replace(path, "first", "1st"))
        let kept = try versions(library, path)
        #expect(kept.map(\.action) == [.update])
        #expect(try library.data(versionPath(kept[0])) == Data(note().utf8))
    }

    @Test("Only edits that pass a history context keep a version")
    func whatKeepsHistory() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note(body: "- [ ] task\n"))
        _ = try library.store.toggleTaskAndRebuildIndex(
            relativePath: path, taskIndex: 0, expectedText: "task", done: true, taxonomy: taxonomy)
        _ = try library.store.setImportanceAndRebuildIndex(relativePath: path, importance: .high, taxonomy: taxonomy)
        var body = try library.store.loadMemory(relativePath: path).note.body
        _ = try library.store.updateMemoryAndRebuildIndex(
            relativePath: path, expectedBody: body, newTitle: nil, newBody: "one\n", taxonomy: taxonomy)
        #expect(!library.exists(".knot/history"))

        body = try library.store.loadMemory(relativePath: path).note.body
        let before = try library.data(path)
        _ = try library.store.updateMemoryAndRebuildIndex(
            relativePath: path, expectedBody: body, newTitle: nil, newBody: "two\n", taxonomy: taxonomy,
            history: MemoryHistoryContext(action: .edit))
        let kept = try versions(library, path)
        #expect(kept.map(\.action) == [.edit])
        #expect(kept[0].actor == "knot")
        #expect(try library.data(versionPath(kept[0])) == before)
    }

    @Test("Missing or hostile ids stay inside .knot/history")
    func keys() throws {
        #expect(MemoryStore.historyKey(noteID: " knot-1_A ", relativePath: "x") == "knot-1_A")
        for id in ["../../etc", "..", "a/b", String(repeating: "a", count: 81), "笔记"] {
            let key = MemoryStore.historyKey(noteID: id, relativePath: "工作/a.md")
            #expect(key.hasPrefix("id-") && key.count == 19)
        }
        let path = MemoryStore.historyKey(noteID: "", relativePath: "工作/A.md")
        #expect(path.hasPrefix("path-") && path.count == 21)
        #expect(path == MemoryStore.historyKey(noteID: " ", relativePath: "工作/a.md"))

        for id in [nil, "../..", "a/b"] as [String?] {
            let library = try makeLibrary()
            let file = try library.write("工作/a.md", note(id: id))
            try update(library, replace(file, "first", "1st"))
            #expect(try versions(library, file).count == 1)
            let folders = try FileManager.default.contentsOfDirectory(atPath: library.url(".knot/history").path)
            #expect(folders.count == 1)
            #expect(folders[0].hasPrefix(id == nil ? "path-" : "id-"))
            #expect((try library.text(file)).contains("id:") == (id != nil))
        }
    }

    // MARK: - Restoring

    @discardableResult
    private func restore(_ library: Library, _ version: MemoryHistoryVersion, _ path: String) throws -> UpdateMemoryResult {
        try library.store.restoreHistoryVersionAndRebuildIndex(version, relativePath: path, taxonomy: taxonomy)
    }

    @Test("Restore brings back content but keeps later record entries, custom fields and importance")
    func restoring() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note(body: "old text\n\n## 原始记录\n\n> one\n"))
        var change = replace(path, "old text", "new text")
        change.title = "Changed"
        change.tags = ["c"]
        change.summary = "other"
        try update(library, change)
        let first = try #require(try versions(library, path).last)

        var text = try library.text(path)
        text = text.replacingOccurrences(of: "> one\n", with: "> one\n\n> two\n")
        text = text.replacingOccurrences(of: "my_field: \"keep me\"", with: "my_field: \"later\"")
        try library.write(path, text)
        _ = try library.store.setImportanceAndRebuildIndex(relativePath: path, importance: .high, taxonomy: taxonomy)
        let beforeRestore = try library.data(path)

        library.clock.date += 60
        let result = try restore(library, first, path)
        #expect(result.note.title == "Sample")
        #expect(result.note.tags == ["a", "b"])
        #expect(result.note.summary == "short")
        #expect(result.note.importance == .high)
        let restored = try library.text(path)
        #expect(restored.hasSuffix("old text\n\n## 原始记录\n\n> one\n\n> two\n"))
        #expect(restored.contains("my_field: \"later\"   # comment") || restored.contains("my_field: \"later\""))

        let kept = try versions(library, path)
        #expect(kept[0].action == .restore)
        #expect(try library.data(versionPath(kept[0])) == beforeRestore)

        try restore(library, kept[0], path)
        #expect((try library.text(path)).hasSuffix("new text\n\n## 原始记录\n\n> one\n\n> two\n"))
        #expect(try library.store.loadMemory(relativePath: path).note.title == "Changed")
    }

    @Test("Restoring a verbatim memory to its first version gives the original back")
    func restoreRaw() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note(status: "raw"))
        try update(library, replace(path, "second line", "2nd line"))
        try restore(library, try #require(try versions(library, path).first), path)
        let body = try library.store.loadMemory(relativePath: path).note.body
        #expect(body == "first line\nsecond line\n")
    }

    @Test("Restoring what is already there writes nothing")
    func restoreSame() throws {
        let library = try makeLibrary()
        let path = try library.write("工作/a.md", note())
        try library.write(".knot/history/knot-1/20260101T000000.000Z_edit_knot.md", note())
        let result = try restore(library, try #require(try versions(library, path).first), path)
        #expect(result.note.title == "Sample")
        #expect(try library.data(path) == Data(note().utf8))
        #expect(try versions(library, path).count == 1)
    }

    // MARK: - Trash and archive

    private func image(_ library: Library, _ name: String) throws -> String {
        try library.write("assets/2026-12/\(name)", name)
    }

    private func trash(_ library: Library, _ path: String) throws -> TrashMemoryResult {
        try library.store.trashMemoryAndRebuildIndex(relativePath: path, taxonomy: taxonomy, trash: library.trash)
    }

    @Test("Trashing takes the versions and images only they used")
    func trashWithHistory() throws {
        let library = try makeLibrary()
        let only = try image(library, "only.png")
        let shared = try image(library, "shared.png")
        let path = try library.write("工作/a.md", note(body: "![a](../\(only)) ![b](../\(shared))\n"))
        try update(library, replace(path, "![a](../\(only)) ![b](../\(shared))", "text"))
        // Another memory's kept version still uses one of them.
        try library.write(".knot/history/other/20260101T000000.000Z_edit_knot.md", "![b](../\(shared))")

        let result = try trash(library, path)
        #expect(result.trashedAttachmentPaths == [only])
        #expect(!library.exists(".knot/history/knot-1"))
        #expect(library.exists(".trash-test/knot-1"))
        #expect(library.exists(shared))
    }

    @Test("Versions shared with another memory or an archived one stay")
    func trashShared() throws {
        for other in ["生活/b.md", ".knot/archive/生活/b.md"] {
            let library = try makeLibrary()
            let only = try image(library, "only.png")
            let path = try library.write("工作/a.md", note(body: "![a](../\(only))\n"))
            try update(library, replace(path, "![a](../\(only))", "text"))
            try library.write(other, note())
            let result = try trash(library, path)
            #expect(result.trashedAttachmentPaths.isEmpty)
            #expect(library.exists(".knot/history/knot-1"))
            #expect(library.exists(only))
        }
    }

    @Test("Archiving moves images but not versions, and undo follows renamed images")
    func archiveAndUndo() throws {
        let library = try makeLibrary()
        let picture = try image(library, "p.png")
        let path = try library.write("工作/a.md", note(body: "![a](../\(picture)) old\n"))
        try update(library, replace(path, " old", " new"))

        let run = try library.store.archiveMemoriesAndRebuildIndex(
            relativePaths: [path], taxonomy: taxonomy, reason: .manual)
        #expect(run.attachments.map(\.from) == [picture])
        #expect(library.exists(".knot/history/knot-1"))

        try library.write(picture, "another file took the name")
        let restored = try library.store.restoreArchivedRun(run, taxonomy: taxonomy)
        #expect(restored.failures.isEmpty)
        let kept = try versions(library, path)
        #expect(kept.count == 1)
        #expect((try library.text(versionPath(kept[0]))).contains("../assets/2026-12/p%20%282%29.png"))
        #expect((try library.text(path)).contains("../assets/2026-12/p%20%282%29.png"))
    }

    // MARK: - Same title

    private func save(
        _ library: Library, title: String, category: String = "工作", policy: ExistingTitlePolicy = .refuse
    ) throws -> SaveAndReindexResult {
        try library.store.saveAndRebuildIndex(
            draft: MemoryDraft(title: title, category: category, body: "body", rawInput: "body"),
            taxonomy: taxonomy,
            onExistingTitle: policy
        )
    }

    @Test("Refusing an existing title reports the file that has it")
    func existingTitle() throws {
        let library = try makeLibrary()
        try library.write("工作/other-name.md", note(title: "Plan"))
        try library.write("工作/Untouched Name.md", "no front matter")

        #expect(throws: MemorySaveError.titleExists(relativePath: "工作/other-name.md", title: "Plan")) {
            try save(library, title: " plan ")
        }
        #expect(throws: MemorySaveError.titleExists(relativePath: "工作/Untouched Name.md", title: "Untouched Name")) {
            try save(library, title: "untouched name")
        }
        #expect(try save(library, title: "Plan", category: "生活").saved.relativePath == "生活/Plan.md")
        // Same file name after sanitizing, different title.
        #expect(try save(library, title: "a?b").saved.relativePath == "工作/ab.md")
        #expect(try save(library, title: "ab").saved.relativePath == "工作/ab (2).md")
        #expect(try save(library, title: "Plan", policy: .addSuffix).saved.relativePath == "工作/Plan.md")
        #expect(try save(library, title: "Plan", policy: .addSuffix).saved.relativePath == "工作/Plan (2).md")
    }

    @Test("Of eight concurrent saves with one title only one succeeds")
    func concurrentSaves() throws {
        let library = try makeLibrary()
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var saved = 0
            var refused = 0
        }
        let counter = Counter()
        let store = library.store
        let taxonomy = self.taxonomy
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            do {
                _ = try store.saveAndRebuildIndex(
                    draft: MemoryDraft(title: "Once", category: "工作", body: "body", rawInput: "body"),
                    taxonomy: taxonomy,
                    onExistingTitle: .refuse
                )
                counter.lock.withLock { counter.saved += 1 }
            } catch is MemorySaveError {
                counter.lock.withLock { counter.refused += 1 }
            } catch {}
        }
        #expect(counter.saved == 1)
        #expect(counter.refused == 7)
    }
}
