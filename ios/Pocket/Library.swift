import AVFoundation
import SwiftUI

func clock(_ seconds: Double) -> String {
    let n = Int(max(0, min(8_640_000, seconds)))
    return n >= 3600
        ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
        : String(format: "%d:%02d", n / 60, n % 60)
}
private func utc(_ set: (DateFormatter) -> Void) -> DateFormatter {
    let f = DateFormatter()
    f.timeZone = TimeZone(identifier: "UTC")
    set(f)
    return f
}
private let isoMinute = utc { $0.locale = Locale(identifier: "en_US_POSIX"); $0.dateFormat = "yyyy-MM-dd'T'HH:mm" }
private let isoDay = utc { $0.locale = Locale(identifier: "en_US_POSIX"); $0.dateFormat = "yyyy-MM-dd" }
private let shortTime = utc { $0.dateStyle = .none; $0.timeStyle = .short }
/// Library timestamps are already wall time, so read and print them in one fixed zone.
func wall(_ value: String) -> String {
    isoMinute.date(from: String(value.prefix(16))).map(shortTime.string(from:)) ?? String(value.dropFirst(11).prefix(5))
}
func dayTitle(_ date: String, today: String, short: Bool = false) -> String {
    guard let d = isoDay.date(from: String(date.prefix(10))), let t = isoDay.date(from: today) else { return date }
    switch d.timeIntervalSince(t) {
    case 0: return "Today"
    case -86_400: return "Yesterday"
    case 86_400: return "Tomorrow"
    default:
        let year = date.prefix(4) == today.prefix(4) ? "" : "y"
        return utc { $0.setLocalizedDateFormatFromTemplate((short ? "MMM d" : "EEEE MMMM d") + year) }.string(from: d)
    }
}

struct Row: View {
    let entry: Entry
    var body: some View {
        NavigationLink {
            Detail(id: entry.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.title).font(.headline).foregroundStyle(Pal.ink)
                    Spacer(minLength: 0)
                    if entry.marked == true {
                        Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Pal.accent)
                            .accessibilityLabel("Bookmarked")
                    }
                    if entry.status != "ready" { Badge(text: entry.status.capitalized, warn: true) }
                }
                (Text(wall(entry.start)).foregroundStyle(Pal.accent).fontWeight(.semibold)
                    + Text(([entry.duration.map(clock), entry.people.isEmpty ? nil : entry.people.joined(separator: ", ")]
                        .compactMap { $0 }).map { "  ·  " + $0 }.joined()).foregroundStyle(Pal.muted))
                    .font(.footnote.monospacedDigit())
                if !entry.summary.isEmpty {
                    Text(entry.summary).font(.subheadline).lineLimit(2).foregroundStyle(Pal.muted).padding(.top, 1)
                }
            }.padding(.vertical, 5).frame(minHeight: Pal.touch, alignment: .leading)
        }.row()
    }
}

struct RecentList: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var model: Model
    var body: some View {
        List(library.recent) { entry in
            NavigationLink {
                Detail(id: entry.id)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.headline).foregroundStyle(Pal.ink)
                    Text(dayTitle(entry.start, today: model.today, short: true) + " · " + wall(entry.start))
                        .font(.footnote).foregroundStyle(Pal.muted)
                }
            }.row()
        }.screen().navigationTitle("Available offline")
    }
}

@MainActor final class Playback: ObservableObject {
    @Published var player: AVPlayer?
    @Published var loading = false
    @Published var warning: String?
    /// Index of the transcript line being heard. Published only when it changes.
    @Published private(set) var active: Int?
    private(set) var current: String?
    private var url: URL?
    private var generation = UUID()
    private var marks = [(recording: String, start: Double)]()
    private var observer: Any?
    func track(_ parts: [Conversation.Part]) {
        marks = parts.map { ($0.recording, $0.start) }
        active = nil
    }
    func stop() {
        generation = UUID()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player?.pause()
        player = nil
        current = nil
        active = nil
        loading = false
        if let url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        url = nil
    }
    private func tick(_ seconds: Double) {
        guard let current, seconds.isFinite else { return }
        let index = marks.indices.last { marks[$0].recording == current && marks[$0].start <= seconds + 0.05 }
        if index != active { active = index }
    }
    func play(_ server: Server, _ source: String, _ start: Double, _ end: Double? = nil) async {
        warning = nil
        if current != source {
            stop()
            let ticket = generation
            loading = true
            defer { if ticket == generation { loading = false } }
            do {
                #if os(iOS)
                    // Without this the ringer switch silences recordings.
                    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                    try AVAudioSession.sharedInstance().setActive(true)
                #endif
                let local = try await server.verifiedOriginal(source)
                guard ticket == generation, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: local.deletingLastPathComponent())
                    return
                }
                url = local
                let item = AVPlayer(url: local)
                observer = item.addPeriodicTimeObserver(
                    forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
                ) { [weak self] time in
                    MainActor.assumeIsolated { self?.tick(time.seconds) }
                }
                player = item
                current = source
            } catch {
                if ticket == generation {
                    warning = (error as? Problem)?.message ?? "Audio unavailable. Check your connection and sign in again."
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
        if let warning = playback.warning { Text(warning).foregroundStyle(Pal.warn) }
        if let player = playback.player { AudioControls(player: player).id(ObjectIdentifier(player)) }
    }
}
/// Bottom bar for any screen that can start playback.
struct PlayerInset: ViewModifier {
    @ObservedObject var playback: Playback
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom) {
            if playback.player != nil || playback.loading || playback.warning != nil {
                PlayerBar(playback: playback).padding().background(.regularMaterial)
            }
        }.onDisappear { playback.stop() }
    }
}
extension View { func playerBar(_ playback: Playback) -> some View { modifier(PlayerInset(playback: playback)) } }

struct AudioControls: View {
    let player: AVPlayer
    @State private var seconds = 0.0
    @State private var duration = 0.0
    @State private var playing = false
    @State private var dragging = false
    @State private var failed = false
    @State private var rate: Float = 1
    var body: some View {
        VStack {
            HStack {
                Button {
                    if playing { player.pause() } else { player.play() }
                } label: {
                    Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill").font(.title)
                }.buttonStyle(.borderless).frame(minWidth: Pal.touch, minHeight: Pal.touch)
                    .accessibilityLabel(playing ? "Pause" : "Play")
                Text(clock(seconds)).monospacedDigit()
                Slider(
                    value: $seconds, in: 0...max(1, duration),
                    onEditingChanged: { active in
                        dragging = active
                        if !active { player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) }
                    }
                ).disabled(duration == 0).accessibilityLabel("Playback position")
                Text(clock(duration)).monospacedDigit()
                Menu {
                    ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { value in
                        Button(String(format: "%g×", value)) {
                            rate = value
                            player.defaultRate = value
                            if playing { player.rate = value }
                        }
                    }
                } label: { Text(String(format: "%g×", rate)).frame(minWidth: 36, minHeight: Pal.touch) }
                    .accessibilityLabel("Playback speed")
            }.font(.caption)
            if failed { Text("This audio format could not be played.").foregroundStyle(Pal.warn) }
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    let id: String
    let marker: Marker?
    init(id: String, marker: Marker? = nil) {
        self.id = id
        self.marker = marker
        _transcript = State(initialValue: marker != nil)
    }
    enum Change: Identifiable {
        case split(Int), merge(String), transcript
        var id: String {
            switch self {
            case .split(let i): return "split\(i)"
            case .merge: return "merge"
            case .transcript: return "transcript"
            }
        }
    }
    @StateObject private var playback = Playback()
    @State private var item: Conversation?
    @State private var stamp: Date?
    @State private var transcript: Bool
    @State private var saving = false
    @State private var title = ""
    @State private var editing = false
    @State private var notice: String?
    @State private var change: Change?
    var path: String { "/api/conversations/" + id }
    var offline: Bool { stamp != nil || model.online == false }
    var body: some View {
        ScrollViewReader { proxy in
            content.onChange(of: item?.id) { _, _ in
                if let index = item?.index(of: marker) { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }
    func play(_ part: Conversation.Part) {
        Task { await playback.play(model.server, part.recording, part.start) }
    }
    var content: some View {
        List {
            if let notice { Text(notice).foregroundStyle(Pal.warn).row() }
            if let stamp {
                Label("Offline copy · " + stamp.formatted(), systemImage: "icloud.slash").foregroundStyle(Pal.warn).row()
            }
            if let item {
                header(item)
                if item.status != "ready" {
                    Text(item.status == "failed" ? "Summary failed. Regenerate it below." : "Summary \(item.status)…")
                        .foregroundStyle(Pal.warn).row()
                }
                if transcript { lines(item) } else { summary(item) }
                manage(item)
            } else if notice == nil {
                ProgressView().row()
            }
        }.screen().contentMargins(.top, 8, for: .scrollContent).navigationTitle("Conversation").inlineTitle()
            .playerBar(playback)
            .toolbar {
                ToolbarItem(placement: .trailing) {
                    if let item {
                        let marked = item.marked == true
                        Button { Task { await metadata(["marked": !marked]) } } label: {
                            Label(marked ? "Remove bookmark" : "Bookmark", systemImage: marked ? "bookmark.fill" : "bookmark")
                        }.disabled(offline || saving)
                    }
                }
            }
            .alert("Edit title", isPresented: $editing) {
                TextField("Title", text: $title)
                Button("Save") { Task { await metadata(["title": title]) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Leave blank to restore the generated title.") }
            .confirmationDialog(
                dialogText, isPresented: Binding(get: { change != nil }, set: { if !$0 { change = nil } }),
                titleVisibility: .visible
            ) {
                if let change { Button(confirmLabel(change), role: .destructive) { Task { await run(change) } } }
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
    }
    func header(_ item: Conversation) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(item.title).font(.title2.bold()).foregroundStyle(Pal.ink)
                Text([dayTitle(item.start, today: model.today), wall(item.start), item.duration.map(clock)]
                    .compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(Pal.muted)
                let names = Set(item.parts.flatMap { $0.people ?? [] }).sorted()
                if !names.isEmpty {
                    Label(names.joined(separator: ", "), systemImage: "person.2.fill").labelStyle(.tight)
                        .font(.subheadline).foregroundStyle(Pal.muted)
                }
                let sources = item.sources
                let playLabel = Label(sources.count > 1 ? "Play · \(sources.count) files" : "Play original", systemImage: "play.fill")
                    .labelStyle(.tight).foregroundStyle(Pal.surface).frame(maxWidth: .infinity, minHeight: 32)
                // Stacked for large text. AnyLayout keeps a running download when the layout changes.
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                layout { listen(sources, playLabel) }.font(.subheadline.weight(.semibold)).padding(.top, 2)
                if sources.count > 1 {
                    Text("Each timestamp is relative to its original recording.")
                        .font(.caption).foregroundStyle(Pal.muted)
                }
            }.padding(.vertical, 4)
            Picker("View", selection: $transcript) {
                Text("Summary").tag(false)
                Text("Transcript").tag(true)
            }.pickerStyle(.segmented)
        }.row()
    }
    @ViewBuilder func listen(_ sources: [Conversation.Part], _ label: some View) -> some View {
        if sources.count > 1 {
            Menu {
                ForEach(sources, id: \.recording) { part in
                    Button(part.file) { play(part) }
                }
            } label: { label }.buttonStyle(.borderedProminent).disabled(offline)
        } else if let first = sources.first {
            Button { play(first) } label: { label }.buttonStyle(.borderedProminent).disabled(offline)
        }
        #if os(iOS)
            OriginalDownload(sources: sources, offline: offline)
        #endif
    }
    func summary(_ item: Conversation) -> some View {
        Group {
            Section {
                if item.summary.insufficient {
                    Label("Too little reliable speech to summarize. Listen to the original to check what was said.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(Pal.warn)
                } else {
                    Text(item.summary.summary ?? "Waiting for a summary.").textSelection(.enabled)
                }
                if let count = item.summary.withheld, count > 0 {
                    Text("Uncertain segments excluded from the summary · \(count). All lines remain in Transcript.")
                        .font(.caption).foregroundStyle(Pal.warn)
                }
                if let windows = item.summary.windows, windows > 1 {
                    Text("Summarized in \(windows) parts.").font(.caption).foregroundStyle(Pal.muted)
                }
            }.row()
            ForEach(item.summary.sections) { section in
                Section {
                    ForEach(section.claims) { claim in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(claim.text).textSelection(.enabled)
                            if !claim.detail.isEmpty {
                                Text(claim.detail.joined(separator: " · ")).font(.caption).foregroundStyle(Pal.muted)
                            }
                            // Evidence: each chip plays the cited line in the original audio.
                            HStack {
                                ForEach(claim.refs, id: \.self) { ref in
                                    if let i = item.index(ref: ref) {
                                        Button {
                                            transcript = true
                                            play(item.parts[i])
                                        } label: {
                                            Label(clock(item.parts[i].start), systemImage: "play.fill").labelStyle(.tight)
                                                .font(.caption.weight(.semibold).monospacedDigit())
                                        }.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).disabled(offline)
                                            .accessibilityLabel("Play supporting transcript line \(i + 1) at " + clock(item.parts[i].start))
                                    }
                                }
                            }
                        }.padding(.vertical, 2)
                    }
                } header: { Heading(section.title) }.row()
            }
        }
    }
    func lines(_ item: Conversation) -> some View {
        let multiple = item.sources.count > 1
        let highlight = playback.active ?? item.index(of: marker)
        let voices = item.parts.reduce(into: [String]()) { if !$0.contains($1.who.joined()) { $0.append($1.who.joined()) } }
        return Section {
            ForEach(item.parts.indices, id: \.self) { i in
                let part = item.parts[i]
                Button {
                    play(part)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(part.who.isEmpty ? "Unidentified" : part.who.joined(separator: ", "))
                                .foregroundStyle(Pal.voices[(voices.firstIndex(of: part.who.joined()) ?? 0) % Pal.voices.count])
                            if part.uncertain != 0 {
                                Label("Uncertain", systemImage: "questionmark.circle").labelStyle(.tight).foregroundStyle(Pal.warn)
                            }
                            Spacer()
                            Text(multiple ? wall(part.local) + " · " + clock(part.start) : clock(part.start))
                                .monospacedDigit().foregroundStyle(Pal.muted)
                        }.font(.caption.weight(.semibold))
                        Text(part.text).foregroundStyle(Pal.ink)
                        // The original line always stays visible; a translation is added beneath when saved.
                        ForEach((part.translations ?? [:]).sorted { $0.key < $1.key }, id: \.key) { language, text in
                            Text(language.uppercased() + " · " + text).font(.callout).foregroundStyle(Pal.violet)
                        }
                    }.padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: Pal.touch, alignment: .leading)
                }.id(i).disabled(offline)
                    .contextMenu {
                        if i > 0 && !offline {
                            Button("Start a new conversation here", systemImage: "scissors") { change = .split(i) }
                        }
                    }
                    .listRowBackground(
                        highlight == i ? Pal.tint : Pal.surface)
                    .listRowSeparatorTint(Pal.line)
            }
        } footer: { Text("Touch a line to hear it. Hold a line to split the conversation there.") }
    }
    func manage(_ item: Conversation) -> some View {
        Group {
            Section {
                NavigationLink { AnalysisReview(source: item.id) } label: { RowLabel("Analyze with AI provider", "sparkles") }
                NavigationLink { VoiceList(scope: .recordings(item.sources.map(\.recording))) } label: {
                    RowLabel("Correct speakers", "person.2")
                }
                Button {
                    title = item.title
                    editing = true
                } label: { RowLabel("Edit title", "pencil") }
                if let previous = item.previous {
                    Button { change = .merge(previous) } label: {
                        RowLabel("Merge into the previous conversation", "arrow.triangle.merge")
                    }
                }
                Button { Task { await summarize() } } label: { RowLabel("Regenerate summary", "arrow.clockwise") }
                Button { change = .transcript } label: { RowLabel("Regenerate transcript", "text.badge.checkmark") }
            } header: { Heading("Manage") }
            if model.page?.trash_revision != nil {
                Section {
                    ForEach(item.sources, id: \.recording) { source in
                        DeleteSource(id: source.recording, name: source.file)
                    }
                } footer: { Text("Deleted items can be restored from the end of the Journal.") }
            }
        }.row().disabled(offline || saving)
    }
    var dialogText: String {
        switch change {
        case .split: return "Start a new conversation at this line? Original audio is not changed."
        case .merge: return "Merge this conversation into the one before it? It will be summarized again."
        case .transcript: return "Reprocess all original recordings? This may change other conversations and their boundaries."
        case nil: return ""
        }
    }
    func confirmLabel(_ change: Change) -> String {
        switch change {
        case .split: return "Split here"
        case .merge: return "Merge"
        case .transcript: return "Reprocess recordings"
        }
    }
    func load() async {
        do {
            (item, stamp) = try await model.library.load(
                Conversation.self, from: model.server, path: path, cacheOnly: model.online == false)
            if let item { playback.track(item.parts) }
            notice = nil
        } catch is CancellationError {
            return
        } catch is SessionExpired {
            try? await model.signOut()
        } catch let error as URLError where error.code == .notConnectedToInternet {
            notice = "This conversation isn’t saved on this iPhone. Reconnect to open it."
        } catch {
            item = nil
            notice = model.explain(error)
        }
    }
    func metadata(_ body: [String: Any]) async {
        if let t = body["title"] as? String, t.count > 120 {
            notice = "Use a title of 120 characters or fewer."
            return
        }
        await mutate { _ = try await model.server.get(EmptyReply.self, path + "/metadata", post: body) }
    }
    func summarize() async {
        await mutate { _ = try await model.server.get(EmptyReply.self, path + "/edit", query: ["action": "summary"], post: [:]) }
    }
    /// Split, merge and regeneration can change conversation IDs. Refetch the Journal, then leave.
    func run(_ change: Change) async {
        guard let item else { return }
        let server = model.server
        saving = true
        defer { saving = false }
        do {
            switch change {
            case .split(let i):
                _ = try await server.get(EmptyReply.self, path + "/edit", query: ["action": "split", "index": String(i)], post: [:])
            case .merge(let previous):
                _ = try await server.get(EmptyReply.self, path + "/edit", query: ["action": "merge", "previous": previous], post: [:])
            case .transcript:
                var done = 0
                do {
                    for part in item.sources {
                        guard server.scope == model.server.scope else { break }
                        _ = try await server.get(
                            OK.self, "/api/recordings/" + part.recording + "/retry", query: ["full": "true"], post: [:])
                        done += 1
                    }
                } catch {
                    notice = "Queued \(done). " + model.explain(error)
                    await model.refresh()
                    return
                }
            }
            model.revision += 1
            await model.refresh()
            dismiss()
        } catch {
            notice = model.explain(error)
            await model.refresh()
        }
    }
    func mutate(_ work: () async throws -> Void) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await work()
            model.revision += 1
            await model.refresh()
        } catch { notice = model.explain(error) }
    }
}
struct EmptyReply: Decodable {}

/// Speaker review. Voice suggestions are prompts to listen and confirm, never names inferred from words.
struct VoiceList: View {
    enum Scope {
        case unidentified, suggestions, recordings([String])
        var sources: [String] { if case .recordings(let r) = self { return r }; return [] }
    }
    @EnvironmentObject var model: Model
    let scope: Scope
    @StateObject private var playback = Playback()
    @State private var voices = [Voice]()
    @State private var offset = 0
    @State private var more = false
    @State private var notice: String?
    @State private var newName = ""
    @State private var adding: Voice?
    @State private var loading = false
    var title: String {
        switch scope {
        case .unidentified: return "Unidentified speakers"
        case .suggestions: return "Suggested matches"
        case .recordings: return "Correct speakers"
        }
    }
    func keep(_ v: Voice) -> Bool {
        switch scope {
        case .unidentified: return v.person == nil
        case .suggestions: return v.person == nil && v.suggestion != nil
        case .recordings: return true
        }
    }
    var body: some View {
        List {
            if !scope.sources.isEmpty {
                Text("Corrections apply to this speaker throughout the original recording.").font(.caption)
                    .foregroundStyle(Pal.muted).row()
            }
            if let notice { Text(notice).foregroundStyle(Pal.warn).row() }
            if loading { ProgressView().row() }
            if voices.isEmpty && !loading && notice == nil { Text("No speakers to review.").foregroundStyle(Pal.muted).row() }
            ForEach(voices) { v in
                Section(v.name) {
                    Text(v.label + " · " + (v.person?.name ?? "Unidentified")).font(.headline)
                    if let start = v.start, let end = v.end {
                        Button("Play sample · " + clock(start), systemImage: "play.circle") {
                            Task { await playback.play(model.server, v.recording_id, start, min(start + 12, end)) }
                        }
                    } else {
                        Text("No isolated sample available").foregroundStyle(Pal.muted)
                    }
                    if let match = v.suggestion {
                        Text("Listen first. Is this \(match.name)?").font(.caption).foregroundStyle(Pal.muted)
                        Button("Confirm " + match.name) { apply(v, "assign", match.id) }
                        Button("Not " + match.name) { apply(v, "reject", match.id) }
                    }
                    Menu("Assign speaker") {
                        ForEach(model.people) { person in
                            Button(person.name) { apply(v, "assign", person.id) }
                        }
                        Button("New person…") {
                            newName = ""
                            adding = v
                        }
                        if v.person != nil { Button("Remove assignment", role: .destructive) { apply(v, "unassign", "") } }
                    }
                }.row()
            }
            if more { Button("Load more") { Task { await load(true) } }.row() }
        }.screen().navigationTitle(title).task(id: model.revision) { await load(false) }
            .refreshable { await load(false) }.playerBar(playback)
            .alert(
                "Name this speaker",
                isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } })
            ) {
                TextField("Name", text: $newName)
                Button("Save") { if let v = adding { apply(v, "assign", "", newName) } }
                Button("Cancel", role: .cancel) {}
            }
    }
    /// The server pages by recording (30 at a time), so filtering keeps paging until something qualifies.
    func load(_ append: Bool) async {
        loading = true
        notice = nil
        defer { loading = false }
        if !append {
            voices = []
            offset = 0
        }
        do {
            for source in scope.sources.isEmpty ? [""] : scope.sources {
                var found = 0
                var next = true
                while next && found == 0 {
                    let page = try await model.server.get(
                        Voices.self, "/api/voices",
                        query: ["recording": source, "offset": String(source.isEmpty ? offset : 0)])
                    try Task.checkCancellation()
                    let kept = page.items.filter(keep)
                    voices += kept
                    found = kept.count
                    // Only the library-wide list pages; a single recording is one page.
                    next = page.more && source.isEmpty
                    if source.isEmpty {
                        offset += 30
                        more = page.more
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch { notice = model.explain(error) }
    }
    func apply(_ v: Voice, _ action: String, _ person: String, _ name: String = "") {
        Task {
            do {
                var body: [String: Any] = ["diarization_run_id": v.diarization_run_id, "speaker_id": v.speaker_id]
                if action != "unassign" {
                    if person.isEmpty { body["name"] = name } else { body["person_id"] = person }
                }
                _ = try await model.server.get(EmptyReply.self, "/api/people/" + action, post: body)
                await model.refresh()
                model.revision += 1
            } catch { notice = model.explain(error) }
        }
    }
}
