import Foundation

/// Exercise the background callback without a network request or device.
@main
struct UploadEvents {
    @MainActor static func main() async throws {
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
