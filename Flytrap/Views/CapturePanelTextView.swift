import SwiftUI
import AppKit

/// KNOT-HOOK: clip view that prevents horizontal scrolling so speculative or wide layouts
/// cannot leave the text view shifted off to the right.
final class KnotVerticalClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        rect.origin.x = 0
        return rect
    }
}

/// KNOT-HOOK: scroll view that keeps its text view's frame at the top-left origin. When SwiftUI
/// resized the scroll view after the text view had sized itself (e.g. the note editor growing to
/// its fixed height), the text view kept a stale negative origin (measured: y = -173), so the
/// first lines sat above the visible area and the editor looked empty or "jumped to the end".
final class KnotTextScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let documentView else { return }
        if documentView.frame.origin != .zero {
            documentView.setFrameOrigin(.zero)
        }
        if let textView = documentView as? NSTextView {
            // KNOT-HOOK: wrap to the visible width; an always-visible (legacy) scroller narrows the clip view
            let clipWidth = contentView.bounds.width
            if clipWidth > 1, abs(textView.frame.width - clipWidth) > 0.5 {
                textView.setFrameSize(NSSize(width: clipWidth, height: textView.frame.height))
            }
            let clipHeight = contentView.bounds.height
            if abs(textView.minSize.height - clipHeight) > 0.5 {
                textView.minSize = NSSize(width: 0, height: clipHeight)
            }
            if textView.frame.height < clipHeight {
                textView.setFrameSize(NSSize(width: textView.frame.width, height: clipHeight))
            }
        }
    }
}

/// NSTextView subclass that handles Cmd+key equivalents directly.
/// In an NSPanel-based menu bar app, the standard key equivalent dispatch
/// (NSApp → menu bar → responder chain) is broken because the app is not
/// the active application. By overriding performKeyEquivalent here, the
/// text view handles Cmd+A/C/V/X/Z before the event can be swallowed by
/// the NSHostingView layer above.
final class EditableTextView: NSTextView {
    // KNOT-HOOK: per-editor undo manager so undo actions are released with this text view instead of leaking into the panel
    private let ownUndoManager = UndoManager()

    override var undoManager: UndoManager? { ownUndoManager }

    func clearUndoHistory() {
        ownUndoManager.removeAllActions()
    }

    /// KNOT-HOOK: commits any active IME marked text on the window's first responder NSTextView
    /// before a mouse-clicked submit/save button runs, returning the full text if marked text was active.
    @discardableResult
    static func commitMarkedText(in window: NSWindow?) -> String? {
        guard let textView = window?.firstResponder as? NSTextView,
              textView.hasMarkedText() else {
            return nil
        }
        textView.unmarkText()
        textView.inputContext?.discardMarkedText()
        textView.didChangeText()
        return textView.string
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              let chars = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if chars == "z", (mods == .command || mods == [.command, .shift]) {
            if mods.contains(.shift) {
                if ownUndoManager.canRedo {
                    ownUndoManager.redo()
                }
            } else {
                if ownUndoManager.canUndo {
                    ownUndoManager.undo()
                }
            }
            return true
        }

        guard mods == .command else {
            return super.performKeyEquivalent(with: event)
        }

        switch chars {
        case "a": selectAll(nil); return true
        case "c": copy(nil); return true
        case "v": paste(nil); return true
        case "x": cut(nil); return true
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
    /// KNOT-HOOK: put the caret at the start and show the first line (editing an existing note)
    var startsAtTop: Bool = false
    /// KNOT-HOOK: allow disabling editing while an AI supplement request is in flight
    var isEditable: Bool = true
    /// KNOT-HOOK: how tall the user dragged the box; it still grows with longer text
    var minHeight: CGFloat = 0

    // KNOT-HOOK: diagnostic counter tracking how many times makeNSView has been invoked
    static var makeNSViewCount: Int = 0
    // KNOT-HOOK (debug): log every sizeThatFits pass when KNOT_DEBUG_IME_COMMIT is set
    static let debugLogSizing = ProcessInfo.processInfo.environment["KNOT_DEBUG_IME_COMMIT"] != nil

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
        Self.makeNSViewCount += 1 // KNOT-HOOK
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
        textView.isEditable = isEditable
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
        if startsAtTop {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
        }
        applyAttributesToStorage(in: textView)
        context.coordinator.lastAppliedStyle = Coordinator.TextStyle(
            fontSize: fontSize,
            lineHeightMultiple: lineHeightMultiple,
            textColor: textColor
        )

        let scrollView = KnotTextScrollView() // KNOT-HOOK: keeps the text view anchored at the top
        let clipView = KnotVerticalClipView() // KNOT-HOOK: disallow horizontal scrolling
        clipView.drawsBackground = false
        scrollView.contentView = clipView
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

    // KNOT-HOOK: clear the editor's undo stack when SwiftUI dismantles this view
    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        if let editable = scrollView.documentView as? EditableTextView {
            editable.clearUndoHistory()
        } else if let textView = scrollView.documentView as? NSTextView {
            textView.undoManager?.removeAllActions()
        }
        coordinator.textView = nil
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }

        // KNOT-HOOK: live-update typography/colors only when parameters actually changed
        let currentStyle = Coordinator.TextStyle(
            fontSize: fontSize,
            lineHeightMultiple: lineHeightMultiple,
            textColor: textColor
        )
        let styleChanged = context.coordinator.lastAppliedStyle != currentStyle
        if styleChanged {
            let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
            if textView.font != font {
                textView.font = font
            }
            textView.textColor = textColor
            textView.defaultParagraphStyle = makeParagraphStyle()
            textView.typingAttributes = makeAttributes()
        }
        if textView.insertionPointColor != insertionPointColor {
            textView.insertionPointColor = insertionPointColor
        }
        if textView.isEditable != isEditable {
            textView.isEditable = isEditable
            if !isEditable, let window = textView.window, window.firstResponder === textView {
                window.makeFirstResponder(nil)
            }
        }
        if let editable = textView as? EditableTextView {
            let newPlaceholder = makePlaceholder()
            if editable.placeholderAttributedString != newPlaceholder {
                editable.placeholderAttributedString = newPlaceholder
            }
        }

        if !textView.hasMarkedText() {
            var didReplaceString = false
            // KNOT-HOOK: only overwrite string for external updates (not values just synced from textDidChange)
            let isEchoFromTextDidChange = (context.coordinator.lastSentText == text)
            if textView.string != text && !isEchoFromTextDidChange {
                if let editable = textView as? EditableTextView {
                    editable.clearUndoHistory()
                } else {
                    textView.undoManager?.removeAllActions()
                }
                let selectedRanges = textView.selectedRanges
                textView.string = text
                didReplaceString = true
                context.coordinator.hasPendingTextChange = true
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
            if textView.string == text {
                context.coordinator.lastSentText = nil
            }
            if didReplaceString || styleChanged {
                applyAttributesToStorage(in: textView)
                context.coordinator.lastAppliedStyle = currentStyle
            }
        }
    }

    // KNOT-HOOK: synchronous height measurement (1 line minimum, grows up to maxLines then scrolls)
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scrollView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = scrollView.documentView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return nil
        }

        let liveWidth = scrollView.frame.width
        let proposedWidth: CGFloat? = proposal.width.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let fallbackWidth: CGFloat = (liveWidth.isFinite && liveWidth > 1) ? liveWidth : 400
        let layoutWidth = max(proposedWidth ?? fallbackWidth, 60)
        let isLivePass = liveWidth <= 1 || abs(layoutWidth - liveWidth) < 0.5

        // KNOT-HOOK: one line is the font's default line height times the multiple (15pt → 27.9),
        // not fontSize × multiple (24), so the field no longer jumps taller on the first keystroke.
        let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        let singleLineHeight = ceil(layoutManager.defaultLineHeight(for: font) * lineHeightMultiple)
        let minHeight = max(singleLineHeight * CGFloat(max(minLines, 1)), self.minHeight) // KNOT-HOOK
        let maxHeight = max(singleLineHeight * CGFloat(max(maxLines, minLines)), minHeight) // KNOT-HOOK

        // KNOT-HOOK: speculative SwiftUI sizing passes must not mutate the live text view,
        // text container, scroller visibility, scroll position, or selection.
        if !isLivePass {
            var measured: CGFloat = minHeight
            if !textView.string.isEmpty {
                let tempStorage: NSTextStorage
                if let sourceStorage = textView.textStorage {
                    tempStorage = NSTextStorage(attributedString: sourceStorage)
                } else {
                    tempStorage = NSTextStorage(string: textView.string, attributes: makeAttributes())
                }
                let tempLayoutManager = NSLayoutManager()
                let tempContainer = NSTextContainer(size: NSSize(width: layoutWidth, height: .greatestFiniteMagnitude))
                tempContainer.lineFragmentPadding = textContainer.lineFragmentPadding
                tempLayoutManager.addTextContainer(tempContainer)
                tempStorage.addLayoutManager(tempLayoutManager)

                func measureTempHeight(atWidth width: CGFloat) -> CGFloat {
                    tempContainer.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
                    tempLayoutManager.ensureLayout(for: tempContainer)
                    let usedRect = tempLayoutManager.usedRect(for: tempContainer)
                    let extraMaxY = tempLayoutManager.extraLineFragmentRect.maxY
                    return ceil(max(usedRect.height, extraMaxY))
                }

                measured = measureTempHeight(atWidth: layoutWidth)
                if measured > maxHeight + 1 && scrollView.scrollerStyle == .legacy {
                    let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
                    measured = measureTempHeight(atWidth: max(layoutWidth - scrollerWidth, 60))
                }
            }
            let clampedHeight = min(max(measured, minHeight), maxHeight)
            let needsScroll = measured > maxHeight + 1
            if Self.debugLogSizing {
                let line = "[KNOT-SIZE-DEBUG] live=false proposal=\(proposal.width.map { String(describing: $0) } ?? "nil") target=\(layoutWidth) measured=\(measured) max=\(maxHeight) needsScroll=\(needsScroll) frameW=\(textView.frame.width) clipW=\(scrollView.contentView.bounds.width) clipOrigin=\(NSStringFromPoint(scrollView.contentView.bounds.origin))\n"
                try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
            }
            return CGSize(width: layoutWidth, height: clampedHeight)
        }

        func measureHeight(atWidth width: CGFloat) -> CGFloat {
            if abs(textView.frame.width - width) > 0.5 {
                textView.frame.size.width = width
            }
            if abs(textContainer.containerSize.width - width) > 0.5 {
                textContainer.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            }
            layoutManager.ensureLayout(for: textContainer)
            let usedRect = layoutManager.usedRect(for: textContainer)
            let extraMaxY = layoutManager.extraLineFragmentRect.maxY
            return ceil(max(usedRect.height, extraMaxY))
        }

        var measured: CGFloat = minHeight
        if !textView.string.isEmpty {
            measured = measureHeight(atWidth: layoutWidth)
            // KNOT-HOOK: once it scrolls, a legacy (always-visible) scroller takes its width from the
            // text area; lay out at the narrower width so line ends are not hidden under the scroller.
            if measured > maxHeight + 1 && scrollView.scrollerStyle == .legacy {
                let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
                measured = measureHeight(atWidth: max(layoutWidth - scrollerWidth, 60))
            }
            // KNOT-HOOK: mid-edit (e.g. during IME composition) the layout manager can report a zero
            // height for non-empty text; reuse the last good height so the scroller does not flip off
            // and the clip view does not jump back to the top.
            if measured <= 0.5 {
                measured = context.coordinator.lastMeasuredHeight ?? minHeight
            } else {
                context.coordinator.lastMeasuredHeight = measured
            }
        } else {
            context.coordinator.lastMeasuredHeight = nil
        }

        let clampedHeight = min(max(measured, minHeight), maxHeight)
        let needsScroll = measured > maxHeight + 1
        if Self.debugLogSizing {
            let line = "[KNOT-SIZE-DEBUG] live=true proposal=\(proposal.width.map { String(describing: $0) } ?? "nil") target=\(layoutWidth) measured=\(measured) max=\(maxHeight) needsScroll=\(needsScroll) frameW=\(textView.frame.width) clipW=\(scrollView.contentView.bounds.width) clipOrigin=\(NSStringFromPoint(scrollView.contentView.bounds.origin))\n"
            try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
        }
        if scrollView.hasVerticalScroller != needsScroll {
            scrollView.hasVerticalScroller = needsScroll
        }
        let currentTextLength = (textView.string as NSString).length
        let currentSelection = textView.selectedRange()
        let clipView = scrollView.contentView
        let effectiveVisibleHeight = clipView.bounds.height > 1 ? clipView.bounds.height : clampedHeight

        // KNOT-HOOK: one-shot startsAtTop after initial sizing, plus clip-bounds clamping & caret visibility when scrollable
        if startsAtTop && !context.coordinator.hasAppliedInitialScrollToTop {
            context.coordinator.hasAppliedInitialScrollToTop = true
            let topSelection = NSRange(location: 0, length: 0)
            textView.setSelectedRange(topSelection)
            clipView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(clipView)
            context.coordinator.lastScrollTextLength = currentTextLength
            context.coordinator.lastScrollSelection = topSelection
            context.coordinator.lastScrollVisibleHeight = effectiveVisibleHeight
            context.coordinator.lastScrollClampedHeight = clampedHeight
            context.coordinator.hasPendingTextChange = false
            DispatchQueue.main.async { [weak scrollView, weak textView, weak coordinator = context.coordinator] in
                guard let scrollView, let textView else { return }
                textView.setSelectedRange(topSelection)
                scrollView.contentView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(scrollView.contentView)
                let postHeight = scrollView.contentView.bounds.height
                if postHeight > 1 {
                    coordinator?.lastScrollVisibleHeight = postHeight
                }
            }
        } else if !needsScroll {
            if clipView.bounds.origin.y != 0 {
                clipView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(clipView)
            }
            context.coordinator.lastScrollTextLength = currentTextLength
            context.coordinator.lastScrollSelection = currentSelection
            context.coordinator.lastScrollVisibleHeight = effectiveVisibleHeight
            context.coordinator.lastScrollClampedHeight = clampedHeight
            context.coordinator.hasPendingTextChange = false
        } else {
            let constrained = clipView.constrainBoundsRect(clipView.bounds)
            if constrained.origin != clipView.bounds.origin {
                clipView.scroll(to: constrained.origin)
                scrollView.reflectScrolledClipView(clipView)
            }

            let textLengthChanged = context.coordinator.lastScrollTextLength != currentTextLength
            let selectionChanged = context.coordinator.lastScrollSelection != currentSelection
            let visibleHeightChanged = context.coordinator.lastScrollVisibleHeight.map { abs($0 - effectiveVisibleHeight) > 0.5 } ?? true
            let clampedHeightChanged = context.coordinator.lastScrollClampedHeight.map { abs($0 - clampedHeight) > 0.5 } ?? true
            let shouldScrollToCaret = context.coordinator.hasPendingTextChange
                || textLengthChanged
                || selectionChanged
                || visibleHeightChanged
                || clampedHeightChanged

            context.coordinator.lastScrollTextLength = currentTextLength
            context.coordinator.lastScrollSelection = currentSelection
            context.coordinator.lastScrollVisibleHeight = effectiveVisibleHeight
            context.coordinator.lastScrollClampedHeight = clampedHeight
            context.coordinator.hasPendingTextChange = false

            if shouldScrollToCaret {
                if clipView.bounds.height > 1 {
                    textView.scrollRangeToVisible(currentSelection)
                }
                if abs(clipView.bounds.height - clampedHeight) > 0.5 {
                    DispatchQueue.main.async { [weak scrollView, weak textView, weak coordinator = context.coordinator] in
                        guard let scrollView, let textView else { return }
                        let clipView = scrollView.contentView
                        let constrained = clipView.constrainBoundsRect(clipView.bounds)
                        if constrained.origin != clipView.bounds.origin {
                            clipView.scroll(to: constrained.origin)
                            scrollView.reflectScrolledClipView(clipView)
                        }
                        if clipView.bounds.height > 1 {
                            textView.scrollRangeToVisible(textView.selectedRange())
                            coordinator?.lastScrollVisibleHeight = clipView.bounds.height
                        }
                    }
                }
            }
        }
        return CGSize(width: layoutWidth, height: clampedHeight)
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
        // KNOT-HOOK: cached typography/color parameters to avoid re-applying storage attributes on every keystroke
        struct TextStyle: Equatable {
            let fontSize: CGFloat
            let lineHeightMultiple: CGFloat
            let textColor: NSColor
        }

        var parent: CapturePanelTextView
        weak var textView: NSTextView?
        var lastAppliedStyle: TextStyle? = nil // KNOT-HOOK
        var lastSentText: String? = nil // KNOT-HOOK
        var hasAppliedInitialScrollToTop: Bool = false // KNOT-HOOK
        var lastMeasuredHeight: CGFloat? = nil // KNOT-HOOK: last non-zero live measurement
        // KNOT-HOOK: last state for which caret visibility was checked, preventing unrelated relayouts from pulling scroll back
        var lastScrollTextLength: Int? = nil
        var lastScrollSelection: NSRange? = nil
        var lastScrollVisibleHeight: CGFloat? = nil
        var lastScrollClampedHeight: CGFloat? = nil
        var hasPendingTextChange: Bool = false

        init(_ parent: CapturePanelTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let current = textView.string
            lastSentText = current // KNOT-HOOK
            hasPendingTextChange = true // KNOT-HOOK
            parent.text = current
            textView.enclosingScrollView?.invalidateIntrinsicContentSize()
        }

        // KNOT-HOOK: re-measure while an input method composes (no textDidChange is posted then)
        func markedTextDidChange() {
            hasPendingTextChange = true // KNOT-HOOK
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
