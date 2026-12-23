import Foundation

/// Exercise the background callback without a network request or device.
@main
struct UploadEvents {
    @MainActor static func main() async throws {
        for status in [401, 403, 408, 413, 429, 500, 502, 503, 504] {
            let issue = UploadIssue(status: status, interrupted: false)
            precondition(issue.code == "UploadHTTP" + String(status))
            precondition(issue.message.contains(String(status)))
            precondition(issue.ambiguous == [408, 502, 503, 504].contains(status))
        }
        precondition(UploadIssue(status: nil, interrupted: true).code == "UploadInterrupted")
        precondition(!UploadIssue(status: 200, interrupted: false).ambiguous)
        precondition(UploadIssue(status: 200, interrupted: true).ambiguous)
        precondition(UploadIssue(status: 9999, interrupted: false).code == "UploadReceiptInvalid")
        print("PASS · upload gateway status, interruption and invalid receipts use bounded diagnostic codes")
        var callbacks = 0
        Uploads.finishAfterReport(nil) { callbacks += 1 }
        precondition(callbacks == 1)

        var reported = false
        let fast = Task { @MainActor in
            await Task.yield()
            reported = true
        }
        await withCheckedContinuation { continuation in
            Uploads.finishAfterReport(fast, within: .seconds(1)) {
                precondition(reported)
                callbacks += 1
                continuation.resume()
            }
        }
        precondition(callbacks == 2)

        // A delayed report must neither stall iOS nor trigger a second completion.
        var release: CheckedContinuation<Void, Never>?
        let slow = Task { @MainActor in
            await withCheckedContinuation { release = $0 }
        }
        while release == nil { await Task.yield() }
        await withCheckedContinuation { continuation in
            Uploads.finishAfterReport(slow, within: .milliseconds(30)) {
                callbacks += 1
                continuation.resume()
            }
        }
        precondition(callbacks == 3)
        release?.resume()
        await slow.value
        try await Task.sleep(for: .milliseconds(50))
        precondition(callbacks == 3)
        print("PASS · missing, completed and late status reports finish once")
    }
}
