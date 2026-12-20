import AVFoundation
import SwiftUI

func clock(_ seconds: Double) -> String {
    let n = Int(max(0, min(8_640_000, seconds)))
    return n >= 3600
        ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
        : String(format: "%d:%02d", n / 60, n % 60)
}
func wall(_ value: String) -> String { String(value.dropFirst(11).prefix(5)) }

struct Row: View {
    let entry: Entry
    var body: some View {
        NavigationLink {
            Detail(id: entry.id)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(wall(entry.start)).monospacedDigit().foregroundStyle(Color.accentColor)
                    if let duration = entry.duration { Text(clock(duration)).foregroundStyle(.secondary) }
                    Spacer()
                    if entry.status != "ready" { Text(entry.status.capitalized).foregroundStyle(.orange) }
                }.font(.caption.bold())
                Text(entry.title).font(.headline)
                if !entry.people.isEmpty {
                    Label(entry.people.joined(separator: ", "), systemImage: "person.2").font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !entry.summary.isEmpty {
                    Text(entry.summary).font(.subheadline).lineLimit(3).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 6)
        }
    }
}
struct Today: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var queue: Uploads
    @State private var selected = 0
    @State private var previous = [Day]()
    @State private var more = true
    @State private var error: String?
    var days: [Day] {
        let recent = model.page?.days ?? []
        return recent + previous.filter { d in !recent.contains { $0.date == d.date } }
    }
    @State private var currentDay = ""
    var body: some View {
        List {
            if let cached = model.cached {
                Label("Offline copy · " + cached.formatted(), systemImage: "icloud.slash").foregroundStyle(
                    .orange)
            }
            if let message = model.libraryError ?? error { Text(message).foregroundStyle(.orange) }
            if let page = model.page {
                Section {
                    HStack {
                        Label("\(queue.ledger.pending.count) to upload", systemImage: "arrow.up.circle")
                        Spacer()
                        Text(model.busy ? "Syncing…" : "\(page.processing) processing or failed")
                    }.font(.caption).foregroundStyle(.secondary)
                    if let day = days.first, day.date != currentDay && !currentDay.isEmpty {
                        Text("No conversations today. Showing the latest available days.").foregroundStyle(
                            .secondary)
                    }
                    if !days.isEmpty {
                        Picker("Timeline", selection: $selected) {
                            ForEach(days.indices, id: \.self) { i in Text(days[i].date).tag(i) }
                        }
                    }
                    if more && page.more {
                        Button("Earlier days") {
                            Task {
                                do {
                                    let result = try await model.server.get(
                                        Page.self, "/api/timeline", query: ["offset": String(days.count)])
                                    let count = days.count
                                    previous += result.days
                                    more = result.more
                                    if days.count > count { selected = count }
                                } catch { self.error = model.explain(error) }
                            }
                        }
                    }
                }
                if days.indices.contains(selected) {
                    let day = days[selected]
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Daily digest", systemImage: "sun.max.fill").font(.headline)
                            Text(
                                day.overview
                                    ?? (day.pending > 0
                                        ? "\(day.pending) conversations still processing."
                                        : "Digest pending.")
                            ).textSelection(.enabled)
                        }.padding(.vertical, 8)
                    }.listRowBackground(Color.teal.opacity(0.12))
                    if !day.actions.isEmpty {
                        Section("Commitments & follow-ups") {
                            ForEach(day.actions.indices, id: \.self) { i in
                                let item = day.actions[i]
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(
                                        ([item.kind.replacingOccurrences(of: "_", with: " ").capitalized]
                                            + [item.owner, item.due].compactMap { $0 }).joined(
                                                separator: " · ")
                                    ).font(.caption.bold()).foregroundStyle(.secondary)
                                    Text(item.text)
                                }
                            }
                        }
                    }
                    Section("Conversations · " + page.timezone) { ForEach(day.items) { Row(entry: $0) } }
                } else {
                    ContentUnavailableView(
                        "No conversations", systemImage: "waveform",
                        description: Text("Sync Pocket or wait for processing."))
                }
            } else if model.libraryError == nil {
                ProgressView()
            }
        }.navigationTitle("Today").task(id: model.page?.timezone) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: model.page?.timezone ?? "") ?? .current
            formatter.dateFormat = "yyyy-MM-dd"
            currentDay = formatter.string(from: Date())
        }.refreshable {
            selected = 0
            previous = []
            more = true
            await model.refresh()
        }
    }
}
struct Search: View {
    @EnvironmentObject var model: Model
    @State var participant = ""
    @State private var text = ""
    @State private var date = Date()
    @State private var filter = false
    @State private var days = [Day]()
    @State private var hits = [Matches.Hit]()
    @State private var offset = 0
    @State private var more = false
    @State private var loading = false
    @State private var error: String?
    var dateKey: String {
        guard filter else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
    var body: some View {
        List {
            Section {
                Toggle("Filter by day", isOn: $filter)
                if filter { DatePicker("Date", selection: $date, displayedComponents: .date) }
                Picker("Participant", selection: $participant) {
                    Text("Everyone").tag("")
                    ForEach(model.people) { Text($0.name).tag($0.name) }
                }
            }
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.orange) }
            if !loading && days.isEmpty && hits.isEmpty && !more && error == nil {
                ContentUnavailableView.search(text: text)
            }
            ForEach(hits.indices, id: \.self) { index in
                let hit = hits[index]
                if hit.kind == "person" {
                    NavigationLink {
                        Search(participant: hit.title)
                    } label: {
                        Label(hit.title, systemImage: "person.fill")
                    }
                } else {
                    NavigationLink {
                        Detail(id: hit.target)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(hit.day + " · " + hit.kind.capitalized).font(.caption).foregroundStyle(
                                .secondary)
                            Text(hit.title).font(.headline)
                            Text(hit.excerpt).font(.subheadline).lineLimit(4)
                        }
                    }
                }
            }
            ForEach(days) { day in Section(day.date) { ForEach(day.items) { Row(entry: $0) } } }
            if more { Button("Load more") { Task { await search(true) } }.disabled(loading) }
        }.navigationTitle("Search").searchable(text: $text, prompt: "Titles, transcripts, summaries, people")
            .task(id: [participant, text, dateKey, String(model.revision)]) {
                do {
                    try await Task.sleep(for: .milliseconds(300))
                    await search(false)
                } catch {}
            }
    }
    func search(_ append: Bool) async {
        loading = true
        error = nil
        if !append {
            days = []
            hits = []
            offset = 0
            more = false
        }
        defer { loading = false }
        do {
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var body: [String: Any] = ["q": text, "offset": offset]
                if !participant.isEmpty {
                    guard let person = model.people.first(where: { $0.name == participant }) else {
                        throw Problem("Refresh People and retry.")
                    }
                    body["participant"] = person.id
                }
                if filter {
                    body["after"] = dateKey
                    body["before"] = dateKey
                }
                let matches = try await model.server.get(Matches.self, "/api/search", post: body)
                try Task.checkCancellation()
                offset += matches.results.count
                for hit in matches.results
                where ["conversation", "segment", "summary", "person"].contains(hit.kind) {
                    if !hits.contains(where: { $0.target == hit.target }) { hits.append(hit) }
                }
                more = matches.more
                return
            }
            let page = try await model.server.get(
                Page.self, "/api/timeline",
                query: ["q": text, "participant": participant, "date": dateKey, "offset": String(days.count)])
            try Task.checkCancellation()
            days += page.days
            more = page.more
        } catch { if !Task.isCancelled { self.error = model.explain(error) } }
    }
}

@MainActor final class Playback: ObservableObject {
    @Published var player: AVPlayer?
    @Published var loading = false
    @Published var warning: String?
    private var current: String?
    private var url: URL?
    private var generation = UUID()
    func stop() {
        generation = UUID()
        player?.pause()
        player = nil
        current = nil
        loading = false
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
    }
    func play(_ server: Server, _ source: String, _ start: Double, _ end: Double? = nil) async {
        warning = nil
        if current != source {
            stop()
            let ticket = generation
            loading = true
            defer { if ticket == generation { loading = false } }
            do {
                let request = try server.request("/api/recordings/" + source + "/audio")
                let (temp, response) = try await Server.network.download(for: request)
                guard ticket == generation else { return }
                let h = try server.check(response)
                let ext =
                    [
                        "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/wav": "wav", "video/mp4": "mp4",
                        "audio/webm": "webm",
                    ][h.mimeType ?? ""] ?? "mp3"
                let local = try Files.directory("Playback").appendingPathComponent(
                    UUID().uuidString + "." + ext)
                try FileManager.default.moveItem(at: temp, to: local)
                url = local
                #if os(iOS)
                    try FileManager.default.setAttributes(
                        [.protectionKey: FileProtectionType.complete], ofItemAtPath: local.path)
                #endif
                player = AVPlayer(url: local)
                current = source
            } catch {
                if ticket == generation {
                    warning = "Audio unavailable. Check your connection and sign in again."
                }
                return
            }
        }
        guard let player else { return }
        player.currentItem?.forwardPlaybackEndTime =
            end.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .invalid
        if await player.seek(
            to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero
        ) {
            player.play()
        }
    }
}
struct PlayerBar: View {
    @ObservedObject var playback: Playback
    var body: some View {
        if playback.loading { ProgressView("Loading original audio…") }
        if let warning = playback.warning { Text(warning).foregroundStyle(.orange) }
        if let player = playback.player { AudioControls(player: player).id(ObjectIdentifier(player)) }
    }
}
struct AudioControls: View {
    let player: AVPlayer
    @State private var seconds = 0.0
    @State private var duration = 0.0
    @State private var playing = false
    @State private var dragging = false
    @State private var failed = false
    var body: some View {
        VStack {
            HStack {
                Button {
                    if playing { player.pause() } else { player.play() }
                } label: {
                    Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill").font(.title)
                }.buttonStyle(.borderless).accessibilityLabel(playing ? "Pause" : "Play")
                Text(clock(seconds)).monospacedDigit()
                Slider(
                    value: $seconds, in: 0...max(1, duration),
                    onEditingChanged: { active in
                        dragging = active
                        if !active { player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) }
                    }
                ).disabled(duration == 0).accessibilityLabel("Playback position")
                Text(clock(duration)).monospacedDigit()
            }.font(.caption)
            if failed { Text("This audio format could not be played.").foregroundStyle(.orange) }
        }.task {
            while !Task.isCancelled {
                playing = player.rate > 0
                failed = player.currentItem?.status == .failed
                if let length = player.currentItem?.duration.seconds, length.isFinite {
                    duration = max(0, length)
                }
                let position = player.currentTime().seconds
                if !dragging && position.isFinite { seconds = max(0, min(position, duration)) }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }
}

struct Detail: View {
    @EnvironmentObject var model: Model
    let id: String
    @StateObject private var playback = Playback()
    @State private var item: Conversation?
    @State private var stamp: Date?
    @State private var transcript = false
    @State private var title = ""
    @State private var editing = false
    @State private var notice: String?
    @State private var confirm = false
    var path: String { "/api/conversations/" + id }
    var body: some View {
        List {
            if let notice { Text(notice).foregroundStyle(.orange) }
            if let stamp { Text("Offline copy · " + stamp.formatted()).foregroundStyle(.orange) }
            if let item {
                Section {
                    Text(item.title).font(.title2.bold())
                    if item.status != "ready" { Text(item.status.capitalized).foregroundStyle(.orange) }
                    PlayerBar(playback: playback)
                    ForEach(item.sources, id: \.recording) { part in
                        Button {
                            Task { await playback.play(model.server, part.recording, part.start) }
                        } label: {
                            Label("Play " + part.file, systemImage: "play.circle.fill")
                        }
                    }
                    Picker("View", selection: $transcript) {
                        Text("Summary").tag(false)
                        Text("Transcript").tag(true)
                    }.pickerStyle(.segmented)
                }
                if transcript {
                    ForEach(item.parts.indices, id: \.self) { i in
                        let part = item.parts[i]
                        Button {
                            Task { await playback.play(model.server, part.recording, part.start) }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(clock(part.start)).monospacedDigit()
                                    Text(
                                        part.speakers.isEmpty
                                            ? "Unidentified" : part.speakers.joined(separator: ", "))
                                    if part.uncertain != 0 { Image(systemName: "questionmark.circle") }
                                }.font(.caption.bold())
                                Text(part.text).foregroundStyle(.primary)
                            }.padding(.vertical, 4)
                        }
                    }
                } else {
                    Text(item.summary.summary ?? "Waiting for a summary.").textSelection(.enabled)
                }
                Section("Manage") {
                    Button("Edit title") {
                        title = item.title
                        editing = true
                    }
                    NavigationLink("Correct speakers") { VoiceList(sources: item.sources.map(\.recording)) }
                    Button("Regenerate summary") { Task { await update(false) } }
                    Button("Regenerate transcript") { confirm = true }
                }.disabled(stamp != nil)
            } else if notice == nil {
                ProgressView()
            }
        }.navigationTitle("Conversation")
            .alert("Edit title", isPresented: $editing) {
                TextField("Title", text: $title)
                Button("Save") { Task { await update(true) } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Reprocess all original recordings? This may change other conversations and their boundaries.",
                isPresented: $confirm, titleVisibility: .visible
            ) {
                Button("Reprocess recordings") {
                    Task {
                        guard let item else { return }
                        var done = 0
                        do {
                            for part in item.sources {
                                _ = try await model.server.get(
                                    OK.self, "/api/recordings/" + part.recording + "/retry",
                                    query: ["full": "true"], post: [:])
                                done += 1
                            }
                            notice = "Queued \(done) recordings. Return to Today for updated conversations."
                        } catch { notice = "Queued \(done). " + model.explain(error) }
                        await model.refresh()
                    }
                }
            }
            .task(id: model.revision) {
                await load()
                while !Task.isCancelled, stamp == nil, let status = item?.status,
                    ["queued", "running"].contains(status)
                {
                    do { try await Task.sleep(for: .seconds(6)) } catch { return }
                    await load()
                    if notice != nil { return }
                }
            }
            .refreshable { await load() }
            .onDisappear { playback.stop() }
    }
    func load() async {
        do {
            (item, stamp) = try await model.server.library(Conversation.self, path)
            notice = nil
        } catch { notice = model.explain(error) }
    }
    func update(_ rename: Bool) async {
        do {
            _ = try await model.server.get(
                EmptyReply.self, path + (rename ? "/metadata" : "/edit"),
                query: rename ? [:] : ["action": "summary"], post: rename ? ["title": title] : [:])
            await load()
            await model.refresh()
            model.revision += 1
        } catch { notice = model.explain(error) }
    }
}

struct People: View {
    @EnvironmentObject var model: Model
    @StateObject private var playback = Playback()
    var body: some View {
        List {
            NavigationLink {
                VoiceList(sources: [])
            } label: {
                Label("Review unidentified speakers", systemImage: "person.crop.circle.badge.questionmark")
            }
            PlayerBar(playback: playback)
            Section("Recognized") {
                ForEach(model.people) { person in
                    NavigationLink {
                        Search(participant: person.name)
                    } label: {
                        Label(person.name, systemImage: "person.crop.circle.fill")
                    }
                    if let sample = person.samples?.first(where: { $0.start != nil && $0.end != nil }),
                        let start = sample.start, let end = sample.end
                    {
                        Button("Listen to " + person.name) {
                            Task {
                                await playback.play(
                                    model.server, sample.recording_id, start, min(start + 12, end))
                            }
                        }
                    }
                }
            }
        }.navigationTitle("People").refreshable { await model.refresh() }.onDisappear { playback.stop() }
    }
}
struct VoiceList: View {
    @EnvironmentObject var model: Model
    let sources: [String]
    @StateObject private var playback = Playback()
    @State private var voices = [Voice]()
    @State private var offset = 0
    @State private var more = false
    @State private var notice: String?
    @State private var newName = ""
    @State private var adding: Voice?
    @State private var loading = false
    var body: some View {
        List {
            PlayerBar(playback: playback)
            if let notice { Text(notice).foregroundStyle(.orange) }
            if loading { ProgressView() }
            if voices.isEmpty && !loading && notice == nil { Text("No speakers to review on this page.") }
            ForEach(voices) { v in
                Section(v.name) {
                    Text(v.label + " · " + (v.person?.name ?? "Unidentified")).font(.headline)
                    if let start = v.start, let end = v.end {
                        Button("Play sample · " + clock(start)) {
                            Task {
                                await playback.play(model.server, v.recording_id, start, min(start + 12, end))
                            }
                        }
                    } else {
                        Text("No isolated sample available").foregroundStyle(.secondary)
                    }
                    if let match = v.suggestion {
                        Button("Confirm " + match.name) { apply(v, "assign", match.id) }
                        Button("Reject suggestion") { apply(v, "reject", match.id) }
                    }
                    Menu("Assign speaker") {
                        ForEach(model.people) { person in
                            Button(person.name) { apply(v, "assign", person.id) }
                        }
                        Button("New person…") {
                            newName = ""
                            adding = v
                        }
                        if v.person != nil {
                            Button("Remove assignment", role: .destructive) { apply(v, "unassign", "") }
                        }
                    }
                }
            }
            if more { Button("Load more") { Task { await load(true) } } }
        }.navigationTitle("Review speakers").task { await load(false) }
            .alert(
                "Name this speaker",
                isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } })
            ) {
                TextField("Name", text: $newName)
                Button("Save") { if let v = adding { apply(v, "assign", "", newName) } }
                Button("Cancel", role: .cancel) {}
            }.onDisappear { playback.stop() }
    }
    func load(_ append: Bool) async {
        loading = true
        notice = nil
        defer { loading = false }
        if !append {
            voices = []
            offset = 0
        }
        do {
            for source in sources.isEmpty ? [""] : sources {
                let page = try await model.server.get(
                    Voices.self, "/api/voices", query: ["recording": source, "offset": String(offset)])
                voices += page.items.filter { !sources.isEmpty || $0.person == nil }
                more = page.more
            }
            offset += 30
        } catch { notice = model.explain(error) }
    }
    func apply(_ v: Voice, _ action: String, _ person: String, _ name: String = "") {
        Task {
            do {
                _ = try await model.server.get(
                    EmptyReply.self, "/api/people/" + action,
                    post: [
                        "diarization_run_id": v.diarization_run_id, "speaker_id": v.speaker_id,
                        "person_id": person, "name": name,
                    ])
                await model.refresh()
                model.revision += 1
                await load(false)
            } catch { notice = model.explain(error) }
        }
    }
}
struct EmptyReply: Decodable {}
