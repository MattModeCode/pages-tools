import AppKit

MainActor.assumeIsolated {
    let delegate = AppDelegate()
    _ = DocumentController()
    NSApplication.shared.delegate = delegate
    withExtendedLifetime(delegate) { _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv) }
}
