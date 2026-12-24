import Combine
import CryptoKit
import Foundation
import Security

struct Page: Decodable {
    let trash_revision: Int?
    let days: [Day], more: Bool, processing: Int, failed: Int?, timezone: String
}
struct Day: Decodable, Identifiable {
    var id: String { date }
    let date: String, pending: Int, items: [Entry]
    let overview: String?, last: String?
    let digest: [Digest]?, actions: [Action]?
    struct Digest: Decodable, Identifiable { let id, title: String, text: String? }
    /// Commitments and suggestions the summaries cited for this local day. Decisions are facts, not follow-ups.
    var reminders: [Action] { (actions ?? []).filter { $0.kind != "decisions" && !$0.text.isEmpty } }
    struct Action: Decodable {
        let kind, text: String
        let id: String?
        var owner: String?, due: String?
        enum CodingKeys: CodingKey { case kind, text, owner, due, id }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id)
            kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
            text = (try? c.decode(String.self, forKey: .text)) ?? ""
            owner = try? c.decode(String.self, forKey: .owner)
            due = try? c.decode(String.self, forKey: .due)
        }
    }
}
struct Entry: Decodable, Identifiable {
    let id, title, start, status, summary: String
    let people: [String], duration: Double?
    let marked: Bool?, previous: String?, files: Int?
}
struct Conversation: Decodable {
    let id, start: String
    let title, status: String, parts: [Part], summary: Summary
    let marked: Bool?, previous: String?, error: String?
    struct Part: Decodable {
        let recording, file, text, local: String, start: Double, end: Double?, speakers: [String],
            uncertain: Int
        let people: [String]?, translations: [String: String]?, source: String?, ordinal: Int?, epoch: Double?
        /// Confirmed names win over diarization labels. A voice suggestion is never a name.
        var who: [String] {
            // An overlapping turn may contain both a confirmed name and an unknown speaker.
            guard let people, !people.isEmpty, people.count >= speakers.count else { return speakers }
            return people
        }
    }
    func index(of marker: Marker?) -> Int? {
        guard let marker else { return nil }
        return parts.firstIndex { $0.recording == marker.recording && $0.start == marker.start }
    }
    /// "S3" is the third line of this result, not a source ordinal.
    func index(ref: String) -> Int? {
        guard let n = Int(ref.drop { !$0.isNumber }), parts.indices.contains(n - 1) else { return nil }
        return n - 1
    }
    var sources: [Part] {
        var known = Set<String>()
        return parts.filter { known.insert($0.recording).inserted }
    }
    /// Same rule as the timeline: unknown when any part lacks an end time.
    var duration: Double? {
        guard let first = parts.first?.epoch, parts.allSatisfy({ $0.end != nil && $0.epoch != nil }) else { return nil }
        return parts.map { ($0.epoch ?? 0) + ($0.end ?? 0) - $0.start }.max().map { $0 - first }
    }
}
/// Cited summary. Only the documented sections are read; anything else is ignored.
struct Summary: Decodable {
    let summary: String?
    let insufficient: Bool
    let withheld, windows: Int?
    let sections: [Section]
    struct Claim: Identifiable {
        let id = UUID()
        let text: String
        let detail: [String]
        let refs: [String]
    }
    struct Section: Identifiable {
        var id: String { title }
        let title: String
        let claims: [Claim]
    }
    static let fields: [(String, String, String)] = [
        ("participants", "Participants", "name"), ("important_facts", "Important facts", "fact"),
        ("decisions", "Decisions", "decision"), ("commitments", "Commitments", "commitment"),
        ("action_items", "Suggested actions", "action"),
        ("dates_and_deadlines", "Dates and deadlines", "date_or_deadline"),
        ("open_questions", "Open questions", "question"),
    ]
    struct Loose: Decodable {
        var text = [String: String]()
        var refs = [String]()
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            for key in c.allKeys {
                if key.stringValue == "segment_ids" {
                    refs = (try? c.decode([String].self, forKey: key)) ?? []
                } else if let value = try? c.decode(String.self, forKey: key) {
                    text[key.stringValue] = value
                }
            }
        }
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        summary = try? c.decode(String.self, forKey: AnyKey("summary"))
        insufficient = (try? c.decode(String.self, forKey: AnyKey("outcome"))) == "insufficient_evidence"
        withheld = try? c.decode(Int.self, forKey: AnyKey("withheld_segments"))
        windows = try? c.decode(Int.self, forKey: AnyKey("summary_windows"))
        if insufficient { sections = []; return }
        sections = Self.fields.compactMap { field, title, main in
            guard let items = try? c.decode([Loose].self, forKey: AnyKey(field)) else { return nil }
            let claims = items.compactMap { item -> Claim? in
                guard let text = item.text[main], !text.isEmpty else { return nil }
                var detail = [String]()
                if let owner = item.text["owner"], !owner.isEmpty { detail.append("Owner: " + owner) }
                if let due = item.text["due"], !due.isEmpty { detail.append("Reported due: " + due) }
                if let context = item.text["context"], !context.isEmpty { detail.append(context) }
                if item.text["kind"] == "suggestion" { detail.append("Suggested") }
                return Claim(text: text, detail: detail, refs: item.refs)
            }
            return claims.isEmpty ? nil : Section(title: title, claims: claims)
        }
    }
}
struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
struct Marker: Hashable {
    let recording: String
    let start: Double
    init?(_ recording: String?, _ start: Double?) {
        guard let recording, let start, start.isFinite, start >= 0 else { return nil }
        self.recording = recording
        self.start = start
    }
}

struct Person: Decodable, Identifiable, Hashable {
    let id, name: String
    let samples: [Sample]?
    let sample_count: Int?
    struct Sample: Decodable, Identifiable, Hashable {
        let id, recording_id: String, start: Double?, end: Double?
        let recording_name: String?
    }
}
struct Voices: Decodable { let items: [Voice], more: Bool }
struct Voice: Decodable, Identifiable {
    let diarization_run_id, recording_id, speaker_id, name: String
    let person, suggestion: Person?
    let start, end: Double?
    var id: String { diarization_run_id + speaker_id }
    var label: String { "Speaker " + String((Int(speaker_id.split(separator: "_").last ?? "") ?? 0) + 1) }
}
struct Processing: Decodable {
    struct Job: Decodable { let status: String }
    let recordings, conversations: [Job]
    func failureCount(pending: Int) -> Int? {
        let unfinished = recordings.filter { $0.status != "ready" }
        guard unfinished.count == pending else { return nil }
        return unfinished.filter { $0.status == "failed" }.count
    }
}
struct Receipt: Decodable { let id: String }
struct NewKey: Decodable { let key: String }
struct OK: Decodable { let ok: Bool }

enum Vault {
    static func query(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.tinzia.openpocketpro", kSecAttrAccount as String: name,
        ]
    }
    static func get(_ name: String) -> String {
        var q = query(name)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let bytes = item as? Data else {
            return ""
        }
        return String(decoding: bytes, as: UTF8.self)
    }
    static func set(_ name: String, _ value: String) throws {
        var q = query(name)
        if value.isEmpty {
            let code = SecItemDelete(q as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else {
                throw Problem("Unlock the phone to clear credentials.")
            }
            return
        }
        let fields =
            [
                kSecValueData as String: Data(value.utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ] as [String: Any]
        var result = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            q.merge(fields) { _, v in v }
            result = SecItemAdd(q as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw Problem("Unlock the phone to save credentials.") }
    }
}

enum Files {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("Pocket")
    static func directory(_ name: String) throws -> URL {
        var folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        return folder
    }
    static func write(_ data: Data, to file: URL) throws {
        #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
            try data.write(to: file, options: .atomic)
        #endif
    }
}

struct Recent: Codable, Identifiable {
    let id, title, start: String
    var path: String { "/api/conversations/" + id }
}

// The index is encrypted like the responses. Never put names or titles in filenames.
struct Offline {
    let namespace: String
    let root: URL
    let secret: () -> String
    let store: (String) throws -> Void
    init(namespace: String, root: URL = Files.root, readKey: (() -> String)? = nil,
         writeKey: ((String) throws -> Void)? = nil) {
        self.namespace = namespace
        self.root = root
        self.secret = readKey ?? { Vault.get("cache-" + namespace) }
        self.store = writeKey ?? { try Vault.set("cache-" + namespace, $0) }
    }
    var folder: URL { root.appendingPathComponent("Library-" + namespace) }
    private static let catalog = "recent-v1"
    private static let limit = 39
    /// Library-wide reads kept for offline use. Conversations rotate through `limit`.
    static let pinned = ["/api/timeline", "/api/organizer", "/api/people", "/api/preferences", "/api/system", "draft-owner"]
    func file(_ path: String) -> URL { folder.appendingPathComponent(Data(path.utf8).sha) }
    func recent() -> [Recent] {
        guard let (bytes, _) = try? read(Self.catalog),
              let entries = try? JSONDecoder().decode([Recent].self, from: bytes) else { return [] }
        return entries.filter { FileManager.default.fileExists(atPath: file($0.path).path) }
    }
    func clear() throws {
        try store("")
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }
    func key(create: Bool) throws -> SymmetricKey {
        if let bytes = Data(base64Encoded: secret()), bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard create else { throw Problem("No offline copy.") }
        let key = SymmetricKey(size: .bits256)
        try store(key.withUnsafeBytes { Data($0).base64EncodedString() })
        return key
    }
    private func write(_ data: Data, path: String) throws {
        let box = try AES.GCM.seal(data, using: key(create: true), authenticating: Data(path.utf8))
        guard let bytes = box.combined else { throw Problem.invalid }
        #if os(iOS)
            try bytes.write(to: file(path), options: [.atomic, .completeFileProtection])
        #else
            try Files.write(bytes, to: file(path))
        #endif
    }
    func save(_ data: Data, path: String, detail: Conversation? = nil) throws {
        var dir = folder
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try dir.setResourceValues(flags)
        try write(data, path: path)
        guard let detail else { return }
        let entry = Recent(id: detail.id, title: detail.title, start: detail.start)
        var items = recent().filter { $0.id != entry.id }
        items.insert(entry, at: 0)
        let retained = Array(items.prefix(Self.limit))
        try write(JSONEncoder().encode(retained), path: Self.catalog)
        let keep = Set((retained.map(\.path) + [Self.catalog] + Self.pinned).map { file($0).lastPathComponent })
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where !keep.contains(name) {
            try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }
    func remove(_ path: String) throws {
        if FileManager.default.fileExists(atPath: file(path).path) {
            try FileManager.default.removeItem(at: file(path))
        }
    }
    func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
    }
    func read(_ path: String) throws -> (Data, Date) {
        let file = file(path)
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        return (
            try AES.GCM.open(box, using: key(create: false), authenticating: Data(path.utf8)), modified(file)
        )
    }
}

class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}
struct SessionExpired: Error {}

struct Server {
    static let standard = "https://pocket.tinzia.com"
    static let network: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 18
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()
    let url: URL
    init(_ string: String) throws {
        guard var c = URLComponents(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
            c.scheme == "https", let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
            c.query == nil, c.fragment == nil, ["", "/"].contains(c.path)
        else { throw Problem("Enter an HTTPS server origin without a path or credentials.") }
        c.path = ""
        guard let url = c.url else { throw Problem("Check the server URL.") }
        self.url = url
    }
    var scope: String { Data(url.absoluteString.utf8).sha }
    var token: String { Vault.get("session-" + scope) }
    var upload: String { Vault.get("upload-" + scope) }
    var cache: Offline { Offline(namespace: scope) }
    func request(
        _ path: String, query: [String: String] = [:], body: [String: Any]? = nil, gateway: Bool = false
    ) throws -> URLRequest {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        c.path = path
        if !query.isEmpty {
            c.queryItems = query.sorted { $0.key < $1.key }.map {
                URLQueryItem(name: $0.key, value: $0.value)
            }
        }
        guard let target = c.url else { throw Problem("Invalid request.") }
        var r = URLRequest(url: target)
        r.httpShouldHandleCookies = false
        if let body {
            r.httpMethod = "POST"
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("1", forHTTPHeaderField: "X-Pocket")
        }
        if gateway {
            guard !upload.isEmpty else { throw Problem("Add a dedicated gateway key in Settings.") }
            r.setValue("Bearer " + upload, forHTTPHeaderField: "Authorization")
        } else if path != "/api/session" && path != "/healthz" {
            guard !token.isEmpty else { throw Problem("Sign in under Settings to open your library.") }
            r.setValue("__Host-pocket=" + token, forHTTPHeaderField: "Cookie")
        }
        return r
    }
    func check(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let h = response as? HTTPURLResponse else { throw Problem("Check the server address.") }
        switch h.statusCode {
        case 200..<300: return h
        case 401: throw Problem("Credential rejected. Sign in or replace your upload key.")
        case 404: throw Problem("Unavailable. Refresh the timeline or check the server version.")
        case 409: throw Problem("This changed or is busy. Refresh and try again.")
        default: throw Problem("Server returned HTTP \(h.statusCode).")
        }
    }
    func login(_ user: String, _ password: String, remember: Bool = true) async throws {
        let r = try request("/api/session", body: ["username": user, "password": password, "remember": remember])
        let (_, response) = try await Self.network.data(for: r)
        let h = try check(response)
        guard let header = h.value(forHTTPHeaderField: "Set-Cookie"),
            let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: url).first(
                where: { $0.name == "__Host-pocket" && $0.isSecure })
        else { throw Problem("The server did not return a secure session.") }
        try Vault.set("session-" + scope, cookie.value)
    }
    func get<T: Decodable>(
        _ type: T.Type, _ path: String, query: [String: String] = [:], post: [String: Any]? = nil,
        gateway: Bool = false
    ) async throws -> T {
        let request = try request(path, query: query, body: post, gateway: gateway)
        let (data, response) = try await Self.network.data(for: request)
        if !gateway, (response as? HTTPURLResponse)?.statusCode == 401 { throw SessionExpired() }
        _ = try check(response)
        return try JSONDecoder().decode(type, from: data)
    }
}

// Serialize cache commits with sign-out and clearing. A late response must never
// repopulate a cleared library, including when the server URL remains unchanged.
@MainActor final class LibraryStore: ObservableObject {
    @Published private(set) var recent = [Recent]()
    @Published private(set) var warning: String?
    private(set) var generation = UUID()
    func reset(_ server: Server, signedIn: Bool) {
        generation = UUID()
        recent = signedIn ? server.cache.recent() : []
        warning = nil
    }
    func clear(_ server: Server) throws {
        reset(server, signedIn: false)
        try server.cache.clear()
    }
    func load<T: Decodable>(
        _ type: T.Type, from server: Server, path: String, cacheOnly: Bool = false
    ) async throws -> (T, Date?) {
        let ticket = generation
        let session = server.token
        let cache = server.cache
        guard !session.isEmpty else { throw SessionExpired() }
        if cacheOnly {
            // Already offline: read the encrypted copy without waiting on a network timeout.
            guard let (bytes, date) = try? cache.read(path) else { throw URLError(.notConnectedToInternet) }
            return (try JSONDecoder().decode(type, from: bytes), date)
        }
        let request = try server.request(path)
        func validate() throws {
            try Task.checkCancellation()
            guard ticket == generation, server.token == session else { throw CancellationError() }
        }
        do {
            let (data, response) = try await Server.network.data(for: request)
            try validate()
            if (response as? HTTPURLResponse)?.statusCode == 401 { throw SessionExpired() }
            if (response as? HTTPURLResponse)?.statusCode == 404 && path.hasPrefix("/api/conversations/") {
                try? cache.remove(path)
                recent = cache.recent()
            }
            _ = try server.check(response)
            let value = try JSONDecoder().decode(type, from: data)
            do {
                let detail = value as? Conversation
                try cache.save(data, path: path, detail: detail)
                if detail != nil { recent = cache.recent() }
                warning = nil
            } catch {
                warning = "Couldn’t save this offline copy. Check available space and unlock the phone."
            }
            return (value, nil)
        } catch let error as URLError where error.code != .cancelled {
            try validate()
            guard let (bytes, date) = try? cache.read(path) else { throw error }
            return (try JSONDecoder().decode(type, from: bytes), date)
        }
    }
}

struct Matches: Decodable {
    let results: [Hit], more: Bool
    struct Hit: Decodable {
        let kind, target, day, title, snippet: String
        let recording: String?, start: Double?
        /// Any hit with a recording and start can play the original there. A missing time has no fallback.
        var marker: Marker? { Marker(recording, start) }
        var excerpt: String {
            String(snippet.filter { !$0.isNewline && !$0.unicodeScalars.contains(where: { $0.value < 3 }) })
        }
    }
}
