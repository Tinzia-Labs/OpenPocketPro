import CoreBluetooth
import SwiftUI

#if os(iOS)
    import UIKit
#endif

@main struct PocketApp: App {
    #if os(iOS)
        @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    #endif
    @StateObject private var model = Model.shared
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Shell()
                .environmentObject(model).environmentObject(model.radio).environmentObject(model.queue).environmentObject(model.library)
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

/// Today, Journal, Tasks, Memory and Settings, in the order the design system defines.
struct Shell: View {
    @EnvironmentObject var model: Model
    var body: some View {
        TabView(selection: $model.tab) {
            ForEach(Tab.allCases) { tab in
                NavigationStack {
                    if tab == .settings {
                        SettingsScreen().chrome()
                    } else if model.isSignedIn {
                        switch tab {
                        case .today: Today().chrome()
                        case .journal: Journal().chrome()
                        case .tasks: Tasks().chrome()
                        default: Memory().chrome()
                        }
                    } else { SignInPrompt().chrome() }
                }.id(model.libraryID).tabItem { Label(tab.title, systemImage: tab.icon) }.tag(tab)
            }
        }.id(model.server.scope + String(model.isSignedIn))
            .sheet(isPresented: $model.searching) { NavigationStack { Find(root: true) }.environmentObject(model) }
            .sheet(isPresented: $model.setup) { Wizard() }
            .tint(Pal.accent)
            .preferredColorScheme(model.appearance.scheme)
    }
}

/// Search and a compact device indicator on every signed-in page.
struct Chrome: ViewModifier {
    @EnvironmentObject var model: Model
    @EnvironmentObject var radio: Radio
    var symbol: String {
        guard let level = radio.battery else { return "waveform.slash" }
        return level > 75 ? "battery.100percent" : level > 50 ? "battery.75percent" : level > 25 ? "battery.50percent" : "battery.25percent"
    }
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .leading) {
                NavigationLink { Dashboard() } label: {
                    Label(radio.battery.map { "\($0)%" } ?? "—", systemImage: symbol).font(.caption.monospacedDigit())
                        .foregroundStyle(radio.connected ? Pal.accent : Pal.muted)
                }.accessibilityLabel(
                    "Pocket " + (radio.battery.map { "battery \($0) percent" } ?? "battery unreported") + ", "
                        + radio.connectionLabel)
            }
            ToolbarItem(placement: .trailing) {
                if model.isSignedIn {
                    Button { model.searching = true } label: { Label("Search", systemImage: "magnifyingglass") }
                }
            }
        }
    }
}
extension View { func chrome() -> some View { modifier(Chrome()) } }
struct SignInPrompt: View {
    @EnvironmentObject var model: Model
    var body: some View {
        ContentUnavailableView {
            Label {
                Text("Private library")
            } icon: {
                Image("PocketMark").resizable().scaledToFit().frame(width: 84, height: 84)
            }
        } description: {
            Text("Sign in to read your conversations. An upload key only sends recordings.").foregroundStyle(Pal.muted)
        } actions: {
            Button("Set up OpenPocketPro") { model.setup = true }.buttonStyle(.brand)
        }.background(Pal.bg.ignoresSafeArea())
    }
}
