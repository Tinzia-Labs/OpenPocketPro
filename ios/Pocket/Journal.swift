import SwiftUI

struct Journal: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var library: LibraryStore
    /// Confirmed display name. The timeline filters by name, unlike search, which takes a person ID.
    @State var participant: String
    @State var date: Date
    @State var dated: Bool
    var title: String
    init(participant: String = "", day: String? = nil, title: String = "Journal") {
        _participant = State(initialValue: participant)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        _date = State(initialValue: day.flatMap(f.date(from:)) ?? Date())
        _dated = State(initialValue: day != nil)
        self.title = title
    }
    @State private var marked = false
    @State private var older = [Day]()
    @State private var filtered = [Day]()
    @State private var requestID = UUID()
    @State private var olderMore: Bool?
    @State private var filteredMore = false
    @State private var loading = false
    @State private var error: String?
    @State private var showFilters = false
    var dateKey: String {
        guard dated else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
    var unfiltered: Bool { participant.isEmpty && dateKey.isEmpty && !marked }
    var days: [Day] {
        guard unfiltered else { return filtered }
        let recent = model.page?.days ?? []
        return recent + older.filter { d in !recent.contains { $0.date == d.date } }
    }
    var canLoadOlder: Bool {
        unfiltered ? (olderMore ?? model.page?.more ?? false) && model.cached == nil : filteredMore
    }
    var body: some View {
        List {
            if showFilters || !unfiltered {
                Section {
                    Toggle("Bookmarked only", isOn: $marked)
                    Picker("Participant", selection: $participant) {
                        Text("Everyone").tag("")
                        ForEach(model.people) { Text($0.name).tag($0.name) }
                    }
                    Toggle("Single day", isOn: $dated)
                    if dated { DatePicker("Date", selection: $date, displayedComponents: .date) }
                    if !unfiltered {
                        Button("Clear filters") {
                            marked = false
                            participant = ""
                            dated = false
                            showFilters = false
                        }
                    }
                } header: { Heading("Filters") }.row()
            }
            if let cached = model.cached {
                Label("Offline copy · " + cached.formatted(), systemImage: "icloud.slash").foregroundStyle(Pal.warn).row()
            }
            if let error = error ?? model.libraryError { Text(error).foregroundStyle(Pal.warn).row() }
            if loading && days.isEmpty { ProgressView().row() }
            if !loading && days.isEmpty && model.page != nil {
                ContentUnavailableView("No conversations", systemImage: "book.closed",
                    description: Text(unfiltered ? "Sync Pocket or wait for processing." : "Nothing matches these filters."))
                    .listRowBackground(Color.clear)
            }
            ForEach(days) { day in
                Section {
                    if let overview = day.overview {
                        Text(overview).font(.subheadline).foregroundStyle(Pal.muted).textSelection(.enabled)
                    }
                    if day.pending > 0 {
                        Text("\(day.pending) still processing").font(.caption).foregroundStyle(Pal.warn)
                    }
                    ForEach(day.items) { Row(entry: $0) }
                } header: {
                    Heading(dayTitle(day.date, today: model.today))
                }.row()
            }
            if canLoadOlder {
                Button(loading ? "Loading…" : "Earlier days") { Task { await loadMore() } }.disabled(loading).row()
            }
            Section {
                if !library.recent.isEmpty {
                    NavigationLink { RecentList() } label: {
                        RowLabel("Available offline (\(library.recent.count))", "arrow.down.circle")
                    }
                }
                if model.page?.trash_revision != nil {
                    NavigationLink { RecentlyDeleted() } label: { RowLabel("Recently Deleted", "trash") }
                        .disabled(model.online == false)
                }
            }.row()
        }.screen().navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .trailing) {
                    Button { withAnimation { showFilters.toggle() } } label: {
                        Label("Filters", systemImage: "line.3.horizontal.decrease.circle" + (unfiltered ? "" : ".fill"))
                    }.accessibilityValue(unfiltered ? "Off" : "Active")
                }
            }
            .task(id: [participant, dateKey, String(marked), String(model.revision)]) {
                older = []
                olderMore = nil
                requestID = UUID()
                loading = false
                error = nil
                filtered = []
                filteredMore = false
                guard !unfiltered else { return }
                await fetch(offset: 0, replace: true)
            }
            .refreshable {
                older = []
                olderMore = nil
                if unfiltered { await model.refresh() } else { await fetch(offset: 0, replace: true) }
            }
    }
    func loadMore() async {
        await fetch(offset: unfiltered ? days.count : filtered.count, replace: false)
    }
    func fetch(offset: Int, replace: Bool) async {
        let ticket = UUID()
        requestID = ticket
        loading = true
        error = nil
        defer { if ticket == requestID { loading = false } }
        var query = ["offset": String(offset)]
        if !participant.isEmpty { query["participant"] = participant }
        if !dateKey.isEmpty { query["date"] = dateKey }
        if marked { query["marked"] = "true" }
        do {
            let page = try await model.server.get(Page.self, "/api/timeline", query: query)
            try Task.checkCancellation()
            guard ticket == requestID else { return }
            if unfiltered {
                older += page.days
                olderMore = page.more
            } else {
                filtered = replace ? page.days : filtered + page.days
                filteredMore = page.more
            }
        } catch is CancellationError {
            return
        } catch {
            guard ticket == requestID, !Task.isCancelled else { return }
            self.error = model.explain(error)
            if replace { filtered = [] }
        }
    }
}

private struct RemovedSource: Identifiable, Decodable {
    let id, name, mode: String
    let deleted: Double
}

struct DeleteSource: View {
    @EnvironmentObject private var model: Model
    let id: String
    let name: String
    var hasText = true
    @State private var choice: String?
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        Menu {
            if hasText {
                Button("Delete transcript only", role: .destructive) { choice = "transcript" }
            }
            Button("Delete recording and transcript", role: .destructive) { choice = "recording" }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(working ? "Removing…" : "Delete…")
                    Text(name).font(.caption).foregroundStyle(Pal.muted)
                }
            } icon: { Image(systemName: "trash") }.foregroundStyle(Pal.warn)
        }
        .disabled(working || model.online == false)
        .alert("Delete from " + name + "?", isPresented: Binding(
            get: { choice != nil }, set: { if !$0 { choice = nil } }
        ), presenting: choice) { mode in
            Button(mode == "recording" ? "Delete recording and transcript" : "Delete transcript only", role: .destructive) {
                working = true
                Task {
                    defer { working = false }
                    do { try await model.changeSource(id, mode: mode) }
                    catch { problem = model.explain(error) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { mode in
            Text((mode == "recording" ? "Audio moves to Recently Deleted. " : "Audio stays playable. ")
                 + "Text and summaries are removed across all conversations using this file. Pocket originals stay on the recorder. Restore from Journal → Recently Deleted.")
        }
        if let problem { Text(problem).foregroundStyle(Pal.warn) }
    }
}

private struct RecentlyDeleted: View {
    @EnvironmentObject private var model: Model
    @StateObject private var playback = Playback()
    @State private var removed: [RemovedSource]?
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(Pal.warn) }
            if let removed {
                if removed.isEmpty { Text("Nothing deleted.") }
                ForEach(removed) { source in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(source.name).font(.headline)
                        Text(source.mode == "transcript" ? "Transcript only" : "Recording and transcript")
                        Text(Date(timeIntervalSince1970: source.deleted).formatted()).font(.caption)
                        if source.mode == "transcript" {
                            Button("Play original") { Task { await playback.play(model.server, source.id, 0) } }
                        }
                        Button("Restore") {
                            working = true
                            playback.stop()
                            Task {
                                defer { working = false }
                                do { try await model.changeSource(source.id, mode: "restore") }
                                catch { problem = model.explain(error) }
                            }
                        }
                    }.buttonStyle(.borderless).disabled(working).row()
                }
            } else if problem == nil { ProgressView() }
        }
        .screen().navigationTitle("Recently Deleted").playerBar(playback)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        problem = nil
        do { removed = try await model.server.get([RemovedSource].self, "/api/trash") }
        catch { problem = model.explain(error) }
    }
}
