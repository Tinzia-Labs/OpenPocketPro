import Combine
import Foundation

#if os(iOS)
    import UIKit
#endif

final class TransferDelegate: NoRedirect, URLSessionDataDelegate, @unchecked Sendable {
    // All callbacks run on the main operation queue, including restored background events.
    private var replies = [Int: Data]()
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if (replies[dataTask.taskIdentifier]?.count ?? 0) < 8192 {
            replies[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData sent: Int64, totalBytesSent total: Int64,
        totalBytesExpectedToSend expected: Int64
    ) {
        guard expected > 0 else { return }
        MainActor.assumeIsolated { Uploads.shared.progress = Double(total) / Double(expected) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let data = replies.removeValue(forKey: task.taskIdentifier) ?? Data()
        guard let file = task.taskDescription else { return }
        MainActor.assumeIsolated {
            Uploads.shared.complete(file, response: task.response, data: data, failed: error != nil)
        }
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            let done = Uploads.shared.finished
            Uploads.shared.finished = nil
            done?()
        }
    }
}
#if os(iOS)
    final class AppDelegate: NSObject, UIApplicationDelegate {
        func application(
            _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
            completionHandler: @escaping () -> Void
        ) {
            Uploads.shared.finished = completionHandler
            _ = Uploads.shared.background
        }
    }
#endif

@MainActor final class Uploads: ObservableObject {
    static let shared = Uploads()
    @Published private(set) var ledger = Ledger()
    @Published var progress: Double?
    @Published var warning: String?
    @Published var failures = 0
    var finished: (() -> Void)?
    var onChange: (() -> Void)?
    private var loaded = false
    private var starting = false
    private var active: String?
    private var retryAt = Date.distantPast
    private(set) var server = try! Server(Server.standard)
    lazy var background: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.tinzia.pocket.uploads")
        #if os(iOS)
            config.sessionSendsLaunchEvents = true
        #endif
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: config, delegate: TransferDelegate(), delegateQueue: .main)
    }()
    lazy var foreground = URLSession(
        configuration: .ephemeral, delegate: TransferDelegate(), delegateQueue: .main)
    var folder: URL { get throws { try Files.directory("Outbox-" + server.scope) } }
    func configure(_ target: Server) throws {
        if loaded && server.scope == target.scope { return }
        guard active == nil, !starting, ledger.pending.isEmpty else {
            throw Problem("Finish pending uploads before switching servers.")
        }
        server = target
        loaded = false
        let url = try folder.appendingPathComponent("ledger.json")
        ledger =
            FileManager.default.fileExists(atPath: url.path)
            ? try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: url)) : Ledger()
        loaded = true
        _ = background
    }
    func persist(_ next: Ledger) throws {
        guard loaded else { throw Problem("Unlock the phone to access the queue.") }
        try Files.write(JSONEncoder().encode(next), to: folder.appendingPathComponent("ledger.json"))
        ledger = next
    }
    func recordEmptySync() throws {
        var next = ledger
        next.last = Date()
        try persist(next)
    }
    func enqueue(_ bytes: Data, file: Clip, key: String) async throws {
        let digest = await Task.detached(priority: .utility) { bytes.sha }.value
        guard ledger.needs(key) else { return }
        let name = UUID().uuidString + "-" + file.filename
        let url = try folder.appendingPathComponent(name)
        try Files.write(bytes, to: url)
        var next = ledger
        next.pending.append(Pending(file: name, fingerprint: key, hash: digest))
        do { try persist(next) } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
    func drain(force: Bool = false) async {
        guard loaded, !starting, active == nil, let first = ledger.pending.first, force || Date() >= retryAt
        else { return }
        starting = true
        defer { starting = false }
        let existing = await background.allTasks
        guard existing.isEmpty, ledger.pending.first?.file == first.file else { return }
        do {
            let file = try folder.appendingPathComponent(first.file)
            let actual = try await Task.detached(priority: .utility) {
                try Data(contentsOf: file, options: .mappedIfSafe).sha
            }.value
            guard actual == first.hash else {
                throw Problem("Local checksum mismatch. File retained for review.")
            }
            var r = try server.request("/api/recordings", gateway: true)
            r.httpMethod = "POST"
            r.setValue("audio/mpeg", forHTTPHeaderField: "Content-Type")
            r.setValue(String(first.file.dropFirst(37)), forHTTPHeaderField: "X-Filename")
            r.allowsCellularAccess = UserDefaults.standard.bool(forKey: "cellular")
            let session = UserDefaults.standard.bool(forKey: "background") ? background : foreground
            let task = session.uploadTask(with: r, fromFile: file)
            task.taskDescription = first.file
            progress = 0
            active = first.file
            task.resume()
        } catch { failed(error) }
    }
    func failed(_ error: Error) {
        warning = (error as? Problem)?.message ?? "Upload pending. Check connectivity and local storage."
        failures += 1
        let delay = min(600.0, 15 * pow(2.0, Double(min(6, failures - 1))))
        retryAt = Date().addingTimeInterval(delay)
        Task {
            try? await Task.sleep(for: .seconds(delay))
            await drain()
        }
    }
    func complete(_ file: String, response: URLResponse?, data: Data, failed interrupted: Bool) {
        active = nil
        progress = nil
        guard ledger.pending.contains(where: { $0.file == file }) else { return }
        defer { onChange?() }
        do {
            guard !interrupted, let response else { throw Problem("Upload interrupted. Will retry.") }
            _ = try server.check(response)
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            var next = ledger
            try next.confirm(file: file, returned: receipt.id)
            try persist(next)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
            warning = nil
            failures = 0
            retryAt = .distantPast
            Task { await drain() }
        } catch { failed(error) }
    }
}
