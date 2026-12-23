import Foundation

/// Just enough of the Pages file format to turn off text wrap on chosen images, which Pages
/// doesn't let scripts do. Members are Snappy-compressed streams of protobuf messages.
enum IWA {
    static let imageType = 3005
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
