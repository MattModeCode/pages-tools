import CoreGraphics
import Foundation

/// A file inside a PDF that opens from an icon on a page. macOS shows such icons but can't open them.
public struct AttachedFile {
    public let name: String
    public let page: Int
    /// In the page's own coordinates.
    public let rect: CGRect
    private let stream: CGPDFStreamRef
    /// Keeps the stream alive.
    private let pdf: CGPDFDocument

    /// The file, exactly as it was put in.
    public var data: Data? {
        var format = CGPDFDataFormat.raw
        return CGPDFStreamCopyData(stream, &format) as Data?
    }

    /// Every icon with a file, in page order. A locked PDF has to be unlocked first.
    public static func all(in pdf: CGPDFDocument) -> [AttachedFile] {
        guard pdf.isUnlocked, pdf.numberOfPages > 0 else { return [] }
        return (1...pdf.numberOfPages).flatMap { number -> [AttachedFile] in
            var notes: CGPDFArrayRef?
            guard let page = pdf.page(at: number)?.dictionary, CGPDFDictionaryGetArray(page, "Annots", &notes), let notes else { return [] }
            return (0..<CGPDFArrayGetCount(notes)).compactMap { i in
                var note: CGPDFDictionaryRef?, kind: UnsafePointer<CChar>?, box: CGPDFArrayRef?, spec: CGPDFDictionaryRef?, files: CGPDFDictionaryRef?, stream: CGPDFStreamRef?, title: CGPDFStringRef?
                guard CGPDFArrayGetDictionary(notes, i, &note), let note, CGPDFDictionaryGetName(note, "Subtype", &kind), let kind, String(cString: kind) == "FileAttachment",
                      CGPDFDictionaryGetArray(note, "Rect", &box), let box, CGPDFDictionaryGetDictionary(note, "FS", &spec), let spec,
                      CGPDFDictionaryGetDictionary(spec, "EF", &files), let files, CGPDFDictionaryGetStream(files, "F", &stream), let stream,
                      CGPDFDictionaryGetString(spec, "UF", &title) || CGPDFDictionaryGetString(spec, "F", &title), let title, let name = CGPDFStringCopyTextString(title) as String? else { return nil }
                let edges = (0..<4).map { edge -> CGFloat in var value: CGPDFReal = 0; CGPDFArrayGetNumber(box, edge, &value); return value }
                // The name comes from the PDF, so any folders in it are dropped.
                let safe = (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
                return AttachedFile(name: safe, page: number - 1, rect: CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1]).standardized, stream: stream, pdf: pdf)
            }
        }
    }
}
