import CommonCrypto
import CryptoKit
import Foundation

/// A Pages Tools project: the working Pages document, the embedded files, and how they relate.
/// It is a zip, or, when it has a password, that zip sealed with AES-256-GCM.
enum ProjectFile {
    static let documentName = "document.pages"
    private static let magic = Data("PTLOCK01".utf8)

    /// A key made from the password, so the password itself needn't be kept while a document is open.
    struct Key { let salt: Data; let key: SymmetricKey; let hint: String?
        static let rounds = 600_000
        init(password: String, hint: String?, salt: Data = Crypto.random(16), rounds: Int = Key.rounds) {
            self.salt = salt; self.hint = hint
            let text = Data(password.precomposedStringWithCanonicalMapping.utf8)
            key = SymmetricKey(data: Crypto.pbkdf2(text, salt: salt, rounds: rounds, length: 32, prf: kCCPRFHmacAlgSHA256))
        }
    }
    private struct Header: Codable { var salt: Data; var rounds: Int; var hint: String? }

    static func isLocked(_ data: Data) -> Bool { data.starts(with: magic) }
    static func hint(_ data: Data) -> String? { (try? split(data))?.0.hint }

    private static func split(_ data: Data) throws -> (Header, header: Data, body: Data) {
        guard data.count > magic.count + 4 else { throw ZipArchive.Failure.notAZip }
        let length = data.u32(magic.count), start = magic.count + 4
        guard length < 100_000, start + length <= data.count else { throw ZipArchive.Failure.damaged("header") }
        let raw = data.slice(start, length)
        return (try JSONDecoder().decode(Header.self, from: raw), raw, data.slice(start + length, data.count - start - length))
    }

    static func unlock(_ data: Data, password: String) throws -> (Data, Key) {
        let (header, raw, body) = try split(data)
        guard (1...10_000_000).contains(header.rounds) else { throw ZipArchive.Failure.damaged("header") }
        let key = Key(password: password, hint: header.hint, salt: header.salt, rounds: header.rounds)
        guard let box = try? AES.GCM.SealedBox(combined: body), let plain = try? AES.GCM.open(box, using: key.key, authenticating: raw) else { throw PagesLock.Failure.wrongPassword }
        return (plain, key)
    }

    static func lock(_ data: Data, with key: Key) throws -> Data {
        let header = try JSONEncoder().encode(Header(salt: key.salt, rounds: Key.rounds, hint: key.hint))
        var out = magic; out.put32(header.count); out.append(header)
        out.append(try AES.GCM.seal(data, using: key.key, authenticating: header).combined!)
        return out
    }

    static func pack(_ state: ProjectState, folder: URL) throws -> Data {
        var archive = ZipArchive()
        archive["project.json"] = try JSONEncoder().encode(state)
        archive[documentName] = try Data(contentsOf: folder.appending(path: documentName))
        for path in storedPaths(state) { archive["files/" + path] = try Data(contentsOf: folder.appending(path: "files/" + path)) }
        return try archive.data()
    }

    static func unpack(_ data: Data, into folder: URL) throws -> ProjectState {
        let archive = try ZipArchive(data)
        guard let json = archive["project.json"], let document = archive[documentName] else { throw ZipArchive.Failure.notAZip }
        let state = try JSONDecoder().decode(ProjectState.self, from: json)
        try document.write(to: folder.appending(path: documentName))
        for path in storedPaths(state) {
            // Names come from the file being opened, so none may point outside the folder.
            guard !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0.isEmpty }), let body = archive["files/" + path] else { throw ZipArchive.Failure.damaged(path) }
            let url = folder.appending(path: "files/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: url)
        }
        return state
    }

    static func storedPaths(_ state: ProjectState) -> [String] {
        state.files.flatMap { ["\($0.id)/\($0.name)"] + ($0.hasUnlockedCopy ? ["\($0.id)-unlocked/\($0.name)"] : []) } + Set(state.pages.map { "\($0.source)/source.pdf" }).sorted()
    }
}
