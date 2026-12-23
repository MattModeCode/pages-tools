import AppKit
import Testing
@testable import PagesTools
@testable import PagesToolsCore

extension PagesTests {
    /// Everything about an icon can be done from the keyboard.
    @Test func keyboard() async throws {
        let s = try await session("long.pages")
        try await s.embed([(try s.add(pdf("A.pdf")), 0, CGPoint(x: 200, y: 600)), (try s.add(pdf("B.pdf")), 1, CGPoint(x: 300, y: 300))])
        let undo = UndoManager()
        s.undoManager = undo
        let model = EditorModel(session: s), canvas = PageCanvas(model: model)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 700), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.refresh()
        #expect(window.makeFirstResponder(canvas) && window.firstResponder === canvas)
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            window.firstResponder?.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        func settle(_ done: () -> Bool) async throws {
            for _ in 0..<300 where !done() || s.activity != nil { try await Task.sleep(for: .milliseconds(50)) }
            #expect(done()); canvas.refresh()
        }

        // Text runs along both sides of the icon, and none of it covers the icon.
        let parts = (canvas.pages[0].accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        let icon = try #require(parts.first { $0.accessibilityLabel() == "Icon for A.pdf" }).accessibilityFrame()
        let lines = parts.filter { $0.accessibilityRole() == .staticText }
        #expect(lines.count > 20 && !lines.contains { $0.accessibilityFrame().intersects(icon.insetBy(dx: 3, dy: 3)) })
        let beside = lines.filter { abs($0.accessibilityFrame().midY - icon.midY) < 10 }
        #expect(beside.count == 2)

        try press(48); #expect(model.selection == s.icons[0])
        try press(48); #expect(model.selection == s.icons[1])
        try press(48, .shift); #expect(model.selection == s.icons[0])
        let start = s.icons[0].frame
        // Down 10 points, then left 2: one change.
        try press(125, .shift); try press(123); try press(123)
        try await settle { abs(s.icons[0].frame.midY - (start.midY - 10)) < 0.6 && abs(s.icons[0].frame.midX - (start.midX - 2)) < 0.6 }
        #expect(model.selection == s.icons[0])
        try press(51)
        try await settle { s.icons.count == 1 }
        #expect(model.selection == nil)
        try press(48); try press(53); #expect(model.selection == nil)
        undo.undo()
        try await settle { s.icons.count == 2 }
        await s.close()
    }

    /// A paragraph must not jump when it's clicked: its lines break where Pages broke them.
    @Test func linesBreakLikePages() async throws {
        let s = try await session("long.pages"), model = EditorModel(session: s)
        var checked = 0
        for number in 1...2 {
            let page = try #require(s.pdf?.page(at: number))
            let lines = Set(try #require(page.selection(for: page.bounds(for: .mediaBox))).selectionsByLine().compactMap { $0.string?.trimmingCharacters(in: .whitespaces) })
            var seen = Set<Int>()
            for y in stride(from: 700.0, to: 90, by: -20) {
                // Paragraphs that go on to another page have lines that aren't on this one.
                guard let p = try await s.paragraph(at: CGPoint(x: 200, y: y), page: number), seen.insert(p.range.lowerBound).inserted,
                      p.frame.height > p.lineHeight * 1.5, let first = lines.first(where: { p.text.hasPrefix($0) }), !first.isEmpty, lines.contains(where: { p.text.hasSuffix($0) && !$0.isEmpty }) else { continue }
                let editor = ParagraphEditor(paragraph: p, model: model, background: .white, images: []), layout = try #require(editor.layoutManager)
                layout.ensureLayout(for: try #require(editor.textContainer))
                var glyph = 0
                while glyph < layout.numberOfGlyphs {
                    var range = NSRange()
                    layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range); glyph = NSMaxRange(range)
                    let line = (editor.string as NSString).substring(with: layout.characterRange(forGlyphRange: range, actualGlyphRange: nil)).trimmingCharacters(in: .whitespaces)
                    #expect(lines.contains(line)); checked += 1
                }
            }
        }
        #expect(checked > 30)
        await s.close()
    }
}
