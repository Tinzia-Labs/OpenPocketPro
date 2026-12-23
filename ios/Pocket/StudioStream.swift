import Foundation

struct StudioSnapshot: Decodable {
    struct Line: Decodable, Identifiable {
        let ordinal: Int
        let start: Double
        let text: String
        let uncertain: Int?
        let speakers: [String]
        var id: Int { ordinal }
    }

    let name, stage: String
    let diagnostic, error, transcript: String?
    let segments: [Line]
    let labels: [String: String]
    let summary: Summary?
    var terminal: Bool { stage == "ready" || stage == "failed" }

    var needsReview: Bool {
        diagnostic != nil || (stage == "ready" && !segments.isEmpty && segments.allSatisfy { ($0.uncertain ?? 0) != 0 })
    }

    func speaker(_ line: Line) -> String {
        let names = line.speakers.map { labels[$0] ?? $0 }
        return names.isEmpty ? "Unidentified" : names.joined(separator: ", ")
    }
}

/// Decode only complete SSE events. A heartbeat or an unterminated frame is never a result.
struct StudioEvents {
    private var line = Data()
    private var payload = Data()
    private var event = ""
    private var afterCR = false

    mutating func consume(_ byte: UInt8) throws -> StudioSnapshot? {
        if afterCR && byte == 10 { afterCR = false; return nil }
        afterCR = byte == 13
        guard afterCR || byte == 10 else {
            guard line.count + payload.count < 16 * 1024 * 1024 else {
                throw Problem("The live update is too large. Open this recording in the web app.")
            }
            line.append(byte)
            return nil
        }
        if line.isEmpty {
            defer { event = ""; payload.removeAll() }
            guard !payload.isEmpty else { return nil }
            if event == "unavailable" {
                if payload == Data("401".utf8) { throw SessionExpired() }
                throw Problem("Recording unavailable. Refresh Processing Studio.")
            }
            guard event.isEmpty || event == "message" else { return nil }
            return try JSONDecoder().decode(StudioSnapshot.self, from: payload)
        }
        defer { line.removeAll(keepingCapacity: true) }
        guard line.first != 58, let colon = line.firstIndex(of: 58) else { return nil }
        let key = line[..<colon]
        var value = line[(colon + 1)...]
        if value.first == 32 { value = value.dropFirst() }
        if key.elementsEqual("event".utf8) {
            event = String(decoding: value, as: UTF8.self)
        } else if key.elementsEqual("data".utf8) {
            if !payload.isEmpty { payload.append(10) }
            payload.append(contentsOf: value)
        }
        return nil
    }
}

extension Server {
    /// Each event replaces the previous attempt's output. Do not save raw events to disk.
    func followStudio(_ id: String, update: @MainActor (StudioSnapshot) -> Void) async throws {
        let session = token
        guard !session.isEmpty else { throw SessionExpired() }
        guard id.utf8.count == 64, id.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw Problem("Invalid recording reference.")
        }
        var request = try request("/api/recordings/" + id + "/studio")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 35
        let (bytes, response) = try await Self.network.bytes(for: request)
        let connection = bytes.task
        defer { connection.cancel() }
        if (response as? HTTPURLResponse)?.statusCode == 401 { throw SessionExpired() }
        guard try check(response).mimeType == "text/event-stream" else {
            throw Problem("Live updates unavailable. Refresh Processing Studio.")
        }
        try await withTaskCancellationHandler {
            var events = StudioEvents()
            for try await byte in bytes {
                if let state = try events.consume(byte) {
                    try Task.checkCancellation()
                    guard token == session else { throw CancellationError() }
                    await update(state)
                    if state.terminal { return }
                }
            }
            throw URLError(.networkConnectionLost)
        } onCancel: {
            connection.cancel()
        }
    }
}
