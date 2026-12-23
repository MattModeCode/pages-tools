import PagesToolsCore
import SwiftUI
import UniformTypeIdentifiers

/// The common frame of a sheet: a title, content, and buttons along the bottom.
struct SheetFrame<Content: View, Extra: View>: View {
    let title: String, action: String, isReady: Bool
    let cancel: () -> Void, confirm: () -> Void
    @ViewBuilder var content: Content
    @ViewBuilder var extra: Extra
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            content
            HStack {
                extra
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(action, action: confirm).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!isReady)
            }.controlSize(.large)
        }.padding(20)
    }
}
extension SheetFrame where Extra == EmptyView {
    init(title: String, action: String, isReady: Bool = true, cancel: @escaping () -> Void, confirm: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, action: action, isReady: isReady, cancel: cancel, confirm: confirm, content: content, extra: { EmptyView() })
    }
}

struct Note: View {
    let symbol: String, text: String
    var isWarning = false
    init(_ text: String, symbol: String = "info.circle", isWarning: Bool = false) { self.text = text; self.symbol = isWarning ? "exclamationmark.triangle.fill" : symbol; self.isWarning = isWarning }
    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(isWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)) }
            .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A new password, typed twice.
private struct NewPassword: View {
    @Binding var password: String
    @Binding var again: String
    var body: some View {
        SecureField("Password", text: $password); SecureField("Verify", text: $again)
        if !again.isEmpty, password != again { Text("The passwords don’t match.").font(.callout).foregroundStyle(.red) }
    }
}

// MARK: Export

struct ExportSheet: View {
    let model: EditorModel
    @State private var format = DocumentSession.ExportFormat.pdf
    @State private var usesPassword = false
    @State private var password = ""
    @State private var again = ""
    @State private var isWorking = false
    @State private var failure: String?

    private var session: DocumentSession { model.session }
    private static let formats: [(DocumentSession.ExportFormat, String, String)] = [
        (.pdf, "PDF", "PDFs and images are added to the back of the file. Icons jump to them. Works in any PDF app."),
        (.pdfAttachments, "PDF with attachments", "Icons open the original files. The recipient needs Adobe Acrobat."),
        (.word, "Word", "Icons open the original files. The recipient needs Word on Windows."),
    ]

    var body: some View {
        let files = session.usedFiles, missing = session.unmatched, size = files.reduce(0) { $0 + $1.size }
        SheetFrame(title: "Export Your Document", action: isWorking ? "Exporting…" : "Export…", isReady: !isWorking && (!usesPassword || !password.isEmpty && password == again), cancel: { model.sheet = nil }, confirm: export) {
            Picker("Format", selection: $format) {
                ForEach(Self.formats, id: \.0) { item in
                    VStack(alignment: .leading, spacing: 2) { Text(item.1); Text(item.2).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }.tag(item.0).padding(.vertical, 3)
                }
            }.pickerStyle(.radioGroup).labelsHidden()

            if files.contains(where: { $0.kind == .audio }), format != .word {
                Note("Recordings are attached to their icons. The recipient needs an app that opens PDF attachments, such as Adobe Acrobat. Preview can’t play them.", isWarning: true)
            }
            if format == .word, !files.isEmpty { Note("Word on Mac shows the icons but may not open the files inside them. For Mac recipients, export a PDF.", isWarning: true) }
            if format == .pdf, files.contains(where: \.hasUnlockedCopy) { Note("Pages from your protected PDFs are added without their passwords.", isWarning: true) }
            if !missing.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Note("\(missing.count == 1 ? "This icon has" : "These \(missing.count) icons have") no file and won’t open anything:", isWarning: true)
                    Text(missing.prefix(6).map { "\($0.name) (page \($0.page + 1))" }.joined(separator: "\n") + (missing.count > 6 ? "\nand \(missing.count - 6) more" : "")).font(.callout).foregroundStyle(.secondary).padding(.leading, 26)
                    Button("Match Files…") { model.sheet = .match }.padding(.leading, 26)
                }
            }
            if size > 20_000_000 { Note("The embedded files make this about \(size.formatted(.byteCount(style: .file))), which may be too large to email.", symbol: "internaldrive") }

            Divider()
            Toggle("Require a password to open", isOn: $usesPassword)
            if usesPassword { Group { NewPassword(password: $password, again: $again) }.frame(width: 260).padding(.leading, 20) }
            else if session.hasPassword { Note("Your document is protected, but the exported file won’t be unless you set a password here.", isWarning: true) }
            if let failure { Text(failure).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }.frame(width: 500).disabled(isWorking)
    }

    private func export() {
        let panel = NSSavePanel(), format = format
        panel.nameFieldStringValue = (model.document?.displayName ?? session.title).replacingOccurrences(of: ".pagestools", with: "") + "." + format.fileExtension
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension)!]
        let finish = { (answer: NSApplication.ModalResponse) in
            guard answer == .OK, let url = panel.url else { return }
            isWorking = true; failure = nil
            Task {
                defer { isWorking = false }
                do {
                    try await session.export(format, password: usesPassword ? password : nil).write(to: url, options: .atomic)
                    model.sheet = nil
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch { failure = error.localizedDescription }
            }
        }
        if let window = model.controller?.window?.attachedSheet { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }
}

// MARK: Project password

struct SetPasswordSheet: View {
    let model: EditorModel
    @State private var password = ""
    @State private var again = ""
    @State private var hint = ""
    var body: some View {
        SheetFrame(title: model.session.hasPassword ? "Change Password" : "Set a Password", action: "Set Password", isReady: !password.isEmpty && password == again, cancel: { model.sheet = nil }, confirm: { apply(password) }) {
            Text("This password protects the saved project. It can’t be recovered if you forget it.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            NewPassword(password: $password, again: $again)
            TextField("Hint (recommended)", text: $hint)
        } extra: {
            if model.session.hasPassword { Button("Remove Password", role: .destructive) { apply(nil) } }
        }.frame(width: 420)
    }
    private func apply(_ password: String?) { let hint = hint; model.sheet = nil; Task { await model.session.setPassword(password, hint: hint) } }
}

// MARK: Icons without files

struct MatchSheet: View {
    let model: EditorModel
    @State private var note: String?
    @State private var isTargeted = false
    var body: some View {
        let waiting = model.session.unmatched
        VStack(alignment: .leading, spacing: 16) {
            Text("Match Files to Icons").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text("These icons don’t have a file yet. Drop files here to match them by name, or choose one for each icon.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if waiting.isEmpty { ContentUnavailableView("Every icon has its file", systemImage: "checkmark.circle") } else {
                List(waiting) { image in
                    HStack {
                        Image(systemName: "document.badge.ellipsis").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(image.name.isEmpty ? "Unnamed icon" : image.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text("Page \(image.page + 1)").foregroundStyle(.secondary)
                        Button("Choose…") { model.chooseFiles("Choose the file for “\(image.name)”.", multiple: false) { model.replace(image, with: $0[0]) } }
                    }.padding(.vertical, 2)
                }.clipShape(.rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.tint, lineWidth: 2).opacity(isTargeted ? 1 : 0) }
            }
            if let note { Note(note) }
            HStack {
                Button("Choose Files…") { model.chooseFiles("Choose files to match by name.", match) }.disabled(waiting.isEmpty)
                Spacer()
                Button("Done") { model.sheet = nil }.keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }
        .padding(20).frame(width: 520, height: 420)
        .dropDestination(for: URL.self) { urls, _ in match(urls); return true } isTargeted: { isTargeted = $0 }
    }
    private func match(_ urls: [URL]) {
        model.attempt {
            let left = try await model.session.match(urls)
            note = left.isEmpty ? nil : "No icon is named after " + left.map { "“\($0.lastPathComponent)”" }.formatted() + "."
        }
    }
}

// MARK: Contents entries

struct ContentsSheet: View {
    let model: EditorModel
    @State private var heading = "Embedded files"
    @State private var showsPages = true
    @State private var chosen = Set<String>()
    @State private var isAtStart = false
    @State private var page = 1

    var body: some View {
        let files = model.session.usedFiles, current = model.session.state.contents
        SheetFrame(title: "Embedded Files in Contents", action: current == nil ? "Add List" : "Update List", isReady: !chosen.isEmpty, cancel: { model.sheet = nil }, confirm: apply) {
            Text("Pages keeps its own table of contents to itself, so this adds a matching list next to it. Names and page numbers stay up to date. In an exported PDF or Word file, each entry is a link.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if files.isEmpty { ContentUnavailableView("No embedded files", systemImage: "paperclip", description: Text("Embed a file first, then list it here.")) } else {
                List(files) { file in
                    Toggle(isOn: Binding(get: { chosen.contains(file.id) }, set: { if $0 { chosen.insert(file.id) } else { chosen.remove(file.id) } })) {
                        HStack { Text(file.label).lineLimit(1).truncationMode(.middle); Spacer(); Text("Page \(pageNumber(file))").foregroundStyle(.secondary) }.frame(maxWidth: .infinity)
                    }
                }.frame(height: min(220, CGFloat(files.count) * 28 + 24)).clipShape(.rect(cornerRadius: 10))
            }
            Form {
                TextField("Heading", text: $heading, prompt: Text("No heading"))
                Toggle("Show page numbers", isOn: $showsPages)
                HStack {
                    Picker("Place at", selection: $isAtStart) { Text("End of page").tag(false); Text("Start of page").tag(true) }.fixedSize()
                    TextField("Page", value: $page, format: .number).labelsHidden().frame(width: 44).multilineTextAlignment(.trailing)
                    Stepper("Page", value: $page, in: 1...max(1, model.session.pageCount)).labelsHidden()
                }
            }
            Text("To put it below an existing table of contents, choose the end of that page.").font(.caption).foregroundStyle(.secondary)
        } extra: {
            if current != nil { Button("Remove List", role: .destructive) { model.sheet = nil; model.attempt { try await model.session.removeContents() } } }
        }
        .frame(width: 480)
        .onAppear {
            chosen = Set(current?.fileIDs ?? files.map(\.id))
            if let current { heading = current.heading; showsPages = current.showsPageNumbers }
            page = model.page + 1
        }
    }
    private func pageNumber(_ file: EmbeddedFile) -> Int { (model.session.icons.first { $0.role == .file(file.id) }?.page ?? 0) + 1 }
    private func apply() {
        let list = ContentsList(heading: heading.trimmingCharacters(in: .whitespaces), showsPageNumbers: showsPages, fileIDs: model.session.usedFiles.map(\.id).filter(chosen.contains))
        let index = min(max(1, page), max(1, model.session.pageCount)) - 1, start = isAtStart
        model.sheet = nil
        model.attempt { try await model.session.setContents(list, at: start ? .startOfPage(index) : .endOfPage(index)) }
    }
}
