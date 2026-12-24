import SwiftUI

#if os(iOS)
    import UIKit
#endif

func ago(_ epoch: Double?) -> String {
    epoch.map { Date(timeIntervalSince1970: $0).formatted(.relative(presentation: .named)) } ?? "Unreported"
}
func megabytes(_ used: Double?, _ total: Double?) -> String {
    guard let used, let total, total > 0 else { return "Unreported" }
    return "\(Int(used)) of \(Int(total)) MB used"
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
                        Image("PocketMark").resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(radio.name).font(.headline)
                            Text(radio.connectionLabel)
                                .foregroundStyle(Pal.muted)
                        }
                    }
                    Text(radio.battery.map { "\($0)%" } ?? "—").font(.system(.largeTitle, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                    if let value = radio.battery { ProgressView(value: Double(value), total: 100) }
                    Text("Battery · Charging status unavailable").font(.caption).foregroundStyle(Pal.muted)
                    if let seen = radio.seen { Text("Last read " + seen.formatted()).font(.caption) }
                }.padding(.vertical, 8)
            } footer: {
                if radio.releasedWhileIdle {
                    Text("Pocket stays paired between checks. The app disconnects when idle and reconnects for the next sync. Readings are from the last check.")
                } else if !radio.connected && radio.selected != nil {
                    Text("Device readings are last known and may be stale.")
                }
            }.row()
            Section(heading: "Storage") {
                if let used = radio.usedMB, let total = radio.totalMB, total > 0 {
                    ProgressView(value: Double(used), total: Double(total))
                    Text(megabytes(Double(used), Double(total)))
                } else { Text(radio.storage ?? "Storage unreported") }
            }.row()
            Section(heading: "Synchronization") {
                if let name = radio.joinName {
                    Text("Join Pocket’s hidden network").font(.headline)
                    Text(name).font(.body.monospaced()).textSelection(.enabled)
                    Text("In Settings → Wi-Fi → Other…, enter the name above. Choose WPA2 and use the first eight characters of the Pocket session key. Return here after joining. This network has no internet.")
                        .font(.callout)
                } else if radio.transport == "Wi-Fi", let progress = radio.progress, progress > 0 {
                    Text("Downloading over Wi-Fi…")
                } else {
                    Text(model.status)
                }
                if let msg = model.message { Text(msg).foregroundStyle(Pal.warn) }
                if let warning = queue.warning, warning != model.message { Text(warning).foregroundStyle(Pal.warn) }
                if let d = radio.progress, radio.joinName == nil {
                    ProgressView(value: d) {
                        Text("Downloading")
                    } currentValueLabel: {
                        Text(d, format: .percent.precision(.fractionLength(0)))
                    }
                }
                if let u = queue.progress { ProgressView("Uploading", value: u) }
                LabeledContent("To download", value: model.remaining.map(String.init) ?? "Unknown")
                LabeledContent("To upload", value: String(queue.ledger.pending.count))
                LabeledContent("To verify", value: String(queue.ledger.awaitingVerification.count))
                if !queue.ledger.awaitingVerification.isEmpty {
                    if let warning = model.verificationWarning {
                        Text(warning).foregroundStyle(Pal.warn)
                    }
                    Text("This iPhone keeps each copy until it downloads and checks the server audio. Sign in and leave the app open on unmetered Wi-Fi after uploads finish.")
                        .font(.caption).foregroundStyle(Pal.muted)
                    if model.verifying { ProgressView("Checking server copies…") }
                    else {
                        Button("Verify server copies") { model.verifyUploads(retry: true) }
                            .disabled(!model.canVerify)
                    }
                }
                LabeledContent("Last sync", value: queue.ledger.last?.formatted() ?? "None")
                LabeledContent("Server", value: model.available.map { $0 ? "Reachable" : "Unavailable" } ?? "Unchecked")
                LabeledContent("Transfer", value: radio.progress != nil ? radio.transport ?? "Starting" : "Idle")
                Button {
                    Task { await model.sync() }
                } label: {
                    Label(model.busy ? "Checking Pocket…" : "Sync Now", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity, minHeight: Pal.touch)
                }.buttonStyle(.brand).disabled(model.busy)
            }.row()
            Section(heading: "Device") {
                LabeledContent("Firmware", value: radio.firmware ?? "Unreported")
                LabeledContent("Wi-Fi firmware", value: radio.wifiFirmware ?? "Unreported")
                LabeledContent("Bluetooth signal", value: radio.rssi.map { "\($0) dBm" } ?? "Unreported")
                ForEach(radio.speed.keys.sorted(), id: \.self) { name in
                    LabeledContent("Last " + name, value: String(format: "%.1f KiB/s", (radio.speed[name] ?? 0) / 1024))
                }
            }.row()
            // What the library knows. Requested and applied are different facts and stay separate.
            Section {
                if let g = model.gateway {
                    LabeledContent("Last heartbeat", value: ago(g.updated))
                    LabeledContent("Last sync", value: ago(g.last_sync))
                    LabeledContent("Battery", value: g.battery.map { "\(Int($0))%" } ?? "Unreported")
                    LabeledContent("Storage", value: megabytes(g.used_mb, g.total_mb))
                    LabeledContent("Transfer method requested", value: Self.name(g.preference))
                    LabeledContent("Transfer method applied", value: Self.name(g.applied))
                    if let error = g.last_error { Text("Last error: " + error).foregroundStyle(Pal.warn) }
                } else {
                    Text(model.isSignedIn ? "No report from this iPhone yet. Run Sync Now." : "Sign in to see the library's view.")
                        .foregroundStyle(Pal.muted)
                }
            } header: { Heading("Library report") } footer: {
                Text("Requested is set in the web app. Applied is reported by this iPhone on its next heartbeat.")
            }.row()
            Section {
                LabeledContent("Recording stop received", value: radio.lastStop?.formatted(date: .abbreviated, time: .standard) ?? "Not observed")
                LabeledContent("File list received", value: radio.lastList?.formatted(date: .abbreviated, time: .standard) ?? "Not observed")
            } header: { Heading("Bluetooth activity") } footer: {
                Text("This app session only. Pocket can be checked without receiving a stop notification. Check To upload and To verify separately.")
            }.row()
            NavigationLink("Health & diagnostics") { Health() }.row()
            Button("Run setup again") { model.setup = true }.disabled(model.busy).row()
        }.screen().navigationTitle("Pocket").task { await model.loadAdmin() }
    }
    static func name(_ value: String?) -> String {
        switch value {
        case "auto": return "Automatic"
        case "bluetooth": return "Bluetooth only"
        case nil: return "Unreported"
        default: return value ?? "Unreported"
        }
    }
}
struct CheckRow: View {
    let check: Check
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent(check.id) { Text(check.result.rawValue).foregroundStyle(check.result.color).bold() }
            if check.result != .passed { Text(check.tip).font(.caption).foregroundStyle(Pal.muted) }
        }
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
            }.disabled(running || model.busy).frame(minHeight: Pal.touch).row()
            ForEach(checks) { CheckRow(check: $0) }.row()
            Section(heading: "Redacted report") {
                Text(report).font(.caption.monospaced()).textSelection(.enabled)
                #if os(iOS)
                    Button("Copy report") { UIPasteboard.general.string = report }
                #endif
            }.row()
        }.screen().navigationTitle("Health")
    }
}
struct Preferences: View {
    @EnvironmentObject var model: Model
    var body: some View {
        Section {
            Picker("Method", selection: $model.method) {
                ForEach(Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("Use cellular for uploads", isOn: $model.cellular)
            Toggle("Background sync", isOn: $model.background)
        } header: { Heading("Transfer") } footer: {
            Text(
                "With Automatic, Sync Now may ask you to join Pocket’s hidden Wi-Fi network. If you skip it, the app retries over Bluetooth. Background checks use Bluetooth, and their timing depends on iOS. Choose Bluetooth only to stay on your normal network. Changes apply to new transfers."
            )
        }.row()
    }
}
struct SettingsScreen: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var queue: Uploads
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var radio: Radio
    @State private var note: String?
    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.isSignedIn ? "Signed in" + (model.account.map { " as " + $0.username } ?? "") : "Library signed out")
                        .font(.headline)
                    Text(model.server.url.absoluteString).font(.subheadline).foregroundStyle(Pal.muted)
                }
                Button("Server, credentials & pairing") { model.setup = true }.disabled(model.busy)
                Toggle("Keep me signed in on this iPhone", isOn: $model.remember)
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
            } header: { Heading("Library") } footer: {
                Text("Staying signed in applies at your next sign-in. Without it, the session ends when the app is relaunched.")
            }.row()
            Section {
                Picker("Appearance", selection: Binding(get: { model.appearance }, set: { model.choose($0) })) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
            } header: { Heading("Appearance") } footer: { Text("Saved with your library so the web app matches.") }.row()
            Section(heading: "Pocket") {
                NavigationLink {
                    Dashboard()
                } label: {
                    RowLabel(
                        (radio.battery.map { "\($0)%" } ?? "Battery unreported") + " · "
                            + radio.connectionLabel, "waveform")
                }
                NavigationLink { Health() } label: { RowLabel("Health & diagnostics", "stethoscope") }
                #if os(iOS)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: { RowLabel("iOS permissions", "hand.raised") }
                        .accessibilityHint("Bluetooth, background refresh and local network")
                #endif
            }.row()
            Preferences()
            if model.isSignedIn { processing }
            Section {
                LabeledContent("Offline conversations", value: String(library.recent.count))
                if let warning = library.warning { Text(warning).foregroundStyle(Pal.warn) }
                Button("Clear offline library") {
                    do {
                        try model.clearOffline()
                        note = "Offline copies cleared. Uploads retained."
                    } catch { note = "Unable to clear offline copies." }
                }
                if let note { Text(note) }
            } header: { Heading("Private storage") } footer: {
                Text(
                    "The latest timeline, tasks, memories, people and up to 39 opened conversations are encrypted on this phone. They refresh on reconnect. Pending edits and recordings are stored separately and survive clearing this cache."
                )
            }.row()
            Section {
                Link("Advanced administration ↗", destination: model.server.url)
            } footer: { Text("Opens the web app for passwords, upload keys and advanced administration.") }.row()
        }.screen().navigationTitle("Settings").task { await model.loadAdmin() }.refreshable { await model.loadAdmin() }
    }
    @ViewBuilder var processing: some View {
        Section(heading: "Processing & AI") {
            if model.isSignedIn {
                NavigationLink { AIProviders() } label: { RowLabel("AI Providers", "sparkles") }
                NavigationLink {
                    ProcessingStudio()
                } label: {
                    LabeledContent { Text(model.board.map {
                        String($0.issues.count + $0.conversations.count) + " to review"
                    } ?? "View jobs") } label: { RowLabel("Processing Studio", "waveform.path.ecg") }
                }
            }
            LabeledContent("Worker", value: model.info?.worker?.capitalized ?? "Unreported")
            LabeledContent("Speech model", value: model.board?.models?.stt ?? "Unreported")
            LabeledContent("Summary model", value: model.board?.models?.llm ?? "Unreported")
            LabeledContent("Recordings", value: model.info?.recordings.map(String.init) ?? "Unreported")
            LabeledContent(
                "Original audio",
                value: model.info?.audio_bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "Unreported")
            LabeledContent("Retention", value: model.info?.retention?.capitalized ?? "Unreported")
        }.row()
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
    @State private var libraryOnly = true
    @State private var deviceKey = ""
    @FocusState private var editingDeviceKey: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var triedScan = false
    @State private var step = 0
    @State private var pending = false
    @State private var error: String?
    let headings = ["Connect to server", "Find Pocket", "Sync preferences", "Initial checks"]
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ProgressView(value: Double(step + 1), total: 4) {
                        Text("Step \(step + 1) of 4").font(.caption.weight(.semibold)).foregroundStyle(Pal.muted)
                    }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                }
                Group {
                    if let error { Text(error).foregroundStyle(Pal.warn) }
                    if step == 0 { account }
                    if step == 1 {
                        if model.server.upload.isEmpty {
                            Text("No upload key saved. Go back to create one before syncing.").foregroundStyle(
                                Pal.warn)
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
                        ForEach(model.checks) { CheckRow(check: $0) }
                        Button("Finish setup") { finish() }.buttonStyle(.brand)
                    }
                    if pending && step != 1 { ProgressView("Checking…") }
                }.row()
            }.screen().navigationTitle(headings[step])
                .toolbar {
                    if step > 0 {
                        Button("Back") {
                            radio.stopScan()
                            triedScan = false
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
            .onChange(of: scenePhase) { _, phase in
                if phase == .background && radio.findingPocket {
                    radio.stopScan()
                    triedScan = false
                }
            }
            .onDisappear { radio.stopScan() }.interactiveDismissDisabled(pending)
    }
    var account: some View {
        Group {
            Section {
                TextField("HTTPS server", text: $origin).autocorrectionDisabled()
                TextField("Username", text: $user).textContentType(.username).autocorrectionDisabled()
                SecureField("Password", text: $password).textContentType(.password)
                Toggle("Keep me signed in on this iPhone", isOn: $model.remember)
            } header: { Heading("Server") } footer: {
                Text("Sign in for your private library. Leave credentials blank to reuse this server’s saved session.")
            }
            Section {
                Toggle("Set up device sync", isOn: Binding(get: { !libraryOnly }, set: { libraryOnly = !$0 }))
                if !libraryOnly {
                    Toggle("Create a new iPhone key", isOn: $generate)
                    if !generate { SecureField("Existing iPhone key", text: $key) }
                }
            } header: { Heading("Pocket sync") } footer: {
                Text(libraryOnly ? "Browse the library without pairing a Pocket. Existing sync settings stay in place."
                    : "If this is your first sign-in, create a dedicated iPhone key for sync. An upload key alone cannot open the library.")
            }
            Section {
                Button {
                    Task {
                        pending = true
                        error = nil
                        defer { pending = false }
                        do {
                            try await model.connect(
                                origin: origin, user: user, password: password, key: libraryOnly ? "" : key,
                                generate: !libraryOnly && generate, libraryOnly: libraryOnly)
                            user = ""
                            password = ""
                            key = ""
                            generate = false
                            if libraryOnly {
                                guard model.isSignedIn else { throw Problem("Enter your username and password.") }
                                finish()
                            } else { step = 1 }
                        } catch { self.error = model.explain(error) }
                    }
                } label: {
                    Text(libraryOnly ? "Open library" : "Verify and continue").fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.brand).disabled(pending)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
        }
    }
    var pairing: some View {
        Group {
            Section(heading: "Bluetooth") {
                Text(
                    "Wait until the Mac releases Pocket. Use the existing 16-character session key from the Mac. Leave blank to reuse a saved key on this phone."
                )
                SecureField("Pocket session key", text: $deviceKey)
                    .focused($editingDeviceKey).submitLabel(.done)
                    .onSubmit { editingDeviceKey = false }
                Button {
                    editingDeviceKey = false
                    error = nil
                    if radio.findingPocket && radio.power == .poweredOn {
                        radio.stopScan()
                        triedScan = false
                    } else {
                        triedScan = true
                        radio.scan(forSetup: true)
                    }
                } label: {
                    Text(radio.findingPocket && radio.power == .poweredOn ? "Stop scan"
                         : triedScan ? "Scan again" : "Allow Bluetooth and scan")
                        .frame(maxWidth: .infinity, minHeight: Pal.touch)
                }.buttonStyle(.brand).disabled(pending)
                if pending {
                    ProgressView("Connecting to Pocket…")
                } else if triedScan {
                    switch radio.power {
                    case .unauthorized:
                        Text("Allow OpenPocketPro in Settings → Privacy & Security → Bluetooth.")
                    case .poweredOff:
                        Text("Turn on Bluetooth in iPhone Settings.")
                    case .unsupported:
                        Text("Bluetooth Low Energy is unavailable on this device.")
                    case .poweredOn:
                        if !radio.nearby.isEmpty {
                            Text("Select your Pocket below to check the session key.")
                        } else if radio.findingPocket {
                            ProgressView("Scanning for Pocket…")
                        } else {
                            Text("No Pocket found. Keep it close, stop recording and disconnect other Pocket apps or the Mac gateway. Then scan again.")
                        }
                    default:
                        ProgressView("Waiting for Bluetooth…")
                    }
                }
                ForEach(radio.nearby.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                    Button(
                        (radio.localNames[id] ?? radio.nearby[id]?.name ?? "Pocket") + " · "
                            + (radio.signals[id].map { "\($0) dBm" } ?? "Unknown signal")
                    ) {
                        editingDeviceKey = false
                        Task {
                            pending = true
                            error = nil
                            defer { pending = false }
                            do {
                                try radio.choose(id, deviceKey.trimmingCharacters(in: .whitespacesAndNewlines))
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
