import Foundation

enum UploadRoute {
    case offline, cellular, other

    func retryNow(after previous: UploadRoute?, allowCellular: Bool) -> Bool {
        guard let previous, self != previous, self != .offline else { return false }
        return self != .cellular || allowCellular
    }
}

/// One writer on the main actor. Only verification of committed files runs off-actor.
/// The intent precedes the atomic MP3 write, so a process exit cannot strand a complete download.
struct Outbox {
    let folder: URL
    private var ledgerURL: URL { folder.appendingPathComponent("ledger.json") }
    private var intentURL: URL { folder.appendingPathComponent("staging.json") }

    func persist(_ ledger: Ledger) throws {
        try Files.write(JSONEncoder().encode(ledger), to: ledgerURL)
    }

    func restore() throws -> Ledger {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        var ledger = fm.fileExists(atPath: ledgerURL.path)
            ? try decoder.decode(Ledger.self, from: Data(contentsOf: ledgerURL)) : Ledger()
        guard fm.fileExists(atPath: intentURL.path) else { return ledger }
        let entry = try decoder.decode(Pending.self, from: Data(contentsOf: intentURL))
        let url = try location(entry.file)
        if ledger.sent.contains(entry.fingerprint) {
            // A stale staging intent must not delete a copy awaiting an authenticated read.
            if !ledger.awaitingVerification.contains(where: { $0.file == entry.file }),
                fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        } else if ledger.needs(entry.fingerprint), fm.fileExists(atPath: url.path) {
            ledger.pending.append(entry)
            try persist(ledger)
        }
        try fm.removeItem(at: intentURL)
        return ledger
    }

    private func location(_ name: String) throws -> URL {
        guard name.hasSuffix(".mp3"), name.count > 37, UUID(uuidString: String(name.prefix(36))) != nil,
            name.dropFirst(36).first == "-", Wire.safe(String(name.dropFirst(37).dropLast(4)))
        else { throw Problem.invalid }
        return folder.appendingPathComponent(name)
    }

    func enqueue(_ bytes: Data, entry: Pending, ledger: Ledger) throws -> Ledger {
        guard ledger.needs(entry.fingerprint) else { return ledger }
        guard !FileManager.default.fileExists(atPath: intentURL.path) else {
            throw Problem("Finish recovering the last recording before downloading another.")
        }
        let url = try location(entry.file)
        try Files.write(JSONEncoder().encode(entry), to: intentURL)
        try Files.write(bytes, to: url)
        var next = ledger
        next.pending.append(entry)
        try persist(next)
        try? FileManager.default.removeItem(at: intentURL)
        return next
    }

    func verifiedFile(_ entry: Pending) throws -> URL {
        let file = try location(entry.file)
        guard try Data(contentsOf: file, options: .mappedIfSafe).sha == entry.hash else {
            throw Problem("Local checksum mismatch. File retained for review.")
        }
        return file
    }

    func confirm(file: String, receipt: String, ledger: Ledger) throws -> Ledger {
        var next = ledger
        try next.confirm(file: file, returned: receipt)
        _ = try location(file)
        try persist(next)
        return next
    }

    // A lost POST response is ambiguous. An owner-authorized recording row
    // and its full, independently verified original can prove prior delivery.
    func reconcile(_ entry: Pending, serverID: String, proof: StoredOriginal, ledger: Ledger) throws -> Ledger {
        guard ledger.pending.first == entry, serverID == entry.hash, proof.hash == entry.hash else {
            throw Problem.invalid
        }
        return try confirm(file: entry.file, receipt: serverID, ledger: ledger)
    }

    func release(_ entry: Pending, proof: StoredOriginal, ledger: Ledger) throws -> Ledger {
        guard proof.hash == entry.hash, ledger.sent.contains(entry.fingerprint),
              let index = ledger.awaitingVerification.firstIndex(of: entry),
              !ledger.pending.contains(where: { $0.file == entry.file }) else { throw Problem.invalid }
        let url = try location(entry.file)
        // Receipt is already durable. If interrupted here, recovery repeats the read,
        // never the upload, and can finish even after the file was removed.
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        var next = ledger
        next.awaitingVerification.remove(at: index)
        try persist(next)
        return next
    }
}
