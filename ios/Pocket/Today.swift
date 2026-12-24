import SwiftUI

struct Today: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var model: Model
    @EnvironmentObject var queue: Uploads
    var day: Day? { model.page?.days.first { $0.date == model.today } }
    /// High priority or due within a week. Reported deadlines never count until the owner sets one.
    var priorities: [Item] {
        let limit = model.day(offset: 7)
        return (model.organizer?.tasks ?? []).filter {
            ["accepted", "waiting"].contains($0.state) && ($0.priority == "high" || ($0.due.map { $0 <= limit } ?? false))
        }.sorted { ($0.priority == "high" ? 0 : 1, $0.due ?? "9") < ($1.priority == "high" ? 0 : 1, $1.due ?? "9") }
    }
    var suggestedTasks: Int { model.organizer?.tasks.filter { $0.state == "suggested" }.count ?? 0 }
    var suggestedMemories: Int { model.organizer?.memories.filter { $0.state == "suggested" }.count ?? 0 }
    var voiceReviews: Int { model.organizer?.reviews.count ?? 0 }
    /// Sync sits below your day unless something needs a look.
    var syncNeedsAttention: Bool {
        queue.warning != nil || model.verificationWarning != nil || !queue.ledger.awaitingVerification.isEmpty
            || (model.failedRecordings ?? 0) > 0
    }
    @State private var reviewing = false
    var body: some View {
        List {
            if let warning = library.warning { Text(warning).foregroundStyle(Pal.warn).row() }
            if let cached = model.cached {
                Label("Offline copy · " + cached.formatted(), systemImage: "icloud.slash").foregroundStyle(Pal.warn).row()
            }
            if let message = model.libraryError { Text(message).foregroundStyle(Pal.warn).row() }
            if let message = model.message { Text(message).foregroundStyle(Pal.warn).row() }
            if let page = model.page {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.greeting).font(.largeTitle.bold()).foregroundStyle(Pal.ink)
                        Text(dateLine).foregroundStyle(Pal.muted)
                    }
                }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 12, trailing: 12))
                Section { briefing(page) }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if syncNeedsAttention { Section { sync(page) } header: { Heading("Sync needs a look") }.row() }
                if !priorities.isEmpty {
                    Section { ForEach(priorities.prefix(5)) { TaskRow(item: $0) } } header: { Heading("Priorities") }.row()
                }
                if suggestedTasks + suggestedMemories + voiceReviews > 0 {
                    // Suggestions are prompts to review. They are not facts until confirmed.
                    Section {
                        if suggestedTasks > 0 { review("Suggested tasks", suggestedTasks, "checklist", .tasks) }
                        if suggestedMemories > 0 { review("Suggested memories", suggestedMemories, "brain.head.profile", .memory) }
                        if voiceReviews > 0 { review("Voice matches", voiceReviews, "waveform.badge.magnifyingglass", .memory) }
                    } header: { Heading("Waiting for your review") }.row()
                }
                if let day {
                    let rows = FollowUp.rows(for: day, organizer: model.organizer)
                    if !rows.isEmpty {
                        Section {
                            ForEach(rows.indices, id: \.self) { i in FollowUpRow(action: rows[i]) }
                        } header: { Heading("From today’s conversations") }.row()
                    }
                }
                Section {
                    if let day { ForEach(day.items) { Row(entry: $0) } } else {
                        Text("No conversations yet today.").foregroundStyle(Pal.muted).row()
                    }
                    if !library.recent.isEmpty {
                        NavigationLink {
                            RecentList()
                        } label: {
                            RowLabel("Available offline (\(library.recent.count))", "arrow.down.circle")
                        }.row()
                    }
                } header: { Heading("Conversations") }
                if !syncNeedsAttention { Section { sync(page) } header: { Heading("Sync") }.row() }
            } else if model.libraryError == nil {
                ProgressView().row()
            }
        }.screen().contentMargins(.top, 8, for: .scrollContent).navigationTitle("Today").inlineTitle().refreshable { await model.refresh() }
            .navigationDestination(isPresented: $reviewing) { AnalysisReview(source: model.today, briefing: true) }
    }
    var dateLine: String {
        let f = DateFormatter()
        f.timeZone = model.zone
        f.setLocalizedDateFormatFromTemplate("EEEE MMMM d")
        return f.string(from: Date())
    }
    func briefing(_ page: Page) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Waves().stroke(Pal.mint.opacity(0.4), lineWidth: 0.7)
                .mask(LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing))
                .frame(maxWidth: 260, maxHeight: 130).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                Label("Daily briefing", systemImage: "sparkles").labelStyle(.tight).font(.subheadline.weight(.semibold))
                    .foregroundStyle(Pal.mint)
                if let overview = day?.overview {
                    Text(overview).font(.title3).textSelection(.enabled)
                } else if let digest = day?.digest, !digest.isEmpty {
                    ForEach(digest) { Text("• " + $0.title) }
                } else if let day, day.pending > 0 {
                    Text("\(day.pending) conversations still processing.")
                } else {
                    Text(model.cached != nil ? "No briefing in the offline copy." : "No conversations yet today.")
                }
                HStack(spacing: 10) {
                    Button { model.tab = .journal } label: { Text("Open Journal").frame(minHeight: 30) }
                        .buttonStyle(.borderedProminent).tint(Pal.mint).foregroundStyle(Pal.midnight)
                    if day != nil, model.cached == nil {
                        Button { reviewing = true } label: {
                            Label("Review with AI", systemImage: "sparkles").labelStyle(.tight).frame(minHeight: 30)
                        }.buttonStyle(.bordered).tint(.white)
                    }
                }.font(.subheadline.weight(.semibold)).padding(.top, 4)
            }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.white).padding(20)
        }.background(Pal.tide).clipShape(RoundedRectangle(cornerRadius: Pal.hero))
            .padding(.vertical, 4)
    }
    @ViewBuilder func sync(_ page: Page) -> some View {
        NavigationLink {
            Dashboard()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                RowLabel(model.busy ? model.status : queue.ledger.pending.isEmpty ? "Nothing waiting to upload"
                    : "\(queue.ledger.pending.count) to upload", "arrow.triangle.2.circlepath")
                if let progress = queue.progress { ProgressView(value: progress) }
                if !queue.ledger.awaitingVerification.isEmpty {
                    Text("\(queue.ledger.awaitingVerification.count) uploaded · awaiting verification")
                        .foregroundStyle(Pal.warn)
                }
                if let warning = model.verificationWarning { Text(warning).foregroundStyle(Pal.warn) }
                if let warning = queue.warning { Text(warning).foregroundStyle(Pal.warn) }
                if page.processing == 0 {
                    Text("Processing queue empty").foregroundStyle(Pal.muted)
                } else if let failed = model.failedRecordings {
                    Text("\(page.processing - failed) processing · \(failed) failed")
                        .foregroundStyle(failed > 0 ? Pal.warn : Pal.muted)
                } else {
                    Text("\(page.processing) recordings processing or failed").foregroundStyle(Pal.muted)
                }
                if let last = queue.ledger.last { Text("Last upload " + last.formatted()).foregroundStyle(Pal.muted) }
            }.font(.subheadline)
        }
    }
    func review(_ text: String, _ count: Int, _ icon: String, _ tab: Tab) -> some View {
        Button { model.tab = tab } label: {
            HStack {
                RowLabel(text, icon)
                Spacer()
                Badge(text: String(count))
            }
        }.frame(minHeight: Pal.touch)
    }
}

struct FollowUpRow: View {
    let action: FollowUp
    var body: some View {
        if let id = action.conversation {
            NavigationLink { Detail(id: id, marker: action.marker) } label: { content }
        } else { content }
    }
    var content: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(action.labels.joined(separator: " · ")).font(.caption.weight(.semibold)).foregroundStyle(Pal.muted)
            Text(action.text).foregroundStyle(Pal.ink)
        }
    }
}
