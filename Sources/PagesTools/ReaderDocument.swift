import AppKit
import PagesToolsCore
import PDFKit

/// An exported PDF, shown so that its icons open their files. Preview can't do that.
@MainActor final class ReaderDocument: NSDocument {
    nonisolated static let type = "com.adobe.pdf"
    fileprivate var pdf: PDFDocument?

    nonisolated override class var readableTypes: [String] { [type] }
    nonisolated override class var writableTypes: [String] { [] }
    nonisolated override class var autosavesInPlace: Bool { false }

    nonisolated override func read(from data: Data, ofType typeName: String) throws {
        guard let pdf = PDFDocument(data: data) else { throw CocoaError(.fileReadCorruptFile) }
        nonisolated(unsafe) let made = pdf
        MainActor.assumeIsolated { self.pdf = made }
    }
    /// There is nothing to save: the PDF is only shown.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(printDocument(_:)) && super.validateUserInterfaceItem(item)
    }
    override func makeWindowControllers() { addWindowController(ReaderWindowController(pdf)) }
    override func printOperation(withSettings settings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        guard let operation = pdf?.printOperation(for: printInfo, scalingMode: .pageScaleDownToFit, autoRotate: true) else { throw CocoaError(.featureUnsupported) }
        return operation
    }
}

@MainActor private final class ReaderWindowController: NSWindowController, NSToolbarDelegate, NSMenuDelegate {
    private let view = ReaderView()
    private static let files = NSToolbarItem.Identifier("files")

    init(_ pdf: PDFDocument?) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 820, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        view.document = pdf
        view.autoScales = true
        window.contentView = view
        window.minSize = CGSize(width: 420, height: 360)
        window.toolbarStyle = .unified
        let toolbar = NSToolbar(identifier: "Reader")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.center()
        windowFrameAutosaveName = "Reader"
    }
    required init?(coder: NSCoder) { fatalError() }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.files] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    /// The same files as the icons, for the keyboard and VoiceOver.
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard identifier == Self.files else { return nil }
        let item = NSMenuToolbarItem(itemIdentifier: identifier), menu = NSMenu()
        item.label = "Embedded Files"; item.toolTip = "Open a file embedded in this PDF"
        item.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: "Embedded Files")
        menu.delegate = self
        item.menu = menu
        return item
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for (i, file) in view.files.enumerated() {
            let item = menu.addItem(withTitle: "\(file.name) (page \(file.page + 1))", action: #selector(openFile(_:)), keyEquivalent: "")
            item.target = self; item.tag = i
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "No Embedded Files", action: nil, keyEquivalent: "") }
    }
    @objc private func openFile(_ sender: NSMenuItem) { if view.files.indices.contains(sender.tag) { view.open(view.files[sender.tag]) } }
}

@MainActor private final class ReaderView: PDFView {
    private var known: [AttachedFile]?
    /// Empty until a protected PDF is unlocked, so an empty list isn't kept.
    var files: [AttachedFile] {
        if let known { return known }
        guard let document, !document.isLocked, let pdf = document.documentRef else { return [] }
        let found = AttachedFile.all(in: pdf)
        known = found
        return found
    }

    private func file(at event: NSEvent) -> AttachedFile? {
        let point = convert(event.locationInWindow, from: nil)
        guard let document, let page = page(for: point, nearest: false) else { return nil }
        let spot = convert(point, to: page), index = document.index(for: page)
        return files.last { $0.page == index && $0.rect.contains(spot) }
    }

    func open(_ file: AttachedFile) {
        do { try FileOpener.open(file.data, named: file.name) } catch { window.map { NSAlert(error: error).beginSheetModal(for: $0) } }
    }

    override func mouseDown(with event: NSEvent) {
        guard let file = file(at: event) else { return super.mouseDown(with: event) }
        // Opens when the button is let go over the same icon, like a link. The second half of a double-click does nothing.
        guard event.clickCount == 1, let up = window?.nextEvent(matching: .leftMouseUp), self.file(at: up).map({ $0.page == file.page && $0.rect == file.rect }) == true else { return }
        open(file)
    }
    override func setCursorFor(_ area: PDFAreaOfInterest) {
        if let event = NSApp.currentEvent, event.window == window, file(at: event) != nil { NSCursor.pointingHand.set() } else { super.setCursorFor(area) }
    }
}
