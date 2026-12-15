import SwiftUI
import AppKit

/// NSTextView subclass that handles Cmd+key equivalents directly.
/// In an NSPanel-based menu bar app, the standard key equivalent dispatch
/// (NSApp → menu bar → responder chain) is broken because the app is not
/// the active application. By overriding performKeyEquivalent here, the
/// text view handles Cmd+A/C/V/X/Z before the event can be swallowed by
/// the NSHostingView layer above.
final class EditableTextView: NSTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
              let chars = event.charactersIgnoringModifiers else {
            return super.performKeyEquivalent(with: event)
        }

        switch chars {
        case "a": selectAll(nil); return true
        case "c": copy(nil); return true
        case "v": paste(nil); return true
        case "x": cut(nil); return true
        case "z":
            if event.modifierFlags.contains(.shift) {
                undoManager?.redo()
            } else {
                undoManager?.undo()
            }
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    // KNOT-HOOK: placeholder drawn by the text view itself, with the same paragraph style as typed
    // text, so it sits exactly where the first typed line will appear and disappears as soon as an
    // input method starts composing (marked text is part of `string`).
    var placeholderAttributedString: NSAttributedString? {
        didSet { needsDisplay = true }
    }

    /// KNOT-HOOK: called whenever input-method marked text changes. Marked text does not post
    /// `textDidChange`, so without this the height is not re-measured while composing.
    var onMarkedTextChange: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let placeholder = placeholderAttributedString else { return }
        let origin = textContainerOrigin
        let padding = textContainer?.lineFragmentPadding ?? 0
        let rect = NSRect(
            x: origin.x + padding,
            y: origin.y,
            width: max(0, bounds.width - origin.x * 2 - padding * 2),
            height: bounds.height
        )
        placeholder.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
        onMarkedTextChange?()
    }

    override func unmarkText() {
        super.unmarkText()
        needsDisplay = true
        onMarkedTextChange?()
    }
}

struct CapturePanelTextView: NSViewRepresentable {
    @Binding var text: String
    // KNOT-HOOK: theme-driven typography, colors, dynamic height bounds, and focus reporting
    var fontSize: CGFloat = 15
    var lineHeightMultiple: CGFloat = 1.55
    var minLines: Int = 1
    var maxLines: Int = 10
    var textColor: NSColor = .textColor
    var insertionPointColor: NSColor = .labelColor
    var onFocusChange: ((Bool) -> Void)? = nil
    // KNOT-HOOK: in-view placeholder, and a relayout trigger for input-method composition.
    // The owner bumps `layoutRevision` from `onLayoutInvalidated` so SwiftUI re-measures the height.
    var placeholder: String? = nil
    var placeholderColor: NSColor = .placeholderTextColor
    var layoutRevision: Int = 0
    var onLayoutInvalidated: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    private func makeParagraphStyle() -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        return style
    }

    private func makeAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: textColor,
            .paragraphStyle: makeParagraphStyle(),
        ]
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = EditableTextView()
        textView.delegate = context.coordinator
        // KNOT-HOOK: system font with configurable size, line height, text color, and accent cursor
        let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        let paragraphStyle = makeParagraphStyle()
        textView.font = font
        textView.textColor = textColor
        textView.insertionPointColor = insertionPointColor
        textView.defaultParagraphStyle = paragraphStyle
        textView.typingAttributes = makeAttributes()
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 0)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.string = text
        applyAttributesToStorage(in: textView)

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true

        textView.placeholderAttributedString = makePlaceholder()
        textView.onMarkedTextChange = { [weak coordinator = context.coordinator] in
            coordinator?.markedTextDidChange()
        }

        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }

        // KNOT-HOOK: live-update font, colors, and cursor when theme or appearance changes
        let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        if textView.font != font {
            textView.font = font
        }
        textView.textColor = textColor
        textView.insertionPointColor = insertionPointColor
        textView.defaultParagraphStyle = makeParagraphStyle()
        textView.typingAttributes = makeAttributes()
        if let editable = textView as? EditableTextView {
            let newPlaceholder = makePlaceholder()
            if editable.placeholderAttributedString != newPlaceholder {
                editable.placeholderAttributedString = newPlaceholder
            }
        }

        if !textView.hasMarkedText() {
            if textView.string != text {
                let selectedRanges = textView.selectedRanges
                textView.string = text
                let length = (text as NSString).length
                let clampedRanges = selectedRanges.map { rangeValue -> NSValue in
                    let r = rangeValue.rangeValue
                    let loc = min(r.location, length)
                    let len = min(r.length, max(0, length - loc))
                    return NSValue(range: NSRange(location: loc, length: len))
                }
                if !clampedRanges.isEmpty {
                    textView.selectedRanges = clampedRanges
                }
            }
            applyAttributesToStorage(in: textView)
        }
    }

    // KNOT-HOOK: synchronous height measurement (1 line minimum, grows up to maxLines then scrolls)
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scrollView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = scrollView.documentView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return nil
        }

        let targetWidth = max(proposal.width ?? scrollView.bounds.width, 120)
        // KNOT-HOOK: one line is the font's default line height times the multiple (15pt → 27.9),
        // not fontSize × multiple (24), so the field no longer jumps taller on the first keystroke.
        let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        let singleLineHeight = ceil(layoutManager.defaultLineHeight(for: font) * lineHeightMultiple)
        let minHeight = singleLineHeight * CGFloat(max(minLines, 1))
        let maxHeight = singleLineHeight * CGFloat(max(maxLines, minLines))

        var measured: CGFloat = minHeight
        if !textView.string.isEmpty {
            if abs(textView.frame.width - targetWidth) > 0.5 {
                textView.frame.size.width = targetWidth
            }
            let previousWidth = textContainer.containerSize.width
            if abs(previousWidth - targetWidth) > 0.5 {
                textContainer.containerSize = NSSize(width: targetWidth, height: .greatestFiniteMagnitude)
            }
            layoutManager.ensureLayout(for: textContainer)
            let usedRect = layoutManager.usedRect(for: textContainer)
            let extraMaxY = layoutManager.extraLineFragmentRect.maxY
            measured = ceil(max(usedRect.height, extraMaxY))
        }

        let clampedHeight = min(max(measured, minHeight), maxHeight)
        let needsScroll = measured > maxHeight + 1
        if scrollView.hasVerticalScroller != needsScroll {
            scrollView.hasVerticalScroller = needsScroll
        }
        // KNOT-HOOK: if the text view scrolled while it was briefly too short (e.g. marked text
        // wrapped before the height caught up), bring the first line back once everything fits.
        if !needsScroll, scrollView.contentView.bounds.origin.y != 0 {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        return CGSize(width: targetWidth, height: clampedHeight)
    }

    private func makePlaceholder() -> NSAttributedString? {
        guard let placeholder, !placeholder.isEmpty else { return nil }
        var attributes = makeAttributes()
        attributes[.foregroundColor] = placeholderColor
        return NSAttributedString(string: placeholder, attributes: attributes)
    }

    private func applyAttributesToStorage(in textView: NSTextView) {
        guard let storage = textView.textStorage, storage.length > 0 else { return }
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.addAttributes(makeAttributes(), range: fullRange)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CapturePanelTextView
        weak var textView: NSTextView?

        init(_ parent: CapturePanelTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            textView.enclosingScrollView?.invalidateIntrinsicContentSize()
        }

        // KNOT-HOOK: re-measure while an input method composes (no textDidChange is posted then)
        func markedTextDidChange() {
            textView?.enclosingScrollView?.invalidateIntrinsicContentSize()
            parent.onLayoutInvalidated?()
        }

        // KNOT-HOOK: notify SwiftUI views when focus enters/leaves the text view
        func textDidBeginEditing(_ notification: Notification) {
            parent.onFocusChange?(true)
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.onFocusChange?(false)
        }
    }
}
