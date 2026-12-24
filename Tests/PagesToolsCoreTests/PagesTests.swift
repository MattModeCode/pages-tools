import AppKit
import PDFKit
import Testing
@testable import PagesToolsCore

/// These drive the real Pages app, so they only run when asked: PAGES=1 swift test
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PAGES"] != nil))
struct PagesTests {
    let folder: URL, undo = UndoManager()
    init() throws { folder = try temporaryFolder(); undo.groupsByEvent = false }

    func session(_ name: String, password: String? = nil) async throws -> DocumentSession {
        let session = try DocumentSession(data: fixture(name), title: "Test " + name, isProject: false)
        await session.start()
        if let password { await session.unlock(password) }
        #expect(session.phase == .ready)
        return session
    }
    func pdf(_ name: String, pages: Int = 2) throws -> URL {
        let url = folder.appending(path: name)
        try samplePDF(pages: pages, text: name).write(to: url)
        return url
    }
    func text(_ s: DocumentSession, _ page: Int) -> String { s.pdf?.page(at: page)?.string ?? "" }
    func keep(_ data: Data, _ name: String) throws { if let path = ProcessInfo.processInfo.environment["KEEP"] { try data.write(to: URL(filePath: path).appending(path: name)) } }
    func undoable(_ s: DocumentSession, _ work: () async throws -> Void) async throws {
        s.undoManager = undo
        undo.beginUndoGrouping()
        try await work()
        undo.endUndoGrouping()
        s.undoManager = nil
    }

    /// A request is cancelled when the one beside it fails. It must still wait for its process to end.
    @Test func cancelledRequest() async throws {
        for _ in 0..<40 {
            let request = Task { try await PagesBridge.run("return 1") }
            request.cancel()
            #expect(try await request.value == "1")
        }
    }

    @Test func lockedDocument() async throws {
        let s = try DocumentSession(data: fixture("locked.pages"), title: "Locked", isProject: false)
        await s.start()
        #expect(s.phase == .locked(hint: "the usual", wrong: false))
        await s.unlock("nope"); #expect(s.phase == .locked(hint: "the usual", wrong: true))
        await s.unlock("pässword1"); #expect(s.phase == .ready && s.hasPassword)
        #expect(text(s, 0).contains("Secret page text."))
        let saved = try s.projectData()
        #expect(ProjectFile.isLocked(saved))
        await s.close()
        #expect(!FileManager.default.fileExists(atPath: s.folder.path))
        let again = try DocumentSession(data: saved, title: "Locked", isProject: true)
        await again.start(); #expect(again.phase == .locked(hint: "the usual", wrong: false))
        await again.unlock("pässword1"); #expect(again.phase == .ready && text(again, 0).contains("Secret page text."))
        await again.close()
    }

    @Test func iconsLifeCycle() async throws {
        let s = try await session("long.pages")
        let a = try await s.add(pdf("Résumé 1.pdf")), b = try await s.add(pdf("Budget.pdf"))
        let pages = s.pageCount
        try await undoable(s) { try await s.embed([(a, 0, CGPoint(x: 500, y: 700)), (b, 2, CGPoint(x: 300, y: 60))]) }
        #expect(s.icons.map(\.role) == [.file(a.id), .file(b.id)])
        let icon = try #require(s.icons.first)
        #expect(abs(icon.frame.midX - 500) < 1.5 && abs(icon.frame.midY - 700) < 1.5 && abs(icon.frame.width - 72) < 1)
        try await s.move(icon, to: CGRect(x: 60, y: 30, width: 96, height: 118))
        let moved = try #require(s.icons.first { $0.role == .file(a.id) })
        #expect(abs(moved.frame.minX - 60) < 1.5 && abs(moved.frame.minY - 30) < 1.5 && abs(moved.frame.width - 96) < 1)
        try await undoable(s) { try await s.move(moved, toPage: 3, centre: CGPoint(x: 200, y: 400)) }
        let across = try #require(s.icons.first { $0.role == .file(a.id) })
        #expect(across.page == 3 && abs(across.frame.midX - 200) < 1.5 && abs(across.frame.midY - 400) < 1.5 && abs(across.frame.width - 96) < 1 && s.icons.count == 2)
        s.undoManager = undo; undo.undo(); await s.settleChanges(); s.undoManager = nil
        #expect(s.icons.first { $0.role == .file(a.id) }?.page == 0)
        var renamed = a; renamed.label = "CV"
        try await s.update(renamed, name: "Rename")
        #expect(s.icons.contains { $0.role == .file(a.id) && $0.name == "CV" && abs($0.frame.width - 96) < 1 })

        let project = try s.projectData()
        try await s.remove(try #require(s.icons.first { $0.role == .file(b.id) }))
        #expect(s.icons.count == 1 && s.usedFiles.map(\.id) == [a.id])
        s.undoManager = undo; undo.undo(); await s.settleChanges(); s.undoManager = nil
        #expect(s.icons.isEmpty && s.pageCount == pages)
        s.undoManager = undo; undo.redo(); await s.settleChanges(); s.undoManager = nil
        #expect(s.icons.count == 1)
        await s.close()

        let again = try DocumentSession(data: project, title: "Again", isProject: true)
        await again.start()
        #expect(again.phase == .ready && again.icons.count == 2 && again.file(a.id)?.label == "CV")
        for (format, name) in [(DocumentSession.ExportFormat.pdf, "icons.pdf"), (.word, "icons.docx")] { try keep(try await again.export(format, password: nil), name) }
        try keep(try await again.export(.word, password: "pw"), "icons-locked.docx")
        let out = try #require(PDFDocument(data: try await again.export(.pdf, password: nil)))
        #expect(out.pageCount == again.pageCount)
        var icons = 0
        for i in 0..<out.pageCount { icons += out.page(at: i)!.annotations.filter { $0.type == "FileAttachment" }.count }
        #expect(icons == 2)
        await again.close()
    }

    @Test func inlinePictureBecomesAnIcon() async throws {
        let s = try DocumentSession(data: fixture("inline.pages"), title: "Inline", isProject: false)
        await s.start()
        let picture = try #require(s.images.first)
        #expect(picture.isInline && picture.role == .picture && picture.frame.width > 20)
        try await s.replace(picture, with: try await s.add(pdf("Inline.pdf")))
        let icon = try #require(s.icons.first)
        #expect(icon.isInline && abs(icon.frame.width - picture.frame.width) < 1 && abs(icon.frame.height - picture.frame.height) < 1)
        try keep(try await s.export(.word, password: nil), "inline.docx"); try keep(try await s.export(.pdf, password: nil), "inline.pdf")
        await s.close()
    }

    /// Pages gives a size of zero for everything on pages it hasn't laid out, which mustn't be taken for inline.
    @Test func floatingPicturesOnEveryPage() async throws {
        let s = try await session("inline.pages")
        // Pictures nobody described, the last on a far page, which makes Pages forget the first page.
        for (page, x) in [(0, 60.0), (0, 400), (0, 230), (9, 100)] {
            try await s.bridge.addImage(s.artwork(for: try await s.add(pdf("X.pdf"))), page: page, frame: CGRect(x: x, y: 400, width: 72, height: 89), description: "")
        }
        try await s.refresh()
        #expect(s.images.filter(\.isInline).count == 1 && s.images.filter { !$0.isInline }.map { Int($0.frame.minX.rounded()) }.sorted() == [60, 100, 230, 400])
        let right = try #require(s.images.first { $0.page == 0 && abs($0.frame.minX - 400) < 2 })
        try await s.replace(right, with: try await s.add(pdf("Right.pdf")))
        let icon = try #require(s.icons.first)
        #expect(!icon.isInline && abs(icon.frame.minX - 400) < 2 && s.images.contains { $0.role == .picture && $0.page == 0 && abs($0.frame.minX - 60) < 2 })
        try await s.move(icon, to: icon.frame.offsetBy(dx: -40, dy: 50))
        #expect(s.icons.first.map { abs($0.frame.minX - 360) < 2 && !$0.isInline } == true)
        try await s.remove(try #require(s.images.first { $0.role == .picture && abs($0.frame.minX - 60) < 2 }))
        #expect(s.images.count == 4 && s.images.contains { abs($0.frame.minX - 230) < 2 } && s.images.filter(\.isInline).count == 1 && s.icons.count == 1 && !s.images.contains { abs($0.frame.minX - 60) < 2 })
        await s.close()
    }

    /// Autosave comes at any time and can't wait, so it gets the last finished state.
    @Test func savingDuringAChange() async throws {
        let s = try await session("long.pages")
        let first = try await s.add(pdf("First.pdf")), second = try await s.add(pdf("Second.pdf"))
        try await s.embed([(first, 0, CGPoint(x: 200, y: 240))])
        let change = Task { try await s.embed([(second, 0, CGPoint(x: 400, y: 240))]) }
        while s.activity == nil { await Task.yield() }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(s.activity != nil)
        let during = try s.projectData()
        try await change.value
        let after = try s.projectData()
        await s.close()
        for (data, names) in [(during, ["First.pdf"]), (after, ["First.pdf", "Second.pdf"])] {
            let again = try DocumentSession(data: data, title: "Again", isProject: true)
            await again.start()
            #expect(again.phase == .ready && again.icons.count == names.count && again.usedFiles.map(\.name).sorted() == names)
            await again.close()
        }
    }

    @Test func textBoxesThatSayTheSame() async throws {
        let s = try await session("long.pages")
        for x in [60, 170, 280, 390] { try await PagesBridge.run("tell page 1 of document id (item 1 of argv)\nset box to make new shape with properties {position:{\(x), 600}, width:90, height:40}\nset object text of box to \"Same\"\nend tell", [s.bridge.id]) }
        // Makes Pages forget where things are on the first page.
        try await s.embed([(try await s.add(pdf("Far.pdf")), 9, CGPoint(x: 200, y: 240))])
        for (x, new) in [(170, "Second"), (390, "Fourth")] {
            let p = try #require(try await s.paragraph(at: CGPoint(x: CGFloat(x) + 45, y: s.pageSize(0).height - 620), page: 0))
            #expect(p.text == "Same")
            try await s.commit(p, text: new, styles: Array(repeating: p.styles[0], count: new.count))
            #expect(s.snapshot.shapes.first { $0.text == new }.map { abs($0.frame.minX - CGFloat(x)) < 2 } == true)
        }
        await s.close()
    }

    @Test func editingTextKeepsFormatting() async throws {
        let s = try await session("long.pages")
        // Click a word on the first page and change one in the same paragraph.
        let page = try #require(s.pdf?.page(at: 0)), spot = try #require(page.string.flatMap { ($0 as NSString).range(of: "Bold part") })
        let box = try #require(PageMap.characters(on: page).bounds[spot.location])
        let p = try #require(try await s.paragraph(at: CGPoint(x: box.midX, y: box.midY), page: 0))
        #expect(p.text.contains("Bold part") && p.styles.count == p.text.unicodeScalars.count && Set(p.styles.map(\.font)).count > 1)
        #expect(p.frame.contains(CGPoint(x: box.midX, y: box.midY)) && p.text.unicodeScalars.dropFirst(p.caret).first == "B")
        let i = try #require(p.text.range(of: "Bold part")), at = p.text.unicodeScalars.distance(from: p.text.startIndex, to: i.lowerBound)
        let new = p.text.replacingOccurrences(of: "Bold part", with: "Bold and brave 🎈 part")
        var styles = p.styles
        styles.insert(contentsOf: Array(repeating: p.styles[at + 4], count: 12), at: at + 4)
        try await undoable(s) { try await s.commit(p, text: new, styles: styles) }
        #expect(text(s, 0).contains("Bold and brave"))
        let q = try #require(try await s.paragraph(at: CGPoint(x: box.midX, y: box.midY), page: 0))
        #expect(q.text == new && q.styles == styles)
        s.undoManager = undo; undo.undo(); await s.settleChanges(); s.undoManager = nil
        #expect(try await s.paragraph(at: CGPoint(x: box.midX, y: box.midY), page: 0)?.text == p.text)

        // Colour and size survive a round trip.
        let r = try #require(try await s.paragraph(at: CGPoint(x: box.midX, y: box.midY), page: 0))
        var coloured = r.styles
        for k in 0..<5 { coloured[k].size = 18; coloured[k].color = [0, 20_000, 50_000] }
        try await s.commit(r, text: r.text, styles: coloured)
        let t = try #require(try await s.paragraph(at: CGPoint(x: box.midX, y: box.midY), page: 0))
        #expect(t.styles.prefix(5).allSatisfy { $0.size == 18 && $0.color[2] > 40_000 } && t.styles[5] == r.styles[5])
        await s.close()
    }

    @Test func everyParagraphOnAPageCanBeClicked() async throws {
        let s = try await session("long.pages")
        for number in [1, 2, 20] {
            let page = try #require(s.pdf?.page(at: number)), string = try #require(page.string) as NSString
            for line in try #require(page.selection(for: page.bounds(for: .mediaBox))).selectionsByLine() {
                let words = (line.string ?? "").trimmingCharacters(in: .whitespaces), box = line.bounds(for: page)
                guard words.count > 20 else { continue }
                let p = try #require(try await s.paragraph(at: CGPoint(x: box.midX, y: box.midY), page: number))
                #expect(p.text.contains(words.prefix(18)) || p.text.contains(words.suffix(18)), "\(words)")
            }
            #expect(string.length > 100)
        }
        await s.close()
    }

    @Test func findAndReplace() async throws {
        let s = try await session("long.pages")
        let hits = s.find("bold part"); #expect(hits.count > 200)
        #expect(!s.rects(of: hits[0]).isEmpty)
        #expect(s.find("bold part", matchCase: true).isEmpty)
        try await s.replace(Array(hits.prefix(1)), with: "Swapped")
        #expect(s.find("Swapped").count == 1 && s.find("bold part").count == hits.count - 1)
        try await s.replace(s.find("bold part"), with: "Strong bit")
        #expect(s.find("bold part").isEmpty && s.find("Strong bit").count == hits.count - 1)
        await s.close()
    }

    @Test(arguments: [-1, 1, 30]) func importingPDFPages(after: Int) async throws {
        let s = try await session("long.pages")
        let before = s.pageCount, first = text(s, 0), next = after + 1 < before ? text(s, after + 1) : ""
        let (id, source) = try s.addSource(pdf("Slides.pdf", pages: 3))
        #expect(source.pageCount == 3)
        let last = min(after, before - 1)
        try await undoable(s) { try await s.importPages((0..<3).map { .init(source: id, sourceName: "Slides.pdf", index: $0, placement: PagePlacement()) }, after: last) }
        #expect(s.pageCount == before + 3, "after \(after)")
        for i in 0..<3 { #expect(text(s, last + 1 + i).contains("Slides.pdf page \(i + 1)"), "after \(after): page \(last + 1 + i)") }
        if after >= 0 { #expect(text(s, 0) == first) }
        if !next.isEmpty { #expect(text(s, last + 4).prefix(300) == next.prefix(300)) }
        #expect(s.images.filter { if case .importedPage = $0.role { $0.frame.width > 600 } else { false } }.count == 3)

        if after == 1 {
            // Text added before them pushes the pages along, and they follow.
            let page = try #require(s.pdf?.page(at: 0)), box = try #require(PageMap.characters(on: page).bounds[(page.string! as NSString).range(of: "Long document").location])
            let p = try #require(try await s.paragraph(at: CGPoint(x: box.midX, y: box.midY), page: 0))
            let more = p.text + String(repeating: "\nExtra line", count: 60)
            try await s.commit(p, text: more, styles: Array(repeating: p.styles[0], count: more.unicodeScalars.count))
            let homes = s.images.compactMap { image -> Int? in if case .importedPage = image.role { image.page } else { nil } }.sorted()
            #expect(homes.count == 3 && homes[0] > 2 && homes[2] == homes[0] + 2)
            for (i, home) in homes.enumerated() where homes.count == 3 { #expect(text(s, home).contains("Slides.pdf page \(i + 1)")) ; #expect(!text(s, home).contains("Extra line")) }

            // Crop one page, then remove one.
            let ids = s.state.pages.map(\.id)
            var half = PagePlacement(); half.mode = .fill; half.crop.bottom = 396
            try await s.setPlacement([ids[1]: half])
            #expect(s.importedPage(ids[1])?.placement == half && s.pageCount >= before + 3)
            try keep(try await s.export(.pdf, password: nil), "imported.pdf"); try keep(try await s.export(.word, password: nil), "imported.docx")
            let count = s.pageCount
            try await s.removeImportedPages([ids[0]])
            #expect(s.pageCount == count - 1 && s.state.pages.count == 2)
            try await s.removeImportedPages(Set(s.state.pages.map(\.id)))
            #expect(s.pageCount == count - 3 && s.state.pages.isEmpty)
        }
        await s.close()
    }

    @Test func contentsList() async throws {
        let s = try await session("long.pages")
        let a = try await s.add(pdf("Alpha.pdf")), b = try await s.add(pdf("Beta report with a longer name.pdf")), c = try await s.add(pdf("Gamma.pdf"))
        try await s.embed([(a, 1, CGPoint(x: 300, y: 40)), (b, 4, CGPoint(x: 300, y: 40)), (c, 9, CGPoint(x: 300, y: 40))])
        try await s.setContents(ContentsList(fileIDs: [a.id, b.id, c.id]), at: .startOfPage(0))
        let page = text(s, 0)
        #expect(page.contains("Embedded files") && page.contains("Alpha.pdf") && page.contains("Gamma.pdf"))
        try keep(try await s.export(.pdf, password: nil), "contents.pdf"); try keep(try await s.export(.word, password: nil), "contents.docx")
        let out = try #require(PDFDocument(data: try await s.export(.pdf, password: nil)))
        // Each entry opens its file, like the icon does.
        let entries = out.page(at: 0)!.annotations.filter { $0.type == "FileAttachment" }.sorted { $0.bounds.maxY > $1.bounds.maxY }.compactMap(\.contents)
        #expect(entries == [a.name, b.name, c.name] && out.pageCount == s.pageCount)

        var renamed = a; renamed.label = "Zeta"
        try await s.update(renamed, name: "Rename")
        #expect(text(s, 0).contains("Zeta") && !text(s, 0).contains("Alpha.pdf"))
        try await s.remove(try #require(s.icons.first { $0.role == .file(b.id) }))
        #expect(!text(s, 0).contains("Beta") && s.state.contents?.fileIDs == [a.id, c.id])
        let d = try await s.add(pdf("Delta.pdf"))
        try await s.replace(try #require(s.icons.first { $0.role == .file(c.id) }), with: d)
        #expect(!text(s, 0).contains("Gamma") && text(s, 0).contains("Delta.pdf") && s.state.contents?.fileIDs == [a.id, d.id])
        try await s.removeContents()
        #expect(!text(s, 0).contains("Embedded files") && !text(s, 0).contains("Zeta") && text(s, 0).contains("Long document"))
        // The first page ends in a bulleted list, which the contents list mustn't join.
        func bullets() -> Int { (0..<3).reduce(0) { $0 + text(s, $1).filter { $0 == "•" }.count } }
        let before = bullets(); #expect(before == 3)
        try await s.setContents(ContentsList(fileIDs: [a.id, d.id]), at: .endOfPage(0))
        #expect(bullets() == before && (text(s, 0) + text(s, 1)).contains("Delta.pdf"))
        // Next to an icon, the list stops short of it and still shows whole names.
        try await s.embed([(b, 0, CGPoint(x: 430, y: 660))])
        renamed.label = "Mountain photo.tiff"
        try await s.update(renamed, name: "Rename")
        try await s.setContents(ContentsList(fileIDs: [a.id, b.id, d.id]), at: .startOfPage(0))
        let icon = try #require(s.icons.first { $0.role == .file(b.id) }).frame
        for (name, number) in [("Mountain photo.tiff", "2"), ("Beta report with a longer name.pdf", "1")] {
            let match = try #require(s.find(name).first), row = try #require(s.rects(of: match).first)
            let line = try #require(s.pdf?.page(at: 0)?.selection(for: CGRect(x: 0, y: row.midY - 1, width: icon.minX, height: 2))?.string)
            #expect(icon.minY < row.midY && icon.maxY > row.midY && line.contains(name) && line.contains(" . . .") && line.hasSuffix(" " + number))
        }
        await s.close()
    }

    @Test func iconsOnNewPages() async throws {
        let s = try await session("long.pages"), before = s.pageCount
        try await s.embed([(try await s.add(pdf("A.pdf")), before, CGPoint(x: 100, y: 600)), (try await s.add(pdf("B.pdf")), before + 1, CGPoint(x: 100, y: 600))], newPages: 2)
        #expect(s.pageCount == before + 2 && s.icons.map(\.page) == [before, before + 1])
        // The header isn't body text, so it can't be edited here.
        let page = try #require(s.pdf?.page(at: 0)), box = try #require(PageMap.characters(on: page).bounds[(page.string! as NSString).range(of: "Header text").location])
        #expect(try await s.paragraph(at: CGPoint(x: box.midX, y: box.midY), page: 0) == nil)
        await s.close()
    }

    @Test func recoversWhenClosedInPages() async throws {
        let s = try await session("long.pages")
        try await PagesBridge.run("close (every document whose name starts with \"Test long.pages\") saving no")
        try await s.embed([(try await s.add(pdf("Late.pdf")), 0, CGPoint(x: 300, y: 300))])
        #expect(s.icons.count == 1)
        await s.close()
    }

    @Test func largeLockedDocument() async throws {
        let s = try DocumentSession(data: fixture("big.pages"), title: "Big", isProject: false)
        await s.start(); #expect(s.phase == .locked(hint: "h", wrong: false))
        await s.unlock("long pass"); #expect(s.phase == .ready && s.images.count == 1 && text(s, 0).contains("Large locked file."))
        await s.close()
    }

    @Test func pageLayoutDocument() async throws {
        let s = try await session("layout.pages")
        let p = try #require(try await s.paragraph(at: CGPoint(x: 120, y: 792 - 110), page: 0))
        #expect(p.text == "First box line one")
        try await s.commit(p, text: "Changed box line", styles: Array(repeating: p.styles[0], count: 16))
        #expect(text(s, 0).contains("Changed box line") && text(s, 0).contains("Second line of the box"))
        #expect(try await s.paragraph(at: CGPoint(x: 500, y: 60), page: 0) == nil)
        try await s.replace(s.find("shape"), with: "Form"); #expect(text(s, 0).contains("Form text"))
        try await s.embed([(try await s.add(pdf("In layout.pdf")), 0, CGPoint(x: 400, y: 200))])
        let (id, _) = try s.addSource(pdf("Slides.pdf", pages: 2))
        try await s.importPages((0..<2).map { .init(source: id, sourceName: "Slides.pdf", index: $0, placement: PagePlacement()) }, after: 0)
        #expect(s.pageCount == 3 && text(s, 1).contains("Slides.pdf page 1") && text(s, 2).contains("Slides.pdf page 2"))
        try await s.importPages([.init(source: id, sourceName: "Slides.pdf", index: 1, placement: PagePlacement())], after: -1)
        #expect(s.pageCount == 4 && text(s, 0).contains("Slides.pdf page 2") && text(s, 1).contains("Changed box line"))
        await #expect(throws: PagesError.self) { try await s.setContents(ContentsList(fileIDs: s.usedFiles.map(\.id)), at: .startOfPage(0)) }
        try await s.removeImportedPages(Set(s.state.pages.map(\.id)))
        #expect(s.pageCount == 1 && s.state.pages.isEmpty)
        await s.close()
    }
}
