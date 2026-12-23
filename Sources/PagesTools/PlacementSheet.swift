import PagesToolsCore
import PDFKit
import SwiftUI

/// Tool 3: chooses which PDF pages come in, and fits, fills, places and crops them. Also used to change pages that are already in.
struct PlacementSheet: View {
    let model: EditorModel, urls: [URL]
    @State var after: Int
    /// The imported page being changed, or nil when bringing in new ones.
    let editing: String?

    struct Item: Identifiable { let id: String; let source: String, name: String, index: Int; let page: PDFPage; var isIncluded = true; var placement = PagePlacement() }
    enum Tool: String, CaseIterable { case place = "Place", crop = "Crop" }
    @State private var items: [Item] = []
    /// PDF pages can't be drawn once their documents are gone.
    @State private var documents: [PDFDocument] = []
    @State private var focus: String?
    @State private var forAll = true
    @State private var tool = Tool.place
    @State private var isLoading = true

    private var isNew: Bool { editing == nil }
    private var size: CGSize { model.session.pageSize(max(0, min(after, model.session.pageCount - 1))) }

    var body: some View {
        let count = items.filter(\.isIncluded).count
        SheetFrame(title: isNew ? "Import PDF Pages" : "Placement and Crop", action: isNew ? "Import \(count) \(count == 1 ? "Page" : "Pages")" : "Apply", isReady: !items.isEmpty && (!isNew || count > 0), cancel: { model.sheet = nil }, confirm: apply) {
            HStack(alignment: .top, spacing: 16) {
                list.frame(width: 132)
                centre
                ScrollView { controls.padding(.trailing, 10) }.frame(width: 240)
            }
        } extra: {
            if isNew {
                Picker("Insert", selection: $after) {
                    Text("Before page 1").tag(-1)
                    ForEach(0..<model.session.pageCount, id: \.self) { Text($0 == model.session.pageCount - 1 ? "At the end" : "After page \($0 + 1)").tag($0) }
                }.fixedSize()
            }
        }
        .frame(width: 940, height: 700)
        .task { await load() }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isNew, items.count > 1 {
                HStack { Button("All") { for i in items.indices { items[i].isIncluded = true } }; Button("None") { for i in items.indices { items[i].isIncluded = false } } }.controlSize(.small)
            }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach($items) { $item in
                            Button { focus = item.id } label: {
                                VStack(spacing: 4) {
                                    PageImage(page: item.page, placement: item.placement, size: size).frame(width: 84, height: 84 * size.height / size.width)
                                        .opacity(item.isIncluded ? 1 : 0.35).padding(4)
                                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.tint, lineWidth: 3).opacity(focus == item.id ? 1 : 0) }
                                }.contentShape(.rect)
                            }.buttonStyle(.plain).accessibilityLabel("\(item.name), page \(item.index + 1)").accessibilityAddTraits(focus == item.id ? .isSelected : [])
                            if isNew { Toggle("Page \(item.index + 1)", isOn: $item.isIncluded).font(.caption) } else { Text("Page \(item.index + 1)").font(.caption) }
                        }
                    }.padding(.vertical, 6).frame(maxWidth: .infinity)
                }.onChange(of: items.count) { if let focus { reader.scrollTo(focus) } }
            }.background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
        }
    }

    private var centre: some View {
        VStack(spacing: 10) {
            Picker("Tool", selection: $tool) { ForEach(Tool.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden().frame(width: 180)
            if let i = items.firstIndex(where: { $0.id == focus }) {
                PlacementPreview(page: items[i].page, placement: Binding(get: { items[i].placement }, set: { set($0) }), size: size, tool: tool)
                Text(tool == .place ? "Drag the PDF page to move it, or its handles to resize it." : "Drag the edges to choose what stays.").font(.caption).foregroundStyle(.secondary)
            } else if isLoading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else { ContentUnavailableView("No pages to import", systemImage: "document") }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var controls: some View {
        if let item = items.first(where: { $0.id == focus }) {
            VStack(alignment: .leading, spacing: 0) {
                if items.count > 1 {
                    Picker("Change", selection: $forAll) { Text("All pages").tag(true); Text("This page").tag(false) }.pickerStyle(.segmented).buttonSizing(.flexible).labelsHidden().padding(.bottom, 16)
                        .onChange(of: forAll) { if forAll { set(item.placement) } }
                }
                PlacementControls(placement: Binding(get: { item.placement }, set: { set($0) }))
            }
        }
    }

    private func set(_ placement: PagePlacement) {
        for i in items.indices where forAll || items[i].id == focus { items[i].placement = placement }
    }

    private func load() async {
        defer { isLoading = false }
        let session = model.session
        if let editing {
            forAll = false
            for page in session.state.pages {
                guard let source = session.sourcePage(page) else { continue }
                if let document = source.document { documents.append(document) }
                items.append(Item(id: page.id, source: page.source, name: page.sourceName, index: page.index, page: source, placement: page.placement))
            }
            focus = editing
            return
        }
        for url in urls {
            do {
                guard let (id, document) = try await model.withPassword(url, { try session.addSource(url, password: $0) }) else { continue }
                documents.append(document)
                for i in 0..<document.pageCount { if let page = document.page(at: i) { items.append(Item(id: "\(id)-\(i)", source: id, name: url.lastPathComponent, index: i, page: page)) } }
            } catch { session.problem = error.localizedDescription }
        }
        focus = items.first?.id
        if items.isEmpty { model.sheet = nil }
    }

    private func apply() {
        let session = model.session, items = items, after = after
        model.sheet = nil
        if editing != nil { return model.attempt { try await session.setPlacement(Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.placement) })) } }
        model.attempt {
            try await session.importPages(items.filter(\.isIncluded).map { .init(source: $0.source, sourceName: $0.name, index: $0.index, placement: $0.placement) }, after: after)
            model.canvas?.scroll(to: after + 1)
        }
    }
}

/// A document page with the PDF page drawn on it as it will come out.
private struct PageImage: View {
    let page: PDFPage, placement: PagePlacement, size: CGSize
    var body: some View {
        Canvas { context, area in
            context.withCGContext { cg in
                cg.setFillColor(.white); cg.fill(CGRect(origin: .zero, size: area))
                cg.translateBy(x: 0, y: area.height); cg.scaleBy(x: area.width / size.width, y: -area.height / size.height)
                PageRenderer.draw(page, placement, on: size, in: cg)
            }
        }.shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
    }
}

private struct PlacementPreview: View {
    let page: PDFPage
    @Binding var placement: PagePlacement
    let size: CGSize, tool: PlacementSheet.Tool

    var body: some View {
        GeometryReader { room in
            let source = PageRenderer.size(page), shown = tool == .place ? size : source
            let scale = min((room.size.width - 40) / shown.width, (room.size.height - 40) / shown.height), area = CGSize(width: shown.width * scale, height: shown.height * scale)
            ZStack(alignment: .topLeading) {
                if tool == .place {
                    PageImage(page: page, placement: placement, size: size)
                    AdjustBox(rect: scaled(placement.destination(source: source, page: size), scale), keepsShape: true) { new in
                        placement.place(at: scaled(new, 1 / scale), page: size)
                    }
                } else {
                    PageImage(page: page, placement: PagePlacement(), size: source)
                    let kept = scaled(placement.source(source), scale)
                    Path { $0.addRect(CGRect(origin: .zero, size: area)); $0.addRect(kept) }.fill(.black.opacity(0.45), style: FillStyle(eoFill: true)).allowsHitTesting(false)
                    AdjustBox(rect: kept, keepsShape: false) { new in
                        let r = scaled(new, 1 / scale).intersection(CGRect(origin: .zero, size: source))
                        guard r.width > 8, r.height > 8 else { return }
                        placement.crop = .init(top: r.minY, left: r.minX, bottom: source.height - r.maxY, right: source.width - r.maxX)
                    }
                }
            }
            .frame(width: area.width, height: area.height)
            .position(x: room.size.width / 2, y: room.size.height / 2)
        }.background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10)).clipShape(.rect(cornerRadius: 10))
        .accessibilityLabel(tool == .place ? "Placement preview" : "Crop preview").accessibilityHint("Exact amounts can be typed in the fields beside this.")
    }
    private func scaled(_ r: CGRect, _ by: CGFloat) -> CGRect { CGRect(x: r.minX * by, y: r.minY * by, width: r.width * by, height: r.height * by) }
}

/// A box that can be dragged and resized by eight handles.
private struct AdjustBox: View {
    let rect: CGRect, keepsShape: Bool
    let change: (CGRect) -> Void
    @State private var start: CGRect?
    private static let handles = [0, 0.5, 1].flatMap { x in [0, 0.5, 1].map { UnitPoint(x: x, y: $0) } }.filter { $0 != .center }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(.tint, lineWidth: 1).contentShape(.rect)
                .frame(width: max(1, rect.width), height: max(1, rect.height)).offset(x: rect.minX, y: rect.minY)
                .gesture(drag { $0.offsetBy(dx: $1.width, dy: $1.height) })
            ForEach(Self.handles, id: \.self) { handle in
                Rectangle().fill(.white).frame(width: 9, height: 9).border(Color(white: 0.25), width: 1).padding(5).contentShape(.rect)
                    .offset(x: rect.minX + handle.x * rect.width - 9.5, y: rect.minY + handle.y * rect.height - 9.5)
                    .gesture(drag { resized($0, handle, $1) })
            }
        }
    }

    private func drag(_ edit: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
            if start == nil { start = rect }
            change(edit(start!, value.translation))
        }.onEnded { _ in start = nil }
    }

    private func resized(_ old: CGRect, _ handle: UnitPoint, _ by: CGSize) -> CGRect {
        let dx = handle.x == 0 ? -by.width : handle.x == 1 ? by.width : 0, dy = handle.y == 0 ? -by.height : handle.y == 1 ? by.height : 0
        var width = max(12, old.width + dx), height = max(12, old.height + dy)
        if keepsShape {
            let scale = handle.x == 0.5 ? height / old.height : handle.y == 0.5 ? width / old.width : max(width / old.width, height / old.height)
            width = old.width * scale; height = old.height * scale
        }
        let x = handle.x == 0 ? old.maxX - width : handle.x == 1 ? old.minX : old.midX - width / 2
        let y = handle.y == 0 ? old.maxY - height : handle.y == 1 ? old.minY : old.midY - height / 2
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
