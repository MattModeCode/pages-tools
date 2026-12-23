import Foundation

/// Just enough of the Pages file format to do what Pages doesn't let scripts do: find objects on pages
/// it hasn't laid out, turn off text wrap on chosen images, give paragraphs another paragraph's style,
/// and reorder the pages of a page-layout document. Members are Snappy-compressed streams of protobuf messages.
enum IWA {
    private static let imageType = 3005, shapeType = 2011, storageType = 2001, floatingType = 10010
    private static let noWrap: UInt8 = 5

    /// Runs `edit` on every message and stores what it returns. nil leaves a message as it is.
    private static func rewrite(_ archive: inout ZipArchive, _ edit: (_ id: Int, _ type: Int, _ bytes: [UInt8], _ body: Range<Int>) -> [UInt8]?) throws {
        for name in archive.names where name.hasSuffix(".iwa") {
            let stream = try decompress(archive[name]!, name: name)
            var out: [UInt8] = [], changed = false, at = 0
            while at < stream.count {
                guard let (length, start) = varint(stream, at), start + length <= stream.count else { throw ZipArchive.Failure.damaged(name) }
                var header: [UInt8] = [], bodies: [UInt8] = [], copied = start, body = start + length
                let object = fields(stream, start..<start + length), id = object.first { $0.number == 1 }?.value ?? 0
                for info in object where info.number == 2 {
                    let message = fields(stream, info.range)
                    guard let type = message.first(where: { $0.number == 1 })?.value, let size = message.first(where: { $0.number == 3 }), body + size.value <= stream.count else { throw ZipArchive.Failure.damaged(name) }
                    let range = body..<body + size.value
                    body = range.upperBound
                    guard let new = edit(id, type, stream, range) else { bodies += stream[range]; continue }
                    changed = true
                    bodies += new
                    let newInfo = stream[info.range.lowerBound..<size.range.lowerBound] + encoded(new.count) + stream[size.range.upperBound..<info.range.upperBound]
                    header += stream[copied..<info.range.lowerBound - encoded(info.range.count).count] + encoded(newInfo.count) + newInfo
                    copied = info.range.upperBound
                }
                header += stream[copied..<start + length]
                out += encoded(header.count) + header + bodies
                at = body
            }
            if changed { archive[name] = compress(out) }
        }
    }

    /// `body` with the first field `number` replaced.
    private static func replacing(_ number: Int, in bytes: [UInt8], _ body: Range<Int>, with new: [UInt8]) -> [UInt8] {
        guard let field = fields(bytes, body).first(where: { $0.number == number }) else { return Array(bytes[body]) }
        return bytes[body.lowerBound..<field.range.lowerBound - encoded(field.range.count).count] + encoded(new.count) + new + bytes[field.range.upperBound..<body.upperBound]
    }

    /// An image or text box that isn't in a line of text. `text` is an image's description, or what a text box says.
    struct Floating: Equatable { var page = 0; let isImage: Bool; let frame: CGRect; let text: String }

    /// Everything that floats on a page, measured from the page's top left. Pages itself gives a size
    /// of zero for whatever is on pages it hasn't laid out.
    static func floating(in archive: ZipArchive) throws -> [Floating] {
        var archive = archive, texts: [Int: String] = [:], pages: [(page: Int, id: Int)] = [], found: [Int: (isImage: Bool, frame: CGRect, text: String, storage: Int?)] = [:]
        try rewrite(&archive) { id, type, bytes, body in
            func first(_ number: Int, _ range: Range<Int>?) -> Range<Int>? { range.flatMap { fields(bytes, $0).first { $0.number == number }?.range } }
            func reference(_ range: Range<Int>?) -> Int? { range.flatMap { fields(bytes, $0).first { $0.number == 1 }?.value } }
            func pair(_ range: Range<Int>?) -> (CGFloat, CGFloat)? {
                let values = range.map { fields(bytes, $0).filter { $0.range.count == 4 }.map { field in
                    CGFloat(Float(bitPattern: bytes[field.range].reversed().reduce(0) { $0 << 8 | UInt32($1) }))
                } } ?? []
                return values.count == 2 ? (values[0], values[1]) : nil
            }
            switch type {
            case storageType:
                texts[id] = fields(bytes, body).filter { $0.number == 3 }.map { String(decoding: bytes[$0.range], as: UTF8.self) }.joined().replacingOccurrences(of: "\r", with: "\n")
            case imageType, shapeType:
                let isImage = type == imageType, drawable = isImage ? first(1, body) : first(1, first(1, body)), geometry = first(1, drawable)
                guard let origin = pair(first(1, geometry)), let size = pair(first(2, geometry)) else { break }
                let text = isImage ? first(8, drawable).map { String(decoding: bytes[$0], as: UTF8.self) } ?? "" : ""
                found[id] = (isImage, CGRect(x: origin.0, y: origin.1, width: size.0, height: size.1), text, isImage ? nil : reference(first(4, body)))
            case floatingType:
                for group in fields(bytes, body) where group.number == 1 {
                    let parts = fields(bytes, group.range), page = parts.first { $0.number == 1 }?.value ?? 0
                    for entry in parts where entry.number > 1 { if let id = reference(first(1, entry.range)) { pages.append((page, id)) } }
                }
            default: break
            }
            return nil
        }
        return pages.compactMap { page, id in found[id].map { Floating(page: page, isImage: $0.isImage, frame: $0.frame, text: $0.storage.map { texts[$0] ?? "" } ?? $0.text) } }
    }

    /// Turns off text wrap for every image whose description contains one of `tokens`. Returns the tokens found.
    static func removeTextWrap(in archive: inout ZipArchive, tokens: Set<String>) throws -> Set<String> {
        var found = Set<String>()
        try rewrite(&archive) { _, type, bytes, body in
            guard type == imageType, let drawable = fields(bytes, body).first(where: { $0.number == 1 }) else { return nil }
            let parts = fields(bytes, drawable.range)
            guard let text = parts.first(where: { $0.number == 8 }).map({ String(decoding: bytes[$0.range], as: UTF8.self) }), let token = tokens.first(where: text.contains),
                  let wrap = parts.first(where: { $0.number == 3 }), let kind = fields(bytes, wrap.range).first(where: { $0.number == 1 }), kind.range.count == 1 else { return nil }
            found.insert(token)
            var new = Array(bytes[body])
            new[kind.range.lowerBound - body.lowerBound] = noWrap
            return new
        }
        return found
    }

    /// A table in a text storage. Each entry is a position and, where something changes, a reference to what applies from there.
    private typealias Entry = (at: Int, value: ArraySlice<UInt8>?)
    private static func table(_ bytes: [UInt8], _ range: Range<Int>) -> [Entry] {
        fields(bytes, range).map { entry in
            let parts = fields(bytes, entry.range)
            return (parts.first { $0.number == 1 }?.value ?? 0, parts.first { $0.number == 2 }.map { bytes[$0.range] })
        }
    }
    private static func encoded(_ table: [Entry]) -> [UInt8] {
        table.flatMap { entry -> [UInt8] in
            let value = [8] + encoded(entry.at) + (entry.value.map { [18] + encoded($0.count) + $0 } ?? [])
            return [10] + encoded(value.count) + value
        }
    }
    private static func bodyText(_ bytes: [UInt8], _ body: Range<Int>) -> String? {
        let parts = fields(bytes, body)
        guard parts.first(where: { $0.number == 1 })?.value == 0 else { return nil }
        return parts.filter { $0.number == 3 }.map { String(decoding: bytes[$0.range], as: UTF8.self) }.joined()
    }

    /// Gives the paragraphs in `range` of the body text the paragraph and list style of the one that starts at `model`.
    /// Offsets are in UTF-16 units, and `range` must start and end at the start of a paragraph.
    static func setParagraphStyle(in archive: inout ZipArchive, range: Range<Int>, like model: Int, length: Int) throws {
        try rewrite(&archive) { _, type, bytes, body in
            guard type == storageType, bodyText(bytes, body)?.utf16.count == length else { return nil }
            var bytes = Array(bytes[body])
            for number in [5, 7] {
                guard let styles = fields(bytes, 0..<bytes.count).first(where: { $0.number == number }) else { continue }
                let old = table(bytes, styles.range)
                func style(at position: Int) -> ArraySlice<UInt8>? { old.last { $0.at <= position && $0.value != nil }?.value }
                guard let wanted = style(at: model), let after = style(at: range.upperBound) else { continue }
                let inside: [Entry] = old.filter { range.contains($0.at) && $0.at != range.lowerBound }.map { ($0.at, nil) }
                let end: [Entry] = range.upperBound < length ? [(range.upperBound, after)] : []
                let new: [Entry] = old.filter { $0.at < range.lowerBound } + [(range.lowerBound, wanted)] + inside + end + old.filter { $0.at > range.upperBound }
                bytes = replacing(number, in: bytes, 0..<bytes.count, with: encoded(new))
            }
            return bytes
        }
    }

    /// Rearranges the pages of a page-layout document. `order` lists the old page numbers, from 0, in
    /// their new order, and leaves out pages to remove. Returns false if the document isn't laid out as expected.
    static func arrangePages(in archive: inout ZipArchive, order: [Int]) throws -> Bool {
        var done = false
        try rewrite(&archive) { _, type, bytes, body in
            if type == storageType, let text = bodyText(bytes, body), !text.isEmpty, text.allSatisfy({ $0 == "\u{04}" }),
               let sections = fields(bytes, body).first(where: { $0.number == 17 }), let styles = fields(bytes, body).first(where: { $0.number == 5 }) {
                let old = table(bytes, sections.range)
                guard old.count == text.count + 1, order.allSatisfy(old.indices.contains), old.allSatisfy({ $0.value != nil }) else { return nil }
                done = true
                var new = replacing(17, in: bytes, body, with: encoded(order.enumerated().map { ($0, old[$1].value) }))
                new = replacing(5, in: new, 0..<new.count, with: encoded(table(bytes, styles.range).filter { $0.at < order.count }))
                return replacing(3, in: new, 0..<new.count, with: Array(repeating: 4, count: order.count - 1))
            }
            if type == floatingType {
                // What is on each page is listed under the page's number.
                return fields(bytes, body).flatMap { group -> [UInt8] in
                    guard group.number == 1, let number = fields(bytes, group.range).first(where: { $0.number == 1 }) else { return [] }
                    guard let place = order.firstIndex(of: number.value) else { return [] }
                    let value = bytes[group.range.lowerBound..<number.range.lowerBound] + encoded(place) + bytes[number.range.upperBound..<group.range.upperBound]
                    return [10] + encoded(value.count) + value
                }
            }
            return nil
        }
        return done
    }

    private static func encoded(_ value: Int) -> [UInt8] {
        var out: [UInt8] = [], value = value
        while value > 127 { out.append(UInt8(value & 127 | 128)); value >>= 7 }
        return out + [UInt8(value)]
    }

    struct Field { let number: Int; let value: Int; let range: Range<Int> }

    static func fields(_ bytes: [UInt8], _ range: Range<Int>) -> [Field] {
        var out: [Field] = [], at = range.lowerBound
        while at < range.upperBound {
            guard let (key, next) = varint(bytes, at) else { return out }
            var start = next, end = next, value = 0
            switch key & 7 {
            case 0: guard let (v, e) = varint(bytes, next) else { return out }; value = v; end = e
            case 1: end = next + 8
            case 5: end = next + 4
            case 2: guard let (length, s) = varint(bytes, next) else { return out }; start = s; end = s + length
            default: return out
            }
            guard end <= range.upperBound else { return out }
            out.append(Field(number: key >> 3, value: value, range: start..<end))
            at = end
        }
        return out
    }

    static func varint(_ bytes: [UInt8], _ start: Int) -> (Int, Int)? {
        var value = 0, shift = 0, at = start
        while at < bytes.count, shift < 63 {
            let byte = bytes[at]
            value |= Int(byte & 127) << shift
            at += 1; shift += 7
            if byte < 128 { return (value, at) }
        }
        return nil
    }

    static func decompress(_ data: Data, name: String) throws -> [UInt8] {
        let bytes = [UInt8](data), damaged = ZipArchive.Failure.damaged(name)
        var out: [UInt8] = [], at = 0
        while at < bytes.count {
            guard at + 4 <= bytes.count, bytes[at] == 0 else { throw damaged }
            let end = at + 4 + (Int(bytes[at + 1]) | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) << 16)
            guard end <= bytes.count, let (size, first) = varint(bytes, at + 4) else { throw damaged }
            let base = out.count
            at = first
            while at < end {
                let tag = Int(bytes[at]); at += 1
                var length: Int, offset = 0
                func little(_ count: Int) throws -> Int {
                    guard at + count <= end else { throw damaged }
                    defer { at += count }
                    return (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
                }
                switch tag & 3 {
                case 0:
                    length = tag >> 2
                    if length >= 60 { length = try little(length - 59) }
                    length += 1
                    guard at + length <= end else { throw damaged }
                    out.append(contentsOf: bytes[at..<at + length]); at += length
                    continue
                case 1: length = (tag >> 2 & 7) + 4; offset = try (tag >> 5) << 8 | little(1)
                case 2: length = (tag >> 2) + 1; offset = try little(2)
                default: length = (tag >> 2) + 1; offset = try little(4)
                }
                guard offset > 0, offset <= out.count - base else { throw damaged }
                for _ in 0..<length { out.append(out[out.count - offset]) }
            }
            guard out.count - base == size else { throw damaged }
        }
        return out
    }

    /// Snappy allows blocks that are entirely literal, so nothing needs to be compressed to be valid.
    static func compress(_ bytes: [UInt8]) -> Data {
        var out = Data()
        for start in stride(from: 0, to: bytes.count, by: 65_536) {
            let block = bytes[start..<min(start + 65_536, bytes.count)]
            var chunk = Data(), size = block.count
            while size > 127 { chunk.append(UInt8(size & 127 | 128)); size >>= 7 }
            chunk.append(UInt8(size))
            chunk.append(61 << 2); chunk.put16(block.count - 1)
            chunk.append(contentsOf: block)
            out.append(0); out.put16(chunk.count & 0xffff); out.append(UInt8(chunk.count >> 16))
            out.append(chunk)
        }
        return out
    }
}
