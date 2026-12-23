import AppKit
import Observation
import PDFKit

/// An image on a page: an icon, an imported PDF page, or an ordinary picture.
public struct PlacedImage: Identifiable, Equatable {
    public enum Role: Equatable { case file(String), importedPage(String), picture }
    public var id: String { "\(page)-\(index)" }
    public var page: Int
    var index: Int
    /// The description Pages has for it.
    var text = ""
    public var role: Role
    /// In the page's own coordinates, from the bottom left. Empty when it couldn't be located.
    public var frame: CGRect
    /// Inline images sit in the text, so they can't be moved or resized.
    public var isInline: Bool
    public var name: String
}

/// A paragraph being edited on the page.
public struct EditableParagraph {
    let target: TextTarget
    let range: Range<Int>
    public let page: Int
    public let text: String
    public let styles: [TextStyle]
    /// Where the paragraph is now, and how wide it may grow.
    public let frame: CGRect
    public let lineHeight: CGFloat
    /// The height of the first line's characters, without the space between lines.
    public let characterHeight: CGFloat
    public let alignment: NSTextAlignment
    /// Where the click landed, in Unicode scalars from the start of the paragraph.
    public let caret: Int
    /// Objects on the page that the text runs around.
    public let obstacles: [Obstacle]

    public struct Obstacle: Equatable {
        public let object: CGRect
        /// The object and the space around it that has no text.
        public let space: CGRect
    }
}

public struct TextMatch: Equatable { let target: TextTarget; let range: Range<Int>; public let page: Int }

/// One open document: a private working copy that Pages edits, plus everything Pages Tools adds to it.
@MainActor @Observable
public final class DocumentSession {
    public enum Phase: Equatable {
        case opening
        case locked(hint: String?, wrong: Bool)
        case ready
        case failed(String)
    }

    public private(set) var phase = Phase.opening
    public private(set) var state = ProjectState()
    public private(set) var pdf: PDFDocument?
    public private(set) var images: [PlacedImage] = []
    /// What is being done right now, for the progress indicator.
    public private(set) var activity: String?
    /// Goes up each time the page view should be redrawn.
    public private(set) var revision = 0
    public private(set) var hasPassword = false
    public var problem: String?

    /// The name to go by. Without one, it is the name the project was last opened with.
    public var givenTitle: String?
    public var title: String { givenTitle ?? state.title ?? "Untitled" }
    /// Called once the document can be shown.
    @ObservationIgnored public var onOpen: (() -> Void)?
    @ObservationIgnored public weak var undoManager: UndoManager?
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored let folder: URL
    @ObservationIgnored let document: URL
    @ObservationIgnored private var source: Data
    @ObservationIgnored private let isProject: Bool
    @ObservationIgnored var bridge: PagesBridge
    @ObservationIgnored private(set) var snapshot = PagesSnapshot()
    @ObservationIgnored private var body: [Unicode.Scalar] = []
    @ObservationIgnored private var key: ProjectFile.Key?
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var maps: [Int: PageText] = [:]
    @ObservationIgnored private var previews: [String: CGImage] = [:]
    @ObservationIgnored private var isEditingInPages = false

    public static let workRoot = FileManager.default.temporaryDirectory.appending(path: "PagesTools", directoryHint: .isDirectory)

    /// `data` is a Pages document or a Pages Tools project.
    public init(data: Data, title: String?, isProject: Bool) throws {
        _ = Self.officeFonts
        givenTitle = title
        self.isProject = isProject
        source = data
        folder = Self.workRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        // Unlocked copies live here, so nobody else on this Mac may look inside.
        try FileManager.default.createDirectory(at: folder.appending(path: "files"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Self.workRoot.path)
        let safe = (title ?? "Untitled").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        document = folder.appending(path: "\(String(safe.prefix(120))) – Pages Tools.pages")
        bridge = PagesBridge(file: document)
    }

    /// Removes working copies left by a crash. Call before opening anything: what is there now is what goes.
    public static func removeLeftovers() -> Task<Void, Never> {
        guard let old = try? FileManager.default.contentsOfDirectory(at: workRoot, includingPropertiesForKeys: nil), !old.isEmpty else { return Task {} }
        return Task {
            if NSRunningApplication.runningApplications(withBundleIdentifier: PagesBridge.appID ?? "").isEmpty == false {
                _ = try? await PagesBridge.run("""
                    repeat with d in (get documents)
                        try
                            if (POSIX path of ((file of d) as alias)) starts with (item 1 of argv) then close d saving no
                        end try
                    end repeat
                    """, [PagesBridge.realPath(workRoot)], seconds: 20)
            }
            for url in old { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Pages can use the fonts inside Microsoft's apps. Text edited here should look the same.
    private static let officeFonts: Void = {
        for app in ["Word", "Excel", "PowerPoint"] {
            let folder = URL(filePath: "/Applications/Microsoft \(app).app/Contents/Resources/DFonts")
            guard let fonts = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil), !fonts.isEmpty else { continue }
            CTFontManagerRegisterFontURLs(fonts as CFArray, .process, true, nil)
            return
        }
    }()

    // MARK: Opening

    public func start() async {
        do {
            if isProject {
                if ProjectFile.isLocked(source) { phase = .locked(hint: ProjectFile.hint(source), wrong: false); return }
                state = try ProjectFile.unpack(source, document: document, folder: folder)
            } else {
                let archive = try ZipArchive(source)
                if let lock = PagesLock(archive) { phase = .locked(hint: lock.hint, wrong: false); return }
                guard archive.names.contains(where: { $0.hasSuffix(".iwa") || $0 == "Index.zip" || $0 == "index.xml" }) else { throw ZipArchive.Failure.notAZip }
                try source.write(to: document)
            }
            try await finishOpening()
        } catch { fail(error) }
    }

    public func unlock(_ password: String) async {
        guard case .locked(let hint, _) = phase else { return }
        phase = .opening
        do {
            let source = source, isProject = isProject
            if isProject {
                let (plain, key) = try await Task.detached { try ProjectFile.unlock(source, password: password) }.value
                state = try ProjectFile.unpack(plain, document: document, folder: folder)
                self.key = key
            } else {
                do {
                    let plain = try await Task.detached { try PagesLock(ZipArchive(source))!.unlock(password) }.value
                    try plain.write(to: document)
                } catch PagesLock.Failure.unknownFormat {
                    // A newer kind of protection: let Pages ask for the password, then take it off the working copy.
                    try source.write(to: document)
                    try await bridge.open(showPages: true)
                    try await bridge.removePassword(password)
                    await bridge.close()
                }
                key = await Task.detached { ProjectFile.Key(password: password, hint: hint) }.value
            }
            hasPassword = true
            try await finishOpening()
        } catch PagesLock.Failure.wrongPassword { phase = .locked(hint: hint, wrong: true) } catch { fail(error) }
    }

    /// Tries again after something outside the app was put right, such as permission to control Pages.
    public func retry() async { phase = .opening; await start() }

    private func finishOpening() async throws {
        try await bridge.open()
        try await refresh()
        try await settle()
        state.title = title
        source = Data()
        phase = .ready
        onOpen?()
    }

    private func fail(_ error: Error) { phase = .failed(error.localizedDescription) }

    /// Closes the working copy in Pages and deletes it.
    public func close() async {
        await tail?.value
        await bridge.close()
        // Pages keeps earlier versions of files it saves; these must not outlive the document.
        try? NSFileVersion.removeOtherVersionsOfItem(at: document)
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Changes

    private struct Checkpoint { let document: URL; let state: ProjectState }
    /// How the project was before the change that is being made, so that it can be saved at any time.
    private var stable: Checkpoint?

    private func checkpoint() throws -> Checkpoint {
        let url = folder.appending(path: "undo-\(UUID().uuidString).pages")
        try FileManager.default.copyItem(at: document, to: url)
        return Checkpoint(document: url, state: state)
    }

    /// Runs one change after any that are still going, keeps the page view in step, and makes it undoable.
    /// If it fails, the document goes back to how it was.
    @discardableResult
    func change<T>(_ name: String, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task { @MainActor () throws -> T in
            await previous?.value
            activity = name
            defer { activity = nil; stable = nil }
            let before = try checkpoint()
            stable = Checkpoint(document: before.document, state: used)
            do {
                let value: T
                do { value = try await work() } catch PagesError.notOpen {
                    // Someone closed the working copy in Pages. Nothing was changed, so open it and try again.
                    try await bridge.open()
                    try await refresh()
                    value = try await work()
                }
                try await refresh()
                try await settle()
                registerUndo(name, before)
                onChange?()
                return value
            } catch {
                do { try await restore(before) } catch { fail(error) }
                throw error
            }
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    /// Like `change`, but reports a failure to the person instead of the caller.
    public func attempt(_ work: () async throws -> Void) async {
        do { try await work() } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    private func registerUndo(_ name: String, _ before: Checkpoint) {
        undoManager?.registerUndo(withTarget: self) { session in session.undo(name, to: before) }
        undoManager?.setActionName(name)
    }

    private func undo(_ name: String, to target: Checkpoint) {
        // The opposite step has to be registered now, while the undo manager knows which way it is going.
        let slot = CheckpointSlot()
        undoManager?.registerUndo(withTarget: self) { session in if let other = slot.value { session.undo(name, to: other) } }
        undoManager?.setActionName(name)
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            activity = name
            defer { activity = nil; stable = nil }
            do {
                let now = try checkpoint()
                slot.value = now; stable = Checkpoint(document: now.document, state: used)
                try await restore(target)
                onChange?()
            } catch { fail(error) }
        }
    }
    private final class CheckpointSlot { var value: Checkpoint? }

    private func restore(_ point: Checkpoint) async throws {
        await bridge.close()
        try? FileManager.default.removeItem(at: document)
        try FileManager.default.copyItem(at: point.document, to: document)
        state = point.state
        try await bridge.open()
        try await refresh()
    }

    /// Waits until every change has finished.
    public func settleChanges() async { await tail?.value }

    /// Saves the working copy, exports it, and works out where everything is.
    func refresh() async throws {
        let url = folder.appending(path: "preview-\(UUID().uuidString).pdf")
        try await bridge.save()
        async let taken = bridge.snapshot()
        try await bridge.export(to: url, word: false)
        var snap = try await taken
        let floating = try IWA.floating(in: ZipArchive(Data(contentsOf: document)))
        snap.images = Self.fill(snap.images, from: floating.filter(\.isImage)); snap.shapes = Self.fill(snap.shapes, from: floating.filter { !$0.isImage })
        let data = try Data(contentsOf: url)
        try? FileManager.default.removeItem(at: url)
        guard let pdf = PDFDocument(data: data) else { throw PagesError.script("Pages couldn’t show the document.") }
        snapshot = snap
        body = Array(snap.body.unicodeScalars)
        maps = [:]
        images = Self.locate(snap, in: pdf)
        self.pdf = pdf
        revision += 1
    }

    private static func token(_ prefix: String, in text: String) -> String? {
        guard let start = text.range(of: "[\(prefix)-", options: .backwards), let end = text.range(of: "]", range: start.upperBound..<text.endIndex) else { return nil }
        let id = String(text[start.upperBound..<end.lowerBound])
        return id.count == 8 && id.allSatisfy(\.isHexDigit) ? id : nil
    }

    /// Gives a frame to the items Pages gave none, which are on pages it hasn't laid out. What is still
    /// without one is in a line of text.
    static func fill(_ items: [PagesSnapshot.Item], from floating: [IWA.Floating]) -> [PagesSnapshot.Item] {
        var items = items
        for (key, group) in Dictionary(grouping: items.indices, by: { [String(items[$0].page), items[$0].text] }) {
            var frames = floating.filter { [String($0.page), $0.text] == key }.map(\.frame)
            for i in group where items[i].frame.width > 0 { if let known = frames.firstIndex(where: { near($0, items[i].frame) }) { frames.remove(at: known) } }
            for (i, frame) in zip(group.filter { items[$0].frame.width == 0 }, frames) { items[i].frame = frame }
        }
        return items
    }
    private static func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.midX - b.midX) < 4 && abs(a.midY - b.midY) < 4 }

    /// Runs `work` with images that can be found by their description alone. Where a picture's description is
    /// missing or shared, which one is which can't be known from Pages' list, so each gets its own for a moment.
    private func named(_ images: [PlacedImage], _ work: ([PlacedImage]) async throws -> Void) async throws {
        func same(_ a: (page: Int, text: String), _ b: (page: Int, text: String)) -> Bool { a.page == b.page && a.text.caseInsensitiveCompare(b.text) == .orderedSame }
        let unclear = snapshot.images.filter { item in
            images.contains { same(($0.page, $0.text), (item.page, item.text)) } && (item.text.isEmpty || snapshot.images.filter { same(($0.page, $0.text), (item.page, item.text)) }.count > 1)
        }
        guard !unclear.isEmpty else { return try await work(images) }
        let marked = unclear.map { (item: $0, mark: EmbeddedFile.newID()) }, url = folder.appending(path: "marked-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        for (item, mark) in marked { try await bridge.describe(page: item.page, index: item.index, mark) }
        try await bridge.export(to: url, word: false)
        let figures = PDFDocument(url: url).map(PageMap.figures) ?? []
        try await work(images.map { image in
            guard unclear.contains(where: { same(($0.page, $0.text), (image.page, image.text)) }) else { return image }
            guard let (item, mark) = marked.first(where: { marked in figures.contains { $0.alt == marked.mark && $0.page == image.page && Self.near($0.rect, image.frame) } }) else {
                throw PagesError.script("Pages Tools couldn’t tell “\(image.name)” apart from another picture on page \(image.page + 1). Give it a description in Pages and try again.")
            }
            var image = image
            image.text = mark
            if item.text.isEmpty { image.name = item.fileName }
            return image
        })
        for (item, mark) in marked { try await bridge.describe(page: item.page, mark, as: item.text) }
    }

    static func locate(_ snap: PagesSnapshot, in pdf: PDFDocument) -> [PlacedImage] {
        var figures = PageMap.figures(in: pdf)
        func take(_ page: Int, _ fits: (PageMap.Figure) -> Bool) -> CGRect? {
            figures.firstIndex { $0.page == page && fits($0) }.map { figures.remove(at: $0).rect }
        }
        var out = snap.images.map { item in
            let height = pdf.page(at: item.page)?.bounds(for: .mediaBox).height ?? 0
            let role: PlacedImage.Role = token("PT", in: item.text).map { .file($0) } ?? token("PP", in: item.text).map { .importedPage($0) } ?? .picture
            let frame = CGRect(x: item.frame.minX, y: height - item.frame.maxY, width: item.frame.width, height: item.frame.height)
            return PlacedImage(page: item.page, index: item.index, text: item.text, role: role, frame: frame, isInline: item.frame.width == 0,
                               name: item.text.isEmpty ? item.fileName : item.text.replacingOccurrences(of: #" ?\[P[TP]-[0-9a-f]{8}\]"#, with: "", options: .regularExpression))
        }
        // Images with a tag or a known position claim their figures first; what is left belongs to inline images, in order.
        for (i, item) in snap.images.enumerated() {
            if out[i].role != .picture { if let rect = take(item.page, { $0.alt == item.text }) { out[i].frame = rect } }
            else if !out[i].isInline {
                let frame = out[i].frame
                _ = take(item.page) { near($0.rect, frame) }
            }
        }
        for i in out.indices where out[i].isInline && out[i].frame.width == 0 { if let rect = take(out[i].page, { _ in true }) { out[i].frame = rect } }
        return out
    }

    public func pageSize(_ page: Int) -> CGSize { pdf?.page(at: page)?.bounds(for: .mediaBox).size ?? CGSize(width: 612, height: 792) }
    public var pageCount: Int { pdf?.pageCount ?? 0 }
    private func pageStart(_ page: Int) -> Int { snapshot.pageCounts.prefix(page).reduce(0, +) }
    private func page(ofOffset offset: Int) -> Int {
        var end = 0
        for (i, count) in snapshot.pageCounts.enumerated() { end += count; if offset < end { return i } }
        return max(0, snapshot.pageCounts.count - 1)
    }

    /// Puts right anything the last change threw off: imported pages that no longer sit on their own
    /// page, and contents lines whose names or page numbers are out of date.
    private func settle() async throws {
        for _ in 0..<3 {
            let moved = try await realignImportedPages(), updated = try await updateContents()
            if !moved, !updated { return }
            try await refresh()
        }
    }

    // MARK: Embedded files

    public func file(_ id: String) -> EmbeddedFile? { state.files.first { $0.id == id } }
    public func url(of file: EmbeddedFile) -> URL { folder.appending(path: "files/\(file.id)/\(file.name)") }
    func readableURL(of file: EmbeddedFile) -> URL { file.hasUnlockedCopy ? folder.appending(path: "files/\(file.id)-unlocked/\(file.name)") : url(of: file) }
    public func previewURL(of file: EmbeddedFile) -> URL { readableURL(of: file) }

    public func preview(of file: EmbeddedFile) -> CGImage? {
        if let known = previews[file.id] { return known }
        let image = IconArtwork.preview(readableURL(of: file), kind: file.kind)
        previews[file.id] = image
        return image
    }

    /// Icons in reading order, with their files.
    public var icons: [PlacedImage] {
        images.filter { if case .file = $0.role { true } else { false } }
            .sorted { ($0.page, -$0.frame.maxY, $0.frame.minX) < ($1.page, -$1.frame.maxY, $1.frame.minX) }
    }

    /// Icons that have lost their file, and pictures described as a file that could be embedded.
    public var unmatched: [PlacedImage] {
        images.filter { image in
            switch image.role {
            case .file(let id): return file(id) == nil
            case .importedPage: return false
            case .picture:
                let kind = EmbeddedFile.kind(of: URL(filePath: "/" + image.name.trimmingCharacters(in: .whitespaces)))
                return kind == .pdf || kind == .audio
            }
        }
    }

    public enum AddFailure: LocalizedError {
        case unsupported(String), needsPassword(URL), wrongPassword, damaged(String)
        public var errorDescription: String? {
            switch self {
            case .unsupported(let name): "“\(name)” isn’t a PDF, an image or an audio file."
            case .needsPassword(let url): "“\(url.lastPathComponent)” is locked."
            case .wrongPassword: "The password is incorrect."
            case .damaged(let name): "“\(name)” couldn’t be opened. It may be damaged."
            }
        }
    }

    /// Copies a file into the project's folder. It isn't part of the document until an icon uses it.
    public func add(_ source: URL, password: String? = nil) async throws -> EmbeddedFile {
        guard let kind = EmbeddedFile.kind(of: source) else { throw AddFailure.unsupported(source.lastPathComponent) }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var unlocked: Data?
        if kind == .pdf {
            guard let pdf = PDFDocument(url: source) else { throw AddFailure.damaged(source.lastPathComponent) }
            if pdf.isLocked {
                guard let password else { throw AddFailure.needsPassword(source) }
                unlocked = try Self.unlockedCopy(pdf, password: password)
            }
        }
        let id = EmbeddedFile.newID(), home = folder.appending(path: "files/\(id)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let copy = home.appending(path: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        if let unlocked {
            let other = folder.appending(path: "files/\(id)-unlocked")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            try unlocked.write(to: other.appending(path: source.lastPathComponent))
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? Int) ?? 0
        return EmbeddedFile(id: id, name: source.lastPathComponent, label: source.lastPathComponent, kind: kind, size: size,
                            duration: kind == .audio ? await IconArtwork.duration(copy) : nil, showsThumbnail: kind == .image, hasUnlockedCopy: unlocked != nil)
    }

    static func unlockedCopy(_ pdf: PDFDocument, password: String) throws -> Data {
        guard pdf.unlock(withPassword: password) else { throw AddFailure.wrongPassword }
        // Writing the unlocked document out directly would keep its protection, so its pages are moved to a new one.
        let plain = PDFDocument()
        for i in 0..<pdf.pageCount { if let page = pdf.page(at: i)?.copy() as? PDFPage { plain.insert(page, at: plain.pageCount) } }
        guard plain.pageCount == pdf.pageCount, let data = plain.dataRepresentation() else { throw AddFailure.damaged("") }
        return data
    }

    func artwork(for file: EmbeddedFile, aspect: CGFloat? = nil) throws -> URL {
        guard let png = IconArtwork.png(for: file, preview: file.showsThumbnail ? preview(of: file) : nil, aspect: aspect) else { throw PagesError.script("The icon couldn’t be drawn.") }
        // Pages remembers images by path, so every version gets its own.
        let url = folder.appending(path: "icon-\(EmbeddedFile.newID()).png")
        try png.write(to: url)
        return url
    }

    public static let iconWidth: CGFloat = 72
    public static var iconSize: CGSize { CGSize(width: iconWidth, height: iconWidth * IconArtwork.size.height / IconArtwork.size.width) }

    /// Adds icons at points measured from the bottom left of each page. `newPages` blank pages are added at the end first.
    public func embed(_ items: [(file: EmbeddedFile, page: Int, centre: CGPoint)], newPages: Int = 0) async throws {
        try await change(items.count == 1 ? "Embed File" : "Embed Files") { [self] in
            if newPages > 0 {
                if snapshot.hasBody { try await bridge.apply(TextEdit.ops(text: body, range: body.count..<body.count, old: [], new: Array(repeating: "\u{0c}", count: newPages), styles: []), to: .body) }
                else { for _ in 0..<newPages { try await bridge.addPage() } }
            }
            for item in items {
                let page = pageSize(item.page), size = Self.iconSize
                let x = min(max(0, item.centre.x - size.width / 2), page.width - size.width), y = min(max(0, page.height - item.centre.y - size.height / 2), page.height - size.height)
                state.files.append(item.file)
                try await bridge.addImage(artwork(for: item.file), page: item.page, frame: CGRect(origin: CGPoint(x: x, y: y), size: size), description: item.file.description)
            }
        }
    }

    /// Turns an existing picture, or an icon that lost its file, into an icon for `file`.
    public func replace(_ image: PlacedImage, with file: EmbeddedFile) async throws {
        try await change(image.role == .picture ? "Replace with File Icon" : "Replace File") { [self] in
            state.files.append(file)
            try await named([image]) { try await swap($0[0], to: file) }
            // An entry in the contents list carries over to the new file.
            guard case .file(let old) = image.role, let i = state.contents?.fileIDs.firstIndex(of: old) else { return }
            state.contents?.fileIDs[i] = file.id
            for line in contentsLines() where line.entry == .file(old) {
                let code = Array(ContentsText.code(.file(file.id)).unicodeScalars)
                try await bridge.apply(TextEdit.ops(text: body, range: line.range.lowerBound..<line.range.lowerBound + code.count, old: [], new: code, styles: []), to: .body)
            }
        }
    }

    private func swap(_ image: PlacedImage, to file: EmbeddedFile) async throws {
        let aspect = image.frame.height > 0 ? image.frame.width / image.frame.height : nil
        try await bridge.replaceImage(page: image.page, image.text, with: artwork(for: file, aspect: aspect), description: file.description)
    }

    /// Gives unmatched icons their files, by name. Returns the files nothing was waiting for.
    public func match(_ urls: [URL]) async throws -> [URL] {
        func pair(_ images: [PlacedImage]) -> [(image: PlacedImage, url: URL)] {
            var waiting = images
            return urls.compactMap { url in
                let name = url.lastPathComponent.lowercased(), stem = url.deletingPathExtension().lastPathComponent.lowercased()
                return (waiting.firstIndex { $0.name.lowercased() == name } ?? waiting.firstIndex { ($0.name.lowercased() as NSString).deletingPathExtension == stem }).map { (waiting.remove(at: $0), url) }
            }
        }
        let used = pair(unmatched).map(\.url)
        guard !used.isEmpty else { return urls }
        var files: [URL: EmbeddedFile] = [:]
        for url in used { files[url] = try await add(url) }
        try await change("Match Files") { [self] in
            // Paired again, because which picture has which name is only certain now.
            try await named(unmatched) { for (image, url) in pair($0) { if let file = files[url] { state.files.append(file); try await swap(image, to: file) } } }
        }
        return urls.filter { !used.contains($0) }
    }

    public func update(_ file: EmbeddedFile, name: String) async throws {
        try await change(name) { [self] in
            guard let i = state.files.firstIndex(where: { $0.id == file.id }) else { return }
            state.files[i] = file
            try await named(images.filter { $0.role == .file(file.id) }) { for image in $0 { try await swap(image, to: file) } }
        }
    }

    /// `frame` is in page coordinates, from the bottom left.
    public func move(_ image: PlacedImage, to frame: CGRect, name: String = "Move Icon") async throws {
        guard !image.isInline else { return }
        try await change(name) { [self] in
            try await named([image]) { try await bridge.setFrame(page: image.page, $0[0].text, flip(frame, image.page)) }
        }
    }

    /// Moves an icon to another page. Pages can't do that by script, so it is added there and removed here.
    public func move(_ image: PlacedImage, toPage page: Int, centre: CGPoint) async throws {
        guard case .file(let id) = image.role, let file = file(id) else { return }
        try await change("Move Icon") { [self] in
            let size = pageSize(page), width = image.frame.width, height = image.frame.height
            let origin = CGPoint(x: min(max(0, centre.x - width / 2), size.width - width), y: min(max(0, size.height - centre.y - height / 2), size.height - height))
            try await named([image]) { try await bridge.deleteImage(page: image.page, $0[0].text) }
            try await bridge.addImage(artwork(for: file, aspect: height > 0 ? width / height : nil), page: page, frame: CGRect(origin: origin, size: image.frame.size), description: file.description)
        }
    }

    public func remove(_ image: PlacedImage) async throws {
        if case .importedPage(let id) = image.role { return try await removeImportedPages([id]) }
        try await change("Delete") { [self] in try await named([image]) { try await bridge.deleteImage(page: image.page, $0[0].text) } }
    }

    /// The files that have an icon. Others are only kept so that removing an icon can be undone.
    public var usedFiles: [EmbeddedFile] {
        var seen = Set<String>()
        return icons.compactMap { if case .file(let id) = $0.role, seen.insert(id).inserted { file(id) } else { nil } }
    }

    // MARK: Text

    private struct PageText { var characters: [(Int, Unicode.Scalar)]; var bounds: [Int: CGRect]; var body: [Int?] }

    private func pageText(_ number: Int) -> PageText? {
        if let known = maps[number] { return known }
        guard let page = pdf?.page(at: number) else { return nil }
        let (characters, bounds) = PageMap.characters(on: page)
        let boxes = snapshot.shapes.filter { $0.page == number }.map { flip($0.frame, number) }
        let outside = boxes.isEmpty ? characters : characters.filter { c in !boxes.contains { box in bounds[c.0].map { box.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false } }
        let start = pageStart(number), count = snapshot.pageCounts.indices.contains(number) ? snapshot.pageCounts[number] : 0
        let text = snapshot.hasBody && start + count <= body.count ? PageMap.align(Array(body[start..<start + count]), with: outside) : []
        let map = PageText(characters: characters, bounds: bounds, body: text)
        maps[number] = map
        return map
    }

    private func flip(_ frame: CGRect, _ page: Int) -> CGRect { CGRect(x: frame.minX, y: pageSize(page).height - frame.maxY, width: frame.width, height: frame.height) }

    /// Text boxes have no description to tell them apart by, so for boxes that say the same, Pages has to say
    /// which one is where. It only knows that for a page it has laid out, which adding something to it does.
    private func index(of box: PagesSnapshot.Item) async throws -> Int {
        guard snapshot.shapes.filter({ $0.page == box.page && $0.text == box.text }).count > 1 else { return box.index }
        try await bridge.layOut(page: box.page)
        guard let found = try await bridge.snapshot().shapes.first(where: { $0.page == box.page && $0.text == box.text && Self.near($0.frame, box.frame) }) else {
            throw PagesError.script("Pages Tools couldn’t tell this text box apart from another one on the page. Use Edit in Pages for it.")
        }
        return found.index
    }

    /// The paragraph under a point on the page, ready to edit. nil if the page has no text to edit there.
    public func paragraph(at point: CGPoint, page number: Int) async throws -> EditableParagraph? {
        await settleChanges()
        guard let map = pageText(number) else { return nil }
        let target: TextTarget, text: [Unicode.Scalar], offset: Int, places: [Int?], column: ClosedRange<CGFloat>
        if let box = snapshot.shapes.last(where: { $0.page == number && flip($0.frame, number).contains(point) }) {
            let frame = flip(box.frame, number)
            target = .shape(page: number, index: try await index(of: box)); text = Array(box.text.unicodeScalars); offset = 0
            places = PageMap.align(text, with: map.characters.filter { c in map.bounds[c.0].map { frame.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false })
            column = frame.minX + 4...max(frame.minX + 5, frame.maxX - 4)
        } else {
            guard snapshot.hasBody else { return nil }
            target = .body; text = body; offset = pageStart(number); places = map.body
            let all = places.compactMap { $0.flatMap { map.bounds[$0] } }, width = pageSize(number).width
            let left = all.map(\.minX).min() ?? 72, right = max(all.map(\.maxX).max() ?? 0, width - left)
            column = left...max(left + 40, right)
        }
        // Text that belongs to neither, such as a header or a table, can only be changed in Pages.
        let known = Set(places.compactMap { $0 })
        if map.bounds.contains(where: { !known.contains($0.key) && $0.value.contains(point) }) { return nil }
        // The nearest character: first by line, then along it.
        var best: (index: Int, distance: CGFloat, after: Bool)?
        for (i, place) in places.enumerated() {
            guard let box = place.flatMap({ map.bounds[$0] }) else { continue }
            let dy = max(box.minY - point.y, point.y - box.maxY, 0), dx = max(box.minX - point.x, point.x - box.maxX, 0), distance = dy * 1000 + dx
            if distance < (best?.distance ?? .infinity) { best = (i, distance, point.x > box.midX) }
        }
        var index = best.map { offset + $0.index + ($0.after ? 1 : 0) } ?? offset
        // Clicking well below the last line, or on a page with no text, goes to the end of the page's text.
        if best == nil { index = min(offset + (target == .body ? max(0, snapshot.pageCounts[safe: number] ?? 0) : text.count), text.count) }
        let range = TextEdit.paragraph(in: text, at: index)
        let boxes = range.compactMap { i in places[safe: i - offset].flatMap { $0 }.flatMap { map.bounds[$0] } }
        let styles = try await bridge.styles(target, range.isEmpty ? (range.lowerBound < text.count ? range.lowerBound..<range.lowerBound + 1 : max(0, range.lowerBound - 1)..<range.lowerBound) : range, of: text)
        if !range.isEmpty, styles.count != range.count { throw PagesError.script("Pages couldn’t describe this paragraph. Use Edit in Pages for it.") }

        // Group character boxes into lines to learn the spacing and alignment.
        let lines = Self.lines(of: boxes)
        let size = styles.map(\.size).max() ?? 11, gaps = zip(lines, lines.dropFirst()).map { $0.maxY - $1.maxY }.filter { $0 > 0 }.sorted()
        let lineHeight = gaps.isEmpty ? CGFloat(size) * 1.2 : gaps[gaps.count / 2]
        let obstacles = Self.obstacles(target == .body ? objects(on: number) : [], among: places.compactMap { $0.flatMap { map.bounds[$0] } }, column: column, lineHeight: lineHeight)
        var alignment = NSTextAlignment.left
        if let first = lines.first(where: { line in !obstacles.contains { $0.space.minY < line.maxY && $0.space.maxY > line.minY } }) {
            let left = first.minX - column.lowerBound, right = column.upperBound - first.maxX
            if left > 12, abs(left - right) < 8 { alignment = .center } else if left > 12, right < 4 { alignment = .right }
        }
        var frame = lines.reduce(CGRect.null) { $0.union($1) }
        if frame.isNull {
            // An empty paragraph goes below the text before it.
            let above = (0..<max(0, range.lowerBound - offset)).reversed().lazy.compactMap { places[safe: $0].flatMap { $0 }.flatMap { map.bounds[$0] } }.first
            let top = above.map { $0.minY - 4 } ?? (pageSize(number).height - 72)
            frame = CGRect(x: column.lowerBound, y: top - lineHeight, width: 1, height: lineHeight)
        }
        let left = alignment == .left ? frame.minX : column.lowerBound, right = lines.count > 1 && alignment == .left ? max(frame.maxX, column.upperBound) : column.upperBound
        return EditableParagraph(target: target, range: range, page: number, text: TextEdit.string(Array(text[range])), styles: styles,
                                 frame: CGRect(x: left, y: frame.minY, width: max(40, right - left), height: frame.height), lineHeight: lineHeight, characterHeight: lines.first?.height ?? lineHeight, alignment: alignment,
                                 caret: min(max(0, index - range.lowerBound), range.count), obstacles: obstacles)
    }

    /// What body text may have to run around. Imported pages aren't in the way.
    private func objects(on number: Int) -> [CGRect] {
        images.filter { image in if case .importedPage = image.role { false } else { !image.isInline && image.page == number } }.map(\.frame) + snapshot.shapes.filter { $0.page == number }.map { flip($0.frame, number) }
    }
    /// The space Pages leaves around an object unless told otherwise.
    private static let wrapMargin = 12.0

    /// Learns from the text on the page how it runs around each object: on both sides, on one, or only above and below.
    static func obstacles(_ objects: [CGRect], among boxes: [CGRect], column: ClosedRange<CGFloat>, lineHeight: CGFloat) -> [EditableParagraph.Obstacle] {
        // Pages' own distance, when nothing nearer shows that the document uses less.
        let margin = wrapMargin
        return objects.filter { object in !object.isEmpty && object.maxX > column.lowerBound && object.minX < column.upperBound && !boxes.contains { object.contains(CGPoint(x: $0.midX, y: $0.midY)) } }.map { object in
            let beside = boxes.filter { $0.midY > object.minY && $0.midY < object.maxY }, overlapping = boxes.filter { $0.midX > object.minX && $0.midX < object.maxX }
            let left = beside.filter { $0.midX < object.midX }.map(\.maxX).max().map { max($0, object.minX - margin) } ?? column.lowerBound - 1000
            let right = beside.filter { $0.midX > object.midX }.map(\.minX).min().map { min($0, object.maxX + margin) } ?? column.upperBound + 1000
            let top = min(object.maxY + margin, overlapping.filter { $0.midY > object.midY }.map(\.minY).min() ?? .infinity)
            let bottom = max(object.minY - margin, overlapping.filter { $0.midY < object.midY }.map { $0.minY + lineHeight }.max() ?? -.infinity)
            return .init(object: object, space: CGRect(x: left, y: min(bottom, top - 1), width: max(1, right - left), height: max(1, top - bottom)))
        }
    }

    private func text(_ target: TextTarget) -> [Unicode.Scalar] {
        switch target {
        case .body: body
        case .shape(let page, let index): Array(snapshot.shapes.first { $0.page == page && $0.index == index }?.text.unicodeScalars ?? "".unicodeScalars)
        }
    }

    public func commit(_ paragraph: EditableParagraph, text new: String, styles: [TextStyle]) async throws {
        let scalars = Array(new.unicodeScalars)
        guard new != paragraph.text || styles != paragraph.styles else { return }
        try await change("Typing") { [self] in
            let old = text(paragraph.target)
            guard paragraph.range.upperBound <= old.count, TextEdit.string(Array(old[paragraph.range])) == paragraph.text else {
                throw PagesError.script("The text changed in Pages while you were editing it here, so your last edit wasn’t applied.")
            }
            let before = paragraph.range.isEmpty ? [] : paragraph.styles
            try await bridge.apply(TextEdit.ops(text: old, range: paragraph.range, old: before, new: scalars, styles: styles), to: paragraph.target)
        }
    }

    public func find(_ query: String, matchCase: Bool = false) -> [TextMatch] {
        guard !query.isEmpty else { return [] }
        var out: [TextMatch] = []
        func search(_ target: TextTarget, _ text: String, page: (Int) -> Int) {
            var from = text.startIndex
            while from < text.endIndex, let hit = text.range(of: query, options: matchCase ? [] : [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                let start = text.unicodeScalars.distance(from: text.startIndex, to: hit.lowerBound), end = start + text.unicodeScalars.distance(from: hit.lowerBound, to: hit.upperBound)
                out.append(TextMatch(target: target, range: start..<end, page: page(start)))
                from = hit.upperBound > hit.lowerBound ? hit.upperBound : text.index(after: hit.lowerBound)
            }
        }
        if snapshot.hasBody { search(.body, snapshot.body) { self.page(ofOffset: $0) } }
        for shape in snapshot.shapes { search(.shape(page: shape.page, index: shape.index), shape.text) { _ in shape.page } }
        return out.enumerated().sorted { ($0.element.page, $0.offset) < ($1.element.page, $1.offset) }.map(\.element)
    }

    /// Where a match is on its page, for highlighting.
    public func rects(of match: TextMatch) -> [CGRect] {
        guard let map = pageText(match.page) else { return [] }
        let places: [Int?], offset: Int
        switch match.target {
        case .body: places = map.body; offset = pageStart(match.page)
        case .shape(let page, let index):
            guard let shape = snapshot.shapes.first(where: { $0.page == page && $0.index == index }) else { return [] }
            let frame = flip(shape.frame, page)
            places = PageMap.align(Array(shape.text.unicodeScalars), with: map.characters.filter { c in map.bounds[c.0].map { frame.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false }); offset = 0
        }
        return Self.lines(of: match.range.compactMap { places[safe: $0 - offset].flatMap { $0 }.flatMap { map.bounds[$0] } })
    }

    /// Joins character boxes that sit on the same line. Boxes can be as small as a full stop's.
    private static func lines(of boxes: [CGRect]) -> [CGRect] {
        var lines: [CGRect] = []
        for box in boxes {
            if let last = lines.last, (last.minY...last.maxY).contains(box.midY) || (box.minY...box.maxY).contains(last.midY) { lines[lines.count - 1] = last.union(box) } else { lines.append(box) }
        }
        return lines
    }

    public func replace(_ matches: [TextMatch], with replacement: String) async throws {
        guard !matches.isEmpty else { return }
        try await change(matches.count == 1 ? "Replace" : "Replace All") { [self] in
            for (target, group) in Dictionary(grouping: matches, by: \.target) {
                let old = text(target)
                var ops: [TextOp] = []
                for match in group.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
                    ops += try TextEdit.ops(text: old, range: match.range, old: [], new: Array(replacement.unicodeScalars), styles: [])
                }
                try await bridge.apply(ops, to: target)
            }
        }
    }

    // MARK: Imported PDF pages

    /// Brings a PDF into the project's folder so its pages can be placed. Returns the ID it is stored under.
    public func addSource(_ url: URL, password: String? = nil) throws -> (id: String, document: PDFDocument) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let pdf = PDFDocument(url: url) else { throw AddFailure.damaged(url.lastPathComponent) }
        var data = try Data(contentsOf: url)
        if pdf.isLocked {
            guard let password else { throw AddFailure.needsPassword(url) }
            data = try Self.unlockedCopy(pdf, password: password)
        }
        let id = EmbeddedFile.newID(), home = folder.appending(path: "files/\(id)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try data.write(to: home.appending(path: "source.pdf"))
        guard let stored = PDFDocument(data: data), stored.pageCount > 0 else { throw AddFailure.damaged(url.lastPathComponent) }
        return (id, stored)
    }

    @ObservationIgnored private var sources: [String: PDFDocument] = [:]
    public func sourcePage(_ page: ImportedPage) -> PDFPage? {
        if sources[page.source] == nil { sources[page.source] = PDFDocument(url: folder.appending(path: "files/\(page.source)/source.pdf")) }
        return sources[page.source]?.page(at: page.index)
    }

    private func render(_ page: ImportedPage, on size: CGSize) throws -> URL {
        guard let source = sourcePage(page), let data = PageRenderer.render(source, page.placement, on: size) else { throw AddFailure.damaged(page.sourceName) }
        let url = folder.appending(path: "page-\(EmbeddedFile.newID()).pdf")
        try data.write(to: url)
        return url
    }

    public struct NewPage {
        public var source: String, sourceName: String, index: Int, placement: PagePlacement
        public init(source: String, sourceName: String, index: Int, placement: PagePlacement) { self.source = source; self.sourceName = sourceName; self.index = index; self.placement = placement }
    }

    /// Adds PDF pages as pages of the document, after page `after` (-1 puts them first).
    public func importPages(_ pages: [NewPage], after: Int) async throws {
        guard !pages.isEmpty else { return }
        try await change("Import PDF Pages") { [self] in
            let new = pages.map { ImportedPage(id: EmbeddedFile.newID(), source: $0.source, sourceName: $0.sourceName, index: $0.index, placement: $0.placement) }
            state.pages += new
            if snapshot.hasBody {
                let codes = new.map { ContentsText.code(.page($0.id)) }
                let start = after < 0 ? 0 : pageStart(after + 1)
                var range = start..<start, text = codes.joined(separator: "\u{0c}")
                if start >= body.count { text = body.isEmpty && after < 0 ? text : "\u{0c}" + text } else {
                    text += "\u{0c}"
                    // The page before has to end with a break; its last line ending can become one.
                    if start > 0, body[start - 1] != "\u{0c}" {
                        text = "\u{0c}" + text
                        if body[start - 1] == "\n" { range = start - 1..<start }
                    }
                }
                try await bridge.apply(TextEdit.ops(text: body, range: range, old: [], new: Array(text.unicodeScalars), styles: []), to: .body)
            } else {
                // Scripts can only add pages at the end.
                let count = snapshot.pageCounts.count
                for _ in new { try await bridge.addPage() }
                try await arrangePages(Array(0..<after + 1) + Array(count..<count + new.count) + Array(after + 1..<count))
            }
            try await bridge.save()
            snapshot = try await bridge.snapshot()
            body = Array(snapshot.body.unicodeScalars)
            let homes = importedHomes()
            try await place(new.enumerated().map { ($1, homes[$1.id] ?? after + 1 + $0) })
        }
    }

    /// The document page each imported page belongs on, read from the marks in the text.
    private func importedHomes() -> [String: Int] {
        var out: [String: Int] = [:], at = 0
        for (page, count) in snapshot.pageCounts.enumerated() {
            let end = min(at + count, body.count)
            if count >= 18 {
                for line in TextEdit.string(Array(body[at..<end])).split(whereSeparator: { $0 == "\n" || $0 == "\u{0c}" }) {
                    if case .page(let id) = ContentsText.entry(in: line) { out[id] = page }
                }
            }
            at = end
        }
        return out
    }

    /// Adds full-page images. Pages would flow text around them and scripts can't turn that off, so they
    /// go in tiny, the working copy is closed to switch text wrap off in the file, and then they are sized.
    private func place(_ items: [(ImportedPage, page: Int)]) async throws {
        let size = pageSize(0)
        for (item, page) in items { try await bridge.addImage(render(item, on: size), page: page, frame: CGRect(x: 1, y: 1, width: 4, height: 4), description: item.description) }
        let tokens = Set(items.map(\.0.token))
        try await patchFile { archive in
            guard try IWA.removeTextWrap(in: &archive, tokens: tokens) == tokens else { throw PagesError.script("This version of Pages stores images in a way Pages Tools doesn’t know, so the PDF pages couldn’t be added.") }
        }
        for image in try await bridge.snapshot().images where tokens.contains(where: image.text.contains) {
            try await bridge.setFrame(page: image.page, image.text, CGRect(origin: .zero, size: size))
        }
    }

    private func arrangePages(_ order: [Int]) async throws {
        guard !order.isEmpty else { throw PagesError.script("A document needs at least one page.") }
        try await patchFile { archive in
            guard try IWA.arrangePages(in: &archive, order: order) else { throw PagesError.script("Pages Tools can’t change the pages of this page-layout document.") }
        }
    }

    /// Closes the working copy, changes the file itself, and opens it again.
    private func patchFile(_ patch: (inout ZipArchive) async throws -> Void) async throws {
        try await bridge.save()
        var archive = try ZipArchive(Data(contentsOf: document))
        try await patch(&archive)
        await bridge.close()
        try archive.data().write(to: document)
        try await bridge.open()
    }

    private func realignImportedPages() async throws -> Bool {
        guard !state.pages.isEmpty, snapshot.hasBody else {
            state.pages.removeAll { page in !images.contains { $0.role == .importedPage(page.id) } }
            return false
        }
        let homes = importedHomes()
        var lost: [(ImportedPage, page: Int)] = [], stray: [PlacedImage] = []
        for page in state.pages {
            let shown = images.filter { $0.role == .importedPage(page.id) }
            guard let home = homes[page.id] else { stray += shown; continue }
            if shown.count == 1, shown[0].page == home { continue }
            // An image deleted in Pages takes its page with it, unless its text mark was only pushed along.
            stray += shown
            lost.append((page, home))
        }
        state.pages.removeAll { homes[$0.id] == nil }
        guard !lost.isEmpty || !stray.isEmpty else { return false }
        for image in stray { try await bridge.deleteImage(page: image.page, image.text) }
        if !lost.isEmpty { try await place(lost) }
        return true
    }

    /// Changes how imported pages are placed.
    public func setPlacement(_ placements: [String: PagePlacement]) async throws {
        try await change("Page Placement") { [self] in
            for i in state.pages.indices {
                guard let new = placements[state.pages[i].id], new != state.pages[i].placement else { continue }
                state.pages[i].placement = new
                let page = state.pages[i]
                guard let image = images.first(where: { $0.role == .importedPage(page.id) }) else { continue }
                try await bridge.replaceImage(page: image.page, image.text, with: render(page, on: pageSize(image.page)), description: page.description)
            }
        }
    }

    public func importedPage(_ id: String) -> ImportedPage? { state.pages.first { $0.id == id } }

    public func removeImportedPages(_ ids: Set<String>) async throws {
        try await change(ids.count == 1 ? "Delete Page" : "Delete Pages") { [self] in
            for image in images { if case .importedPage(let id) = image.role, ids.contains(id) { try await bridge.deleteImage(page: image.page, image.text) } }
            state.pages.removeAll { ids.contains($0.id) }
            guard snapshot.hasBody else {
                let gone = Set(images.compactMap { if case .importedPage(let id) = $0.role, ids.contains(id) { $0.page } else { nil } })
                return try await arrangePages(snapshot.pageCounts.indices.filter { !gone.contains($0) })
            }
            var ops: [TextOp] = []
            for id in ids {
                let code = Array(ContentsText.code(.page(id)).unicodeScalars)
                guard let at = (0..<max(0, body.count - code.count + 1)).first(where: { body[$0] == code[0] && Array(body[$0..<$0 + code.count]) == code }) else { continue }
                var range = at..<at + code.count
                if range.upperBound < body.count, body[range.upperBound] == "\u{0c}" { range = at..<range.upperBound + 1 } else if at > 0, body[at - 1] == "\u{0c}" { range = at - 1..<range.upperBound }
                ops.append(.delete(range))
            }
            func start(_ op: TextOp) -> Int { if case .delete(let r) = op { r.lowerBound } else { 0 } }
            // Neighbours at the very end can share a break, so overlaps are trimmed.
            var limit = Int.max
            let clean = ops.sorted { start($0) > start($1) }.compactMap { op -> TextOp? in
                guard case .delete(let r) = op else { return nil }
                let cut = r.lowerBound..<min(r.upperBound, limit)
                limit = r.lowerBound
                return cut.isEmpty ? nil : .delete(cut)
            }
            try await bridge.apply(clean, to: .body)
        }
    }

    // MARK: Contents list

    public enum ContentsPlace: Hashable { case startOfPage(Int), endOfPage(Int) }

    private struct ContentsLine { let entry: ContentsText.Entry; let range: Range<Int>; let text: String }

    private func contentsLines() -> [ContentsLine] {
        var out: [ContentsLine] = [], at = 0
        while at <= body.count, !body.isEmpty {
            let range = TextEdit.paragraph(in: body, at: at)
            if range.count > 1, body[range.lowerBound] == ContentsText.mark {
                let text = TextEdit.string(Array(body[range]))
                if let entry = ContentsText.entry(in: text) { if case .page = entry {} else { out.append(ContentsLine(entry: entry, range: range, text: text)) } }
            }
            at = range.upperBound + 1
        }
        return out
    }

    private func wantedLine(_ id: String, _ list: ContentsList) -> String? {
        guard let file = file(id), let icon = icons.first(where: { $0.role == .file(id) }) else { return nil }
        let font = NSFont(name: list.font, size: list.size) ?? .systemFont(ofSize: list.size)
        return ContentsText.line(for: file, page: list.showsPageNumbers ? icon.page : nil, font: font, width: (list.width - 6) / (list.scale ?? 1.1))
    }

    /// Adds the list, or replaces the one that is there.
    public func setContents(_ list: ContentsList, at place: ContentsPlace) async throws {
        guard snapshot.hasBody else { throw PagesError.script("This document has no body text to hold a contents list.") }
        try await change("Embedded Files in Contents") { [self] in
            try await deleteContents()
            var list = list
            let (page, atStart) = switch place { case .startOfPage(let p): (p, true); case .endOfPage(let p): (p, false) }
            var at = pageStart(atStart ? page : page + 1)
            if atStart, at > 0, at < body.count, !["\n", "\u{0c}"].contains(body[at - 1]) { at = min(body.count, TextEdit.paragraph(in: body, at: at).upperBound + 1) }
            if !atStart, at > 0, ["\n", "\u{0c}"].contains(body[at - 1]) { at -= 1 }

            // Match the document's own body text: the style of its longest nearby paragraph.
            var longest = 0..<0, from = max(0, at - 6000)
            while from < min(body.count, at + 6000) { let r = TextEdit.paragraph(in: body, at: from); if r.count > longest.count { longest = r }; from = r.upperBound + 1 }
            let base = try await bridge.styles(.body, longest.isEmpty ? 0..<min(1, body.count) : longest.lowerBound..<longest.lowerBound + 1, of: body).first ?? TextStyle(font: "HelveticaNeue", size: 11, color: [0, 0, 0])
            list.font = base.font; list.size = base.size
            let left = pageText(page)?.body.compactMap { $0.flatMap { maps[page]?.bounds[$0]?.minX } }.min() ?? 72
            list.width = max(200, pageSize(page).width - 2 * left)
            state.contents = list

            var lines = list.fileIDs.compactMap { wantedLine($0, list) }
            guard !lines.isEmpty else { state.contents = nil; return }
            let headed = !list.heading.isEmpty
            if headed { lines.insert(ContentsText.code(.heading) + list.heading, at: 0) }
            let block = Array(lines.joined(separator: "\n").unicodeScalars)
            let new = atStart ? (at >= body.count && at > 0 ? ["\n"] + block : block + (body.isEmpty ? [] : ["\n"])) : (body.isEmpty ? block : ["\n"] + block)
            try await bridge.apply(TextEdit.ops(text: body, range: at..<at, old: [], new: new, styles: []), to: .body)
            let start = at + (new.first == "\n" ? 1 : 0), end = start + block.count + 1
            // New lines take on the style of the text next to them, which may be a title. Give them the body's.
            if !longest.isEmpty {
                let model = longest.lowerBound >= at ? longest.lowerBound + new.count : longest.lowerBound
                try await patchFile { archive in
                    let text = try await bridge.snapshot().body, scalars = Array(text.unicodeScalars)
                    func units(_ i: Int) -> Int { scalars.prefix(i).reduce(0) { $0 + $1.utf16.count } }
                    try IWA.setParagraphStyle(in: &archive, range: units(start)..<units(end), like: units(model), length: text.utf16.count)
                }
            }
            let bold = NSFont(name: base.font, size: base.size).map { NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask).fontName } ?? base.font
            var ops: [TextOp] = [.font(start..<start + block.count, base.font), .size(start..<start + block.count, base.size), .color(start..<start + block.count, base.color)]
            if headed { let first = start..<start + lines[0].unicodeScalars.count; ops += [.font(first, bold), .size(first, base.size + 3)] }
            try await bridge.apply(ops, to: .body)
        }
    }

    public func removeContents() async throws {
        try await change("Remove Contents List") { [self] in try await deleteContents(); state.contents = nil }
    }

    private func deleteContents() async throws {
        let ops = contentsLines().reversed().map { line -> TextOp in
            if line.range.upperBound < body.count { return .delete(line.range.lowerBound..<line.range.upperBound + 1) }
            return .delete(max(0, line.range.lowerBound - 1)..<line.range.upperBound)
        }
        guard !ops.isEmpty else { return }
        try await bridge.apply(ops, to: .body)
        snapshot = try await bridge.snapshot()
        body = Array(snapshot.body.unicodeScalars)
        maps = [:]
    }

    private func updateContents() async throws -> Bool {
        guard var list = state.contents, snapshot.hasBody else { return false }
        let lines = contentsLines()
        guard !lines.isEmpty else { state.contents = nil; return false }
        if list.showsPageNumbers, list.scale == nil, let scale = contentsScale(lines, list) { list.scale = scale; state.contents = list }
        else if let fits = lines.compactMap(roomFor).min(), fits > 100, fits < list.width {
            // shortcut: the list stays this narrow if what's beside it moves away, until it's added again.
            list.width = fits; state.contents = list
        }
        var ops: [TextOp] = []
        for line in lines.reversed() {
            guard case .file(let id) = line.entry else { continue }
            if let wanted = wantedLine(id, list) {
                if wanted != line.text { ops += try TextEdit.ops(text: body, range: line.range, old: [], new: Array(wanted.unicodeScalars), styles: []) }
            } else {
                ops.append(.delete(line.range.upperBound < body.count ? line.range.lowerBound..<line.range.upperBound + 1 : max(0, line.range.lowerBound - 1)..<line.range.upperBound))
                state.contents?.fileIDs.removeAll { $0 == id }
            }
        }
        guard !ops.isEmpty else { return false }
        try await bridge.apply(ops, to: .body)
        return true
    }

    /// The width a line should have had, if it wrapped or runs on past an icon. nil if it's fine.
    private func roomFor(_ line: ContentsLine) -> CGFloat? {
        guard case .file = line.entry else { return nil }
        let number = page(ofOffset: line.range.lowerBound), offset = pageStart(number)
        guard let map = pageText(number) else { return nil }
        let boxes = line.range.compactMap { map.body[safe: $0 - offset].flatMap { $0 }.flatMap { map.bounds[$0] } }
        guard let first = boxes.first, zip(boxes, boxes.dropFirst()).contains(where: { $1.midX < $0.minX || $1.minX - $0.maxX > 20 }) else { return nil }
        // Pages never breaks before a full stop, so where the text broke says nothing about the room there was.
        let beside = objects(on: number).filter { $0.minX > first.minX + 40 && $0.minY - Self.wrapMargin < first.maxY && $0.maxY + Self.wrapMargin > first.minY }
        if let edge = beside.map(\.minX).min() { return edge - Self.wrapMargin - first.minX }
        return (state.contents?.width ?? 0) - Self.lines(of: boxes).dropFirst().reduce(6) { $0 + $1.width }
    }

    /// Compares the dots on the page with the same dots measured here.
    private func contentsScale(_ lines: [ContentsLine], _ list: ContentsList) -> Double? {
        let font = NSFont(name: list.font, size: list.size) ?? .systemFont(ofSize: list.size)
        for line in lines {
            let page = page(ofOffset: line.range.lowerBound), offset = pageStart(page)
            guard let map = pageText(page) else { continue }
            let dots = line.range.filter { body[$0] == "." && body[$0 - 1] == " " }.compactMap { map.body[safe: $0 - offset].flatMap { $0 }.flatMap { map.bounds[$0]?.minX } }
            let steps = zip(dots, dots.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }.sorted()
            if steps.count > 4 { return steps[steps.count / 2] / (" ." as NSString).size(withAttributes: [.font: font]).width }
        }
        return nil
    }

    /// Where each contents line is, so it can be made clickable in an exported PDF.
    private func contentsSpots() -> [PDFExport.Spot] {
        contentsLines().flatMap { line -> [PDFExport.Spot] in
            guard case .file(let id) = line.entry else { return [] }
            let page = page(ofOffset: line.range.upperBound - 1)
            return rects(of: TextMatch(target: .body, range: line.range, page: page)).map { PDFExport.Spot(page: page, rect: $0.insetBy(dx: -2, dy: -2), fileID: id) }
        }
    }

    // MARK: Pages

    /// Shows the working copy in Pages for changes only Pages can make.
    public func editInPages() async throws {
        await settleChanges()
        do { try await bridge.activate() } catch PagesError.notOpen { try await bridge.open(); try await bridge.activate() }
        isEditingInPages = true
    }

    /// Picks up what was changed in Pages, once the person is back.
    public func returnFromPages() async {
        guard isEditingInPages else { return }
        isEditingInPages = false
        await attempt {
            do { _ = try await bridge.isModified(); try await bridge.setVisible(false) } catch PagesError.notOpen { try await bridge.open() }
            try await change("Changes in Pages") {}
        }
    }

    // MARK: Saving and exporting

    public func setPassword(_ password: String?, hint: String?) async {
        if let password, !password.isEmpty { key = await Task.detached { ProjectFile.Key(password: password, hint: hint.flatMap { $0.isEmpty ? nil : $0 }) }.value } else { key = nil }
        hasPassword = key != nil
        onChange?()
    }

    /// The state without the files and pages that are only kept for undo.
    private var used: ProjectState {
        var state = state
        let files = Set(usedFiles.map(\.id)), pages = Set(images.compactMap { if case .importedPage(let id) = $0.role { id } else { nil } })
        state.files.removeAll { !files.contains($0.id) }
        state.pages.removeAll { !pages.contains($0.id) }
        return state
    }

    /// The project, ready to write to disk. A change that is still being made isn't in it unless `settleChanges()` came first.
    public func projectData() throws -> Data {
        let now = stable ?? Checkpoint(document: document, state: used)
        let data = try ProjectFile.pack(now.state, document: now.document, folder: folder)
        return try key.map { try ProjectFile.lock(data, with: $0) } ?? data
    }

    public enum ExportFormat: String, CaseIterable, Identifiable {
        case pdf, pdfAttachments, word
        public var id: String { rawValue }
        public var fileExtension: String { self == .word ? "docx" : "pdf" }
    }

    public func export(_ format: ExportFormat, password: String?) async throws -> Data {
        await settleChanges()
        activity = "Exporting"
        defer { activity = nil }
        let url = folder.appending(path: "export-\(UUID().uuidString).\(format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: url) }
        do { try await bridge.export(to: url, word: format == .word) } catch PagesError.notOpen {
            try await bridge.open()
            try await bridge.export(to: url, word: format == .word)
        }
        let main = try Data(contentsOf: url), files = usedFiles, title = title
        let originals = Dictionary(uniqueKeysWithValues: files.map { ($0.id, self.url(of: $0)) }), readables = Dictionary(uniqueKeysWithValues: files.map { ($0.id, readableURL(of: $0)) })
        if format == .word {
            let word = WordExport(files: files, original: { originals[$0.id]! }, password: password)
            return try await Task.detached { try word.data(from: main) }.value
        }
        let known = Set(files.map(\.id))
        let spots = icons.compactMap { icon -> PDFExport.Spot? in
            guard case .file(let id) = icon.role, known.contains(id), !icon.frame.isEmpty else { return nil }
            return PDFExport.Spot(page: icon.page, rect: icon.frame, fileID: id)
        } + contentsSpots().filter { known.contains($0.fileID) }
        let work = PDFExport(files: files, spots: spots, original: { originals[$0.id]! }, readable: { readables[$0.id]! }, addsPages: format == .pdf, title: title, password: password)
        return try await Task.detached { try work.data(from: main) }.value
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
