import AppKit
import SwiftUI
import Testing
@testable import Flytrap
@testable import KnotCore

/// App-side behavior that protects user data: attachments still being copied, switching libraries,
/// stale editors, and text an input method has not committed yet. Uses temporary folders,
/// a throwaway defaults suite and an empty keychain; nothing touches the user's library or settings.
@Suite("App controllers", .serialized)
@MainActor
final class KnotControllerTests {
    private struct EmptyKeychain: KeychainStoring {
        func save(secret: String, account: String) throws {}
        func load(account: String) throws -> String? { nil }
        func delete(account: String) throws {}
    }

    private static let defaultsSuite = "app.knotmemo.knot.tests"
    private let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("knot-app-tests-\(UUID().uuidString)", isDirectory: true)
    private let month = FrontMatterCodec.formatLocalDate(Date(), timeZone: .current).prefix(7) // yyyy-MM

    deinit {
        try? FileManager.default.removeItem(at: base)
        UserDefaults(suiteName: Self.defaultsSuite)?.removePersistentDomain(forName: Self.defaultsSuite)
    }

    // MARK: - Helpers

    private func makeLibrary(_ name: String, files: [String: String] = [:]) throws -> URL {
        let root = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try TaxonomyStore(rootDirectory: root).loadOrCreate(defaultLanguage: .zhHans)
        for (path, text) in files { try write(text, to: root.appendingPathComponent(path)) }
        return root
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    private func makeSettings(root: URL) -> KnotSettingsStore {
        let defaults = UserDefaults(suiteName: Self.defaultsSuite)!
        defaults.removePersistentDomain(forName: Self.defaultsSuite)
        let settings = KnotSettingsStore(defaults: defaults, keychain: EmptyKeychain())
        settings.updateRootDirectory(root.path)
        return settings
    }

    private func makeFlow(_ settings: KnotSettingsStore) -> KnotFlowController {
        KnotFlowController(settingsStore: settings, persistenceURL: base.appendingPathComponent("pending.json"))
    }

    private func waitUntil(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<1000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        Issue.record("Timed out: \(what)")
        throw CancellationError()
    }

    // MARK: - Attachments

    @Test("Saving right after dropping a file waits for the copy and keeps the attachment")
    func savingWaitsForAttachmentCopy() async throws {
        let library = try makeLibrary("A")
        let flow = makeFlow(makeSettings(root: library))
        let file = base.appendingPathComponent("报告.txt")
        try write("附件内容", to: file)

        flow.send(.updateInput("带附件的记忆"))
        flow.importAttachments(from: [file])
        flow.handleSecondarySubmit()
        #expect(flow.canAcceptAttachments, "The save must not start before the copy finished")

        try await waitUntil("saved") { flow.lastSavedRelativePath != nil }
        let note = try #require(read(library.appendingPathComponent(flow.lastSavedRelativePath!)))
        #expect(AttachmentLinks.referencedPaths(in: note) == ["assets/\(month)/报告.txt"])
        #expect(read(library.appendingPathComponent("assets/\(month)/报告.txt")) == "附件内容")
    }

    @Test("A file still being copied does not end up in the next draft after discarding")
    func discardingWhileCopying() async throws {
        let library = try makeLibrary("A")
        let flow = makeFlow(makeSettings(root: library))
        let file = base.appendingPathComponent("报告.txt")
        try write("附件内容", to: file)

        flow.importAttachments(from: [file])
        flow.handleDiscard()
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(flow.state.currentAttachments.isEmpty)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent("assets/\(month)").path)) ?? []
        #expect(left.isEmpty)
    }

    @Test("Switching libraries moves draft attachments and never touches a same-named file there", arguments: [true, false])
    func switchingLibraryMovesAttachments(save: Bool) async throws {
        let a = try makeLibrary("A")
        let b = try makeLibrary("B", files: ["assets/\(month)/图.png": "B 自己的图"])
        let settings = makeSettings(root: a)
        let flow = makeFlow(settings)
        let file = base.appendingPathComponent("图.png")
        try write("草稿的图", to: file)
        flow.send(.updateInput("带图的记忆"))
        flow.importAttachments(from: [file])
        try await waitUntil("imported") { flow.state.currentAttachments.count == 1 }
        let old = try #require(flow.state.currentAttachments.first).relativePath

        settings.updateRootDirectory(b.path)
        try await waitUntil("moved") { flow.state.currentAttachments.first?.relativePath != old }
        let moved = try #require(flow.state.currentAttachments.first).relativePath
        #expect(read(b.appendingPathComponent(moved)) == "草稿的图")
        try await waitUntil("old copy removed") { read(a.appendingPathComponent(old)) == nil }

        if save {
            flow.handleSecondarySubmit()
            try await waitUntil("saved") { flow.lastSavedRelativePath != nil }
            let note = try #require(read(b.appendingPathComponent(flow.lastSavedRelativePath!)))
            #expect(AttachmentLinks.referencedPaths(in: note) == [moved])
        } else {
            flow.handleDiscard()
            try await waitUntil("draft copy removed") { read(b.appendingPathComponent(moved)) == nil }
        }
        #expect(read(b.appendingPathComponent("assets/\(month)/图.png")) == "B 自己的图")
    }

    // MARK: - Find

    private func openFind(_ settings: KnotSettingsStore) async throws -> KnotFindController {
        let find = KnotFindController(settingsStore: settings)
        find.enter()
        try await waitUntil("results") { !find.results.isEmpty }
        return find
    }

    @Test("Return right after typing acts on what was typed, not on the previous results")
    func returnWaitsForSearch() async throws {
        let find = try await openFind(makeSettings(root: makeLibrary("A", files: ["研发/笔记.md": "正文\n"])))
        var created: String?
        find.onCreateNoteFromQuery = { created = $0 }
        find.query = "没有这个词"
        find.handleReturnKey()
        #expect(created == nil)
        try await waitUntil("new note") { created != nil }
        #expect(created == "没有这个词")
    }

    @Test("The editor opens the current file, and saving over an outside change is refused")
    func editorUsesCurrentFile() async throws {
        let library = try makeLibrary("A", files: ["研发/笔记.md": "第一版\n"])
        let file = library.appendingPathComponent("研发/笔记.md")
        let find = try await openFind(makeSettings(root: library))

        try write("别处改过\n", to: file)
        find.beginEditingSelected()
        try await waitUntil("editor") { find.editState != nil }
        #expect(find.editState?.body == "别处改过\n")

        try write("又在别处改了\n", to: file)
        find.updateEditBody("我的改动")
        find.saveEditing()
        try await waitUntil("save finished") { !find.isSaving }
        #expect(read(file) == "又在别处改了\n")
        #expect(find.editState?.body == "我的改动", "The unsaved text must stay in the editor")
    }

    @Test("An edit started before switching libraries is saved to its own library")
    func editStaysInItsLibrary() async throws {
        let a = try makeLibrary("A", files: ["研发/同名.md": "A 的正文\n"])
        let b = try makeLibrary("B", files: ["研发/同名.md": "B 的正文\n"])
        let settings = makeSettings(root: a)
        let find = try await openFind(settings)
        find.beginEditingSelected()
        try await waitUntil("editor") { find.editState != nil }
        find.updateEditBody("A 改过")

        settings.updateRootDirectory(b.path)
        try await waitUntil("B loaded") { find.entry(for: "研发/同名.md")?.note.body == "B 的正文\n" }
        find.saveEditing()
        try await waitUntil("saved") { find.editState == nil }
        #expect(read(a.appendingPathComponent("研发/同名.md"))?.contains("A 改过") == true)
        #expect(read(b.appendingPathComponent("研发/同名.md")) == "B 的正文\n")
    }

    // MARK: - Input method

    private final class Model: ObservableObject {
        @Published var title = "标题"
    }

    private struct TitleField: View {
        @ObservedObject var model: Model
        var body: some View { TextField("", text: $model.title).frame(width: 200) }
    }

    @Test("Clicking a button first commits text the input method still holds")
    func committingMarkedText() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let none = NSRange(location: NSNotFound, length: 0)

        let textView = EditableTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = textView
        window.makeFirstResponder(textView)
        textView.insertText("今天", replacementRange: none)
        #expect(EditableTextView.commitMarkedText(in: window) == nil)
        textView.setMarkedText("kaihui", selectedRange: NSRange(location: 6, length: 0), replacementRange: none)
        #expect(EditableTextView.commitMarkedText(in: window) == "今天kaihui")
        #expect(!textView.hasMarkedText())

        // Title and tag fields use the window's field editor; the SwiftUI binding must get the text too.
        let model = Model()
        let host = NSHostingView(rootView: TitleField(model: model))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func textField(in view: NSView) -> NSTextField? {
            (view as? NSTextField) ?? view.subviews.lazy.compactMap { textField(in: $0) }.first
        }
        let field = try #require(textField(in: host))
        window.makeFirstResponder(field)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.setMarkedText("er", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        EditableTextView.commitMarkedText(in: window)
        try await waitUntil("binding updated") { model.title == "标题er" }
    }
}
