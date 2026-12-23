import PDFKit

/// Matches what Pages reports to where it is on the exported page.
enum PageMap {
    /// The page's characters by UTF-16 position, and the boxes of those that can be seen.
    static func characters(on page: PDFPage) -> (characters: [(Int, Unicode.Scalar)], bounds: [Int: CGRect]) {
        // Selections are used because characterBounds(at:) counts glyphs, and drifts at line breaks and ligatures.
        var characters: [(Int, Unicode.Scalar)] = [], bounds: [Int: CGRect] = [:], at = 0
        for scalar in (page.string ?? "").unicodeScalars {
            characters.append((at, scalar))
            // Pictures and filled shapes are extracted as U+FFFC.
            if scalar != "\u{fffc}", !CharacterSet.whitespacesAndNewlines.contains(scalar), let box = page.selection(for: NSRange(location: at, length: scalar.utf16.count))?.bounds(for: page), box.width > 0, box.height > 0 { bounds[at] = box }
            at += scalar.utf16.count
        }
        return (characters, bounds)
    }

    struct Figure { let page: Int; let rect: CGRect; let alt: String }

    // MARK: Images

    /// Every image on every page, in reading order, found through the PDF's accessibility tags.
    static func figures(in document: PDFDocument) -> [Figure] {
        guard let pdf = document.documentRef, let catalog = pdf.catalog else { return [] }
        var root: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "StructTreeRoot", &root), let root else { return [] }
        var pages: [CGPDFDictionaryRef: Int] = [:]
        for i in 0..<pdf.numberOfPages { if let d = pdf.page(at: i + 1)?.dictionary { pages[d] = i } }
        var found: [(page: Int, mark: Int, alt: String)] = []

        func marks(_ object: CGPDFObjectRef, page: Int?, into out: inout [(Int, Int)]) {
            var number: CGPDFInteger = 0, dictionary: CGPDFDictionaryRef?, array: CGPDFArrayRef?
            if CGPDFObjectGetValue(object, .integer, &number) { if let page { out.append((page, number)) } }
            else if CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary {
                var own: CGPDFDictionaryRef?
                let page = CGPDFDictionaryGetDictionary(dictionary, "Pg", &own) ? own.flatMap { pages[$0] } ?? page : page
                if CGPDFDictionaryGetInteger(dictionary, "MCID", &number), let page { out.append((page, number)) }
            } else if CGPDFObjectGetValue(object, .array, &array), let array {
                for i in 0..<CGPDFArrayGetCount(array) {
                    var child: CGPDFObjectRef?
                    if CGPDFArrayGetObject(array, i, &child), let child { marks(child, page: page, into: &out) }
                }
            }
        }
        func walk(_ element: CGPDFDictionaryRef, page: Int?, depth: Int) {
            guard depth < 64 else { return }
            var own: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?, kids: CGPDFObjectRef?
            let page = CGPDFDictionaryGetDictionary(element, "Pg", &own) ? own.flatMap { pages[$0] } ?? page : page
            guard CGPDFDictionaryGetObject(element, "K", &kids), let kids else { return }
            if CGPDFDictionaryGetName(element, "S", &name), let name, String(cString: name) == "Figure" {
                var text: CGPDFStringRef?, all: [(Int, Int)] = []
                let alt = CGPDFDictionaryGetString(element, "Alt", &text) ? text.flatMap { CGPDFStringCopyTextString($0) as String? } ?? "" : ""
                marks(kids, page: page, into: &all)
                found += all.map { ($0.0, $0.1, alt) }
                return
            }
            var child: CGPDFDictionaryRef?, array: CGPDFArrayRef?
            if CGPDFObjectGetValue(kids, .dictionary, &child), let child { walk(child, page: page, depth: depth + 1) }
            else if CGPDFObjectGetValue(kids, .array, &array), let array {
                for i in 0..<CGPDFArrayGetCount(array) where CGPDFArrayGetDictionary(array, i, &child) { if let child { walk(child, page: page, depth: depth + 1) } }
            }
        }
        walk(root, page: nil, depth: 0)

        var out: [Figure] = [], cache: [Int: [Int: CGRect]] = [:]
        for item in found {
            if cache[item.page] == nil { cache[item.page] = pdf.page(at: item.page + 1).map(Scanner.images) ?? [:] }
            if let rect = cache[item.page]?[item.mark] { out.append(Figure(page: item.page, rect: rect, alt: item.alt)) }
        }
        return out
    }

    /// Follows a page's drawing commands to learn where each marked image lands.
    private final class Scanner {
        struct State { var matrix = CGAffineTransform.identity; var clip = CGRect.infinite }
        var state = State(), stack: [State] = [], marks: [Int?] = [], path = CGRect.null, clipping = false
        var images: [Int: CGRect] = [:]

        static func images(on page: CGPDFPage) -> [Int: CGRect] {
            guard let table = CGPDFOperatorTableCreate() else { return [:] }
            func me(_ info: UnsafeMutableRawPointer?) -> Scanner { Unmanaged<Scanner>.fromOpaque(info!).takeUnretainedValue() }
            CGPDFOperatorTableSetCallback(table, "q") { _, i in let m = me(i); m.stack.append(m.state) }
            CGPDFOperatorTableSetCallback(table, "Q") { _, i in let m = me(i); if let last = m.stack.popLast() { m.state = last } }
            CGPDFOperatorTableSetCallback(table, "cm") { s, i in
                var v = [CGPDFReal](repeating: 0, count: 6)
                for k in (0..<6).reversed() { CGPDFScannerPopNumber(s, &v[k]) }
                let m = me(i)
                m.state.matrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(m.state.matrix)
            }
            CGPDFOperatorTableSetCallback(table, "re") { s, i in
                var x: CGPDFReal = 0, y: CGPDFReal = 0, w: CGPDFReal = 0, h: CGPDFReal = 0
                CGPDFScannerPopNumber(s, &h); CGPDFScannerPopNumber(s, &w); CGPDFScannerPopNumber(s, &y); CGPDFScannerPopNumber(s, &x)
                let m = me(i)
                m.path = m.path.union(CGRect(x: x, y: y, width: w, height: h).standardized.applying(m.state.matrix))
            }
            for op in ["W", "W*"] { CGPDFOperatorTableSetCallback(table, op) { _, i in me(i).clipping = true } }
            for op in ["n", "f", "F", "f*", "S", "s", "B", "B*", "b", "b*"] {
                CGPDFOperatorTableSetCallback(table, op) { _, i in
                    let m = me(i)
                    if m.clipping, !m.path.isNull { m.state.clip = m.state.clip.intersection(m.path) }
                    m.path = .null; m.clipping = false
                }
            }
            for op in ["BDC", "BMC"] {
                CGPDFOperatorTableSetCallback(table, op) { s, i in
                    var object: CGPDFObjectRef?, dictionary: CGPDFDictionaryRef?, mark: CGPDFInteger = 0
                    let known = CGPDFScannerPopObject(s, &object) && object.map { CGPDFObjectGetValue($0, .dictionary, &dictionary) } == true
                        && dictionary.map { CGPDFDictionaryGetInteger($0, "MCID", &mark) } == true
                    me(i).marks.append(known ? mark : nil)
                }
            }
            CGPDFOperatorTableSetCallback(table, "EMC") { _, i in _ = me(i).marks.popLast() }
            CGPDFOperatorTableSetCallback(table, "Do") { s, i in
                var name: UnsafePointer<CChar>?
                let m = me(i)
                guard CGPDFScannerPopName(s, &name), let name, let mark = m.marks.last(where: { $0 != nil }) ?? nil,
                      let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(s), "XObject", name) else { return }
                var stream: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let info = CGPDFStreamGetDictionary(stream) else { return }
                var box = CGRect(x: 0, y: 0, width: 1, height: 1), kind: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(info, "Subtype", &kind), let kind, String(cString: kind) == "Form" {
                    // Vector images are drawn as forms, sized by their own box.
                    var array: CGPDFArrayRef?, v = [CGPDFReal](repeating: 0, count: 6)
                    guard CGPDFDictionaryGetArray(info, "BBox", &array), let array else { return }
                    for k in 0..<4 { CGPDFArrayGetNumber(array, k, &v[k]) }
                    box = CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1]).standardized
                    var matrix: CGPDFArrayRef?
                    if CGPDFDictionaryGetArray(info, "Matrix", &matrix), let matrix {
                        for k in 0..<6 { CGPDFArrayGetNumber(matrix, k, &v[k]) }
                        box = box.applying(CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]))
                    }
                }
                let rect = box.applying(m.state.matrix).intersection(m.state.clip)
                if !rect.isNull { m.images[mark] = m.images[mark].map { $0.union(rect) } ?? rect }
            }
            let scanner = Scanner()
            let stream = CGPDFContentStreamCreateWithPage(page)
            let reader = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(scanner).toOpaque())
            CGPDFScannerScan(reader)
            CGPDFScannerRelease(reader); CGPDFContentStreamRelease(stream); CGPDFOperatorTableRelease(table)
            return scanner.images
        }
    }

    // MARK: Text

    /// For each scalar of `text`, its character index in the page's extracted text, or nil if it isn't there.
    /// Extraction loses some ligatures and mixes in headers, so the two are aligned instead of searched.
    static func align(_ text: [Unicode.Scalar], with characters: [(Int, Unicode.Scalar)]) -> [Int?] {
        func expand(_ s: Unicode.Scalar) -> [UInt32] {
            guard s != "\u{fffc}", !CharacterSet.whitespacesAndNewlines.contains(s), !CharacterSet.controlCharacters.contains(s) else { return [] }
            return s.isASCII ? [s.value] : String(s).decomposedStringWithCompatibilityMapping.unicodeScalars.map(\.value)
        }
        var a: [UInt32] = [], from: [Int] = [], b: [UInt32] = [], to: [Int] = []
        for (i, s) in text.enumerated() { for v in expand(s) { a.append(v); from.append(i) } }
        for (i, s) in characters { for v in expand(s) { b.append(v); to.append(i) } }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }
        var out = [Int?](repeating: nil, count: text.count), i = 0, j = 0
        while i < a.count, j < b.count {
            if removed.contains(i) { i += 1 } else if inserted.contains(j) { j += 1 } else {
                if out[from[i]] == nil { out[from[i]] = to[j] }
                i += 1; j += 1
            }
        }
        return out
    }
}
