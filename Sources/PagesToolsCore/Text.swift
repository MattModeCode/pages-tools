import Foundation

public struct TextStyle: Hashable {
    public var font: String
    public var size: Double
    /// Red, green and blue from 0 to 65535, as Pages gives them.
    public var color: [Int]
    public init(font: String, size: Double, color: [Int]) { self.font = font; self.size = size; self.color = color }
}

enum TextEdit {
    enum Failure: LocalizedError {
        case noAnchor
        var errorDescription: String? { "Text can’t be added right beside that object here. Use Edit in Pages instead." }
    }

    /// The smallest set of changes that turns `range` of `text` into `new`, so formatting that
    /// scripts can't see (links, underlines, list styles) survives everywhere the user didn't type.
    /// `old` and `styles` give the style of each character before and after.
    static func ops(text: [Unicode.Scalar], range: Range<Int>, old: [TextStyle], new: [Unicode.Scalar], styles: [TextStyle]) throws -> [TextOp] {
        if text.isEmpty {
            guard !new.isEmpty else { return [] }
            return [.setAll(string(new))] + restyle(from: [], to: styles, new: new, offset: 0)
        }
        let before = Array(text[range])
        var ops: [TextOp] = []
        var predicted = old.count == before.count ? old.map(Optional.some) : Array(repeating: nil, count: before.count)
        // Back to front, so earlier positions stay valid.
        for (gone, added) in hunks(before, new).reversed() {
            let insert = Array(new[added]), at = range.lowerBound + gone.lowerBound
            var inherited: TextStyle?
            if insert.isEmpty { ops.append(.delete(at..<at + gone.count)) }
            else if !gone.isEmpty {
                inherited = predicted[gone.lowerBound]
                ops.append(.set(at, string(insert)))
                if gone.count > 1 { ops.append(.delete(at + insert.count..<at + insert.count + gone.count - 1)) }
            } else if at > 0, gone.lowerBound > 0, isPlain(text[at - 1]) {
                inherited = predicted[gone.lowerBound - 1]
                ops.append(.set(at - 1, string([text[at - 1]] + insert)))
            } else if at < text.count, text[at] != "\u{fffc}" {
                inherited = gone.lowerBound < predicted.count ? predicted[gone.lowerBound] : nil
                ops.append(.set(at, string(insert + [text[at]])))
            } else if at > 0, text[at - 1] != "\u{fffc}" {
                ops.append(.set(at - 1, string([text[at - 1]] + insert)))
            } else { throw Failure.noAnchor }
            predicted.replaceSubrange(gone, with: Array(repeating: inherited, count: insert.count))
        }
        return ops + restyle(from: predicted, to: styles, new: new, offset: range.lowerBound)
    }

    private static func isPlain(_ c: Unicode.Scalar) -> Bool { c != "\u{fffc}" && !CharacterSet.newlines.contains(c) && !CharacterSet.controlCharacters.contains(c) }
    static func string(_ s: [Unicode.Scalar]) -> String { var out = String.UnicodeScalarView(); out.append(contentsOf: s); return String(out) }

    /// Changed stretches as (old range, new range). Stretches with only a few unchanged characters between them are joined.
    static func hunks(_ old: [Unicode.Scalar], _ new: [Unicode.Scalar]) -> [(Range<Int>, Range<Int>)] {
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }
        var out: [(Range<Int>, Range<Int>)] = [], i = 0, j = 0
        while i < old.count || j < new.count {
            let a = i, b = j
            while removed.contains(i) || inserted.contains(j) {
                if removed.contains(i) { i += 1 }
                if inserted.contains(j) { j += 1 }
            }
            if i == a, j == b { i += 1; j += 1; continue }
            if let last = out.last, a - last.0.upperBound < 4, !old[last.0.upperBound..<a].contains("\u{fffc}") {
                out[out.count - 1] = (last.0.lowerBound..<i, last.1.lowerBound..<j)
            } else { out.append((a..<i, b..<j)) }
        }
        return out
    }

    private static func restyle(from old: [TextStyle?], to new: [TextStyle], new text: [Unicode.Scalar], offset: Int) -> [TextOp] {
        guard new.count == text.count else { return [] }
        var ops: [TextOp] = []
        func runs<T: Equatable>(_ key: KeyPath<TextStyle, T>, _ op: (Range<Int>, T) -> TextOp) {
            var i = 0
            while i < new.count {
                let value = new[i][keyPath: key], start = i
                let differs = { (k: Int) in (k < old.count ? old[k]?[keyPath: key] : nil) != value }
                guard differs(i) else { i += 1; continue }
                while i < new.count, new[i][keyPath: key] == value, differs(i) { i += 1 }
                ops.append(op(offset + start..<offset + i, value))
            }
        }
        runs(\.font) { .font($0, $1) }
        runs(\.size) { .size($0, $1) }
        runs(\.color) { .color($0, $1) }
        return ops
    }

    static func paragraph(in text: [Unicode.Scalar], at index: Int) -> Range<Int> {
        let breaks: Set<Unicode.Scalar> = ["\n", "\u{0c}", "\u{2029}"]
        var low = min(index, text.count), high = low
        while low > 0, !breaks.contains(text[low - 1]) { low -= 1 }
        while high < text.count, !breaks.contains(text[high]) { high += 1 }
        return low..<high
    }
}
