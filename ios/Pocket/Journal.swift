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
            Section {
                DisclosureGroup("Filters" + (unfiltered ? "" : " · active"), isExpanded: $showFilters) {
                    Toggle("Bookmarked only", isOn: $marked)
                    Picker("Participant", selection: $participant) {
                        Text("Everyone").tag("")
                        ForEach(model.people) { Text($0.name).tag($0.name) }
                    }
                    Toggle("Single day", isOn: $dated)
                    if dated { DatePicker("Date", selection: $date, displayedComponents: .date) }
                }
            }.row()
            if !library.recent.isEmpty {
                NavigationLink { RecentList() } label: {
                    Label("Available offline (\(library.recent.count))", systemImage: "arrow.down.circle")
                }.row()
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
                    Text(dayTitle(day.date, today: model.today)).font(.headline).foregroundStyle(Pal.ink).textCase(nil)
                }.row()
            }
            if canLoadOlder {
                Button(loading ? "Loading…" : "Earlier days") { Task { await loadMore() } }.disabled(loading).row()
            }
        }.screen().navigationTitle(title)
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
