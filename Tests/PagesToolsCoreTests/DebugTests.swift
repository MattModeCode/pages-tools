import AppKit
import PDFKit
import Testing
@testable import PagesToolsCore
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["DEBUGPAGES"] != nil)) struct DebugTests {
    @Test func timing() async throws {
        let s = try DocumentSession(data: fixture("long.pages"), title: "Dbg", isProject: false); await s.start()
        for (page, y) in [(0, 500.0), (2, 400), (20, 400), (29, 300)] {
            let t = Date(), p = try await s.paragraph(at: CGPoint(x: 300, y: y), page: page)
            print("CLICK", page, p?.text.prefix(40) ?? "", Date().timeIntervalSince(t))
        }
        await s.close()
    }
}
