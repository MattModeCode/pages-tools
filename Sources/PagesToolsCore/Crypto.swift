import CommonCrypto
import Foundation

enum Crypto {
    static func pbkdf2(_ password: Data, salt: Data, rounds: Int, length: Int, prf: Int) -> Data {
        var key = Data(count: length)
        let status = key.withUnsafeMutableBytes { out in
            password.withUnsafeBytes { pw in
                salt.withUnsafeBytes { s in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), pw.bindMemory(to: CChar.self).baseAddress, password.count,
                        s.bindMemory(to: UInt8.self).baseAddress, salt.count, CCPseudoRandomAlgorithm(prf),
                        UInt32(rounds), out.bindMemory(to: UInt8.self).baseAddress, length)
                }
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 failed")
        return key
    }

    /// AES-CBC without padding. Returns nil if the input isn't a whole number of blocks.
    static func aesCBC(encrypt: Bool, key: Data, iv: Data, _ input: Data) -> Data? {
        guard input.count % kCCBlockSizeAES128 == 0, iv.count == kCCBlockSizeAES128 else { return nil }
        var output = Data(count: input.count)
        var moved = 0
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { bytes in
                key.withUnsafeBytes { k in
                    iv.withUnsafeBytes { v in
                        CCCrypt(
                            CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0,
                            k.baseAddress, key.count, v.baseAddress, bytes.baseAddress, input.count,
                            out.baseAddress, input.count, &moved)
                    }
                }
            }
        }
        return status == kCCSuccess ? output : nil
    }

    static func random(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "no random bytes")
        return data
    }
}

extension Data {
    func u16(_ at: Int) -> Int { Int(self[startIndex + at]) | Int(self[startIndex + at + 1]) << 8 }
    func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
    func slice(_ at: Int, _ count: Int) -> Data { Data(self[startIndex + at..<startIndex + at + count]) }
    mutating func put16(_ v: Int) { append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
    mutating func put32(_ v: Int) { put16(v & 0xffff); put16(v >> 16 & 0xffff) }
}
