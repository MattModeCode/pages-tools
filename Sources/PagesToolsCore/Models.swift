import AVFoundation
import PDFKit
import UniformTypeIdentifiers

public struct EmbeddedFile: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable { case pdf, image, audio }
    public var id: String
    /// The original filename, which recipients see.
    public var name: String
    /// The text under the icon.
    public var label: String
    public var kind: Kind
    public var size: Int
    public var duration: Double?
    public var showsThumbnail: Bool
    /// A locked PDF also keeps an unlocked copy, so its pages can be added to an exported PDF.
    public var hasUnlockedCopy = false

    public var token: String { "[PT-\(id)]" }
    public var description: String { "\(label) \(token)" }
    public var fileExtension: String { (name as NSString).pathExtension.uppercased() }

    static let extraAudio: Set = ["wma", "opus", "ogg", "oga", "mka", "ape", "wv", "ra", "spx", "tta", "dsf", "dff", "aiff", "aif", "caf", "qta", "m4a", "amr", "3ga", "gsm", "mid", "midi", "weba", "flac"]
    static let extraImage: Set = ["svg", "webp", "avif", "jxl", "psd", "eps", "ai", "tga", "wmf", "emf", "xcf", "pcx", "ppm", "pgm", "heic", "dng", "raw"]

    /// nil for files that are none of PDF, image or audio.
    public static func kind(of url: URL) -> Kind? {
        let ext = url.pathExtension.lowercased(), type = UTType(filenameExtension: ext)
        if type?.conforms(to: .pdf) == true { return .pdf }
        if type?.conforms(to: .audio) == true || extraAudio.contains(ext) { return .audio }
        if type?.conforms(to: .image) == true || extraImage.contains(ext) { return .image }
        return nil
    }

    public static let types: [UTType] = [.pdf, .image, .audio] + (extraAudio.union(extraImage)).compactMap { UTType(filenameExtension: $0) }

    static func newID() -> String { Crypto.random(4).map { String(format: "%02x", $0) }.joined() }
}

/// How one page of a PDF is placed on a document page. Lengths are in points, measured from the top left.
public struct PagePlacement: Codable, Equatable {
    public enum Mode: String, Codable, CaseIterable, Identifiable { case fit, fill, manual; public var id: String { rawValue } }
    public struct Edges: Codable, Equatable {
        public var top = 0.0, left = 0.0, bottom = 0.0, right = 0.0
        public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) { self.top = top; self.left = left; self.bottom = bottom; self.right = right }
        public static let zero = Edges()
    }
    public var mode = Mode.fit
    /// Used by Manual: the space between the document page's edges and the PDF page.
    public var margins = Edges.zero
    /// How much is trimmed from each edge of the PDF page, in its own points.
    public var crop = Edges.zero
    /// Lets the document's header and footer show through behind the PDF page.
    public var showsHeaderAndFooter = false
    public init() {}

    /// The part of the source that stays visible, from its top left.
    public func source(_ size: CGSize) -> CGRect {
        let left = min(max(0, crop.left), size.width - 1), top = min(max(0, crop.top), size.height - 1)
        return CGRect(x: left, y: top, width: max(1, size.width - left - max(0, crop.right)), height: max(1, size.height - top - max(0, crop.bottom)))
    }

    /// Where the visible part lands on a page of `page` size. Fill reaches past the edges, where it is clipped.
    public func destination(source size: CGSize, page: CGSize) -> CGRect {
        let visible = source(size).size
        if mode == .manual {
            // Margins set the box; the PDF page keeps its proportions inside it.
            let box = CGRect(x: margins.left, y: margins.top, width: max(8, page.width - margins.left - margins.right), height: max(8, page.height - margins.top - margins.bottom))
            let scale = min(box.width / visible.width, box.height / visible.height)
            let w = visible.width * scale, h = visible.height * scale
            return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
        }
        let x = page.width / visible.width, y = page.height / visible.height
        let scale = mode == .fit ? min(x, y) : max(x, y)
        let w = visible.width * scale, h = visible.height * scale
        return CGRect(x: (page.width - w) / 2, y: (page.height - h) / 2, width: w, height: h)
    }

    /// Switches to Manual with margins that reproduce `rect`.
    public mutating func place(at rect: CGRect, page: CGSize) {
        mode = .manual
        margins = Edges(top: rect.minY, left: rect.minX, bottom: page.height - rect.maxY, right: page.width - rect.maxX)
    }
}

public struct ImportedPage: Codable, Identifiable, Equatable {
    public var id: String
    /// The stored PDF this page comes from.
    public var source: String
    public var sourceName: String
    public var index: Int
    public var placement: PagePlacement
    public var token: String { "[PP-\(id)]" }
    public var description: String { "\(sourceName), page \(index + 1) \(token)" }
}

/// The list of embedded files that Pages Tools keeps in the document's text.
public struct ContentsList: Codable, Equatable {
    public var heading: String
    public var showsPageNumbers: Bool
    public var fileIDs: [String]
    /// The type and line length chosen when the list was added.
    var font = "HelveticaNeue"
    var size = 11.0
    var width = 468.0
    /// How much wider Pages sets the type than this Mac measures it, once that has been seen. It differs when a font is missing.
    var scale: Double?
    public init(heading: String = "Embedded files", showsPageNumbers: Bool = true, fileIDs: [String]) {
        self.heading = heading; self.showsPageNumbers = showsPageNumbers; self.fileIDs = fileIDs
    }
}

/// Everything a project knows that isn't in the Pages document itself.
public struct ProjectState: Codable, Equatable {
    public var files: [EmbeddedFile] = []
    public var pages: [ImportedPage] = []
    public var contents: ContentsList?
    /// What the document was called when it was opened, for projects that haven't been saved yet.
    public var title: String?
    public init() {}
}

/// Draws imported PDF pages onto document-sized pages.
public enum PageRenderer {
    /// A one-page PDF, still vector, the size of the document page.
    public static func render(_ page: PDFPage, _ placement: PagePlacement, on size: CGSize) -> Data? {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        draw(page, placement, on: size, in: context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    public static func size(_ page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox).size
        return page.rotation % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
    }

    /// Draws with the origin at the bottom left, as PDF does.
    public static func draw(_ page: PDFPage, _ placement: PagePlacement, on size: CGSize, in context: CGContext) {
        if !placement.showsHeaderAndFooter {
            context.setFillColor(.white)
            context.fill(CGRect(origin: .zero, size: size))
        }
        let full = Self.size(page), visible = placement.source(full), target = placement.destination(source: full, page: size)
        let scale = target.width / visible.width
        context.saveGState()
        context.clip(to: CGRect(origin: .zero, size: size))
        context.clip(to: CGRect(x: target.minX, y: size.height - target.maxY, width: target.width, height: target.height))
        context.translateBy(x: target.minX - visible.minX * scale, y: size.height - target.maxY - (full.height - visible.maxY) * scale)
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        context.restoreGState()
    }
}

extension String {
    /// For formats that also need a name in plain letters: accents are dropped, and the rest become underscores.
    var plainASCII: String {
        String(folding(options: .diacriticInsensitive, locale: nil).unicodeScalars.map { $0.isASCII && $0.value > 31 && $0.value < 127 ? Character($0) : "_" })
    }
}
