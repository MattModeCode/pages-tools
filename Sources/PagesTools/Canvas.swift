import AppKit
import PagesToolsCore
import PDFKit
import Quartz
import SwiftUI

struct CanvasView: NSViewRepresentable {
    let model: EditorModel
    func makeNSView(context: Context) -> PageCanvas { PageCanvas(model: model) }
    func updateNSView(_ canvas: PageCanvas, context: Context) {
        // Reading these here is what makes SwiftUI call this again when they change.
        _ = (model.session.revision, model.selection, model.matches, model.matchIndex, model.isFinding, model.session.phase)
        canvas.refresh()
    }
}

/// The scrolling stack of pages.
@MainActor final class PageCanvas: NSScrollView, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    unowned let model: EditorModel
    private let stage = Stage()
    private(set) var pages: [PageView] = []
    private var shown = (session: ObjectIdentifier?.none, revision: -1)
    private var nudge: Task<Void, Never>?
    private static let gap: CGFloat = 24

    private final class Stage: NSView { override var isFlipped: Bool { true } }
    private final class CentringClipView: NSClipView {
        override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
            var rect = super.constrainBoundsRect(proposed)
            guard let size = documentView?.frame.size else { return rect }
            if size.width < rect.width { rect.origin.x = (size.width - rect.width) / 2 }
            return rect
        }
    }

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        contentView = CentringClipView()
        documentView = stage
        hasVerticalScroller = true; hasHorizontalScroller = true; autohidesScrollers = true
        allowsMagnification = true; minMagnification = 0.25; maxMagnification = 4
        backgroundColor = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.945, alpha: 1) }
        contentView.postsBoundsChangedNotifications = true
        model.canvas = self
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
        center.addObserver(self, selector: #selector(zoomed), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
        magnification = model.zoom
        setAccessibilityLabel("Document")
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Showing the document

    func refresh() {
        let session = model.session, id = ObjectIdentifier(session)
        if shown.session != id || shown.revision != session.revision, let pdf = session.pdf {
            let isNew = shown.session != id || shown.revision < 0 || pages.isEmpty
            shown = (id, session.revision)
            while pages.count > pdf.pageCount { pages.removeLast().removeFromSuperview() }
            while pages.count < pdf.pageCount { let view = PageView(index: pages.count, canvas: self); pages.append(view); stage.addSubview(view) }
            for (i, view) in pages.enumerated() { view.show(pdf.page(at: i), size: session.pageSize(i)) }
            arrange()
            model.refreshSelection()
            model.searchAgain()
            if isNew { DispatchQueue.main.async { self.scroll(to: 0) } }
        }
        for view in pages { view.overlay.needsDisplay = true; view.updateMatches() }
    }

    /// Keeps the same part of the page in the middle when the window or a sidebar changes width.
    override func setFrameSize(_ size: NSSize) {
        let old = contentView.bounds
        super.setFrameSize(size)
        guard contentView.bounds.width != old.width, !pages.isEmpty else { return }
        contentView.scroll(to: contentView.constrainBoundsRect(contentView.bounds.offsetBy(dx: old.midX - contentView.bounds.midX, dy: 0)).origin)
        reflectScrolledClipView(contentView)
    }

    private func arrange() {
        let width = (pages.map(\.pageSize.width).max() ?? 612) + 2 * Self.gap
        var y = Self.gap
        for page in pages {
            page.frame = CGRect(x: (width - page.pageSize.width) / 2, y: y, width: page.pageSize.width, height: page.pageSize.height)
            y += page.pageSize.height + Self.gap
        }
        stage.setFrameSize(CGSize(width: width, height: y))
        for page in pages { page.window?.invalidateCursorRects(for: page) }
    }

    @objc private func moved() {
        let middle = CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let page = pages.min { abs($0.frame.midY - middle.y) < abs($1.frame.midY - middle.y) }?.index ?? 0
        if model.page != page { DispatchQueue.main.async { self.model.page = page } }
    }
    @objc private func zoomed() { if model.zoom != magnification { model.zoom = magnification }; pages.forEach { $0.sharpen() } }

    func zoom(to value: CGFloat) {
        let centre = CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        setMagnification(min(max(value, minMagnification), maxMagnification), centeredAt: centre)
        zoomed()
    }
    func zoomToFit(height: Bool) {
        guard pages.indices.contains(model.page) else { return }
        let page = pages[model.page], room = contentView.frame.size, insets = contentInsets
        let wide = (room.width - 40) / page.pageSize.width, high = (room.height - insets.top - insets.bottom - 40) / page.pageSize.height
        let current = model.page
        zoom(to: height ? min(wide, high) : wide)
        scroll(to: current)
    }
    func scroll(to page: Int) {
        guard pages.indices.contains(page) else { return }
        let target = pages[page].frame
        contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: CGPoint(x: target.midX - contentView.bounds.width / 2, y: target.minY - Self.gap - contentInsets.top / magnification), size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }
    func reveal(_ rect: CGRect, on page: Int) { if pages.indices.contains(page) { pages[page].scrollToVisible(rect) } }
    func visibleCentre(of page: Int) -> CGPoint? {
        guard pages.indices.contains(page) else { return nil }
        let seen = pages[page].convert(documentVisibleRect, from: stage).intersection(pages[page].bounds)
        return seen.isEmpty ? nil : CGPoint(x: seen.midX, y: seen.midY)
    }

    // MARK: Editing text

    func beginEditing(page: Int, at point: CGPoint) {
        let session = model.session
        guard session.phase == .ready else { return }
        Task {
            await model.finishEditing()
            do {
                guard let paragraph = try await session.paragraph(at: point, page: page), model.session === session, pages.indices.contains(page) else {
                    if let text = session.pdf?.page(at: page)?.string, !text.isEmpty { model.hint = "This part of the document can only be changed in Pages." }
                    return
                }
                model.hint = nil
                let inline = session.images.filter { $0.page == page && $0.isInline && $0.frame.intersects(paragraph.frame) }.sorted { ($0.frame.minX) < ($1.frame.minX) }
                let editor = ParagraphEditor(paragraph: paragraph, model: model, background: pages[page].colour(near: paragraph.frame), images: inline.map { (pages[page].picture(of: $0.frame), $0.frame.size) })
                pages[page].addSubview(editor)
                window?.makeFirstResponder(editor)
                editor.setSelectedRange(NSRange(location: editor.offset(ofScalar: paragraph.caret), length: 0))
                model.editor = editor
            } catch { session.problem = error.localizedDescription }
        }
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { true }
    /// A scroll view passes the focus on to its content, which would leave the keyboard with nothing.
    override func becomeFirstResponder() -> Bool { true }

    override func keyDown(with event: NSEvent) {
        guard let selected = model.selection else {
            if event.keyCode == 48 { return selectNext(event.modifierFlags.contains(.shift) ? -1 : 1) }
            return super.keyDown(with: event)
        }
        let far = event.modifierFlags.contains(.shift) ? 10.0 : 1.0
        switch event.keyCode {
        case 51, 117: model.remove(selected)
        case 49: togglePreview()
        case 53: model.selection = nil
        case 48: selectNext(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 123: move(selected, dx: -far, dy: 0)
        case 124: move(selected, dx: far, dy: 0)
        case 125: move(selected, dx: 0, dy: -far)
        case 126: move(selected, dx: 0, dy: far)
        default: super.keyDown(with: event)
        }
    }
    @objc func delete(_ sender: Any?) { if let selected = model.selection { model.remove(selected) } }

    private func selectNext(_ by: Int) {
        let icons = model.session.icons
        guard !icons.isEmpty else { return }
        let now = icons.firstIndex { $0 == model.selection }
        let next = icons[((now ?? (by > 0 ? -1 : 0)) + by + icons.count) % icons.count]
        model.selection = next
        reveal(next.frame.insetBy(dx: -30, dy: -30), on: next.page)
        NSAccessibility.post(element: pages[next.page], notification: .layoutChanged)
    }

    /// Several arrow presses in a row become one change.
    private func move(_ image: PlacedImage, dx: CGFloat, dy: CGFloat) {
        guard !image.isInline, model.selectedPage == nil else { return NSSound.beep() }
        let view = pages[image.page], frame = (view.overlay.moving ?? image.frame).offsetBy(dx: dx, dy: dy)
        view.overlay.lift(image, to: frame)
        nudge?.cancel()
        nudge = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            view.place(image, at: frame)
        }
    }

    // MARK: Preview

    func togglePreview() {
        guard model.selectedFile != nil, let panel = QLPreviewPanel.shared() else { return }
        window?.makeFirstResponder(self)
        if panel.isVisible { panel.orderOut(nil) } else { panel.makeKeyAndOrderFront(nil) }
    }
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self; panel.delegate = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { model.selectedFile == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { model.selectedFile.map { model.session.previewURL(of: $0) as NSURL } }
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        guard let image = model.selection, pages.indices.contains(image.page), let window else { return .zero }
        return window.convertToScreen(pages[image.page].convert(image.frame, to: nil))
    }
}

/// One page. Its coordinates are the page's own: points, from the bottom left.
@MainActor final class PageView: NSView {
    let index: Int
    unowned let canvas: PageCanvas
    let overlay = Overlay()
    private(set) var pageSize = CGSize(width: 612, height: 792)
    private var page: PDFPage?
    private var document: PDFDocument?
    private var highlights: [(rect: CGRect, isCurrent: Bool)] = []
    private var isTargeted = false { didSet { overlay.isTargeted = isTargeted; overlay.needsDisplay = true } }
    private var model: EditorModel { canvas.model }

    init(index: Int, canvas: PageCanvas) {
        self.index = index; self.canvas = canvas
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipsToBounds = false
        shadow = { let s = NSShadow(); s.shadowColor = .black.withAlphaComponent(0.22); s.shadowBlurRadius = 5; s.shadowOffset = CGSize(width: 0, height: -1); return s }()
        overlay.page = self
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ page: PDFPage?, size: CGSize) {
        self.page = page
        document = page?.document // A page can't be drawn once its document is gone.
        pageSize = size
        overlay.drop()
        needsDisplay = true
        access = nil
    }

    /// Redraws at the resolution the zoom needs.
    func sharpen() {
        layer?.contentsScale = (window?.backingScaleFactor ?? 2) * max(1, canvas.magnification)
        overlay.layer?.contentsScale = layer?.contentsScale ?? 2
        needsDisplay = true; overlay.needsDisplay = true
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sharpen() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); sharpen() }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        NSColor.white.setFill(); bounds.fill()
        page?.draw(with: .mediaBox, to: context)
        for highlight in highlights {
            context.setBlendMode(.multiply)
            (highlight.isCurrent ? NSColor.systemYellow : NSColor.systemYellow.withAlphaComponent(0.35)).setFill()
            NSBezierPath(roundedRect: highlight.rect.insetBy(dx: -1, dy: 0), xRadius: 2, yRadius: 2).fill()
        }
    }

    func updateMatches() {
        let new: [(CGRect, Bool)] = !model.isFinding ? [] : model.matches.enumerated().filter { $0.element.page == index }.flatMap { i, match in model.session.rects(of: match).map { ($0, i == model.matchIndex) } }
        if new.map(\.0) != highlights.map(\.rect) || new.map(\.1) != highlights.map(\.isCurrent) { highlights = new; needsDisplay = true }
    }

    /// A copy of part of the page, for dragging.
    func picture(of rect: CGRect) -> NSImage {
        NSImage(size: rect.size, flipped: false) { [page, document] _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: -rect.minX, y: -rect.minY)
            page?.draw(with: .mediaBox, to: context)
            return document != nil
        }
    }

    /// The background behind some text, so the editor that covers it matches.
    func colour(near rect: CGRect) -> NSColor {
        let spot = CGRect(x: rect.minX - 3, y: rect.maxY + 1, width: 1, height: 1)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return .white }
        context.setFillColor(.white); context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        context.translateBy(x: -spot.minX, y: -spot.minY)
        page?.draw(with: .mediaBox, to: context)
        return bitmap.colorAt(x: 0, y: 0) ?? .white
    }

    // MARK: Mouse

    private var images: [PlacedImage] { model.session.images.filter { $0.page == index && !$0.frame.isEmpty } }
    private func image(at point: CGPoint) -> PlacedImage? {
        let hits = images.filter { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
        // Imported pages lie behind everything else on their page.
        return hits.last { if case .importedPage = $0.role { false } else { true } } ?? hits.last
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
        for image in images { addCursorRect(image.frame, cursor: .arrow) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(canvas)
        guard model.session.phase == .ready else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let selected = model.selection, selected.page == index, let handle = overlay.handle(at: point, of: selected) { return resize(selected, handle, from: point) }
        guard let image = image(at: point) else {
            model.selection = nil
            return canvas.beginEditing(page: index, at: point)
        }
        Task { await model.finishEditing() }
        model.selection = image
        if event.clickCount == 2 {
            if model.selectedFile != nil { model.openSelectedFile() } else if let page = model.selectedPage { model.sheet = .placement(page.id) }
            return
        }
        if model.selectedPage == nil, !image.isInline { drag(image, from: point) }
    }

    private func track(_ body: (CGPoint, NSEvent) -> Void) {
        while let event = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if event.type == .leftMouseUp { break }
            autoscroll(with: event)
            body(convert(event.locationInWindow, from: nil), event)
        }
    }

    private func drag(_ image: PlacedImage, from start: CGPoint) {
        var frame = image.frame, isMoving = false, last = start
        track { point, event in
            last = point
            if !isMoving, hypot(point.x - start.x, point.y - start.y) < 3 / canvas.magnification { return }
            isMoving = true
            frame = image.frame.offsetBy(dx: point.x - start.x, dy: point.y - start.y)
            // Holding Command turns the guides off, as in Pages.
            overlay.guides = event.modifierFlags.contains(.command) ? [] : snap(&frame, ignoring: image)
            overlay.lift(image, to: frame, label: "x: \(Length.text(frame.minX))   y: \(Length.text(pageSize.height - frame.maxY))")
        }
        overlay.guides = []; overlay.label = nil
        guard isMoving else { return }
        if !bounds.contains(last), case .file = image.role, let target = canvas.pages.first(where: { $0.bounds.contains($0.convert(last, from: self)) }) {
            let centre = target.convert(CGPoint(x: frame.midX, y: frame.midY), from: self)
            overlay.drop()
            return model.attempt { [model] in
                try await model.session.move(image, toPage: target.index, centre: centre)
                model.refreshSelection()
            }
        }
        frame.origin.x = min(max(frame.minX, 0), pageSize.width - frame.width); frame.origin.y = min(max(frame.minY, 0), pageSize.height - frame.height)
        place(image, at: frame)
    }

    func place(_ image: PlacedImage, at frame: CGRect) {
        overlay.lift(image, to: frame)
        Task {
            await model.session.attempt { try await model.session.move(image, to: frame, name: abs(frame.width - image.frame.width) > 0.5 ? "Resize" : "Move") }
            overlay.drop()
        }
    }

    /// Lines the frame up with the page and with other objects, and returns the guides to draw.
    private func snap(_ frame: inout CGRect, ignoring image: PlacedImage) -> [Overlay.Guide] {
        let others = images.filter { $0 != image && $0.frame.width < pageSize.width * 0.95 }.map(\.frame), reach = 5 / canvas.magnification
        func best(_ edges: [CGFloat], _ targets: [CGFloat]) -> (shift: CGFloat, at: CGFloat)? {
            var found: (shift: CGFloat, at: CGFloat)?
            for edge in edges { for target in targets where abs(target - edge) < min(reach, abs(found?.shift ?? .infinity)) { found = (target - edge, target) } }
            return found
        }
        var guides: [Overlay.Guide] = []
        if let x = best([frame.midX, frame.minX, frame.maxX], [pageSize.width / 2, 0, pageSize.width] + others.flatMap { [$0.midX, $0.minX, $0.maxX] }) { frame.origin.x += x.shift; guides.append(.vertical(x.at)) }
        if let y = best([frame.midY, frame.minY, frame.maxY], [pageSize.height / 2, 0, pageSize.height] + others.flatMap { [$0.midY, $0.minY, $0.maxY] }) { frame.origin.y += y.shift; guides.append(.horizontal(y.at)) }
        return guides
    }

    private func resize(_ image: PlacedImage, _ handle: CGPoint, from start: CGPoint) {
        guard !image.isInline, model.selectedPage == nil else { return }
        let old = image.frame, anchor = CGPoint(x: old.minX + (1 - handle.x) * old.width, y: old.minY + (1 - handle.y) * old.height)
        var frame = old
        track { point, _ in
            // Icons keep their proportions, because Pages sizes images by width.
            let wide = handle.x == 0.5 ? 0 : abs(point.x - anchor.x) / old.width, high = handle.y == 0.5 ? 0 : abs(point.y - anchor.y) / old.height
            let width = min(max(24, old.width * max(wide, high)), pageSize.width), height = width * old.height / old.width
            frame = CGRect(x: anchor.x - (1 - handle.x) * width, y: anchor.y - (1 - handle.y) * height, width: width, height: height)
            overlay.lift(image, to: frame, label: "w: \(Length.text(width))   h: \(Length.text(height))")
        }
        overlay.label = nil
        if frame != old { place(image, at: frame) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let image = image(at: convert(event.locationInWindow, from: nil)) else { return nil }
        window?.makeFirstResponder(canvas)
        model.selection = image
        let menu = NSMenu(), actions = EditorWindowController.self
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "") }
        switch image.role {
        case .file:
            add("Open", #selector(actions.openSelection(_:))); add("Preview", #selector(actions.previewSelection(_:))); add("Rename", #selector(actions.renameSelection(_:))); add("Replace File…", #selector(actions.replaceSelection(_:)))
        case .importedPage: add("Placement and Crop…", #selector(actions.adjustPlacement(_:)))
        case .picture: add("Replace with File Icon…", #selector(actions.replaceSelection(_:)))
        }
        menu.addItem(.separator())
        add("Delete", #selector(PageCanvas.delete(_:)))
        return menu
    }

    // MARK: Dropping files

    private func accepts(_ sender: NSDraggingInfo) -> Bool {
        guard model.session.phase == .ready else { return false }
        return !urls(sender).isEmpty || sender.draggingPasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self])
    }
    private func urls(_ sender: NSDraggingInfo) -> [URL] { sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [] }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { isTargeted = accepts(sender); return isTargeted ? .copy : [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { isTargeted ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { isTargeted = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isTargeted = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil), files = urls(sender)
        if !files.isEmpty { DispatchQueue.main.async { [self] in model.drop(files, page: index, at: point) }; return true }
        // Voice Memos and Photos hand over a promise and write the file afterwards.
        guard let promises = sender.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty else { return false }
        let folder = FileManager.default.temporaryDirectory.appending(path: "PagesToolsDrop-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var received: [URL] = [], left = promises.reduce(0) { $0 + max(1, $1.fileTypes.count) }
        for promise in promises {
            promise.receivePromisedFiles(atDestination: folder, operationQueue: .main) { [self] url, error in
                MainActor.assumeIsolated {
                    if error == nil { received.append(url) }
                    left -= 1
                    guard left == 0 else { return }
                    if received.isEmpty { model.session.problem = "The files couldn’t be read." } else { model.drop(received, page: index, at: point) }
                }
            }
        }
        return true
    }

    // MARK: Accessibility

    private final class AccessItem: NSAccessibilityElement {
        var press: () -> Void = {}
        /// Worked out when asked for, so it is right at any zoom and scroll position.
        var place: () -> CGRect = { .zero }
        override func accessibilityFrame() -> NSRect { place() }
        override func isAccessibilityEnabled() -> Bool { true }
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }
    private var access: [Any]?

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Page \(index + 1) of \(canvas.pages.count)" }
    override func accessibilityChildren() -> [Any]? {
        let editor = subviews.filter { $0 is ParagraphEditor }
        if let access { return editor + access }
        func item(_ role: NSAccessibility.Role, _ label: String, _ frame: CGRect, _ press: @escaping () -> Void) -> AccessItem {
            let element = AccessItem()
            element.setAccessibilityRole(role); element.setAccessibilityLabel(label)
            element.setAccessibilityParent(self)
            element.place = { [weak self] in self.flatMap { view in view.window?.convertToScreen(view.convert(frame, to: nil)) } ?? .zero }
            element.press = press
            return element
        }
        var out: [Any] = images.map { image in
            let name = switch image.role {
            case .file(let id): "Icon for \(model.session.file(id)?.label ?? image.name)"
            case .importedPage: "PDF page: \(image.name)"
            case .picture: image.name.isEmpty ? "Picture" : "Picture: \(image.name)"
            }
            return item(.button, name, image.frame) { [canvas, model] in canvas.window?.makeFirstResponder(canvas); model.selection = image }
        }
        if let page, let lines = page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine() {
            for line in lines {
                let whole = line.bounds(for: page)
                // Text on both sides of an icon is one line to PDFKit. Its box would cover the icon.
                var parts = [whole]
                for image in images where !image.isInline {
                    parts = parts.flatMap { part in
                        guard part.intersects(image.frame.insetBy(dx: 1, dy: 1)) else { return [part] }
                        let left = CGRect(x: part.minX, y: part.minY, width: image.frame.minX - part.minX, height: part.height)
                        let right = CGRect(x: image.frame.maxX, y: part.minY, width: part.maxX - image.frame.maxX, height: part.height)
                        return [left, right].filter { $0.size.width > 4 }
                    }
                }
                if parts.isEmpty { parts = [whole] }
                for box in parts {
                    let string = parts.count == 1 ? line.string : page.selection(for: box.insetBy(dx: 0, dy: box.height * 0.3))?.string
                    // PDFKit reads pictures as U+FFFC.
                    guard let text = string?.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                    out.append(item(.staticText, text, box) { [canvas, index] in canvas.beginEditing(page: index, at: CGPoint(x: box.midX, y: box.midY)) })
                }
            }
        }
        access = out
        return editor + out
    }
}

/// Everything drawn over a page that isn't part of it: handles, guides, and an icon being dragged.
@MainActor final class Overlay: NSView {
    enum Guide { case vertical(CGFloat), horizontal(CGFloat) }
    unowned var page: PageView!
    var guides: [Guide] = []
    var label: String?
    var isTargeted = false
    private(set) var moving: CGRect?
    private var lifted: (image: PlacedImage, picture: NSImage)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func lift(_ image: PlacedImage, to frame: CGRect, label: String? = nil) {
        if lifted?.image != image { lifted = (image, page.picture(of: image.frame)) }
        moving = frame; self.label = label
        needsDisplay = true
    }
    func drop() { lifted = nil; moving = nil; label = nil; needsDisplay = true }

    private var scale: CGFloat { 1 / page.canvas.magnification }

    /// Handle positions as fractions of the frame, from its bottom left.
    private static let spots = [0, 0.5, 1].flatMap { x in [0, 0.5, 1].map { CGPoint(x: x, y: $0) } }.filter { $0 != CGPoint(x: 0.5, y: 0.5) }
    func handle(at point: CGPoint, of image: PlacedImage) -> CGPoint? {
        guard !image.isInline else { return nil }
        return Self.spots.first { hypot(image.frame.minX + $0.x * image.frame.width - point.x, image.frame.minY + $0.y * image.frame.height - point.y) < 7 * scale }
    }

    override func draw(_ dirtyRect: NSRect) {
        let model = page.canvas.model
        if isTargeted {
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5 * scale, dy: 1.5 * scale)); path.lineWidth = 3 * scale; path.stroke()
        }
        if let lifted, let moving {
            if moving != lifted.image.frame { NSColor.white.setFill(); lifted.image.frame.insetBy(dx: -0.5, dy: -0.5).fill() }
            lifted.picture.draw(in: moving)
        }
        if model.sheet == nil {
            // Icons without a file need attention.
            for image in model.session.unmatched where image.page == page.index && image.role != .picture { badge(image.frame) }
        }
        if let selected = model.selection, selected.page == page.index {
            let frame = moving ?? selected.frame
            NSColor(srgbRed: 0.42, green: 0.55, blue: 0.82, alpha: 1).setStroke()
            let outline = NSBezierPath(rect: frame); outline.lineWidth = scale; outline.stroke()
            if !selected.isInline, model.selectedPage == nil {
                for spot in Self.spots {
                    let side = 7 * scale, box = CGRect(x: frame.minX + spot.x * frame.width - side / 2, y: frame.minY + spot.y * frame.height - side / 2, width: side, height: side)
                    NSColor.white.setFill(); box.fill()
                    NSColor(white: 0.25, alpha: 1).setStroke()
                    let path = NSBezierPath(rect: box); path.lineWidth = scale; path.stroke()
                }
            }
        }
        NSColor.systemYellow.setStroke()
        for guide in guides {
            let path = NSBezierPath(); path.lineWidth = scale
            switch guide {
            case .vertical(let x): path.move(to: CGPoint(x: x, y: 0)); path.line(to: CGPoint(x: x, y: bounds.maxY))
            case .horizontal(let y): path.move(to: CGPoint(x: 0, y: y)); path.line(to: CGPoint(x: bounds.maxX, y: y))
            }
            path.stroke()
        }
        if let label, let moving {
            let text = NSAttributedString(string: label, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11 * scale, weight: .medium), .foregroundColor: NSColor.white])
            let size = text.size(), box = CGRect(x: moving.midX - size.width / 2 - 7 * scale, y: moving.minY - size.height - 16 * scale, width: size.width + 14 * scale, height: size.height + 6 * scale)
            NSColor(white: 0.12, alpha: 0.88).setFill(); NSBezierPath(roundedRect: box, xRadius: 6 * scale, yRadius: 6 * scale).fill()
            text.draw(at: CGPoint(x: box.minX + 7 * scale, y: box.minY + 3 * scale))
        }
    }

    private func badge(_ frame: CGRect) {
        let side = 18 * scale, box = CGRect(x: frame.maxX - side * 0.6, y: frame.maxY - side * 0.6, width: side, height: side)
        NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "No file")?.withSymbolConfiguration(.init(paletteColors: [.black, .systemYellow]))?.draw(in: box)
    }
}
