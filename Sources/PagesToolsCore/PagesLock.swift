import CommonCrypto
import CryptoKit
import Foundation

/// Reads the password protection Pages puts on a document. Apple doesn't publish the format:
/// `.iwpv2` holds a PBKDF2 salt and a check block, `.iwph` the hint, and every other member is
/// one or more segments of IV + AES-128-CBC(random block, payload, padding) + HMAC-SHA1(payload).
public struct PagesLock {
    public enum Failure: LocalizedError {
        case wrongPassword, unknownFormat
        public var errorDescription: String? {
            switch self {
            case .wrongPassword: "The password is incorrect."
            case .unknownFormat: "This document uses a kind of password protection that only Pages can open."
            }
        }
    }

    private static let plainMembers: Set = ["Metadata/Properties.plist", "Metadata/DocumentIdentifier"]
    private static let fullSegment = 16 + 16 + 1_048_576 + 16 + 20

    private let archive: ZipArchive
    public let hint: String?

    /// nil when the document has no password.
    public init?(_ archive: ZipArchive) {
        guard archive[".iwpv2"] != nil else { return nil }
        self.archive = archive
        hint = archive[".iwph"].flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Returns the document as an ordinary, unprotected Pages file.
    public func unlock(_ password: String) throws -> Data {
        guard let check = archive[".iwpv2"], check.count >= 104, check.u16(0) == 2, check.u16(2) == 1 else {
            throw Failure.unknownFormat
        }
        let rounds = check.u32(4), salt = check.slice(8, 16), iv = check.slice(24, 16), block = check.slice(40, 64)
        guard (1...10_000_000).contains(rounds) else { throw Failure.unknownFormat }
        for text in Set([password.precomposedStringWithCanonicalMapping, password, password.decomposedStringWithCanonicalMapping].map { Data($0.utf8) }) {
            let key = Crypto.pbkdf2(text, salt: salt, rounds: rounds, length: 16, prf: kCCPRFHmacAlgSHA1)
            guard let plain = Crypto.aesCBC(encrypt: false, key: key, iv: iv, block),
                  Data(SHA256.hash(data: plain.prefix(32))) == plain.suffix(32) else { continue }
            return try decrypt(key: key, password: text)
        }
        throw Failure.wrongPassword
    }

    private func decrypt(key: Data, password: Data) throws -> Data {
        var out = ZipArchive()
        for name in archive.names where name != ".iwpv2" && name != ".iwph" {
            let raw = archive[name]!
            if Self.plainMembers.contains(name) { out[name] = raw; continue }
            if let whole = segment(raw, key: key, password: password) { out[name] = whole; continue }
            // Large members are split into 1 MiB segments.
            var body = Data(), at = 0
            while at < raw.count {
                let count = min(Self.fullSegment, raw.count - at)
                guard let part = segment(raw.slice(at, count), key: key, password: password) else { throw ZipArchive.Failure.damaged(name) }
                body.append(part)
                at += count
            }
            out[name] = body
        }
        return try out.data()
    }

    private func segment(_ raw: Data, key: Data, password: Data) -> Data? {
        guard raw.count >= 16 + 32 + 20,
              let plain = Crypto.aesCBC(encrypt: false, key: key, iv: raw.slice(0, 16), raw.slice(16, raw.count - 36)),
              let padding = plain.last, (1...16).contains(padding) else { return nil }
        let payload = plain.slice(16, plain.count - 16 - Int(padding))
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: payload, using: SymmetricKey(data: password))
        return Data(mac) == raw.suffix(20) ? payload : nil
    }
}
