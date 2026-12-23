import Foundation
import zlib

/// A zip archive held in memory. Pages files, Word files and Pages Tools projects are all zips.
/// shortcut: no Zip64, so archives stop at 4 GB; add it if projects ever get that large.
public struct ZipArchive {
    public enum Failure: LocalizedError {
        case notAZip, damaged(String), tooLarge
        public var errorDescription: String? {
            switch self {
            case .notAZip: "The file isn’t in a format Pages Tools can read."
            case .damaged(let name): "The file is damaged (\(name))."
            case .tooLarge: "The file would be larger than 4 GB, which isn’t supported."
            }
        }
    }

    public private(set) var names: [String] = []
    private var contents: [String: Data] = [:]

    public init() {}

    public subscript(name: String) -> Data? {
        get { contents[name] }
        set {
            if newValue == nil { names.removeAll { $0 == name } } else if contents[name] == nil { names.append(name) }
            contents[name] = newValue
        }
    }

    public init(_ data: Data) throws {
        guard data.count >= 22 else { throw Failure.notAZip }
        // The end record sits in the last 64 KB, behind an optional comment.
        let signature = Data([0x50, 0x4b, 5, 6])
        let tail = data.startIndex + max(0, data.count - 65_557)
        guard let end = data.range(of: signature, options: .backwards, in: tail..<data.endIndex),
              data.endIndex - end.lowerBound >= 22 else { throw Failure.notAZip }
        let record = data[end.lowerBound...]
        var at = record.u32(16)
        for _ in 0..<record.u16(10) {
            guard at + 46 <= data.count, data.u32(at) == 0x0201_4b50 else { throw Failure.damaged("directory") }
            let method = data.u16(at + 10), crc = data.u32(at + 16), packed = data.u32(at + 20), size = data.u32(at + 24)
            let nameLength = data.u16(at + 28), local = data.u32(at + 42)
            guard at + 46 + nameLength <= data.count else { throw Failure.damaged("directory") }
            let name = String(decoding: data.slice(at + 46, nameLength), as: UTF8.self)
            at += 46 + nameLength + data.u16(at + 30) + data.u16(at + 32)
            if name.hasSuffix("/") { continue }
            guard local + 30 <= data.count else { throw Failure.damaged(name) }
            let start = local + 30 + data.u16(local + 26) + data.u16(local + 28)
            guard start + packed <= data.count else { throw Failure.damaged(name) }
            var body = data.slice(start, packed)
            if method == 8, size > 0 {
                guard let raw = try? (body as NSData).decompressed(using: .zlib) as Data else { throw Failure.damaged(name) }
                body = raw
            } else if method != 0, method != 8 { throw Failure.damaged(name) }
            guard body.count == size, Self.crc(body) == crc else { throw Failure.damaged(name) }
            self[name] = body
        }
    }

    /// Pages only opens archives whose members are stored, not compressed.
    public func data(compress: Bool = false) throws -> Data {
        var out = Data(), directory = Data()
        for name in names {
            let body = contents[name]!
            var packed = body
            if compress, body.count > 64, let small = try? (body as NSData).compressed(using: .zlib) as Data, small.count < body.count {
                packed = small
            }
            guard out.count + packed.count < Int(UInt32.max) else { throw Failure.tooLarge }
            let offset = out.count, raw = Data(name.utf8)
            var header = Data()
            header.put16(20); header.put16(0x0800); header.put16(packed.count == body.count ? 0 : 8)
            header.put16(0); header.put16(0x0021)
            header.put32(Self.crc(body)); header.put32(packed.count); header.put32(body.count); header.put16(raw.count); header.put16(0)
            out.put32(0x0403_4b50); out.append(header); out.append(raw); out.append(packed)
            directory.put32(0x0201_4b50); directory.put16(20); directory.append(header)
            directory.put16(0); directory.put16(0); directory.put16(0); directory.put32(0); directory.put32(offset)
            directory.append(raw)
        }
        let start = out.count
        guard start + directory.count < Int(UInt32.max), names.count < 65_535 else { throw Failure.tooLarge }
        out.append(directory)
        out.put32(0x0605_4b50); out.put32(0); out.put16(names.count); out.put16(names.count)
        out.put32(directory.count); out.put32(start); out.put16(0)
        return out
    }

    private static func crc(_ data: Data) -> Int {
        data.withUnsafeBytes { Int(crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, data.count)) }
    }
}
