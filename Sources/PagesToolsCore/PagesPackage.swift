import Foundation

/// Pages can save a document as one file or as a folder. This reads either as one file.
public enum PagesPackage {
    public static func data(at url: URL) throws -> Data {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url]) }
        guard isFolder.boolValue else { return try Data(contentsOf: url) }
        var archive = ZipArchive()
        let base = url.resolvingSymlinksInPath().path + "/"
        for case let file as URL in FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) ?? .init() {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let name = String(file.resolvingSymlinksInPath().path.dropFirst(base.count))
            if name == "Index.zip" {
                let index = try ZipArchive(Data(contentsOf: file))
                for member in index.names { archive[member] = index[member] }
            } else { archive[name] = try Data(contentsOf: file) }
        }
        return try archive.data()
    }
}
