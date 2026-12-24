import SwiftUI

let categories = ["personal", "work", "interests", "dates", "people"]

struct TaskRow: View {
    @EnvironmentObject var model: Model
    let item: Item
    var icon: String {
        switch item.state {
        case "completed": return "checkmark.circle.fill"
        case "waiting": return "clock.fill"
        case "suggested": return "circle.dashed"
        case "dismissed": return "xmark.circle"
        default: return "circle"
        }
    }
    @ViewBuilder var details: some View {
        if item.priority == "high" {
            Label("High", systemImage: "flag.fill").foregroundStyle(Pal.warn)
        }
        if let due = item.due {
            let late = due < model.today && item.state != "completed"
            Label((late ? "Overdue · " : "") + dayTitle(due, today: model.today, short: true), systemImage: "calendar")
                .foregroundStyle(late ? Pal.warn : Pal.muted)
        }
        if let owner = item.owner, !owner.isEmpty { Label(owner, systemImage: "person") }
        Text(item.category.capitalized)
    }
    func move(_ state: String) {
        var next = item
        next.state = state
        Task { await model.save(next, replacing: item) }
    }
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if item.kind == "task" && item.state != "suggested" {
                Button {
                    move(item.state == "completed" ? "accepted" : item.state == "dismissed" ? "accepted" : "completed")
                } label: {
                    Image(systemName: icon).font(.title2)
                        .foregroundStyle(item.state == "completed" ? Pal.accent : Pal.muted)
                        .frame(width: Pal.touch, height: Pal.touch)
                }.buttonStyle(.borderless)
                    .accessibilityLabel(item.state == "completed" ? "Mark open" : "Mark complete")
            }
            VStack(alignment: .leading, spacing: 8) {
                NavigationLink {
                    ItemEditor(item: item)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.text).strikethrough(item.state == "completed").foregroundStyle(Pal.ink)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { details }
                            VStack(alignment: .leading, spacing: 4) { details }
                        }.font(.caption).foregroundStyle(Pal.muted).labelStyle(.tight)
                        if let reported = item.reportedDue {
                            Text("Reported due: " + reported + " · unconfirmed").font(.caption).italic().foregroundStyle(Pal.muted)
                        }
                    }.frame(minHeight: Pal.touch, alignment: .leading)
                }
                if item.state == "suggested" {
                    HStack(spacing: 10) {
                        Button { move("accepted") } label: { Text("Accept").frame(minWidth: 64, minHeight: 30) }
                            .buttonStyle(.bordered).tint(Pal.accent)
                        Button { move("dismissed") } label: { Text("Dismiss").frame(minWidth: 64, minHeight: Pal.touch).contentShape(Rectangle()) }
                            .buttonStyle(.borderless).tint(Pal.muted)
                    }.font(.subheadline.weight(.semibold)).buttonBorderShape(.capsule).padding(.bottom, 4)
                }
            }
        }.swipeActions(edge: .trailing) {
            if item.state != "dismissed" { Button("Dismiss", role: .destructive) { move("dismissed") } }
            if item.kind == "task" && item.state == "accepted" { Button("Waiting") { move("waiting") }.tint(Pal.violet) }
        }.swipeActions(edge: .leading) {
            if ["suggested", "dismissed"].contains(item.state) { Button("Accept") { move("accepted") }.tint(Pal.accent) }
        }
    }
}

struct Tasks: View {
    @EnvironmentObject var model: Model
    enum Filter: String, CaseIterable, Identifiable {
        case open, suggested, waiting, done, dismissed
        var id: String { rawValue }
        var state: String { self == .open ? "accepted" : self == .done ? "completed" : rawValue }
    }
    @State private var filter = Filter.open
    @State private var category = ""
    @State private var adding = false
    var all: [Item] { (model.organizer?.tasks ?? []).filter { category.isEmpty || $0.category == category } }
    var shown: [Item] { all.filter { $0.state == filter.state } }
    var body: some View {
        List {
            Pills(options: Filter.allCases.map { f in
                (f, f.rawValue.capitalized, [.done, .dismissed].contains(f) ? 0 : all.filter { $0.state == f.state }.count)
            }, selection: $filter)
            PendingEdits(kind: "task")
            if let cached = model.cached {
                Label("Offline copy · " + cached.formatted() + ". Edits to existing entries are queued for review.", systemImage: "icloud.slash")
                    .foregroundStyle(Pal.warn).row()
            }
            if let message = model.message { Text(message).foregroundStyle(Pal.warn).row() }
            if model.organizer == nil {
                if let error = model.libraryError { Text(error).foregroundStyle(Pal.warn).row() } else { ProgressView().row() }
            } else if shown.isEmpty {
                ContentUnavailableView(
                    "No \(filter.rawValue) tasks", systemImage: "checklist",
                    description: Text(filter == .suggested
                        ? "Commitments found in summaries appear here for your review."
                        : "Add a task or accept a suggestion.")).listRowBackground(Color.clear)
            } else {
                Section { ForEach(shown) { TaskRow(item: $0) } }.row()
            }
        }.screen().navigationTitle("Tasks").refreshable { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .trailing) {
                    Menu {
                        Picker("Category", selection: $category) {
                            Text("All categories").tag("")
                            ForEach(categories, id: \.self) { Text($0.capitalized).tag($0) }
                        }
                    } label: {
                        Label("Category", systemImage: "line.3.horizontal.decrease.circle" + (category.isEmpty ? "" : ".fill"))
                    }.accessibilityValue(category.isEmpty ? "All" : category.capitalized)
                }
                ToolbarItem(placement: .trailing) {
                    Button { adding = true } label: { Label("Add task", systemImage: "plus") }.disabled(model.cached != nil)
                }
            }
            .sheet(isPresented: $adding) {
                NavigationStack { ItemEditor(item: Item(kind: "task", text: "", category: category.isEmpty ? "personal" : category), isNew: true) }
            }
    }
}

/// Edits one task or memory. Sends the full object, since the server replaces every editable field.
struct ItemEditor: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var item: Item
    @State private var original: Item
    init(item: Item, isNew: Bool = false) {
        _item = State(initialValue: item)
        _original = State(initialValue: item)
        self.isNew = isNew
    }
    var isNew = false
    @StateObject private var playback = Playback()
    @State private var hasDue = false
    @State private var due = Date()
    @State private var saving = false
    @State private var error: String?
    var states: [String] {
        item.kind == "task" ? ["suggested", "accepted", "waiting", "completed", "dismissed"] : ["suggested", "accepted", "dismissed"]
    }
    static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(Pal.warn).listRowBackground(Pal.warnbg) }
            Section(heading: item.kind == "task" ? "Task" : "Memory") {
                TextField("Text", text: $item.text, axis: .vertical).lineLimit(1...8)
                Text("\(item.text.count)/1500").font(.caption).foregroundStyle(Pal.muted)
                Picker("State", selection: $item.state) {
                    ForEach(states, id: \.self) { Text($0.capitalized).tag($0) }
                }
                if item.kind == "task" {
                    Picker("Priority", selection: $item.priority) {
                        ForEach(["low", "normal", "high"], id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    Toggle("Due date", isOn: $hasDue)
                    if hasDue { DatePicker("Due", selection: $due, displayedComponents: .date) }
                    if let reported = item.sources.compactMap(\.stated_due).first(where: { !$0.isEmpty }) {
                        Text("Reported in the conversation: \(reported). This is evidence, not a deadline, until you set one.")
                            .font(.caption).foregroundStyle(Pal.muted)
                        if let parsed = Self.format.date(from: reported), !hasDue {
                            Button("Use \(reported) as the due date") {
                                due = parsed
                                hasDue = true
                            }
                        }
                    }
                    TextField("Owner", text: Binding(get: { item.owner ?? "" }, set: { item.owner = String($0.prefix(100)) }))
                }
                Picker("Category", selection: $item.category) {
                    ForEach(categories, id: \.self) { Text($0.capitalized).tag($0) }
                }
                Picker("Person", selection: Binding(get: { item.person ?? "" }, set: { item.person = $0.isEmpty ? nil : $0 })) {
                    Text("None").tag("")
                    ForEach(model.people) { Text($0.name).tag($0.id) }
                }
            }
            if !item.sources.isEmpty {
                Section(heading: "Evidence") {
                    ForEach(item.sources.indices, id: \.self) { i in
                        let source = item.sources[i]
                        VStack(alignment: .leading, spacing: 6) {
                            if let ref = source.ref { Text("Cited line " + ref).font(.caption).foregroundStyle(Pal.muted) }
                            HStack {
                                if let recording = source.recording, let start = source.start {
                                    Button("Play at " + clock(start), systemImage: "play.circle") {
                                        Task { await playback.play(model.server, recording, start) }
                                    }.buttonStyle(.borderless)
                                }
                                Spacer()
                                // An inactive citation's conversation has changed. Its audio still opens.
                                if source.live, let id = source.conversation {
                                    NavigationLink("Conversation") { Detail(id: id, marker: source.marker) }
                                        .fixedSize()
                                } else if source.conversation != nil {
                                    Text("Conversation changed").font(.caption).foregroundStyle(Pal.muted)
                                }
                            }
                        }
                    }
                }
            }
        }.screen().navigationTitle(isNew ? "New " + item.kind : "Edit " + item.kind).inlineTitle().playerBar(playback)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { if isNew { Button("Cancel") { dismiss() } } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : model.cached == nil ? "Save" : "Queue edit") {
                        Task { await save() }
                    }.disabled(saving || model.writing || (isNew && model.cached != nil))
                }
            }
            .onAppear {
                if let d = item.due, let parsed = Self.format.date(from: d) {
                    due = parsed
                    hasDue = true
                }
            }
    }
    func save() async {
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 1500 else {
            error = "Enter 1 to 1500 characters."
            return
        }
        item.text = text
        item.due = hasDue && item.kind == "task" ? Self.format.string(from: due) : nil
        if item.kind == "memory" && ["waiting", "completed"].contains(item.state) { item.state = "accepted" }
        saving = true
        defer { saving = false }
        if await model.save(item, replacing: original) { dismiss() } else { error = model.message ?? "Could not save. Check your connection." }
    }
}

struct PendingEdits: View {
    @EnvironmentObject var model: Model
    let kind: String
    var body: some View {
        let entries = model.edits.filter { $0.original.kind == kind }
        if let note = model.editWarning { Text(note).foregroundStyle(Pal.warn).row() }
        if !entries.isEmpty {
            Section {
                ForEach(entries) { edit in
                    NavigationLink { ReviewEdit(edit: edit) } label: {
                        VStack(alignment: .leading) {
                            Text(edit.desired.text)
                            Text(edit.desired.state.capitalized + " · Awaiting review").font(.caption).foregroundStyle(Pal.warn)
                        }
                    }
                }
            } header: { Heading("Pending edits on this phone") }
            footer: { Text("Changes are compared on reconnect. Review before sending to the server.") }.row()
        }
    }
}

private struct ReviewEdit: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) var dismiss
    let edit: PendingEdit
    @State private var confirmedVersion: Item?
    @State private var discarding = false
    var body: some View {
        let current = model.organizer?.items.first { $0.id == edit.id }
        let offline = model.cached != nil || model.online == false
        List {
            version("Your pending edit", edit.desired)
            if let current {
                version(offline ? "Last known version" : "Server version", current)
                if edit.status(current) == .conflicting {
                    Text("This entry changed elsewhere. Applying your version replaces all editable fields, including changes made on the web.")
                        .foregroundStyle(Pal.warn)
                    version("Before your edit", edit.original)
                }
                Button("Apply my version") { confirmedVersion = current }
                    .disabled(offline || model.writing || !model.edits.contains(edit))
            } else {
                Text("Entry unavailable. Your edit stays on this phone.").foregroundStyle(Pal.warn)
            }
            if let message = model.message { Text(message).foregroundStyle(Pal.warn) }
            Button("Discard pending edit", role: .destructive) { discarding = true }.disabled(model.writing)
        }.screen().navigationTitle("Review edit")
            .refreshable { await model.refresh() }
            .onChange(of: model.edits) { _, edits in if !edits.contains(edit) { dismiss() } }
            .confirmationDialog("Replace the displayed server version?", isPresented: Binding(
                get: { confirmedVersion != nil }, set: { if !$0 { confirmedVersion = nil } }
            ), presenting: confirmedVersion) { base in
                Button("Apply my version") {
                    Task { await model.save(edit.desired, replacing: base, reviewed: edit) }
                }
            }
            .confirmationDialog("Discard this local edit?", isPresented: $discarding) {
                Button("Discard", role: .destructive) { model.discard(edit) }
            }
    }

    private func version(_ title: String, _ item: Item) -> some View {
        Section(heading: title) {
            Text(item.text).textSelection(.enabled)
            LabeledContent("State", value: item.state.capitalized)
            LabeledContent("Category", value: item.category.capitalized)
            LabeledContent("Priority", value: item.priority.capitalized)
            LabeledContent("Due", value: item.due ?? "None")
            LabeledContent("Owner", value: item.owner ?? "None")
            if let id = item.person {
                LabeledContent("Person", value: model.people.first { $0.id == id }?.name ?? "Unavailable")
            }
        }.row()
    }
}
