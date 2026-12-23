import Foundation

/// Just enough of the Pages file format to turn off text wrap on chosen images and to give
/// paragraphs another paragraph's style. Pages doesn't let scripts do either. Members are Snappy-compressed streams of protobuf messages.
enum IWA {
    static let imageType = 3005
    static let storageType = 2001
    static let noWrap: UInt8 = 5

    /// Turns off text wrap for every image whose description contains one of `tokens`. Returns the tokens found.
    static func removeTextWrap(in archive: inout ZipArchive, tokens: Set<String>) throws -> Set<String> {
        var found = Set<String>()
        for name in archive.names where name.hasSuffix(".iwa") {
            var stream = try decompress(archive[name]!, name: name)
            var changed = false
            var at = 0
            while at < stream.count {
                guard let (length, infoStart) = varint(stream, at), infoStart + length <= stream.count else { throw ZipArchive.Failure.damaged(name) }
                var body = infoStart + length
                for info in fields(stream, infoStart..<body) where info.number == 2 {
                    let message = fields(stream, info.range)
                    guard let type = message.first(where: { $0.number == 1 })?.value, let size = message.first(where: { $0.number == 3 })?.value,
                          body + size <= stream.count else { throw ZipArchive.Failure.damaged(name) }
                    if type == imageType, let drawable = fields(stream, body..<body + size).first(where: { $0.number == 1 }) {
                        let parts = fields(stream, drawable.range)
                        if let text = parts.first(where: { $0.number == 8 }).map({ String(decoding: stream[$0.range], as: UTF8.self) }),
                           let token = tokens.first(where: text.contains),
                           let wrap = parts.first(where: { $0.number == 3 }),
                           let kind = fields(stream, wrap.range).first(where: { $0.number == 1 }), kind.range.count == 1 {
                            stream[kind.range.lowerBound] = noWrap
                            found.insert(token)
                            changed = true
                        }
                    }
                    body += size
                }
                at = body
            }
            if changed { archive[name] = compress(stream) }
        }
        return found
    }

    /// Gives the paragraphs in `range` of the body text the style of the one that starts at `model`.
    /// Offsets are in UTF-16 units, and `range` must start and end at the start of a paragraph.
    static func setParagraphStyle(in archive: inout ZipArchive, range: Range<Int>, like model: Int, body text: String) throws -> Bool {
        for name in archive.names where name.hasSuffix(".iwa") {
            let stream = try decompress(archive[name]!, name: name)
            var at = 0
            while at < stream.count {
                guard let (length, infoStart) = varint(stream, at), infoStart + length <= stream.count else { throw ZipArchive.Failure.damaged(name) }
                var body = infoStart + length
                for info in fields(stream, infoStart..<infoStart + length) where info.number == 2 {
                    let message = fields(stream, info.range)
                    guard let type = message.first(where: { $0.number == 1 })?.value, let size = message.first(where: { $0.number == 3 }) else { throw ZipArchive.Failure.damaged(name) }
                    let parts = type == storageType ? fields(stream, body..<body + size.value) : []
                    if let table = parts.first(where: { $0.number == 5 }), parts.first(where: { $0.number == 1 })?.value == 0,
                       parts.filter({ $0.number == 3 }).map({ String(decoding: stream[$0.range], as: UTF8.self) }).joined().utf16.count == text.utf16.count {
                        // Each entry is a position and, where the style changes, a reference to the new one.
                        var entries = fields(stream, table.range).map { entry -> (at: Int, style: ArraySlice<UInt8>?) in
                            let parts = fields(stream, entry.range)
                            return (parts.first { $0.number == 1 }?.value ?? 0, parts.first { $0.number == 2 }.map { stream[$0.range] })
                        }
                        func style(at position: Int) -> ArraySlice<UInt8>? { entries.last { $0.at <= position && $0.style != nil }?.style }
                        guard let wanted = style(at: model), let after = style(at: range.upperBound) else { return false }
                        let inside = entries.filter { range.contains($0.at) && $0.at != range.lowerBound }.map { (at: $0.at, style: ArraySlice<UInt8>?.none) }
                        let end = range.upperBound < text.utf16.count ? [(at: range.upperBound, style: Optional(after))] : []
                        entries = entries.filter { $0.at < range.lowerBound } + [(range.lowerBound, wanted)] + inside + end + entries.filter { $0.at > range.upperBound }
                        let new = entries.flatMap { entry -> [UInt8] in
                            let value = [8] + encoded(entry.at) + (entry.style.map { [18] + encoded($0.count) + $0 } ?? [])
                            return [10] + encoded(value.count) + value
                        }
                        let tableStart = table.range.lowerBound - encoded(table.range.count).count
                        let newBody = Array(stream[body..<tableStart]) + encoded(new.count) + new + stream[table.range.upperBound..<body + size.value]
                        let newInfo = Array(stream[info.range.lowerBound..<size.range.lowerBound]) + encoded(newBody.count) + stream[size.range.upperBound..<info.range.upperBound]
                        let infoHead = info.range.lowerBound - encoded(info.range.count).count
                        let header = Array(stream[infoStart..<infoHead]) + encoded(newInfo.count) + newInfo + stream[info.range.upperBound..<infoStart + length]
                        archive[name] = compress(Array(stream[..<at]) + encoded(header.count) + header + stream[(infoStart + length)..<body] + newBody + stream[(body + size.value)...])
                        return true
                    }
                    body += size.value
                }
                at = body
            }
        }
        return false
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
