import AppKit
import Foundation
import Testing
@testable import Flytrap
@testable import KnotCore

/// The selectable text in Find's right column: layout, what can be clicked, selection and copying.
@Suite("Reading view", .serialized)
@MainActor
struct KnotReadingViewTests {
    private struct EmptyKeychain: KeychainStoring {
        func save(secret: String, account: String) throws {}
        func load(account: String) throws -> String? { nil }
        func delete(account: String) throws {}
    }

    private final class KeyablePanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    // MARK: - Helpers

    private func content(
        _ body: String,
        id: String = "a",
        title: String = "标题",
        metadata: String = "分类 · 记于 12-20",
        changedLink: String? = nil,
        canToggle: Bool = true,
        supplement: String? = "+ 补充",
        root: URL? = nil
    ) -> KnotReadingContent {
        KnotReadingContent(id: id, page: .memory(.init(
            title: title,
            metadata: metadata,
            changedLink: changedLink,
            body: body,
            todayString: "2026-12-23",
            canToggleTasks: canToggle,
            supplementTitle: supplement,
            rootDirectoryURL: root
        )))
    }

    /// An offscreen panel as wide as the real column.
    private func show(_ content: KnotReadingContent) -> (NSPanel, KnotReadingScrollView) {
        let panel = KeyablePanel(
            contentRect: NSRect(x: -5000, y: -5000, width: 419, height: 400),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 419, height: 400))
        panel.contentView = root
        let scrollView = KnotReadingScrollView(frame: NSRect(x: 0, y: 0, width: 419, height: 360))
        root.addSubview(scrollView)
        scrollView.textView.apply(content, theme: .paper)
        return (panel, scrollView)
    }

    private func range(_ substring: String, in view: KnotReadingTextView) -> NSRange {
        (view.string as NSString).range(of: substring)
    }

    /// Copy of everything from the start of `first` to the end of `last`.
    private func copy(_ view: KnotReadingTextView, from first: String, through last: String) -> String {
        let start = range(first, in: view).location
        view.setSelectedRange(NSRange(location: start, length: NSMaxRange(range(last, in: view)) - start))
        return view.selectedCopyText()
    }

    private func copyAll(_ view: KnotReadingTextView) -> String {
        view.selectAll(nil)
        return view.selectedCopyText()
    }

    /// Height of the paragraph containing `substring`, without the space above it.
    private func height(of substring: String, in view: KnotReadingTextView) -> CGFloat {
        let layout = view.layoutManager!
        layout.ensureLayout(for: view.textContainer!)
        let paragraph = (view.string as NSString).paragraphRange(for: range(substring, in: view))
        var height: CGFloat = 0
        layout.enumerateLineFragments(
            forGlyphRange: layout.glyphRange(forCharacterRange: paragraph, actualCharacterRange: nil)
        ) { _, used, _, _, _ in
            height += used.height
        }
        return height
    }

    private func action(_ view: KnotReadingTextView, at index: Int) -> KnotReadingAction.Kind? {
        view.layoutManager!.ensureLayout(for: view.textContainer!)
        let rect = view.hitRect(forCharacterAt: index)
        let origin = view.textContainerOrigin
        return view.action(at: NSPoint(x: rect.midX + origin.x, y: rect.midY + origin.y))?.action
    }

    // MARK: - Copy

    @Test("copied text is what is shown, with markers written as Markdown")
    func copyWholeDocument() {
        let (_, scrollView) = show(content("""
        第一段第一行
        第二行 **加粗**

        - 甲
          - 乙
        1. 丙
        - [ ] 事项 📅 2026-12-25
        - [x] 做完的 ✅ 2026-12-13
        > 引用
        """))
        #expect(copyAll(scrollView.textView) == """
        标题
        分类 · 记于 12-20

        第一段第一行
        第二行 加粗

        - 甲
          - 乙
        1. 丙
        - [ ] 事项 📅 2026-12-25
        - [x] 做完的
        引用
        """)
    }

    @Test("half a word, a span over blocks, and an item's marker")
    func copyParts() {
        let (_, scrollView) = show(content("alpha beta\n\ngamma\n- 一项\n- 两项\n- 三项\n- [ ] 四项"))
        let view = scrollView.textView
        #expect(copy(view, from: "pha", through: "be") == "pha be")
        #expect(copy(view, from: "beta", through: "gam") == "beta\n\ngam")
        #expect(copy(view, from: "gamma", through: "一项") == "gamma\n- 一项")
        // From the first item's text down: its marker comes along.
        #expect(copy(view, from: "一项", through: "三项") == "- 一项\n- 两项\n- 三项")
        #expect(copy(view, from: "四项", through: "四项") == "四项")
        // Within one line it does not.
        #expect(copy(view, from: "两", through: "两项") == "两项")
    }

    @Test("thumbnails, the supplement entry and diff signs copy as nothing")
    func copyOmitsDecorations() {
        let (_, scrollView) = show(content("前面\n![](assets/a.png) ![](assets/b.png)\n后面"))
        let view = scrollView.textView
        #expect(copyAll(view) == "标题\n分类 · 记于 12-20\n\n前面\n后面")
        view.setSelectedRange(range("+ 补充", in: view))
        #expect(view.selectedCopyText() == "")

        let diff = KnotReadingContent(id: "d", page: .diff(.init(rows: [
            .note("说明"),
            .line(.returns, "回来的行", 0..<2),
            .skip,
            .line(.goes, "去掉的行", nil),
        ])))
        view.apply(diff, theme: .paper)
        #expect(copyAll(view) == "说明\n回来的行\n去掉的行")
        view.setSelectedRange(NSRange(location: range("⋯", in: view).location, length: view.string.utf16.count - range("⋯", in: view).location))
        #expect(view.selectedCopyText() == "去掉的行")
    }

    @Test("the pasteboard gets plain text only, also for dragging the selection out")
    func pasteboardTypes() {
        let (_, scrollView) = show(content("- 甲\n- 乙"))
        let view = scrollView.textView
        let pasteboard = NSPasteboard(name: .init("app.knotmemo.knot.reading-tests.types"))
        defer { pasteboard.releaseGlobally() }
        view.setSelectedRange(range("甲", in: view))
        pasteboard.clearContents()
        #expect(view.writeSelection(to: pasteboard, types: view.writablePasteboardTypes))
        #expect(view.writablePasteboardTypes == [.string])
        #expect(pasteboard.string(forType: .string) == "甲")
    }

    // MARK: - Layout

    @Test("line heights match the SwiftUI text they replaced")
    func lineHeights() {
        let long = String(repeating: "长", count: 40)
        let (_, scrollView) = show(content("短句\n\n\(long)\n\n符号 ☐ ℃ ★\n\n- [ ] 一行待办"))
        let view = scrollView.textView
        #expect(height(of: "标题", in: view) == 24)
        #expect(height(of: "短句", in: view) == 17)
        #expect(height(of: long, in: view) == 39.5)
        #expect(height(of: "☐", in: view) == 17)
        #expect(height(of: "一行待办", in: view) == 21)
    }

    @Test("thumbnails sit side by side and wrap")
    func thumbnailRows() {
        let links = (0..<7).map { "![](assets/\($0).png)" }.joined(separator: " ")
        let (_, scrollView) = show(content(links))
        let view = scrollView.textView
        view.layoutManager!.ensureLayout(for: view.textContainer!)
        let first = range("\u{FFFC}", in: view).location
        // 64pt and an 8pt gap: five fit in 371pt.
        let rects = (0..<7).map { view.hitRect(forCharacterAt: first + $0 * 2) }
        #expect(rects.map(\.minX) == [0, 72, 144, 216, 288, 0, 72])
        #expect(rects[5].minY == rects[0].minY + 72)
    }

    // MARK: - Actions

    @Test("checkbox, links, thumbnail and supplement entry answer to clicks; text and blank space do not")
    func hitTesting() throws {
        let root = URL(fileURLWithPath: "/tmp/knot-reading-tests", isDirectory: true)
        let (_, scrollView) = show(content(
            "- [ ] 事项\n[网站](https://example.com)\n![](assets/a.png)",
            changedLink: "今天改过",
            root: root
        ))
        let view = scrollView.textView
        let task = try #require(MemoryTasks.parse(body: "- [ ] 事项").first)
        let box = range("\u{FFFC}", in: view).location
        // A cell that tracks the mouse would swallow a drag that starts on it.
        let cell = view.textStorage?.attribute(.attachment, at: box, effectiveRange: nil) as? NSTextAttachment
        #expect((cell?.attachmentCell as? KnotDrawnCell)?.wantsToTrackMouse() == false)
        #expect(action(view, at: box) == .toggleTask(task))
        #expect(action(view, at: range("网站", in: view).location) == .openLink(URL(string: "https://example.com")!))
        #expect(action(view, at: range("改过", in: view).location) == .history)
        let thumbnail = (view.string as NSString).range(of: "\u{FFFC}", options: .backwards).location
        #expect(action(view, at: thumbnail) == .openImage(root.appendingPathComponent("assets/a.png")))
        #expect(action(view, at: range("补充", in: view).location) == .supplement)
        #expect(action(view, at: range("事项", in: view).location) == nil)
        #expect(action(view, at: range("标题", in: view).location) == nil)
        #expect(view.action(at: NSPoint(x: 5, y: 5)) == nil)
        #expect(view.action(at: NSPoint(x: 200, y: 350)) == nil)
        // Right of the last line, level with the supplement entry.
        let entry = view.hitRect(forCharacterAt: range("补充", in: view).location)
        #expect(view.action(at: NSPoint(x: 300, y: entry.midY + view.textContainerOrigin.y)) == nil)

        let names = view.accessibilityCustomActions()?.map(\.name)
        #expect(names == ["分类 · 记于 12-20 · 今天改过", "事项", "网站", "a.png", "+ 补充"])

        view.apply(content("- [ ] 事项", canToggle: false), theme: .paper)
        #expect(action(view, at: range("\u{FFFC}", in: view).location) == nil)
    }

    @Test("relative links open only files inside the library")
    func linkTargets() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-reading-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "x".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        func target(_ link: String) -> String? {
            KnotReadingTextView.openTarget(for: URL(string: link)!, rootDirectoryURL: root)?.lastPathComponent
        }
        #expect(target("../a.txt") == "a.txt")
        #expect(target("missing.txt") == nil)
        #expect(target("../../etc/hosts") == nil)
        #expect(target("https://example.com/page") == "page")
    }

    // MARK: - Focus and selection

    @Test("the text never takes focus, and dragging on it does not move the panel")
    func focusAndWindowDrag() {
        let (panel, scrollView) = show(content("短"))
        let view = scrollView.textView
        #expect(!view.acceptsFirstResponder)
        #expect(!view.mouseDownCanMoveWindow)
        #expect(!KnotNoWindowDrag.View().mouseDownCanMoveWindow)
        // Short text still fills the column, so the space below it is part of the view.
        #expect(view.frame.height == scrollView.contentSize.height)
        scrollView.setFrameSize(NSSize(width: 419, height: 300))
        scrollView.tile()
        #expect(view.frame.height == 300)
        #expect(panel.firstResponder !== view)
    }

    @Test("a redraw keeps the selection, an edit keeps the scroll position, another memory starts over")
    func updates() {
        let body = "- [ ] 事项\n\n" + (1...40).map { "第 \($0) 行" }.joined(separator: "\n\n")
        let (_, scrollView) = show(content(body))
        let view = scrollView.textView
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 200))
        view.setSelectedRange(NSRange(location: 3, length: 5))

        view.apply(content(body), theme: .paper)
        #expect(view.selectedRange() == NSRange(location: 3, length: 5))
        #expect(clip.bounds.origin.y == 200)

        view.apply(content(body.replacingOccurrences(of: "- [ ]", with: "- [x]")), theme: .paper)
        #expect(view.selectedRange().length == 0)
        #expect(clip.bounds.origin.y == 200)

        view.setSelectedRange(NSRange(location: 3, length: 5))
        view.apply(content(body, id: "b"), theme: .paper)
        #expect(view.selectedRange().length == 0)
        #expect(clip.bounds.origin.y == 0)
    }

    @Test("a selection made or clicked elsewhere clears this one; a repeated notification does not")
    func oneSelectionAtATime() throws {
        let (panel, scrollView) = show(content("可以选中的文字"))
        let view = scrollView.textView
        let field = NSTextField(frame: NSRect(x: 0, y: 370, width: 419, height: 24))
        field.stringValue = "query text"
        panel.contentView?.addSubview(field)
        panel.makeKeyAndOrderFront(nil)
        defer { panel.orderOut(nil) }
        panel.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        view.currentEvent = { nil }
        let selection = NSRange(location: 0, length: 3)
        view.setSelectedRange(selection)

        // What the search field does when SwiftUI redraws it during a drag.
        field.textColor = KnotTheme.paper.textNS
        field.font = NSFont.systemFont(ofSize: 17)
        NotificationCenter.default.post(
            name: NSTextView.didChangeSelectionNotification,
            object: editor,
            userInfo: ["NSOldSelectedCharacterRange": NSValue(range: NSRange(location: 0, length: 0))]
        )
        #expect(view.selectedRange() == selection)

        editor.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(view.selectedRange().length == 0)

        // Clicking where the cursor already is posts the same range again.
        view.setSelectedRange(selection)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: field.convert(NSPoint(x: 20, y: 10), to: nil),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        view.currentEvent = { click }
        NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: editor)
        #expect(view.selectedRange().length == 0)
    }

    // MARK: - Controller

    @Test("⌘C copies the selection when there is one and the raw body otherwise")
    func controllerCopy() async throws {
        let suite = "app.knotmemo.knot.reading-tests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let find = KnotFindController(
            settingsStore: KnotSettingsStore(defaults: defaults, keychain: EmptyKeychain()),
            observeSettings: false
        )
        let pasteboard = NSPasteboard(name: .init("app.knotmemo.knot.reading-tests.copy"))
        defer { pasteboard.releaseGlobally() }
        find.pasteboard = pasteboard
        let body = "- **甲**"
        let entry = StoredMemoryEntry(
            relativePath: "分类/甲.md",
            categoryFolder: "分类",
            note: MemoryNote(id: "a", title: "甲", category: "分类", created: Date(), body: body)
        )
        find.applyDebugGalleryState(
            isActive: true,
            snapshot: [entry],
            results: MemorySearch.recent(limit: 1, category: nil, in: [entry])
        )

        let (_, scrollView) = show(content(body))
        let view = scrollView.textView
        find.attachReadingTextView(view)
        find.copySelectedBody()
        #expect(pasteboard.string(forType: .string) == body)
        pasteboard.clearContents()
        find.copyReadingSelection()
        #expect(pasteboard.string(forType: .string) == nil)

        view.setSelectedRange(range("甲", in: view))
        #expect(find.hasReadingSelection)
        find.clearToast()
        find.copyReadingSelection()
        #expect(pasteboard.string(forType: .string) == "甲")
        #expect(find.hasCopiedReadingSelection)
        #expect(find.toastMessage == nil)
        // Another selection has not been copied yet.
        view.setSelectedRange(range("分类", in: view))
        #expect(find.hasReadingSelection)
        #expect(!find.hasCopiedReadingSelection)

        // A replaced view going away late must not unregister its successor.
        let (_, next) = show(content(body))
        find.attachReadingTextView(next.textView)
        find.detachReadingTextView(view)
        #expect(find.readingTextView === next.textView)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(!find.hasReadingSelection)
        next.textView.selectAll(nil)
        #expect(find.hasReadingSelection)
        find.detachReadingTextView(next.textView)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(find.readingTextView == nil)
        #expect(!find.hasReadingSelection)
    }
}
