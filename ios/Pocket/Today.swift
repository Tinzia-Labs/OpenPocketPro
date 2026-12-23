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
                }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 0, trailing: 4))
                Section { briefing(page) }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if let day, model.cached == nil {
                    NavigationLink("Review daily briefing with AI") { AnalysisReview(source: day.date, briefing: true) }.row()
                }
                Section("Synchronization") { sync(page) }.row()
                if suggestedTasks + suggestedMemories + voiceReviews > 0 {
                    // Suggestions are prompts to review. They are not facts until confirmed.
                    Section("Waiting for your review") {
                        if suggestedTasks > 0 { review("\(suggestedTasks) suggested tasks", "checklist", .tasks) }
                        if suggestedMemories + voiceReviews > 0 {
                            review("\(suggestedMemories) memories · \(voiceReviews) voice matches", "brain.head.profile", .memory)
                        }
                    }.row()
                }
                if !priorities.isEmpty {
                    Section("Priorities") { ForEach(priorities.prefix(5)) { TaskRow(item: $0) } }.row()
                }
                if let day {
                    let rows = FollowUp.rows(for: day, organizer: model.organizer)
                    if !rows.isEmpty {
                        Section("Commitments & follow-ups from today") {
                            ForEach(rows.indices, id: \.self) { i in FollowUpRow(action: rows[i]) }
                        }.row()
                    }
                }
                Section("Conversations") {
                    if let day { ForEach(day.items) { Row(entry: $0) } } else {
                        Text("No conversations yet today.").foregroundStyle(Pal.muted).row()
                    }
                    Button("Open Journal") { model.tab = .journal }.row()
                    if !library.recent.isEmpty {
                        NavigationLink {
                            RecentList()
                        } label: {
                            Label("Available offline (\(library.recent.count))", systemImage: "arrow.down.circle")
                        }.row()
                    }
                }
            } else if model.libraryError == nil {
                ProgressView().row()
            }
        }.screen().navigationTitle("Today").inlineTitle().refreshable { await model.refresh() }
    }
    var dateLine: String {
        let f = DateFormatter()
        f.timeZone = model.zone
        f.setLocalizedDateFormatFromTemplate("EEEE MMMM d")
        return f.string(from: Date())
    }
    func briefing(_ page: Page) -> some View {
        ZStack(alignment: .topTrailing) {
            Waves().stroke(Pal.mint.opacity(0.35), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .frame(width: 70, height: 50).padding(16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Label("Daily briefing", systemImage: "sun.max.fill").font(.headline).foregroundStyle(Pal.mint)
                if let overview = day?.overview {
                    Text(overview).textSelection(.enabled)
                } else if let digest = day?.digest, !digest.isEmpty {
                    ForEach(digest) { Text("• " + $0.title) }
                } else if let day, day.pending > 0 {
                    Text("\(day.pending) conversations still processing.")
                } else {
                    Text(model.cached != nil ? "No briefing in the offline copy." : "No conversations yet today.")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.white).padding(20)
        }.background(Pal.midnight, in: RoundedRectangle(cornerRadius: Pal.hero))
            .padding(.vertical, 4)
    }
    @ViewBuilder func sync(_ page: Page) -> some View {
        NavigationLink {
            Dashboard()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Label(model.busy ? model.status : "\(queue.ledger.pending.count) to upload",
                    systemImage: "arrow.triangle.2.circlepath")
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
    func review(_ text: String, _ icon: String, _ tab: Tab) -> some View {
        Button { model.tab = tab } label: { Label(text, systemImage: icon) }.frame(minHeight: Pal.touch)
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
