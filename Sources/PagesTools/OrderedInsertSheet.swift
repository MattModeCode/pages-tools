import PagesToolsCore
import SwiftUI

/// Tool 2: adds many files at once, in an order read from their names.
struct OrderedInsertSheet: View {
    let model: EditorModel
    @State var urls: [URL]
    @State private var rule = NamingRule(name: "", pattern: FilenamePattern(parts: []), keys: [])
    @State private var saved = SavedRules.load()
    @State private var onNewPages = false
    @State private var page = 1
    @State private var columns = 4
    @State private var isTargeted = false
    @State private var isNaming = false
    @State private var ruleName = ""

    private var rows: [NamingRule.Row<URL>] { rule.sort(urls) { $0.lastPathComponent } }

    var body: some View {
        let rows = rows, misfits = rows.filter { $0.reading == nil }.count
        SheetFrame(title: "Ordered Insert", action: urls.isEmpty ? "Insert" : "Insert \(urls.count) \(urls.count == 1 ? "File" : "Files")", isReady: !urls.isEmpty, cancel: { model.sheet = nil }, confirm: insert) {
            if urls.isEmpty { empty } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Filename pattern").font(.headline); Spacer()
                        Menu("Saved Patterns") {
                            ForEach(saved) { item in Button(item.name) { rule = item } }
                            if !saved.isEmpty { Divider() }
                            Button("Save This Pattern…") { ruleName = ""; isNaming = true }
                            if !saved.isEmpty { Menu("Delete") { ForEach(saved) { item in Button(item.name) { saved.removeAll { $0.id == item.id }; SavedRules.store(saved) } } } }
                            Divider()
                            Button("Start Over") { learn() }
                        }.fixedSize()
                    }
                    PatternStrip(rule: $rule)
                    Text("Drag across the name to mark a part, then say what it is.").font(.caption).foregroundStyle(.secondary)
                }
                SortKeys(rule: $rule, files: urls.map(\.lastPathComponent))
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Order").font(.headline)
                        if misfits > 0 { Label("\(misfits) \(misfits == 1 ? "file doesn’t" : "files don’t") fit the pattern and will go last", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange) }
                        Spacer()
                        Button("Add Files…") { choose() }.controlSize(.small)
                    }
                    preview(rows)
                }
                HStack(spacing: 16) {
                    Picker("Place on", selection: $onNewPages) { Text("Page").tag(false); Text("New pages at the end").tag(true) }.fixedSize()
                    if !onNewPages {
                        HStack(spacing: 4) { TextField("Page", value: $page, format: .number).accessibilityLabel("Page").labelsHidden().frame(width: 44).multilineTextAlignment(.trailing); Stepper("Page", value: $page, in: 1...max(1, model.session.pageCount)).labelsHidden() }
                    }
                    Stepper("Icons per row: \(columns)", value: $columns, in: 1...6)
                    Spacer()
                }
            }
        }
        .frame(width: 720, height: urls.isEmpty ? 380 : 700)
        .dropDestination(for: URL.self) { new, _ in add(new); return true } isTargeted: { isTargeted = $0 }
        .onAppear { page = model.page + 1; if !urls.isEmpty { add([]) ; learn() } }
        .alert("Save Pattern", isPresented: $isNaming) {
            TextField("Name", text: $ruleName).accessibilityLabel("Name")
            Button("Save") { var new = rule; new.id = UUID(); new.name = ruleName.isEmpty ? rule.pattern.sample : ruleName; saved.append(new); SavedRules.store(saved) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Saved patterns can be used again with other files.") }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Drop files here", systemImage: "square.and.arrow.down.on.square")
        } description: { Text("Add PDFs, images or recordings with similar names, such as Export-NC-CP-20220329.pdf. They are sorted by the parts of the name you choose.") } actions: { Button("Choose Files…") { choose() }.buttonStyle(.borderedProminent) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isTargeted ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.4)), in: .rect(cornerRadius: 14))
    }

    private func preview(_ rows: [NamingRule.Row<URL>]) -> some View {
        List {
            ForEach(Array(rows.enumerated()), id: \.element.item) { i, row in
                HStack(spacing: 10) {
                    Text("\(i + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
                    if row.reading == nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Doesn’t fit the pattern") }
                    Text(row.item.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(summary(row.reading)).foregroundStyle(.secondary).lineLimit(1)
                    Button("Remove", systemImage: "xmark.circle.fill") { urls.removeAll { $0 == row.item } }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.tertiary)
                }
            }
        }.frame(minHeight: 120).clipShape(.rect(cornerRadius: 10))
    }

    private func summary(_ reading: FilenamePattern.Reading?) -> String {
        guard let reading else { return "Doesn’t fit" }
        return rule.keys.compactMap { key in
            switch key.field {
            case .date: reading.date.map(Self.date)
            case .part(let i): reading.values.indices.contains(i) ? reading.values[i] : nil
            }
        }.joined(separator: ", ")
    }
    private static func date(_ value: Int) -> String {
        let year = value / 10_000, month = value / 100 % 100, day = value % 100
        let parts = DateComponents(calendar: .init(identifier: .gregorian), year: year == 0 ? 2000 : year, month: max(1, month), day: max(1, day))
        guard let date = parts.date else { return "" }
        var style = Date.FormatStyle(timeZone: .current)
        if day > 0 { style = style.day() }; if month > 0 { style = style.month(.abbreviated) }; if year > 0 { style = style.year() }
        return date.formatted(style)
    }

    private func choose() { model.chooseFiles("Choose PDFs, images or recordings to insert in order.", add) }
    private func add(_ new: [URL]) {
        let isFirst = urls.isEmpty, usable = new.filter { EmbeddedFile.kind(of: $0) != nil }
        urls += usable.filter { !urls.contains($0) }
        if usable.count < new.count { model.session.problem = "Only PDFs, images and audio files can be added." }
        if isFirst, !urls.isEmpty { learn() }
        if urls.count > 12 { onNewPages = true }
    }
    private func learn() {
        let names = urls.map { $0.deletingPathExtension().lastPathComponent }
        guard let sample = names.first else { return }
        rule = NamingRule(name: "", pattern: FilenamePattern(sample: sample, batch: names), keys: [])
        rule.suggestKeys()
    }

    private func insert() {
        let ordered = rows.map(\.item), start = page - 1, fresh = onNewPages, columns = columns
        model.sheet = nil
        model.attempt {
            let files = await model.add(ordered)
            guard !files.isEmpty else { return }
            let session = model.session, first = fresh ? session.pageCount : min(max(0, start), session.pageCount - 1), icon = DocumentSession.iconSize
            let size = session.pageSize(fresh ? 0 : first), margin: CGFloat = 54, rowHeight = icon.height + 20
            let perPage = columns * max(1, Int((size.height - 2 * margin + 20) / rowHeight)), step = (size.width - 2 * margin) / CGFloat(columns)
            let needed = (files.count + perPage - 1) / perPage, extra = max(0, first + needed - session.pageCount)
            try await session.embed(files.enumerated().map { i, file in
                let place = i % perPage
                return (file, first + i / perPage, CGPoint(x: margin + step * (CGFloat(place % columns) + 0.5), y: size.height - margin - icon.height / 2 - CGFloat(place / columns) * rowHeight))
            }, newPages: extra)
            model.canvas?.scroll(to: first)
        }
    }
}

private enum SavedRules {
    private static let key = "SavedPatterns"
    static func load() -> [NamingRule] { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([NamingRule].self, from: $0) } ?? [] }
    static func store(_ rules: [NamingRule]) { UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: key) }
}

extension FilenamePattern.Role {
    var title: String { switch self { case .separator: "Separator"; case .ignore: "Ignore"; case .text: "Text"; case .number: "Number"; case .year: "Year"; case .month: "Month"; case .day: "Day" } }
    var colour: Color { switch self { case .separator, .ignore: .gray; case .text: .blue; case .number: .teal; case .year: .orange; case .month: .pink; case .day: .purple } }
    static let choices: [Self] = [.year, .month, .day, .text, .number, .ignore]
}

/// The sample name, one cell per character, with its parts coloured in.
private struct PatternStrip: View {
    @Binding var rule: NamingRule
    @State private var drag: Range<Int>?
    @State private var chosen: Range<Int>?
    private static let cell: CGFloat = 15

    var body: some View {
        let characters = Array(rule.pattern.sample), roles = rule.pattern.parts.flatMap { part in part.text.map { _ in part.role } }
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    ForEach(characters.indices, id: \.self) { i in
                        let isMarked = (drag ?? chosen)?.contains(i) == true
                        Text(String(characters[i])).font(.system(size: 17, design: .monospaced)).frame(width: Self.cell, height: 32)
                            .background(isMarked ? AnyShapeStyle(.tint.opacity(0.45)) : AnyShapeStyle(roles[i].colour.opacity(roles[i] == .separator ? 0 : roles[i] == .ignore ? 0.12 : 0.22)))
                    }
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let a = index(value.startLocation.x, characters.count), b = index(value.location.x, characters.count)
                    drag = min(a, b)..<max(a, b) + 1
                }.onEnded { value in
                    // A plain click picks the whole part.
                    if abs(value.translation.width) < 4 { chosen = part(at: index(value.location.x, characters.count)) } else { chosen = drag }
                    drag = nil
                })
                .popover(isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), attachmentAnchor: .rect(.rect(CGRect(x: CGFloat(chosen?.lowerBound ?? 0) * Self.cell, y: 0, width: CGFloat(chosen?.count ?? 1) * Self.cell, height: 32))), arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("“\(chosen.map { String(characters[$0.clamped(to: characters.indices)]) } ?? "")” is the…").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 4)
                        ForEach(FilenamePattern.Role.choices) { role in
                            Button { if let chosen { rule.assign(role, to: chosen) }; chosen = nil } label: { HStack { Circle().fill(role.colour).frame(width: 9, height: 9); Text(role.title); Spacer() }.padding(.horizontal, 8).padding(.vertical, 4).contentShape(.rect) }.buttonStyle(.plain)
                        }
                    }.padding(10).frame(width: 170)
                }
                HStack(spacing: 0) {
                    ForEach(spans, id: \.range.lowerBound) { span in
                        Group {
                            if span.role == .separator { Color.clear } else {
                                Menu { ForEach(FilenamePattern.Role.choices) { role in Button(role.title) { rule.assign(role, to: span.range) } } } label: { Text(span.role.title).font(.caption).foregroundStyle(span.role.colour) }
                                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("“\(span.text)”: \(span.role.title)")
                            }
                        }.frame(width: CGFloat(span.range.count) * Self.cell)
                    }
                }.frame(height: 18)
            }.padding(10)
        }
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
    }

    private var spans: [(range: Range<Int>, role: FilenamePattern.Role, text: String)] {
        var at = 0
        return rule.pattern.parts.map { part in defer { at += part.text.count }; return (at..<at + part.text.count, part.role, part.text) }
    }
    private func index(_ x: CGFloat, _ count: Int) -> Int { min(max(0, Int(x / Self.cell)), max(0, count - 1)) }
    private func part(at i: Int) -> Range<Int>? { spans.first { $0.range.contains(i) }?.range }
}

private struct SortKeys: View {
    @Binding var rule: NamingRule
    let files: [String]
    @State private var ordering: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sort by").font(.headline); Spacer()
                Button("Add", systemImage: "plus") { if let next = choices.first(where: { c in !rule.keys.contains { $0.field == c } }) { rule.keys.append(SortKey(field: next)) } }.controlSize(.small).disabled(rule.keys.count >= choices.count)
            }
            if rule.keys.isEmpty { Text("Files are sorted by their whole names.").font(.callout).foregroundStyle(.secondary) }
            ForEach($rule.keys) { $key in
                let i = rule.keys.firstIndex { $0.id == key.id } ?? 0
                HStack(spacing: 10) {
                    Text(i == 0 ? "First" : "Then").foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                    Picker("Part", selection: Binding(get: { key.field }, set: { key.field = $0; key.customOrder = nil })) { ForEach(choices, id: \.self) { Text(name($0)).tag($0) } }.labelsHidden().frame(width: 200)
                    Picker("Direction", selection: $key.ascending) {
                        Text(key.field == .date ? "Oldest first" : "Ascending").tag(true); Text(key.field == .date ? "Newest first" : "Descending").tag(false)
                    }.labelsHidden().frame(width: 130)
                    if case .part(let part) = key.field, rule.pattern.parts.indices.contains(part), rule.pattern.parts[part].role == .text {
                        Button(key.customOrder == nil ? "Custom Order…" : "Custom Order") { if key.customOrder == nil { key.customOrder = values(part) }; ordering = key.id }
                            .popover(isPresented: Binding(get: { ordering == key.id }, set: { if !$0 { ordering = nil } })) { CustomOrder(order: Binding(get: { key.customOrder ?? [] }, set: { key.customOrder = $0 })) { key.customOrder = nil; ordering = nil } }
                    }
                    Spacer()
                    Group {
                        Button("Move Up", systemImage: "arrow.up") { rule.keys.swapAt(i, i - 1) }.disabled(i == 0)
                        Button("Remove", systemImage: "minus") { rule.keys.removeAll { $0.id == key.id } }
                    }.labelStyle(TightLabels()).buttonStyle(.borderless)
                }
            }
        }
    }

    private struct TightLabels: LabelStyle { func makeBody(configuration: Configuration) -> some View { configuration.icon.frame(width: 18) } }
    private var choices: [SortKey.Field] {
        (rule.pattern.parts.contains { [.year, .month, .day].contains($0.role) } ? [.date] : []) + rule.pattern.parts.indices.filter { [.text, .number].contains(rule.pattern.parts[$0].role) }.map { .part($0) }
    }
    private func name(_ field: SortKey.Field) -> String {
        switch field { case .date: "Date"; case .part(let i): rule.pattern.parts.indices.contains(i) ? "\(rule.pattern.parts[i].role.title) “\(rule.pattern.parts[i].text)”" : "Text" }
    }
    private func values(_ part: Int) -> [String] {
        Set(files.compactMap { rule.pattern.read(($0 as NSString).deletingPathExtension)?.values[part] }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

private struct CustomOrder: View {
    @Binding var order: [String]
    let reset: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drag into the order you want.").font(.callout).foregroundStyle(.secondary)
            List {
                ForEach(order, id: \.self) { value in
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true); Text(value)
                    }
                    .accessibilityAction(named: "Move Up") { shift(value, -1) }.accessibilityAction(named: "Move Down") { shift(value, 1) }
                }.onMove { order.move(fromOffsets: $0, toOffset: $1) }
            }.frame(height: min(240, CGFloat(order.count) * 28 + 20)).clipShape(.rect(cornerRadius: 8))
            Button("Use Alphabetical Order", action: reset)
        }.padding(12).frame(width: 230)
    }
    private func shift(_ value: String, _ by: Int) { if let i = order.firstIndex(of: value), order.indices.contains(i + by) { order.swapAt(i, i + by) } }
}
