import PagesToolsCore
import PDFKit
import SwiftUI

/// The centre of the window: the document, plus whatever needs attention.
struct DocumentView: View {
    @Bindable var model: EditorModel
    private var session: DocumentSession { model.session }

    var body: some View {
        ZStack {
            switch session.phase {
            case .ready: CanvasView(model: model).ignoresSafeArea()
            case .opening: OpeningView()
            case .locked: ContentUnavailableView("This document is locked", systemImage: "lock.fill", description: Text("Enter its password to open it."))
            case .failed(let message):
                ContentUnavailableView {
                    Label("The document couldn’t be opened", systemImage: "exclamationmark.triangle")
                } description: { Text(message) } actions: {
                    if message.contains("Automation") {
                        Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!) }
                    }
                    Button("Try Again") { Task { await session.retry() } }.buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            VStack(spacing: 10) {
                if model.isFinding { FindBar(model: model) }
                if model.isEditingInPages {
                    Banner(symbol: "square.and.pencil", text: "This document is open in Pages. Changes appear here when you come back.") { Button("Update Now") { returnFromPages() } }
                }
                if let hint = model.hint {
                    Banner(symbol: "info.circle", text: hint) {
                        Button("Edit in Pages") { model.hint = nil; model.controller?.editInPages(nil) }
                        Button("Dismiss", systemImage: "xmark") { model.hint = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }
                if session.phase == .ready, session.unmatched.contains(where: { $0.role != .picture }) {
                    Banner(symbol: "exclamationmark.triangle.fill", text: "Some icons have lost their files.") { Button("Match Files…") { model.sheet = .match } }
                }
            }.padding(.top, 10)
        }
        .overlay(alignment: .bottom) { if let activity = session.activity { ActivityPill(text: activity) } }
        .animation(.snappy(duration: 0.2), value: model.isFinding)
        .onChange(of: session.revision) { model.isEditingInPages = false }
        .sheet(isPresented: .constant(isLocked)) {
            if case .locked(let hint, let wrong) = session.phase {
                PasswordForm(title: "“\(session.title)” is protected.", hint: hint, wrong: wrong) { password in
                    if let password { Task { await session.unlock(password) } } else { model.document?.close() }
                }.id(wrong)
            }
        }
        .sheet(item: $model.sheet, onDismiss: { let next = model.afterSheet; model.afterSheet = nil; next?() }) { sheet in
            Group {
                switch sheet {
                case .export: ExportSheet(model: model)
                case .contents: ContentsSheet(model: model)
                case .setPassword: SetPasswordSheet(model: model)
                case .match: MatchSheet(model: model)
                case .orderedInsert(let urls): OrderedInsertSheet(model: model, urls: urls)
                case .importPages(let urls, let after): PlacementSheet(model: model, urls: urls, after: after ?? model.page, editing: nil)
                case .placement(let id): PlacementSheet(model: model, urls: [], after: 0, editing: id)
                }
            }.asksForFilePasswords(model, when: true)
        }
        .asksForFilePasswords(model, when: model.sheet == nil)
        .alert("Something went wrong", isPresented: Binding(get: { session.problem != nil }, set: { if !$0 { session.problem = nil } })) {} message: { Text(session.problem ?? "") }
    }

    private var isLocked: Bool { if case .locked = session.phase { true } else { false } }
    private func returnFromPages() { Task { await session.returnFromPages() } }
}

extension View {
    /// A locked PDF's password is asked for on top of whatever is showing.
    func asksForFilePasswords(_ model: EditorModel, when isFront: Bool) -> some View {
        sheet(item: Binding(get: { isFront ? model.fileLock : nil }, set: { _ in })) { lock in
            PasswordForm(title: "“\(lock.name)” is protected.", hint: nil, wrong: lock.wrong) { lock.answer($0) }
        }
    }
}

struct Banner<Actions: View>: View {
    let symbol: String, text: String
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(symbol.contains("exclamation") ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).accessibilityHidden(true)
            Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            actions.controlSize(.small)
        }
        .font(.callout).padding(.horizontal, 14).padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 14)).padding(.horizontal, 20)
    }
}

/// The first time, opening waits for an answer to a question macOS asks, which may be behind other windows.
private struct OpeningView: View {
    @State private var isSlow = false
    var body: some View {
        VStack(spacing: 14) {
            ProgressView("Opening…").controlSize(.large)
            Text("The first time, macOS asks whether Pages Tools may control Pages. Your document can’t be shown without it.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(width: 340).opacity(isSlow ? 1 : 0)
        }.task { try? await Task.sleep(for: .seconds(4)); isSlow = true }
    }
}

/// Appears only when something takes long enough to notice.
struct ActivityPill: View {
    let text: String
    @State private var isShown = false
    var body: some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(text + "…").font(.callout) }
            .padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .capsule)
            .padding(.bottom, 18).opacity(isShown ? 1 : 0)
            .task { try? await Task.sleep(for: .milliseconds(500)); isShown = true }
            .accessibilityElement(children: .combine)
    }
}

struct PasswordForm: View {
    let title: String, hint: String?, wrong: Bool
    let done: (String?) -> Void
    @State private var password = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(.tint).padding(.top, 4).accessibilityHidden(true)
            Text(title).font(.headline).multilineTextAlignment(.center)
            Text(wrong ? "That password is incorrect. Try again." : "Enter the password to open it.").foregroundStyle(wrong ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).font(.callout)
            SecureField("Password", text: $password).accessibilityLabel("Password").focused($isFocused).onSubmit(submit)
            if let hint, !hint.isEmpty { Text("Hint: \(hint)").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                Button("Cancel", role: .cancel) { done(nil) }.keyboardShortcut(.cancelAction).frame(maxWidth: .infinity)
                Button("Open", action: submit).keyboardShortcut(.defaultAction).disabled(password.isEmpty).buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
            }.controlSize(.large).buttonSizing(.flexible)
        }
        .padding(22).frame(width: 320).onAppear { isFocused = true }
        .onChange(of: wrong, initial: true) { if wrong { AccessibilityNotification.Announcement("That password is incorrect.").post() } }
    }
    private func submit() { if !password.isEmpty { done(password) } }
}

struct FindBar: View {
    @Bindable var model: EditorModel
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu("Find Options", systemImage: "magnifyingglass") {
                    Toggle("Match Case", isOn: $model.matchesCase); Toggle("Replace", isOn: $model.isReplacing)
                }.labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
                TextField("Find", text: $model.query).accessibilityLabel("Find").textFieldStyle(.plain).focused($isFocused).onSubmit { model.step(1) }
                Text(model.query.isEmpty ? "" : model.matches.isEmpty ? "Not found" : "\(model.matchIndex + 1) of \(model.matches.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                ControlGroup {
                    Button("Previous", systemImage: "chevron.left") { model.step(-1) }
                    Button("Next", systemImage: "chevron.right") { model.step(1) }
                }.labelStyle(.iconOnly).frame(width: 60).disabled(model.matches.isEmpty)
                Button("Done") { close() }.keyboardShortcut(.cancelAction)
            }
            if model.isReplacing {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
                    TextField("Replace with", text: $model.replacement).accessibilityLabel("Replace with").textFieldStyle(.plain)
                    Button("Replace All") { model.replaceMatches(all: true) }
                    Button("Replace") { model.replaceMatches(all: false) }
                }.disabled(model.matches.isEmpty)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9).frame(width: 460)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .onAppear { isFocused = true }
    }
    private func close() { model.isFinding = false; model.isReplacing = false; model.search() }
}

// MARK: Thumbnails

struct ThumbnailsView: View {
    let model: EditorModel
    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(0..<(model.session.phase == .ready ? model.session.pageCount : 0), id: \.self) { page in Thumbnail(model: model, page: page).id(page) }
                }.padding(.vertical, 12).frame(maxWidth: .infinity)
            }
            .onChange(of: model.page) { withAnimation(.snappy(duration: 0.2)) { reader.scrollTo(model.page) } }
        }
        .accessibilityLabel("Page thumbnails")
    }
}

private struct Thumbnail: View {
    let model: EditorModel, page: Int
    @State private var isTargeted = false
    @State private var image: NSImage?

    private var imported: ImportedPage? {
        for case (let image, .importedPage(let id)) in model.session.images.map({ ($0, $0.role) }) where image.page == page { return model.session.importedPage(id) }
        return nil
    }

    var body: some View {
        let size = model.session.pageSize(page), isCurrent = model.page == page, width: CGFloat = size.width > size.height ? 118 : 92, height = width * size.height / size.width
        Button { model.canvas?.scroll(to: page) } label: {
            VStack(spacing: 5) {
                Group { if let image { Image(nsImage: image).resizable() } else { Color.white } }
                    .frame(width: width, height: height)
                    .clipShape(.rect(cornerRadius: 2))
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .padding(4)
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.tint, lineWidth: 3).opacity(isCurrent ? 1 : 0) }
                Text("\(page + 1)").font(.caption).foregroundStyle(isCurrent ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)).fontWeight(isCurrent ? .semibold : .regular)
            }.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { if isTargeted { Capsule().fill(.tint).frame(width: width, height: 3).offset(y: 9) } }
        .dropDestination(for: URL.self) { urls, place in
            let pdfs = urls.filter { EmbeddedFile.kind(of: $0) == .pdf }
            guard !pdfs.isEmpty else { return false }
            model.sheet = .importPages(pdfs, after: place.y < height / 2 ? page - 1 : page)
            return true
        } isTargeted: { isTargeted = $0 }
        .contextMenu {
            Button("Import PDF Pages After This…") { model.chooseFiles("Choose PDFs whose pages should become pages of this document.", pdfOnly: true) { model.sheet = .importPages($0, after: page) } }
            if let imported {
                Button("Placement and Crop…") { model.sheet = .placement(imported.id) }
                Divider()
                Button("Delete Imported Page", role: .destructive) { model.attempt { try await model.session.removeImportedPages([imported.id]) } }
            }
        }
        .task(id: model.session.revision) { image = model.session.pdf?.page(at: page)?.thumbnail(of: CGSize(width: width * 2, height: height * 2), for: .mediaBox) }
        .accessibilityLabel("Page \(page + 1)").accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
