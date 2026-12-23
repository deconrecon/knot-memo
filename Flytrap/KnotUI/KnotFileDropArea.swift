import SwiftUI

/// Takes files dropped anywhere on the panel. It lies on top of everything, because a text box
/// would insert a dropped file's path; other drags go to what is below.
struct KnotFileDropArea: NSViewRepresentable {
    @Binding var isTargeted: Bool
    /// Where dropped files go at the moment; nil refuses them.
    let target: () -> (any KnotAttachmentTarget)?

    final class Area: NSView {
        var target: () -> (any KnotAttachmentTarget)? = { nil }
        var onTargetedChange: (Bool) -> Void = { _ in }

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([.fileURL])
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard target() != nil else { return [] }
            onTargetedChange(true)
            return .copy
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            onTargetedChange(false)
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            onTargetedChange(false)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard let target = target() else { return false }
            target.importAttachments(KnotAttachmentSource.read(from: sender.draggingPasteboard))
            return true
        }
    }

    func makeNSView(context: Context) -> Area {
        Area()
    }

    func updateNSView(_ area: Area, context: Context) {
        area.target = target
        area.onTargetedChange = { isTargeted = $0 }
    }
}
