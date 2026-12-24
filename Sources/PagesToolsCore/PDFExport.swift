import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Turns the PDF that Pages makes into one that carries the embedded files.
struct PDFExport {
    /// Something clickable: an icon, or a line in the contents list.
    struct Spot { let page: Int; let rect: CGRect; let fileID: String }

    var files: [EmbeddedFile]
    var spots: [Spot]
    var original: (EmbeddedFile) -> URL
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
        guard let document = PDFDocument(data: main), document.pageCount > 0 else { throw Failure.internalError }
        let used = files.filter { f in spots.contains { $0.fileID == f.id } }, mark = "PTMARK" + EmbeddedFile.newID()
        for (i, spot) in spots.enumerated() {
            guard let page = document.page(at: spot.page), used.contains(where: { $0.id == spot.fileID }) else { continue }
            let note = PDFAnnotation(bounds: spot.rect, forType: .link, withProperties: nil)
            note.contents = "\(mark)-\(i)-"
            page.addAnnotation(note)
        }
        // PDFKit only writes a changed outline when the pages have changed too.
        document.insert(PDFPage(), at: document.pageCount)
        document.removePage(at: document.pageCount - 1)
        addOutline(to: document, files: used)
        var attributes = document.documentAttributes ?? [:]
        attributes[PDFDocumentAttribute.titleAttribute] = title
        document.documentAttributes = attributes

        guard var data = document.dataRepresentation() else { throw Failure.internalError }
        Self.tidy(&data)
        for file in used { Self.blank("[PT-\(file.id)]", in: &data) }
        if !used.isEmpty { data = try attach(used, mark: mark, to: data) }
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

    private func addOutline(to document: PDFDocument, files: [EmbeddedFile]) {
        guard !files.isEmpty else { return }
        let root = document.outlineRoot ?? PDFOutline(), group = PDFOutline()
        group.label = "Embedded files"
        for file in files {
            guard let spot = spots.first(where: { $0.fileID == file.id }), let page = document.page(at: spot.page) else { continue }
            let item = PDFOutline()
            item.label = file.label
            item.destination = PDFDestination(page: page, at: CGPoint(x: spot.rect.minX, y: spot.rect.maxY + 20))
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
