import Foundation

extension Server {
    func originalRequest(_ id: String) throws -> URLRequest {
        guard id.utf8.count == 64, id.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw Problem("Invalid recording reference.")
        }
        return try request("/api/recordings/" + id + "/audio")
    }

    /// Keep the original format. Never rename an imported WAV or M4A to MP3.
    static func exportName(_ name: String, mime: String?, id: String) throws -> String {
        let types = ["audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/wav": "wav",
                     "video/mp4": "mp4", "audio/webm": "webm"]
        guard let ext = types[mime ?? ""] else { throw Problem("Unexpected audio format.") }
        let stem = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        return (Wire.safe(stem) && !stem.hasPrefix(".") ? stem : "Pocket-" + String(id.prefix(12))) + "." + ext
    }

    func exportOriginal(_ part: Conversation.Part) async throws -> URL {
        try await verifiedOriginal(part.recording, name: part.file)
    }

    @discardableResult
    static func verifyOriginal(_ file: URL, id: String, status: Int) throws -> StoredOriginal {
        try StoredOriginal(download: file, expected: id, status: status)
    }

    static func restrictVerification(_ request: inout URLRequest) {
        request.setValue("1", forHTTPHeaderField: "X-Pocket-Verify")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.allowsCellularAccess = false
        request.allowsExpensiveNetworkAccess = false
        request.allowsConstrainedNetworkAccess = false
    }

    /// Only the signed-in owner can read a recording. Never use the upload key here.
    func readBack(_ id: String) async throws -> StoredOriginal {
        let login = token
        var request = try originalRequest(id)
        Self.restrictVerification(&request)
        let (temp, response) = try await Self.network.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Task.checkCancellation()
        guard !login.isEmpty, token == login, (response as? HTTPURLResponse)?.statusCode != 401 else {
            throw SessionExpired()
        }
        let reply = try check(response)
        let proof = try Self.verifyOriginal(temp, id: id, status: reply.statusCode)
        try Task.checkCancellation()
        guard token == login else { throw SessionExpired() }
        return proof
    }

    /// Playback and sharing both consume one complete, verified response.
    /// The caller owns the returned file and its private temporary directory.
    func verifiedOriginal(_ id: String, name: String = "Pocket.mp3") async throws -> URL {
        let login = token
        let request = try originalRequest(id)
        let (temp, response) = try await Self.network.download(for: request)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: temp) }
        try Task.checkCancellation()
        guard !login.isEmpty, token == login, (response as? HTTPURLResponse)?.statusCode != 401 else {
            throw SessionExpired()
        }
        let reply = try check(response)
        let name = try Self.exportName(name, mime: reply.mimeType, id: id)
        try Self.verifyOriginal(temp, id: id, status: reply.statusCode)
        guard token == login else { throw SessionExpired() }
        let folder = try Files.directory("Playback").appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent(name)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            #if os(iOS)
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temp.path)
            #endif
            try Task.checkCancellation()
            try fm.moveItem(at: temp, to: file)
            return file
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
}

#if os(iOS)
import SwiftUI
import UIKit

private struct ShareOriginal: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct OriginalDownload: View {
    @EnvironmentObject private var model: Model
    let sources: [Conversation.Part]
    let offline: Bool
    @State private var selection: Conversation.Part?
    @State private var file: URL?
    @State private var sharing = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading) {
            if selection != nil {
                HStack {
                    ProgressView("Downloading original…")
                    Button("Cancel") { selection = nil }.buttonStyle(.borderless)
                }
            } else if sources.count > 1 {
                Menu {
                    ForEach(Array(sources.enumerated()), id: \.element.recording) { i, part in
                        Button("\(i + 1) · \(part.file)") { selection = part }
                    }
                } label: { label }
                .buttonStyle(.bordered).disabled(offline)
            } else if let part = sources.first {
                Button { selection = part } label: { label }
                    .buttonStyle(.bordered).disabled(offline)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Pal.warn) }
        }
        .task(id: selection?.recording) {
            guard let selection else { return }
            error = nil
            defer { if !Task.isCancelled { self.selection = nil } }
            do {
                let url = try await model.server.exportOriginal(selection)
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    return
                }
                file = url
                sharing = true
            } catch {
                if !Task.isCancelled { self.error = model.explain(error) }
            }
        }
        .sheet(isPresented: $sharing, onDismiss: {
            if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            file = nil
        }) {
            if let file { ShareOriginal(file: file) }
        }
    }

    private var label: some View {
        Label("Download", systemImage: "square.and.arrow.down").labelStyle(.tight)
            .frame(maxWidth: .infinity, minHeight: 32)
            .accessibilityLabel("Download original")
            .accessibilityHint("Save the full recording to Files or share it.")
    }
}
#endif
