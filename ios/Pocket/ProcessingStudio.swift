import SwiftUI

/// Only fetch the queue while this screen is active. The board reports stages, not percentages.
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
                Section("Recordings") {
                    LabeledContent("In progress", value: String(board.recordings.filter(\.busy).count))
                    LabeledContent("Failed", value: String(board.recordings.filter { $0.status == "failed" }.count))
                    if !retries.isEmpty {
                        Button("Retry all eligible failed recordings (\(retries.count))") { pending = retries }
                            .disabled(working || problem != nil)
                    }
                    ForEach(board.issues) { job in
                        VStack(alignment: .leading, spacing: 8) {
                            details(job)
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
                if !board.conversations.isEmpty {
                    Section("Conversation summaries") {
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
