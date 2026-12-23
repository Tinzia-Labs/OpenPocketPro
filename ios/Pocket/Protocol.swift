import CryptoKit
import Foundation

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    static let invalid = Problem("Incomplete or invalid Pocket response. Keep Pocket nearby and retry.")
    static let disconnected = Problem("Pocket disconnected. Check range and the other gateway.")
    static let wifi = Problem("Wi-Fi unavailable. Join the Pocket network in Settings and retry.")
}

extension Data {
    var sha: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

struct Clip: Codable, Hashable {
    let day, stamp: String
    let seconds: Int
    var filename: String { stamp + ".mp3" }
    var request: String { "U&\(day)&\(stamp)" }
    var order: String { day + (stamp.hasPrefix("PH") ? "20" + stamp.dropFirst(2) : stamp) }
    var identity: String { "\(day)/\(stamp)/\(seconds)" }
}

enum Wire {
    // The advertised local name and CoreBluetooth's cached name can differ.
    static func pocketName(advertised: String?, cached: String?) -> String? {
        [advertised, cached].compactMap { $0 }.first { $0.uppercased().hasPrefix("PKT01") }
    }

    static let limit = 256 * 1024 * 1024
    static let marker = Data([0xba, 0x5a, 2, 0x8f, 4, 0xba, 0x5a, 2, 0x8f, 4])
    static func validKey(_ key: String) -> Bool {
        key.utf8.count == 16 && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
    static func messages(_ bytes: Data) -> [[String]] {
        String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\0", with: "")
            .components(separatedBy: "MCU&").dropFirst().map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "&")
            }
    }
    static func safe(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 100 && s != "." && s != ".."
            && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }
    private static func counted(_ messages: [[String]], kind: String, end: String) throws -> [[String]] {
        let entries = messages.filter { $0.first == kind }
        guard let done = messages.last(where: { $0.first == end }), done.count == 2,
            Int(done[1]) == entries.count
        else { throw Problem.invalid }
        return entries
    }
    static func listing(_ messages: [[String]]) throws -> [String] {
        try counted(messages, kind: "DIRS", end: "DIRS_SUM").map { fields in
            guard fields.count == 2, safe(fields[1]) else { throw Problem.invalid }
            return fields[1]
        }
    }
    static func files(_ messages: [[String]], day: String) throws -> [Clip] {
        try counted(messages, kind: "F", end: "LIST").map { fields in
            guard fields.count >= 4, fields[1] == day, safe(day), safe(fields[2]),
                let seconds = Int(fields[3]), (0...864000).contains(seconds)
            else { throw Problem.invalid }
            return Clip(day: day, stamp: fields[2], seconds: seconds)
        }
    }
    static func verify(_ data: Data, expected: Int, raw: Int, seconds: Int, wifi: Bool) throws -> Data {
        guard (12...limit).contains(expected), raw == expected else { throw Problem.invalid }
        var mp3 = data
        if wifi {
            guard data.count == expected + marker.count, data.suffix(marker.count) == marker else {
                throw Problem.invalid
            }
            mp3.removeLast(marker.count)
        } else if let sync = mp3.range(of: Data([0xff, 0xf3])) {
            mp3 = Data(mp3[sync.lowerBound...])
        }
        guard mp3.count >= max(12, seconds * 2000),
            mp3.starts(with: [0xff, 0xf3]) || mp3.starts(with: "ID3".utf8)
        else { throw Problem.invalid }
        return mp3
    }
}

// Firmware 1.8.9 counts a duplicated short block tail in MCU&U.
struct BLEBuffer {
    private(set) var raw = 0, data = Data()
    private var tail: Data?
    private var largest = 0
    mutating func add(_ packet: Data) {
        raw += packet.count
        let duplicate = tail == packet
        tail = nil
        guard !duplicate, raw <= Wire.limit else { return }
        data.append(packet)
        largest = max(largest, packet.count)
        if data.count % 4096 == 0 && packet.count < largest { tail = packet }
    }
}

struct Pending: Codable, Equatable {
    let file: String, fingerprint: String, hash: String
}
struct Ledger: Codable {
    var pending = [Pending]()
    var sent = Set<String>()
    // Optional on disk so an existing paired phone can load its old ledger.
    private var readbacks: [Pending]?
    var awaitingVerification: [Pending] {
        get { readbacks ?? [] }
        set { readbacks = newValue.isEmpty ? nil : newValue }
    }
    var last: Date?
    // Before Pocket answers, we know the local queue but cannot assert an empty recorder backlog.
    func reportedPending(downloads: Int?) -> Int? {
        if let downloads { return downloads + pending.count }
        return pending.isEmpty ? nil : pending.count
    }
    func needs(_ key: String) -> Bool { !sent.contains(key) && !pending.contains { $0.fingerprint == key } }
    mutating func confirm(file: String, returned: String) throws {
        guard let index = pending.firstIndex(where: { $0.file == file }), pending[index].hash == returned
        else { throw Problem("Upload checksum mismatch. File retained.") }
        let entry = pending.remove(at: index)
        sent.insert(entry.fingerprint)
        awaitingVerification.append(entry)
        last = Date()
    }
}


/// A POST receipt is never proof of the bytes stored at the destination.
struct StoredOriginal {
    let hash: String
    init(download: URL, expected: String, status: Int) throws {
        guard status == 200, try Data(contentsOf: download, options: .mappedIfSafe).sha == expected else {
            throw Problem("Audio integrity check failed. Keep the recording on Pocket and check the server copy.")
        }
        hash = expected
    }
}
