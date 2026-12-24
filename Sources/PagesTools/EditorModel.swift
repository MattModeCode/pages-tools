import AppKit
import PagesToolsCore
import SwiftUI
import UniformTypeIdentifiers

/// The state of one editor window: what is selected, what is showing, and the actions that change the document.
@MainActor @Observable final class EditorModel {
    enum Sheet: Identifiable, Equatable {
        case export, contents, setPassword, match, orderedInsert([URL]), importPages([URL], after: Int?), placement(String)
        var id: String {
            switch self {
            case .export: "export"
            case .contents: "contents"
            case .setPassword: "password"
            case .match: "match"
            case .orderedInsert: "order"
            case .importPages: "import"
            case .placement: "placement"
            }
        }
    }

    /// A locked file that was added and needs its own password.
    struct FileLock: Identifiable { let id = UUID(); let name: String; let wrong: Bool; let answer: (String?) -> Void }

    var session: DocumentSession { didSet { selection = nil; editor = nil } }
    @ObservationIgnored weak var document: ProjectDocument?
    @ObservationIgnored weak var canvas: PageCanvas?
    @ObservationIgnored weak var controller: EditorWindowController?

    var sheet: Sheet?
    var fileLock: FileLock?
    var selection: PlacedImage?
    /// The page in the middle of the window.
    var page = 0
    var zoom = 1.25
    var isEditingInPages = false
    /// Said once when a click lands on something only Pages can change.
    var hint: String?

    init(session: DocumentSession) { self.session = session }

    // MARK: Text

    /// The paragraph being typed in, if any.
    var editor: ParagraphEditor?
    /// Changes whenever the selection or formatting in the editor does, so the Format sidebar follows.
    var editorChange = 0

    func finishEditing() async {
        guard let editor else { return }
        self.editor = nil
        await editor.commit(to: session)
    }

    // MARK: Selection

    /// Finds the selected image again after the document changed.
    func refreshSelection() {
        guard let old = selection else { return }
        selection = session.images.first { $0.role == old.role && old.role != .picture && $0.page == old.page }
            ?? session.images.first { $0.role == old.role && old.role != .picture }
            ?? (old.role == .picture ? session.images.filter { $0.role == .picture && $0.page == old.page }.min { distance($0, old) < distance($1, old) } : nil)
    }
    private func distance(_ a: PlacedImage, _ b: PlacedImage) -> CGFloat { abs(a.frame.midX - b.frame.midX) + abs(a.frame.midY - b.frame.midY) }

    var selectedFile: EmbeddedFile? { if case .file(let id) = selection?.role { session.file(id) } else { nil } }
    var selectedPage: ImportedPage? { if case .importedPage(let id) = selection?.role { session.importedPage(id) } else { nil } }

    // MARK: Actions

    func attempt(_ work: @escaping () async throws -> Void) {
        Task { await finishEditing(); await session.attempt(work) }
    }

    /// Copies files in, asking for a password where one is needed. Files that can't be used are reported together.
    func add(_ urls: [URL]) async -> [EmbeddedFile] {
        var out: [EmbeddedFile] = [], problems: [String] = []
        for url in urls {
            do { if let file = try await withPassword(url, { try await self.session.add(url, password: $0) }) { out.append(file) } } catch { problems.append(error.localizedDescription) }
        }
        if !problems.isEmpty { session.problem = problems.joined(separator: "\n") }
        return out
    }

    /// Runs `work`, asking for the file's password until it is right or the person cancels, which returns nil.
    func withPassword<T>(_ url: URL, _ work: (String?) async throws -> T) async throws -> T? {
        var password: String?
        while true {
            do { return try await work(password) } catch DocumentSession.AddFailure.needsPassword { password = await ask(url, wrong: false) } catch DocumentSession.AddFailure.wrongPassword { password = await ask(url, wrong: true) }
            if password == nil { return nil }
        }
    }

    private func ask(_ url: URL, wrong: Bool) async -> String? {
        await withCheckedContinuation { continuation in
            fileLock = FileLock(name: url.lastPathComponent, wrong: wrong) { [weak self] answer in self?.fileLock = nil; continuation.resume(returning: answer) }
        }
    }

    /// Places files as icons, side by side from `point`, which is measured from the bottom left of the page.
    func embed(_ urls: [URL], page: Int, at point: CGPoint) {
        attempt { [self] in
            let files = await add(urls)
            guard !files.isEmpty else { return }
            let step = DocumentSession.iconSize.width + 14, width = session.pageSize(page).width
            let perRow = max(1, Int((width - max(0, point.x - step / 2) - 10) / step))
            try await session.embed(files.enumerated().map { i, file in
                (file, page, CGPoint(x: point.x + CGFloat(i % perRow) * step, y: point.y - CGFloat(i / perRow) * (DocumentSession.iconSize.height + 12)))
            })
            if files.count == 1 { selection = session.icons.first { $0.role == .file(files[0].id) } }
        }
    }

    /// Files dropped on a page. PDFs can become icons or pages, so that has to be asked.
    func drop(_ urls: [URL], page: Int, at point: CGPoint) {
        if urls.count == 1, let target = session.unmatched.first(where: { $0.page == page && $0.frame.contains(point) }) { return replace(target, with: urls[0]) }
        guard urls.contains(where: { EmbeddedFile.kind(of: $0) == .pdf }), let window = controller?.window else { return embed(urls, page: page, at: point) }
        let pdfs = urls.filter { EmbeddedFile.kind(of: $0) == .pdf }
        let alert = NSAlert()
        alert.messageText = pdfs.count == 1 ? "What would you like to do with “\(pdfs[0].lastPathComponent)”?" : "What would you like to do with these \(pdfs.count) PDFs?"
        alert.informativeText = "Embed as an icon that opens the PDF, or make every page of the PDF a page of this document."
        alert.addButton(withTitle: pdfs.count == 1 ? "Embed as Icon" : "Embed as Icons")
        alert.addButton(withTitle: "Import Pages…")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [self] answer in
            if answer == .alertFirstButtonReturn { embed(urls, page: page, at: point) }
            if answer == .alertSecondButtonReturn {
                sheet = .importPages(pdfs, after: page)
                let others = urls.filter { !pdfs.contains($0) }
                if !others.isEmpty { embed(others, page: page, at: point) }
            }
        }
    }

    func replace(_ image: PlacedImage, with url: URL) {
        attempt { [self] in
            guard let file = await add([url]).first else { return }
            try await session.replace(image, with: file)
            selection = session.icons.first { $0.role == .file(file.id) }
        }
    }

    func chooseFiles(_ message: String, pdfOnly: Bool = false, multiple: Bool = true, _ done: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = pdfOnly ? [.pdf] : EmbeddedFile.types
        panel.allowsMultipleSelection = multiple
        panel.message = message
        let finish = { (answer: NSApplication.ModalResponse) in if answer == .OK { done(panel.urls) } }
        if let window = controller?.window { panel.beginSheetModal(for: window.attachedSheet ?? window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// The sheet makes way for the save panel, and the window shows the progress, like in Pages.
    func export(_ format: DocumentSession.ExportFormat, password: String?) {
        // A panel that opens while the sheet is still closing is closed with it.
        afterSheet = { [self] in saveExport(format, password: password) }
        sheet = nil
    }
    @ObservationIgnored var afterSheet: (() -> Void)?

    private func saveExport(_ format: DocumentSession.ExportFormat, password: String?) {
        let panel = NSSavePanel(), session = session
        panel.nameFieldStringValue = (document?.displayName ?? session.title).replacingOccurrences(of: ".pagestools", with: "") + "." + format.fileExtension
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension)!]
        let finish = { (answer: NSApplication.ModalResponse) in
            guard answer == .OK, let url = panel.url else { return }
            self.attempt {
                try await session.export(format, password: password).write(to: url, options: .atomic)
                // On this Mac the PDF opens in Pages Tools, because icons do nothing in Preview.
                if format == .pdf, !session.usedFiles.isEmpty { try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenFileAt: url) }
            }
        }
        if let window = controller?.window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func openSelectedFile() {
        guard let file = selectedFile else { return }
        attempt { [self] in try FileOpener.open(Data(contentsOf: session.originalURL(of: file), options: .mappedIfSafe), named: file.name) }
    }

    func remove(_ image: PlacedImage) {
        if selection == image { selection = nil }
        attempt { [self] in try await session.remove(image) }
    }

    func replaceSelection() {
        guard let image = selection, selectedPage == nil else { return }
        chooseFiles("Choose the file this icon should open.", multiple: false) { self.replace(image, with: $0[0]) }
    }

    func update(_ file: EmbeddedFile, _ name: String, _ edit: (inout EmbeddedFile) -> Void) {
        var new = file
        edit(&new)
        if new != file { attempt { [self] in try await session.update(new, name: name) } }
    }

    // MARK: Find

    var isFinding = false
    var isReplacing = false
    var query = "" { didSet { if query != oldValue { search() } } }
    var replacement = ""
    var matchesCase = false { didSet { search() } }
    private(set) var matches: [TextMatch] = []
    var matchIndex = 0

    func search() {
        matches = isFinding ? session.find(query, matchCase: matchesCase) : []
        matchIndex = matches.firstIndex { $0.page >= page } ?? 0
        showMatch()
    }
    /// Looks again after the text changed, staying near the current match.
    func searchAgain() {
        guard isFinding else { return }
        matches = session.find(query, matchCase: matchesCase)
        matchIndex = min(matchIndex, max(0, matches.count - 1))
    }
    func step(_ by: Int) {
        guard !matches.isEmpty else { return NSSound.beep() }
        matchIndex = (matchIndex + by + matches.count) % matches.count
        showMatch()
    }
    private func showMatch() {
        guard matches.indices.contains(matchIndex) else { return }
        let match = matches[matchIndex]
        if let rect = session.rects(of: match).first { canvas?.reveal(rect.insetBy(dx: -40, dy: -60), on: match.page) }
    }
    func replaceMatches(all: Bool) {
        guard matches.indices.contains(matchIndex) else { return }
        let chosen = all ? matches : [matches[matchIndex]], text = replacement
        attempt { [self] in try await session.replace(chosen, with: text); if !all { showMatch() } }
    }
}

/// Lengths are shown the way the Mac is set up, and stored in points.
enum Length {
    static let isMetric = Locale.current.measurementSystem != .us
    static let unit = isMetric ? "cm" : "in"
    static let points = isMetric ? 72 / 2.54 : 72.0
    static let step = isMetric ? 0.1 : 0.05
    static func text(_ points: Double) -> String { (points / Self.points).formatted(.number.precision(.fractionLength(0...2))) + " " + unit }
}
