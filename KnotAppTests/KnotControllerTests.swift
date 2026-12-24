import AppKit
import SwiftUI
import Testing
@testable import Flytrap
@testable import KnotCore

private final class MockAppLLMTransport: LLMTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [Result<LLMHTTPResponse, Error>]
    private var requests: [LLMHTTPRequest] = []

    init(responses: [Result<LLMHTTPResponse, Error>]) {
        self.responses = responses
    }

    func send(_ request: LLMHTTPRequest) async throws -> LLMHTTPResponse {
        lock.lock()
        requests.append(request)
        let next = responses.isEmpty
            ? Result<LLMHTTPResponse, Error>.failure(LLMError.networkError("No mock response queued"))
            : responses.removeFirst()
        lock.unlock()
        return try next.get()
    }

    func snapshotRequests() -> [LLMHTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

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

    private func makeFlow(
        _ settings: KnotSettingsStore,
        llmClient: OpenAICompatibleClient = OpenAICompatibleClient()
    ) -> KnotFlowController {
        KnotFlowController(
            settingsStore: settings,
            llmClient: llmClient,
            persistenceURL: base.appendingPathComponent("pending.json")
        )
    }

    private func configureLLM(_ settings: KnotSettingsStore) {
        var config = settings.config
        config.baseURL = "http://127.0.0.1:18080/v1"
        config.modelName = "mock-model"
        settings.config = config
    }

    private func chatResponse(_ content: String) throws -> Result<LLMHTTPResponse, Error> {
        let data = try JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["role": "assistant", "content": content]]]
        ])
        return .success(LLMHTTPResponse(statusCode: 200, body: data))
    }

    private func makeSmallPNG() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 4,
            pixelsHigh: 4,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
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
        flow.importAttachments([.file(file)])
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

        flow.importAttachments([.file(file)])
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
        flow.importAttachments([.file(file)])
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

    @Test(
        "Grilling attachment binds to the focused question at import start and submit waits for the copy",
        arguments: [(AppLanguage.zhHans, "A1: （附件：定位.png）"), (.en, "A1: (attachments: 定位.png)")]
    )
    func grillingAttachmentBindsFocusedQuestionAndWaitsForCopy(language: AppLanguage, answer: String) async throws {
        let library = try makeLibrary("A")
        let settings = makeSettings(root: library)
        settings.config.interfaceLanguage = language
        configureLLM(settings)

        let transport = MockAppLLMTransport(responses: [
            try chatResponse(#"{"action":"ask","questions":["几点去？","诊所在哪？"]}"#),
            try chatResponse(#"{"action":"draft","title":"洗牙","category":"生活","suggested_new_category":null,"tags":[],"summary":"洗牙预约","importance":"normal","body":"已预约洗牙。"}"#),
        ])
        let flow = makeFlow(settings, llmClient: OpenAICompatibleClient(transport: transport))

        flow.send(.updateInput("周三 牙医"))
        flow.send(.submitToAI)
        try await waitUntil("grilling") {
            if case .grilling = flow.state { return true }
            return false
        }

        let imageFile = base.appendingPathComponent("定位.png")
        try makeSmallPNG().write(to: imageFile)

        flow.grillingFocusedIndex = 1
        flow.importAttachments([.file(imageFile)])
        // Switching focus or submitting immediately must keep questionID = r1-q2 and wait for the copy.
        flow.grillingFocusedIndex = 0
        flow.send(.submitAnswers)
        if case .grilling = flow.state {
            // Expected to stay in grilling until copy finishes.
        } else {
            Issue.record("Expected submitAnswers to wait while attachment is copying")
        }

        try await waitUntil("preview") {
            if case .preview = flow.state { return true }
            return false
        }
        #expect(flow.state.currentAttachments.count == 1)
        #expect(flow.state.currentAttachments.first?.questionID == "r1-q2")

        let requests = transport.snapshotRequests()
        #expect(requests.count == 2)
        let secondRequestBody = String(data: requests[1].body, encoding: .utf8) ?? ""
        #expect(secondRequestBody.contains("诊所在哪？"))
        #expect(secondRequestBody.contains(answer))
    }

    // MARK: - Find

    private func openFind(
        _ settings: KnotSettingsStore,
        llmClient: OpenAICompatibleClient = OpenAICompatibleClient()
    ) async throws -> KnotFindController {
        let find = KnotFindController(settingsStore: settings, llmClient: llmClient)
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

    @Test("Find supplement copies into the memory's own library, deletes on cancel, and waits before verbatim append")
    func findSupplementAttachmentsLibraryCancelAndVerbatim() async throws {
        let a = try makeLibrary("A", files: ["研发/笔记.md": "原始正文\n"])
        let b = try makeLibrary("B", files: ["研发/另一条.md": "B 正文\n"])
        let settings = makeSettings(root: a)
        let find = try await openFind(settings)

        let pic1 = base.appendingPathComponent("截图1.png")
        try makeSmallPNG().write(to: pic1)

        // 1. Copy goes to A even after settings switch to B; cancelling removes the file from A.
        find.beginSupplementSelected()
        try await waitUntil("supplement open") { find.supplementState != nil }
        settings.updateRootDirectory(b.path)
        try await waitUntil("B loaded") { find.entry(for: "研发/另一条.md") != nil }

        find.importAttachments([.file(pic1)])
        try await waitUntil("attachment added") { find.supplementState?.attachments.count == 1 }
        let addedRef = try #require(find.supplementState?.attachments.first)
        #expect(FileManager.default.fileExists(atPath: a.appendingPathComponent(addedRef.relativePath).path))
        #expect(!FileManager.default.fileExists(atPath: b.appendingPathComponent(addedRef.relativePath).path))

        find.cancelSupplement()
        try await waitUntil("cancelled attachment removed") {
            !FileManager.default.fileExists(atPath: a.appendingPathComponent(addedRef.relativePath).path)
        }

        // 2. Submitting verbatim append before copy finishes waits, writes the link, and keeps the file.
        settings.updateRootDirectory(a.path)
        try await waitUntil("A reloaded") { find.selectedResult?.relativePath == "研发/笔记.md" }
        let pic2 = base.appendingPathComponent("截图2.png")
        try makeSmallPNG().write(to: pic2)

        find.beginSupplementSelected()
        try await waitUntil("supplement reopened") { find.supplementState != nil }
        find.importAttachments([.file(pic2)])
        find.appendSupplementVerbatim()
        #expect(find.supplementState != nil, "Verbatim append must wait for the copy")

        try await waitUntil("verbatim appended") { find.supplementState == nil && !find.isSaving }
        let noteText = try #require(read(a.appendingPathComponent("研发/笔记.md")))
        let expectedRel = "assets/\(month)/截图2.png"
        #expect(AttachmentLinks.referencedPaths(in: noteText) == [expectedRel])
        #expect(FileManager.default.fileExists(atPath: a.appendingPathComponent(expectedRel).path))
    }

    @Test("AI supplement attachments are cleaned up on cancel or when removed in editor, and kept when saved")
    func findAISupplementAttachmentLifecycle() async throws {
        let library = try makeLibrary("A", files: ["研发/笔记.md": "原始正文\n"])
        let settings = makeSettings(root: library)
        configureLLM(settings)

        let transport = MockAppLLMTransport(responses: [
            try chatResponse(#"{"body":"AI 整合版本 1","summary":"摘要 1"}"#),
            try chatResponse(#"{"body":"AI 整合版本 2","summary":"摘要 2"}"#),
            try chatResponse(#"{"body":"AI 整合版本 3","summary":"摘要 3"}"#),
        ])
        let find = try await openFind(settings, llmClient: OpenAICompatibleClient(transport: transport))

        // 1. Cancel editing -> attachment deleted.
        let picCancel = base.appendingPathComponent("取消.png")
        try makeSmallPNG().write(to: picCancel)
        find.beginSupplementSelected()
        try await waitUntil("supplement 1") { find.supplementState != nil }
        find.importAttachments([.file(picCancel)])
        try await waitUntil("att 1") { find.supplementState?.attachments.count == 1 }
        let cancelRel = try #require(find.supplementState?.attachments.first?.relativePath)
        find.submitSupplementToAI()
        try await waitUntil("edit 1") { find.editState != nil }
        find.cancelEditing()
        try await waitUntil("cancel file removed") {
            !FileManager.default.fileExists(atPath: library.appendingPathComponent(cancelRel).path)
        }

        // 2. Delete the link line in editor, then save -> attachment deleted.
        let picRemoved = base.appendingPathComponent("删掉行.png")
        try makeSmallPNG().write(to: picRemoved)
        find.beginSupplementSelected()
        try await waitUntil("supplement 2") { find.supplementState != nil }
        find.importAttachments([.file(picRemoved)])
        try await waitUntil("att 2") { find.supplementState?.attachments.count == 1 }
        let removedRel = try #require(find.supplementState?.attachments.first?.relativePath)
        find.submitSupplementToAI()
        try await waitUntil("edit 2") { find.editState != nil }
        #expect(find.editState?.body.contains(removedRel) == true)
        find.updateEditBody("编辑里把图片那行删掉了")
        find.saveEditing()
        try await waitUntil("edit 2 saved") { find.editState == nil && !find.isSaving }
        #expect(!FileManager.default.fileExists(atPath: library.appendingPathComponent(removedRel).path))

        // 3. Keep the link line in editor, then save -> attachment stays on disk.
        let picKept = base.appendingPathComponent("保留.png")
        try makeSmallPNG().write(to: picKept)
        find.beginSupplementSelected()
        try await waitUntil("supplement 3") { find.supplementState != nil }
        find.importAttachments([.file(picKept)])
        try await waitUntil("att 3") { find.supplementState?.attachments.count == 1 }
        let keptRel = try #require(find.supplementState?.attachments.first?.relativePath)
        find.submitSupplementToAI()
        try await waitUntil("edit 3") { find.editState != nil }
        find.saveEditing()
        try await waitUntil("edit 3 saved") { find.editState == nil && !find.isSaving }
        let finalNote = try #require(read(library.appendingPathComponent("研发/笔记.md")))
        #expect(AttachmentLinks.referencedPaths(in: finalNote).contains(keptRel))
        #expect(FileManager.default.fileExists(atPath: library.appendingPathComponent(keptRel).path))
    }

    @Test("KnotAttachmentSource.read handles file URL, image only, image with text, and image with URL")
    func attachmentSourcePasteboardReading() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let file = base.appendingPathComponent("样例.txt")
        try write("hi", to: file)
        let png = makeSmallPNG()

        // 1. File URL
        pb.clearContents()
        _ = pb.writeObjects([file as NSURL])
        let fileSources = KnotAttachmentSource.read(from: pb)
        #expect(fileSources.count == 1)
        if case .file(let url) = fileSources.first {
            #expect(url.standardizedFileURL == file.standardizedFileURL)
        } else {
            Issue.record("Expected .file source")
        }

        // 2. Image only
        pb.clearContents()
        _ = pb.setData(png, forType: .png)
        let imageOnlySources = KnotAttachmentSource.read(from: pb)
        #expect(imageOnlySources.count == 1)
        if case .png(let data) = imageOnlySources.first {
            #expect(!data.isEmpty)
        } else {
            Issue.record("Expected .png source for image-only pasteboard")
        }

        // 3. Image + plain text -> falls back to normal text paste
        pb.clearContents()
        _ = pb.setString("普通文字内容", forType: .string)
        _ = pb.setData(png, forType: .png)
        #expect(KnotAttachmentSource.read(from: pb).isEmpty)

        // 4. Image + URL -> keeps the image
        pb.clearContents()
        _ = pb.setString("https://example.com/image.png", forType: .string)
        _ = pb.setData(png, forType: .png)
        let imageWithURLSources = KnotAttachmentSource.read(from: pb)
        #expect(imageWithURLSources.count == 1)
        if case .png(let data) = imageWithURLSources.first {
            #expect(!data.isEmpty)
        } else {
            Issue.record("Expected .png source for image + URL pasteboard")
        }
    }

    @Test("The drop area hands every dropped file to the current target and refuses files without one")
    func dropAreaPassesFilesToTarget() throws {
        let first = URL(fileURLWithPath: "/tmp/报价单.pdf")
        let second = URL(fileURLWithPath: "/tmp/合影.png")
        let drag = FileDrag([first, second])
        defer { drag.draggingPasteboard.releaseGlobally() }
        let target = AttachmentTargetStub()
        let area = KnotFileDropArea.Area(frame: .zero)
        #expect(area.registeredDraggedTypes == [.fileURL])
        var targeted: [Bool] = []
        area.onTargetedChange = { targeted.append($0) }

        #expect(area.draggingEntered(drag).isEmpty)
        #expect(!area.performDragOperation(drag))
        #expect(targeted.isEmpty)

        area.target = { target }
        #expect(area.draggingEntered(drag) == .copy)
        #expect(area.performDragOperation(drag))
        area.draggingEnded(drag)
        #expect(targeted == [true, false])
        let paths = target.sources.map { source in
            if case .file(let url) = source { return url.path }
            return "not a file"
        }
        #expect(paths == [first.path, second.path])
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

@MainActor
private final class AttachmentTargetStub: KnotAttachmentTarget {
    let canAcceptAttachments = true
    var sources: [KnotAttachmentSource] = []

    func importAttachments(_ sources: [KnotAttachmentSource]) {
        self.sources += sources
    }
}

/// A drag that carries `urls` on its own pasteboard.
private final class FileDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingDestinationWindow: NSWindow? = nil
    let draggingSourceOperationMask: NSDragOperation = .copy
    let draggingLocation = NSPoint.zero
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    init(_ urls: [URL]) {
        draggingPasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions,
        for view: NSView?,
        classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
