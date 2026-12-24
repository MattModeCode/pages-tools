import AppKit
import PagesToolsCore
import SwiftUI

/// One window: thumbnails, the document, and the Format sidebar, under a Pages-style toolbar.
@MainActor final class EditorWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    let model: EditorModel
    private let split = NSSplitViewController()
    private let zoomButton = NSPopUpButton(frame: .zero, pullsDown: true)

    init(model: EditorModel) {
        self.model = model
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1240, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: window)
        model.controller = self
        window.delegate = self
        window.minSize = CGSize(width: 820, height: 520)
        window.toolbarStyle = .unified
        window.isRestorable = true
        window.tabbingMode = .automatic

        let sidebar = NSSplitViewItem(sidebarWithViewController: NSHostingController(rootView: ThumbnailsView(model: model)))
        sidebar.minimumThickness = 180; sidebar.maximumThickness = 260; sidebar.canCollapse = true
        let centre = NSSplitViewItem(viewController: NSHostingController(rootView: DocumentView(model: model)))
        centre.minimumThickness = 420
        let inspector = NSSplitViewItem(inspectorWithViewController: NSHostingController(rootView: FormatView(model: model)))
        inspector.minimumThickness = 270; inspector.maximumThickness = 270; inspector.canCollapse = true
        for item in [sidebar, centre, inspector] { (item.viewController as? any HostingSizing)?.fitSplitView(); split.addSplitViewItem(item) }
        window.contentViewController = split
        window.setContentSize(CGSize(width: 1240, height: 860))
        window.center()

        let toolbar = NSToolbar(identifier: "Editor")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar
        windowFrameAutosaveName = "Editor"
        followZoom(); followPhase()
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model.document?.undoManager }

    // MARK: Toolbar

    private struct Tool { let id: String, title: String, symbol: String, help: String, action: Selector }
    private let tools = [
        Tool(id: "embed", title: "Embed File", symbol: "paperclip", help: "Add a PDF, image or recording as an icon", action: #selector(embedFile(_:))),
        Tool(id: "order", title: "Ordered Insert", symbol: "list.number", help: "Add many files in an order read from their names", action: #selector(orderedInsert(_:))),
        Tool(id: "import", title: "Import PDF Pages", symbol: "document.on.document", help: "Make every page of a PDF a page of this document", action: #selector(importPages(_:))),
        Tool(id: "contents", title: "Contents", symbol: "list.bullet.rectangle", help: "List embedded files in the table of contents", action: #selector(contentsEntries(_:))),
        Tool(id: "pages", title: "Edit in Pages", symbol: "square.and.pencil", help: "Make other changes in Pages", action: #selector(editInPages(_:))),
        Tool(id: "export", title: "Export", symbol: "square.and.arrow.up", help: "Export as PDF or Word", action: #selector(export(_:))),
    ]
    private static let view = NSToolbarItem.Identifier("view"), zoom = NSToolbarItem.Identifier("zoom"), insert = NSToolbarItem.Identifier("insert")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, Self.view, Self.zoom, .flexibleSpace, Self.insert, .flexibleSpace, .init("pages"), .init("export"), .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) + tools.prefix(4).map { .init($0.id) } + [.toggleSidebar, .space] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        func image(_ symbol: String, _ title: String) -> NSImage? { NSImage(systemSymbolName: symbol, accessibilityDescription: title) }
        switch identifier {
        case Self.view:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "View"; item.paletteLabel = "View"; item.toolTip = "Show or hide parts of the window"
            item.image = image("sidebar.leading", "View")
            item.action = #selector(NSSplitViewController.toggleSidebar(_:))
            let menu = NSMenu()
            menu.addItem(withTitle: "Page Thumbnails", action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "Format Sidebar", action: #selector(NSSplitViewController.toggleInspector(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Find and Replace", action: #selector(findAndReplace(_:)), keyEquivalent: "")
            item.menu = menu
            return item
        case Self.zoom:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Zoom"; item.paletteLabel = "Zoom"; item.toolTip = "Change how large the document looks"
            let menu = NSMenu()
            menu.addItem(withTitle: "125%", action: nil, keyEquivalent: "")
            for percent in [25, 50, 75, 100, 125, 150, 200, 300, 400] { let choice = menu.addItem(withTitle: "\(percent)%", action: #selector(chooseZoom(_:)), keyEquivalent: ""); choice.tag = percent; choice.target = self }
            menu.addItem(.separator())
            menu.addItem(withTitle: "Fit Width", action: #selector(fitWidth(_:)), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Fit Page", action: #selector(fitPage(_:)), keyEquivalent: "").target = self
            zoomButton.menu = menu
            zoomButton.isBordered = false
            zoomButton.setAccessibilityLabel("Zoom")
            item.view = zoomButton
            return item
        case Self.insert:
            let group = NSToolbarItemGroup(itemIdentifier: identifier)
            group.label = "Insert"; group.paletteLabel = "Insert"
            group.subitems = tools.prefix(4).map(make)
            return group
        default: return tools.first { $0.id == identifier.rawValue }.map(make)
        }
        func make(_ tool: Tool) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: .init(tool.id))
            item.label = tool.title; item.paletteLabel = tool.title; item.toolTip = tool.help
            item.image = image(tool.symbol, tool.title)
            item.isBordered = true
            item.action = tool.action; item.target = self
            return item
        }
    }

    private func followZoom() {
        withObservationTracking { zoomButton.menu?.items.first?.title = "\(Int((model.zoom * 100).rounded()))%"; _ = model.zoom } onChange: { [weak self] in Task { @MainActor in self?.followZoom() } }
        if zoomButton.menu != nil { zoomButton.synchronizeTitleAndSelectedItem() }
    }

    /// Buttons are normally checked again only after an event, which leaves them grey once a document has opened.
    private func followPhase() {
        withObservationTracking { _ = (model.session.phase, model.sheet) } onChange: { [weak self] in Task { @MainActor in self?.followPhase() } }
        window?.toolbar?.validateVisibleItems()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { isAvailable(item.action) }
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isAvailable(item.action) }
    private func isAvailable(_ action: Selector?) -> Bool {
        guard model.session.phase == .ready, window?.attachedSheet == nil else { return false }
        switch action {
        case #selector(openSelection(_:)), #selector(previewSelection(_:)), #selector(renameSelection(_:)): return model.selectedFile != nil
        case #selector(replaceSelection(_:)): return model.selection != nil && model.selectedPage == nil
        case #selector(adjustPlacement(_:)): return model.selectedPage != nil
        case #selector(matchFiles(_:)): return !model.session.unmatched.isEmpty
        case #selector(findNext(_:)), #selector(findPrevious(_:)): return !model.matches.isEmpty
        default: return true
        }
    }

    // MARK: Commands

    @objc func embedFile(_ sender: Any?) {
        model.chooseFiles("Choose PDFs, images or recordings to embed as icons.") { [model] urls in
            let page = model.page
            model.embed(urls, page: page, at: model.canvas?.visibleCentre(of: page) ?? CGPoint(x: 100, y: 100))
        }
    }
    @objc func orderedInsert(_ sender: Any?) { open(.orderedInsert([])) }
    @objc func importPages(_ sender: Any?) { model.chooseFiles("Choose PDFs whose pages should become pages of this document.", pdfOnly: true) { [model] in model.sheet = .importPages($0, after: nil) } }
    @objc func contentsEntries(_ sender: Any?) { open(.contents) }
    @objc func export(_ sender: Any?) { open(.export) }
    @objc func setPassword(_ sender: Any?) { open(.setPassword) }
    @objc func matchFiles(_ sender: Any?) { open(.match) }
    private func open(_ sheet: EditorModel.Sheet) { Task { await model.finishEditing(); model.sheet = sheet } }

    @objc func editInPages(_ sender: Any?) {
        model.attempt { [model] in try await model.session.editInPages(); model.isEditingInPages = true }
    }
    @objc func openSelection(_ sender: Any?) { model.openSelectedFile() }
    @objc func previewSelection(_ sender: Any?) { model.canvas?.togglePreview() }
    @objc func renameSelection(_ sender: Any?) { split.splitViewItems.last?.isCollapsed = false; NotificationCenter.default.post(name: .renameIcon, object: model) }
    @objc func replaceSelection(_ sender: Any?) { model.replaceSelection() }
    @objc func adjustPlacement(_ sender: Any?) { if let page = model.selectedPage { open(.placement(page.id)) } }

    @objc func find(_ sender: Any?) { model.isFinding = true; model.search() }
    @objc func findAndReplace(_ sender: Any?) { model.isReplacing = true; find(sender) }
    @objc func findNext(_ sender: Any?) { model.step(1) }
    @objc func findPrevious(_ sender: Any?) { model.step(-1) }

    @objc private func chooseZoom(_ sender: NSMenuItem) { model.canvas?.zoom(to: CGFloat(sender.tag) / 100) }
    private static let steps: [CGFloat] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]
    @objc func zoomIn(_ sender: Any?) { model.canvas?.zoom(to: Self.steps.first { $0 > model.zoom + 0.01 } ?? 4) }
    @objc func zoomOut(_ sender: Any?) { model.canvas?.zoom(to: Self.steps.last { $0 < model.zoom - 0.01 } ?? 0.25) }
    @objc func actualSize(_ sender: Any?) { model.canvas?.zoom(to: 1) }
    @objc func fitWidth(_ sender: Any?) { model.canvas?.zoomToFit(height: false) }
    @objc func fitPage(_ sender: Any?) { model.canvas?.zoomToFit(height: true) }
}

extension Notification.Name { static let renameIcon = Notification.Name("PagesToolsRenameIcon") }

/// Stops the hosted views' ideal sizes from resizing the window.
@MainActor protocol HostingSizing { func fitSplitView() }
extension NSHostingController: HostingSizing { func fitSplitView() { sizingOptions = [] } }
