import AppKit

/// The contents list is ordinary text in the document. Each line starts with a few characters that
/// have no width, naming the file it stands for, so the list can be found and kept up to date.
/// Imported PDF pages are marked the same way, because Pages pins images to a page number and
/// they have to follow when text before them grows or shrinks.
enum ContentsText {
    enum Entry: Equatable { case heading, file(String), page(String) }
    // Of the characters with no width, Pages keeps these and drops others, such as U+2060.
    static let mark: Unicode.Scalar = "\u{fe04}"
    private static let digits: [Unicode.Scalar] = ["\u{fe00}", "\u{fe01}", "\u{fe02}", "\u{fe03}"]

    static func code(_ entry: Entry) -> String {
        let id: String
        switch entry {
        case .heading: return String(mark) + String(mark)
        case .file(let value), .page(let value): id = value
        }
        var out = String.UnicodeScalarView([mark])
        for c in id { let v = c.hexDigitValue ?? 0; out.append(digits[v >> 2]); out.append(digits[v & 3]) }
        if case .page = entry { out.append(mark) }
        return String(out)
    }

    static func entry<S: StringProtocol>(in line: S) -> Entry? {
        let s = Array(line.unicodeScalars.prefix(18))
        guard s.count > 1, s[0] == mark else { return nil }
        if s[1] == mark { return .heading }
        let values = s.dropFirst().prefix(16).compactMap { digits.firstIndex(of: $0) }
        guard values.count == 16 else { return nil }
        let id = stride(from: 0, to: 16, by: 2).map { String(values[$0] << 2 | values[$0 + 1], radix: 16) }.joined()
        return s.count == 18 && s[17] == mark ? .page(id) : .file(id)
    }

    static func strip(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: text.unicodeScalars.filter { $0 != mark && !digits.contains($0) })
        return String(out)
    }

    /// Name, a row of dots, and the page number, filled out to `width` in the given font.
    static func line(for file: EmbeddedFile, page: Int?, font: NSFont, width: CGFloat) -> String {
        func measure(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
        var name = file.label.replacingOccurrences(of: "\n", with: " ")
        guard let page else { return code(.file(file.id)) + name }
        let number = " " + String(page + 1), dot = " .", hair = "\u{200a}", room = width - measure(number)
        while measure(name) > room - measure(dot) * 3, name.count > 8 { name = String(name.dropLast(2)) + "…" }
        let dots = max(3, Int((room - measure(name)) / max(measure(dot), 1)))
        // Hair spaces after the name line the page numbers up.
        let rest = Int((room - measure(name) - CGFloat(dots) * measure(dot)) / max(measure(hair), 0.5))
        return code(.file(file.id)) + name + String(repeating: hair, count: max(0, rest)) + String(repeating: dot, count: dots) + number
    }
}
