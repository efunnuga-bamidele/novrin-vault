import NovrinUI
import SwiftUI
import UniformTypeIdentifiers
import VaultCore

struct ItemsPage: View {
    @Bindable var model: VaultModel
    let files: Files
    var body: some View {
        HStack(spacing: 14) {
            ItemList(model: model, files: files).frame(width: 320)
            Group {
                if let i = model.item(model.chosen), (i.deleted != nil) == (model.section == .deleted) {
                    if let f = i.files.first(where: { $0.id == model.viewing }) { FileView(model: model, item: i, file: f).id(f.id) } else if model.editing?.id == i.id { EditView(model: model, item: i, files: files).id(i.id) } else { ItemView(model: model, item: i, files: files).id(i.id) }
                } else { Empty(model: model, files: files) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 20).padding(.bottom, 20)
        .dropDestination(for: URL.self) { urls, _ in
            guard model.section != .deleted, model.question == nil else { return false }
            let into = model.editing?.id
            Task { await model.put(urls.filter(\.isFileURL), into: into) }
            return true
        }
    }
}
private struct Empty: View {
    let model: VaultModel, files: Files
    var body: some View {
        VStack(spacing: 14) {
            EmblemView(model.section.emblem).frame(width: 120, height: 120)
            if model.contents.items.isEmpty {
                Text("Drop PDFs and pictures here").font(.system(size: 22, weight: .light))
                Text("Or press New and fill in a form.").foregroundStyle(Tone.secondary)
                Button("Choose Files…") { files.pick(into: nil) }.buttonStyle(.chip)
            } else { Text(model.section == .deleted ? "Deleted things stay here until you delete them for ever." : "Choose something on the left").font(.system(size: 17, weight: .light)).foregroundStyle(Tone.secondary) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
private struct ItemList: View {
    @Bindable var model: VaultModel
    let files: Files
    @Environment(\.skin) private var skin
    var body: some View {
        let all = model.shown
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Tone.secondary).accessibilityHidden(true)
                    Line("Search", model.query, example: "Search everything", isFirst: model.wantsSearch > 0) { model.query = $0 }.id(model.wantsSearch)
                    if !model.query.isEmpty { Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel("Clear the search") }
                }
                .padding(.horizontal, 10).frame(height: 32).background(.black.opacity(0.22), in: .rect(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Tone.edge))
                if model.section != .deleted {
                    Menu {
                        ForEach(Kind.allCases, id: \.self) { k in Button { model.new(k) } label: { Label(k.title, systemImage: k.icon) } }
                        Divider()
                        Button("Choose Files…") { files.pick(into: nil) }
                    } label: { Image(systemName: "plus").font(.system(size: 14, weight: .semibold)).frame(width: 34, height: 32).contentShape(.rect) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 34, height: 32).background(.white.opacity(0.16), in: .rect(cornerRadius: 9)).accessibilityLabel("New").help("New")
                }
            }
            HStack(spacing: 8) {
                Choice("Kind", [(nil, "All kinds")] + Kind.allCases.map { (Optional($0), $0.title) }, model.kind) { model.kind = $0 }
                if !model.labels.isEmpty { Choice("Label", [(nil, "All labels")] + model.labels.map { (Optional($0), $0) }, model.label) { model.label = $0 } }
            }
            if model.arriving > 0 { Busy(text: "Putting in \(model.arriving) …") }
            if all.isEmpty { Text(model.query.isEmpty ? "Nothing here" : "Nothing found").foregroundStyle(Tone.secondary).padding(.top, 30) }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(all) { i in
                        Button { model.chosen = i.id } label: { Row(item: i, today: model.today, days: model.settings.remindDays, isOn: model.chosen == i.id) }
                            .buttonStyle(.plain).accessibilityLabel("\(i.name), \(i.kind.title)").accessibilityAddTraits(model.chosen == i.id ? .isSelected : [])
                    }
                }
            }
            if model.section == .deleted, !all.isEmpty { Button("Delete All for Ever…") { model.question = .forever(model.contents.items.filter { $0.deleted != nil }.map(\.id)) }.buttonStyle(.chip) }
        }
    }
}
private struct Row: View {
    let item: Item, today: Day, days: Int, isOn: Bool
    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: item.kind.icon).font(.system(size: 15)).frame(width: 24).foregroundStyle(.white.opacity(0.8))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Text(verbatim: ([item.kind.title] + item.labels).joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(Tone.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let e = item.expires, e.since(today) <= days { Image(systemName: "clock.badge.exclamationmark").foregroundStyle(Tone.warning).help(left(e.since(today))) }
            if item.isFavourite { Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Tone.warning) }
        }
        .padding(.horizontal, 10).frame(height: 48).background(.white.opacity(isOn ? 0.2 : 0.06), in: .rect(cornerRadius: 11)).overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(isOn ? 0.3 : 0))).contentShape(.rect)
    }
}

/// Reading: private things are covered.
private struct ItemView: View {
    let model: VaultModel, item: Item, files: Files
    @Environment(\.skin) private var skin
    var body: some View {
        SteadyScroll(side: 0) { _ in
            VStack(spacing: 12) {
                Pane {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: item.kind.icon).font(.system(size: 26)).foregroundStyle(skin.soft).frame(width: 36).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.name).font(.system(size: 21, weight: .semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                            HStack(spacing: 6) { Pill(text: item.kind.title); ForEach(item.labels.prefix(4), id: \.self) { Pill(text: $0) } }
                        }
                        Spacer(minLength: 0)
                        if item.deleted == nil { IconButton(item.isFavourite ? "Take off the favourites" : "Make a favourite", item.isFavourite ? "star.fill" : "star") { model.change(item.id) { $0.isFavourite.toggle() } } }
                    }
                    HStack(spacing: 8) {
                        if item.deleted == nil {
                            Button("Edit") { model.startEditing() }
                            Button("Delete") { model.delete(item.id) }
                        } else {
                            Button("Bring Back") { model.bringBack(item.id) }
                            Button("Delete for Ever…") { model.question = .forever([item.id]) }
                        }
                    }.modifier(PaneButton())
                }
                if let e = item.expires, e.since(model.today) <= model.settings.remindDays { Pane { Hint(text: left(e.since(model.today)).capitalizedFirst + ", on \(words(e))") } }
                let filled = item.fields.filter { !$0.value.isEmpty }
                if !filled.isEmpty || item.begins != nil || item.expires != nil {
                    Pane {
                        ForEach(filled) { f in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(verbatim: f.name).font(.system(size: 12.5)).foregroundStyle(skin.soft).frame(width: 130, alignment: .leading)
                                if f.isPrivate { Covered(name: f.name, text: f.value) } else { Text(verbatim: f.value).font(.system(size: 13.5)).frame(maxWidth: .infinity, alignment: .leading) }
                                IconButton("Copy \(f.name)", "doc.on.doc") { model.copy(f.value, f.name) }
                            }
                        }
                        ForEach([("From", item.begins), ("Until", item.expires)], id: \.0) { n, d in
                            if let d { HStack(spacing: 10) { Text(n).font(.system(size: 12.5)).foregroundStyle(skin.soft).frame(width: 130, alignment: .leading); Text(verbatim: words(d)).font(.system(size: 13.5)); Spacer() } }
                        }
                    }
                }
                if !item.codes.isEmpty { CodesPane(model: model, item: item) }
                if !item.files.isEmpty {
                    Pane(title: "Files") {
                        ForEach(item.files) { f in
                            HStack(spacing: 10) {
                                Image(systemName: f.type == .pdf ? "doc.richtext" : f.type == .picture ? "photo" : "doc").frame(width: 22).foregroundStyle(skin.soft).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 1) { Text(verbatim: f.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1).truncationMode(.middle); Text(verbatim: size(f.content.size)).font(.system(size: 11.5)).foregroundStyle(skin.soft) }
                                Spacer(minLength: 0)
                                Group {
                                    if f.type != .other { Button("View") { model.viewing = f.id }.accessibilityLabel("View \(f.name)") }
                                    Button("Export…") { model.question = .export(item: item.id, file: f.id) }.accessibilityLabel("Export \(f.name)")
                                }.modifier(PaneButton())
                            }
                        }
                    }
                }
                if !item.notes.isEmpty { Pane(title: "Notes") { Text(verbatim: item.notes).font(.system(size: 13.5)).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true) } }
            }
        }
    }
}
private struct CodesPane: View {
    let model: VaultModel, item: Item
    @State private var isOpen = false
    var body: some View {
        Pane(title: "Codes: \(item.openCodes) of \(item.codes.count) not used") {
            Button(isOpen ? "Cover All" : "Show All") { isOpen.toggle() }.modifier(PaneButton())
            ForEach(Array(item.codes.enumerated()), id: \.element.id) { n, c in
                HStack(spacing: 10) {
                    Toggle("Code \(n + 1) used", isOn: Binding { c.used != nil } set: { on in let d = model.today; model.change(item.id) { i in if let k = i.codes.firstIndex(where: { $0.id == c.id }) { i.codes[k].used = on ? d : nil } } }).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Code \(n + 1) used").disabled(item.deleted != nil)
                    if isOpen { Text(verbatim: c.text).font(.system(size: 13.5, design: .monospaced)).strikethrough(c.used != nil).frame(maxWidth: .infinity, alignment: .leading) } else { Covered(name: "Code \(n + 1)", text: c.text, isMono: true).opacity(c.used == nil ? 1 : 0.5) }
                    if let u = c.used { Note("used \(words(u))") }
                    IconButton("Copy code \(n + 1)", "doc.on.doc") { model.copy(c.text, "Code \(n + 1)") }
                }
            }
        }
    }
}
private struct EditView: View {
    let model: VaultModel, item: Item, files: Files
    @State private var newLabel = ""
    @State private var newCodes = ""
    @Environment(\.skin) private var skin
    private func change(_ body: (inout Item) -> Void) { model.change(item.id, body) }
    private func field(_ id: ID, _ body: (inout Field) -> Void) { change { i in if let n = i.fields.firstIndex(where: { $0.id == id }) { body(&i.fields[n]) } } }
    private func addLabel() { let l = newLabel; change { $0.add(label: l) }; newLabel = "" }
    private func addCodes() { let c = Code.read(newCodes); change { $0.codes += c }; newCodes = "" }
    private func finish() { if !Code.read(newCodes).isEmpty { addCodes() }; if !newLabel.isEmpty { addLabel() }; model.stopEditing() }
    var body: some View {
        SteadyScroll(side: 0) { _ in
            VStack(spacing: 12) {
                Pane {
                    HStack(spacing: 8) {
                        Button("Done", action: finish).buttonStyle(MainButton())
                        Button("Take Changes Back") { model.takeBack() }.modifier(PaneButton())
                        Spacer()
                        Choice("Kind", Kind.allCases.map { ($0, $0.title) }, item.kind) { k in change { i in
                            // The fields of the other form, and those that hold something
                            i.kind = k
                            let have = i.fields.filter { !$0.value.isEmpty }
                            i.fields = have + k.form.filter { f in !have.contains { $0.name == f.0 } }.map { Field($0.0, isPrivate: $0.1) }
                        } }.frame(width: 160)
                    }
                    Labelled("Title") { Line("Title", item.title, example: "Untitled \(item.kind.title)", isFirst: true) { t in change { $0.title = t } }.modifier(FieldBox()) }
                }
                Pane(title: "Details") {
                    ForEach(item.fields) { f in
                        HStack(spacing: 8) {
                            Line("Name of the field", f.name) { t in field(f.id) { $0.name = t } }.modifier(FieldBox()).frame(width: 150)
                            Line(f.name, f.value) { t in field(f.id) { $0.value = t } }.modifier(FieldBox())
                            IconButton(f.isPrivate ? "\(f.name) is covered" : "\(f.name) is not covered", f.isPrivate ? "eye.slash" : "eye") { field(f.id) { $0.isPrivate.toggle() } }
                            IconButton("Remove \(f.name)", "minus.circle") { change { $0.fields.removeAll { $0.id == f.id } } }
                        }
                    }
                    Button("Add a Field") { change { $0.fields.append(Field("Field")) } }.modifier(PaneButton())
                    DayRow(title: "From", day: item.begins, today: model.today) { d in change { $0.begins = d } }
                    DayRow(title: "Until", day: item.expires, today: model.today) { d in change { $0.expires = d } }
                }
                if item.kind == .codes || !item.codes.isEmpty {
                    Pane(title: "Recovery codes") {
                        ForEach(Array(item.codes.enumerated()), id: \.element.id) { n, c in
                            HStack(spacing: 8) {
                                Line("Code \(n + 1)", c.text, isMono: true) { t in change { i in if let k = i.codes.firstIndex(where: { $0.id == c.id }) { i.codes[k].text = t } } }.modifier(FieldBox())
                                IconButton("Remove code \(n + 1)", "minus.circle") { change { $0.codes.removeAll { $0.id == c.id } } }
                            }
                        }
                        Note("Paste or type new codes, one in each line.")
                        Area("New codes", newCodes) { newCodes = $0 }.frame(height: 84).modifier(FieldBox())
                        Button("Add Codes", action: addCodes).modifier(PaneButton()).disabled(Code.read(newCodes).isEmpty)
                    }
                }
                Pane(title: "Files") {
                    ForEach(item.files) { f in HStack { Text(verbatim: f.name).font(.system(size: 13.5)).lineLimit(1).truncationMode(.middle); Spacer(); IconButton("Remove \(f.name)", "minus.circle") { model.question = nil; model.removeFile(f.id, from: item.id); model.say("“\(f.name)” is no longer in the vault") } } }
                    Button("Put Files In…") { files.pick(into: item.id) }.modifier(PaneButton())
                    if let e = model.editing, !e.files.isEmpty { Note("Removing a file here deletes it from the vault for ever. “Take Changes Back” does not bring it back.") }
                }
                Pane(title: "Labels") {
                    ForEach(item.labels, id: \.self) { l in HStack { Pill(text: l); Spacer(); IconButton("Remove label \(l)", "minus.circle") { change { $0.labels.removeAll { $0 == l } } } } }
                    HStack(spacing: 8) { Line("New label", newLabel, enter: addLabel) { newLabel = $0 }.modifier(FieldBox()); Button("Add Label", action: addLabel).modifier(PaneButton()).disabled(newLabel.isEmpty) }
                }
                Pane(title: "Notes") { Area("Notes", item.notes) { t in change { $0.notes = t } }.frame(height: 130).modifier(FieldBox()) }
            }
        }
    }
}
private struct DayRow: View {
    let title: String, day: Day?, today: Day
    let change: (Day?) -> Void
    private static let utc = TimeZone(identifier: "UTC")!
    private static let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = utc; return c }()
    var body: some View {
        HStack(spacing: 10) {
            Toggle(title, isOn: Binding { day != nil } set: { change($0 ? today : nil) }).toggleStyle(.checkbox).frame(width: 150, alignment: .leading)
            if let day {
                DatePicker(title, selection: Binding { day.noon(in: Self.utc) } set: { change(Day($0, in: Self.utc)) }, displayedComponents: .date).labelsHidden().datePickerStyle(.field).environment(\.calendar, Self.calendar).environment(\.timeZone, Self.utc).accessibilityLabel("\(title), day").fixedSize()
            }
            Spacer()
        }.font(.system(size: 13.5)).frame(height: 26)
    }
}

/// Pages drawn from the memory. Nothing is written to the disk.
private struct FileView: View {
    let model: VaultModel, item: Item, file: Paper
    @State private var pages: Pages?
    @State private var problem: String?
    @State private var zoom = 1.0
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button("Back") { model.viewing = nil }.buttonStyle(.chip)
                Text(verbatim: file.name).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Smaller") { zoom = max(0.5, zoom / 1.25) }.buttonStyle(.chip).disabled(zoom <= 0.5)
                Button("Larger") { zoom = min(4, zoom * 1.25) }.buttonStyle(.chip).disabled(zoom >= 4)
            }
            if let p = problem { Pane { Hint(text: p) }; Spacer() } else if let p = pages {
                GeometryReader { g in
                    let width = max(80, (g.size.width - 24) * zoom)
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(spacing: 14) { ForEach(0..<p.count, id: \.self) { PageView(pages: p, number: $0, width: width) } }.frame(width: width).frame(minWidth: max(80, g.size.width - 16))
                    }
                }
            } else { Spacer(); Busy(text: "Opening…"); Spacer() }
        }
        .task {
            let form = file.type
            do { let d = try await model.read(file.content); pages = try await apart { try Pages(d, form) } } catch {
                problem = switch error as? Pages.Fault { case .hasPassword: "This PDF has a password of its own. It cannot be shown here, only exported."; case .tooLarge: "This picture is too large to be shown. It can be exported."; case .unreadable: "This file cannot be shown. It can be exported."; case nil: "This file is damaged or missing in the vault. \(error.localizedDescription)" }
            }
        }
    }
}
private struct PageView: View {
    let pages: Pages, number: Int, width: Double
    @State private var image: CGImage?
    @State private var isBad = false
    @Environment(\.displayScale) private var scale
    var body: some View {
        ZStack {
            Color.white
            if let i = image { Image(decorative: i, scale: 1).resizable() } else if isBad { Text("This page cannot be drawn.").foregroundStyle(.black) } else { ProgressView().environment(\.colorScheme, .light) }
        }
        .frame(width: width, height: width * pages.shape(number)).clipShape(.rect(cornerRadius: 3)).shadow(color: .black.opacity(0.35), radius: 9, y: 4)
        .accessibilityElement().accessibilityLabel("Page \(number + 1) of \(pages.count)")
        .task(id: width) {
            // Not for every step of a moving window edge
            try? await Task.sleep(for: .milliseconds(image == nil ? 0 : 150))
            guard !Task.isCancelled else { return }
            let (p, n, w) = (pages, number, Int(width * scale))
            let i = try? await apart { p.image(n, width: w) }
            guard !Task.isCancelled else { return }
            if let i = i ?? nil { image = i } else { isBad = image == nil }
        }
    }
}
extension String { var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() } }
