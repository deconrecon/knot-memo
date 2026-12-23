import Combine
import Foundation
import Testing
@testable import Flytrap
@testable import KnotCore

/// The history view in Find: which changes keep a version, restoring, and leaving the view.
@Suite("Find history", .serialized)
@MainActor
final class KnotHistoryControllerTests {
    private struct EmptyKeychain: KeychainStoring {
        func save(secret: String, account: String) throws {}
        func load(account: String) throws -> String? { nil }
        func delete(account: String) throws {}
    }

    private static let defaultsSuite = "app.knotmemo.knot.history-tests"
    private static let path = "分类/甲.md"
    private let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("knot-history-tests-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: base)
        UserDefaults(suiteName: Self.defaultsSuite)?.removePersistentDomain(forName: Self.defaultsSuite)
    }

    // MARK: - Helpers

    private func makeLibrary(_ name: String) throws -> URL {
        let root = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("分类"), withIntermediateDirectories: true)
        _ = try TaxonomyStore(rootDirectory: root).loadOrCreate(defaultLanguage: .zhHans)
        for (id, title) in [("a", "甲"), ("b", "乙")] {
            try "---\nid: \(id)\ntitle: \(title)\ncategory: 分类\n---\n\n第一版\n\n- [ ] 事项\n".write(
                to: root.appendingPathComponent("分类/\(title).md"), atomically: true, encoding: .utf8
            )
        }
        return root
    }

    private func waitUntil(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<1000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        Issue.record("Timed out: \(what)")
        throw CancellationError()
    }

    private func makeFind(_ root: URL) async throws -> KnotFindController {
        let defaults = UserDefaults(suiteName: Self.defaultsSuite)!
        defaults.removePersistentDomain(forName: Self.defaultsSuite)
        let settings = KnotSettingsStore(defaults: defaults, keychain: EmptyKeychain())
        settings.updateRootDirectory(root.path)
        let find = KnotFindController(settingsStore: settings)
        find.enter()
        try await waitUntil("loaded") { find.results.count == 2 }
        find.select(relativePath: Self.path)
        return find
    }

    private func versions(_ root: URL) throws -> [MemoryHistoryVersion] {
        let store = MemoryStore(rootDirectory: root)
        return store.historyVersions(noteID: try store.loadMemory(relativePath: Self.path).note.id, relativePath: Self.path)
    }

    private func body(_ root: URL) throws -> String {
        try MemoryStore(rootDirectory: root).loadMemory(relativePath: Self.path).note.body
    }

    private func beginEditing(_ find: KnotFindController) async throws {
        find.beginEditing(relativePath: Self.path)
        try await waitUntil("editor") { find.editState != nil }
    }

    private func edit(_ find: KnotFindController, to body: String, fromSupplement: Bool = false) async throws {
        try await beginEditing(find)
        find.updateEditBody(body)
        find.editState?.isFromSupplement = fromSupplement
        find.saveEditing()
        try await waitUntil("saved") { find.editState == nil && find.lastChangedDate(for: Self.path) != nil && !find.isLoading }
    }

    private func openHistory(_ find: KnotFindController) async throws {
        find.beginHistory(relativePath: Self.path)
        try await waitUntil("history") { find.historyState?.diff != nil }
    }

    // MARK: - Tests

    @Test("Edit, supplement and append keep a labelled version; to-dos and importance do not")
    func keptActions() async throws {
        let root = try makeLibrary("A")
        let find = try await makeFind(root)

        let task = try #require(MemoryTasks.parse(body: try body(root)).first)
        find.toggleTask(task, in: Self.path)
        try await waitUntil("toggled") { !find.isWritingToDisk }
        find.setImportance(.high, for: Self.path)
        try await waitUntil("importance") { !find.isWritingToDisk }
        #expect(try versions(root).isEmpty)

        try await edit(find, to: "第二版")
        #expect(try versions(root).map(\.action) == [.edit])

        try await edit(find, to: "第三版", fromSupplement: true)
        #expect(try versions(root).map(\.action) == [.supplement, .edit])

        find.beginSupplement(relativePath: Self.path)
        try await waitUntil("supplement") { find.supplementState != nil }
        find.updateSupplementInput("再记一句")
        find.appendSupplementVerbatim()
        try await waitUntil("appended") { find.supplementState == nil && !find.isWritingToDisk }
        #expect(try versions(root).map(\.action) == [.append, .supplement, .edit])
    }

    @Test("History opens on the newest version; restoring brings it back and can be undone")
    func restore() async throws {
        let root = try makeLibrary("A")
        let find = try await makeFind(root)
        try await edit(find, to: "第二版")
        try await edit(find, to: "第三版")

        try await openHistory(find)
        let opened = try #require(find.historyState)
        #expect(opened.versions == (try versions(root)))
        #expect(opened.selectedIndex == 0)
        #expect(opened.diff?.isEmpty == false)
        #expect(find.busyRelativePath == Self.path)
        #expect(!find.isBusyWithNote)

        find.moveHistorySelection(delta: 1)
        try await waitUntil("second") { find.historyState?.diff != nil }
        #expect(find.historyState?.selectedIndex == 1)
        #expect(find.historyState?.diff != opened.diff)

        find.restoreSelectedVersion()
        #expect(find.isWritingToDisk)
        try await waitUntil("restored") { find.historyState == nil && !find.isWritingToDisk && !find.isLoading }
        #expect(try body(root).hasPrefix("第一版"))
        #expect(find.selectedResult?.relativePath == Self.path)
        #expect(try versions(root).map(\.action) == [.restore, .edit, .edit])

        try await openHistory(find)
        find.restoreSelectedVersion()
        try await waitUntil("undone") { find.historyState == nil && !find.isWritingToDisk }
        #expect(try body(root) == "第三版" || body(root) == "第三版\n")
    }

    @Test("The preview shows the new text as soon as the editor, the supplement or the history closes")
    func previewIsNeverStale() async throws {
        let root = try makeLibrary("A")
        let find = try await makeFind(root)
        var shown: [String] = []
        // Published values arrive just before they change, so this is what the preview shows first.
        func recordClosing<Value>(_ state: Published<Value?>.Publisher) -> AnyCancellable {
            state.zip(state.dropFirst()).filter { $0 != nil && $1 == nil }
                .sink { _ in shown.append(find.entry(for: Self.path)?.note.body.trimmingCharacters(in: .newlines) ?? "-") }
        }
        let observers = [recordClosing(find.$editState), recordClosing(find.$supplementState), recordClosing(find.$historyState)]
        defer { observers.forEach { $0.cancel() } }
        var saved: [String] = []

        try await edit(find, to: "第二版")
        saved.append(try body(root).trimmingCharacters(in: .newlines))

        find.beginSupplement(relativePath: Self.path)
        try await waitUntil("supplement") { find.supplementState != nil }
        find.updateSupplementInput("再记一句")
        find.appendSupplementVerbatim()
        try await waitUntil("appended") { find.supplementState == nil && !find.isLoading }
        saved.append(try body(root).trimmingCharacters(in: .newlines))

        try await openHistory(find)
        find.restoreSelectedVersion()
        try await waitUntil("restored") { find.historyState == nil && !find.isLoading }
        saved.append(try body(root).trimmingCharacters(in: .newlines))

        #expect(shown == saved)
        #expect(Set(saved).count == 3) // restoring keeps the original record the supplement added
    }

    @Test("Selecting, searching, editing and switching libraries leave the history")
    func leaving() async throws {
        let root = try makeLibrary("A")
        let find = try await makeFind(root)
        try await edit(find, to: "第二版")

        try await openHistory(find)
        find.select(relativePath: "分类/乙.md")
        #expect(find.historyState == nil)

        find.select(relativePath: Self.path)
        try await openHistory(find)
        find.query = "第二版"
        #expect(find.historyState == nil)
        try await waitUntil("searched") { find.results.count == 1 }

        try await openHistory(find)
        try await beginEditing(find)
        #expect(find.historyState == nil)
        find.cancelEditing()

        try await openHistory(find)
        find.settingsStore.updateRootDirectory(try makeLibrary("B").path)
        try await waitUntil("switched") { find.historyState == nil }
    }

    @Test("Restoring a deleted version changes nothing, says so and drops it from the list")
    func missingVersion() async throws {
        let root = try makeLibrary("A")
        let find = try await makeFind(root)
        try await edit(find, to: "第二版")
        try await edit(find, to: "第三版")
        try await openHistory(find)
        #expect(find.historyState?.versions.count == 2)
        let folder = root.appendingPathComponent("\(MemoryStore.historyRelativeRoot)/a")
        func deleteSelected() throws {
            let state = try #require(find.historyState)
            try FileManager.default.removeItem(
                at: folder.appendingPathComponent(state.versions[state.selectedIndex].fileName)
            )
        }
        let before = try body(root)

        try deleteSelected()
        find.restoreSelectedVersion()
        try await waitUntil("list re-read") {
            find.historyState?.versions.count == 1 && find.historyState?.diff != nil
        }
        #expect(try body(root) == before)
        #expect(find.toastMessage == find.settingsStore.t(.findHistoryVersionMissing))
        #expect(find.toastIsError)
        #expect(find.historyState?.isRestoring == false)

        try deleteSelected()
        find.restoreSelectedVersion()
        try await waitUntil("closed") { find.historyState == nil }
        #expect(try body(root) == before)
        #expect(find.toastMessage == find.settingsStore.t(.findHistoryVersionMissing))
        #expect(find.lastChangedDate(for: Self.path) == nil)
    }

    @Test("When the old version cannot be kept, saving changes nothing and the editor keeps the text")
    func historyNotWritable() async throws {
        let root = try makeLibrary("A")
        let find = try await makeFind(root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".knot"), withIntermediateDirectories: true)
        try "占位".write(to: root.appendingPathComponent(MemoryStore.historyRelativeRoot), atomically: true, encoding: .utf8)

        let before = try body(root)
        try await beginEditing(find)
        find.updateEditBody("写不进去")
        find.saveEditing()
        try await waitUntil("failed") { !find.isSaving }
        #expect(try body(root) == before)
        #expect(find.editState?.body == "写不进去")
        #expect(find.toastMessage == find.settingsStore.t(.findHistoryNotSaved))
    }
}
