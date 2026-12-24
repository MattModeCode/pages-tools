import AppKit
import PDFKit
import Testing
@testable import PagesTools
@testable import PagesToolsCore

@MainActor @Suite struct ReaderTests {
    /// The window's list of files has to appear once a protected PDF is unlocked, even if it was looked at before.
    @Test func protectedPDFListsItsFilesOnceUnlocked() throws {
        let folder = try temporaryFolder()
        try samplePDF(pages: 3, text: "Attached").write(to: folder.appending(path: "Site survey.pdf"))
        let file = EmbeddedFile(id: "aaaaaaa1", name: "Site survey.pdf", label: "Résumé", kind: .pdf, size: 1, duration: nil, showsThumbnail: false)
        let spot = PDFExport.Spot(page: 0, rect: CGRect(x: 100, y: 100, width: 64, height: 80), fileID: file.id)
        let data = try PDFExport(files: [file], spots: [spot], original: { _ in folder.appending(path: "Site survey.pdf") }, title: "Test", password: "pw").data(from: fixture("tagged.pdf"))

        let document = ReaderDocument()
        try document.read(from: data, ofType: ReaderDocument.type)
        document.makeWindowControllers()
        let window = try #require(document.windowControllers.first?.window), view = try #require(window.contentView as? PDFView), pdf = try #require(view.document)
        let menu = try #require(window.toolbar?.items.compactMap { ($0 as? NSMenuToolbarItem)?.menu }.first)
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(pdf.isLocked && menu.items.map(\.title) == ["No Embedded Files"])
        #expect(!pdf.unlock(withPassword: "no") && pdf.unlock(withPassword: "pw"))
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.items.map(\.title) == ["Site survey.pdf (page 1)"])

    }
}
