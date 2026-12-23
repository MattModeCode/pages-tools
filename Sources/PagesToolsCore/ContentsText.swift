import AppKit

/// The contents list is ordinary text in the document. Each line starts with a few characters that
/// have no width, naming the file it stands for, so the list can be found and kept up to date.
enum ContentsText {
    enum Entry: Equatable { case heading, file(String) }
    private static let mark: Unicode.Scalar = "\u{2060}"
    private static let digits: [Unicode.Scalar] = ["\u{2061}", "\u{2062}", "\u{2063}", "\u{2064}"]

    static func code(_ entry: Entry) -> String {
        guard case .file(let id) = entry else { return String(mark) + String(mark) }
        var out = String.UnicodeScalarView([mark])
        for c in id { let v = c.hexDigitValue ?? 0; out.append(digits[v >> 2]); out.append(digits[v & 3]) }
        return String(out)
    }

    static func entry<S: StringProtocol>(in line: S) -> Entry? {
        let s = Array(line.unicodeScalars.prefix(17))
        guard s.count > 1, s[0] == mark else { return nil }
        if s[1] == mark { return .heading }
        let values = s.dropFirst().compactMap { digits.firstIndex(of: $0) }
        guard values.count == 16, s.count == 17 else { return nil }
        return .file(stride(from: 0, to: 16, by: 2).map { String(values[$0] << 2 | values[$0 + 1], radix: 16) }.joined())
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
        let number = String(page + 1), dot = " .", room = width - measure(number) - measure(" ") - 4
        while measure(name) > room - measure(dot) * 3, name.count > 8 { name = String(name.dropLast(2)) + "…" }
        let dots = max(3, Int((room - measure(name)) / max(measure(dot), 1)))
        return code(.file(file.id)) + name + String(repeating: dot, count: dots) + " " + number
    }
}
