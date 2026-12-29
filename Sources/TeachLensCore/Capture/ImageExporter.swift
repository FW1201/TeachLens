import AppKit
import UniformTypeIdentifiers

/// Shared helpers for exporting a captured image: copying it to the clipboard
/// or saving it to a PNG file, mirroring TeachLens's Ctrl+C / Ctrl+S behaviour.
@MainActor
enum ImageExporter {
    /// The image with its size in points, so a Retina capture pastes at the
    /// size it had on screen instead of twice as large.
    private static func bitmap(_ image: CGImage, scale: CGFloat) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(cgImage: image)
        let scale = max(1, scale)
        rep.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        return rep
    }

    static func pngData(_ image: CGImage, scale: CGFloat) -> Data? {
        bitmap(image, scale: scale).representation(using: .png, properties: [:])
    }

    /// Copies the image to the general pasteboard as PNG and TIFF so it can be
    /// pasted into the widest range of apps. `scale` is pixels per point.
    static func copyToPasteboard(
        _ image: CGImage,
        scale: CGFloat = 1,
        transcript: String = "",
        pasteboard: NSPasteboard = .general
    ) {
        guard let item = makePasteboardItem(image: image, scale: scale, transcript: transcript) else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// Builds one pasteboard item with image fallbacks. When the transcript is
    /// non-empty, the same item also carries rich RTFD/HTML representations
    /// containing both the image and text plus a plain-text fallback.
    static func makePasteboardItem(image: CGImage, scale: CGFloat = 1, transcript: String) -> NSPasteboardItem? {
        let rep = bitmap(image, scale: scale)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }

        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = rep.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }

        guard !transcript.isEmpty else { return item }

        let attachment = NSTextAttachment(data: png, ofType: UTType.png.identifier)
        let richText = NSMutableAttributedString(
            attributedString: NSAttributedString(attachment: attachment)
        )
        richText.append(NSAttributedString(string: "\n\(transcript)"))
        let fullRange = NSRange(location: 0, length: richText.length)
        if let rtfd = try? richText.data(
            from: fullRange,
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
        ) {
            item.setData(rtfd, forType: .rtfd)
        }

        let escapedTranscript = escapeHTML(transcript).replacingOccurrences(of: "\n", with: "<br>")
        let html = """
        <div><img alt="Snip" width="\(Int(rep.size.width))" src="data:image/png;base64,\(png.base64EncodedString())"><p>\(escapedTranscript)</p></div>
        """
        item.setString(html, forType: .html)
        item.setString(transcript, forType: .string)
        return item
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// Presents a Save dialog defaulting to a timestamped PNG name and writes
    /// the image as PNG. Returns where it went, or nil.
    static func presentSavePanel(for image: CGImage, scale: CGFloat) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(suggestedName()).png"
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            guard let png = pngData(image, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: url)
            return url
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// Writes the image as a timestamped PNG into `directoryPath` (or the user's
    /// Documents folder when it is empty), creating the directory if needed.
    static func writeToDirectory(
        _ image: CGImage,
        scale: CGFloat,
        directoryPath: String,
        userSelectedResourceAccess: UserSelectedResourceAccess
    ) -> URL? {
        do {
            return try userSelectedResourceAccess.withAccess(
                to: .snipDirectory,
                legacyPath: resolvedSaveDirectory(directoryPath).path
            ) { directoryURL -> URL in
                try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                // Two shots within a second get different names.
                let url = RecordingVault.freeURL(in: directoryURL, name: suggestedName(), extension: "png")
                guard let png = pngData(image, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
                try png.write(to: url)
                return url
            }
        } catch {
            FocusReturn.takeFocus()
            defer { FocusReturn.giveBack() }
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// The directory used when saving directly: the configured folder, or the
    /// user's Documents folder when unset.
    static func resolvedSaveDirectory(_ directoryPath: String) -> URL {
        let trimmed = directoryPath.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return defaultSaveDirectory()
        }
        return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// The default save location shown in Settings and used when no directory is
    /// configured: the user's Documents folder.
    static func defaultSaveDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    /// "TeachLens YYYY-MM-DD HHMMSS", used for pictures and recordings.
    static func suggestedName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        return "TeachLens \(formatter.string(from: Date()))"
    }
}
