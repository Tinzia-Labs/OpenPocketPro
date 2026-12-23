import Foundation

/// Task or memory from GET /api/organizer. Write the whole object back to POST /api/entries.
struct Item: Codable, Identifiable, Hashable {
    let id, kind: String
    var text, state, priority, category: String
    var due, owner, person: String?
    let updated: Double
    let sources: [Source]
    struct Source: Codable, Hashable {
        let conversation, recording, ref, stated_due: String?
        let start: Double?
        let active: Int?
        /// Inactive citations point at a conversation that has since changed. Use the recording.
        var live: Bool { (active ?? 0) != 0 && conversation != nil }
        var marker: Marker? { Marker(recording, start) }
    }
    enum CodingKeys: CodingKey { case id, kind, text, state, priority, category, due, owner, person, updated, sources }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        text = try c.decode(String.self, forKey: .text)
        state = (try? c.decode(String.self, forKey: .state)) ?? "suggested"
        priority = (try? c.decode(String.self, forKey: .priority)) ?? "normal"
        category = (try? c.decode(String.self, forKey: .category)) ?? "personal"
        due = try? c.decode(String.self, forKey: .due)
        owner = try? c.decode(String.self, forKey: .owner)
        person = try? c.decode(String.self, forKey: .person)
        updated = (try? c.decode(Double.self, forKey: .updated)) ?? 0
        sources = (try? c.decode([Source].self, forKey: .sources)) ?? []
    }
    init(kind: String, text: String, category: String) {
        id = ""
        self.kind = kind
        self.text = text
        state = "accepted"
        priority = "normal"
        self.category = category
        updated = 0
        sources = []
    }
    /// A reported deadline is evidence only until the owner sets one.
    var reportedDue: String? { due == nil ? sources.compactMap(\.stated_due).first { !$0.isEmpty } : nil }
    var body: [String: Any] {
        var out: [String: Any] = [
            "kind": kind, "text": text, "state": state, "priority": priority, "category": category,
            "due": due ?? NSNull(), "owner": (owner?.isEmpty ?? true) ? NSNull() : owner!,
            "person": person ?? NSNull(),
        ]
        if !id.isEmpty { out["id"] = id }
        return out
    }
}
struct Organizer: Decodable {
    let items: [Item], reviews: [Review], relationships: [String: String]
    struct Review: Decodable, Identifiable {
        let recording, run, speaker, name, person: String
        var id: String { run + speaker }
    }
    var tasks: [Item] { items.filter { $0.kind == "task" } }
    var memories: [Item] { items.filter { $0.kind == "memory" } }
}
/// A read-only view of the server's tasks. A task can cite several lines or several days.
struct FollowUp {
    let conversation: String?
    let marker: Marker?
    let text: String
    let labels: [String]

    static func rows(for day: Day, organizer: Organizer?) -> [FollowUp] {
        guard let organizer else {
            // Older offline copies may have a timeline but no organizer.
            return day.reminders.map { action in
                FollowUp(conversation: action.id, marker: nil, text: action.text,
                    labels: [action.kind == "commitments" ? "Commitment" : "Action", action.owner,
                             action.due.map { "Reported due " + $0 }].compactMap { $0 }.filter { !$0.isEmpty })
            }
        }
        let conversations = Set(day.items.map(\.id))
        return organizer.tasks.compactMap { task in
            guard ["accepted", "suggested", "waiting"].contains(task.state),
                let source = task.sources.first(where: {
                    $0.live && conversations.contains($0.conversation ?? "")
                })
            else { return nil }
            let reported = source.stated_due.flatMap { $0.isEmpty ? nil : "Reported due " + $0 }
            let labels = [task.state == "accepted" ? "Open" : task.state.capitalized,
                          task.priority == "high" ? "High priority" : nil, task.owner,
                          task.due.map { "Due " + $0 } ?? reported]
            return FollowUp(conversation: source.conversation, marker: source.marker, text: task.text,
                labels: labels.compactMap { $0 }.filter { !$0.isEmpty })
        }
    }
}

struct Saved: Decodable { let id: String }
struct Prefs: Decodable { let appearance: String }
struct GatewayAck: Decodable { let preference: String? }

struct SystemInfo: Decodable {
    let timezone: String?, retention: String?, worker: String?
    let recordings: Int?, audio_bytes: Int?
    let languages: [String]
    enum CodingKeys: CodingKey { case timezone, retention, worker, recordings, audio_bytes, languages }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timezone = try? c.decode(String.self, forKey: .timezone)
        retention = try? c.decode(String.self, forKey: .retention)
        worker = try? c.decode(String.self, forKey: .worker)
        recordings = try? c.decode(Int.self, forKey: .recordings)
        audio_bytes = try? c.decode(Int.self, forKey: .audio_bytes)
        languages = (try? c.decode([String].self, forKey: .languages)) ?? []
    }
}
struct Account: Decodable {
    let username: String
    let upload_keys: [Key]
    struct Key: Decodable, Identifiable {
        let id, name, prefix: String
        let revoked: Double?
    }
}
/// GET /api/processing. Unknown values stay nil and are shown as unreported.
struct Board: Decodable {
    struct Models: Decodable { let stt, llm: String? }
    struct Job: Decodable, Identifiable, Equatable {
        let id, status: String
        let name, title, error: String?
        let diagnostic, retry_target, summary_mode, speakers, speaker_error, job: String?
        let has_transcript: Bool?
        let attempts: Int?
        let retry_at: Double?
        var busy: Bool { !["failed", "ready"].contains(status) || speakers == "running" }
        var stage: String { speakers == "running" ? "Analyzing speakers" : status.capitalized }
        var needsAttention: Bool { status != "ready" || diagnostic != nil || speakers == "failed" || busy }
        var label: String { name ?? title ?? id }
    }
    struct Gateway: Decodable, Identifiable {
        let id, name: String
        let status, transport, firmware, preference, applied, last_error: String?
        let updated, last_sync, battery, pending, device_seen, failures, used_mb, total_mb: Double?
    }
    let models: Models?
    let recordings: [Job], conversations: [Job], gateways: [Gateway]
    enum CodingKeys: CodingKey { case models, recordings, conversations, gateways }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = try? c.decode(Models.self, forKey: .models)
        recordings = try c.decode([Job].self, forKey: .recordings)
        conversations = try c.decode([Job].self, forKey: .conversations)
        gateways = (try? c.decode([Gateway].self, forKey: .gateways)) ?? []
    }
    struct Retry: Identifiable, Equatable {
        let job: Job
        let path, title: String
        let query: [String: String]
        var id: String { path }
    }
    // Never infer a full retry from an unfamiliar or incomplete server response.
    func recordingRetry(_ r: Job) -> Retry? {
        guard r.status == "failed", !r.busy, let mode = r.summary_mode,
            let retained = r.has_transcript, r.retry_target == (retained ? "summary" : "full")
        else { return nil }
        var query = ["mode": mode, "full": String(!retained)]
        var title = retained ? "Retry summary only" : "Retry from original audio"
        if r.job == "transcript" {
            guard !retained else { return nil }
            query["transcript_only"] = "true"
            title = "Retry transcription only"
        }
        return Retry(job: r, path: "/api/recordings/" + r.id + "/retry", title: title, query: query)
    }
    var retries: [Retry] { recordings.compactMap(recordingRetry) }
    var issues: [Job] { recordings.filter(\.needsAttention) }
    var active: Bool { recordings.contains(where: \.busy) || conversations.contains(where: \.busy) }
}

extension String {
    /// Search snippets mark hits with U+0001 and U+0002. Never parsed as markup.
    var highlighted: AttributedString {
        var out = AttributedString()
        var on = false
        var run = ""
        func flush() {
            guard !run.isEmpty else { return }
            var piece = AttributedString(run)
            if on { piece.inlinePresentationIntent = .stronglyEmphasized }
            out += piece
            run = ""
        }
        for ch in self.map({ $0.isNewline ? " " : $0 }) {
            if ch == "\u{1}" { flush(); on = true } else if ch == "\u{2}" { flush(); on = false } else { run.append(ch) }
        }
        flush()
        return out
    }
}

extension Item {
    // Source links may be rebuilt separately. Compare every field replaced by POST /entries.
    func matches(_ other: Item) -> Bool {
        id == other.id && kind == other.kind && text == other.text && state == other.state
            && priority == other.priority && category == other.category && due == other.due
            && (owner ?? "") == (other.owner ?? "") && person == other.person
    }
}

struct PendingEdit: Codable, Identifiable, Equatable {
    let original, desired: Item
    var id: String { original.id }
    enum Status { case unchanged, applied, conflicting, unavailable }
    func status(_ current: Item?) -> Status {
        guard let current, current.id == id, current.kind == original.kind else { return .unavailable }
        if current.matches(desired) { return .applied }
        return current.updated == original.updated && current.matches(original) ? .unchanged : .conflicting
    }
}

/// Separate from both the rotating read cache and Pocket's receipt ledger.
struct EditQueue {
    let storage: Offline
    private let path = "pending-edits-v1"
    func load() throws -> [PendingEdit] {
        guard FileManager.default.fileExists(atPath: storage.file(path).path) else { return [] }
        return try JSONDecoder().decode([PendingEdit].self, from: storage.read(path).0)
    }
    func write(_ edits: [PendingEdit]) throws {
        if edits.isEmpty { try storage.remove(path) }
        else { try storage.save(JSONEncoder().encode(edits), path: path) }
    }
    func insert(_ change: PendingEdit) throws -> [PendingEdit] {
        var edits = try load()
        guard !change.id.isEmpty, change.id == change.desired.id, change.original.kind == change.desired.kind,
              !edits.contains(where: { $0.id == change.id })
        else { throw Problem("Review the pending edit before making another change.") }
        edits.append(change)
        try write(edits)
        return edits
    }
    func reconcile(_ items: [Item]) throws -> [PendingEdit] {
        let edits = try load()
        let pending = edits.filter { edit in edit.status(items.first { $0.id == edit.id }) != .applied }
        if pending.count != edits.count { try write(pending) }
        return pending
    }
}
