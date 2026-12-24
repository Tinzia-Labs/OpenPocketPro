import SwiftUI

private struct ProviderStatus: Decodable {
    struct Choice: Decodable {
        let slug: String
        let name: String
    }
    let connected, ready, limited: Bool
    let local: String
    let email, model, notice, result: String?
    let routes: [String: String]
    let models: [Choice]
}

private let analysisNames = [
    "summary": "Conversation summary", "briefing": "Daily briefing",
    "tasks": "Task extraction", "memory": "Memory extraction", "assistant": "Assistant question"
]
private let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

private extension Server {
    func provider<T: Decodable>(_ path: String, _ body: [String: Any]? = nil) async throws -> T {
        var req = try request("/api/providers" + path, body: body)
        req.timeoutInterval = 150
        let (data, response) = try await Self.network.data(for: req)
        if let status = response as? HTTPURLResponse, !(200..<300).contains(status.statusCode),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let detail = object["detail"] as? String {
            throw Problem(detail)
        }
        _ = try check(response)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

struct AIProviders: View {
    private struct Pair: Decodable { let code: String }
    @EnvironmentObject private var model: Model
    @State private var config: ProviderStatus?
    @State private var code = ""
    @State private var chosen = ""
    @State private var creditsOff = false
    @State private var busy = false
    @State private var warning: String?
    @State private var disconnect = false
    var body: some View {
        Form {
            if busy { ProgressView("Checking provider…") }
            if let warning { Text(warning).foregroundStyle(Pal.warn) }
            if let config {
                Section(heading: "Ollama · default") {
                    LabeledContent("Local model", value: config.local)
                    Button("Check local availability") { update("/local", [:]) }
                    Text("Automatic processing stays local. These choices apply to analyses you start and review.")
                        .font(.footnote)
                }
                Section(heading: "ChatGPT") {
                    if config.connected {
                        Text(config.email ?? "Account connected")
                        Link("Manage usage", destination: usageURL)
                        if config.limited { Text("Limit reached. Review usage before retesting.").foregroundStyle(Pal.warn) }
                        Button("Refresh available models") { update("/available", [:]) }
                        if !config.models.isEmpty {
                            Picker("Model", selection: $chosen) {
                                ForEach(config.models, id: \.slug) { choice in
                                    Text(choice.name).tag(choice.slug)
                                }
                            }
                            Text("Using ChatGPT plan. In Manage usage, disable credits and set the app limit below 100%.")
                            Toggle("I confirmed credits are off", isOn: $creditsOff)
                            Button("Test with synthetic text and select") {
                                update("/check", ["model": chosen, "credits_off": creditsOff])
                            }.disabled(!creditsOff || chosen.isEmpty)
                            if let selected = config.model { LabeledContent("Tested model", value: selected) }
                        }
                        Button("Disconnect ChatGPT", role: .destructive) { disconnect = true }
                    } else {
                        Text("Connect your own ChatGPT plan through the Mac helper. No recording is shared during sign-in.")
                        Button("Continue with ChatGPT") { pair() }
                        if !code.isEmpty {
                            Text("On your Mac, run the helper from the project folder. Enter this one-time code privately within 15 minutes.")
                            Text(".venv-chatgpt/bin/python -m lab.connect_chatgpt --open --server " + model.server.url.absoluteString)
                                .font(.caption.monospaced()).textSelection(.enabled)
                            Text(code).font(.body.monospaced()).textSelection(.enabled).privacySensitive()
                            Button("Check connection") { update("") }
                        }
                    }
                }
                if let message = config.notice { Text(message) }
                if let output = config.result { Text(output).font(.caption).textSelection(.enabled) }
                Section(heading: "Manual analyses") {
                    ForEach(["summary", "briefing", "tasks", "memory", "assistant"], id: \.self) { task in
                        Picker(analysisNames[task]!, selection: Binding(
                            get: { config.routes[task] ?? "ollama" },
                            set: { update("/route", ["task": task, "provider": $0]) }
                        )) {
                            Text("Ollama").tag("ollama")
                            Text("ChatGPT").tag("chatgpt").disabled(!config.ready)
                        }
                    }
                    Text("Review each selection before sending. No audio, automatic uploads or paid fallback.")
                        .font(.footnote)
                }
            } else if !busy { Button("Retry") { update("") } }
        }
        .disabled(busy).navigationTitle("AI Providers").task { update("") }
        .confirmationDialog("Disconnect ChatGPT and reset analysis choices to Ollama?", isPresented: $disconnect) {
            Button("Disconnect", role: .destructive) { update("/disconnect", [:]) }
        }
    }

    private func update(_ path: String, _ body: [String: Any]? = nil) {
        guard !busy else { return }
        busy = true
        warning = nil
        Task {
            defer { busy = false }
            do {
                let result: ProviderStatus = try await model.server.provider(path, body)
                config = result
                chosen = result.model ?? result.models.first?.slug ?? ""
                if result.connected { code = "" }
                if path == "/disconnect" { creditsOff = false }
            } catch {
                warning = model.explain(error)
                config = try? await model.server.provider("")
            }
        }
    }

    private func pair() {
        busy = true
        warning = nil
        Task {
            defer { busy = false }
            do {
                let pair: Pair = try await model.server.provider("/pair", [:])
                code = pair.code
            } catch { warning = model.explain(error) }
        }
    }
}

struct AnalysisReview: View {
    private struct Preview: Decodable {
        let model, provider, ticket, text: String
    }
    private struct Answer: Decodable { let result: String; let seconds: Double }
    @EnvironmentObject private var model: Model
    let source: String
    var briefing = false
    @State private var selected = "summary"
    @State private var question = ""
    @State private var preview: Preview?
    @State private var answer: Answer?
    @State private var busy = false
    @State private var warning: String?

    private var task: String { briefing ? "briefing" : selected }
    var body: some View {
        Form {
            if !briefing {
                Picker("Analysis", selection: $selected) {
                    ForEach(["summary", "tasks", "memory", "assistant"], id: \.self) {
                        Text(analysisNames[$0]!).tag($0)
                    }
                }
                if selected == "assistant" {
                    TextField("Question about this conversation", text: $question, axis: .vertical)
                }
            }
            if busy { ProgressView("Working…") }
            if let warning {
                Text(warning).foregroundStyle(Pal.warn)
                Link("Manage ChatGPT usage", destination: usageURL)
            }
            if let answer {
                Section(heading: "Result · " + String(format: "%.1f s", answer.seconds)) {
                    Text(answer.result).textSelection(.enabled)
                    Text("Preview only. Your library is unchanged.").font(.footnote)
                }
            }
            if let preview {
                let cloud = preview.provider == "chatgpt"
                Section(heading: cloud ? "Using ChatGPT plan" : "Local Ollama") {
                    Text(preview.model)
                    if cloud { Link("Manage usage", destination: usageURL) }
                    Text(preview.text).textSelection(.enabled).privacySensitive()
                    Button(cloud ? "Send this text to ChatGPT once" : "Run locally") { run(preview) }
                    Button("Cancel", role: .cancel) { self.preview = nil }
                }
            } else {
                Button(briefing ? "Preview today’s summaries" : "Preview selected transcript") { run(nil) }
                    .disabled(task == "assistant" && question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                NavigationLink("AI Providers") { AIProviders() }
            }
        }.navigationTitle(briefing ? "Daily briefing" : "Analyze conversation").disabled(busy)
            .onChange(of: selected) { _, _ in clear() }
            .onChange(of: question) { _, _ in clear() }
            .onChange(of: source) { _, _ in clear() }
    }

    private func clear() { preview = nil; answer = nil; warning = nil }

    private func run(_ reviewed: Preview?) {
        guard !busy else { return }
        var payload: [String: Any] = ["task": task, "source": source, "question": task == "assistant" ? question : ""]
        clear()
        busy = true
        Task {
            defer { busy = false }
            do {
                if let reviewed {
                    payload["ticket"] = reviewed.ticket
                    payload["send_to_chatgpt"] = reviewed.provider == "chatgpt"
                    answer = try await model.server.provider("/run", payload)
                } else {
                    preview = try await model.server.provider("/preview", payload)
                }
            } catch { warning = model.explain(error) }
        }
    }
}
