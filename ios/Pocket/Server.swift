import CryptoKit
import Foundation
import Security

struct Page: Decodable {
    let days: [Day], more: Bool, processing: Int, timezone: String
}
struct Day: Decodable, Identifiable {
    var id: String { date }
    let date: String, overview: String?, pending: Int, items: [Entry], actions: [Action]
    struct Action: Decodable {
        let kind, text: String
        var owner: String?, due: String?
        enum CodingKeys: CodingKey { case kind, text, owner, due }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(String.self, forKey: .kind)
            text = (try? c.decode(String.self, forKey: .text)) ?? ""
            owner = try? c.decode(String.self, forKey: .owner)
            due = try? c.decode(String.self, forKey: .due)
        }
    }
}
struct Entry: Decodable, Identifiable {
    let id, title, start, status, summary: String
    let people: [String], duration: Double?
}
struct Conversation: Decodable {
    let title, status: String, parts: [Part], summary: Overview
    struct Overview: Decodable { let summary: String? }
    struct Part: Decodable {
        let recording, file, text, local: String, start: Double, end: Double?, speakers: [String],
            uncertain: Int
    }
    var sources: [Part] {
        var known = Set<String>()
        return parts.filter { known.insert($0.recording).inserted }
    }
}
struct Person: Decodable, Identifiable, Hashable {
    let id, name: String
    let samples: [Sample]?
    struct Sample: Decodable, Identifiable, Hashable {
        let id, recording_id: String, start: Double?, end: Double?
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

struct Offline {
    let namespace: String
    var folder: URL { Files.root.appendingPathComponent("Library-" + namespace) }
    var name: String { "cache-" + namespace }
    func clear() throws {
        try Vault.set(name, "")
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }
    func key(create: Bool) throws -> SymmetricKey {
        if let bytes = Data(base64Encoded: Vault.get(name)), bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard create else { throw Problem("No offline copy.") }
        let key = SymmetricKey(size: .bits256)
        try Vault.set(name, key.withUnsafeBytes { Data($0).base64EncodedString() })
        return key
    }
    func save(_ data: Data, path: String) throws {
        let dir = try Files.directory(folder.lastPathComponent)
        let file = dir.appendingPathComponent(Data(path.utf8).sha)
        let box = try AES.GCM.seal(data, using: key(create: true), authenticating: Data(path.utf8))
        guard let bytes = box.combined else { throw Problem.invalid }
        try Files.write(bytes, to: file)
        let entries = try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
        let sorted = entries.sorted { modified($0) > modified($1) }
        for old in sorted.dropFirst(40) { try FileManager.default.removeItem(at: old) }
    }
    func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
    }
    func read(_ path: String) throws -> (Data, Date) {
        let file = folder.appendingPathComponent(Data(path.utf8).sha)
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
        case 409: throw Problem("Work in progress. Refresh and retry.")
        default: throw Problem("Server returned HTTP \(h.statusCode).")
        }
    }
    func login(_ user: String, _ password: String) async throws {
        let r = try request("/api/session", body: ["username": user, "password": password, "remember": true])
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
        _ = try check(response)
        return try JSONDecoder().decode(type, from: data)
    }
    func library<T: Decodable>(_ type: T.Type, _ path: String) async throws -> (T, Date?) {
        let r = try request(path)
        let session = token
        do {
            let (data, response) = try await Self.network.data(for: r)
            _ = try check(response)
            let value = try JSONDecoder().decode(type, from: data)
            guard token == session else { throw CancellationError() }
            try cache.save(data, path: path)
            return (value, nil)
        } catch let error as URLError where error.code != .cancelled {
            guard token == session, let (bytes, date) = try? cache.read(path) else { throw error }
            return (try JSONDecoder().decode(type, from: bytes), date)
        }
    }
}

struct Matches: Decodable {
    let results: [Hit], more: Bool
    struct Hit: Decodable {
        let kind, target, day, title, snippet: String
        var excerpt: String {
            String(snippet.filter { !$0.isNewline && !$0.unicodeScalars.contains(where: { $0.value < 3 }) })
        }
    }
}
