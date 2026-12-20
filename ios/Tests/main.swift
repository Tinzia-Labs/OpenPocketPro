import Foundation

func reject<T>(_ block: () throws -> T) {
    do {
        _ = try block()
        fatalError("Accepted invalid input")
    } catch {}
}
let day = "2026-03-28"
let entries = Wire.messages(Data("MCU&DIRS&2026-03-28\0MCU&DIRS_SUM&001".utf8))
let dirs = try Wire.listing(entries)
precondition(dirs == [day])
reject { try Wire.listing([["DIRS", "../"], ["DIRS_SUM", "1"]]) }
reject { try Wire.listing([["DIRS", day]]) }
let lines = Wire.messages(Data("MCU&F&2026-03-28&PH260328001919&1MCU&LIST&001".utf8))
let clips = try Wire.files(lines, day: day)
precondition(clips.first?.request == "U&2026-03-28&PH260328001919")
reject { try Wire.files([["F", day, "bad&name", "1"], ["LIST", "1"]], day: day) }
reject { try Wire.files([["LIST", "2"]], day: day) }
reject { try Wire.files(lines, day: "2026-03-29") }
precondition(Wire.validKey(String(repeating: "X", count: 16)))
precondition(!Wire.validKey("123456789012345&"))
var buffer = BLEBuffer()
let head = Data([255, 243]) + Data(repeating: 0, count: 242)
for _ in 0..<16 { buffer.add(head) }
let tail = Data(repeating: 4, count: 192)
buffer.add(tail)
buffer.add(tail)
precondition(buffer.data.count == 4096 && buffer.raw == 4288)
let ble = try Wire.verify(buffer.data, expected: 4288, raw: buffer.raw, seconds: 1, wifi: false)
let wifi = try Wire.verify(ble + Wire.marker, expected: 4096, raw: 4096, seconds: 1, wifi: true)
precondition(ble.sha == wifi.sha)
reject { try Wire.verify(ble, expected: 4288, raw: 4096, seconds: 1, wifi: false) }
reject { try Wire.verify(ble, expected: 4096, raw: 4096, seconds: 1, wifi: true) }
reject { try Wire.verify(ble + Data(count: 10), expected: 4096, raw: 4096, seconds: 1, wifi: true) }
reject { try Wire.verify(ble, expected: 4096, raw: 4096, seconds: 120, wifi: false) }
var queue = Ledger()
let clip = clips[0]
queue.pending.append(Pending(file: clip.filename, fingerprint: clip.identity, hash: ble.sha))
let bytes = try JSONEncoder().encode(queue)
var restored = try JSONDecoder().decode(Ledger.self, from: bytes)
precondition(!restored.needs(clip.identity))
reject { try restored.confirm(file: clip.filename, returned: "wrong") }
precondition(restored.pending.count == 1 && restored.sent.isEmpty)
try restored.confirm(file: clip.filename, returned: wifi.sha)
precondition(restored.pending.isEmpty && !restored.needs(clip.identity))
reject { try Server("http://example.test") }
reject { try Server("https://user@example.test") }
reject { try Server("https://example.test/private") }
let origin = try Server("https://example.test/")
precondition(origin.url.absoluteString == "https://example.test")
print("PASS · BLE framing, counts, keys, block repeats, Wi-Fi trailer, integrity, durable receipts, origins")
if CommandLine.arguments.count > 1 {
    func fixture<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        let url = URL(fileURLWithPath: CommandLine.arguments[1] + name + ".json")
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
    let page = try fixture(Page.self, "timeline")
    let conversation = try fixture(Conversation.self, "conversation")
    let people = try fixture([Person].self, "people")
    let voices = try fixture(Voices.self, "voices")
    let results = try fixture(Matches.self, "search")
    precondition(results.results.first?.kind == "conversation")
    _ = try fixture(Processing.self, "processing")
    precondition(
        !page.days.isEmpty && conversation.sources.count > 1 && !people.isEmpty && !voices.items.isEmpty)
    print("PASS · server timeline, multi-file conversation, people, voices, processing")
}
