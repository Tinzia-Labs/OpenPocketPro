import CoreBluetooth
import SwiftUI

#if os(iOS)
    import UIKit
#endif

@main struct PocketApp: App {
    #if os(iOS)
        @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    #endif
    @StateObject private var model = Model()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationStack { if model.isSignedIn { Today() } else { SignInPrompt() } }.tabItem {
                    Label("Today", systemImage: "sun.max")
                }
                NavigationStack { if model.isSignedIn { Search() } else { SignInPrompt() } }.tabItem {
                    Label("Search", systemImage: "magnifyingglass")
                }
                NavigationStack { if model.isSignedIn { People() } else { SignInPrompt() } }.tabItem {
                    Label("People", systemImage: "person.2")
                }
                NavigationStack { Dashboard() }.tabItem { Label("Pocket", systemImage: "waveform") }
                NavigationStack { SettingsScreen() }.tabItem { Label("Settings", systemImage: "gearshape") }
            }.id(model.server.scope + String(model.isSignedIn))
                .sheet(isPresented: $model.setup) { Wizard() }
                .environmentObject(model).environmentObject(model.radio).environmentObject(model.queue)
                .tint(.teal)
                .task {
                    if let dir = try? Files.directory("Playback") {
                        try? FileManager.default.removeItem(at: dir)
                    }
                    model.start()
                    model.phase(phase)
                }
                .onChange(of: phase) { _, value in
                    model.phase(value)
                }
        }
    }
}
struct SignInPrompt: View {
    @EnvironmentObject var model: Model
    var body: some View {
        ContentUnavailableView {
            Label("Private library", systemImage: "lock.fill")
        } description: {
            Text("Sign in to read your conversations. An upload key only sends recordings.")
        } actions: {
            Button("Set up OpenPocketPro") { model.setup = true }.buttonStyle(.borderedProminent)
        }
    }
}
struct Dashboard: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var radio: Radio
    @EnvironmentObject var queue: Uploads
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Image(systemName: "waveform").font(.largeTitle).foregroundStyle(.teal)
                        VStack(alignment: .leading) {
                            Text(radio.name).font(.headline)
                            Text(
                                radio.recording ? "Recording" : radio.connected ? "Connected" : "Disconnected"
                            ).foregroundStyle(.secondary)
                        }
                    }
                    Text(radio.battery.map { "\($0)%" } ?? "—").font(
                        .system(size: 48, weight: .semibold, design: .rounded)
                    ).monospacedDigit()
                    if let value = radio.battery { ProgressView(value: Double(value), total: 100) }
                    Text("Battery · Charging status unavailable").font(.caption).foregroundStyle(.secondary)
                    if let seen = radio.seen { Text("Last read " + seen.formatted()).font(.caption) }
                }.padding(.vertical, 8)
            } footer: {
                Text(radio.connected ? "" : "Device readings are last known and may be stale.")
            }
            Section("Synchronization") {
                if let name = radio.joinName {
                    Text(
                        "Join \(name) in Wi-Fi Settings and return. Use the first eight characters of the Pocket key."
                    ).foregroundStyle(.orange)
                }
                Text(model.status)
                if let msg = model.message ?? queue.warning { Text(msg).foregroundStyle(.orange) }
                if let d = radio.progress { ProgressView("Downloading", value: d) }
                if let u = queue.progress { ProgressView("Uploading", value: u) }
                LabeledContent("To download", value: model.remaining.map(String.init) ?? "Unknown")
                LabeledContent("To upload", value: String(queue.ledger.pending.count))
                LabeledContent("Last sync", value: queue.ledger.last?.formatted() ?? "None")
                LabeledContent(
                    "Server", value: model.available.map { $0 ? "Reachable" : "Unavailable" } ?? "Unchecked")
                LabeledContent(
                    "Transfer", value: radio.progress != nil ? radio.transport ?? "Starting" : "Idle")
                Button {
                    Task { await model.sync() }
                } label: {
                    Label(
                        model.busy ? "Checking Pocket…" : "Sync Now",
                        systemImage: "arrow.triangle.2.circlepath"
                    ).frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).disabled(model.busy)
            }
            Section("Device") {
                LabeledContent("Firmware", value: radio.firmware ?? "Unavailable")
                LabeledContent("Wi-Fi firmware", value: radio.wifiFirmware ?? "Unavailable")
                LabeledContent("Bluetooth signal", value: radio.rssi.map { "\($0) dBm" } ?? "Unavailable")
                Text(radio.storage ?? "Storage unavailable")
                ForEach(radio.speed.keys.sorted(), id: \.self) { name in
                    LabeledContent(
                        "Last " + name, value: String(format: "%.1f KiB/s", (radio.speed[name] ?? 0) / 1024))
                }
            }
            NavigationLink("Health & diagnostics") { Health() }
            Button("Run setup again") { model.setup = true }.disabled(model.busy)
        }.navigationTitle("Pocket")
    }
}
struct Health: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var radio: Radio
    @EnvironmentObject var queue: Uploads
    @State private var running = false
    var body: some View {
        let checks = model.checks
        let report = checks.map { $0.id + " — " + $0.result.rawValue }.joined(separator: "\n")
        List {
            Button(running ? "Checking…" : "Run checks") {
                Task {
                    running = true
                    await model.diagnose()
                    running = false
                }
            }.disabled(running || model.busy)
            ForEach(checks) { check in
                VStack(alignment: .leading, spacing: 5) {
                    LabeledContent(check.id) {
                        Text(check.result.rawValue).foregroundStyle(check.result.color).bold()
                    }
                    if check.result != .passed { Text(check.tip).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section("Redacted report") {
                Text(report).font(.caption.monospaced()).textSelection(.enabled)
                #if os(iOS)
                    Button("Copy report") { UIPasteboard.general.string = report }
                #endif
            }
        }.navigationTitle("Health")
    }
}
struct Preferences: View {
    @EnvironmentObject var model: Model
    var body: some View {
        Section("Transfer") {
            Picker("Method", selection: $model.method) {
                ForEach(Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Text(
                "Automatic tries Wi-Fi first, then reconnects over Bluetooth. You may need to join the Pocket network manually. Bluetooth only keeps your normal network."
            ).font(.caption).foregroundStyle(.secondary)
            Toggle("Use cellular for uploads", isOn: $model.cellular)
            Toggle("Background sync", isOn: $model.background)
            Text("Timing depends on iOS. Changes apply to new transfers. Sync Now works in the foreground.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
struct SettingsScreen: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var queue: Uploads
    @State private var note: String?
    var body: some View {
        Form {
            Section("OpenPocketPro") {
                Text(model.server.url.absoluteString)
                Text(model.isSignedIn ? "Library session saved" : "Library signed out").foregroundStyle(
                    .secondary)
                Button("Server, credentials & pairing") { model.setup = true }.disabled(model.busy)
                if model.isSignedIn {
                    Button("Sign out of library") {
                        Task {
                            do {
                                try await model.signOut()
                                note = "Signed out. Gateway key retained."
                            } catch { note = model.explain(error) }
                        }
                    }
                }
                Button("Forget iPhone upload key", role: .destructive) {
                    do {
                        try Vault.set("upload-" + model.server.scope, "")
                        model.credential = nil
                        note = "Key removed from this phone. Revoke it on the server if needed."
                    } catch { note = model.explain(error) }
                }.disabled(model.busy || !queue.ledger.pending.isEmpty)
            }
            Preferences()
            Section("Private storage") {
                Button("Clear offline library") {
                    do {
                        try model.server.cache.clear()
                        model.page = nil
                        model.cached = nil
                        note = "Offline copies cleared. Uploads retained."
                    } catch { note = "Unable to clear offline copies." }
                }
                Text(
                    "Up to 40 recent library responses are encrypted on this phone. Pending recordings are stored separately."
                ).font(.caption)
                if let note { Text(note) }
            }
            NavigationLink("Health & diagnostics") { Health() }
            Link("Advanced administration ↗", destination: model.server.url)
        }.navigationTitle("Settings")
    }
}

struct Wizard: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var radio: Radio
    @Environment(\.dismiss) var dismiss
    @State private var origin = ""
    @State private var user = ""
    @State private var password = ""
    @State private var key = ""
    @State private var generate = false
    @State private var deviceKey = ""
    @State private var step = 0
    @State private var pending = false
    @State private var error: String?
    let headings = ["Connect to Tuna", "Find Pocket", "Sync preferences", "Initial checks"]
    var body: some View {
        NavigationStack {
            Form {
                ProgressView(value: Double(step + 1), total: 4)
                if let error { Text(error).foregroundStyle(.orange) }
                if step == 0 { account }
                if step == 1 {
                    if model.server.upload.isEmpty {
                        Text("No upload key saved. Go back to create one before syncing.").foregroundStyle(
                            .orange)
                    }
                    pairing
                }
                if step == 2 {
                    Preferences()
                    Button("Check device and server") {
                        Task {
                            pending = true
                            await model.diagnose()
                            pending = false
                            step = 3
                        }
                    }.disabled(pending)
                }
                if step == 3 {
                    ForEach(model.checks) { check in
                        LabeledContent(check.id) {
                            Text(check.result.rawValue).foregroundStyle(check.result.color)
                        }
                        if check.result != .passed { Text(check.tip).font(.caption) }
                    }
                    Button("Finish setup") { finish() }.buttonStyle(.borderedProminent)
                }
                if pending { ProgressView("Checking…") }
            }.navigationTitle(headings[step])
                .toolbar {
                    if step > 0 {
                        Button("Back") {
                            radio.stopScan()
                            error = nil
                            step -= 1
                        }.disabled(pending)
                    }
                    Button("Close") { dismiss() }.disabled(pending)
                }
        }.onAppear { origin = model.server.url.absoluteString }
            #if os(iOS)
                .textInputAutocapitalization(.never)
            #endif
            .onDisappear { radio.stopScan() }.interactiveDismissDisabled(pending)
    }
    var account: some View {
        Group {
            Section("Server") {
                TextField("HTTPS server", text: $origin).autocorrectionDisabled()
                TextField("Username", text: $user).textContentType(.username).autocorrectionDisabled()
                SecureField("Password", text: $password).textContentType(.password)
                Text(
                    "Sign in for your private library. Leave credentials blank to reuse this server’s saved session."
                ).font(.caption)
            }
            Section("Dedicated gateway key") {
                Toggle("Create a new iPhone key", isOn: $generate)
                if !generate { SecureField("Existing iPhone key", text: $key) }
                Text(
                    "If this is your first sign-in, create a dedicated iPhone key for sync. An upload key alone cannot open the library."
                ).font(.caption)
                Button("Verify and continue") {
                    Task {
                        pending = true
                        error = nil
                        defer { pending = false }
                        do {
                            try await model.connect(
                                origin: origin, user: user, password: password, key: key, generate: generate)
                            user = ""
                            password = ""
                            key = ""
                            generate = false
                            step = 1
                        } catch { self.error = model.explain(error) }
                    }
                }.disabled(pending)
            }
        }
    }
    var pairing: some View {
        Group {
            Section("Bluetooth") {
                Text(
                    "Wait until the Mac releases Pocket. Use the existing 16-character session key from the Mac. Leave blank to reuse a saved key on this phone."
                )
                SecureField("Pocket session key", text: $deviceKey)
                Button("Allow Bluetooth and scan") { radio.scan() }.disabled(pending)
                if radio.power == .unauthorized { Text("Allow Bluetooth in Settings.") }
                if radio.power == .poweredOff { Text("Turn Bluetooth on.") }
                ForEach(radio.nearby.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                    Button(
                        (radio.nearby[id]?.name ?? "Pocket") + " · "
                            + (radio.signals[id].map { "\($0) dBm" } ?? "Unknown signal")
                    ) {
                        Task {
                            pending = true
                            error = nil
                            defer { pending = false }
                            do {
                                try radio.choose(id, deviceKey)
                                model.remaining = nil
                                radio.stopScan()
                                await model.sync(checkOnly: true)
                                if radio.authenticated == true && radio.enumerated == true {
                                    deviceKey = ""
                                    step = 2
                                } else {
                                    error = model.status
                                }
                            } catch { self.error = model.explain(error) }
                        }
                    }.disabled(pending)
                }
            }
            if radio.selected != nil {
                Button("Keep existing pairing") {
                    radio.stopScan()
                    step = 2
                }.disabled(pending)
            }
            Button("Use library for now") { finish() }.disabled(pending)
        }
    }
    func finish() {
        UserDefaults.standard.set(true, forKey: "configured")
        dismiss()
    }
}
