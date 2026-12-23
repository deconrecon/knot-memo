import AppKit
import Foundation
import KnotCore

/// A dropped file or a pasted picture on its way into the library.
enum KnotAttachmentSource: Sendable {
    case file(URL)
    case png(Data)

    /// What a paste should attach. Empty when the pasteboard is better pasted as text.
    static func read(from pasteboard: NSPasteboard) -> [KnotAttachmentSource] {
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            return urls.map { .file($0) }
        }

        // Office apps and Numbers put a preview image next to copied text, so real text wins:
        // the image is kept only when there is no text, or the text is just a link
        // (browsers' "Copy Image" often adds the image URL).
        let text = (pasteboard.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let textIsOnlyLink = !text.contains(where: \.isWhitespace)
            && (text.hasPrefix("http://") || text.hasPrefix("https://"))
        if text.isEmpty || textIsOnlyLink, let pngData = extractPNGImageData(from: pasteboard) {
            return [.png(pngData)]
        }

        return []
    }

    /// Filters out plain directories (keeping packages) and reports whether any were skipped.
    static func excludingFolders(
        _ sources: [KnotAttachmentSource]
    ) -> (accepted: [KnotAttachmentSource], skippedFolders: Bool) {
        var accepted: [KnotAttachmentSource] = []
        var skippedFolders = false
        for source in sources {
            if case .file(let url) = source {
                let resolvedURL = url.resolvingSymlinksInPath()
                let values = try? resolvedURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                if values?.isDirectory == true && values?.isPackage != true {
                    skippedFolders = true
                    continue
                }
            }
            accepted.append(source)
        }
        return (accepted, skippedFolders)
    }

    /// Copies this source into `store` under `assets/YYYY-MM/`.
    func importInto(_ store: MemoryStore) throws -> AttachmentRef {
        switch self {
        case .file(let url):
            return try store.importAttachment(from: url)
        case .png(let data):
            return try store.importAttachment(data: data, fileExtension: "png")
        }
    }

    private static func extractPNGImageData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
            if let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                return png
            }
            if let image = NSImage(data: tiff),
               let fallbackTiff = image.tiffRepresentation,
               let rep = NSBitmapImageRep(data: fallbackTiff),
               let png = rep.representation(using: .png, properties: [:]) {
                return png
            }
        }
        return nil
    }
}

/// A step of Capture or Find that takes files.
@MainActor
protocol KnotAttachmentTarget: AnyObject {
    var canAcceptAttachments: Bool { get }
    func importAttachments(_ sources: [KnotAttachmentSource])
}
