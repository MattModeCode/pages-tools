import AppKit
import PagesToolsCore
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var start: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) { NSApp.mainMenu = MainMenu.make(); FileOpener.removeOldCopies() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { if let window = note.object as? NSWindow, window.windowController?.document != nil { self.start?.close() } }
        }
        Task { @MainActor in
            // Restored and double-clicked documents open first.
            try? await Task.sleep(for: .milliseconds(400))
            if NSDocumentController.shared.documents.isEmpty { showStart() }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows, NSDocumentController.shared.documents.isEmpty { showStart() }
        return true
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationDidBecomeActive(_ notification: Notification) {
        for case let document as ProjectDocument in NSDocumentController.shared.documents { Task { await document.session?.returnFromPages() } }
    }

    /// Working copies are removed before the app goes away, because they may be unlocked.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let documents = NSDocumentController.shared.documents.compactMap { $0 as? ProjectDocument }
        guard !documents.isEmpty else { return .terminateNow }
        Task { @MainActor in
            for document in documents { await document.finish() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    @objc func showStart() {
        if start == nil {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Pages Tools"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: StartView())
            window.center()
            start = window
        }
        start?.makeKeyAndOrderFront(nil)
    }

    @objc func showHelp(_ sender: Any?) { if let url = Bundle.main.url(forResource: "Help", withExtension: "html") { NSWorkspace.shared.open(url) } }

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: "Works alongside Apple Pages. Not made or endorsed by Apple.", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])])
    }
}

/// What people see when nothing is open.
struct StartView: View {
    @State private var recents = NSDocumentController.shared.recentDocumentURLs
    @State private var isTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112).accessibilityHidden(true)
                Text("Pages Tools").font(.title.weight(.semibold))
                Text("Open a Pages document or an exported PDF, or drop one here.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Open…") { NSDocumentController.shared.openDocument(nil) }.buttonStyle(.glassProminent).controlSize(.large).keyboardShortcut(.defaultAction).padding(.top, 6)
            }
            .frame(width: 280).frame(maxHeight: .infinity)
            Divider()
            if recents.isEmpty {
                ContentUnavailableView("No recent documents", systemImage: "clock").frame(maxWidth: .infinity)
            } else {
                List(recents, id: \.self) { url in
                    Button { open(url) } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                                Text(url.deletingLastPathComponent().path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }.buttonStyle(.plain).padding(.vertical, 3)
                }
                .scrollContentBackground(.hidden).padding(.top, 24)
            }
        }
        .frame(width: 640, height: 420)
        .background(isTargeted ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(.clear))
        .dropDestination(for: URL.self) { urls, _ in urls.forEach(open); return !urls.isEmpty } isTargeted: { isTargeted = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in recents = NSDocumentController.shared.recentDocumentURLs }
    }

    private func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in if let error { NSApp.presentError(error) } }
    }
}
