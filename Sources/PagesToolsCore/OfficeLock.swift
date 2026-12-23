import CommonCrypto
import CryptoKit
import Foundation

/// Password protection for Word files (MS-OFFCRYPTO "agile" encryption, AES-256 and SHA-512).
enum OfficeLock {
    static func protect(_ document: Data, password: String) -> Data {
        let rounds = 100_000, keySalt = Crypto.random(16), passwordSalt = Crypto.random(16), secret = Crypto.random(32)
        func sha(_ parts: Data...) -> Data { var h = SHA512(); for p in parts { h.update(data: p) }; return Data(h.finalize()) }
        func little(_ v: Int) -> Data { var d = Data(); d.put32(v); return d }
        func padded(_ d: Data) -> Data { d + Data(count: (16 - d.count % 16) % 16) }
        func encrypt(_ d: Data, key: Data, iv: Data) -> Data { Crypto.aesCBC(encrypt: true, key: key, iv: iv, padded(d))! }

        var hash = sha(passwordSalt, password.data(using: .utf16LittleEndian)!)
        for i in 0..<rounds { hash = sha(little(i), hash) }
        func passwordKey(_ block: [UInt8]) -> Data { sha(hash, Data(block)).prefix(32) }
        let check = Crypto.random(16)
        let checkInput = encrypt(check, key: passwordKey([0xfe, 0xa7, 0xd2, 0x76, 0x3b, 0x4b, 0x9e, 0x79]), iv: passwordSalt)
        let checkHash = encrypt(sha(check), key: passwordKey([0xd7, 0xaa, 0x0f, 0x6d, 0x30, 0x61, 0x34, 0x4e]), iv: passwordSalt)
        let wrappedKey = encrypt(secret, key: passwordKey([0x14, 0x6e, 0x0b, 0xe7, 0xab, 0xac, 0xd0, 0xd6]), iv: passwordSalt)

        var package = little(document.count) + little(document.count >> 32)
        for (i, start) in stride(from: 0, to: document.count, by: 4096).enumerated() {
            package.append(encrypt(document.slice(start, min(4096, document.count - start)), key: secret, iv: sha(keySalt, little(i)).prefix(16)))
        }
        let macKey = Crypto.random(64)
        let mac = Data(HMAC<SHA512>.authenticationCode(for: package, using: SymmetricKey(data: macKey)))
        let wrappedMacKey = encrypt(macKey, key: secret, iv: sha(keySalt, Data([0x5f, 0xb2, 0xad, 0x01, 0x0c, 0xb9, 0xe1, 0xf6])).prefix(16))
        let wrappedMac = encrypt(mac, key: secret, iv: sha(keySalt, Data([0xa0, 0x67, 0x7f, 0x02, 0xb2, 0x2c, 0x84, 0x33])).prefix(16))

        func b(_ d: Data) -> String { d.base64EncodedString() }
        let shared = #"blockSize="16" keyBits="256" hashSize="64" cipherAlgorithm="AES" cipherChaining="ChainingModeCBC" hashAlgorithm="SHA512""#
        let xml = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>\r\n<encryption xmlns="http://schemas.microsoft.com/office/2006/encryption" xmlns:p="http://schemas.microsoft.com/office/2006/keyEncryptor/password" xmlns:c="http://schemas.microsoft.com/office/2006/keyEncryptor/certificate"><keyData saltSize="16" \(shared) saltValue="\(b(keySalt))"/><dataIntegrity encryptedHmacKey="\(b(wrappedMacKey))" encryptedHmacValue="\(b(wrappedMac))"/><keyEncryptors><keyEncryptor uri="http://schemas.microsoft.com/office/2006/keyEncryptor/password"><p:encryptedKey spinCount="\(rounds)" saltSize="16" \(shared) saltValue="\(b(passwordSalt))" encryptedVerifierHashInput="\(b(checkInput))" encryptedVerifierHashValue="\(b(checkHash))" encryptedKeyValue="\(b(wrappedKey))"/></keyEncryptor></keyEncryptors></encryption>
            """
        var info = Data(); info.put16(4); info.put16(4); info.put32(0x40); info.append(Data(xml.utf8))
        return CompoundFile.data(root: [dataSpaces, .stream("EncryptionInfo", info), .stream("EncryptedPackage", package)])
    }

    /// Fixed boilerplate that tells Office which transform protects which stream.
    private static var dataSpaces: CompoundFile.Node {
        func name(_ s: String) -> Data { var d = Data(); let u = s.data(using: .utf16LittleEndian)!; d.put32(u.count); d.append(u); d.append(Data(count: (4 - u.count % 4) % 4)); return d }
        func version() -> Data { var d = Data(); for _ in 0..<3 { d.put16(1); d.put16(0) }; return d }
        let space = "StrongEncryptionDataSpace", transform = "StrongEncryptionTransform"
        let entry = { () -> Data in var d = Data(); d.put32(1); d.put32(0); d.append(name("EncryptedPackage")); d.append(name(space)); return d }()
        var map = Data(); map.put32(8); map.put32(1); map.put32(entry.count + 4); map.append(entry)
        var definition = Data(); definition.put32(8); definition.put32(1); definition.append(name(transform))
        let identifier = name("{FF9A3F03-56EF-4613-BDD5-5A41C1D07246}")
        var primary = Data(); primary.put32(identifier.count + 8); primary.put32(1); primary.append(identifier)
        primary.append(name("Microsoft.Container.EncryptionTransform")); primary.append(version())
        primary.put32(0); primary.put32(0); primary.put32(0); primary.put32(4)
        return .storage("\u{6}DataSpaces", [
            .stream("Version", name("Microsoft.Container.DataSpaces") + version()),
            .stream("DataSpaceMap", map),
            .storage("DataSpaceInfo", [.stream(space, definition)]),
            .storage("TransformInfo", [.storage(transform, [.stream("\u{6}Primary", primary)])]),
        ])
    }
}
