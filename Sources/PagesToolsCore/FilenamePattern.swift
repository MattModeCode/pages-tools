import Foundation

/// Describes how a batch of filenames is built, learned from one sample. Each part of the sample
/// gets a meaning, and the same pattern is then used to read every other name in the batch.
public struct FilenamePattern: Codable, Equatable {
    public enum Role: String, Codable, CaseIterable, Identifiable {
        case separator, ignore, text, number, year, month, day
        public var id: String { rawValue }
        var isDate: Bool { self == .year || self == .month || self == .day }
    }

    public struct Part: Codable, Equatable, Identifiable {
        public var id = UUID()
        public var text: String
        public var role: Role
        public init(_ text: String, _ role: Role) { self.text = text; self.role = role }
        public static func == (a: Part, b: Part) -> Bool { a.text == b.text && a.role == b.role }
    }

    public var parts: [Part]
    public var sample: String { parts.map(\.text).joined() }

    public init(parts: [Part]) { self.parts = parts }

    // MARK: Learning a pattern

    private static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// Makes a first guess: splits at punctuation and between letters and digits, finds dates,
    /// and ignores anything that never changes across the batch.
    public init(sample: String, batch: [String] = []) {
        parts = []
        for c in sample {
            let kind = !Self.isWordCharacter(c) ? 0 : c.isNumber ? 1 : 2
            let last = parts.last?.text.last.map { !Self.isWordCharacter($0) ? 0 : $0.isNumber ? 1 : 2 }
            if kind == last { parts[parts.count - 1].text.append(c) } else { parts.append(Part(String(c), kind == 0 ? .separator : kind == 1 ? .number : .text)) }
        }
        findDate(batch: batch)
        let values = batch.compactMap { match($0) }
        guard values.count > 1 else { return }
        for i in parts.indices where parts[i].role == .text || parts[i].role == .number {
            if Set(values.map { $0[i] }).count == 1 { parts[i].role = .ignore }
        }
    }

    private mutating func findDate(batch: [String]) {
        // A run of digits holding a whole date.
        let layouts: [[(Role, Int)]] = [
            [(.year, 4), (.month, 2), (.day, 2)], [(.day, 2), (.month, 2), (.year, 4)], [(.month, 2), (.day, 2), (.year, 4)],
            [(.year, 2), (.month, 2), (.day, 2)], [(.day, 2), (.month, 2), (.year, 2)], [(.month, 2), (.day, 2), (.year, 2)],
        ]
        for i in parts.indices.reversed() where parts[i].role == .number && [6, 8].contains(parts[i].text.count) {
            for layout in layouts where layout.reduce(0, { $0 + $1.1 }) == parts[i].text.count {
                var rest = Substring(parts[i].text), split: [Part] = []
                for (role, count) in layout { split.append(Part(String(rest.prefix(count)), role)); rest = rest.dropFirst(count) }
                var trial = self
                trial.parts.replaceSubrange(i...i, with: split)
                if trial.readsDates(in: batch) { self = trial; return }
            }
        }
        // A date spread over neighbouring parts, such as 2022-03-29 or 29 Mar 2022.
        let words = parts.indices.filter { parts[$0].role != .separator }
        for start in words.indices.dropLast(2) {
            let run = Array(words[start..<start + 3])
            for order: [Role] in [[.year, .month, .day], [.day, .month, .year], [.month, .day, .year]] {
                var trial = self
                for (i, role) in zip(run, order) { trial.parts[i].role = role }
                let year = trial.parts[run[order.firstIndex(of: .year)!]].text
                if year.count == 4 || year.count == 2, trial.readsDates(in: batch) { self = trial; return }
            }
        }
    }

    private func readsDates(in batch: [String]) -> Bool {
        let names = batch.isEmpty ? [sample] : batch
        let dates = names.compactMap { read($0)?.date }
        // One odd file shouldn't hide the date in all the others.
        return read(sample)?.date != nil && dates.count * 5 >= names.count * 4 && dates.allSatisfy { (1970...2099).contains($0 / 10_000) }
    }

    /// Gives a stretch of the sample a meaning, splitting parts where the stretch starts and ends.
    public mutating func assign(_ role: Role, to range: Range<Int>) {
        let range = range.clamped(to: 0..<sample.count)
        guard !range.isEmpty else { return }
        var out: [Part] = [], at = 0, placed = false
        for part in parts {
            let end = at + part.text.count, chars = Array(part.text)
            let low = max(range.lowerBound, at) - at, high = min(range.upperBound, end) - at
            if low >= high { out.append(part) } else {
                if low > 0 { out.append(Part(String(chars[..<low]), part.role)) }
                if !placed { out.append(Part(String(Array(sample)[range]), role)); placed = true }
                if high < chars.count { out.append(Part(String(chars[high...]), part.role)) }
            }
            at = end
        }
        parts = out
    }

    // MARK: Reading names

    static let months: [String: Int] = {
        var out: [String: Int] = [:]
        for locale in [Locale(identifier: "en_CA"), .current] {
            let formatter = DateFormatter()
            formatter.locale = locale
            for names in [formatter.monthSymbols, formatter.shortMonthSymbols, formatter.standaloneMonthSymbols, formatter.shortStandaloneMonthSymbols] {
                for (i, name) in (names ?? []).enumerated() { out[name.lowercased().trimmingCharacters(in: .punctuationCharacters)] = i + 1 }
            }
        }
        out["sept"] = 9
        return out
    }()

    private var expression: NSRegularExpression? {
        var pattern = "^"
        for (i, part) in parts.enumerated() {
            if part.role == .separator { pattern += "(" + NSRegularExpression.escapedPattern(for: part.text) + ")"; continue }
            let digits = part.text.allSatisfy(\.isNumber), letters = part.text.allSatisfy(\.isLetter)
            func sameKind(_ j: Int) -> Bool {
                guard parts.indices.contains(j), parts[j].role != .separator else { return false }
                return digits && parts[j].text.allSatisfy(\.isNumber) || !digits && !parts[j].text.allSatisfy(\.isNumber)
            }
            // Parts that touch others of the same kind have nothing but their length to tell them apart.
            let count = sameKind(i - 1) || sameKind(i + 1) ? "{\(part.text.count)}" : "+"
            switch part.role {
            case .year: pattern += "(\\d{\(part.text.count)})"
            case .month where !digits: pattern += "(\\p{L}+)"
            case .month, .day: pattern += count == "+" ? "(\\d{1,2})" : "(\\d\(count))"
            case .number: pattern += "(\\d\(count))"
            default:
                let touchesDigits = [i - 1, i + 1].contains { parts.indices.contains($0) && parts[$0].role != .separator }
                if digits { pattern += "(\\d\(count))" }
                else if letters && touchesDigits { pattern += "(\\p{L}\(count))" }
                else if letters || part.text.allSatisfy(Self.isWordCharacter) { pattern += "([\\p{L}\\p{N}]\(count))" }
                else { pattern += count == "+" ? "(.+?)" : "(.\(count))" }
            }
        }
        return try? NSRegularExpression(pattern: pattern + "$", options: .caseInsensitive)
    }

    /// The text each part takes in `name`, or nil if the name doesn't fit.
    func match(_ name: String) -> [String]? {
        guard let hit = expression?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
        return (1..<hit.numberOfRanges).map { Range(hit.range(at: $0), in: name).map { String(name[$0]) } ?? "" }
    }

    public struct Reading: Equatable {
        public var values: [String]
        /// yyyymmdd, so dates compare as plain numbers.
        public var date: Int?
    }

    /// Reads a filename without its extension. nil means it doesn't fit, or its date isn't a real one.
    public func read(_ name: String) -> Reading? {
        guard let values = match(name) else { return nil }
        guard parts.contains(where: { $0.role.isDate }) else { return Reading(values: values, date: nil) }
        var year = 0, month = 0, day = 0
        for (part, value) in zip(parts, values) {
            switch part.role {
            case .year:
                year = Int(value) ?? -1
                if value.count == 2 { year += year < 70 ? 2000 : 1900 }
            case .month: month = Int(value) ?? Self.months[value.lowercased()] ?? -1; if !(1...12).contains(month) { return nil }
            case .day: day = Int(value) ?? -1; if !(1...31).contains(day) { return nil }
            default: break
            }
        }
        if day > 0, month > 0 {
            // A pattern without a year is checked against a leap year, so 29 February is allowed.
            let check = DateComponents(calendar: Calendar(identifier: .gregorian), year: year == 0 ? 2000 : year, month: month, day: day)
            guard check.isValidDate else { return nil }
        }
        return Reading(values: values, date: year * 10_000 + month * 100 + day)
    }
}

public struct SortKey: Codable, Equatable, Identifiable {
    public enum Field: Codable, Hashable { case date, part(Int) }
    public var id = UUID()
    public var field: Field
    public var ascending = true
    /// Values in the order they should appear; anything not listed follows, in ordinary order.
    public var customOrder: [String]?
    public init(field: Field, ascending: Bool = true, customOrder: [String]? = nil) {
        self.field = field; self.ascending = ascending; self.customOrder = customOrder
    }
}

public struct NamingRule: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var name: String
    public var pattern: FilenamePattern
    public var keys: [SortKey]
    public init(name: String, pattern: FilenamePattern, keys: [SortKey]) { self.name = name; self.pattern = pattern; self.keys = keys }

    /// Sorts by date if there is one, and otherwise by the first part that varies.
    public mutating func suggestKeys() {
        if pattern.parts.contains(where: { $0.role.isDate }) { keys = [SortKey(field: .date)] }
        else if let i = pattern.parts.firstIndex(where: { $0.role == .number }) ?? pattern.parts.firstIndex(where: { $0.role == .text }) { keys = [SortKey(field: .part(i))] }
    }

    /// Changes the pattern, and keeps the sort keys on the same stretches of the name.
    public mutating func assign(_ role: FilenamePattern.Role, to range: Range<Int>) {
        func starts() -> [Int] { pattern.parts.reduce(into: [0]) { $0.append($0.last! + $1.text.count) } }
        let old = starts()
        pattern.assign(role, to: range)
        let new = starts()
        keys = keys.compactMap { key in
            var key = key
            switch key.field {
            case .date: return pattern.parts.contains { $0.role.isDate } ? key : nil
            case .part(let i):
                guard old.indices.contains(i), let j = new.lastIndex(where: { $0 <= old[i] }), pattern.parts.indices.contains(j), [.text, .number].contains(pattern.parts[j].role) else { return nil }
                key.field = .part(j)
                return key
            }
        }
        if keys.isEmpty { suggestKeys() }
    }

    public struct Row<Item> { public let item: Item; public let reading: FilenamePattern.Reading? }

    /// Sorts the batch. Names that don't fit keep a nil reading and go last, so they can be flagged.
    public func sort<Item>(_ items: [Item], name: (Item) -> String) -> [Row<Item>] {
        let rows = items.map { item in
            (Row(item: item, reading: pattern.read((name(item) as NSString).deletingPathExtension)), name(item))
        }
        return rows.sorted { a, b in
            guard let x = a.0.reading, let y = b.0.reading else {
                if (a.0.reading == nil) != (b.0.reading == nil) { return a.0.reading != nil }
                return a.1.localizedStandardCompare(b.1) == .orderedAscending
            }
            for key in keys {
                let order = compare(x, y, key)
                if order != .orderedSame { return (order == .orderedAscending) == key.ascending }
            }
            return a.1.localizedStandardCompare(b.1) == .orderedAscending
        }.map(\.0)
    }

    private func compare(_ x: FilenamePattern.Reading, _ y: FilenamePattern.Reading, _ key: SortKey) -> ComparisonResult {
        switch key.field {
        case .date:
            let a = x.date ?? 0, b = y.date ?? 0
            return a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending
        case .part(let i):
            guard x.values.indices.contains(i), y.values.indices.contains(i) else { return .orderedSame }
            let a = x.values[i], b = y.values[i]
            if let custom = key.customOrder {
                let p = custom.firstIndex(of: a) ?? custom.count, q = custom.firstIndex(of: b) ?? custom.count
                if p != q { return p < q ? .orderedAscending : .orderedDescending }
            }
            return a.localizedStandardCompare(b)
        }
    }
}
