import AppKit

public enum PagesError: LocalizedError {
    case notInstalled, notAllowed, notOpen, timedOut, script(String)
    public var errorDescription: String? {
        switch self {
        case .notInstalled: "Pages isn’t installed on this Mac. Pages Tools needs it to open documents."
        case .notAllowed: "Pages Tools isn’t allowed to control Pages. Turn it on in System Settings › Privacy & Security › Automation."
        case .notOpen: "The document was closed in Pages."
        case .timedOut: "Pages didn’t respond in time. If this keeps happening, quit Pages and try again."
        case .script(let message): message
        }
    }
}

/// What Pages reports about the working copy. Offsets and counts are in Unicode scalars, as Pages counts them.
struct PagesSnapshot {
    struct Item { var page = 0, index = 0; var text = "", fileName = ""; var frame = CGRect.zero }
    var hasBody = false
    var body = ""
    var pageCounts: [Int] = []
    var images: [Item] = []
    var shapes: [Item] = []
}

enum TextTarget: Hashable { case body, shape(page: Int, index: Int) }

enum TextOp: Equatable {
    case setAll(String), set(Int, String), delete(Range<Int>)
    case font(Range<Int>, String), size(Range<Int>, Double), color(Range<Int>, [Int])
}

/// Drives Pages with AppleScript, run in a helper process so the app never blocks. Every call names
/// the document by ID, so other documents open in Pages are never touched.
final class PagesBridge {
    static let appID = ["com.apple.Pages", "com.apple.iWork.Pages"].first { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }

    private static let fieldMark = "\u{1f}", recordMark = "\u{1e}", groupMark = "\u{1d}"

    private static let helpers = """
        on fields(l)
            set AppleScript's text item delimiters to character id 31
            set r to l as text
            set AppleScript's text item delimiters to ""
            return r
        end fields
        on mark(n)
            return character id n
        end mark
        on clean(x)
            if x is missing value then return ""
            return x as text
        end clean
        """

    /// Runs `body` inside `tell application Pages`, with `argv` holding `arguments`.
    @discardableResult
    static func run(_ body: String, _ arguments: [String] = [], seconds: Double = 120) async throws -> String {
        guard let appID else { throw PagesError.notInstalled }
        let source = """
            on run argv
                with timeout of \(Int(seconds)) seconds
                    tell application id "\(appID)"
                        \(body)
                    end tell
                end timeout
            end run
            \(helpers)
            """
        let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-"] + arguments
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        // waitUntilExit() can miss the end of a process when it runs away from the main thread.
        let (ended, end) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in end.finish() }
        try process.run()
        input.fileHandleForWriting.write(Data(source.utf8))
        try? input.fileHandleForWriting.close()
        let watchdog = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds + 5, execute: watchdog)
        // Both pipes are drained at once so a long answer can't fill one and stall the script.
        async let out = Task.detached { output.fileHandleForReading.readDataToEndOfFile() }.value
        async let err = Task.detached { errors.fileHandleForReading.readDataToEndOfFile() }.value
        var text = String(decoding: await out, as: UTF8.self)
        let message = String(decoding: await err, as: UTF8.self)
        // On its own task: a cancelled one stops waiting at once, and a running process has no status to read.
        await Task.detached { for await _ in ended {} }.value
        watchdog.cancel()
        guard process.terminationStatus == 0 else {
            if process.terminationReason == .uncaughtSignal || message.contains("(-1712)") { throw PagesError.timedOut }
            if message.contains("(-1743)") { throw PagesError.notAllowed }
            if message.contains("(-600)") || message.contains("(-609)") || message.contains("get document id") { throw PagesError.notOpen }
            let reason = message.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"^\d+:\d+: execution error: "#, with: "", options: .regularExpression)
            throw PagesError.script(reason)
        }
        if text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    /// The first time, macOS asks the person whether this app may control Pages. That can take them
    /// a while, so it is waited for on its own instead of counting as Pages being slow.
    private static func waitForPermission(_ appID: String) async throws {
        for _ in 0..<60 {
            let status = await withCheckedContinuation { done in
                DispatchQueue.global().async {
                    let target = NSAppleEventDescriptor(bundleIdentifier: appID)
                    done.resume(returning: AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true))
                }
            }
            if status == OSStatus(errAEEventNotPermitted) { throw PagesError.notAllowed }
            if status != OSStatus(procNotFound) { return }
            // Pages is still starting.
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    let file: URL
    private(set) var id = ""

    init(file: URL) { self.file = file }

    private var name: String { file.lastPathComponent }

    /// Opens the working copy with its window hidden. `showPages` is for documents only Pages can unlock.
    func open(showPages: Bool = false) async throws {
        guard let appID = Self.appID, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID) else { throw PagesError.notInstalled }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = showPages
        configuration.addsToRecentItems = false
        // Opening through macOS, not by script, is what grants sandboxed Pages access to the file.
        // Asking first, where Pages is already running, means a "no" leaves nothing open in it.
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty
        if wasRunning { try await Self.waitForPermission(appID) }
        let pages = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: configuration)
        if !wasRunning { do { try await Self.waitForPermission(appID) } catch { pages.terminate(); throw error } }
        let found = try await Self.run("""
            repeat \(showPages ? 3000 : 300) times
                repeat with d in documents
                    try
                        if (POSIX path of ((file of d) as alias)) is (item 1 of argv) then return id of d
                    end try
                end repeat
                delay 0.1
            end repeat
            return ""
            """, [Self.realPath(file)], seconds: showPages ? 330 : 60)
        guard !found.isEmpty else { throw PagesError.timedOut }
        id = found
        if !showPages { try await setVisible(false) }
    }

    static func realPath(_ url: URL) -> String {
        guard let path = realpath(url.path, nil) else { return url.path }
        defer { free(path) }
        return String(cString: path)
    }

    func setVisible(_ visible: Bool) async throws {
        try await Self.run("""
            repeat with w in windows
                try
                    if id of document of w is (item 1 of argv) then set visible of w to \(visible)
                end try
            end repeat
            """, [id])
    }

    func activate() async throws {
        try await setVisible(true)
        try await Self.run("""
            repeat with w in windows
                try
                    if id of document of w is (item 1 of argv) then set index of w to 1
                end try
            end repeat
            activate
            """, [id])
    }

    func removePassword(_ password: String) async throws {
        try await Self.run("remove password (item 2 of argv) from document id (item 1 of argv)\nsave document id (item 1 of argv)", [id, password])
    }

    func save() async throws { try await Self.run("save document id (item 1 of argv)", [id]) }

    func close(saving: Bool = false) async {
        guard !id.isEmpty else { return }
        _ = try? await Self.run("close document id (item 1 of argv) saving \(saving ? "yes" : "no")", [id], seconds: 20)
    }

    func isModified() async throws -> Bool { try await Self.run("return modified of document id (item 1 of argv)", [id]) == "true" }

    func export(to url: URL, word: Bool) async throws {
        try? FileManager.default.removeItem(at: url)
        try await Self.run("export document id (item 1 of argv) to (POSIX file (item 2 of argv)) as \(word ? "Microsoft Word" : "PDF with properties {image quality:Best}")", [id, url.path])
        guard FileManager.default.fileExists(atPath: url.path) else { throw PagesError.script("Pages couldn’t export the document.") }
    }

    func snapshot() async throws -> PagesSnapshot {
        let text = try await Self.run("""
            set d to document id (item 1 of argv)
            set us to my mark(31)
            set rs to my mark(30)
            set gs to my mark(29)
            set hasBody to document body of d
            set counts to {}
            set pics to ""
            set boxes to ""
            set somePics to (count of images of d) > 0
            set someBoxes to (count of shapes of d) > 0
            repeat with p from 1 to count of pages of d
                if hasBody then
                    set end of counts to count of characters of body text of page p of d
                else
                    set end of counts to 0
                end if
                if somePics then
                    repeat with i from 1 to count of images of page p of d
                        set m to image i of page p of d
                        set q to {0, 0}
                        try
                            set q to position of m
                        end try
                        set n to ""
                        try
                            set n to file name of m
                        end try
                        set pics to pics & my fields({p, i, my clean(description of m), my clean(n), item 1 of q, item 2 of q, width of m, height of m}) & rs
                    end repeat
                end if
                if someBoxes then
                    repeat with i from 1 to count of shapes of page p of d
                        set m to shape i of page p of d
                        set t to ""
                        try
                            set t to object text of m as text
                        end try
                        if t is not "" then
                            set q to position of m
                            set boxes to boxes & my fields({p, i, t, "", item 1 of q, item 2 of q, width of m, height of m}) & rs
                        end if
                    end repeat
                end if
            end repeat
            set b to ""
            if hasBody then set b to body text of d as text
            return (hasBody as text) & gs & my fields(counts) & gs & pics & gs & boxes & gs & b
            """, [id])
        let groups = text.components(separatedBy: Self.groupMark)
        guard groups.count >= 5 else { throw PagesError.script("Pages gave an answer Pages Tools couldn’t read.") }
        func items(_ group: String) -> [PagesSnapshot.Item] {
            group.components(separatedBy: Self.recordMark).compactMap { record in
                let f = record.components(separatedBy: Self.fieldMark)
                guard f.count == 8 else { return nil }
                let n = f.map { Double($0.replacingOccurrences(of: ",", with: ".")) ?? 0 }
                return .init(page: Int(n[0]) - 1, index: Int(n[1]), text: Self.newlines(f[2]), fileName: f[3], frame: CGRect(x: n[4], y: n[5], width: n[6], height: n[7]))
            }
        }
        return PagesSnapshot(
            hasBody: groups[0] == "true", body: Self.newlines(groups[4...].joined(separator: Self.groupMark)),
            pageCounts: groups[1].components(separatedBy: Self.fieldMark).compactMap { Int($0) },
            images: items(groups[2]), shapes: items(groups[3]))
    }

    private static func newlines(_ text: String) -> String { text.replacingOccurrences(of: "\r", with: "\n") }

    // MARK: Text

    private static func reference(_ target: TextTarget) -> String {
        switch target {
        case .body: "body text of document id (item 1 of argv)"
        case .shape(let page, let index): "object text of shape \(index) of page \(page + 1) of document id (item 1 of argv)"
        }
    }

    /// Font, size and colour of each character in `range`. `text` is everything in `target`.
    func styles(_ target: TextTarget, _ range: Range<Int>, of text: [Unicode.Scalar]) async throws -> [TextStyle] {
        guard !range.isEmpty else { return [] }
        // Pages finds a paragraph by number at once, but counts characters from the start of the text.
        if TextEdit.paragraph(in: text, at: range.lowerBound) == range {
            let number = text[..<range.lowerBound].reduce(1) { $0 + ($1 == "\n" || $1 == "\u{0c}" ? 1 : 0) }
            let paragraph = "paragraph \(number) of \(Self.reference(target))"
            if let styles = try? await styles("every character of \(paragraph)", check: paragraph, is: TextEdit.string(Array(text[range]))), styles.count == range.count { return styles }
        }
        return try await styles("characters \(range.lowerBound + 1) thru \(range.upperBound) of \(Self.reference(target))")
    }

    private func styles(_ characters: String, check: String = "", is expected: String = "") async throws -> [TextStyle] {
        let text = try await Self.run("""
            \(check.isEmpty ? "" : "if my clean(\(check)) is not (item 2 of argv) then return \"\"")
            set f to font of \(characters)
            set s to size of \(characters)
            set c to color of \(characters)
            if class of f is not list then
                set f to {f}
                set s to {s}
                set c to {c}
            end if
            set r to {}
            repeat with i from 1 to count of f
                set k to item i of c
                if k is missing value then set k to {0, 0, 0}
                set end of r to my fields({my clean(item i of f), item i of s, item 1 of k, item 2 of k, item 3 of k})
            end repeat
            set AppleScript's text item delimiters to my mark(30)
            return r as text
            """, [id, expected])
        return text.components(separatedBy: Self.recordMark).compactMap { record in
            let f = record.components(separatedBy: Self.fieldMark)
            guard f.count == 5 else { return nil }
            return TextStyle(font: f[0], size: Double(f[1].replacingOccurrences(of: ",", with: ".")) ?? 11, color: f[2...].map { Int(Double($0) ?? 0) })
        }
    }

    func apply(_ ops: [TextOp], to target: TextTarget) async throws {
        guard !ops.isEmpty else { return }
        let text = Self.reference(target)
        var lines: [String] = [], arguments = [id]
        func argument(_ value: String) -> String { arguments.append(value); return "(item \(arguments.count) of argv)" }
        for op in ops {
            switch op {
            case .setAll(let s): lines.append("set \(text) to \(argument(s))")
            case .set(let i, let s): lines.append("set character \(i + 1) of \(text) to \(argument(s))")
            case .delete(let r): lines.append("delete \(Self.span(r)) of \(text)")
            case .font(let r, let name): lines.append("set font of \(Self.span(r)) of \(text) to \(argument(name))")
            case .size(let r, let size): lines.append("set size of \(Self.span(r)) of \(text) to \(size)")
            case .color(let r, let c): lines.append("set color of \(Self.span(r)) of \(text) to {\(c.map(String.init).joined(separator: ", "))}")
            }
        }
        try await Self.run(lines.joined(separator: "\n"), arguments)
    }

    private static func span(_ r: Range<Int>) -> String { r.count == 1 ? "character \(r.lowerBound + 1)" : "characters \(r.lowerBound + 1) thru \(r.upperBound)" }

    // MARK: Images

    func addImage(_ file: URL, page: Int, frame: CGRect, description: String) async throws {
        try await Self.run("""
            tell page \(page + 1) of document id (item 1 of argv) to make new image with properties {file:(POSIX file (item 2 of argv)), position:{\(frame.minX), \(frame.minY)}, width:\(frame.width), description:(item 3 of argv)}
            """, [id, file.path, description])
    }

    // Images are found by description. Pages numbers them in no particular order, and differently after one is replaced.
    private static func image(_ page: Int) -> String { "(first image of page \(page + 1) of document id (item 1 of argv) whose description is (item 2 of argv))" }

    /// Swaps an image's file. Pages makes a new image without a description for that, so it is looked for and described again.
    func replaceImage(page: Int, _ description: String, with file: URL, description new: String) async throws {
        try await Self.run("""
            tell page \(page + 1) of document id (item 1 of argv)
                repeat with i from 1 to count of images
                    if my clean(description of image i) is "" then set description of image i to "?"
                end repeat
                set file name of (first image whose description is (item 2 of argv)) to POSIX file (item 3 of argv)
                repeat with i from 1 to count of images
                    if my clean(description of image i) is "" then set description of image i to (item 4 of argv)
                end repeat
                repeat with i from 1 to count of images
                    if my clean(description of image i) is "?" then set description of image i to ""
                end repeat
            end tell
            """, [id, description, file.path, new])
    }

    func describe(page: Int, index: Int, _ text: String) async throws { try await Self.run("set description of image \(index) of page \(page + 1) of document id (item 1 of argv) to (item 2 of argv)", [id, text]) }

    /// Does nothing if there is no such image any more.
    func describe(page: Int, _ old: String, as new: String) async throws {
        try await Self.run("if exists \(Self.image(page)) then set description of \(Self.image(page)) to (item 3 of argv)", [id, old, new])
    }

    func setFrame(page: Int, _ description: String, _ frame: CGRect) async throws {
        try await Self.run("set width of \(Self.image(page)) to \(frame.width)\nset position of \(Self.image(page)) to {\(frame.minX), \(frame.minY)}", [id, description])
    }

    func layOut(page: Int) async throws {
        try await Self.run("tell page \(page + 1) of document id (item 1 of argv)\nset temporary to make new text item with properties {position:{0, 0}, width:10}\ndelete temporary\nend tell", [id])
    }

    func deleteImage(page: Int, _ description: String) async throws { try await Self.run("delete \(Self.image(page))", [id, description]) }

    func addPage() async throws { try await Self.run("tell document id (item 1 of argv) to make new page", [id]) }
}
