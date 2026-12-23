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
            Uploads.shared.finishEvents()
        }
    }
}
#if os(iOS)
    final class AppDelegate: NSObject, UIApplicationDelegate {
        func application(
            _ application: UIApplication,
            didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
        ) -> Bool {
            // A Bluetooth or URLSession relaunch may have no visible SwiftUI scene.
            let model = Model.shared
            model.start()
            if application.applicationState == .background { model.phase(.background) }
            return true
        }
        func application(
            _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
            completionHandler: @escaping () -> Void
        ) {
            Uploads.shared.finished = completionHandler
            _ = Uploads.shared.background
        }
    }
#endif

/// Only fixed categories and valid HTTP status numbers may leave this device.
/// Never include request URLs, response bodies, file names or system error text.
struct UploadIssue {
    let code: String
    let message: String
    let ambiguous: Bool

    init(status: Int?, interrupted: Bool) {
        if let status, (400...599).contains(status) {
            code = "UploadHTTP" + String(status)
            ambiguous = [408, 502, 503, 504].contains(status)
            switch status {
            case 401, 403: message = "Upload rejected (HTTP \(status)). Check the iPhone upload key."
            case 413: message = "Recording too large for the server or gateway (HTTP 413). Phone copy retained."
            case 429: message = "Too many uploads (HTTP 429). The queue will retry."
            case 502, 503, 504: message = "Upload gateway unavailable (HTTP \(status)). Phone copy retained. Retrying automatically."
            default: message = "Upload returned HTTP \(status). Phone copy retained."
            }
        } else if interrupted || status == nil {
            code = "UploadInterrupted"
            message = "Upload interrupted. Phone copy retained. Retrying automatically."
            ambiguous = true
        } else {
            code = "UploadReceiptInvalid"
            message = "No valid upload receipt. Phone copy retained."
            ambiguous = false
        }
    }
}

@MainActor final class Uploads: ObservableObject {
    static let shared = Uploads()
    @Published private(set) var ledger = Ledger()
    @Published var progress: Double?
    @Published private(set) var warning: String?
    private(set) var issue: UploadIssue?
    var errorCode: String? { warning == nil ? nil : issue?.code ?? "UploadPending" }
    @Published var failures = 0
    var finished: (() -> Void)?
    var onChange: (() -> Task<Void, Never>)?
    private var lastReport: Task<Void, Never>?

    func finishEvents() {
        let done = finished
        let report = lastReport
        finished = nil
        lastReport = nil
        Task {
            await drain()
            guard let done else { return }
            Self.finishAfterReport(report, completion: done)
        }
    }

    // iOS may suspend us immediately after completion. Give the receipt heartbeat
    // a bounded chance to finish without making queue durability depend on it.
    static func finishAfterReport(_ report: Task<Void, Never>?, within budget: Duration = .seconds(3),
                                  completion: @escaping () -> Void) {
        guard let report else { completion(); return }
        var pending: (() -> Void)? = completion
        let deadline = Task { @MainActor in
            do { try await Task.sleep(for: budget) } catch { return }
            pending?()
            pending = nil
        }
        Task { @MainActor in
            await report.value
            deadline.cancel()
            pending?()
            pending = nil
        }
    }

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
    var outbox: Outbox { get throws { try Outbox(folder: Files.directory("Outbox-" + server.scope)) } }
    func configure(_ target: Server) throws {
        if loaded && server.scope == target.scope { return }
        guard active == nil, !starting, ledger.pending.isEmpty else {
            throw Problem("Finish pending uploads before switching servers.")
        }
        let next = try Outbox(folder: Files.directory("Outbox-" + target.scope)).restore()
        server = target
        ledger = next
        warning = nil
        issue = nil
        failures = 0
        retryAt = .distantPast
        loaded = true
        _ = background
    }
    func persist(_ next: Ledger) throws {
        guard loaded else { throw Problem("Unlock the phone to access the queue.") }
        try outbox.persist(next)
        ledger = next
    }
    func release(_ entry: Pending, proof: StoredOriginal, scope: String) throws {
        guard loaded, scope == server.scope else { throw Problem.disconnected }
        ledger = try outbox.release(entry, proof: proof, ledger: ledger)
    }
    var uncertainDelivery: Pending? {
        guard loaded, active == nil, !starting, issue?.ambiguous == true else { return nil }
        return ledger.pending.first
    }
    func reconcile(_ entry: Pending, serverID: String, proof: StoredOriginal, scope: String) throws {
        // A retry can start or finish while the owner session is reading the file.
        guard scope == server.scope, uncertainDelivery == entry else { return }
        ledger = try outbox.reconcile(entry, serverID: serverID, proof: proof, ledger: ledger)
        accepted()
        lastReport = onChange?()
        try release(entry, proof: proof, scope: scope)
    }
    private func accepted() {
        warning = nil
        issue = nil
        failures = 0
        retryAt = .distantPast
        Task { await drain() }
    }
    func recordEmptySync() throws {
        var next = ledger
        next.last = Date()
        try persist(next)
    }
    func enqueue(_ bytes: Data, file: Clip, key: String) async throws {
        guard loaded else { throw Problem("Unlock the phone to access the queue.") }
        guard ledger.needs(key) else { return }
        let scope = server.scope
        let digest = await Task.detached(priority: .utility) { bytes.sha }.value
        guard loaded, scope == server.scope else { throw Problem.disconnected }
        guard ledger.needs(key) else { return }
        let entry = Pending(file: UUID().uuidString + "-" + file.filename, fingerprint: key, hash: digest)
        let disk = try outbox
        do {
            ledger = try disk.enqueue(bytes, entry: entry, ledger: ledger)
        } catch {
            // Retry recovery on this wake as well as after a cold launch.
            if let recovered = try? disk.restore() { ledger = recovered }
            throw error
        }
    }
    func drain(force: Bool = false) async {
        guard loaded, !starting, active == nil, let first = ledger.pending.first, force || Date() >= retryAt
        else { return }
        starting = true
        defer { starting = false }
        let existing = await background.allTasks
        guard ledger.pending.first?.file == first.file else { return }
        if !existing.isEmpty {
            // A launch can interrupt uploadTask creation before resume().
            for task in existing where task.state == .suspended {
                if task.taskDescription == first.file { task.resume() }
                else if task.taskDescription == nil { task.cancel() }
            }
            return
        }
        do {
            let disk = try outbox
            let file = try await Task.detached(priority: .utility) { try disk.verifiedFile(first) }.value
            guard ledger.pending.first?.file == first.file else { return }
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
    private func failed(_ error: Error, issue: UploadIssue? = nil) {
        self.issue = issue
        warning = issue?.message ?? (error as? Problem)?.message ?? "Upload pending. Check connectivity and local storage."
        failures += 1
        let delay = min(600.0, 15 * pow(2.0, Double(min(6, failures - 1))))
        retryAt = Date().addingTimeInterval(delay)
        Task {
            try? await Task.sleep(for: .seconds(delay))
            await drain()
        }
    }
    func complete(_ file: String, response: URLResponse?, data: Data, failed interrupted: Bool) {
        guard active == nil || active == file, ledger.pending.first?.file == file else { return }
        active = nil
        progress = nil
        defer { lastReport = onChange?() }
        do {
            guard !interrupted, let response else { throw Problem("Upload interrupted. Will retry.") }
            _ = try server.check(response)
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            ledger = try outbox.confirm(file: file, receipt: receipt.id, ledger: ledger)
            accepted()
        } catch {
            let status = (response as? HTTPURLResponse)?.statusCode
            // A local write failure after a valid reply is not a gateway failure.
            if !interrupted, let status, (200..<300).contains(status), !(error is DecodingError || error is Problem) {
                failed(error)
            } else {
                failed(error, issue: UploadIssue(status: status, interrupted: interrupted))
            }
        }
    }
}
