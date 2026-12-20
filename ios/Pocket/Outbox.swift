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
            // Receipt committed just before termination.
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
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
        let url = try location(file)
        try persist(next)
        try? FileManager.default.removeItem(at: url)
        return next
    }
}
