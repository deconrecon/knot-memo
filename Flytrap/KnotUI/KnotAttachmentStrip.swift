import AppKit
import KnotCore
import SwiftUI

/// Wrapping row of attachment thumbnails and file chips; takes no room without attachments.
struct KnotAttachmentStrip: View {
    let attachments: [AttachmentRef]
    let rootURL: URL?
    let removeHelp: String
    let onRemove: (AttachmentRef) -> Void

    @Environment(\.knotTheme) private var theme

    var body: some View {
        if !attachments.isEmpty {
            KnotFlowChipsLayout(spacing: 6, lineSpacing: 6) {
                ForEach(attachments, id: \.relativePath) { ref in
                    attachmentItemView(ref)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func attachmentItemView(_ ref: AttachmentRef) -> some View {
        if ref.isImage,
           let rootURL,
           let image = KnotAttachmentImageCache.image(
               at: rootURL.appendingPathComponent(ref.relativePath, isDirectory: false)
           ) {
            KnotAttachmentThumbnailView(
                image: image,
                removeHelp: removeHelp,
                onRemove: { onRemove(ref) }
            )
        } else {
            attachmentChip(ref)
        }
    }

    private func attachmentChip(_ ref: AttachmentRef) -> some View {
        HStack(spacing: 5) {
            Image(systemName: ref.isImage ? "photo" : "doc")
                .font(.system(size: 11))
                .foregroundColor(theme.text2)
            Text(ref.originalFilename)
                .font(.system(size: 11.5))
                .foregroundColor(theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160, alignment: .leading)
            Button(action: { onRemove(ref) }) {
                Text(verbatim: "×")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.text2)
            }
            .buttonStyle(.plain)
            .help(removeHelp)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .knotChipStyle()
    }
}

/// 40×40 image attachment thumbnail with rounded corners, 1pt line border, and hover-revealed × remove button.
private struct KnotAttachmentThumbnailView: View {
    let image: NSImage
    let removeHelp: String
    let onRemove: () -> Void

    @Environment(\.knotTheme) private var theme
    @State private var isHovered: Bool = false

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                    .strokeBorder(theme.line, lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                if isHovered {
                    Button(action: onRemove) {
                        Text(verbatim: "×")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 15, height: 15)
                            .background(Circle().fill(Color.black.opacity(0.68)))
                    }
                    .buttonStyle(.plain)
                    .padding(2)
                    .help(removeHelp)
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}
