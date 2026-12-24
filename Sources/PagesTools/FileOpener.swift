import AppKit
import PagesToolsCore
import UniformTypeIdentifiers

/// Opens an embedded file as a document of its own, in the app that normally opens its type.
@MainActor enum FileOpener {
    private static let folder = FileManager.default.temporaryDirectory.appending(path: "PagesTools Opened")
    enum Failure: LocalizedError {
        case unsupported(String), failed(String)
        var errorDescription: String? {
            switch self {
            case .unsupported(let name): "“\(name)” isn’t a PDF, image or recording, so it wasn’t opened."
            case .failed(let name): "“\(name)” couldn’t be opened."
            }
        }
    }

    /// Opens a copy, which can't be edited because changes to it wouldn't reach the document.
    static func open(_ data: Data?, named name: String) throws {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension), EmbeddedFile.types.contains(where: type.conforms) else { throw Failure.unsupported(name) }
        let place = folder.appending(path: UUID().uuidString), url = place.appending(path: name)
        guard let data else { throw Failure.failed(name) }
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        guard NSWorkspace.shared.open(url) else { throw Failure.failed(name) }
    }

    /// Copies from earlier days. Today's may still be open somewhere.
    static func removeOldCopies() {
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            if let made = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate, made < .now - 86_400 { try? FileManager.default.removeItem(at: old) }
        }
    }
}
