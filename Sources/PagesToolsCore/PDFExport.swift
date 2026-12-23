import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Turns the PDF that Pages makes into one that carries the embedded files.
struct PDFExport {
    /// Something clickable: an icon, or a line in the contents list.
    struct Spot { let page: Int; let rect: CGRect; let fileID: String }

    var files: [EmbeddedFile]
    var spots: [Spot]
    /// The file as embedded, and a readable copy for adding its pages.
    var original: (EmbeddedFile) -> URL
    var readable: (EmbeddedFile) -> URL
    /// Adds PDFs and images as pages at the back. Otherwise everything is an attachment.
    var addsPages: Bool
    var title: String
    var password: String?

    enum Failure: LocalizedError {
        case unreadable(String), internalError
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "“\(name)” couldn’t be read, so the document wasn’t exported."
            case .internalError: "The PDF couldn’t be put together."
            }
        }
    }

    func data(from main: Data) throws -> Data {
        guard let document = PDFDocument(data: main), let first = document.page(at: 0) else { throw Failure.internalError }
        let sheet = PageRenderer.size(first), used = files.filter { f in spots.contains { $0.fileID == f.id } }
        var targets: [String: PDFPage] = [:]
        if addsPages {
            for file in used where file.kind != .audio {
                let pages = try pages(for: file, sheet: sheet, count: document.pageCount)
                guard let start = pages.first else { continue }
                let from = spots.first { $0.fileID == file.id }.flatMap { document.page(at: $0.page) }
                for page in pages {
                    if let from { addBackLink(to: page, from: from) }
                    document.insert(page, at: document.pageCount)
                }
                targets[file.id] = start
            }
        }
        let attached = used.filter { targets[$0.id] == nil }, mark = "PTMARK" + EmbeddedFile.newID()
        for (i, spot) in spots.enumerated() {
            guard let page = document.page(at: spot.page) else { continue }
            if let target = targets[spot.fileID] {
                let link = PDFAnnotation(bounds: spot.rect, forType: .link, withProperties: nil)
                link.border = PDFBorder(); link.border?.lineWidth = 0
                link.destination = Self.top(of: target)
                page.addAnnotation(link)
            } else if attached.contains(where: { $0.id == spot.fileID }) {
                let note = PDFAnnotation(bounds: spot.rect, forType: .link, withProperties: nil)
                note.contents = "\(mark)-\(i)-"
                page.addAnnotation(note)
            }
        }
        addOutline(to: document, files: used, targets: targets)
        var attributes = document.documentAttributes ?? [:]
        attributes[PDFDocumentAttribute.titleAttribute] = title
        document.documentAttributes = attributes

        guard var data = document.dataRepresentation() else { throw Failure.internalError }
        Self.tidy(&data)
        for file in used { Self.blank("[PT-\(file.id)]", in: &data) }
        if !attached.isEmpty { data = try attach(attached, mark: mark, to: data) }
        guard let password, !password.isEmpty else { return data }
        guard var locked = PDFDocument(data: data)?.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: password, PDFDocumentWriteOption.ownerPasswordOption: password]) else {
            throw Failure.internalError
        }
        Self.tidy(&locked)
        return locked
    }

    /// PDFKit lists objects it left out as if they were at the start of the file. This marks them as unused.
    static func tidy(_ data: inout Data) {
        guard let end = data.range(of: Data("startxref".utf8), options: .backwards)?.lowerBound else { return }
        var from = data.range(of: Data("\nxref".utf8), options: .backwards)?.upperBound ?? end
        while let hit = data.range(of: Data("\n0000000000 00000 n".utf8), in: from..<end) {
            data.replaceSubrange(hit, with: Data("\n0000000000 65535 f".utf8))
            from = hit.upperBound
        }
    }

    static func top(of page: PDFPage) -> PDFDestination {
        let box = page.bounds(for: .cropBox)
        return PDFDestination(page: page, at: CGPoint(x: box.minX, y: box.maxY))
    }

    /// The pages that show `file`, or none if macOS can't read it; it is attached instead.
    private func pages(for file: EmbeddedFile, sheet: CGSize, count: Int) throws -> [PDFPage] {
        let url = readable(file)
        if file.kind == .pdf {
            guard let source = PDFDocument(url: url), !source.isLocked, source.pageCount > 0 else { throw Failure.unreadable(file.name) }
            let originals = (0..<source.pageCount).compactMap { source.page(at: $0) }
            let copies = originals.compactMap { $0.copy() as? PDFPage }
            guard copies.count == source.pageCount else { throw Failure.unreadable(file.name) }
            // Links inside the PDF have to lead to the copies.
            for (page, copy) in zip(originals, copies) {
                for (old, new) in zip(page.annotations, copy.annotations) {
                    guard let there = old.destination ?? (old.action as? PDFActionGoTo)?.destination, let target = there.page else { continue }
                    let index = source.index(for: target)
                    if copies.indices.contains(index) { new.action = nil; new.destination = PDFDestination(page: copies[index], at: there.point) }
                }
            }
            return copies
        }
        var images: [CGImage] = []
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 {
            // Every page of a scanned TIFF, but only the first frame of an animation.
            let isTIFF = (CGImageSourceGetType(source) as String?) == UTType.tiff.identifier
            for i in 0..<(isTIFF ? CGImageSourceGetCount(source) : 1) {
                let info = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                let turned = (info?[kCGImagePropertyOrientation] as? Int ?? 1) != 1
                let largest = max(info?[kCGImagePropertyPixelWidth] as? Int ?? 0, info?[kCGImagePropertyPixelHeight] as? Int ?? 0)
                let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: largest] as CFDictionary
                if let image = turned ? CGImageSourceCreateThumbnailAtIndex(source, i, options) : CGImageSourceCreateImageAtIndex(source, i, nil) { images.append(image) }
            }
        } else if let image = IconArtwork.preview(url, kind: .image, maxSize: 3000) { images = [image] }
        return images.compactMap { image in
            let out = NSMutableData()
            var box = CGRect(origin: .zero, size: sheet)
            guard let consumer = CGDataConsumer(data: out), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
            context.beginPDFPage(nil)
            let area = box.insetBy(dx: 36, dy: 48)
            let scale = min(area.width / CGFloat(image.width), area.height / CGFloat(image.height), 1)
            let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h))
            context.endPDFPage(); context.closePDF()
            return PDFDocument(data: out as Data)?.page(at: 0)?.copy() as? PDFPage
        }
    }

    // MARK: Links back

    private final class BackTag: PDFAnnotation {
        var turn = 0
        override func draw(with box: PDFDisplayBox, in context: CGContext) {
            let size = turn % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
            context.saveGState()
            context.translateBy(x: bounds.midX, y: bounds.midY)
            context.rotate(by: CGFloat(turn) * .pi / 180)
            context.translateBy(x: -size.width / 2, y: -size.height / 2)
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5), cornerWidth: 7, cornerHeight: 7, transform: nil))
            context.setFillColor(CGColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1)); context.setStrokeColor(CGColor(gray: 0.7, alpha: 1)); context.setLineWidth(0.75)
            context.drawPath(using: .fillStroke)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: BackTag.text, attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: NSColor(srgbRed: 0.0, green: 0.4, blue: 0.85, alpha: 1)]))
            context.textPosition = CGPoint(x: 8, y: 5)
            CTLineDraw(line, context)
            context.restoreGState()
        }
        static let text = "‹ Back to document"
        static let size = CGSize(width: ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium)]).width) + 16, height: 17)
    }

    private func addBackLink(to page: PDFPage, from: PDFPage) {
        let box = page.bounds(for: .cropBox), turn = ((page.rotation % 360) + 360) % 360, gap: CGFloat = 8
        let size = turn % 180 == 0 ? BackTag.size : CGSize(width: BackTag.size.height, height: BackTag.size.width)
        // The corner that is at the top left once the page is turned upright.
        let origin: CGPoint = switch turn {
        case 90: CGPoint(x: box.minX + gap, y: box.minY + gap)
        case 180: CGPoint(x: box.maxX - gap - size.width, y: box.minY + gap)
        case 270: CGPoint(x: box.maxX - gap - size.width, y: box.maxY - gap - size.height)
        default: CGPoint(x: box.minX + gap, y: box.maxY - gap - size.height)
        }
        let tag = BackTag(bounds: CGRect(origin: origin, size: size), forType: .stamp, withProperties: nil)
        tag.turn = turn
        page.addAnnotation(tag)
        let link = PDFAnnotation(bounds: tag.bounds, forType: .link, withProperties: nil)
        link.border = PDFBorder(); link.border?.lineWidth = 0
        link.destination = Self.top(of: from)
        page.addAnnotation(link)
    }

    private func addOutline(to document: PDFDocument, files: [EmbeddedFile], targets: [String: PDFPage]) {
        guard !files.isEmpty else { return }
        let root = document.outlineRoot ?? PDFOutline(), group = PDFOutline()
        group.label = "Embedded files"
        for file in files {
            guard let spot = spots.first(where: { $0.fileID == file.id }), let page = document.page(at: spot.page) else { continue }
            let item = PDFOutline()
            item.label = file.label
            item.destination = targets[file.id].map(Self.top) ?? PDFDestination(page: page, at: CGPoint(x: spot.rect.minX, y: spot.rect.maxY + 20))
            if group.destination == nil { group.destination = item.destination }
            group.insertChild(item, at: group.numberOfChildren)
        }
        root.insertChild(group, at: root.numberOfChildren)
        group.isOpen = true
        document.outlineRoot = root
    }

    // MARK: Attachments

    /// The private tag Pages Tools keeps in an icon's description has no use in an exported file.
    private static func blank(_ token: String, in data: inout Data) {
        let plain = Data(token.utf8), wide = Data(token.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] })
        for (find, fill) in [(plain, Data(repeating: 0x20, count: plain.count)), (wide, Data((0..<token.utf16.count).flatMap { _ in [UInt8(0), 0x20] }))] {
            var from = data.startIndex
            while let hit = data.range(of: find, in: from..<data.endIndex) { data.replaceSubrange(hit, with: fill); from = hit.upperBound }
        }
    }

    static func hex(_ text: String) -> String { "<FEFF" + text.utf16.map { String(format: "%04X", $0) }.joined() + ">" }

    /// PDFKit can't write attachments, so they are appended as an update: the marker notes placed
    /// earlier are replaced by file attachment annotations that share one copy of each file.
    private func attach(_ attached: [EmbeddedFile], mark: String, to input: Data) throws -> Data {
        var data = input
        func text(_ range: Range<Int>) -> String { String(data: data[range], encoding: .isoLatin1) ?? "" }
        guard let marker = data.range(of: Data("startxref".utf8), options: .backwards),
              let table = Int(text(marker.upperBound..<data.count).split(whereSeparator: \.isWhitespace).first ?? ""),
              let trailerAt = data.range(of: Data("trailer".utf8), options: .backwards, in: table..<marker.lowerBound) else { throw Failure.internalError }
        let trailer = text(trailerAt.upperBound..<marker.lowerBound)
        func number(_ key: String) -> Int? {
            trailer.range(of: "/\(key) ").flatMap { Int(trailer[$0.upperBound...].prefix { $0.isNumber }) }
        }
        let rows = text(table..<min(table + 64, trailerAt.lowerBound)).split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        guard let size = number("Size"), let root = number("Root"), rows.count == 3, rows[1].hasPrefix("0 "),
              let catalogAt = Int(text(table + rows[0].count + rows[1].count + 2 + 20 * root..<table + rows[0].count + rows[1].count + 12 + 20 * root)),
              let catalogEnd = data.range(of: Data("endobj".utf8), in: catalogAt..<data.count) else { throw Failure.internalError }

        var offsets: [(Int, Int)] = [], next = size
        func add(_ number: Int, _ parts: Data...) {
            data.append(10)
            offsets.append((number, data.count))
            data.append(Data("\(number) 0 obj\n".utf8))
            for part in parts { data.append(part) }
            data.append(Data("\nendobj\n".utf8))
        }
        var specs: [String: Int] = [:]
        for file in attached {
            guard let body = try? Data(contentsOf: original(file), options: .mappedIfSafe) else { throw Failure.unreadable(file.name) }
            let mime = (UTType(filenameExtension: (file.name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream").replacingOccurrences(of: "/", with: "#2F").replacingOccurrences(of: "+", with: "#2B")
            add(next, Data("<< /Type /EmbeddedFile /Subtype /\(mime) /Length \(body.count) /Params << /Size \(body.count) >> >>\nstream\n".utf8), body, Data("\nendstream".utf8))
            let ascii = String(file.name.plainASCII.map { "()\\/".contains($0) ? "_" : $0 })
            add(next + 1, Data("<< /Type /Filespec /F (\(ascii)) /UF \(Self.hex(file.name)) /Desc \(Self.hex(file.label)) /EF << /F \(next) 0 R /UF \(next) 0 R >> >>".utf8))
            specs[file.id] = next + 1
            next += 2
        }
        for (i, spot) in spots.enumerated() {
            guard let spec = specs[spot.fileID], let file = attached.first(where: { $0.id == spot.fileID }) else { continue }
            // PDFKit can write an annotation twice, so every copy of the marker is replaced.
            var annotations: [Int] = [], from = 0
            while let hit = input.range(of: Data("\(mark)-\(i)-".utf8), in: from..<input.count) {
                guard let start = input.range(of: Data(" 0 obj".utf8), options: .backwards, in: 0..<hit.lowerBound),
                      let number = Int(text(max(0, start.lowerBound - 10)..<start.lowerBound).split(whereSeparator: { !$0.isNumber }).last ?? "") else { throw Failure.internalError }
                annotations.append(number)
                from = hit.upperBound
            }
            guard !annotations.isEmpty else { throw Failure.internalError }
            let r = spot.rect
            // An empty appearance: the icon is already on the page, and this only makes it open.
            add(next, Data("<< /Type /XObject /Subtype /Form /BBox [0 0 \(r.width) \(r.height)] /Length 0 >>\nstream\n\nendstream".utf8))
            for annotation in annotations { add(annotation, Data("<< /Type /Annot /Subtype /FileAttachment /Rect [\(r.minX) \(r.minY) \(r.maxX) \(r.maxY)] /F 4 /NM (pages-tools-\(i)) /Contents \(Self.hex(file.name)) /FS \(spec) 0 R /AP << /N \(next) 0 R >> >>".utf8)) }
            next += 1
        }
        var catalog = text(catalogAt..<catalogEnd.lowerBound)
        guard let open = catalog.range(of: "obj"), let close = catalog.range(of: ">>", options: .backwards) else { throw Failure.internalError }
        let names = attached.enumerated().map { "(\(String(format: "%05d", $0.offset))) \(specs[$0.element.id]!) 0 R" }.joined(separator: " ")
        catalog.insert(contentsOf: " /Names << /EmbeddedFiles << /Names [\(names)] >> >> ", at: close.lowerBound)
        add(root, String(catalog[open.upperBound...]).data(using: .isoLatin1)!)

        let start = data.count
        var tail = "xref\n"
        for (number, offset) in offsets.sorted(by: { $0.0 < $1.0 }) { tail += "\(number) 1\n\(String(format: "%010d", offset)) 00000 n \n" }
        var end = trailer.replacingOccurrences(of: "/Size \(size)", with: "/Size \(next)")
        guard let close = end.range(of: ">>", options: .backwards) else { throw Failure.internalError }
        end.insert(contentsOf: " /Prev \(table) ", at: close.lowerBound)
        data.append((tail + "trailer" + end + "startxref\n\(start)\n%%EOF\n").data(using: .isoLatin1)!)
        return data
    }
}
