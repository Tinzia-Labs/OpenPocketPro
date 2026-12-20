import SwiftUI

/// Private library search. Query text goes in the POST body, never the URL.
struct Find: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) private var dismiss
    var root = false
    /// Person ID, as search expects. The Journal filter uses the name instead.
    @State var participant = ""
    @State private var text = ""
    @State private var ranged = false
    @State private var after = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @State private var before = Date()
    @State private var hits = [Matches.Hit]()
    @State private var offset = 0
    @State private var more = false
    @State private var loading = false
    @State private var error: String?
    @State private var requestID = UUID()
    @StateObject private var playback = Playback()
    init(root: Bool = false, participant: String = "") {
        self.root = root
        _participant = State(initialValue: participant)
    }
    var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var offline: Bool { model.cached != nil || model.online == false }
    var filterKey: [String] {
        [query, participant, ranged ? ItemEditor.format.string(from: after) : "",
            ranged ? ItemEditor.format.string(from: before) : "", String(model.revision), String(offline)]
    }
    var body: some View {
        List {
            Section {
                Toggle("Date range", isOn: $ranged)
                if ranged {
                    DatePicker("From", selection: $after, in: ...before, displayedComponents: .date)
                    DatePicker("To", selection: $before, in: after..., displayedComponents: .date)
                }
                Picker("Participant", selection: $participant) {
                    Text("Everyone").tag("")
                    ForEach(model.people) { Text($0.name).tag($0.id) }
                }
            }.row()
            if offline {
                Label("Search needs a connection. Offline copies are in Journal.", systemImage: "icloud.slash")
                    .foregroundStyle(Pal.warn).row()
            }
            if let error { Text(error).foregroundStyle(Pal.warn).row() }
            if query.isEmpty {
                Text("Search titles, transcripts, summaries, people, tasks and memories. Use quotes for an exact phrase.")
                    .foregroundStyle(Pal.muted).row()
            } else if loading && hits.isEmpty {
                ProgressView().row()
            } else if hits.isEmpty && error == nil && !offline {
                ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
            }
            ForEach(hits.indices, id: \.self) { i in result(hits[i]) }
            if more { Button("Load more") { Task { await search(append: true) } }.disabled(loading).row() }
        }.screen().navigationTitle("Search").inlineTitle()
            .searchable(text: $text, prompt: "Search your library")
            .playerBar(playback)
            .toolbar {
                if root {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
            .task(id: filterKey) {
                requestID = UUID()
                hits = []
                more = false
                error = nil
                loading = !query.isEmpty && !offline
                guard loading else { return }
                do {
                    try await Task.sleep(for: .milliseconds(300))
                    await search(append: false)
                } catch {}
            }
    }
    func label(_ kind: String) -> String {
        ["segment": "Transcript", "conversation": "Conversation", "summary": "Summary", "recording": "Recording",
            "digest": "Daily briefing", "person": "Person", "task": "Task", "memory": "Memory"][kind] ?? kind.capitalized
    }
    @ViewBuilder func result(_ hit: Matches.Hit) -> some View {
        let content = VStack(alignment: .leading, spacing: 5) {
            Text((hit.kind == "person" ? "" : hit.day + " · ") + label(hit.kind)).font(.caption).foregroundStyle(Pal.muted)
            Text(hit.title).font(.headline).foregroundStyle(Pal.ink)
            if !hit.snippet.isEmpty { Text(hit.snippet.highlighted).font(.subheadline).foregroundStyle(Pal.ink).lineLimit(4) }
        }.frame(minHeight: Pal.touch, alignment: .leading)
        HStack {
            switch hit.kind {
            case "segment", "conversation", "summary":
                NavigationLink { Detail(id: hit.target, marker: hit.kind == "segment" ? hit.marker : nil) } label: { content }
            case "digest":
                NavigationLink { Journal(day: hit.target, title: hit.target) } label: { content }
            case "person":
                NavigationLink { PersonDetail(id: hit.target) } label: { content }
            case "task", "memory":
                if let item = model.organizer?.items.first(where: { $0.id == hit.target }) {
                    NavigationLink { ItemEditor(item: item) } label: { content }
                } else { content }
            default: content
            }
            // A hit with a recording and start plays the original there.
            if let marker = hit.marker {
                Button {
                    Task { await playback.play(model.server, marker.recording, marker.start) }
                } label: { Image(systemName: "play.circle.fill").font(.title2).frame(width: Pal.touch, height: Pal.touch) }
                    .buttonStyle(.borderless).accessibilityLabel("Play original at " + clock(marker.start))
            }
        }.row()
    }
    func search(append: Bool) async {
        let ticket = UUID()
        requestID = ticket
        loading = true
        error = nil
        defer { if ticket == requestID { loading = false } }
        if !append {
            offset = 0
            hits = []
            more = false
        }
        var body: [String: Any] = ["q": query, "offset": offset]
        if !participant.isEmpty { body["participant"] = participant }
        if ranged {
            body["after"] = ItemEditor.format.string(from: after)
            body["before"] = ItemEditor.format.string(from: before)
        }
        do {
            let matches = try await model.server.get(Matches.self, "/api/search", post: body)
            try Task.checkCancellation()
            guard requestID == ticket else { return }
            offset += matches.results.count
            hits += matches.results
            more = matches.more
        } catch is CancellationError {
            return
        } catch { if ticket == requestID { self.error = model.explain(error) } }
    }
}
