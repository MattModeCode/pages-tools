import PagesToolsCore
import SwiftUI

/// The Format sidebar. What it shows follows what is selected, as in Pages.
struct FormatView: View {
    let model: EditorModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                if model.session.phase != .ready { EmptyView() }
                else if let editor = model.editor { TextFormat(model: model, editor: editor) }
                else if let file = model.selectedFile, let image = model.selection { IconFormat(model: model, file: file, image: image).id(file.id) }
                else if let page = model.selectedPage { PageFormat(model: model, page: page).id(page.id) }
                else if let image = model.selection { PictureFormat(model: model, image: image) }
                else { DocumentFormat(model: model) }
            }.padding(16)
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Format")
    }
}

private struct Section<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 14)
    }
}

/// A length with its unit and a stepper. Holds points; shows centimetres or inches.
struct LengthField: View {
    let title: String
    @Binding var points: Double
    var range: ClosedRange<Double> = 0...10_000
    @State private var draft = 0.0
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(.secondary).frame(minWidth: 40, alignment: .leading)
            TextField(title, value: $draft, format: .number.precision(.fractionLength(0...2))).accessibilityLabel(title).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).labelsHidden().focused($isFocused).onSubmit(apply)
            Text(Length.unit).foregroundStyle(.secondary).font(.caption)
            Stepper(title, value: Binding(get: { points / Length.points }, set: { points = min(max($0 * Length.points, range.lowerBound), range.upperBound) }), step: Length.step).labelsHidden()
        }
        .font(.callout)
        .onChange(of: points, initial: true) { draft = points / Length.points }
        .onChange(of: isFocused) { if !isFocused { apply() } }
        .accessibilityElement(children: .contain)
    }
    private func apply() {
        let new = min(max(draft * Length.points, range.lowerBound), range.upperBound)
        if abs(new - points) > 0.2 { points = new } else { draft = points / Length.points }
    }
}

// MARK: Text

private struct TextFormat: View {
    let model: EditorModel, editor: ParagraphEditor
    private static let families = NSFontManager.shared.availableFontFamilies

    var body: some View {
        // Reading this keeps the controls in step with the cursor.
        let _ = model.editorChange
        let font = editor.currentFont, family = font.familyName ?? font.fontName, manager = NSFontManager.shared
        let faces = (manager.availableMembers(ofFontFamily: family) ?? []).compactMap { m in (m[0] as? String).flatMap { name in (m[1] as? String).map { (name: name, title: $0) } } }
        let traits = manager.traits(of: font)
        Section(title: "Font") {
            Picker("Font", selection: Binding(get: { family }, set: { new in editor.changeFont { manager.convert($0, toFamily: new) } })) {
                if !Self.families.contains(family) { Text(family).tag(family) }
                ForEach(Self.families, id: \.self) { Text($0).tag($0) }
            }.labelsHidden()
            HStack {
                Picker("Typeface", selection: Binding(get: { font.fontName }, set: { new in editor.changeFont { NSFont(name: new, size: $0.pointSize) ?? $0 } })) {
                    if !faces.contains(where: { $0.name == font.fontName }) { Text("Regular").tag(font.fontName) }
                    ForEach(faces, id: \.name) { Text($0.title).tag($0.name) }
                }.labelsHidden()
                SizeField(size: font.pointSize) { new in editor.changeFont { manager.convert($0, toSize: new) } }
            }
            HStack {
                ControlGroup {
                    Toggle("Bold", systemImage: "bold", isOn: trait(.boldFontMask, traits)).keyboardShortcut("b")
                    Toggle("Italic", systemImage: "italic", isOn: trait(.italicFontMask, traits)).keyboardShortcut("i")
                }.labelStyle(.iconOnly).toggleStyle(.button).fixedSize()
                Spacer()
            }
            HStack {
                Text("Text colour"); Spacer()
                ColorPicker("Text colour", selection: Binding(get: { Color(nsColor: editor.currentColour) }, set: { editor.changeColour(NSColor($0)) }), supportsOpacity: false).labelsHidden()
            }
        }
        Divider().padding(.bottom, 14)
        Text("Alignment, spacing, lists and styles are changed in Pages.").font(.callout).foregroundStyle(.secondary)
        Button("Edit in Pages") { model.controller?.editInPages(nil) }.padding(.top, 4)
    }

    private func trait(_ mask: NSFontTraitMask, _ traits: NSFontTraitMask) -> Binding<Bool> {
        Binding(get: { traits.contains(mask) }, set: { on in editor.changeFont { on ? NSFontManager.shared.convert($0, toHaveTrait: mask) : NSFontManager.shared.convert($0, toNotHaveTrait: mask) } })
    }
}

private struct SizeField: View {
    let size: CGFloat, change: (CGFloat) -> Void
    @State private var draft = 11.0
    var body: some View {
        HStack(spacing: 2) {
            TextField("Size", value: $draft, format: .number.precision(.fractionLength(0...1))).accessibilityLabel("Size").textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 46).onSubmit { if draft >= 1, draft <= 400 { change(draft) } else { draft = size } }
            Text("pt").font(.caption).foregroundStyle(.secondary)
            Stepper("Size", value: Binding(get: { size }, set: { change(min(max($0, 1), 400)) })).labelsHidden()
        }.onChange(of: size, initial: true) { draft = size }
    }
}

// MARK: Icons

private struct IconFormat: View {
    let model: EditorModel, file: EmbeddedFile, image: PlacedImage
    private enum Tab: String, CaseIterable { case file = "File", arrange = "Arrange" }
    @State private var tab = Tab.file
    @State private var label = ""
    @FocusState private var isNaming: Bool

    var body: some View {
        Picker("Section", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).buttonSizing(.flexible).labelsHidden().padding(.bottom, 14)
        if tab == .file {
            Section(title: "Embedded File") {
                HStack(spacing: 12) {
                    Group { if let preview = model.session.preview(of: file) { Image(decorative: preview, scale: 1).resizable().scaledToFit() } else { Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(.secondary) } }
                        .frame(width: 60, height: 60).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8)).clipShape(.rect(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(file.name).lineLimit(2).truncationMode(.middle)
                        Text(details).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button(file.kind == .audio ? "Play" : "Preview", systemImage: file.kind == .audio ? "play.fill" : "eye") { model.canvas?.togglePreview() }
                    Button("Replace…") { model.replaceSelection() }
                }
                if file.hasUnlockedCopy { Label("This PDF is protected. An unlocked copy is added to the back of a standard PDF export.", systemImage: "lock.open").font(.caption).foregroundStyle(.secondary) }
            }
            Divider().padding(.bottom, 14)
            Section(title: "Label") {
                TextField("Label", text: $label, axis: .vertical).accessibilityLabel("Label").lineLimit(1...3).textFieldStyle(.roundedBorder).labelsHidden().focused($isNaming).onSubmit(rename)
                Toggle(file.kind == .audio ? "Show length" : "Show thumbnail", isOn: Binding(get: { file.showsThumbnail }, set: { on in model.update(file, "Thumbnail") { $0.showsThumbnail = on } })).disabled(file.kind == .audio || model.session.preview(of: file) == nil).opacity(file.kind == .audio ? 0 : 1)
            }
        } else { ArrangeFields(model: model, image: image) }
        Color.clear.frame(height: 0)
            .onChange(of: file.label, initial: true) { label = file.label }
            .onChange(of: isNaming) { if !isNaming { rename() } }
            .onReceive(NotificationCenter.default.publisher(for: .renameIcon)) { if $0.object as? EditorModel === model { tab = .file; isNaming = true } }
    }

    private func rename() {
        let new = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if new.isEmpty { label = file.label } else { model.update(file, "Rename") { $0.label = new } }
    }
    private var symbol: String { switch file.kind { case .pdf: "document.fill"; case .image: "photo.fill"; case .audio: "waveform" } }
    private var details: String {
        let size = file.size.formatted(.byteCount(style: .file)), kind = file.fileExtension.isEmpty ? "" : file.fileExtension + ", "
        return kind + size + (file.duration.map { ", " + IconArtwork.time($0) } ?? "")
    }
}

/// Size and position, laid out like the Arrange tab in Pages.
private struct ArrangeFields: View {
    let model: EditorModel, image: PlacedImage
    var body: some View {
        let page = model.session.pageSize(image.page), frame = image.frame
        if image.isInline {
            Text("This image moves with the text, so its size and position are changed in Pages.").font(.callout).foregroundStyle(.secondary)
            Button("Edit in Pages") { model.controller?.editInPages(nil) }.padding(.top, 4)
        } else {
            Section(title: "Size") {
                LengthField(title: "Width", points: set(frame.width) { let h = $0 * frame.height / frame.width; return CGRect(x: frame.minX, y: frame.maxY - h, width: $0, height: h) }, range: 24...page.width)
                LengthField(title: "Height", points: set(frame.height) { let w = $0 * frame.width / frame.height; return CGRect(x: frame.minX, y: frame.maxY - $0, width: w, height: $0) }, range: 24...page.height)
            }
            Divider().padding(.bottom, 14)
            Section(title: "Position") {
                LengthField(title: "X", points: set(frame.minX) { CGRect(x: $0, y: frame.minY, width: frame.width, height: frame.height) }, range: 0...max(0, page.width - frame.width))
                LengthField(title: "Y", points: set(page.height - frame.maxY) { CGRect(x: frame.minX, y: page.height - $0 - frame.height, width: frame.width, height: frame.height) }, range: 0...max(0, page.height - frame.height))
            }
        }
    }
    private func set(_ value: Double, _ frame: @escaping (Double) -> CGRect) -> Binding<Double> {
        Binding(get: { value }, set: { new in let target = frame(new); model.attempt { try await model.session.move(image, to: target, name: "Arrange") } })
    }
}

private struct PictureFormat: View {
    let model: EditorModel, image: PlacedImage
    var body: some View {
        Section(title: "Picture") {
            Text("Turn this picture into an icon that opens a PDF, image or recording. It keeps its place and size.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Replace with File Icon…") { model.replaceSelection() }
        }
        Divider().padding(.bottom, 14)
        ArrangeFields(model: model, image: image)
    }
}

// MARK: Imported pages

private struct PageFormat: View {
    let model: EditorModel, page: ImportedPage
    @State private var placement = PagePlacement()
    @State private var appliesToAll = false
    var body: some View {
        let siblings = model.session.state.pages
        Section(title: "PDF Page") {
            Text("\(page.sourceName), page \(page.index + 1)").foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            Button("Adjust on Page…", systemImage: "crop") { model.sheet = .placement(page.id) }
        }
        Divider().padding(.bottom, 14)
        PlacementControls(placement: $placement)
        if siblings.count > 1 { Toggle("Apply to all \(siblings.count) imported pages", isOn: $appliesToAll).padding(.top, 10) }
        Button("Apply") {
            let new = placement, targets = appliesToAll ? siblings.map(\.id) : [page.id]
            model.attempt { try await model.session.setPlacement(Dictionary(uniqueKeysWithValues: targets.map { ($0, new) })) }
        }.buttonStyle(.borderedProminent).disabled(placement == page.placement && !appliesToAll).padding(.top, 8)
        .onChange(of: page.placement, initial: true) { placement = page.placement }
    }
}

struct PlacementControls: View {
    @Binding var placement: PagePlacement
    var body: some View {
        Section(title: "Placement") {
            Picker("Placement", selection: $placement.mode) { Text("Fit").tag(PagePlacement.Mode.fit); Text("Fill").tag(PagePlacement.Mode.fill); Text("Manual").tag(PagePlacement.Mode.manual) }.pickerStyle(.segmented).buttonSizing(.flexible).labelsHidden()
            Text(explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if placement.mode == .manual { edges("Space around the page", $placement.margins) }
        }
        Section(title: "Crop") {
            edges("Trim from the PDF page", $placement.crop)
            Button("Reset Crop") { placement.crop = .zero }.disabled(placement.crop == .zero).controlSize(.small)
        }
        Toggle("Show the document’s header and footer", isOn: $placement.showsHeaderAndFooter).fixedSize(horizontal: false, vertical: true)
    }
    private var explanation: String {
        switch placement.mode {
        case .fit: "Shows the whole PDF page, as large as it can be."
        case .fill: "Covers the whole page and trims what doesn’t fit."
        case .manual: "Drag the PDF page, or type the space around it."
        }
    }
    private func edges(_ title: String, _ value: Binding<PagePlacement.Edges>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            LengthField(title: "Top", points: value.top); LengthField(title: "Bottom", points: value.bottom)
            LengthField(title: "Left", points: value.left); LengthField(title: "Right", points: value.right)
        }
    }
}

// MARK: Nothing selected

private struct DocumentFormat: View {
    let model: EditorModel
    var body: some View {
        let session = model.session
        Section(title: "Embedded Files") {
            if session.icons.isEmpty { Text("Drag a PDF, image or recording onto a page to embed it as an icon.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            ForEach(session.icons) { icon in
                if case .file(let id) = icon.role {
                    let file = session.file(id)
                    Button { model.selection = icon; model.canvas?.reveal(icon.frame.insetBy(dx: -40, dy: -40), on: icon.page) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: file == nil ? "exclamationmark.triangle.fill" : file!.kind == .pdf ? "document.fill" : file!.kind == .image ? "photo.fill" : "waveform").foregroundStyle(file == nil ? .orange : file!.kind == .pdf ? .red : file!.kind == .image ? .blue : .purple).frame(width: 18).accessibilityHidden(true)
                            Text(file?.label ?? icon.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text("\(icon.page + 1)").foregroundStyle(.secondary).monospacedDigit().accessibilityLabel("Page \(icon.page + 1)")
                        }.contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
            Button("Embed File…") { model.controller?.embedFile(nil) }
        }
        Divider().padding(.bottom, 14)
        Section(title: "Contents") {
            Text(session.state.contents.map { "Lists \($0.fileIDs.count) embedded \($0.fileIDs.count == 1 ? "file" : "files")." } ?? "Embedded files aren’t listed in the contents.").font(.callout).foregroundStyle(.secondary)
            Button(session.state.contents == nil ? "Add to Contents…" : "Change…") { model.sheet = .contents }.disabled(session.usedFiles.isEmpty)
        }
        Divider().padding(.bottom, 14)
        Section(title: "Protection") {
            Text(session.hasPassword ? "This project is saved with a password." : "This project has no password.").font(.callout).foregroundStyle(.secondary)
            Button(session.hasPassword ? "Change Password…" : "Set Password…") { model.sheet = .setPassword }
        }
    }
}
