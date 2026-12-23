import AppKit
import PagesToolsCore

/// Types over one paragraph of the page. Pages makes the change when editing ends.
@MainActor final class ParagraphEditor: NSTextView, NSTextViewDelegate {
    let paragraph: EditableParagraph
    private unowned let model: EditorModel
    private let storage = NSTextStorage()
    private let typing = UndoManager()
    /// What Pages said about each character, so formatting that wasn't touched goes back exactly as it came.
    private static let original = NSAttributedString.Key("PagesToolsStyle")
    private final class Style: NSObject { let value: TextStyle; init(_ value: TextStyle) { self.value = value } }

    init(paragraph: EditableParagraph, model: EditorModel, background: NSColor, images: [(picture: NSImage, size: CGSize)]) {
        self.paragraph = paragraph; self.model = model
        let layout = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: paragraph.frame.width + 2, height: .greatestFiniteMagnitude))
        storage.addLayoutManager(layout); layout.addTextContainer(container)
        container.lineFragmentPadding = 0; container.widthTracksTextView = true
        // The first line's extra space goes above it, which the page's own text doesn't have.
        let extra = max(0, paragraph.lineHeight - paragraph.characterHeight)
        super.init(frame: CGRect(x: paragraph.frame.minX, y: paragraph.frame.minY, width: paragraph.frame.width + 2, height: paragraph.frame.height + extra), textContainer: container)
        delegate = self
        isRichText = true; importsGraphics = false; usesFontPanel = true; allowsUndo = true
        isContinuousSpellCheckingEnabled = true; isGrammarCheckingEnabled = false
        isVerticallyResizable = true; isHorizontallyResizable = false
        minSize = CGSize(width: frame.width, height: paragraph.characterHeight)
        maxSize = CGSize(width: frame.width, height: .greatestFiniteMagnitude)
        textContainerInset = .zero
        container.exclusionPaths = paragraph.obstacles.map { NSBezierPath(rect: flip($0.space)) }
        backgroundColor = background
        // The page is white in dark mode too, so its text keeps its own colours.
        appearance = NSAppearance(named: .aqua)
        insertionPointColor = .controlAccentColor

        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = paragraph.lineHeight; style.maximumLineHeight = paragraph.lineHeight; style.alignment = paragraph.alignment
        var pictures = images[...]
        let text = NSMutableAttributedString()
        for (scalar, value) in zip(paragraph.text.unicodeScalars, paragraph.styles) {
            let piece = NSMutableAttributedString(string: String(scalar), attributes: Self.attributes(value))
            if scalar == "\u{fffc}", let next = pictures.popFirst() {
                let attachment = NSTextAttachment()
                attachment.image = next.picture; attachment.bounds = CGRect(origin: .zero, size: next.size)
                piece.addAttribute(.attachment, value: attachment, range: NSRange(location: 0, length: 1))
            }
            text.append(piece)
        }
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        storage.setAttributedString(text)
        defaultParagraphStyle = style
        typingAttributes = Self.attributes(paragraph.styles.first ?? TextStyle(font: "HelveticaNeue", size: 11, color: [0, 0, 0])).merging([.paragraphStyle: style]) { $1 }
        setAccessibilityLabel("Paragraph")
        fit()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// From the page's coordinates to this view's, which stay put while it grows downward.
    private func flip(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX - paragraph.frame.minX, y: paragraph.frame.maxY + max(0, paragraph.lineHeight - paragraph.characterHeight) - rect.maxY, width: rect.width, height: rect.height)
    }

    // The objects the text runs around stay visible, and can be clicked.
    override var isOpaque: Bool { paragraph.obstacles.isEmpty }
    override func drawBackground(in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        for obstacle in paragraph.obstacles {
            let rest = NSBezierPath(rect: bounds)
            rest.appendRect(flip(obstacle.object)); rest.windingRule = .evenOdd
            rest.addClip()
        }
        super.drawBackground(in: rect)
        NSGraphicsContext.restoreGraphicsState()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { paragraph.obstacles.contains { $0.object.contains(point) } ? nil : super.hitTest(point) }

    private static func attributes(_ style: TextStyle) -> [NSAttributedString.Key: Any] {
        [.font: NSFont(name: style.font, size: style.size) ?? .systemFont(ofSize: style.size), .foregroundColor: colour(style.color), original: Style(style)]
    }
    private static func colour(_ c: [Int]) -> NSColor { c.count == 3 ? NSColor(colorSpace: .genericRGB, components: c.map { CGFloat($0) / 65_535 } + [1], count: 4) : .black }

    private func style(_ attributes: [NSAttributedString.Key: Any]) -> TextStyle {
        let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: 11), colour = attributes[.foregroundColor] as? NSColor ?? .black
        let old = (attributes[Self.original] as? Style)?.value, plain = old.map(Self.attributes)
        let sameFont = plain?[.font] as? NSFont == font, sameColour = plain?[.foregroundColor] as? NSColor == colour
        if let old, sameFont, sameColour { return old }
        let rgb = colour.usingColorSpace(.genericRGB) ?? .black
        return TextStyle(font: sameFont ? old!.font : font.fontName, size: sameFont ? old!.size : font.pointSize,
                         color: sameColour ? old!.color : [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int(($0 * 65_535).rounded()) })
    }

    /// Keeps the first line where the page has it while the text grows downward.
    private func fit() {
        guard let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let height = max(layoutManager.usedRect(for: textContainer).height, paragraph.lineHeight), top = paragraph.frame.maxY + max(0, paragraph.lineHeight - paragraph.characterHeight)
        super.setFrameSize(CGSize(width: frame.width, height: height))
        setFrameOrigin(CGPoint(x: paragraph.frame.minX, y: top - height))
    }
    override func didChangeText() { super.didChangeText(); fit() }

    func offset(ofScalar index: Int) -> Int { String(String.UnicodeScalarView(string.unicodeScalars.prefix(index))).utf16.count }

    /// Hands the text to Pages and goes away once the page shows it.
    func commit(to session: DocumentSession) async {
        isEditable = false
        // The commands that ended the edit shouldn't act on this text.
        if window?.firstResponder === self { window?.makeFirstResponder(model.canvas) }
        let text = string.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var styles: [TextStyle] = [], at = 0
        for scalar in string.unicodeScalars {
            if !(scalar == "\n" && at > 0 && (string as NSString).character(at: at - 1) == 13) { styles.append(style(storage.attributes(at: at, effectiveRange: nil))) }
            at += scalar.utf16.count
        }
        await session.attempt { try await session.commit(paragraph, text: text, styles: styles) }
        removeFromSuperview()
    }

    // MARK: Behaviour

    func undoManager(for view: NSTextView) -> UndoManager? { typing }
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
    override func cancelOperation(_ sender: Any?) { Task { await model.finishEditing() } }
    func textViewDidChangeSelection(_ notification: Notification) { model.editorChange += 1 }
    func textDidChange(_ notification: Notification) { model.editorChange += 1 }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    /// Moving past the first or last line goes on to the next paragraph.
    override func moveUp(_ sender: Any?) { leave(sender, up: true) { super.moveUp(sender) } }
    override func moveDown(_ sender: Any?) { leave(sender, up: false) { super.moveDown(sender) } }
    private func leave(_ sender: Any?, up: Bool, _ move: () -> Void) {
        let before = selectedRange(), line = layoutManager.map { $0.lineFragmentRect(forGlyphAt: min($0.glyphIndexForCharacter(at: before.location), max(0, $0.numberOfGlyphs - 1)), effectiveRange: nil) } ?? .zero
        let isEdge = string.isEmpty || (up ? line.minY < 1 : line.maxY > bounds.height - paragraph.lineHeight * 0.6)
        guard before.length == 0, isEdge, let page = superview as? PageView else { return move() }
        let caret = firstRect(forCharacterRange: before, actualRange: nil), x = window.map { page.convert($0.convertPoint(fromScreen: caret.origin), from: nil).x } ?? frame.midX
        page.canvas.beginEditing(page: page.index, at: CGPoint(x: x, y: up ? frame.maxY + paragraph.lineHeight * 0.8 : frame.minY - paragraph.lineHeight * 0.8))
    }

    // MARK: Formatting, for the Format sidebar

    var currentFont: NSFont { (selectedRange().length > 0 ? storage.attribute(.font, at: selectedRange().location, effectiveRange: nil) : typingAttributes[.font]) as? NSFont ?? .systemFont(ofSize: 11) }
    var currentColour: NSColor { (selectedRange().length > 0 ? storage.attribute(.foregroundColor, at: selectedRange().location, effectiveRange: nil) : typingAttributes[.foregroundColor]) as? NSColor ?? .black }

    private func change(_ key: NSAttributedString.Key, _ new: (Any?) -> Any) {
        let range = selectedRange()
        if range.length > 0, shouldChangeText(in: range, replacementString: nil) {
            storage.beginEditing()
            storage.enumerateAttribute(key, in: range) { value, part, _ in storage.addAttribute(key, value: new(value), range: part) }
            storage.endEditing()
            didChangeText()
        }
        typingAttributes[key] = new(typingAttributes[key])
        model.editorChange += 1
        window?.makeFirstResponder(self)
    }
    func changeFont(_ edit: (NSFont) -> NSFont) { change(.font) { edit($0 as? NSFont ?? .systemFont(ofSize: 11)) } }
    func changeColour(_ colour: NSColor) { change(.foregroundColor) { _ in colour } }
}
