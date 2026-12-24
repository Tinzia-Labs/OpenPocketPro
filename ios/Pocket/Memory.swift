import SwiftUI

struct Memory: View {
    @EnvironmentObject var model: Model
    enum Pane: String, CaseIterable, Identifiable {
        case review = "Review", saved = "Saved", people = "People"
        var id: String { rawValue }
    }
    @State private var pane = Pane.review
    @State private var category = ""
    @State private var adding = false
    @State private var creating = false
    @State private var name = ""
    @State private var error: String?
    var memories: [Item] { model.organizer?.memories ?? [] }
    var body: some View {
        List {
            Section {
                Picker("Memory", selection: $pane) { ForEach(Pane.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            }.row()
            PendingEdits(kind: "memory")
            if let cached = model.cached {
                Label("Offline copy · " + cached.formatted() + ". Edits to existing entries are queued for review.", systemImage: "icloud.slash")
                    .foregroundStyle(Pal.warn).row()
            }
            if let error { Text(error).foregroundStyle(Pal.warn).row() }
            if model.organizer == nil && model.libraryError == nil { ProgressView().row() }
            switch pane {
            case .review: review
            case .saved: saved
            case .people: people
            }
        }.screen().navigationTitle("Memory").refreshable { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .trailing) {
                    if pane == .saved {
                        Button { adding = true } label: { Label("Add memory", systemImage: "plus") }.disabled(model.cached != nil)
                    } else if pane == .people {
                        Button { name = ""; creating = true } label: { Label("Add person", systemImage: "person.badge.plus") }
                            .disabled(model.cached != nil)
                    }
                }
            }
            .sheet(isPresented: $adding) {
                NavigationStack { ItemEditor(item: Item(kind: "memory", text: "", category: category.isEmpty ? "personal" : category), isNew: true) }
            }
            .alert("New person", isPresented: $creating) {
                TextField("Name", text: $name)
                Button("Add") { Task { await create() } }
                Button("Cancel", role: .cancel) {}
            }
    }
    @ViewBuilder var review: some View {
        let reviews = model.organizer?.reviews.count ?? 0
        let suggested = memories.filter { $0.state == "suggested" }
        Section {
            if suggested.isEmpty { Text("Nothing to review.").foregroundStyle(Pal.muted) }
            ForEach(suggested) { TaskRow(item: $0) }
        } header: { Heading("Suggested memories") }.row()
        Section {
            NavigationLink {
                VoiceList(scope: .suggestions)
            } label: {
                RowLabel(reviews == 0 ? "No voice matches waiting" : reviews == 1 ? "1 possible match to confirm"
                    : "\(reviews) possible matches to confirm", "waveform.badge.magnifyingglass")
            }
            NavigationLink {
                VoiceList(scope: .unidentified)
            } label: { RowLabel("Unidentified speakers", "person.crop.circle.badge.questionmark") }
        } header: { Heading("Voice matches") } footer: {
            Text("A suggestion is a prompt to listen and confirm. Names are never guessed from what people say.")
        }.row()
    }
    @ViewBuilder var saved: some View {
        let accepted = memories.filter { $0.state == "accepted" && (category.isEmpty || $0.category == category) }
        Section {
            Picker("Category", selection: $category) {
                Text("All").tag("")
                ForEach(categories, id: \.self) { Text($0.capitalized).tag($0) }
            }.pickerStyle(.menu)
        }.row()
        Section(heading: "Saved memories") {
            if accepted.isEmpty {
                Text("Accepted memories appear here and become searchable.").foregroundStyle(Pal.muted)
            }
            ForEach(accepted) { TaskRow(item: $0) }
        }.row()
    }
    @ViewBuilder var people: some View {
        Section(heading: "Recognized") {
            if model.people.isEmpty {
                Text(model.cached != nil ? "Reconnect to review people." : "Assign a speaker to see people here.").foregroundStyle(Pal.muted)
            }
            ForEach(model.people) { person in
                NavigationLink {
                    PersonDetail(id: person.id)
                } label: {
                    HStack(spacing: 12) {
                        Text(person.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased())
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Pal.accent)
                            .frame(width: 40, height: 40).background(Pal.tint, in: Circle()).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(person.name).foregroundStyle(Pal.ink)
                            if let label = model.organizer?.relationships[person.id], !label.isEmpty {
                                Text(label).font(.caption).foregroundStyle(Pal.muted)
                            }
                        }
                    }.frame(minHeight: Pal.touch, alignment: .leading)
                }
            }
        }.row()
    }
    func create() async {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 80 else { error = "Use a name of 1 to 80 characters."; return }
        do {
            _ = try await model.server.get(Saved.self, "/api/people", post: ["name": value])
            error = nil
            await model.refresh()
        } catch { self.error = model.explain(error) }
    }
}

struct PersonDetail: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) private var dismiss
    let id: String
    @StateObject private var playback = Playback()
    @State private var rename = false
    @State private var relation = false
    @State private var text = ""
    @State private var merging: Person?
    @State private var deleting = false
    @State private var error: String?
    var person: Person? { model.people.first { $0.id == id } }
    var linked: [Item] { (model.organizer?.memories ?? []).filter { $0.person == id && $0.state == "accepted" } }
    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(Pal.warn).row() }
            if let person {
                Section {
                    Text(person.name).font(.title2.bold())
                    if let label = model.organizer?.relationships[id], !label.isEmpty {
                        Text(label).foregroundStyle(Pal.muted)
                    }
                    NavigationLink("Conversation history") { Journal(participant: person.name, title: person.name) }
                    NavigationLink("Find mentions") { Find(participant: person.id) }
                }.row()
                Section(heading: "Voice samples") {
                    let samples = (person.samples ?? []).filter { $0.start != nil && $0.end != nil }
                    if samples.isEmpty { Text("No isolated samples yet.").foregroundStyle(Pal.muted) }
                    ForEach(samples) { sample in
                        if let start = sample.start, let end = sample.end {
                            Button("Play " + (sample.recording_name ?? "sample") + " · " + clock(start), systemImage: "play.circle") {
                                Task { await playback.play(model.server, sample.recording_id, start, min(start + 12, end)) }
                            }
                        }
                    }
                }.row()
                if !linked.isEmpty {
                    Section(heading: "Saved memories") { ForEach(linked) { TaskRow(item: $0) } }.row()
                }
                Section(heading: "Manage") {
                    Button("Rename") { text = person.name; rename = true }
                    Button("Set relationship") { text = model.organizer?.relationships[id] ?? ""; relation = true }
                    Menu("Merge into…") {
                        ForEach(model.people.filter { $0.id != id }) { other in
                            Button(other.name) { merging = other }
                        }
                    }
                    Button("Delete person", role: .destructive) { deleting = true }
                }.row().disabled(model.cached != nil)
            } else { Text("This person is no longer in the library.").foregroundStyle(Pal.muted).row() }
        }.screen().navigationTitle(person?.name ?? "Person").inlineTitle().playerBar(playback)
            .alert("Rename", isPresented: $rename) {
                TextField("Name", text: $text)
                Button("Save") { Task { await post("/rename", ["name": text.trimmingCharacters(in: .whitespacesAndNewlines)]) } }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Relationship", isPresented: $relation) {
                TextField("For example, Friend", text: $text)
                Button("Save") { Task { await post("/relationship", ["label": text]) } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Merge \(person?.name ?? "this person") into \(merging?.name ?? "")? Voice samples and links move to the target. This cannot be undone.",
                isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } }), titleVisibility: .visible
            ) {
                Button("Merge", role: .destructive) {
                    if let target = merging { Task { await post("/merge", ["target_person_id": target.id], leave: true) } }
                }
            }
            .confirmationDialog(
                "Delete \(person?.name ?? "this person")? Their voice assignments are cleared. Conversations and audio are kept.",
                isPresented: $deleting, titleVisibility: .visible
            ) { Button("Delete person", role: .destructive) { Task { await post("/delete", [:], leave: true) } } }
    }
    func post(_ action: String, _ body: [String: Any], leave: Bool = false) async {
        do {
            _ = try await model.server.get(EmptyReply.self, "/api/people/" + id + action, post: body)
            error = nil
            model.revision += 1
            await model.refresh()
            if leave { dismiss() }
        } catch { self.error = model.explain(error) }
    }
}
