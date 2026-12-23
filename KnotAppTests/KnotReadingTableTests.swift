import AppKit
import Foundation
import Testing
@testable import Flytrap
@testable import KnotCore

/// Markdown table parsing, layout, wide-table scrolling, link hit-testing, and Markdown copying.
@Suite("Reading tables", .serialized)
@MainActor
struct KnotReadingTableTests {
    private final class KeyablePanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    // MARK: - Helpers

    private func content(
        _ body: String,
        id: String = "a",
        title: String = "标题",
        metadata: String = "分类 · 记于 12-20",
        supplement: String? = "+ 补充"
    ) -> KnotReadingContent {
        KnotReadingContent(id: id, page: .memory(.init(
            title: title,
            metadata: metadata,
            body: body,
            todayString: "2026-12-23",
            canToggleTasks: true,
            supplementTitle: supplement
        )))
    }

    private func show(
        _ content: KnotReadingContent,
        width: CGFloat = 419,
        height: CGFloat = 360
    ) -> (NSPanel, KnotReadingScrollView) {
        let panel = KeyablePanel(
            contentRect: NSRect(x: -5000, y: -5000, width: width, height: height + 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height + 40))
        panel.contentView = root
        let scrollView = KnotReadingScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.addSubview(scrollView)
        scrollView.textView.apply(content, theme: .paper)
        return (panel, scrollView)
    }

    private func range(_ substring: String, in view: KnotReadingTextView) -> NSRange {
        (view.string as NSString).range(of: substring)
    }

    private func copy(_ view: KnotReadingTextView, from first: String, through last: String) -> String {
        let start = range(first, in: view).location
        let end = NSMaxRange(range(last, in: view))
        view.setSelectedRange(NSRange(location: start, length: end - start))
        return view.selectedCopyText()
    }

    private func copyAll(_ view: KnotReadingTextView) -> String {
        view.selectAll(nil)
        return view.selectedCopyText()
    }

    private func lineCount(of substring: String, in view: KnotReadingTextView) -> Int {
        let layout = view.layoutManager!
        layout.ensureLayout(for: view.textContainer!)
        let paragraph = (view.string as NSString).paragraphRange(for: range(substring, in: view))
        var count = 0
        layout.enumerateLineFragments(
            forGlyphRange: layout.glyphRange(forCharacterRange: paragraph, actualCharacterRange: nil)
        ) { _, _, _, _, _ in
            count += 1
        }
        return count
    }

    private func action(_ view: KnotReadingTextView, at index: Int) -> KnotReadingAction.Kind? {
        view.layoutManager!.ensureLayout(for: view.textContainer!)
        let rect = view.hitRect(forCharacterAt: index)
        let origin = view.textContainerOrigin
        return view.action(at: NSPoint(x: rect.midX + origin.x, y: rect.midY + origin.y))?.action
    }

    private func table(from block: KnotMarkdownBlocks.Block?) -> KnotMarkdownBlocks.Table? {
        guard case .table(_, let table) = block else { return nil }
        return table
    }

    // MARK: - Parsing

    @Test("parses tables with or without outer pipes, alignments, escaped pipes, and normalized row widths")
    func parseTableBasics() throws {
        let withOuter = KnotMarkdownBlocks.cachedParse("""
        | 默认 | 左对齐 | 居中 | 右对齐 |
        | --- | :--- | :---: | ---: |
        | a \\| b | 只有两格 |
        | 1 | 2 | 3 | 4 | 多余 |
        """)
        #expect(withOuter.mainBlocks.count == 1)
        let parsed = try #require(table(from: withOuter.mainBlocks.first))
        #expect(parsed.alignments == [.standard, .left, .center, .right])
        #expect(parsed.header == ["默认", "左对齐", "居中", "右对齐"])
        #expect(parsed.rows == [
            ["a | b", "只有两格", "", ""],
            ["1", "2", "3", "4"],
        ])

        let withoutOuter = KnotMarkdownBlocks.cachedParse("""
        名称 | 数量
        --- | ---:
        苹果 | 3
        梨 | 12
        """)
        let plain = try #require(table(from: withoutOuter.mainBlocks.first))
        #expect(plain.alignments == [.standard, .right])
        #expect(plain.header == ["名称", "数量"])
        #expect(plain.rows == [["苹果", "3"], ["梨", "12"]])
    }

    @Test("parses a table right after a paragraph and stops at prose, lists, headings, quotes, tasks, and fences")
    func parseBoundaries() throws {
        let doc = KnotMarkdownBlocks.cachedParse("""
        前一段
        | 甲 | 乙 |
        | --- | --- |
        | 1 | 2 |
        紧跟普通行

          | 缩进表 | 值 |
          | --- | --- |
          | A | B |
        - 列表项

        | 列 | 值 |
        | --- | --- |
        | X | Y |
        # 标题

        | 一 | 二 |
        | --- | --- |
        | 3 | 4 |
        > 引用

        | 任 | 务 |
        | --- | --- |
        | 5 | 6 |
        - [ ] 待办

        | 围 | 栏 |
        | --- | --- |
        | 7 | 8 |
        ```
        code
        ```
        """)

        let blocks = doc.mainBlocks
        #expect(blocks.count == 13)
        guard case .paragraph(_, _) = blocks[0],
              case .table(let firstTableID, let firstTable) = blocks[1],
              case .paragraph(_, _) = blocks[2],
              case .table(let indentedTableID, let indentedTable) = blocks[3],
              case .listItem(_, _, _, _) = blocks[4],
              case .table(_, _) = blocks[5],
              case .heading(_, _) = blocks[6],
              case .table(_, _) = blocks[7],
              case .blockquote(_, _) = blocks[8],
              case .table(_, _) = blocks[9],
              case .taskItem(_, _, _, _) = blocks[10],
              case .table(_, _) = blocks[11],
              case .codeBlock(_, let code) = blocks[12] else {
            Issue.record("Unexpected block sequence: \(blocks.count)")
            return
        }
        #expect(!doc.blankBefore.contains(firstTableID))
        #expect(doc.blankBefore.contains(indentedTableID))
        #expect(firstTable.rows == [["1", "2"]])
        #expect(indentedTable.header == ["缩进表", "值"])
        #expect(indentedTable.rows == [["A", "B"]])
        #expect(code == "code")
    }

    @Test("rejects mismatched delimiters, standalone rules, and tables inside code fences")
    func parseNonTables() throws {
        let mismatch = KnotMarkdownBlocks.cachedParse("""
        | 甲 | 乙 |
        | --- |
        | 1 | 2 |
        """)
        #expect(mismatch.mainBlocks.allSatisfy {
            if case .table = $0 { return false }
            return true
        })

        let ruleOnly = KnotMarkdownBlocks.cachedParse("""
        ---

        普通行
        ---
        """)
        #expect(ruleOnly.mainBlocks.allSatisfy {
            if case .table = $0 { return false }
            return true
        })

        let fenced = KnotMarkdownBlocks.cachedParse("""
        ```
        | 甲 | 乙 |
        | --- | --- |
        | 1 | 2 |
        ```
        """)
        #expect(fenced.mainBlocks.count == 1)
        guard case .codeBlock(_, let code) = fenced.mainBlocks.first else {
            Issue.record("Expected code block")
            return
        }
        #expect(code == "| 甲 | 乙 |\n| --- | --- |\n| 1 | 2 |")
    }

    @Test("parses single-column tables and extracts asset images from table cells")
    func parseSingleColumnAndImages() throws {
        let single = KnotMarkdownBlocks.cachedParse("""
        | 单列 |
        | :---: |
        | 第一行 |
        | 第二行 |
        """)
        let singleTable = try #require(table(from: single.mainBlocks.first))
        #expect(singleTable.alignments == [.center])
        #expect(singleTable.header == ["单列"])
        #expect(singleTable.rows == [["第一行"], ["第二行"]])

        let withImages = KnotMarkdownBlocks.cachedParse("""
        | 名称 | 示意图 |
        | --- | --- |
        | 架构 | ![](assets/a.png) |
        | 流程 | 说明 ![](../assets/b.png) |
        """)
        let imageTable = try #require(table(from: withImages.mainBlocks.first))
        #expect(imageTable.rows == [
            ["架构", ""],
            ["流程", "说明"],
        ])
        #expect(withImages.imageRelativePaths == ["assets/a.png", "assets/b.png"])
    }

    // MARK: - Copy

    @Test("copies single-cell spans raw and multi-cell spans as Markdown tables")
    func copySelections() {
        let (_, scrollView) = show(content("""
        前段文字

        | 名称 | 说明 | 数值 |
        | :--- | :---: | ---: |
        | 项 \\| 甲 | 第一行<br>第二行 | 100 |
        | 项乙 |  | 200 |

        后段文字
        """))
        let view = scrollView.textView

        // Inside a single cell: no escaping of `|`, `<br>` stays a plain newline.
        #expect(copy(view, from: "项 | 甲", through: "项 | 甲") == "项 | 甲")
        #expect(copy(view, from: "项 |", through: "项 |") == "项 |")
        #expect(copy(view, from: "第一行", through: "第二行") == "第一行\n第二行")

        // Header row alone has no delimiter row.
        #expect(copy(view, from: "名称", through: "数值") == "| 名称 | 说明 | 数值 |")

        // One body row.
        #expect(copy(view, from: "项 | 甲", through: "100") == "| 项 \\| 甲 | 第一行<br>第二行 | 100 |")

        // Two body rows (with an empty cell) have no delimiter row.
        #expect(copy(view, from: "项 | 甲", through: "200") == """
        | 项 \\| 甲 | 第一行<br>第二行 | 100 |
        | 项乙 |  | 200 |
        """)

        // Partial header + body row emits delimiter columns only for the selected header cells.
        #expect(copy(view, from: "说明", through: "100") == """
        | 说明 | 数值 |
        | :---: | ---: |
        | 项 \\| 甲 | 第一行<br>第二行 | 100 |
        """)

        // Whole document (paragraph + table + paragraph) round-trips as valid Markdown.
        #expect(copyAll(view) == """
        标题
        分类 · 记于 12-20

        前段文字

        | 名称 | 说明 | 数值 |
        | :--- | :---: | ---: |
        | 项 \\| 甲 | 第一行<br>第二行 | 100 |
        | 项乙 |  | 200 |

        后段文字
        """)
    }

    @Test("copies a table at the very end of the document without trailing blank lines and renders its last cell")
    func copyAndLayoutTableAtEnd() {
        let (_, scrollView) = show(content(
            """
            | 甲 | 乙 |
            | --- | --- |
            | 一 | 末格 |
            """,
            supplement: nil
        ))
        let view = scrollView.textView
        #expect(copyAll(view) == """
        标题
        分类 · 记于 12-20

        | 甲 | 乙 |
        | --- | --- |
        | 一 | 末格 |
        """)

        view.layoutManager!.ensureLayout(for: view.textContainer!)
        let lastIndex = range("末格", in: view).location
        let lastRect = view.hitRect(forCharacterAt: lastIndex)
        #expect(lastRect.width > 0)
        #expect(lastRect.height > 0)
    }

    @Test("copies all case variants of <br> tags as <br> across cells")
    func copyLineBreakVariants() {
        let (_, scrollView) = show(content("""
        | 列一 | 列二 |
        | --- | --- |
        | a<br>b<br/>c | d<BR />e |
        """))
        let view = scrollView.textView
        #expect(copy(view, from: "a", through: "e") == "| a<br>b<br>c | d<br>e |")
    }

    // MARK: - Layout and scrolling

    @Test("sizes small, medium, and wide tables properly while keeping prose wrapped to visible width")
    func tableWidthsAndProseWrapping() throws {
        let prose = String(repeating: "这是一段用来测试折行宽度的普通正文内容。", count: 6)

        // Baseline: no table at all.
        let (_, baseScroll) = show(content(prose))
        let baseView = baseScroll.textView
        #expect(baseView.frame.width == baseScroll.contentSize.width)
        let baseLines = lineCount(of: prose, in: baseView)
        #expect(baseLines > 2)

        // Small table uses natural width and does not stretch to fill the column.
        let (_, smallScroll) = show(content("""
        | 名称 | 数量 |
        | --- | --- |
        | 苹果 | 3 |
        | 梨 | 12 |
        """))
        let smallView = smallScroll.textView
        let smallTable = try #require(smallView.tables.first)
        let proseWidth = smallScroll.contentSize.width - smallView.textContainerInset.width * 2
        #expect(smallTable.width < proseWidth)
        #expect(smallView.frame.width == smallScroll.contentSize.width)

        // Medium table fits within prose width without enabling horizontal overflow.
        let (_, midScroll) = show(content("""
        | 步骤 | 说明 | 结果 |
        | --- | --- | --- |
        | 1 | 先把服务停掉，再把配置文件备份到别处，确认备份能打开 | 正常 |
        | 2 | 改端口为 8080，重启 service-name | 端口被占用，要换一个再试一次 |
        """))
        let midView = midScroll.textView
        let midTable = try #require(midView.tables.first)
        #expect(midTable.width <= proseWidth)
        #expect(midView.frame.width == midScroll.contentSize.width)

        // Wide table widens the text view, while prose wraps identically to the baseline.
        let header = "| " + (1...9).map { "第\($0)列名" }.joined(separator: " | ") + " |"
        let delim = "| " + (1...9).map { _ in "---" }.joined(separator: " | ") + " |"
        let row = "| " + (1...9).map { "项目\($0)内容" }.joined(separator: " | ") + " |"
        let wideBody = "\(prose)\n\n\(header)\n\(delim)\n\(row)"
        let (_, wideScroll) = show(content(wideBody))
        let wideView = wideScroll.textView
        let wideTable = try #require(wideView.tables.first)
        #expect(wideTable.width > proseWidth)
        #expect(wideView.frame.width > wideScroll.contentSize.width)
        #expect(lineCount(of: prose, in: wideView) == baseLines)

        // Once the scroll view becomes wide enough, the table fits and the text view stops overflowing.
        let widerWidth = ceil(wideTable.width) + wideView.textContainerInset.width * 2 + 100
        wideScroll.setFrameSize(NSSize(width: widerWidth, height: 360))
        wideScroll.tile()
        #expect(wideView.frame.width == wideScroll.contentSize.width)
    }

    @Test("resizing the scroll view keeps top at top, middle at middle, and document origin at zero")
    func resizePreservesScrollPosition() {
        let body = (1...60).map { "第 \($0) 行内容" }.joined(separator: "\n\n")
        let (_, scrollView) = show(content(body))
        let view = scrollView.textView
        let clip = scrollView.contentView

        #expect(clip.bounds.origin == .zero)
        #expect(view.frame.origin == .zero)

        // At top: changing width and height keeps y == 0.
        scrollView.setFrameSize(NSSize(width: 520, height: 420))
        scrollView.tile()
        #expect(clip.bounds.origin.y == 0)
        #expect(view.frame.origin == .zero)

        scrollView.setFrameSize(NSSize(width: 340, height: 280))
        scrollView.tile()
        #expect(clip.bounds.origin.y == 0)
        #expect(view.frame.origin == .zero)

        // Scrolled to middle: changing width and height keeps y == 200.
        clip.scroll(to: NSPoint(x: 0, y: 200))
        scrollView.reflectScrolledClipView(clip)
        scrollView.setFrameSize(NSSize(width: 520, height: 420))
        scrollView.tile()
        #expect(clip.bounds.origin.y == 200)
        #expect(view.frame.origin == .zero)

        scrollView.setFrameSize(NSSize(width: 360, height: 300))
        scrollView.tile()
        #expect(clip.bounds.origin.y == 200)
        #expect(view.frame.origin == .zero)
    }

    @Test("reapplying the same memory keeps horizontal and vertical scroll; switching resets both")
    func scrollResetAndPreserveOnApply() {
        let header = "| " + (1...9).map { "第\($0)列名" }.joined(separator: " | ") + " |"
        let delim = "| " + (1...9).map { _ in "---" }.joined(separator: " | ") + " |"
        let row = "| " + (1...9).map { "项目\($0)内容" }.joined(separator: " | ") + " |"
        let tail = (1...40).map { "第 \($0) 行" }.joined(separator: "\n\n")
        let body = "- [ ] 事项\n\n\(header)\n\(delim)\n\(row)\n\n\(tail)"

        let (_, scrollView) = show(content(body, id: "same"))
        let view = scrollView.textView
        let clip = scrollView.contentView
        #expect(view.frame.width > scrollView.contentSize.width)

        clip.scroll(to: NSPoint(x: 80, y: 200))
        scrollView.reflectScrolledClipView(clip)

        view.apply(content(body.replacingOccurrences(of: "- [ ]", with: "- [x]"), id: "same"), theme: .paper)
        #expect(clip.bounds.origin == NSPoint(x: 80, y: 200))

        view.apply(content(body, id: "other"), theme: .paper)
        #expect(clip.bounds.origin == .zero)
    }

    // MARK: - Actions

    @Test("links inside table cells respond to hit-testing via action(at:)")
    func linkHitTestingInsideTable() {
        let (_, scrollView) = show(content("""
        | 名称 | 链接 |
        | --- | --- |
        | 示例 | [官网](https://example.com) |
        """))
        let view = scrollView.textView
        let linkIndex = range("官网", in: view).location
        #expect(action(view, at: linkIndex) == .openLink(URL(string: "https://example.com")!))
        let plainIndex = range("示例", in: view).location
        #expect(action(view, at: plainIndex) == nil)
    }
}
