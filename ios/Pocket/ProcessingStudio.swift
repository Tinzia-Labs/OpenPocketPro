import SwiftUI

private struct StudioRecording: Hashable {
    let id: String
}

/// Poll the queue only while visible. The selected recording uses the authenticated event stream.
struct ProcessingStudio: View {
    @EnvironmentObject private var model: Model
    @Environment(\.scenePhase) private var phase
    @StateObject private var playback = Playback()
    @State private var snapshot: Board?
    @State private var pending = [Board.Retry]()
    @State private var working = false
    @State private var problem: String?
    @State private var receipt: String?
    @State private var readID = UUID()

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(Pal.warn) }
            if let receipt { Text(receipt).font(.callout) }
            if let board = snapshot {
                let retries = board.retries
                Section(heading: "Recordings") {
                    LabeledContent("In progress", value: String(board.recordings.filter(\.busy).count))
                    LabeledContent("Failed", value: String(board.recordings.filter { $0.status == "failed" }.count))
                    if !retries.isEmpty {
                        Button("Retry all eligible failed recordings (\(retries.count))") { pending = retries }
                            .disabled(working || problem != nil)
                    }
                    ForEach(board.issues) { job in
                        VStack(alignment: .leading, spacing: 8) {
                            details(job)
                            NavigationLink("Inspect output", value: StudioRecording(id: job.id))
                            Button("Listen to original") {
                                Task { await playback.play(model.server, job.id, 0) }
                            }.buttonStyle(.borderless)
                            if let retry = board.recordingRetry(job) {
                                Button(retry.title) { pending = [retry] }
                                    .buttonStyle(.bordered).disabled(working || problem != nil)
                            }
                        }.padding(.vertical, 4)
                    }
                    if board.issues.isEmpty { Text("No recordings need attention.") }
                }.row()
                let completed = board.recordings.filter { !$0.needsAttention }
                if !completed.isEmpty {
                    Section {
                        DisclosureGroup("Review completed recordings") {
                            ForEach(completed) { job in
                                NavigationLink(job.label, value: StudioRecording(id: job.id))
                            }
                        }
                    }.row()
                }
                if !board.conversations.isEmpty {
                    Section(heading: "Conversation summaries") {
                        ForEach(board.conversations) { job in
                            VStack(alignment: .leading, spacing: 8) {
                                details(job)
                                if job.status == "failed" {
                                    Button("Retry conversation summary") {
                                        pending = [Board.Retry(job: job, path: "/api/conversations/" + job.id + "/edit",
                                                               title: "Retry conversation summary", query: ["action": "summary"])]
                                    }.buttonStyle(.bordered).disabled(working || problem != nil)
                                }
                            }
                        }
                    }.row()
                }
            } else if problem == nil { ProgressView("Checking jobs…") }
        }
        .screen().navigationTitle("Processing Studio").playerBar(playback)
        .navigationDestination(for: StudioRecording.self) { target in
            StudioOutput(id: target.id)
        }
        .refreshable { if !working { await reload() } }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                if !working { await reload() }
                do { try await Task.sleep(for: .seconds(snapshot?.active == true ? 6 : 30)) }
                catch { return }
            }
        }
        .confirmationDialog("Queue \(pending.count) failed job(s)?", isPresented: Binding(
            get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }
        ), titleVisibility: .visible) {
            let requests = pending
            Button("Queue retries") { Task { await retry(requests) } }
        } message: {
            Text("This uses the server’s configured models. Jobs that have changed will be skipped. Check the results after processing.")
        }
    }

    @ViewBuilder private func details(_ job: Board.Job) -> some View {
        Text(job.label).font(.headline)
        HStack {
            if job.busy { ProgressView().controlSize(.small) }
            Text(job.stage)
            if let count = job.attempts, count > 0 { Text("· \(count) attempts") }
        }.font(.subheadline)
        if let detail = job.diagnostic ?? job.error { Text(detail).foregroundStyle(Pal.warn) }
        if job.speakers == "failed" { Text("Speaker analysis failed. Check the server diagnostics.").foregroundStyle(Pal.warn) }
        if let mode = job.summary_mode { Text("Summary mode · " + mode).font(.caption) }
        if job.status == "queued", let time = job.retry_at, time > 0 {
            Text("Scheduled retry · " + Date(timeIntervalSince1970: time).formatted()).font(.caption)
        }
    }

    @MainActor private func reload() async {
        let ticket = UUID(), session = model.libraryID
        readID = ticket
        guard model.isSignedIn else { snapshot = nil; return }
        do {
            let board = try await model.server.get(Board.self, "/api/processing")
            guard ticket == readID, session == model.libraryID, !Task.isCancelled else { return }
            snapshot = board
            model.board = board
            problem = nil
        } catch {
            guard ticket == readID, session == model.libraryID, !Task.isCancelled else { return }
            if error is SessionExpired { snapshot = nil; try? await model.signOut() }
            problem = model.explain(error)
        }
    }

    @MainActor private func retry(_ requests: [Board.Retry]) async {
        guard model.isSignedIn, !working, !requests.isEmpty else { return }
        working = true
        defer { working = false }
        let session = model.libraryID, target = model.server
        readID = UUID()
        var queued = 0, skipped = 0, failed = 0
        receipt = nil
        for request in requests {
            guard session == model.libraryID, model.isSignedIn, phase == .active else { break }
            do {
                let board = try await target.get(Board.self, "/api/processing")
                guard session == model.libraryID, model.isSignedIn, phase == .active else { break }
                if request.query["action"] == "summary" {
                    guard request.job.status == "failed", board.conversations.contains(request.job) else { skipped += 1; continue }
                    let result = try await target.get(Saved.self, request.path, query: request.query, post: [:])
                    guard result.id == request.job.id else { failed += 1; continue }
                } else {
                    guard board.retries.contains(request) else { skipped += 1; continue }
                    let result = try await target.get(OK.self, request.path, query: request.query, post: [:])
                    guard result.ok else { failed += 1; continue }
                }
                queued += 1
            } catch {
                failed += 1
                if error is SessionExpired || error is URLError { break }
            }
        }
        guard session == model.libraryID else { return }
        let unconfirmed = requests.count - queued - skipped
        receipt = "\(queued) queued · \(skipped) changed · \(unconfirmed) unconfirmed"
            + (failed > 0 ? ". Refresh before retrying." : ". Review the output when processing finishes.")
        await reload()
        await model.refresh()
    }
}

private struct StudioOutput: View {
    let id: String
    @EnvironmentObject private var model: Model
    @Environment(\.scenePhase) private var phase
    @StateObject private var playback = Playback()
    @State private var state: StudioSnapshot?
    @State private var problem: String?
    @State private var requestID = UUID()
    private struct Subscription: Equatable {
        let request: UUID
        let phase: ScenePhase
        let offline: Bool
    }

    var body: some View {
        List {
            if let problem {
                Text(problem).foregroundStyle(Pal.warn)
                Button("Reconnect") { requestID = UUID() }
            }
            if let state {
                Section {
                    Text(state.name).font(.headline)
                    if state.terminal {
                        Text(state.needsReview && state.stage == "ready" ? "Review audio" : state.stage.capitalized)
                    }
                    else if problem == nil { ProgressView(state.stage.capitalized) }
                    if let warning = state.diagnostic ?? state.error {
                        Text(warning).foregroundStyle(Pal.warn)
                    }
                    Button("Play original") { Task { await playback.play(model.server, id, 0) } }
                    if state.terminal && model.page?.trash_revision != nil {
                        DeleteSource(id: id, name: state.name, hasText: !state.segments.isEmpty || !(state.transcript ?? "").isEmpty)
                    }
                }.row()
                if let result = state.summary, !state.needsReview {
                    Section(heading: "Summary") {
                        if let summary = result.summary { Text(summary).textSelection(.enabled) }
                        ForEach(result.sections) { section in
                            Text(section.title).font(.headline)
                            ForEach(section.claims) { claim in
                                VStack(alignment: .leading) {
                                    Text(claim.text)
                                    if !claim.detail.isEmpty {
                                        Text(claim.detail.joined(separator: " · ")).font(.caption)
                                    }
                                }
                            }
                        }
                    }.row()
                }
                Section(heading: "Transcript") {
                    if state.segments.isEmpty {
                        if let raw = state.transcript, !raw.isEmpty { Text(raw).textSelection(.enabled) }
                        else { Text("No transcript available.") }
                    }
                    ForEach(state.segments) { line in
                        Button {
                            Task { await playback.play(model.server, id, line.start) }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(clock(line.start) + " · " + state.speaker(line)).font(.caption.bold())
                                if let uncertain = line.uncertain, uncertain != 0 {
                                    Label("Uncertain", systemImage: "questionmark.circle").foregroundStyle(Pal.warn)
                                }
                                Text(line.text).foregroundStyle(Pal.ink)
                            }
                        }
                    }
                }.row()
            } else if problem == nil { ProgressView("Connecting to Studio…") }
        }
        .screen().navigationTitle("Recording output").playerBar(playback)
        .task(id: Subscription(request: requestID, phase: phase, offline: model.online == false)) {
            guard phase == .active, model.isSignedIn, model.online != false else {
                if phase != .active { playback.stop(); state = nil }
                if model.online == false { problem = "Offline. Updates resume on reconnect." }
                return
            }
            let ticket = model.libraryID, stream = requestID
            state = nil
            problem = nil
            do {
                try await model.server.followStudio(id) { next in
                    guard !Task.isCancelled, ticket == model.libraryID, stream == requestID else { return }
                    state = next
                }
            } catch {
                guard !Task.isCancelled, ticket == model.libraryID, stream == requestID else { return }
                if error is SessionExpired { state = nil; playback.stop(); try? await model.signOut() }
                problem = model.explain(error)
            }
        }
    }
}
