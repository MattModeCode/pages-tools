import AppKit
import PDFKit
import Testing
@testable import PagesToolsCore

func fixture(_ name: String) throws -> Data { try Data(contentsOf: Bundle.module.resourceURL!.appending(path: "Fixtures/" + name)) }

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "PagesToolsTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func samplePDF(pages: Int, size: CGSize = CGSize(width: 612, height: 792), text: String = "Sample") -> Data {
    let data = NSMutableData()
    var box = CGRect(origin: .zero, size: size)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for i in 1...pages {
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(text) page \(i)", attributes: [.font: NSFont.systemFont(ofSize: 24)]))
        context.textPosition = CGPoint(x: 72, y: size.height - 120)
        CTLineDraw(line, context)
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

@Suite struct ZipTests {
    @Test func roundTrips() throws {
        var zip = ZipArchive()
        zip["a.txt"] = Data("hello".utf8); zip["dir/é.bin"] = Data(repeating: 7, count: 100_000); zip["empty"] = Data()
        for compress in [false, true] {
            let back = try ZipArchive(zip.data(compress: compress))
            #expect(back.names == zip.names)
            #expect(back["dir/é.bin"] == zip["dir/é.bin"]); #expect(back["empty"] == Data())
        }
        #expect(try zip.data(compress: true).count < 5_000)
    }
    @Test func refusesDamage() throws {
        var zip = ZipArchive(); zip["a"] = Data(repeating: 1, count: 500)
        var data = try zip.data(); data[100] ^= 1
        #expect(throws: ZipArchive.Failure.self) { try ZipArchive(data) }
        #expect(throws: ZipArchive.Failure.self) { try ZipArchive(Data("not a zip at all, really".utf8)) }
    }
}

@Suite struct LockTests {
    @Test func unlocksPagesDocument() throws {
        let lock = try #require(PagesLock(ZipArchive(fixture("locked.pages"))))
        #expect(lock.hint == "the usual")
        #expect(throws: PagesLock.Failure.wrongPassword) { try lock.unlock("password1") }
        let plain = try ZipArchive(lock.unlock("pässword1"))
        #expect(plain[".iwpv2"] == nil)
        let document = try IWA.decompress(plain["Index/Document.iwa"]!, name: "")
        #expect(String(decoding: document, as: UTF8.self).contains("Secret page text."))
        // A decomposed accent is the same password.
        #expect((try? lock.unlock("pa\u{308}ssword1")) != nil)
    }
    @Test func unprotectedDocumentHasNoLock() throws { #expect(PagesLock(try ZipArchive(fixture("wrapped-images.pages"))) == nil) }

    @Test func projectLock() throws {
        let key = ProjectFile.Key(password: "s3cret", hint: "h"), sealed = try ProjectFile.lock(Data("content".utf8), with: key)
        #expect(ProjectFile.isLocked(sealed)); #expect(ProjectFile.hint(sealed) == "h")
        #expect(sealed.range(of: Data("content".utf8)) == nil)
        #expect(try ProjectFile.unlock(sealed, password: "s3cret").0 == Data("content".utf8))
        #expect(throws: PagesLock.Failure.wrongPassword) { try ProjectFile.unlock(sealed, password: "S3cret") }
    }
    @Test func projectCannotWriteOutsideItsFolder() throws {
        var state = ProjectState()
        state.files = [EmbeddedFile(id: "../../evil", name: "x.pdf", label: "x", kind: .pdf, size: 1, duration: nil, showsThumbnail: false)]
        var zip = ZipArchive()
        zip["project.json"] = try JSONEncoder().encode(state); zip["document.pages"] = Data(); zip["files/../../evil/x.pdf"] = Data("x".utf8)
        let folder = try temporaryFolder()
        #expect(throws: ZipArchive.Failure.self) { try ProjectFile.unpack(zip.data(), document: folder.appending(path: "d.pages"), folder: folder) }
    }
}

@Suite struct IWATests {
    @Test func findsFloatingObjects() throws {
        let boxes = try IWA.floating(in: ZipArchive(fixture("layout.pages")))
        #expect(boxes == [.init(page: 0, isImage: false, frame: CGRect(x: 80, y: 100, width: 300, height: 120), text: "First box line one\nSecond line of the box"),
                          .init(page: 0, isImage: false, frame: CGRect(x: 100, y: 400, width: 200, height: 80), text: "Shape text")])
        // The only picture in this one is in a line of text.
        #expect(try IWA.floating(in: ZipArchive(fixture("inline.pages"))).isEmpty)
    }
    @MainActor @Test func textRunsAroundObjects() {
        // Lines 14 points apart from y = 200 down to 60, 0 to 300 wide, with characters every 10 points where `free` says so.
        func page(_ free: (CGFloat, CGFloat) -> Bool) -> [CGRect] {
            stride(from: 200.0, through: 60, by: -14).flatMap { y in stride(from: 0.0, to: 300, by: 10).filter { free($0, y) }.map { CGRect(x: $0, y: y, width: 9, height: 10) } }
        }
        let object = CGRect(x: 100, y: 110, width: 60, height: 50), band: (CGFloat) -> Bool = { $0 > 95 && $0 < 170 }
        func space(_ free: @escaping (CGFloat, CGFloat) -> Bool) -> CGRect? { DocumentSession.obstacles([object], among: page(free), column: 0...300, lineHeight: 14).first?.space }
        #expect(space { x, y in !band(y) || x < 80 || x > 175 }.map { $0.minX == 88 && $0.maxX == 172 && $0.minY >= 98 && $0.maxY <= 172 } == true)
        #expect(space { x, y in !band(y) || x < 80 }.map { $0.minX == 88 && $0.maxX == 300 } == true)
        #expect(space { _, y in !band(y) }.map { $0.minX == 0 && $0.maxX == 300 } == true)
        #expect(space { _, _ in true } == nil)
    }
    @MainActor @Test func fillsInMissingFrames() {
        func item(_ page: Int, _ index: Int, _ text: String, _ x: CGFloat) -> PagesSnapshot.Item { .init(page: page, index: index, text: text, fileName: "", frame: CGRect(x: x, y: 0, width: x > 0 ? 10 : 0, height: x > 0 ? 10 : 0)) }
        func floating(_ page: Int, _ text: String, _ x: CGFloat) -> IWA.Floating { .init(page: page, isImage: true, frame: CGRect(x: x, y: 0, width: 10, height: 10), text: text) }
        let filled = DocumentSession.fill([item(0, 1, "a", 0), item(0, 2, "a", 50), item(1, 1, "a", 0), item(1, 2, "inline", 0)], from: [floating(0, "a", 50), floating(0, "a", 90), floating(1, "a", 30)])
        #expect(filled.map(\.frame.minX) == [90, 50, 30, 0])
    }
    @Test func removesWrapOnlyWhereAsked() throws {
        var zip = try ZipArchive(fixture("wrapped-images.pages"))
        let before = zip.names.filter { $0.hasSuffix(".iwa") }.map { zip[$0]! }
        #expect(try IWA.removeTextWrap(in: &zip, tokens: ["page 2", "page 4", "page 9"]) == ["page 2", "page 4"])
        let old = try IWA.decompress(fixtureMember("Index/Document.iwa"), name: ""), new = try IWA.decompress(zip["Index/Document.iwa"]!, name: "")
        let changed = zip4(old, new)
        #expect(old.count == new.count && changed.count == 2 && changed.allSatisfy { $0 == [4, 5] })
        #expect(before.count == zip.names.filter { $0.hasSuffix(".iwa") }.count)
    }
    private func fixtureMember(_ name: String) throws -> Data { try ZipArchive(fixture("wrapped-images.pages"))[name]! }
    private func zip4(_ a: [UInt8], _ b: [UInt8]) -> [[UInt8]] { zip(a, b).filter { $0 != $1 }.map { [$0, $1] } }
}

@Suite struct TextTests {
    let plain = TextStyle(font: "A", size: 11, color: [0, 0, 0]), bold = TextStyle(font: "B", size: 11, color: [0, 0, 0])

    /// Applies operations the way Pages does, to check they really produce the new text and styles.
    func simulate(_ text: String, _ styles: [TextStyle], _ ops: [TextOp]) -> (String, [TextStyle]) {
        var t = Array(text.unicodeScalars), s = styles
        for op in ops {
            switch op {
            case .setAll(let v): t = Array(v.unicodeScalars); s = Array(repeating: plain, count: t.count)
            case .set(let i, let v): let n = Array(v.unicodeScalars), k = s[i]; t.replaceSubrange(i...i, with: n); s.replaceSubrange(i...i, with: Array(repeating: k, count: n.count))
            case .delete(let r): t.removeSubrange(r); s.removeSubrange(r)
            case .font(let r, let v): for i in r { s[i].font = v }
            case .size(let r, let v): for i in r { s[i].size = v }
            case .color(let r, let v): for i in r { s[i].color = v }
            }
        }
        return (TextEdit.string(t), s)
    }
    func check(_ full: String, _ range: Range<Int>, _ new: String, style: (Int) -> TextStyle) throws -> [TextOp] {
        let text = Array(full.unicodeScalars), old = text.indices.map(style), styles = (0..<new.unicodeScalars.count).map(style)
        let ops = try TextEdit.ops(text: text, range: range, old: Array(old[range]), new: Array(new.unicodeScalars), styles: styles)
        let (t, s) = simulate(full, old, ops)
        var expected = text; expected.replaceSubrange(range, with: Array(new.unicodeScalars))
        #expect(t == TextEdit.string(expected))
        #expect(Array(s[range.lowerBound..<range.lowerBound + styles.count]) == styles)
        return ops
    }

    @Test func smallEditTouchesLittle() throws {
        let ops = try check("First\nThe quick brown fox\nLast", 6..<25, "The quick red fox", style: { _ in plain })
        #expect(ops.count <= 2)
    }
    @Test func editsOfEveryKind() throws {
        let full = "One\nTwo words here\n\nEnd 👨‍👩‍👧 é", n = full.unicodeScalars.count
        for new in ["", "Two", "Two words here now", "Zero Two words here", "two WORDS HERE", "A\nB\nC", "👍🏽 words e\u{301}"] {
            _ = try check(full, 4..<18, new) { $0 % 3 == 0 ? bold : plain }
        }
        _ = try check(full, 19..<19, "filled in") { _ in bold }
        _ = try check(full, 20..<n, "Fin") { _ in plain }
        _ = try check("", 0..<0, "Fresh") { _ in bold }
        _ = try check("x\n", 2..<2, "after") { _ in plain }
    }
    @Test func restylingAloneLeavesTextAlone() throws {
        let text = Array("abcdef".unicodeScalars)
        let ops = try TextEdit.ops(text: text, range: 0..<6, old: Array(repeating: plain, count: 6), new: text, styles: [plain, plain, bold, bold, plain, plain])
        #expect(ops == [.font(2..<4, "B")])
    }
    @Test func inlineImagesAreKept() throws {
        let ops = try check("see \u{fffc} there", 0..<11, "see it \u{fffc} there", style: { _ in plain })
        #expect(!ops.contains { if case .set(4, _) = $0 { true } else { false } })
        #expect(throws: TextEdit.Failure.noAnchor) {
            try TextEdit.ops(text: ["\u{fffc}"], range: 0..<1, old: [plain], new: ["\u{fffc}", "a"], styles: [plain, plain])
        }
    }
    @Test func randomEdits() throws {
        var random = SystemRandomNumberGenerator()
        let letters = Array("ab \n\u{fffc}é👍")
        for _ in 0..<400 {
            func make(_ n: Int) -> String { String((0..<n).map { _ in letters.randomElement(using: &random)! }) }
            let full = "start" + make(12) + "end", new = "s" + make(8) + "e", scalars = full.unicodeScalars.count
            let low = Int.random(in: 0..<4), high = Int.random(in: max(low, scalars - 3)...scalars)
            do { _ = try check(full, low..<high, new) { $0 % 4 == 1 ? bold : plain } }
            catch TextEdit.Failure.noAnchor { #expect(full.contains("\u{fffc}")) }
        }
    }
    @Test func paragraphs() {
        let t = Array("ab\n\ncd\u{0c}e".unicodeScalars)
        #expect(TextEdit.paragraph(in: t, at: 1) == 0..<2); #expect(TextEdit.paragraph(in: t, at: 3) == 3..<3)
        #expect(TextEdit.paragraph(in: t, at: 5) == 4..<6); #expect(TextEdit.paragraph(in: t, at: 8) == 7..<8)
    }
    @Test func alignsAroundLostLigatures() {
        // PDFs often lose "ti" or "fi", and mix in header text.
        let text = Array("Section one, first".unicodeScalars), page = Array("Header\nSec$on one, ﬁrst".unicodeScalars).enumerated().map { ($0, $1) }
        let map = PageMap.align(text, with: page)
        #expect(map[0] == 7); #expect(map[3] == nil || map[3] == 10); #expect(map[8] == 14); #expect(map[13] == 19 && map[14] == 19 && map[17] == 22)
    }
    @Test func contentsCodes() {
        let line = ContentsText.code(.file("09afbe37")) + "Report"
        #expect(ContentsText.entry(in: line) == .file("09afbe37")); #expect(ContentsText.strip(line) == "Report")
        #expect(ContentsText.entry(in: ContentsText.code(.page("09afbe37")) + "\u{0c}") == .page("09afbe37"))
        #expect(ContentsText.entry(in: ContentsText.code(.heading) + "Files") == .heading); #expect(ContentsText.entry(in: "Report") == nil)
    }
}

@Suite struct FilenameTests {
    let batch = ["Export-NC-CP-20220329", "Export-NC-JP-20220405", "Export-MC-JC-20230222"]

    func order(_ names: [String], _ keys: (FilenamePattern) -> [SortKey]) -> [String] {
        let pattern = FilenamePattern(sample: names[0], batch: names)
        return NamingRule(name: "", pattern: pattern, keys: keys(pattern)).sort(names.map { $0 + ".pdf" }, name: { $0 }).map { ($0.item as NSString).deletingPathExtension }
    }

    @Test func theExampleFromThePlan() {
        let p = FilenamePattern(sample: batch[0], batch: batch)
        #expect(p.parts.filter { $0.role != .separator }.map(\.text) == ["Export", "NC", "CP", "2022", "03", "29"])
        #expect(p.parts.filter { $0.role != .separator }.map(\.role) == [.ignore, .text, .text, .year, .month, .day])
        #expect(order(batch) { _ in [SortKey(field: .date)] } == batch)
        #expect(order(batch) { _ in [SortKey(field: .date, ascending: false)] } == batch.reversed())
        let region = p.parts.firstIndex { $0.text == "NC" }!
        #expect(order(batch) { _ in [SortKey(field: .part(region)), SortKey(field: .date)] } == [batch[2], batch[0], batch[1]])
        #expect(order(batch) { _ in [SortKey(field: .part(region), customOrder: ["NC", "MC"]), SortKey(field: .date)] } == batch)
    }
    @Test(arguments: [
        ["Report_29-03-2022", "Report_05-04-2022", "Report_22-02-2023"], ["2022.03.29 scan", "2022.04.05 scan", "2023.02.22 scan"],
        ["inv 29 Mar 2022", "inv 5 Apr 2022", "inv 22 February 2023"], ["220329a", "220405b", "230222c"], ["Mar 29, 2022 - A", "Apr 5, 2022 - B", "Feb 22, 2023 - C"],
        ["x29032022", "x05042022", "x22022023"], ["12-31-21 q", "01-15-22 q", "02-20-22 q"], ["IMG_20220329_0915", "IMG_20220405_0110", "IMG_20230222_2359"],
    ])
    func otherDateStyles(names: [String]) {
        let shuffled = [names[0], names[2], names[1]]
        #expect(order(shuffled) { _ in [SortKey(field: .date)] } == names)
    }
    @Test func numbersSortAsNumbers() {
        let names = ["Exhibit 2", "Exhibit 10", "Exhibit 1"]
        #expect(order(names) { p in [SortKey(field: .part(p.parts.firstIndex { $0.role == .number }!))] } == ["Exhibit 1", "Exhibit 2", "Exhibit 10"])
    }
    @Test func reassigningPartOfASample() {
        var p = FilenamePattern(sample: "AB12CD")
        p.assign(.ignore, to: 0..<1)
        #expect(p.parts.map(\.text) == ["A", "B", "12", "CD"]); #expect(p.sample == "AB12CD")
        p.assign(.text, to: 0..<6); #expect(p.parts.map(\.text) == ["AB12CD"])
        #expect(p.read("ZZ99YY") != nil)
        var q = FilenamePattern(sample: "20220329")
        q.assign(.number, to: 0..<8); q.assign(.day, to: 0..<2)
        #expect(q.read("31020304")?.values.first == "31")
    }
    @Test func misfitsAreFlaggedAndLast() {
        let p = FilenamePattern(sample: batch[0], batch: batch), rule = NamingRule(name: "", pattern: p, keys: [SortKey(field: .date)])
        let rows = rule.sort(["notes", "Export-NC-CP-20221345", batch[1], batch[0]], name: { $0 })
        #expect(rows.map { $0.reading != nil } == [true, true, false, false]); #expect(rows[0].item == batch[0])
        #expect(p.read("Export-NC-CP-20230229") == nil); #expect(p.read("Export-NC-CP-20240229") != nil)
    }
    @Test func savedRulesSurvive() throws {
        let rule = NamingRule(name: "Exports", pattern: FilenamePattern(sample: batch[0], batch: batch), keys: [SortKey(field: .part(2), customOrder: ["NC"])])
        #expect(try JSONDecoder().decode(NamingRule.self, from: JSONEncoder().encode(rule)) == rule)
    }
}

@Suite struct PlacementTests {
    let letter = CGSize(width: 612, height: 792)
    @Test func characterBoxesFollowTheText() throws {
        let document = try #require(PDFDocument(data: fixture("tagged.pdf")))
        defer { withExtendedLifetime(document) {} }
        let page = document.page(at: 0)!, (characters, bounds) = PageMap.characters(on: page)
        let lines = try #require(page.selection(for: page.bounds(for: .mediaBox))).selectionsByLine()
        #expect(lines.count > 3)
        var at = 0
        for line in lines {
            let text = (line.string ?? "").trimmingCharacters(in: .newlines), box = line.bounds(for: page).insetBy(dx: -3, dy: -3)
            let start = (page.string! as NSString).range(of: text, range: NSRange(location: at, length: (page.string! as NSString).length - at)).location
            for (i, _) in characters where i >= start && i < start + text.utf16.count { if let b = bounds[i] { #expect(box.contains(CGPoint(x: b.midX, y: b.midY))) } }
            at = start + text.utf16.count
        }
    }

    @Test func fitAndFill() {
        var p = PagePlacement()
        let fit = p.destination(source: CGSize(width: 792, height: 612), page: letter)
        #expect(fit.minX == 0 && fit.width == 612 && abs(fit.height - 612.0 * 612 / 792) < 0.001 && abs(fit.midY - 396) < 0.001)
        p.mode = .fill
        let fill = p.destination(source: CGSize(width: 792, height: 612), page: letter)
        #expect(fill.height == 792 && fill.width > 612 && abs(fill.midX - 306) < 0.001)
    }
    @Test func croppingHalfAPage() {
        var p = PagePlacement(); p.crop.bottom = 396
        #expect(p.source(letter) == CGRect(x: 0, y: 0, width: 612, height: 396))
        #expect(p.destination(source: letter, page: letter) == CGRect(x: 0, y: 198, width: 612, height: 396))
        p.crop = .init(top: 900, left: 700, bottom: 900, right: 900)
        #expect(p.source(letter).width >= 1 && p.source(letter).height >= 1)
    }
    @Test func manualRoundTrips() {
        var p = PagePlacement(); let rect = CGRect(x: 100, y: 50, width: 306, height: 396)
        p.place(at: rect, page: letter)
        #expect(p.mode == .manual && p.destination(source: letter, page: letter) == rect)
    }
    @Test func rendersTheRightHalf() throws {
        let document = try #require(PDFDocument(data: samplePDF(pages: 1))), page = document.page(at: 0)!
        defer { withExtendedLifetime(document) {} }
        var p = PagePlacement()
        func text() throws -> String { PDFDocument(data: PageRenderer.render(page, p, on: letter)!)?.page(at: 0)?.string ?? "" }
        #expect(try text().contains("Sample page 1"))
        let image = { () -> Bool in
            let png = PDFDocument(data: PageRenderer.render(page, p, on: self.letter)!)!.page(at: 0)!.thumbnail(of: CGSize(width: 306, height: 396), for: .mediaBox)
            let rep = NSBitmapImageRep(data: png.tiffRepresentation!)!
            return (0..<rep.pixelsHigh).contains { y in (0..<rep.pixelsWide).contains { x in (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.5 } }
        }
        #expect(image()); p.crop.top = 396; #expect(!image())
    }
}

@Suite struct ExportTests {
    let folder: URL, pdf: EmbeddedFile, photo: EmbeddedFile, sound: EmbeddedFile
    init() throws {
        folder = try temporaryFolder()
        try samplePDF(pages: 3, text: "Attached").write(to: folder.appending(path: "Résumé (1).pdf"))
        let image = NSImage(size: CGSize(width: 40, height: 30), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
        try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: folder.appending(path: "photo.png"))
        try Data((0..<9000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: folder.appending(path: "memo.m4a"))
        pdf = EmbeddedFile(id: "aaaaaaa1", name: "Résumé (1).pdf", label: "Résumé", kind: .pdf, size: 1, duration: nil, showsThumbnail: false)
        photo = EmbeddedFile(id: "aaaaaaa2", name: "photo.png", label: "photo", kind: .image, size: 1, duration: nil, showsThumbnail: false)
        sound = EmbeddedFile(id: "aaaaaaa3", name: "memo.m4a", label: "memo", kind: .audio, size: 1, duration: 3, showsThumbnail: false)
    }
    func export(pages: Bool, password: String? = nil) throws -> Data {
        let spots = [pdf, photo, sound, pdf].enumerated().map { PDFExport.Spot(page: 0, rect: CGRect(x: 100 + 90 * $0, y: 100, width: 64, height: 80), fileID: $1.id) }
        let locate = { [folder] (f: EmbeddedFile) in folder.appending(path: f.name) }
        return try PDFExport(files: [pdf, photo, sound], spots: spots, original: locate, readable: locate, addsPages: pages, title: "Test", password: password).data(from: fixture("tagged.pdf"))
    }

    @Test func standardPDFAddsPagesAndLinks() throws {
        let data = try export(pages: true), out = try #require(PDFDocument(data: data))
        if let path = ProcessInfo.processInfo.environment["KEEP"] { try data.write(to: URL(filePath: path)) }
        #expect(out.pageCount == 1 + 3 + 1)
        let links = out.page(at: 0)!.annotations.filter { $0.type == "Link" }
        #expect(links.compactMap { $0.destination?.page.map(out.index) }.sorted() == [1, 1, 4])
        #expect(out.page(at: 0)!.annotations.filter { $0.type == "FileAttachment" }.count == 1)
        for i in 1..<5 {
            let back = out.page(at: i)!.annotations.filter { $0.type == "Link" }
            #expect(back.count == 1 && back[0].destination?.page.map(out.index) == 0)
        }
        let group = try #require(out.outlineRoot?.child(at: 0))
        #expect(group.label == "Embedded files" && (0..<3).map { group.child(at: $0)!.label! } == ["Résumé", "photo", "memo"])
    }
    @Test func attachmentsCarryTheExactFiles() throws {
        let data = try export(pages: false), out = try #require(PDFDocument(data: data))
        #expect(out.pageCount == 1 && out.page(at: 0)!.annotations.filter { $0.type == "FileAttachment" }.count == 4)
        for file in [pdf, photo, sound] {
            #expect(data.range(of: try Data(contentsOf: folder.appending(path: file.name))) != nil)
        }
        #expect(data.range(of: Data("[PT-".utf8)) == nil)
    }
    @Test func passwordLocksThePDF() throws {
        for pages in [true, false] {
            let out = try #require(PDFDocument(data: export(pages: pages, password: "pw")))
            #expect(out.isLocked && !out.unlock(withPassword: "no") && out.unlock(withPassword: "pw"))
            let kinds = out.page(at: 0)!.annotations.compactMap(\.type)
            #expect(kinds.filter { $0 == "FileAttachment" }.count == (pages ? 1 : 4) && kinds.filter { $0 == "Link" }.count == (pages ? 3 : 0))
            if let path = ProcessInfo.processInfo.environment["KEEP_LOCKED"] { try export(pages: pages, password: "pw").write(to: URL(filePath: path).appending(path: "locked-\(pages).pdf")) }
        }
    }
    @Test func wordFileHoldsObjects() throws {
        var file = pdf; file.id = "abc123"
        let locate = { [folder] (f: EmbeddedFile) in folder.appending(path: f.name) }
        let data = try WordExport(files: [file], original: locate, password: nil).data(from: Self.retagged())
        let zip = try ZipArchive(data), xml = String(decoding: try #require(zip["word/document.xml"]), as: UTF8.self)
        #expect(xml.contains("ProgID=\"Package\"") && xml.contains("w:name=\"PagesTools_abc123\"") && !xml.contains("<w:drawing"))
        #expect(try #require(zip["word/embeddings/oleObject1.bin"]).starts(with: [0xd0, 0xcf, 0x11, 0xe0]))
        #expect(String(decoding: zip["[Content_Types].xml"]!, as: UTF8.self).contains("\"bin\""))
    }
    /// Word doesn't know the face names Pages uses for some fonts, and would show them as plain text.
    @Test func boldSurvivesInWord() throws {
        func run(_ font: String, _ more: String = "") -> String { "<w:r><w:rPr><w:rFonts w:ascii=\"\(font)\" w:hAnsi=\"\(font)\"/>\(more)<w:rtl w:val=\"0\"/></w:rPr><w:t>x</w:t></w:r>" }
        var zip = try ZipArchive(Self.retagged())
        let runs = run("Georgia Bold") + run("Georgia Bold Italic") + run("Georgia") + run("Helvetica Neue Light") + run("Verdana", "<w:b w:val=\"1\"/>")
        zip["word/document.xml"] = Data(String(decoding: zip["word/document.xml"]!, as: UTF8.self).replacingOccurrences(of: "<w:body>", with: "<w:body><w:p>\(runs)</w:p>").utf8)
        let xml = String(decoding: try ZipArchive(WordExport(files: [], original: { _ in folder }, password: nil).data(from: zip.data()))["word/document.xml"]!, as: UTF8.self)
        func expected(_ font: String, _ b: Int, _ i: Int) -> String { run(font, "<w:b w:val=\"\(b)\"/><w:bCs w:val=\"\(b)\"/><w:i w:val=\"\(i)\"/><w:iCs w:val=\"\(i)\"/>") }
        let want = expected("Georgia", 1, 0) + expected("Georgia", 1, 1) + expected("Georgia", 0, 0) + run("Helvetica Neue Light") + run("Verdana", "<w:b w:val=\"1\"/>")
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "></w:rFonts>", with: "/>").replacingOccurrences(of: "></w:[a-zA-Z]+>", with: "/>", options: .regularExpression) }
        #expect(plain(xml).contains(plain(want)))
    }
    /// The fixture was made with an early form of the tag.
    static func retagged() throws -> Data {
        var zip = try ZipArchive(fixture("icon.docx"))
        zip["word/document.xml"] = Data(String(decoding: zip["word/document.xml"]!, as: UTF8.self).replacingOccurrences(of: "[PT:abc123]", with: "[PT-abc123]").utf8)
        return try zip.data()
    }
    @Test func figuresAreFoundByDescription() throws {
        let figures = PageMap.figures(in: try #require(PDFDocument(data: fixture("tagged.pdf"))))
        #expect(figures.count == 1 && figures[0].alt == "[PT:abc123] Report.pdf")
        #expect(abs(figures[0].rect.minX - 100) < 1 && abs(figures[0].rect.minY - 312) < 1 && abs(figures[0].rect.width - 64) < 1 && abs(figures[0].rect.height - 80) < 1)
    }
    @Test func iconsAreDrawn() throws {
        for file in [pdf, photo, sound] {
            let png = try #require(IconArtwork.png(for: file, preview: nil))
            #expect(NSBitmapImageRep(data: png)?.pixelsWide == 384)
        }
        let wide = try #require(NSBitmapImageRep(data: IconArtwork.png(for: pdf, preview: nil, aspect: 2)!))
        #expect(abs(Double(wide.pixelsWide) / Double(wide.pixelsHigh) - 2) < 0.02)
    }
}

@Suite struct PackageTests {
    /// Pages can also save a document as a folder, with its index in a zip inside it.
    @Test func folderDocumentsReadLikeFiles() throws {
        let flat = try ZipArchive(fixture("inline.pages")), folder = try temporaryFolder().appending(path: "Folder.pages")
        var index = ZipArchive()
        for name in flat.names {
            if name.hasPrefix("Index/") { index[name] = flat[name]; continue }
            let file = folder.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #require(flat[name]).write(to: file)
        }
        #expect(!index.names.isEmpty)
        try index.data().write(to: folder.appending(path: "Index.zip"))
        let read = try ZipArchive(PagesPackage.data(at: folder))
        #expect(Set(read.names) == Set(flat.names) && flat.names.allSatisfy { read[$0] == flat[$0] })
        #expect(throws: (any Error).self) { try PagesPackage.data(at: folder.appending(path: "missing.pages")) }
    }
}

@Suite struct NamingRuleTests {
    let files = ["Export-NC-CP-20220329", "Export-NC-JP-20220405", "Export-MC-JC-20230222"]

    @Test func startsWithTheDate() {
        var rule = NamingRule(name: "", pattern: FilenamePattern(sample: files[0], batch: files), keys: [])
        rule.suggestKeys()
        #expect(rule.keys.map(\.field) == [.date])
        #expect(rule.sort(files.reversed()) { $0 }.map(\.item) == files)
    }

    /// Splitting an earlier part must not leave a sort key on the wrong stretch of the name.
    @Test func sortKeysFollowTheirPart() {
        var rule = NamingRule(name: "", pattern: FilenamePattern(sample: files[0], batch: files), keys: [])
        let part = rule.pattern.parts.firstIndex { $0.text == "CP" }!
        rule.keys = [SortKey(field: .part(part), ascending: false)]
        rule.assign(.text, to: 0..<3)
        guard case .part(let now)? = rule.keys.first?.field else { Issue.record("The key was lost"); return }
        #expect(rule.pattern.parts[now].text == "CP" && rule.keys[0].ascending == false && now != part)
        // Marking that part as ignored removes its key, and a sensible one takes over.
        rule.assign(.ignore, to: 10..<12)
        #expect(rule.keys.map(\.field) == [.date])
    }
}
