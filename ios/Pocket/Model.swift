import CoreBluetooth
import Foundation
import Network
import SwiftUI

enum Outcome: String {
    case passed = "Passed"
    case warning = "Warning"
    case failed = "Failed"
    case untested = "Not Tested"
    init(_ value: Bool?) { self = value.map { $0 ? .passed : .failed } ?? .untested }
    var color: Color {
        switch self {
        case .passed: return .green
        case .warning: return Pal.warn
        case .failed: return .red
        case .untested: return .secondary
        }
    }
}
struct Check: Identifiable {
    let id: String, result: Outcome, tip: String
    init(_ title: String, _ outcome: Outcome, _ advice: String) {
        id = title
        result = outcome
        tip = advice
    }
}

enum Tab: Int, CaseIterable, Identifiable {
    case today, journal, tasks, memory, settings
    var id: Int { rawValue }
    var title: String { ["Today", "Journal", "Tasks", "Memory", "Settings"][rawValue] }
    var icon: String { ["sun.max", "book", "checklist", "brain.head.profile", "gearshape"][rawValue] }
}

@MainActor final class Model: ObservableObject {
    static let shared = Model()
    let radio = Radio()
    let library = LibraryStore()
    @Published private(set) var libraryID = UUID()
    let queue = Uploads.shared
    let monitor = NWPathMonitor()
    @Published var server: Server
    @Published var page: Page?
    @Published var tab = Tab.today
    @Published var searching = false
    @Published var organizer: Organizer?
    @Published private(set) var edits = [PendingEdit]()
    @Published private(set) var editWarning: String?
    @Published private(set) var writing = false
    private var editQueue: EditQueue?
    @Published var board: Board?
    @Published private(set) var failedRecordings: Int?
    @Published var account: Account?
    @Published var info: SystemInfo?
    /// Preference the owner asked for on the server. Shown separately from what this phone applies.
    @Published var requested: String?
    @Published var people = [Person]()
    @Published var cached: Date?
    @Published var revision = 0
    @Published var message: String?
    @Published var status = "Ready"
    @Published var busy = false
    @Published var setup = false
    @Published var available: Bool?
    @Published var online: Bool?
    @Published var credential: Bool?
    @Published var processing: Outcome = .untested
    @Published var remaining: Int?
    @Published var isSignedIn = false
    @Published var libraryError: String?
    @Published var active = true
    @AppStorage("method") var method = Method.auto
    @AppStorage("background") var background = false
    @AppStorage("cellular") var cellular = false
    @AppStorage("appearance") var appearanceRaw = Appearance.system.rawValue
    @AppStorage("remember") var remember = true
    private var inBackground = false
    private var started = false
    private var lastPass = Date.distantPast
    private var syncFailed = false
    private var uploadRoute: UploadRoute?
    private var refreshing = false
    private var refreshAgain = false
    private var selectedScope: String { server.scope }
    init() {
        server =
            (try? Server(UserDefaults.standard.string(forKey: "server") ?? Server.standard))
            ?? (try! Server(Server.standard))
        if !UserDefaults.standard.bool(forKey: "remember") && UserDefaults.standard.object(forKey: "remember") != nil {
            try? Vault.set("session-" + server.scope, "")
        }
        isSignedIn = !server.token.isEmpty
        library.reset(server, signedIn: isSignedIn)
        do { try queue.configure(server) } catch {
            message = "Could not open the queue. Unlock the phone and retry."
        }
    }
    // This is a foreground owner-session read, independent of Bluetooth and the
    // background upload session. A failed check must never trigger another POST.
    @Published private(set) var verifying = false
    @Published private(set) var verificationWarning: String?
    private var verificationTask: Task<Void, Never>?
    private var held = Set<String>()
    private var retryVerificationAfter = Date.distantPast
    var canVerify: Bool {
        let path = monitor.currentPath
        let uploadsIdle = queue.ledger.pending.isEmpty || (queue.warning != nil && queue.progress == nil)
        return active && isSignedIn && !busy && uploadsIdle &&
            path.status == .satisfied && path.usesInterfaceType(.wifi) &&
            !path.isExpensive && !path.isConstrained
    }
    func verifyUploads(retry: Bool = false) {
        guard canVerify, !verifying, retry || Date() >= retryVerificationAfter else { return }
        let uncertain = queue.uncertainDelivery
        if retry { held.removeAll(); retryVerificationAfter = .distantPast }
        let entries = queue.ledger.awaitingVerification.filter { !held.contains($0.file) }
        guard !entries.isEmpty || uncertain != nil else { return }
        let ticket = libraryID, target = server
        verifying = true
        verificationTask = Task {
            defer { verifying = false; verificationTask = nil }
            // During gateway backoff, check whether this exact original is already
            // in the library. Never infer delivery from the file name or a count.
            if let entry = uncertain {
                do {
                    let report = try await target.get(Board.self, "/api/processing")
                    guard !Task.isCancelled, ticket == libraryID, canVerify else { return }
                    if let row = report.recordings.first(where: { $0.id == entry.hash }),
                       queue.uncertainDelivery == entry {
                        let proof = try await target.readBack(row.id)
                        guard !Task.isCancelled, ticket == libraryID, canVerify else { return }
                        try queue.reconcile(entry, serverID: row.id, proof: proof, scope: target.scope)
                    }
                } catch is SessionExpired {
                    if ticket == libraryID && !Task.isCancelled { try? await signOut() }
                    return
                } catch {
                    // No proof. Keep the normal upload retry scheduled. A receipt
                    // already persisted before a cleanup error remains in To verify.
                }
            }
            for entry in entries {
                guard !Task.isCancelled, ticket == libraryID, canVerify else { return }
                do {
                    let proof = try await target.readBack(entry.hash)
                    guard !Task.isCancelled, ticket == libraryID, canVerify else { return }
                    try queue.release(entry, proof: proof, scope: target.scope)
                } catch {
                    guard !Task.isCancelled, ticket == libraryID else { return }
                    if error is SessionExpired {
                        try? await signOut()
                        return
                    }
                    if error is URLError {
                        retryVerificationAfter = Date().addingTimeInterval(120)
                        if held.isEmpty {
                            verificationWarning = "Verification interrupted. The phone copy is safe. Retrying on Wi-Fi."
                        }
                        return
                    }
                    // Skip this file until manual review, but keep checking unrelated originals.
                    held.insert(entry.file)
                    verificationWarning = "Server copy unverified. " + explain(error) + " The phone copy was retained."
                }
            }
            if queue.ledger.awaitingVerification.isEmpty { verificationWarning = nil }
        }
    }

    func phase(_ phase: ScenePhase) {
        if phase != .active { verificationTask?.cancel() }
        active = phase == .active
        inBackground = phase == .background
        if active {
            if radio.listening { status = "Ready" }
            radio.stopWatch()
            revision += 1
            Task {
                // Protected data can become available after a locked background launch.
                do { try queue.configure(server) } catch { message = explain(error) }
                await queue.drain()
                await refresh()
            }
        } else if inBackground && canAutoSync && !busy && !radio.listening {
            radio.watch()
        }
    }
    private var canAutoSync: Bool {
        background && !setup && radio.selected != nil && !server.upload.isEmpty
    }
    private func automaticPass() {
        guard canAutoSync, !busy else { return }
        Task {
            guard canAutoSync, !busy else { return }
            await sync(automatic: true)
        }
    }
    func start() {
        guard !started else { return }
        started = true
        setup = !UserDefaults.standard.bool(forKey: "configured")
        queue.onChange = { [weak self] in
            Task {
                await self?.heartbeat()
                if self?.active == true { Task { await self?.refresh() } }
            }
        }
        radio.onRestore = { [weak self] in self?.automaticPass() }
        radio.onPresence = { [weak self] in self?.automaticPass() }
        radio.onRecordingStopped = { [weak self] in self?.automaticPass() }
        if background && radio.selected != nil { radio.activate() }
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let wasOnline = self.online
                let route: UploadRoute = path.status != .satisfied ? .offline
                    : path.usesInterfaceType(.cellular) ? .cellular : .other
                let retry = route.retryNow(after: self.uploadRoute, allowCellular: self.cellular)
                self.uploadRoute = route
                self.online = route != .offline
                if self.online == true {
                    self.revision += 1
                    await self.queue.drain(force: retry)
                    if self.active { await self.refresh() }
                    await self.heartbeat()
                } else {
                    self.available = false
                    if wasOnline != false && self.isSignedIn && self.active {
                        self.revision += 1
                        await self.refresh()
                    }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "Pocket.path"))
        Task {
            while !Task.isCancelled {
                // An idle poll must not cancel a slow readback every 90 seconds.
                // A recording-stop event and a user-initiated pass still take priority.
                if canAutoSync && !verifying && !radio.listening && -lastPass.timeIntervalSinceNow > 90 {
                    // Keep the heartbeat loop free while a large file downloads.
                    automaticPass()
                }
                if active || background {
                    await queue.drain()
                    await heartbeat()
                }
                if active { await refresh() }
                try? await Task.sleep(for: .seconds(45))
            }
        }
    }
    var appearance: Appearance {
        Appearance(rawValue: appearanceRaw) ?? .system
    }
    func choose(_ value: Appearance) {
        appearanceRaw = value.rawValue
        guard isSignedIn else { return }
        let target = server
        Task {
            do {
                _ = try await target.get(Prefs.self, "/api/preferences", query: ["mode": value.rawValue], post: [:])
            } catch { message = "Appearance saved on this iPhone only. " + explain(error) }
        }
    }
    /// The library's local day, from the server's IANA zone. Never reuse yesterday's briefing as today's.
    var zone: TimeZone { TimeZone(identifier: page?.timezone ?? info?.timezone ?? "") ?? .current }
    var today: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
    /// Server-side reports for this phone's gateway key, matched by the key prefix the server stores.
    var gateway: Board.Gateway? {
        guard let id = account?.upload_keys.first(where: {
            $0.revoked == nil && !$0.prefix.isEmpty && server.upload.hasPrefix($0.prefix)
        })?.id else { return nil }
        return board?.gateways.first { $0.id == id }
    }
    /// Settings-only reads. Not part of the 45 s poll.
    func loadAdmin() async {
        guard isSignedIn else { return }
        let target = server
        let ticket = library.generation
        if let (value, _) = try? await library.load(SystemInfo.self, from: target, path: "/api/system"), ticket == library.generation {
            info = value
        }
        if let value = try? await target.get(Board.self, "/api/processing"), ticket == library.generation { board = value }
        if let value = try? await target.get(Account.self, "/api/account"), ticket == library.generation { account = value }
    }
    func explain(_ error: Error) -> String {
        if error is SessionExpired { return "Session expired. Sign in under Settings." }
        if let problem = error as? Problem { return problem.message }
        if error is DecodingError { return "Unexpected server response. Check the OpenPocketPro version." }
        return "Could not complete the request. Check your connection and retry."
    }
    func connect(origin: String, user: String, password: String, key: String, generate: Bool, libraryOnly: Bool) async throws {
        guard !busy else { throw Problem("Wait for sync to finish.") }
        let target = try Server(origin)
        guard target.scope == server.scope || queue.ledger.pending.isEmpty else {
            throw Problem("Finish pending uploads before switching servers.")
        }
        let health = try await target.get(OK.self, "/healthz")
        guard health.ok else { throw Problem("Server unavailable.") }
        if !user.isEmpty || !password.isEmpty { try await target.login(user, password, remember: remember) }
        var value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if generate {
            guard value.isEmpty else { throw Problem("Choose either a new key or your existing key.") }
            value = try await target.get(NewKey.self, "/api/account/upload-keys", post: ["name": "iPhone"])
                .key
        }
        if !value.isEmpty {
            guard
                value.utf8.count >= 32
                    && value.allSatisfy({ $0.isASCII && !$0.isWhitespace && !$0.isNewline })
            else { throw Problem("Check the gateway key.") }
            let prior = target.upload
            try Vault.set("upload-" + target.scope, value)
            do {
                _ = try await target.get(
                    OK.self, "/api/gateway/status", post: ["status": "idle"], gateway: true)
            } catch {
                try Vault.set("upload-" + target.scope, prior)
                throw error
            }
        }
        if libraryOnly && target.token.isEmpty { throw Problem("Enter your username and password.") }
        if target.token.isEmpty && target.upload.isEmpty {
            throw Problem("Sign in or enter a dedicated upload key.")
        }
        if !target.token.isEmpty { _ = try await target.get([Person].self, "/api/people") }
        if !libraryOnly && value.isEmpty && !target.upload.isEmpty {
            _ = try await target.get(OK.self, "/api/gateway/status", post: ["status": "idle"], gateway: true)
        }
        try queue.configure(target)
        UserDefaults.standard.set(target.url.absoluteString, forKey: "server")
        if selectedScope != target.scope || !user.isEmpty {
            resetLibraryViews()
            processing = .untested
            syncFailed = false
            remaining = nil
        }
        server = target
        isSignedIn = !target.token.isEmpty
        library.reset(target, signedIn: isSignedIn)
        libraryID = library.generation
        libraryError = nil
        available = true
        revision += 1
        if !libraryOnly { await heartbeat() }
        await refresh()
    }
    private func resetLibraryViews() {
        verificationTask?.cancel()
        verificationWarning = nil
        held.removeAll()
        retryVerificationAfter = .distantPast
        searching = false
        page = nil
        cached = nil
        people = []
        organizer = nil
        edits = []
        editWarning = nil
        editQueue = nil
        board = nil
        failedRecordings = nil
        account = nil
        info = nil
        message = nil
        requested = nil
    }
    func changeSource(_ id: String, mode: String) async throws {
        guard isSignedIn, online != false, ["transcript", "recording", "restore"].contains(mode),
              id.count == 64, id.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { throw Problem.invalid }
        let ticket = libraryID
        let restoring = mode == "restore"
        let response = try await server.get(OK.self, "/api/recordings/" + id + (restoring ? "/restore" : "/trash"),
                                            query: restoring ? [:] : ["mode": mode], post: [:])
        guard response.ok, ticket == libraryID else { throw CancellationError() }
        try clearOffline()
        await refresh()
    }
    func clearOffline() throws {
        defer { libraryID = library.generation }
        resetLibraryViews()
        refreshAgain = false
        libraryError = "Offline copies cleared. Pull down to refresh."
        try library.clear(server)
    }
    func signOut() async throws {
        let current = server
        let request = try? current.request("/api/logout", body: [:])
        try Vault.set("session-" + current.scope, "")
        isSignedIn = false
        revision += 1
        try clearOffline()
        if let request { _ = try? await Server.network.data(for: request) }
    }
    func refresh() async {
        guard isSignedIn else { return }
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        defer {
            refreshing = false
            if refreshAgain {
                refreshAgain = false
                Task { await refresh() }
            }
        }
        let target = server
        let ticket = library.generation
        do {
            let prior = page ?? (try? JSONDecoder().decode(Page.self, from: target.cache.read("/api/timeline").0))
            let (p, stamp) = try await library.load(
                Page.self, from: target, path: "/api/timeline", cacheOnly: online == false)
            guard ticket == library.generation, isSignedIn else { return }
            // A removal on another client can change several split or merged
            // conversations. Rotate the read cache without touching pending edits.
            if stamp == nil, let version = p.trash_revision, let prior,
               version != (prior.trash_revision ?? 0) {
                try clearOffline()
                refreshAgain = true
                return
            }
            let recovered = stamp == nil && (cached != nil || libraryError != nil)
            page = p
            cached = stamp
            available = stamp == nil
            libraryError = nil
            if recovered { revision += 1 }
            let offline = stamp != nil
            failedRecordings = p.failed
            func fresh() -> Bool { ticket == library.generation && isSignedIn }
            if let (names, _) = try? await library.load([Person].self, from: target, path: "/api/people", cacheOnly: offline),
                fresh() { people = names }
            guard fresh() else { return }
            do {
                let (tasks, date) = try await library.load(Organizer.self, from: target, path: "/api/organizer", cacheOnly: offline)
                guard fresh() else { return }
                organizer = tasks
                try await loadEdits(target, fresh: date == nil)
            } catch is SessionExpired { throw SessionExpired() }
            catch { if fresh() { editWarning = explain(error) } }
            guard fresh() else { return }
            // The timeline includes failures in its processing count. Consult the jobs
            // endpoint only for nonzero counts, and only combine matching snapshots.
            if !offline, p.processing > 0, p.failed == nil,
                let report = try? await target.get(Processing.self, "/api/processing"), fresh() {
                failedRecordings = report.failureCount(pending: p.processing)
            }
            guard fresh() else { return }
            if !offline,
                let (pref, _) = try? await library.load(Prefs.self, from: target, path: "/api/preferences"),
                fresh(), pref.appearance != appearanceRaw, Appearance(rawValue: pref.appearance) != nil {
                appearanceRaw = pref.appearance
            }
            if fresh(), !offline { verifyUploads() }
        } catch is CancellationError {
            return
        } catch is SessionExpired {
            guard ticket == library.generation else { return }
            try? await signOut()
        } catch {
            guard ticket == library.generation, isSignedIn else { return }
            libraryError = explain(error)
            if page != nil && cached == nil {
                cached = target.cache.modified(target.cache.file("/api/timeline"))
            }
        }
    }
    func heartbeat() async {
        guard !server.upload.isEmpty else {
            credential = nil
            return
        }
        let failure = queue.errorCode ?? (syncFailed ? "PocketSyncFailed" : nil)
        var fields: [String: Any] = [
            "status": failure != nil ? "error" : busy ? "running" : "idle",
            "failures": queue.failures,
        ]
        fields["pending"] = queue.ledger.reportedPending(downloads: remaining)
        fields["device_seen"] = radio.lastContact?.timeIntervalSince1970
        fields["battery"] = radio.battery
        fields["last_sync"] = queue.ledger.last?.timeIntervalSince1970
        fields["transport"] = radio.transport
        // Report only what Pocket actually answered. Unknown stays absent.
        fields["firmware"] = radio.firmware
        fields["used_mb"] = radio.usedMB
        fields["total_mb"] = radio.totalMB
        fields["preference"] = method == .ble ? "bluetooth" : "auto"
        fields["last_error"] = failure
        do {
            let ack = try await server.get(GatewayAck.self, "/api/gateway/status", post: fields, gateway: true)
            credential = true
            available = true
            adopt(ack.preference)
        } catch {
            credential = error is Problem ? false : nil
            if error is URLError { available = false }
        }
    }
    /// The first request seen is only recorded, so a stale server value cannot override a local choice.
    /// Later changes made in the web app are applied here and reported back on the next heartbeat.
    private func adopt(_ value: String?) {
        guard let value, ["auto", "bluetooth"].contains(value) else { return }
        requested = value
        let key = "requestedPreference-" + server.scope
        let last = UserDefaults.standard.string(forKey: key)
        guard !busy || last == nil else { return }
        UserDefaults.standard.set(value, forKey: key)
        guard let last, last != value else { return }
        method = value == "bluetooth" ? .ble : .auto
        message = "Transfer method set to \(method.rawValue) from your library settings."
    }
    func sync(checkOnly: Bool = false, automatic: Bool = false) async {
        guard !busy else { return }
        verificationTask?.cancel()
        busy = true
        syncFailed = false
        lastPass = Date()
        var finished = false
        defer {
            busy = false
            let waitingForStop = radio.recording || (radio.state.map { $0 != "0" } ?? false)
            if inBackground && canAutoSync && (finished || waitingForStop), radio.listenForStop() {
                status = "Listening for Pocket to finish recording"
            } else {
                let shouldWatch = inBackground && canAutoSync && radio.authenticated != false && radio.power != .unauthorized
                radio.release(idle: finished || (checkOnly && radio.enumerated == true))
                if shouldWatch && radio.power != .poweredOn {
                    // Power restoration can wake a suspended central without a timer.
                    radio.watch()
                } else if shouldWatch && !finished {
                    // Avoid an immediate rediscovery loop on repeated failures.
                    Task {
                        try? await Task.sleep(for: .seconds(15))
                        if inBackground && canAutoSync && !busy && !radio.listening { radio.watch() }
                    }
                }
            }
            Task { await heartbeat(); verifyUploads() }
        }
        status = "Looking for Pocket…"
        remaining = nil
        do {
            try queue.configure(server)
            message = nil
            await queue.drain(force: true)
            // Automatic passes cannot depend on a manual Wi-Fi join.
            var wifi = !automatic && method != .ble && active
            var retries = 0
            while true {
                do {
                    try await radio.open()
                    let clips = try await radio.list()
                    if method == .auto
                        && ((radio.battery ?? 0) <= 10
                            || !["1.7", "1.8"].contains(
                                radio.firmware?.split(separator: ".").prefix(2).joined(separator: ".") ?? ""))
                    {
                        wifi = false
                    }
                    guard let device = radio.selected else { throw Problem.disconnected }
                    let todo = clips.filter { queue.ledger.needs(device.uuidString + $0.identity) }
                    remaining = todo.count
                    if checkOnly {
                        status = "Pocket check complete"
                        return
                    }
                    if !todo.isEmpty && server.upload.isEmpty {
                        throw Problem("Add an iPhone upload key in Settings.")
                    }
                    if automatic && !todo.isEmpty { Task { await heartbeat() } }
                    for clip in todo {
                        if !active && !background {
                            throw Problem("Sync paused. Return to Pocket and retry.")
                        }
                        if method == .auto && !active { wifi = false }
                        // Leave room for one independent server read while the staged copy is protected.
                        guard freeBytes > Int64(clip.seconds) * 4000 + Int64(Wire.limit) + 32_000_000 else {
                            throw Problem("Free space on the phone and retry.")
                        }
                        status = wifi ? "Waiting for Pocket Wi-Fi…" : "Downloading over Bluetooth…"
                        let bytes = try await radio.download(clip, wifi: wifi)
                        try await queue.enqueue(bytes, file: clip, key: device.uuidString + clip.identity)
                        remaining = max(0, (remaining ?? 1) - 1)
                        if !wifi { await queue.drain() }
                    }
                    if active && todo.isEmpty && queue.ledger.pending.isEmpty && !server.upload.isEmpty {
                        await heartbeat()
                        if credential == true { try queue.recordEmptySync() }
                    }
                    finished = true
                    status = "Checked Pocket · " + Date().formatted(date: .omitted, time: .shortened)
                    break
                } catch {
                    if radio.recording || radio.authenticated == false || checkOnly || radio.state.map({ $0 != "0" }) == true {
                        throw error
                    }
                    radio.release()
                    if wifi && radio.wifiPassed == false {
                        guard method == .auto else { throw Problem.wifi }
                        wifi = false
                        status = "Wi-Fi unavailable · reconnecting for Bluetooth"
                    } else {
                        retries += 1
                        guard retries <= 1 else { throw error }
                        status = "Reconnecting…"
                    }
                    try await Task.sleep(for: .seconds(2))
                }
            }
        } catch {
            // An active recording is a normal wait for the stop event.
            syncFailed = !radio.recording && (radio.state == nil || radio.state == "0")
            status = explain(error)
        }
        await queue.drain()
    }
    var freeBytes: Int64 {
        (try? Files.root.deletingLastPathComponent().resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey
        ]).volumeAvailableCapacityForImportantUsage) ?? 0
    }
    func diagnose() async {
        if radio.selected != nil {
            await sync(checkOnly: true)
        } else {
            radio.scan()
            try? await Task.sleep(for: .seconds(5))
            radio.discovered = !radio.nearby.isEmpty
            radio.stopScan()
        }
        available = (try? await server.get(OK.self, "/healthz").ok) ?? false
        await heartbeat()
        processing = .untested
        if isSignedIn {
            do {
                let report = try await server.get(Processing.self, "/api/processing")
                processing =
                    (report.recordings + report.conversations).contains { $0.status == "failed" }
                    ? .warning : .passed
            } catch { processing = .failed }
        }
    }
    var checks: [Check] {
        let auth = CBManager.authorization
        return [
            Check(
                "Bluetooth permission", auth == .notDetermined ? .untested : Outcome(auth == .allowedAlways),
                "Allow Bluetooth in iPhone Settings."),
            Check(
                "Bluetooth radio", radio.power == .unknown ? .untested : Outcome(radio.power == .poweredOn),
                "Turn Bluetooth on and exit Airplane Mode."),
            Check(
                "Pocket discovery", Outcome(radio.discovered),
                "Move Pocket closer. Wait for the Mac to disconnect."),
            Check("Authentication", Outcome(radio.authenticated), "Use the current key from the Mac."),
            Check("Recording list", Outcome(radio.enumerated), "Stop recording and retry near the phone."),
            Check(
                "Wi-Fi transfer", Outcome(radio.wifiPassed),
                "Test with a new recording. Join Pocket Wi-Fi and allow Local Network."),
            Check(
                "Internet connectivity",
                online == false
                    ? .failed : available == true ? .passed : online == true ? .warning : .untested,
                "Reconnect to Wi-Fi or cellular. A path alone does not prove internet access."),
            Check("Server HTTPS", Outcome(available), "Check the URL, certificate and your route to the server."),
            Check("Upload credential", Outcome(credential), "Verify the dedicated iPhone key in Settings."),
            Check(
                "Local space", freeBytes > 300_000_000 ? .passed : .warning,
                "Free storage before syncing large files."),
            Check(
                "Pending downloads", remaining.map { $0 == 0 ? .passed : .warning } ?? .untested,
                "Tap Sync Now with Pocket nearby."),
            Check(
                "Upload queue",
                queue.warning != nil ? .failed : queue.ledger.pending.isEmpty ? .passed : .warning,
                "Reconnect to the server and retry."),
            Check(
                "Server copy verification", verificationWarning != nil ? .warning :
                    queue.ledger.awaitingVerification.isEmpty ? .passed : .warning,
                "Sign in and leave the app open on unmetered Wi-Fi to check retained recordings."),
            Check(
                "Background configuration", background ? .passed : .warning,
                "Enable background sync. iOS decides when the app runs."),
            Check("Server processing", processing, "Sign in and check failed jobs in administration."),
        ]
    }
}

extension Model {
    // Cache only an opaque identity bound to this login, never the account response or bearer key.
    private func loadEdits(_ target: Server, fresh: Bool) async throws {
        let ticket = libraryID, token = target.token
        guard !token.isEmpty else { throw SessionExpired() }
        if editQueue == nil {
            let binding = Data(token.utf8).sha
            let identity: String
            if let (data, _) = try? target.cache.read("draft-owner"),
                let pair = try? JSONDecoder().decode([String].self, from: data), pair.count == 2, pair[0] == binding {
                identity = pair[1]
            } else {
                guard fresh else { throw Problem("Connect once to enable offline edits.") }
                let owner = try await target.get(Account.self, "/api/account")
                guard ticket == libraryID, token == target.token else { return }
                identity = Data(owner.username.utf8).sha
                try target.cache.save(JSONEncoder().encode([binding, identity]), path: "draft-owner")
            }
            editQueue = EditQueue(storage: Offline(namespace: "edits-" + target.scope + "-" + identity))
        }
        guard let queue = editQueue else { return }
        edits = try fresh ? queue.reconcile(organizer?.items ?? []) : queue.load()
        editWarning = nil
    }

    func discard(_ edit: PendingEdit) {
        guard !writing, let queue = editQueue else { return }
        do {
            let remaining = try queue.load().filter { $0 != edit }
            try queue.write(remaining)
            edits = remaining
            editWarning = nil
        } catch { editWarning = explain(error) }
    }

    /// The current API replaces all fields. Re-read before sending a reviewed change
    /// and leave uncertain writes pending until the server returns the intended values.
    @discardableResult func save(_ item: Item, replacing base: Item? = nil, reviewed: PendingEdit? = nil) async -> Bool {
        guard isSignedIn, !writing else { message = "Sign in or wait for the current edit."; return false }
        writing = true
        defer { writing = false }
        let target = server, ticket = libraryID
        let offline = cached != nil || online == false
        do {
            if item.id.isEmpty {
                guard !offline else { throw Problem("Reconnect to create an entry.") }
                _ = try await target.get(Saved.self, "/api/entries", post: item.body)
                guard ticket == libraryID else { return false }
                await refresh()
                return true
            }
            guard let base, let queue = editQueue else {
                throw Problem(editWarning ?? "Refresh your library before editing.")
            }
            if let reviewed {
                guard edits.contains(reviewed), reviewed.desired == item, !offline else {
                    throw Problem("Refresh before reviewing this edit.")
                }
            } else {
                edits = try queue.insert(PendingEdit(original: base, desired: item))
            }
            message = nil
            if offline { return true }
            let latest = try await target.get(Organizer.self, "/api/organizer")
            guard ticket == libraryID, isSignedIn else { return false }
            organizer = latest
            let change = PendingEdit(original: base, desired: item)
            switch change.status(latest.items.first { $0.id == item.id }) {
            case .unavailable, .conflicting:
                message = "The server entry changed. Review your pending edit."
                return reviewed == nil
            case .applied: edits = try queue.reconcile(latest.items)
            case .unchanged:
                // The server refuses the write if the entry changed after this comparison.
                let body = item.body.merging(["updated": base.updated]) { $1 }
                let result = try await target.get(Saved.self, "/api/entries", post: body)
                guard ticket == libraryID, result.id == item.id else { return false }
            }
            await refresh()
            return true
        } catch {
            guard ticket == libraryID else { return false }
            if error is SessionExpired { try? await signOut(); return false }
            message = explain(error)
            // A failed request may have committed. Never resend it automatically.
            return reviewed == nil && edits.contains { $0.desired == item }
        }
    }
    /// Local ISO date n days from today in the library's zone.
    func day(offset days: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: calendar.date(byAdding: .day, value: days, to: Date()) ?? Date())
    }
    var greeting: String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        switch calendar.component(.hour, from: Date()) {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }
}
