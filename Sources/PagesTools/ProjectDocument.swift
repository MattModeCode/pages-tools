import AppKit
import PagesToolsCore

/// Opens Pages documents as new projects, so the original file is never written to.
@MainActor final class DocumentController: NSDocumentController {
    static let pagesTypes = ["com.apple.iwork.pages.sffpages", "com.apple.iwork.pages.pages"]
    private static let cleanedUp = DocumentSession.removeLeftovers()

    override init() { super.init(); _ = Self.cleanedUp }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    /// Working copies from a crash are cleared before a new one is made, so the two can't be mixed up.
    static func ready() async { await cleanedUp.value }

    /// Pages documents aren't in `readableTypes`, because they open as new projects, so the panel has to be told about them.
    override func beginOpenPanel(_ openPanel: NSOpenPanel, forTypes inTypes: [String]?, completionHandler: @escaping (Int) -> Void) {
        super.beginOpenPanel(openPanel, forTypes: inTypes.map { $0 + Self.pagesTypes + [ReaderDocument.type] }, completionHandler: completionHandler)
    }

    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        guard url.pathExtension.lowercased() == "pages" else { return super.openDocument(withContentsOf: url, display: display, completionHandler: completionHandler) }
        do {
            var data = Data(), problem: NSError?, failure: Error?
            // Coordination also brings the file down from iCloud if it isn't on this Mac yet.
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { url in
                do { data = try PagesPackage.data(at: url) } catch { failure = error }
            }
            if let error = failure ?? problem { throw error }
            let document = ProjectDocument()
            document.fileType = ProjectDocument.type
            try document.load(data, title: url.deletingPathExtension().lastPathComponent, isProject: false)
            addDocument(document)
            noteNewRecentDocumentURL(url)
            if display { document.makeWindowControllers(); document.showWindows() }
            completionHandler(document, false, nil)
        } catch { completionHandler(nil, false, error) }
    }
}

@MainActor final class ProjectDocument: NSDocument {
    nonisolated static let type = "app.pagestools.project"
    private(set) var session: DocumentSession?
    private(set) var model: EditorModel?

    nonisolated override class var autosavesInPlace: Bool { true }
    nonisolated override class var readableTypes: [String] { [type] }
    nonisolated override class func isNativeType(_ type: String) -> Bool { type == Self.type }
    override var isEntireFileLoaded: Bool { true }
    /// Printing is for exported PDFs. This needs an export first.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action != #selector(printDocument(_:)) && super.validateUserInterfaceItem(item)
    }

    nonisolated override func read(from data: Data, ofType typeName: String) throws {
        try MainActor.assumeIsolated { try load(data, title: fileURL?.deletingPathExtension().lastPathComponent, isProject: true) }
    }

    func load(_ data: Data, title: String?, isProject: Bool) throws {
        let session = try DocumentSession(data: data, title: title, isProject: isProject), old = self.session
        session.undoManager = undoManager
        session.onChange = { [weak self] in self?.updateChangeCount(.changeDone) }
        session.onOpen = { [weak self, unowned session] in if self?.fileURL == nil { self?.displayName = session.title } }
        self.session = session
        if let model { model.session = session } else { model = EditorModel(session: session) }
        model?.document = self
        if fileURL == nil { displayName = session.title }
        Task {
            await old?.close()
            await DocumentController.ready()
            await session.start()
        }
    }

    nonisolated override var fileURL: URL? {
        didSet {
            guard let name = fileURL?.deletingPathExtension().lastPathComponent else { return }
            Task { @MainActor in session?.givenTitle = name }
        }
    }

    override func duplicate() throws -> NSDocument {
        let copy = try super.duplicate()
        if let copy = copy as? ProjectDocument, let session { copy.session?.givenTitle = session.title + " copy"; copy.displayName = session.title + " copy" }
        return copy
    }

    override func makeWindowControllers() { if let model { addWindowController(EditorWindowController(model: model)) } }

    nonisolated override func data(ofType typeName: String) throws -> Data {
        try MainActor.assumeIsolated {
            guard let session, session.phase == .ready else { throw CocoaError(.fileWriteUnknown) }
            return try session.projectData()
        }
    }

    /// Puts what is being typed, and changes that are still being made, into the document first. Saving itself must never
    /// wait for them: it holds a lock that AppKit blocks the main thread for whenever a change is recorded.
    private func settle() async {
        await model?.finishEditing()
        await session?.settleChanges()
    }
    override func save(_ sender: Any?) { Task { await settle(); super.save(sender) } }
    override func saveAs(_ sender: Any?) { Task { await settle(); super.saveAs(sender) } }
    override func duplicate(_ sender: Any?) { Task { await settle(); super.duplicate(sender) } }

    override func canClose(withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        Task { await settle(); super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo) }
    }

    override func close() {
        super.close()
        if let session { Task { await session.close() } }
    }

    /// Saves what hasn't been saved and removes the working copy.
    func finish() async {
        await settle()
        if hasUnautosavedChanges, session?.phase == .ready { await withCheckedContinuation { done in autosave(withImplicitCancellability: false) { _ in done.resume() } } }
        await session?.close()
    }
}
