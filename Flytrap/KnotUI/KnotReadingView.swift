import AppKit
import KnotCore
import SwiftUI

// The read-only side of Find's right column as one `NSTextView`, so a drag selects text across
// paragraphs instead of moving the panel.

// MARK: - Content

/// What the column shows, before layout.
struct KnotReadingContent: Equatable {
    struct Memory: Equatable {
        var title: String
        var metadata: String = ""
        var changedLink: String? = nil
        var body: String
        var todayString: String
        var canToggleTasks: Bool = false
        var supplementTitle: String? = nil
        var rootDirectoryURL: URL? = nil
    }

    enum DiffRow: Equatable {
        case note(String)
        case line(MemoryHistoryDiff.Kind, String, Range<Int>?)
        case skip, space
    }

    struct Diff: Equatable {
        var rows: [DiffRow]
        /// Read by VoiceOver in place of the ＋ and − signs.
        var returnsLabel: String = ""
        var goesLabel: String = ""
    }

    enum Page: Equatable {
        case memory(Memory)
        case diff(Diff)
    }

    /// Another `id` starts at the top again; the same one keeps its scroll position.
    let id: String
    let page: Page

    var isDiff: Bool {
        if case .diff = page { return true }
        return false
    }
}

// MARK: - Attributes

/// Something a click acts on.
final class KnotReadingAction: NSObject {
    enum Kind: Equatable {
        case toggleTask(MemoryTask)
        case openImage(URL)
        case openLink(URL)
        case history
        case supplement
    }

    let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
    }
}

/// Text copied in place of the characters that carry it, when any of them is selected.
final class KnotCopyText: NSObject {
    let text: String

    init(_ text: String) {
        self.text = text
    }
}

/// Fixed metrics of one paragraph. SwiftUI `Text` and TextKit disagree on some line heights,
/// so `KnotReadingTextView` sets every line fragment from these.
final class KnotLineSpec: NSObject {
    let height: CGFloat
    let baseline: CGFloat
    let spacing: CGFloat
    /// Height of a paragraph that is exactly one line, when that differs.
    let singleHeight: CGFloat?
    let below: CGFloat

    init(height: CGFloat, baseline: CGFloat, spacing: CGFloat, singleHeight: CGFloat? = nil, below: CGFloat = 0) {
        self.height = height
        self.baseline = baseline
        self.spacing = spacing
        self.singleHeight = singleHeight
        self.below = below
    }
}

/// A fill behind a paragraph or a bar beside it.
final class KnotBlockDecoration: NSObject {
    enum Kind {
        /// Full width, reaching `padding` above the first line.
        case fill(NSColor, radius: CGFloat, padding: CGFloat)
        case bar(NSColor)
    }

    let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
    }
}

/// Where a table cell sits, for copying it as Markdown.
final class KnotTableCell: NSObject {
    let table: Int
    /// 0 is the header.
    let row: Int
    /// What the delimiter row says for the cell's column.
    let delimiter: String

    init(table: Int, row: Int, delimiter: String) {
        self.table = table
        self.row = row
        self.delimiter = delimiter
    }
}

extension NSAttributedString.Key {
    static let knotAction = NSAttributedString.Key("knot.action")
    static let knotCopyText = NSAttributedString.Key("knot.copyText")
    /// A list marker or checkbox; copied along with a selection that starts right after it.
    static let knotMarker = NSAttributedString.Key("knot.marker")
    static let knotLine = NSAttributedString.Key("knot.line")
    static let knotBlock = NSAttributedString.Key("knot.block")
    static let knotTableCell = NSAttributedString.Key("knot.tableCell")
}

// MARK: - Tables

/// A table on the page. Its columns are as wide as their longest line; when that is too much they
/// share the room, each keeping a minimum.
final class KnotReadingTable {
    static let columnGap: CGFloat = 16

    private(set) var width: CGFloat = 0
    private let grid = NSTextTable()
    private var cells: [NSTextTableBlock] = []
    private var natural: [CGFloat]
    private var minimum: [CGFloat]

    init(columns: Int) {
        natural = Array(repeating: 0, count: columns)
        minimum = natural
        grid.numberOfColumns = columns
        grid.layoutAlgorithm = .fixedLayoutAlgorithm
    }

    func addCell(_ text: NSAttributedString, row: Int, column: Int) -> NSTextTableBlock {
        let width = Self.width(of: text)
        natural[column] = max(natural[column], width)
        minimum[column] = max(minimum[column], min(width, max(min(Self.widthOfLongestWord(in: text), 160), 66)))
        let cell = NSTextTableBlock(table: grid, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        cells.append(cell)
        return cell
    }

    /// Sizes the columns for `room`; a table that cannot get that narrow stays wider.
    func fit(_ room: CGFloat) {
        let gaps = Self.columnGap * CGFloat(natural.count - 1)
        let least = minimum.reduce(0, +)
        let slack = natural.reduce(0, +) - least
        let share = slack > 0 ? min(max((room - gaps - least) / slack, 0), 1) : 0
        let widths = zip(natural, minimum).map { floor($1 + ($0 - $1) * share) }
        width = widths.reduce(0, +) + gaps
        for cell in cells {
            cell.setContentWidth(widths[cell.startingColumn], type: .absoluteValueType)
        }
    }

    private static func width(of text: NSAttributedString) -> CGFloat {
        ceil(text.size().width) + 1
    }

    /// Lines break at spaces and between CJK characters; anything longer would split a word.
    private static func widthOfLongestWord(in text: NSAttributedString) -> CGFloat {
        let words = wordRegex.matches(in: text.string, range: NSRange(location: 0, length: text.length)).map(\.range)
        guard let longest = words.max(by: { $0.length < $1.length }) else { return 0 }
        return width(of: text.attributedSubstring(from: longest))
    }

    private static let wordRegex = try! NSRegularExpression(pattern: #"[^\s\x{2E80}-\x{10FFFF}]+"#)
}

/// Lets a wide table reach past the visible width while everything else still wraps at it.
final class KnotReadingTextContainer: NSTextContainer {
    var proseWidth: CGFloat = 0 {
        didSet {
            if proseWidth != oldValue {
                layoutManager?.textContainerChangedGeometry(self)
            }
        }
    }

    override var isSimpleRectangularTextContainer: Bool { size.width <= proseWidth }

    override func lineFragmentRect(
        forProposedRect proposedRect: NSRect,
        at characterIndex: Int,
        writingDirection: NSWritingDirection,
        remaining remainingRect: UnsafeMutablePointer<NSRect>?
    ) -> NSRect {
        var rect = super.lineFragmentRect(
            forProposedRect: proposedRect,
            at: characterIndex,
            writingDirection: writingDirection,
            remaining: remainingRect
        )
        guard let storage = layoutManager?.textStorage, characterIndex < storage.length else { return rect }
        let style = storage.attribute(.paragraphStyle, at: characterIndex, effectiveRange: nil) as? NSParagraphStyle
        if style?.textBlocks.isEmpty ?? true {
            rect.size.width = min(rect.width, max(0, proseWidth - rect.minX))
        }
        return rect
    }
}

// MARK: - Attachments

/// A checkbox, due date, thumbnail or diff sign drawn in the text. Colors are resolved while
/// drawing so they follow light and dark.
final class KnotDrawnCell: NSTextAttachmentCell {
    private let size: NSSize
    /// Distance from the baseline down to the bottom of the cell.
    private let descent: CGFloat
    private let drawing: (NSRect) -> Void
    /// The clickable part, relative to the line's top left of this cell; nil takes the whole glyph.
    var hitSize: NSSize?

    init(size: NSSize, descent: CGFloat, drawing: @escaping (NSRect) -> Void) {
        self.size = size
        self.descent = descent
        self.drawing = drawing
        super.init(textCell: "")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError()
    }

    override nonisolated func cellSize() -> NSSize { size }

    override nonisolated func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -descent) }

    /// Otherwise the text view hands a drag starting here to the cell instead of selecting.
    override nonisolated func wantsToTrackMouse() -> Bool { false }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        drawing(cellFrame)
    }

    override func draw(
        withFrame cellFrame: NSRect,
        in controlView: NSView?,
        characterIndex charIndex: Int,
        layoutManager: NSLayoutManager
    ) {
        drawing(cellFrame)
    }
}

// MARK: - Builder

/// Lays a `KnotReadingContent` out as attributed text that looks like the SwiftUI views it replaced.
@MainActor
struct KnotReadingTextBuilder {
    private let theme: KnotTheme
    private let text = NSMutableAttributedString()
    private var tables: [KnotReadingTable] = []

    private init(theme: KnotTheme) {
        self.theme = theme
    }

    static func build(_ content: KnotReadingContent, theme: KnotTheme) -> (text: NSAttributedString, tables: [KnotReadingTable]) {
        var builder = KnotReadingTextBuilder(theme: theme)
        switch content.page {
        case .memory(let memory):
            builder.appendMemory(memory)
        case .diff(let diff):
            builder.appendDiff(diff)
        }
        return (builder.text, builder.tables)
    }

    // MARK: Paragraphs

    private struct Metrics {
        let height: CGFloat
        let baseline: CGFloat
    }

    private static var knownMetrics: [NSFont: Metrics] = [:]

    /// Line height and baseline of a font on a line without fallback glyphs.
    private static func metrics(_ font: NSFont) -> Metrics {
        if let known = knownMetrics[font] { return known }
        let storage = NSTextStorage(string: "x", attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 1000, height: 1000))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let result = Metrics(height: layout.usedRect(for: container).height, baseline: layout.location(forGlyphAt: 0).y)
        knownMetrics[font] = result
        return result
    }

    private static func line(
        _ font: NSFont,
        height: CGFloat? = nil,
        baseline: CGFloat? = nil,
        spacing: CGFloat = 0,
        singleHeight: CGFloat? = nil,
        below: CGFloat = 0
    ) -> KnotLineSpec {
        let natural = metrics(font)
        return KnotLineSpec(
            height: height ?? natural.height,
            baseline: baseline ?? natural.baseline,
            spacing: spacing,
            singleHeight: singleHeight,
            below: below
        )
    }

    private struct Indent {
        var first: CGFloat = 0
        var rest: CGFloat = 0
        /// Space left free at the right edge.
        var tail: CGFloat = 0
        var tab: CGFloat? = nil
    }

    /// Adds one paragraph; `separator` is what copying puts between it and the one before.
    private mutating func append(
        _ paragraph: NSAttributedString,
        line: KnotLineSpec,
        gap: CGFloat,
        indent: Indent = Indent(),
        separator: String = "\n",
        decoration: KnotBlockDecoration? = nil,
        cell: NSTextTableBlock? = nil,
        alignment: NSTextAlignment = .left
    ) {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = gap
        style.firstLineHeadIndent = indent.first
        style.headIndent = indent.rest
        style.tailIndent = -indent.tail
        style.alignment = alignment
        style.textBlocks = cell.map { [$0] } ?? []
        if let tab = indent.tab {
            style.tabStops = [NSTextTab(textAlignment: .left, location: tab)]
        } else if indent.first > 0 {
            // SwiftUI counts tab stops from the text's own left edge.
            style.tabStops = (1...12).map { NSTextTab(textAlignment: .left, location: indent.first + CGFloat($0) * 28) }
        }

        endParagraph(separator: separator)

        let start = text.length
        text.append(paragraph)
        let range = NSRange(location: start, length: text.length - start)
        text.addAttributes([.paragraphStyle: style, .knotLine: line], range: range)
        if let decoration {
            text.addAttribute(.knotBlock, value: decoration, range: range)
        }
    }

    private func endParagraph(separator: String) {
        guard text.length > 0 else { return }
        var attributes = text.attributes(at: text.length - 1, effectiveRange: nil)
        for key: NSAttributedString.Key in [.attachment, .knotAction, .knotMarker, .cursor, .backgroundColor] {
            attributes[key] = nil
        }
        attributes[.knotCopyText] = KnotCopyText(separator)
        text.append(NSAttributedString(string: "\n", attributes: attributes))
    }

    private func plain(_ string: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
        NSMutableAttributedString(
            string: string.replacingOccurrences(of: "\n", with: "\u{2028}"),
            attributes: [.font: font, .foregroundColor: color]
        )
    }

    /// Inline Markdown (bold, italic, code, strikethrough, links) as SwiftUI `Text` draws it.
    private func inline(
        _ source: AttributedString,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        color: NSColor
    ) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        for run in source.runs {
            let intent = run.inlinePresentationIntent ?? []
            // Bold inside a semibold heading stays semibold.
            let runWeight: NSFont.Weight = intent.contains(.stronglyEmphasized) && weight == .regular ? .bold : weight
            var font = intent.contains(.code)
                ? NSFont.monospacedSystemFont(ofSize: size, weight: runWeight)
                : NSFont.systemFont(ofSize: size, weight: runWeight)
            if intent.contains(.emphasized) {
                let traits = font.fontDescriptor.symbolicTraits.union(.italic)
                font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: size) ?? font
            }
            let piece = plain(String(source[run.range].characters), font: font, color: color)
            let range = NSRange(location: 0, length: piece.length)
            if intent.contains(.strikethrough) {
                piece.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
            if let url = run.link {
                piece.addAttributes(
                    [.foregroundColor: NSColor.linkColor, .knotAction: KnotReadingAction(.openLink(url)), .cursor: NSCursor.pointingHand],
                    range: range
                )
            }
            result.append(piece)
        }
        return result
    }

    private func attachment(_ cell: KnotDrawnCell, copy: String, font: NSFont) -> NSMutableAttributedString {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttributes(
            [.font: font, .knotCopyText: KnotCopyText(copy)],
            range: NSRange(location: 0, length: result.length)
        )
        return result
    }

    // MARK: Memory

    private static let bodyFont = NSFont.systemFont(ofSize: 14)
    private static let bodySpacing: CGFloat = 5.5

    private mutating func appendMemory(_ memory: KnotReadingContent.Memory) {
        let titleFont = NSFont.systemFont(ofSize: 20, weight: .semibold)
        append(
            plain(memory.title, font: titleFont, color: theme.textNS),
            line: Self.line(titleFont, height: 24, baseline: 19),
            gap: 0
        )

        let hasMetadata = !memory.metadata.isEmpty || memory.changedLink != nil
        if hasMetadata {
            let font = NSFont.systemFont(ofSize: 12.5)
            let metadata = plain(memory.metadata, font: font, color: theme.text2NS)
            if let changedLink = memory.changedLink {
                if !memory.metadata.isEmpty {
                    metadata.append(plain(" · ", font: font, color: theme.text2NS))
                }
                let link = plain(changedLink, font: font, color: theme.accentNS)
                link.addAttributes(
                    [
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .knotAction: KnotReadingAction(.history),
                        .cursor: NSCursor.pointingHand,
                    ],
                    range: NSRange(location: 0, length: link.length)
                )
                metadata.append(link)
            }
            append(metadata, line: Self.line(font), gap: 6)
        }

        let document = KnotMarkdownBlocks.cachedParse(memory.body)
        // The first thing below the metadata sits 16pt down, in place of the usual gap.
        var isFirst = true
        var bodySeparator = "\n\n"

        func appendBlocks(_ blocks: [KnotMarkdownBlocks.Block], leading: CGFloat, spacing: CGFloat) {
            for (offset, block) in blocks.enumerated() {
                let gap = isFirst ? 16 : (offset == 0 ? leading : spacing)
                let separator = isFirst ? bodySeparator : (document.blankBefore.contains(block.id) ? "\n\n" : "\n")
                appendBlock(block, memory: memory, gap: gap, separator: separator)
                isFirst = false
            }
        }

        appendBlocks(document.mainBlocks, leading: 8, spacing: 8)
        if !document.imageRelativePaths.isEmpty {
            appendThumbnails(document.imageRelativePaths, root: memory.rootDirectoryURL, gap: isFirst ? 16 : 14, separator: bodySeparator)
            isFirst = false
            bodySeparator = "\n"
        }
        appendBlocks(document.rawRecordBlocks, leading: 18, spacing: 6)
        appendBlocks(document.postRawRecordBlocks, leading: 18, spacing: 8)

        if let supplementTitle = memory.supplementTitle {
            let font = NSFont.systemFont(ofSize: 13)
            let entry = plain(supplementTitle, font: font, color: theme.accentNS)
            entry.addAttributes(
                [
                    .knotAction: KnotReadingAction(.supplement),
                    .cursor: NSCursor.pointingHand,
                    .knotCopyText: KnotCopyText(""),
                ],
                range: NSRange(location: 0, length: entry.length)
            )
            // An empty body still takes its 16pt above the entry's own 20pt.
            append(entry, line: Self.line(font, below: 4), gap: isFirst ? 36 : 20)
        }

        // A table cell counts as one only with its line break.
        if text.length > 0, text.attribute(.knotTableCell, at: text.length - 1, effectiveRange: nil) != nil {
            endParagraph(separator: "")
        }
    }

    private mutating func appendBlock(
        _ block: KnotMarkdownBlocks.Block,
        memory: KnotReadingContent.Memory,
        gap: CGFloat,
        separator: String
    ) {
        let bodyLine = Self.line(Self.bodyFont, spacing: Self.bodySpacing)

        switch block {
        case .heading(_, let source):
            let font = NSFont.systemFont(ofSize: 14.5, weight: .semibold)
            append(
                inline(source, size: 14.5, weight: .semibold, color: theme.textNS),
                line: Self.line(font, height: 18, spacing: Self.bodySpacing),
                gap: gap + 4,
                separator: separator
            )

        case .rawRecordHeading(_, let title):
            let font = NSFont.systemFont(ofSize: 12.5)
            append(plain(title, font: font, color: theme.text2NS), line: Self.line(font), gap: gap, separator: separator)

        case .paragraph(_, let source):
            append(inline(source, size: 14, color: theme.textNS), line: bodyLine, gap: gap, separator: separator)

        case .taskItem(_, let task, let source, let level):
            appendTask(task, source: source, level: level, memory: memory, gap: gap, separator: separator)

        case .listItem(_, let marker, let source, let level):
            let x = CGFloat(level) * 14 + 2
            let textX = x + ceil((marker as NSString).size(withAttributes: [.font: Self.bodyFont]).width * 2) / 2 + 6
            let item = plain(marker + "\t", font: Self.bodyFont, color: theme.text2NS)
            let copy = Self.indentation(level) + (marker == "•" ? "-" : marker) + " "
            item.addAttributes(
                [.knotCopyText: KnotCopyText(copy), .knotMarker: true],
                range: NSRange(location: 0, length: item.length)
            )
            item.append(inline(source, size: 14, color: theme.textNS))
            append(item, line: bodyLine, gap: gap, indent: Indent(first: x, rest: textX, tab: textX), separator: separator)

        case .indentedLine(_, let source, let level):
            let x = CGFloat(max(level, 1)) * 14 + 2
            append(
                inline(source, size: 14, color: theme.textNS),
                line: bodyLine,
                gap: gap,
                indent: Indent(first: x, rest: x),
                separator: separator
            )

        case .blockquote(_, let source):
            append(
                inline(source, size: 14, color: theme.text2NS),
                line: bodyLine,
                gap: gap,
                indent: Indent(first: 10, rest: 10),
                separator: separator,
                decoration: KnotBlockDecoration(.bar(theme.lineNS))
            )

        case .codeBlock(_, let code):
            let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
            append(
                plain(code, font: font, color: theme.textNS),
                line: Self.line(font, spacing: 4, below: 8),
                gap: gap + 8,
                indent: Indent(first: 10, rest: 10, tail: 10),
                separator: separator,
                decoration: KnotBlockDecoration(.fill(theme.chipBgNS, radius: theme.innerRadius, padding: 8))
            )

        case .table(let id, let table):
            appendTable(table, id: id, gap: gap, separator: separator)
        }
    }

    /// Adds one paragraph per cell.
    private mutating func appendTable(_ table: KnotMarkdownBlocks.Table, id: Int, gap: CGFloat, separator: String) {
        let page = KnotReadingTable(columns: table.header.count)
        for (row, cells) in ([table.header] + table.rows).enumerated() {
            let isHeader = row == 0
            let weight: NSFont.Weight = isHeader ? .semibold : .regular
            let font = NSFont.systemFont(ofSize: 13, weight: weight)
            for (column, source) in cells.enumerated() {
                let lines = source.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
                var cell = inline(KnotMarkdownBlocks.inlineMarkdown(lines), size: 13, weight: weight, color: theme.textNS)
                if cell.length == 0 {
                    // Even an empty cell needs a character to carry its paragraph style.
                    cell = plain("\u{200B}", font: font, color: theme.textNS).copying("")
                }
                let alignment = table.alignments[column]
                cell.addAttribute(
                    .knotTableCell,
                    value: KnotTableCell(table: id, row: row, delimiter: alignment.rawValue),
                    range: NSRange(location: 0, length: cell.length)
                )

                let block = page.addCell(cell, row: row, column: column)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .maxY)
                if column < cells.count - 1 {
                    block.setWidth(KnotReadingTable.columnGap, type: .absoluteValueType, for: .padding, edge: .maxX)
                }
                block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(isHeader ? Self.faded(theme.text2NS, 0.5) : theme.lineNS, for: .maxY)
                if isHeader {
                    block.setWidth(gap, type: .absoluteValueType, for: .margin, edge: .minY)
                }
                append(
                    cell,
                    line: Self.line(font, spacing: 4),
                    gap: 0,
                    separator: isHeader && column == 0 ? separator : "\n",
                    cell: block,
                    alignment: alignment == .center ? .center : alignment == .right ? .right : .left
                )
            }
        }
        tables.append(page)
    }

    private static func indentation(_ level: Int) -> String {
        String(repeating: "  ", count: level)
    }

    private mutating func appendTask(
        _ task: MemoryTask,
        source: AttributedString,
        level: Int,
        memory: KnotReadingContent.Memory,
        gap: CGFloat,
        separator: String
    ) {
        let x = CGFloat(level) * 14 + 2
        let line = Self.line(Self.bodyFont, spacing: Self.bodySpacing, singleHeight: 21)

        // 16pt wide, centered 10.5pt below the top of the line, then 7pt to the text.
        let color = task.isDone ? theme.accentNS : theme.text2NS
        let boxColor = memory.canToggleTasks ? color : Self.faded(color, 0.5)
        let box = KnotDrawnCell(size: NSSize(width: 23, height: 14), descent: 17.5 - line.baseline) { frame in
            Self.drawSymbol(
                task.isDone ? "checkmark.square.fill" : "square",
                size: 14,
                color: boxColor,
                center: NSPoint(x: frame.minX + 8, y: frame.midY - 0.5)
            )
        }
        box.hitSize = NSSize(width: 16, height: 21)
        let copy = Self.indentation(level) + (task.isDone ? "- [x] " : "- [ ] ")
        let item = attachment(box, copy: copy, font: Self.bodyFont)
        let boxRange = NSRange(location: 0, length: item.length)
        item.addAttribute(.knotMarker, value: true, range: boxRange)
        if memory.canToggleTasks {
            item.addAttributes(
                [.knotAction: KnotReadingAction(.toggleTask(task)), .cursor: NSCursor.pointingHand],
                range: boxRange
            )
        }

        let label = inline(source, size: 14, color: task.isDone ? theme.text2NS : theme.textNS)
        if task.isDone {
            label.addAttributes(
                [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: theme.text2NS],
                range: NSRange(location: 0, length: label.length)
            )
        }
        item.append(label)

        if let due = task.due {
            item.append(Self.space(6.5))
            item.append(dueChip(due, isDone: task.isDone, today: memory.todayString))
        }

        append(item, line: line, gap: gap, indent: Indent(first: x, rest: x + 23), separator: separator)
    }

    /// An exact gap. Being a space, it hangs past the edge instead of moving what follows it.
    private static func space(_ width: CGFloat) -> NSAttributedString {
        let natural = (" " as NSString).size(withAttributes: [.font: bodyFont]).width
        return NSAttributedString(
            string: " ",
            attributes: [.font: bodyFont, .kern: width - natural, .knotCopyText: KnotCopyText("")]
        )
    }

    /// Calendar icon and date on a rounded background.
    private func dueChip(_ due: String, isDone: Bool, today: String) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let natural = Self.metrics(font)
        let color: NSColor
        if isDone {
            color = theme.text2NS
        } else if due < today {
            color = .systemRed
        } else {
            color = due == today ? theme.accentNS : theme.text2NS
        }
        let textWidth = ceil((due as NSString).size(withAttributes: [.font: font]).width * 2) / 2
        // The half points match where SwiftUI's rounding put the chip; cell frames snap, so they are drawn.
        let iconWidth = (Self.symbol("calendar", size: 10)?.size.width ?? 13) - 0.5
        let height = natural.height + 5
        let cell = KnotDrawnCell(
            size: NSSize(width: 6 + iconWidth + 3 + textWidth + 6, height: height),
            descent: height - 2 - natural.baseline
        ) { [theme] frame in
            let chip = NSRect(x: frame.minX, y: frame.minY + 0.5, width: frame.width, height: frame.height)
            theme.chipBgNS.setFill()
            Self.roundedPath(chip, radius: 4).fill()
            Self.drawSymbol(
                "calendar",
                size: 10,
                color: color,
                center: NSPoint(x: chip.minX + 6 + iconWidth / 2, y: chip.midY)
            )
            (due as NSString).draw(
                at: NSPoint(x: chip.minX + 6 + iconWidth + 3, y: chip.minY + 2),
                withAttributes: [.font: font, .foregroundColor: color]
            )
        }
        return attachment(cell, copy: " 📅 " + due, font: Self.bodyFont)
    }

    /// 64×64 thumbnails, wrapping with 8pt between them.
    private mutating func appendThumbnails(_ paths: [String], root: URL?, gap: CGFloat, separator: String) {
        let row = NSMutableAttributedString()
        let space = Self.space(8)
        for path in paths {
            let url = root?.appendingPathComponent(path, isDirectory: false)
            let cell = KnotDrawnCell(size: NSSize(width: 64, height: 64), descent: 0) { [theme] frame in
                Self.drawThumbnail(url, in: NSRect(x: frame.minX, y: frame.minY, width: 64, height: 64), theme: theme)
            }
            cell.hitSize = NSSize(width: 64, height: 64)
            let thumbnail = attachment(cell, copy: "", font: Self.bodyFont)
            if let url {
                thumbnail.addAttributes(
                    [.knotAction: KnotReadingAction(.openImage(url)), .cursor: NSCursor.pointingHand],
                    range: NSRange(location: 0, length: thumbnail.length)
                )
            }
            row.append(thumbnail)
            row.append(space)
        }
        append(
            row,
            line: KnotLineSpec(height: 64, baseline: 64, spacing: 8),
            gap: gap,
            separator: separator
        )
    }

    // MARK: Diff

    private mutating func appendDiff(_ diff: KnotReadingContent.Diff) {
        let noteFont = NSFont.systemFont(ofSize: 12)
        let lineFont = NSFont.systemFont(ofSize: 13)
        var extra: CGFloat = 0

        for (index, row) in diff.rows.enumerated() {
            let gap = (index == 0 ? 0 : 2) + extra
            extra = 0
            switch row {
            case .note(let string):
                // 6pt more on the side of the note that faces the lines.
                extra = index == 0 ? 6 : 0
                append(
                    plain(string, font: noteFont, color: theme.text2NS),
                    line: Self.line(noteFont),
                    gap: gap + (index == 0 ? 0 : 6),
                    indent: Indent(first: 10, rest: 10, tail: 10)
                )

            case .skip:
                append(
                    plain("⋯", font: noteFont, color: theme.text2NS).copying(""),
                    line: Self.line(noteFont),
                    gap: gap,
                    indent: Indent(first: 24, rest: 24, tail: 10)
                )

            case .space:
                extra = gap + 6

            case .line(let kind, let string, let emphasis):
                let returns = kind == .returns
                let color: NSColor = returns ? .systemGreen : .systemRed
                let sign = returns ? "＋" : "−"
                let natural = Self.metrics(lineFont)
                let cell = KnotDrawnCell(
                    size: NSSize(width: 20, height: natural.height),
                    descent: natural.height - natural.baseline
                ) { [theme] frame in
                    let attributes: [NSAttributedString.Key: Any] = [.font: lineFont, .foregroundColor: theme.textNS]
                    let width = (sign as NSString).size(withAttributes: attributes).width
                    (sign as NSString).draw(
                        at: NSPoint(x: frame.minX + (14 - width).rounded() / 2, y: frame.minY),
                        withAttributes: attributes
                    )
                }
                cell.setAccessibilityLabel(returns ? diff.returnsLabel : diff.goesLabel)

                let body = plain(string, font: lineFont, color: theme.textNS)
                if let emphasis, !emphasis.isEmpty, emphasis.upperBound <= string.count {
                    let start = string.index(string.startIndex, offsetBy: emphasis.lowerBound)
                    let end = string.index(start, offsetBy: emphasis.count)
                    body.addAttribute(
                        .backgroundColor,
                        value: Self.faded(color, 0.28),
                        range: NSRange(start..<end, in: string)
                    )
                }
                let item = attachment(cell, copy: "", font: lineFont)
                item.append(body)
                append(
                    item,
                    line: Self.line(lineFont, below: 2),
                    gap: gap + 2,
                    indent: Indent(first: 6, rest: 26, tail: 12),
                    decoration: KnotBlockDecoration(.fill(Self.faded(color, 0.13), radius: 0, padding: 2))
                )
            }
        }
    }

    // MARK: Drawing

    private static func faded(_ color: NSColor, _ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { _ in color.withAlphaComponent(alpha) }
    }

    /// SwiftUI's continuous corners, which `NSBezierPath` alone does not have.
    nonisolated static func roundedPath(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(cgPath: Path(roundedRect: rect, cornerRadius: radius, style: .continuous).cgPath)
    }

    private static func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    }

    private static func drawSymbol(_ name: String, size: CGFloat, color: NSColor, center: NSPoint) {
        guard let image = symbol(name, size: size), let context = NSGraphicsContext.current else { return }
        let rect = NSRect(
            x: center.x - image.size.width / 2,
            y: center.y - image.size.height / 2,
            width: image.size.width,
            height: image.size.height
        )
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        color.setFill()
        rect.fill(using: .sourceIn)
        context.cgContext.endTransparencyLayer()
    }

    private static func drawThumbnail(_ url: URL?, in rect: NSRect, theme: KnotTheme) {
        NSGraphicsContext.saveGraphicsState()
        roundedPath(rect, radius: theme.innerRadius).addClip()
        if let image = url.flatMap({ KnotAttachmentImageCache.image(at: $0) }), image.size.width > 0, image.size.height > 0 {
            let scale = max(rect.width / image.size.width, rect.height / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(
                in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
        } else {
            theme.chipBgNS.setFill()
            rect.fill(using: .sourceOver)
            drawSymbol("photo", size: 18, color: theme.text2NS, center: NSPoint(x: rect.midX, y: rect.midY))
        }
        NSGraphicsContext.restoreGraphicsState()

        theme.lineNS.setStroke()
        let border = roundedPath(rect.insetBy(dx: 0.5, dy: 0.5), radius: theme.innerRadius - 0.5)
        border.lineWidth = 1
        border.stroke()
    }
}

private extension NSMutableAttributedString {
    func copying(_ text: String) -> NSMutableAttributedString {
        addAttribute(.knotCopyText, value: KnotCopyText(text), range: NSRange(location: 0, length: length))
        return self
    }
}

// MARK: - Layout Manager

final class KnotReadingLayoutManager: NSLayoutManager {
    /// The view never takes focus, so AppKit would paint its selection grey even in the key window.
    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>,
        count rectCount: Int,
        forCharacterRange charRange: NSRange,
        color: NSColor
    ) {
        let isSelection = color == .unemphasizedSelectedContentBackgroundColor
            || color == .unemphasizedSelectedTextBackgroundColor
            || color == .selectedTextBackgroundColor
        let fill = isSelection && firstTextView?.window?.isKeyWindow == true ? .selectedTextBackgroundColor : color
        fill.setFill()
        var rects = Array(UnsafeBufferPointer(start: rectArray, count: rectCount))
        // A text highlight stops at the line's own height, not in the padding below it.
        if !isSelection,
           let spec = textStorage?.attribute(.knotLine, at: charRange.location, effectiveRange: nil) as? KnotLineSpec {
            for index in rects.indices {
                rects[index].size.height = min(rects[index].height, spec.height)
            }
        }
        super.fillBackgroundRectArray(rects, count: rects.count, forCharacterRange: charRange, color: fill)
    }

    /// Block fills and quote bars go first, so the selection is painted over them.
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        drawDecorations(forGlyphRange: glyphsToShow, at: origin)
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    private func drawDecorations(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let textStorage, let container = textContainers.first as? KnotReadingTextContainer else { return }
        let visible = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        textStorage.enumerateAttribute(.knotBlock, in: visible) { value, range, _ in
            guard let decoration = value as? KnotBlockDecoration else { return }
            var full = NSRange()
            _ = textStorage.attribute(
                .knotBlock,
                at: range.location,
                longestEffectiveRange: &full,
                in: NSRange(location: 0, length: textStorage.length)
            )
            let glyphs = glyphRange(forCharacterRange: full, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let top = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
            let bottom = lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).maxY

            switch decoration.kind {
            case .fill(let color, let radius, let padding):
                let rect = NSRect(x: origin.x, y: origin.y + top - padding, width: container.proseWidth, height: bottom - top + padding)
                color.setFill()
                if radius > 0 {
                    KnotReadingTextBuilder.roundedPath(rect, radius: radius).fill()
                } else {
                    rect.fill(using: .sourceOver)
                }
            case .bar(let color):
                color.setFill()
                NSRect(x: origin.x, y: origin.y + top, width: 2, height: bottom - top).fill(using: .sourceOver)
            }
        }
    }
}

// MARK: - Text View

/// Read-only text that selects by dragging without ever becoming first responder, so the search
/// field keeps its focus and the keyboard works as before.
final class KnotReadingTextView: NSTextView, NSLayoutManagerDelegate {
    var onToggleTask: ((MemoryTask) -> Void)?
    var onShowHistory: (() -> Void)?
    var onSupplement: (() -> Void)?
    /// Only the preview edits on double click; elsewhere a double click selects a word.
    var onDoubleClick: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSelectionChange: (() -> Void)?
    var copyTitle = ""
    var rootDirectoryURL: URL?
    /// Replaced by tests, which cannot put a real event into the application's queue.
    var currentEvent: () -> NSEvent? = { NSApp.currentEvent }

    private var content: KnotReadingContent?
    private var theme: KnotTheme?
    private(set) var tables: [KnotReadingTable] = []
    private var defersSelectionChange = false
    /// A new page shown before the view had a width; its first real layout starts at the top.
    fileprivate var needsScrollToTop = false
    /// The other text view's selection as last seen, to tell a change from a repeated notification.
    private var otherSelections: [ObjectIdentifier: NSRange] = [:]

    static func make() -> KnotReadingTextView {
        let storage = NSTextStorage()
        let layout = KnotReadingLayoutManager()
        let container = KnotReadingTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)

        let view = KnotReadingTextView(frame: .zero, textContainer: container)
        layout.delegate = view
        view.isEditable = false
        view.isSelectable = true
        view.allowsUndo = false
        view.drawsBackground = false
        view.usesFontPanel = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        NotificationCenter.default.addObserver(
            view,
            selector: #selector(textSelectionDidChange(_:)),
            name: NSTextView.didChangeSelectionNotification,
            object: nil
        )
        return view
    }

    override var acceptsFirstResponder: Bool { false }

    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Content

    /// Shows `content`; does nothing when neither it nor the theme changed, so a redraw during a
    /// drag leaves the selection alone.
    func apply(_ content: KnotReadingContent, theme: KnotTheme) {
        guard content != self.content || theme != self.theme else { return }
        let isSamePage = content.id == self.content?.id
        self.content = content
        self.theme = theme
        defersSelectionChange = true
        defer { defersSelectionChange = false }

        textContainerInset = content.isDiff ? NSSize(width: 14, height: 10) : NSSize(width: 24, height: 20)
        let origin = enclosingScrollView?.contentView.bounds.origin ?? .zero
        setSelectedRange(NSRange(location: 0, length: 0))
        let built = KnotReadingTextBuilder.build(content, theme: theme)
        tables = built.tables
        textStorage?.setAttributedString(built.text)
        let visibleWidth = enclosingScrollView?.contentSize.width ?? 0
        layOut(forVisibleWidth: visibleWidth)
        if !isSamePage {
            needsScrollToTop = visibleWidth <= 0
        }
        scroll(to: isSamePage ? origin : .zero)
        window?.invalidateCursorRects(for: self)
    }

    /// The view is as wide as the visible part, or wider for a table that does not fit in it.
    fileprivate func layOut(forVisibleWidth visibleWidth: CGFloat) {
        guard visibleWidth > 0, let layoutManager,
              let container = textContainer as? KnotReadingTextContainer else { return }
        let insets = textContainerInset.width * 2
        let proseWidth = visibleWidth - insets
        // Before the container, whose new width makes the text lay out again.
        tables.forEach { $0.fit(proseWidth) }
        let width = max(proseWidth, tables.map(\.width).max() ?? 0)
        container.proseWidth = proseWidth
        container.size.width = width
        // Scrolled down, the view would lay out the same text itself, several times slower.
        layoutManager.ensureLayout(for: container)
        setFrameSize(NSSize(width: width + insets, height: frame.height))
        sizeToFit()
    }

    fileprivate func scroll(to point: NSPoint) {
        guard let scrollView = enclosingScrollView, let layoutManager, let textContainer else { return }
        if point != .zero {
            layoutManager.ensureLayout(for: textContainer)
        }
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(
            x: max(0, min(point.x, frame.width - clip.bounds.width)),
            y: max(0, min(point.y, frame.height - clip.bounds.height))
        ))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Left alone, NSTextView then scrolls its first visible line to the very top.
    override func viewDidEndLiveResize() {
        let origin = enclosingScrollView?.contentView.bounds.origin ?? .zero
        super.viewDidEndLiveResize()
        scroll(to: origin)
    }

    // MARK: Line metrics

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard let storage = textStorage else { return false }
        let range = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard range.location < storage.length,
              let spec = storage.attribute(.knotLine, at: range.location, effectiveRange: nil) as? KnotLineSpec else {
            return false
        }
        let string = storage.string as NSString
        let newline: unichar = 10
        let isFirst = range.location == 0 || string.character(at: range.location - 1) == newline
        let isLast = NSMaxRange(range) >= string.length || string.character(at: NSMaxRange(range) - 1) == newline

        let before = max(0, lineFragmentRect.pointee.height - lineFragmentUsedRect.pointee.height)
        let height = isFirst && isLast ? (spec.singleHeight ?? spec.height) : spec.height
        lineFragmentUsedRect.pointee.size.height = height + (isLast ? spec.below : spec.spacing)
        lineFragmentUsedRect.pointee.origin.y = lineFragmentRect.pointee.minY + before
        lineFragmentRect.pointee.size.height = before + lineFragmentUsedRect.pointee.height
        baselineOffset.pointee = before + spec.baseline
        return true
    }

    // MARK: Mouse

    /// The action under `point` (view coordinates) and the index of its character.
    func action(at point: NSPoint) -> (action: KnotReadingAction.Kind, index: Int)? {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return nil }
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer)
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        guard let action = textStorage.attribute(.knotAction, at: index, effectiveRange: nil) as? KnotReadingAction,
              hitRect(forCharacterAt: index).contains(inContainer) else {
            return nil
        }
        return (action.kind, index)
    }

    /// The clickable area of one character, in container coordinates.
    func hitRect(forCharacterAt index: Int) -> NSRect {
        guard let layoutManager, let textContainer, let textStorage else { return .zero }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let attachment = textStorage.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment
        if let size = (attachment?.attachmentCell as? KnotDrawnCell)?.hitSize {
            return NSRect(x: rect.minX, y: used.minY, width: size.width, height: size.height)
        }
        rect.origin.y = used.minY
        rect.size.height = used.height
        if let action = textStorage.attribute(.knotAction, at: index, effectiveRange: nil) as? KnotReadingAction,
           action.kind == .supplement {
            rect = rect.insetBy(dx: 0, dy: -4)
        }
        return rect
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if let hit = action(at: point) {
            // A click acts; a drag that starts here selects like any other.
            while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                if next.type == .leftMouseUp {
                    perform(hit.action)
                    return
                }
                if hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) > 3 {
                    window?.postEvent(next, atStart: true)
                    break
                }
            }
        } else if event.clickCount == 2, let onDoubleClick {
            onDoubleClick()
            return
        }
        super.mouseDown(with: event)
    }

    /// Dragging selects even while the pinned panel is in the background; clicking a control there
    /// only brings the panel forward.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard let event else { return true }
        return action(at: convert(event.locationInWindow, from: nil)) == nil
    }

    func perform(_ action: KnotReadingAction.Kind) {
        switch action {
        case .toggleTask(let task):
            onToggleTask?(task)
        case .openImage(let url):
            NSWorkspace.shared.open(url)
        case .openLink(let url):
            if let target = Self.openTarget(for: url, rootDirectoryURL: rootDirectoryURL) {
                NSWorkspace.shared.open(target)
            }
        case .history:
            onShowHistory?()
        case .supplement:
            onSupplement?()
        }
    }

    /// Links with a scheme go to the system; a relative path opens only a file that exists inside the library.
    static func openTarget(for url: URL, rootDirectoryURL: URL?) -> URL? {
        guard url.scheme == nil || url.scheme?.isEmpty == true else {
            return url
        }
        guard let rootURL = rootDirectoryURL else {
            return nil
        }
        var relative = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        if relative.hasPrefix("../") {
            relative.removeFirst(3)
        } else if relative.hasPrefix("./") {
            relative.removeFirst(2)
        }
        let decoded = AttachmentLinks.decodePath(relative)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty, !decoded.hasPrefix("/") else {
            return nil
        }
        let standardizedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = standardizedRoot
            .appendingPathComponent(decoded, isDirectory: false)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let rootPath = standardizedRoot.path.hasSuffix("/")
            ? standardizedRoot.path
            : standardizedRoot.path + "/"
        guard candidate.path.hasPrefix(rootPath),
              FileManager.default.fileExists(atPath: candidate.path) else {
            return nil
        }
        return candidate
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard selectedRange().length > 0 else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: copyTitle, action: #selector(copySelectionFromMenu), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }

    @objc private func copySelectionFromMenu() {
        onCopy?()
    }

    // MARK: Copy

    /// The selection as it reads on screen, with list markers and checkboxes written as Markdown.
    func selectedCopyText() -> String {
        guard let textStorage else { return "" }
        return Self.copyText(of: textStorage, in: selectedRange())
    }

    static func copyText(of storage: NSAttributedString, in selection: NSRange) -> String {
        guard selection.length > 0, NSMaxRange(selection) <= storage.length else { return "" }
        let string = storage.string as NSString
        let full = NSRange(location: 0, length: storage.length)
        var start = selection.location
        let end = NSMaxRange(selection)

        // Dragging from the first item's text down over several lines takes its marker along.
        if start > 0, string.substring(with: selection).contains("\n"),
           storage.attribute(.knotMarker, at: start - 1, effectiveRange: nil) != nil {
            var marker = NSRange()
            _ = storage.attribute(.knotCopyText, at: start - 1, longestEffectiveRange: &marker, in: full)
            start = marker.location
        }

        func tableCell(at index: Int) -> KnotTableCell? {
            storage.attribute(.knotTableCell, at: index, effectiveRange: nil) as? KnotTableCell
        }
        // Text inside one cell copies as it is, anything more as table rows.
        let isInOneCell = tableCell(at: start) != nil && tableCell(at: start) === tableCell(at: end - 1)

        var result = ""
        var hasOutput = false
        var separator: String? = nil
        var paragraph = ""
        var isReplaced = false // some of this paragraph was swapped for other text
        var droppedOnly = false
        var lastCell: KnotTableCell? = nil
        var delimiters: [String] = [] // for the header cells copied so far

        func finishParagraph(in cell: KnotTableCell?) {
            if let cell, isReplaced || !paragraph.isEmpty {
                paragraph = paragraph
                    .replacingOccurrences(of: "|", with: "\\|")
                    .replacingOccurrences(of: "\n", with: "<br>") + " |"
                let isSameTable = lastCell?.table == cell.table
                if isSameTable, lastCell?.row == cell.row {
                    separator = " "
                } else {
                    paragraph = "| " + paragraph
                    if isSameTable {
                        separator = lastCell?.row == 0 ? "\n| \(delimiters.joined(separator: " | ")) |\n" : "\n"
                    }
                    delimiters = []
                }
                delimiters.append(cell.delimiter)
                lastCell = cell
            }
            // A paragraph that copies as nothing (thumbnails, ⋯, the supplement entry) leaves no line,
            // nor does a cell of which only the end is selected.
            if paragraph.isEmpty && (isReplaced || cell != nil) {
                droppedOnly = !hasOutput
            } else {
                if let separator, !droppedOnly {
                    result += separator
                }
                result += paragraph
                separator = nil
                hasOutput = true
                droppedOnly = false
            }
            paragraph = ""
            isReplaced = false
        }

        var index = start
        while index < end {
            var run = NSRange()
            let replacement = storage.attribute(.knotCopyText, at: index, longestEffectiveRange: &run, in: full) as? KnotCopyText
            let runEnd = min(NSMaxRange(run), end)
            if string.character(at: index) == 10 {
                finishParagraph(in: isInOneCell ? nil : tableCell(at: index))
                let next = replacement?.text ?? "\n"
                separator = (separator?.count ?? 0) > next.count ? separator : next
                index += 1
            } else if let replacement {
                paragraph += replacement.text
                isReplaced = true
                index = runEnd
            } else {
                let rest = NSRange(location: index, length: runEnd - index)
                let newline = string.range(of: "\n", options: [], range: rest)
                let stop = newline.location == NSNotFound ? runEnd : newline.location
                paragraph += string.substring(with: NSRange(location: index, length: stop - index))
                    .replacingOccurrences(of: "\u{2028}", with: "\n")
                index = stop
            }
        }
        let endsInCell = !isInOneCell && string.character(at: end - 1) != 10
        finishParagraph(in: endsInCell ? tableCell(at: end - 1) : nil)
        return result
    }

    /// Services and dragging the selection out use the same plain text; no RTF, whose dark-theme
    /// colors would be invisible elsewhere.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.string]
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return false }
        return pboard.setString(selectedCopyText(), forType: .string)
    }

    // MARK: Selection

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let old = selectedRange()
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard selectedRange() != old else { return }
        if old.length == 0 {
            rememberOtherSelection()
        }
        // Publishing while SwiftUI is updating the view is not allowed.
        if defersSelectionChange {
            DispatchQueue.main.async { [onSelectionChange] in onSelectionChange?() }
        } else {
            onSelectionChange?()
        }
    }

    private func rememberOtherSelection() {
        otherSelections = [:]
        if let other = window?.firstResponder as? NSTextView, other !== self {
            otherSelections[ObjectIdentifier(other)] = other.selectedRange()
        }
    }

    /// Only one selection counts: a new one in the search field or the supplement input, or a
    /// click there, clears this one, so ⌘C always copies what is visibly selected.
    @objc private func textSelectionDidChange(_ notification: Notification) {
        guard let other = notification.object as? NSTextView, other !== self,
              let window, other.window === window else {
            return
        }
        let range = other.selectedRange()
        let key = ObjectIdentifier(other)
        let previous = otherSelections[key]
            ?? (notification.userInfo?["NSOldSelectedCharacterRange"] as? NSValue)?.rangeValue
        otherSelections[key] = range
        guard selectedRange().length > 0 else { return }

        var isClicked = false
        if let event = currentEvent(), event.type == .leftMouseDown, event.window === window {
            isClicked = other.visibleRect.contains(other.convert(event.locationInWindow, from: nil))
        }
        if isClicked || previous != range {
            // The notification can arrive while SwiftUI is updating the other view.
            defersSelectionChange = true
            setSelectedRange(NSRange(location: 0, length: 0))
            defersSelectionChange = false
        }
    }

    // MARK: Accessibility

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let textStorage else { return nil }
        let string = textStorage.string as NSString
        var actions: [NSAccessibilityCustomAction] = []
        textStorage.enumerateAttribute(.knotAction, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
            guard let action = (value as? KnotReadingAction)?.kind else { return }
            var name = string.substring(with: string.paragraphRange(for: range))
                .replacingOccurrences(of: "\u{FFFC}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if case .openImage(let url) = action {
                name = url.lastPathComponent
            }
            actions.append(NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.perform(action)
                return true
            })
        }
        return actions
    }
}

// MARK: - SwiftUI

/// Keeps the text view at least as tall as what is visible, so the space below short text
/// selects too instead of dragging the panel.
final class KnotReadingScrollView: NSScrollView {
    let textView = KnotReadingTextView.make()
    private var laidOutSize = NSSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        horizontalScrollElasticity = .none
        autohidesScrollers = true
        textView.frame = bounds
        documentView = textView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func tile() {
        let origin = textView.needsScrollToTop ? .zero : contentView.bounds.origin
        super.tile()
        guard contentSize != laidOutSize else { return }
        laidOutSize = contentSize
        guard contentSize.width > 0 else { return }
        textView.needsScrollToTop = false
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.layOut(forVisibleWidth: contentSize.width)
        // A scroll view that changes size can leave its text view shifted.
        textView.setFrameOrigin(.zero)
        textView.scroll(to: origin)
    }
}

struct KnotReadingView: NSViewRepresentable {
    let content: KnotReadingContent
    let findController: KnotFindController
    var onToggleTask: ((MemoryTask) -> Void)? = nil
    var onShowHistory: (() -> Void)? = nil
    var onSupplement: (() -> Void)? = nil
    var onDoubleClick: (() -> Void)? = nil

    @Environment(\.knotTheme) private var theme

    func makeCoordinator() -> KnotFindController { findController }

    func makeNSView(context: Context) -> KnotReadingScrollView {
        let scrollView = KnotReadingScrollView(frame: .zero)
        findController.attachReadingTextView(scrollView.textView)
        return scrollView
    }

    func updateNSView(_ scrollView: KnotReadingScrollView, context: Context) {
        let view = scrollView.textView
        view.onToggleTask = onToggleTask
        view.onShowHistory = onShowHistory
        view.onSupplement = onSupplement
        view.onDoubleClick = onDoubleClick
        view.copyTitle = findController.settingsStore.t(.findActionCopySelection)
        if case .memory(let memory) = content.page {
            view.rootDirectoryURL = memory.rootDirectoryURL
        }
        view.apply(content, theme: theme)
    }

    static func dismantleNSView(_ scrollView: KnotReadingScrollView, coordinator: KnotFindController) {
        coordinator.detachReadingTextView(scrollView.textView)
    }
}

/// Stops the panel's `isMovableByWindowBackground` under the right column.
struct KnotNoWindowDrag: NSViewRepresentable {
    final class View: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
    }

    func makeNSView(context: Context) -> View { View() }

    func updateNSView(_ nsView: View, context: Context) {}
}
