import AppKit

/// Turns the Word file that Pages makes into one whose icons are embedded objects.
struct WordExport {
    var files: [EmbeddedFile]
    var original: (EmbeddedFile) -> URL
    var password: String?

    private static let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    func data(from main: Data) throws -> Data {
        var archive = try ZipArchive(main)
        let path = "word/document.xml", relations = "word/_rels/document.xml.rels", types = "[Content_Types].xml"
        guard let body = archive[path], let links = archive[relations], let kinds = archive[types] else { throw ZipArchive.Failure.damaged(path) }
        let document = try XMLDocument(data: body, options: [.nodePreserveAll])
        let rels = try XMLDocument(data: links), content = try XMLDocument(data: kinds)
        guard let root = document.rootElement() else { throw ZipArchive.Failure.damaged(path) }
        for (prefix, uri) in [("v", "urn:schemas-microsoft-com:vml"), ("o", "urn:schemas-microsoft-com:office:office"), ("w10", "urn:schemas-microsoft-com:office:word"), ("r", Self.r)]
        where root.namespace(forPrefix: prefix) == nil {
            root.addNamespace(XMLNode.namespace(withName: prefix, stringValue: uri) as! XMLNode)
        }

        var parts: [String: String] = [:], shapes = 1025, bookmarked = Set<String>()
        for drawing in try document.nodes(forXPath: "//*[local-name()='drawing']").compactMap({ $0 as? XMLElement }) {
            guard let text = try drawing.nodes(forXPath: ".//*[local-name()='docPr']/@descr").first?.stringValue,
                  let file = files.first(where: { text.contains($0.token) }), let run = drawing.parent as? XMLElement,
                  let extent = try drawing.nodes(forXPath: ".//*[local-name()='extent']").first as? XMLElement,
                  let picture = try drawing.nodes(forXPath: ".//*[local-name()='blip']/@*[local-name()='embed']").first?.stringValue else { continue }
            if parts[file.id] == nil {
                guard let bytes = try? Data(contentsOf: original(file)) else { throw PDFExport.Failure.unreadable(file.name) }
                let number = parts.count + 1, id = "rIdPagesTools\(number)"
                archive["word/embeddings/oleObject\(number).bin"] = Self.package(name: file.name, bytes)
                let relation = XMLElement(name: "Relationship")
                relation.setAttributesWith(["Id": id, "Type": Self.r + "/oleObject", "Target": "embeddings/oleObject\(number).bin"])
                rels.rootElement()?.addChild(relation)
                parts[file.id] = id
            }
            func points(_ name: String) -> Double { (Double(extent.attribute(forName: name)?.stringValue ?? "") ?? 0) / 12_700 }
            let width = points("cx"), height = points("cy")
            var style = "width:\(width)pt;height:\(height)pt", wrap = ""
            if let anchor = try drawing.nodes(forXPath: "./*[local-name()='anchor']").first as? XMLElement {
                func offset(_ axis: String) throws -> Double {
                    (Double(try anchor.nodes(forXPath: "./*[local-name()='position\(axis)']/*[local-name()='posOffset']").first?.stringValue ?? "") ?? 0) / 12_700
                }
                func origin(_ axis: String) throws -> String { try anchor.nodes(forXPath: "./*[local-name()='position\(axis)']/@relativeFrom").first?.stringValue ?? "page" }
                style = "position:absolute;margin-left:\(try offset("H"))pt;margin-top:\(try offset("V"))pt;\(style);z-index:\(anchor.attribute(forName: "relativeHeight")?.stringValue ?? "251659264");mso-position-horizontal-relative:\(Self.relative(try origin("H")));mso-position-vertical-relative:\(Self.relative(try origin("V")))"
                wrap = try anchor.nodes(forXPath: "./*[local-name()='wrapNone']").isEmpty ? #"<w10:wrap type="square"/>"# : ""
            }
            let shape = "_x0000_i\(shapes)"
            let object = try XMLDocument(xmlString: """
                <x xmlns:w="\(Self.w)" xmlns:r="\(Self.r)" xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:w10="urn:schemas-microsoft-com:office:word"><w:object w:dxaOrig="\(Int(width * 20))" w:dyaOrig="\(Int(height * 20))"><v:shapetype id="_x0000_t75" coordsize="21600,21600" o:spt="75" o:preferrelative="t" path="m@4@5l@4@11@9@11@9@5xe" filled="f" stroked="f"><v:stroke joinstyle="miter"/><v:formulas><v:f eqn="if lineDrawn pixelLineWidth 0"/><v:f eqn="sum @0 1 0"/><v:f eqn="sum 0 0 @1"/><v:f eqn="prod @2 1 2"/><v:f eqn="prod @3 21600 pixelWidth"/><v:f eqn="prod @3 21600 pixelHeight"/><v:f eqn="sum @0 0 1"/><v:f eqn="prod @6 1 2"/><v:f eqn="prod @7 21600 pixelWidth"/><v:f eqn="sum @8 21600 0"/><v:f eqn="prod @7 21600 pixelHeight"/><v:f eqn="sum @10 21600 0"/></v:formulas><v:path o:extrusionok="f" gradientshapeok="t" o:connecttype="rect"/><o:lock v:ext="edit" aspectratio="t"/></v:shapetype><v:shape id="\(shape)" type="#_x0000_t75" alt="\(Self.escape(file.label))" style="\(style)" o:ole=""><v:imagedata r:id="\(picture)" o:title="\(Self.escape(file.label))"/>\(wrap)</v:shape><o:OLEObject Type="Embed" ProgID="Package" ShapeID="\(shape)" DrawAspect="Icon" ObjectID="_\(1_700_000_000 + shapes)" r:id="\(parts[file.id]!)"/></w:object></x>
                """).rootElement()!.child(at: 0)!
            object.detach()
            run.replaceChild(at: drawing.index, with: object)
            shapes += 1
            if bookmarked.insert(file.id).inserted, let paragraph = run.parent as? XMLElement {
                let number = String(90_000 + shapes)
                paragraph.insertChild(try Self.element("<w:bookmarkEnd w:id=\"\(number)\"/>"), at: run.index + 1)
                paragraph.insertChild(try Self.element("<w:bookmarkStart w:id=\"\(number)\" w:name=\"PagesTools_\(file.id)\"/>"), at: run.index)
            }
        }

        // Contents entries become links to their icons.
        for paragraph in try document.nodes(forXPath: "//*[local-name()='p']").compactMap({ $0 as? XMLElement }) {
            let texts = try paragraph.nodes(forXPath: "./*[local-name()='r']/*[local-name()='t']")
            let entry = ContentsText.entry(in: texts.compactMap(\.stringValue).joined())
            for text in texts { if let value = text.stringValue, value.unicodeScalars.contains(ContentsText.mark) { text.stringValue = ContentsText.strip(value) } }
            guard case .file(let id) = entry, bookmarked.contains(id) else { continue }
            let runs = paragraph.children?.filter { $0.localName == "r" } ?? []
            guard let first = runs.first else { continue }
            let link = try Self.element("<w:hyperlink w:anchor=\"PagesTools_\(id)\" w:history=\"1\"/>"), at = first.index
            for run in runs { run.detach(); link.addChild(run) }
            paragraph.insertChild(link, at: at)
        }

        if !parts.isEmpty, try content.nodes(forXPath: "//*[local-name()='Default'][@Extension='bin']").isEmpty {
            let kind = XMLElement(name: "Default")
            kind.setAttributesWith(["Extension": "bin", "ContentType": "application/vnd.openxmlformats-officedocument.oleObject"])
            content.rootElement()?.insertChild(kind, at: 0)
        }
        var texts = [path: document]
        for name in archive.names where name != path && name.hasPrefix("word/") && name.hasSuffix(".xml") && archive[name]!.range(of: Data("<w:rFonts".utf8)) != nil {
            texts[name] = try XMLDocument(data: archive[name]!, options: [.nodePreserveAll])
        }
        try Self.nameFamilies(in: Array(texts.values))
        for (name, text) in texts { archive[name] = text.xmlData }
        archive[relations] = rels.xmlData; archive[types] = content.xmlData
        let out = try archive.data(compress: true)
        guard let password, !password.isEmpty else { return out }
        return OfficeLock.protect(out, password: password)
    }

    /// Pages names some bold and italic fonts by their face, such as "Cambria Bold". Word only knows
    /// "Cambria" with bold turned on, and shows plain text for the other.
    private static func nameFamilies(in documents: [XMLDocument]) throws {
        let fonts = try documents.flatMap { try $0.nodes(forXPath: "//*[local-name()='rPr']/*[local-name()='rFonts']") }.compactMap { $0 as? XMLElement }
        func name(_ font: XMLElement) -> String { font.attributes?.first { $0.localName == "ascii" }?.stringValue ?? "" }
        var faces: [String: (family: String, traits: NSFontTraitMask)] = [:]
        for name in Set(fonts.map(name)) { faces[name] = face(name) }
        let families = Set(faces.values.map(\.family))
        for font in fonts {
            let name = name(font)
            // Plain text in one of these families may sit in a style that has just been turned bold.
            guard let face = faces[name] ?? (families.contains(name) ? (name, []) : nil), let parent = font.parent as? XMLElement else { continue }
            for attribute in font.attributes ?? [] where attribute.stringValue == name { attribute.stringValue = face.family }
            var at = font.index + 1
            for (tag, trait) in [("b", NSFontTraitMask.boldFontMask), ("i", .italicFontMask)] {
                let isOn = face.traits.contains(trait)
                if let old = parent.children?.last(where: { $0.localName == tag || $0.localName == tag + "Cs" }) {
                    if !isOn { at = old.index + 1; continue }
                    for child in parent.children ?? [] where child.localName == tag || child.localName == tag + "Cs" { child.detach() }
                }
                for tag in [tag, tag + "Cs"] { parent.insertChild(try element("<w:\(tag) w:val=\"\(isOn ? 1 : 0)\"/>"), at: at); at += 1 }
            }
        }
    }
    /// The family of a font that is its family's ordinary bold, italic or bold italic.
    private static func face(_ name: String) -> (family: String, traits: NSFontTraitMask)? {
        let manager = NSFontManager.shared
        guard let font = NSFont(name: name, size: 12), let family = font.familyName, family != name else { return nil }
        let traits = manager.traits(of: font).intersection([.boldFontMask, .italicFontMask])
        guard !traits.isEmpty, manager.font(withFamily: family, traits: traits, weight: 5, size: 12)?.fontName == font.fontName else { return nil }
        return (family, traits)
    }

    private static func relative(_ from: String) -> String { ["page": "page", "margin": "margin", "paragraph": "text", "column": "text", "line": "line", "character": "char"][from] ?? "page" }
    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    private static func element(_ xml: String) throws -> XMLElement {
        let node = try XMLDocument(xmlString: "<x xmlns:w=\"\(w)\">\(xml)</x>").rootElement()!.child(at: 0) as! XMLElement
        node.detach()
        return node
    }

    /// A Windows "Package" object: double-clicking it opens the file in whatever app handles its type.
    static func package(name: String, _ bytes: Data) -> Data {
        let name = name.precomposedStringWithCanonicalMapping, ascii = name.plainASCII
        func ansi(_ s: String) -> Data { Data(s.utf8) + Data([0]) }
        func wide(_ s: String) -> Data { var d = Data(); d.put32(s.utf16.count); d.append(s.data(using: .utf16LittleEndian)!); return d }
        var body = Data()
        body.put16(2); body.append(ansi(ascii)); body.append(ansi(ascii)); body.put16(0); body.put16(3)
        body.put32(ascii.utf8.count + 1); body.append(ansi(ascii))
        body.put32(bytes.count); body.append(bytes)
        // Newer versions of Windows read the full Unicode name from here.
        body.append(wide(name)); body.append(wide(name)); body.append(wide(name))
        var native = Data(); native.put32(body.count); native.append(body)
        let classID = Data([0x0c, 0, 3, 0, 0, 0, 0, 0, 0xc0, 0, 0, 0, 0, 0, 0, 0x46])
        var object = Data([1, 0, 0xfe, 0xff, 3, 0x0a, 0, 0, 0xff, 0xff, 0xff, 0xff]); object.append(classID)
        object.put32(12); object.append(ansi("OLE Package")); object.put32(0); object.put32(8); object.append(ansi("Package"))
        object.put32(0x71b2_39f4); object.put32(0); object.put32(0); object.put32(0)
        return CompoundFile.data(root: [.stream("\u{1}Ole10Native", native), .stream("\u{1}CompObj", object)], classID: classID)
    }
}
