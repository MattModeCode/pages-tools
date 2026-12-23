import AppKit
import AVFoundation
import PDFKit

/// Draws the icon that stands for an embedded file.
public enum IconArtwork {
    public static let size = CGSize(width: 96, height: 118)

    /// `aspect` (width over height) is used when an icon has to fit a picture that is already in the text.
    public static func png(for file: EmbeddedFile, preview: CGImage?, aspect: CGFloat? = nil, scale: CGFloat = 4) -> Data? {
        var canvas = size
        if let aspect, aspect > 0 {
            if aspect > size.width / size.height { canvas.width = size.height * aspect } else { canvas.height = size.width / aspect }
        }
        guard let context = CGContext(data: nil, width: Int(canvas.width * scale), height: Int(canvas.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(file, preview: file.showsThumbnail ? preview : nil)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static func tint(_ kind: EmbeddedFile.Kind) -> NSColor {
        switch kind {
        case .pdf: NSColor(srgbRed: 0.86, green: 0.20, blue: 0.18, alpha: 1)
        case .image: NSColor(srgbRed: 0.10, green: 0.48, blue: 0.90, alpha: 1)
        case .audio: NSColor(srgbRed: 0.93, green: 0.45, blue: 0.09, alpha: 1)
        }
    }

    private static func draw(_ file: EmbeddedFile, preview: CGImage?) {
        // Label, up to two lines, along the bottom.
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let font = NSFont.systemFont(ofSize: 9.5, weight: .medium), ink = NSColor(white: 0.13, alpha: 1)
        let label = file.label as NSString, attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .paragraphStyle: style]
        if label.size(withAttributes: attributes).width <= size.width - 4 {
            label.draw(in: CGRect(x: 2, y: 12, width: size.width - 4, height: 13), withAttributes: attributes)
        } else {
            let (first, second) = split(file.label, font: font, width: size.width - 4)
            (first as NSString).draw(in: CGRect(x: 2, y: 12, width: size.width - 4, height: 13), withAttributes: attributes)
            (second as NSString).draw(in: CGRect(x: 2, y: 0, width: size.width - 4, height: 13), withAttributes: attributes)
        }

        let tint = tint(file.kind), area = CGRect(x: 0, y: 30, width: size.width, height: 86)
        if let preview {
            let scale = min(area.width / CGFloat(preview.width), area.height / CGFloat(preview.height))
            let w = CGFloat(preview.width) * scale, h = CGFloat(preview.height) * scale
            let frame = CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h).insetBy(dx: 0.5, dy: 0.5)
            let context = NSGraphicsContext.current!.cgContext
            NSColor.white.setFill(); frame.fill()
            context.interpolationQuality = .high
            context.draw(preview, in: frame)
            NSColor(white: 0, alpha: 0.25).setStroke()
            NSBezierPath(rect: frame).stroke()
            badge(file.fileExtension, tint: tint, at: CGPoint(x: frame.midX, y: frame.minY + 9))
            return
        }
        let sheet = CGRect(x: area.midX - 33, y: area.minY, width: 66, height: 86), fold: CGFloat = 18
        let outline = NSBezierPath()
        outline.move(to: CGPoint(x: sheet.minX + 5, y: sheet.minY))
        outline.appendArc(from: CGPoint(x: sheet.maxX, y: sheet.minY), to: CGPoint(x: sheet.maxX, y: sheet.maxY - fold), radius: 5)
        outline.line(to: CGPoint(x: sheet.maxX, y: sheet.maxY - fold))
        outline.line(to: CGPoint(x: sheet.maxX - fold, y: sheet.maxY))
        outline.appendArc(from: CGPoint(x: sheet.minX, y: sheet.maxY), to: CGPoint(x: sheet.minX, y: sheet.minY), radius: 5)
        outline.appendArc(from: CGPoint(x: sheet.minX, y: sheet.minY), to: CGPoint(x: sheet.maxX, y: sheet.minY), radius: 5)
        outline.close()
        NSColor.white.setFill(); outline.fill()
        NSColor(white: 0.62, alpha: 1).setStroke(); outline.lineWidth = 1; outline.stroke()
        let corner = NSBezierPath()
        corner.move(to: CGPoint(x: sheet.maxX - fold, y: sheet.maxY))
        corner.line(to: CGPoint(x: sheet.maxX - fold, y: sheet.maxY - fold + 3))
        corner.appendArc(from: CGPoint(x: sheet.maxX - fold, y: sheet.maxY - fold), to: CGPoint(x: sheet.maxX, y: sheet.maxY - fold), radius: 3)
        corner.line(to: CGPoint(x: sheet.maxX, y: sheet.maxY - fold))
        NSColor(white: 0.93, alpha: 1).setFill(); corner.fill()
        corner.lineWidth = 1; corner.stroke()

        glyph(file, tint: tint, in: CGRect(x: sheet.minX + 11, y: sheet.minY + 30, width: 44, height: 32))
        badge(file.fileExtension, tint: tint, at: CGPoint(x: sheet.midX, y: sheet.minY + 14))
    }

    private static func glyph(_ file: EmbeddedFile, tint: NSColor, in box: CGRect) {
        switch file.kind {
        case .pdf:
            NSColor(white: 0.78, alpha: 1).setFill()
            for (i, width) in [0.62, 1, 0.92, 0.7].enumerated() {
                NSBezierPath(roundedRect: CGRect(x: box.minX, y: box.maxY - 5 - CGFloat(i) * 8, width: box.width * width, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
            }
        case .image:
            tint.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
            tint.setFill()
            NSBezierPath(ovalIn: CGRect(x: box.minX + 6, y: box.maxY - 13, width: 7, height: 7)).fill()
            let hills = NSBezierPath()
            hills.move(to: CGPoint(x: box.minX + 3, y: box.minY + 3))
            hills.line(to: CGPoint(x: box.minX + 15, y: box.minY + 16)); hills.line(to: CGPoint(x: box.minX + 21, y: box.minY + 10))
            hills.line(to: CGPoint(x: box.minX + 31, y: box.minY + 22)); hills.line(to: CGPoint(x: box.maxX - 3, y: box.minY + 3))
            hills.close(); hills.fill()
        case .audio:
            tint.setFill()
            let bars: [CGFloat] = [0.25, 0.5, 0.85, 0.45, 1, 0.65, 0.9, 0.35, 0.6, 0.25]
            let top: CGFloat = file.duration == nil ? 0 : 8
            for (i, value) in bars.enumerated() {
                let height = (box.height - top) * value
                NSBezierPath(roundedRect: CGRect(x: box.minX + CGFloat(i) * 4.5, y: box.minY + top + (box.height - top - height) / 2, width: 2.6, height: height), xRadius: 1.3, yRadius: 1.3).fill()
            }
            if let duration = file.duration {
                let style = NSMutableParagraphStyle(); style.alignment = .center
                (time(duration) as NSString).draw(in: CGRect(x: box.minX - 8, y: box.minY - 3, width: box.width + 16, height: 10),
                    withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 7.5, weight: .medium), .foregroundColor: NSColor(white: 0.35, alpha: 1), .paragraphStyle: style])
            }
        }
    }

    private static func badge(_ text: String, tint: NSColor, at centre: CGPoint) {
        guard !text.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9.5, weight: .bold), .foregroundColor: NSColor.white]
        let string = String(text.prefix(5)) as NSString, bounds = string.size(withAttributes: attributes)
        let box = CGRect(x: centre.x - bounds.width / 2 - 5, y: centre.y - 7, width: bounds.width + 10, height: 14)
        tint.setFill(); NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5).fill()
        string.draw(at: CGPoint(x: box.minX + 5, y: box.midY - bounds.height / 2), withAttributes: attributes)
    }

    private static func split(_ text: String, font: NSFont, width: CGFloat) -> (String, String) {
        var end = text.startIndex
        while end < text.endIndex, (String(text[...end]) as NSString).size(withAttributes: [.font: font]).width <= width { end = text.index(after: end) }
        // Prefer to break after a space or punctuation, if that keeps a reasonable first line.
        if let nice = text[..<end].lastIndex(where: { !$0.isLetter && !$0.isNumber }), text.distance(from: text.startIndex, to: nice) > 5 { end = text.index(after: nice) }
        return (String(text[..<end]).trimmingCharacters(in: .whitespaces), String(text[end...]).trimmingCharacters(in: .whitespaces))
    }

    public static func time(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// A small picture of the file, for icons and previews. nil for audio and for formats macOS can't read.
    public static func preview(_ url: URL, kind: EmbeddedFile.Kind, maxSize: Int = 512) -> CGImage? {
        switch kind {
        case .audio: return nil
        case .pdf:
            guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
            return page.thumbnail(of: CGSize(width: maxSize, height: maxSize), for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
        case .image:
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
               let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSize] as CFDictionary) { return image }
            guard let image = NSImage(contentsOf: url), image.size.width > 0 else { return nil }
            let scale = CGFloat(maxSize) / max(image.size.width, image.size.height)
            var box = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
            return image.cgImage(forProposedRect: &box, context: nil, hints: nil)
        }
    }

    public static func duration(_ url: URL) async -> Double? {
        guard let time = try? await AVURLAsset(url: url).load(.duration), time.isNumeric, time.seconds > 0 else { return nil }
        return time.seconds
    }
}
