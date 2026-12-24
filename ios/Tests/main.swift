import Foundation

func reject<T>(_ block: () throws -> T) {
    do {
        _ = try block()
        fatalError("Accepted invalid input")
    } catch {}
}
let day = "2026-03-28"
precondition(Wire.pocketName(advertised: "PKT01_Test", cached: nil) == "PKT01_Test")
precondition(Wire.pocketName(advertised: "", cached: "pkt01_Test") == "pkt01_Test")
precondition(Wire.pocketName(advertised: "Headphones", cached: nil) == nil)
precondition(Wire.pocketName(advertised: nil, cached: nil) == nil)
precondition(Wire.pocketName(advertised: "OtherPKT01", cached: "Pocket") == nil)
print("PASS · Pocket discovery name matching and unrelated device exclusion")
let events = Wire.messages(Data("MCU&STA&PH260328001919\0MCU&STO\r\n".utf8))
precondition(events == [["STA", "PH260328001919"], ["STO"]])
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
precondition(queue.reportedPending(downloads: nil) == nil)
precondition(queue.reportedPending(downloads: 0) == 0)
let clip = clips[0]
queue.pending.append(Pending(file: clip.filename, fingerprint: clip.identity, hash: ble.sha))
precondition(queue.reportedPending(downloads: nil) == 1)
precondition(queue.reportedPending(downloads: 3) == 4)
print("PASS · unlisted Pocket backlog stays unknown and local uploads remain visible")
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
reject { try origin.originalRequest("../session") }
let exportMP3 = try Server.exportName("../Pocket-01.mp3", mime: "audio/mpeg", id: ble.sha)
let exportImported = try Server.exportName("Recording.mp3", mime: "audio/mp4", id: ble.sha)
let exportFallback = try Server.exportName(".hidden.mp3", mime: "audio/mpeg", id: ble.sha)
precondition(exportMP3 == "Pocket-01.mp3" && exportImported == "Recording.m4a")
precondition(exportFallback == "Pocket-" + String(ble.sha.prefix(12)) + ".mp3")
reject { try Server.exportName("x.mp3", mime: "text/html", id: ble.sha) }
print("PASS · original export rejects invalid paths and formats and preserves the source extension")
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
    let studio = try fixture(StudioSnapshot.self, "studio")
    precondition(studio.terminal && !studio.segments.isEmpty && studio.summary != nil)
    precondition(
        !page.days.isEmpty && conversation.sources.count > 1 && !people.isEmpty && !voices.items.isEmpty)
    print("PASS · server timeline, multi-file conversation, people, voices, processing")
    // Contract v1: organizer, gateways, preferences, system and the shared design tokens.
    let organizer = try fixture(Organizer.self, "organizer")
    precondition(!organizer.items.isEmpty && organizer.items.allSatisfy { ["task", "memory"].contains($0.kind) })
    let board = try fixture(Board.self, "processing")
    precondition(board.gateways.first?.preference == "bluetooth" && board.gateways.first?.applied == "auto")
    precondition(board.gateways.first?.total_mb == 4096 && board.models?.stt != nil)
    let system = try fixture(SystemInfo.self, "system")
    precondition(system.timezone == "America/Chicago" && system.retention == "indefinite")
    let prefs = try fixture(Prefs.self, "preferences")
    precondition(prefs.appearance == "dark")
    precondition(page.days.allSatisfy { $0.digest != nil && $0.actions != nil })
    precondition(conversation.parts.allSatisfy { $0.who.count >= 0 && $0.epoch != nil } && conversation.duration != nil)
    // The bundled tokens must match both the web source file and the server's design object.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let web = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("lab/static/tokens.json"))) as! NSDictionary
    let bundled = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("ios/Pocket/tokens.json"))) as! NSDictionary
    let served = (try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1] + "system.json"))) as! [String: Any])["design"] as! NSDictionary
    precondition(web.isEqual(bundled) && web.isEqual(served))
    let tokens = try JSONDecoder().decode(Tokens.self, from: Data(contentsOf: root.appendingPathComponent("ios/Pocket/tokens.json")))
    precondition(tokens.sections == ["Today", "Journal", "Tasks", "Memory", "Settings"] && tokens.touch == 44)
    print("PASS · organizer, gateway report, system, preferences, bundled design tokens")
}

// No Keychain writes or real recordings in the command-line suite.
func checkOfflineLibrary() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var key = ""
    let cache = Offline(namespace: origin.scope, root: root, readKey: { key }, writeKey: { key = $0 })
    let timeline = Data("private timeline".utf8)
    try cache.save(timeline, path: "/api/timeline")
    let organizer = Data("private tasks".utf8)
    try cache.save(organizer, path: "/api/organizer")
    try cache.save(Data("private people".utf8), path: "/api/people")
    for i in 0..<41 {
        let data = Data("""
            {"id":"\(i)","start":"2026-03-28T00:19:19","title":"Private title \(i)","status":"ready",
             "summary":{"summary":"Private summary"},"parts":[]}
            """.utf8)
        let detail = try JSONDecoder().decode(Conversation.self, from: data)
        try cache.save(data, path: "/api/conversations/\(i)", detail: detail)
    }
    let recent = cache.recent()
    precondition(recent.count == 39 && recent.first?.id == "40" && recent.last?.id == "2")
    reject { try cache.read("/api/conversations/1") }
    let (restored, _) = try cache.read("/api/timeline")
    precondition(restored == timeline)
    // Tasks, memories and people stay readable offline however many conversations rotate through.
    let (kept, _) = try cache.read("/api/organizer")
    precondition(kept == organizer && (try? cache.read("/api/people")) != nil)
    for file in try FileManager.default.contentsOfDirectory(at: cache.folder, includingPropertiesForKeys: nil) {
        let bytes = try Data(contentsOf: file)
        precondition(bytes.range(of: Data("Private".utf8)) == nil && file.lastPathComponent.count == 64)
    }
    let source = recent[0].path
    let copy = try Data(contentsOf: cache.file(source))
    try copy.write(to: cache.file(recent[1].path))
    reject { try cache.read(recent[1].path) }
    try cache.remove(source)
    precondition(cache.recent().count == 38)
    try cache.clear()
    precondition(key.isEmpty && cache.recent().isEmpty && !FileManager.default.fileExists(atPath: cache.folder.path))
}
try checkOfflineLibrary()
print("PASS · encrypted recent index, eviction, timeline retention, path binding and clearing")

let match = try JSONDecoder().decode(Matches.self, from: Data("""
    {"results":[{"kind":"segment","title":"Test","target":"sample","day":"2026-03-28",
    "recording":"second","start":0,"snippet":"Test"}],"more":false}
    """.utf8)).results[0]
let multi = try JSONDecoder().decode(Conversation.self, from: Data("""
    {"id":"sample","start":"2026-03-28","title":"Test","status":"ready","summary":{},"parts":[
    {"recording":"first","file":"1","local":"","text":"A","start":0,"speakers":[],"uncertain":0},
    {"recording":"second","file":"2","local":"","text":"B","start":0,"speakers":["Mike"],"uncertain":0}]}
    """.utf8))
precondition(multi.index(of: match.marker) == 1)
precondition(multi.index(of: Marker("missing", 0)) == nil)
precondition(Marker("second", -1) == nil)
print("PASS · transcript targets distinguish equal timestamps in different recordings")

// Cited summaries, evidence references and nullable organizer fields.
let cited = try JSONDecoder().decode(Conversation.self, from: Data("""
    {"id":"c","start":"2026-03-28T09:00:00-05:00","title":"T","status":"ready","marked":true,"previous":"p",
    "summary":{"summary":"Plan.","commitments":[{"commitment":"Send draft","owner":"Mike","due":"Friday","segment_ids":["S1","S9"]}],
    "participants":[{"name":"Mike","segment_ids":["S1"]}],"open_questions":[],"unknown_extra":[1]},
    "parts":[{"recording":"r","file":"f","local":"2026-03-28T09:00:00-05:00","epoch":100,"text":"A","start":2,"end":4,
    "speakers":["Speaker 1"],"people":["Mike"],"translations":{"es":"Hola"},"uncertain":0,"source":"run","ordinal":0},
    {"recording":"r","file":"f","local":"x","epoch":100,"text":"B","start":5,"end":9,"speakers":["Speaker 2"],"people":[],"uncertain":1}]}
    """.utf8))
precondition(cited.summary.sections.map(\.title) == ["Participants", "Commitments"])
let claim = cited.summary.sections[1].claims[0]
precondition(claim.text == "Send draft" && claim.detail == ["Owner: Mike", "Reported due: Friday"] && claim.refs == ["S1", "S9"])
precondition(cited.index(ref: "S1") == 0 && cited.index(ref: "S2") == 1 && cited.index(ref: "S9") == nil && cited.index(ref: "S0") == nil)
precondition(cited.parts[0].who == ["Mike"] && cited.parts[1].who == ["Speaker 2"])
// max(epoch + end - start) - first epoch = (100 + 9 - 5) - 100
precondition(cited.parts[0].translations?["es"] == "Hola" && cited.duration == 4)
let task = try JSONDecoder().decode(Item.self, from: Data("""
    {"id":"i","kind":"task","text":"Call","state":"suggested","priority":"high","due":null,"owner":null,
    "category":"work","person":null,"updated":1.5,
    "sources":[{"conversation":null,"recording":"r","start":3,"ref":"S2","stated_due":"next week","active":null}]}
    """.utf8))
precondition(task.reportedDue == "next week" && !task.sources[0].live && task.sources[0].marker == Marker("r", 3))
var written = task
written.due = "2026-04-01"
precondition(task.body["due"] is NSNull && (written.body["due"] as? String) == "2026-04-01" && (task.body["id"] as? String) == "i")
precondition(written.reportedDue == nil && Item(kind: "memory", text: "x", category: "work").body["id"] == nil)
let note = "Review the \u{1}zebra\u{2} draft\nnow".highlighted
precondition(String(note.characters) == "Review the zebra draft now")
precondition(note.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.count == 1)
precondition("<b>x</b>".highlighted.characters.count == 8)
let loose = try JSONDecoder().decode(Day.Action.self, from: Data(#"{"kind":"decisions"}"#.utf8))
precondition(loose.text.isEmpty && loose.id == nil)
let anyHit = try JSONDecoder().decode(Matches.Hit.self, from: Data(#"{"kind":"summary","target":"c","day":"d","title":"t","snippet":"s","recording":"r","start":1}"#.utf8))
precondition(anyHit.marker == Marker("r", 1))
print("PASS · cited summaries, evidence labels, nullable task fields, full-entry bodies, highlight ranges")

// Today must follow review decisions even when the original summary is unchanged.
let today = try JSONDecoder().decode(Day.self, from: Data("""
    {"date":"2026-03-28","pending":0,"items":[
      {"id":"c","start":"2026-03-28T09:00:00","title":"Plan","status":"ready","summary":"Plan","people":[]}],
     "actions":[{"kind":"commitments","text":"Original wording","id":"c"},
                {"kind":"decisions","text":"A decision","id":"c"}]}
    """.utf8))
let organizer = try JSONDecoder().decode(Organizer.self, from: Data("""
    {"items":[
      {"id":"active","kind":"task","state":"waiting","text":"Revised wording","priority":"high","due":"2026-03-30",
       "sources":[{"conversation":"old","recording":"a","start":0,"active":0},
                  {"conversation":"c","recording":"b","start":12,"active":1,"stated_due":"Friday"},
                  {"conversation":"c","recording":"b","start":23,"active":1}]},
      {"id":"done","kind":"task","state":"completed","text":"Done","sources":[{"conversation":"c","active":1}]},
      {"id":"hidden","kind":"task","state":"dismissed","text":"Hidden","sources":[{"conversation":"c","active":1}]},
      {"id":"elsewhere","kind":"task","state":"accepted","text":"Other day","sources":[{"conversation":"d","active":1}]},
      {"id":"archived","kind":"task","state":"accepted","text":"Old","sources":[{"conversation":"c","active":0}]},
      {"id":"suggestion","kind":"task","state":"suggested","text":"Another task",
       "sources":[{"conversation":"c","active":1,"stated_due":"next week"}]}],
     "reviews":[],"relationships":{}}
    """.utf8))
let followups = FollowUp.rows(for: today, organizer: organizer)
precondition(followups.map(\.text) == ["Revised wording", "Another task"])
precondition(followups.first?.marker == Marker("b", 12))
precondition(followups.first?.labels == ["Waiting", "High priority", "Due 2026-03-30"])
precondition(followups.last?.labels == ["Suggested", "Reported due next week"])
precondition(FollowUp.rows(for: today, organizer: nil).map(\.text) == ["Original wording"])
print("PASS · reviewed follow-ups, source jumps, confirmed and reported deadlines, timeline fallback")
let overlap = try JSONDecoder().decode(Conversation.Part.self, from: Data("""
    {"recording":"a","file":"a","start":0,"local":"x","text":"Hello","uncertain":1,
     "people":["Mike"],"speakers":["Mike","Speaker 2"]}
    """.utf8))
precondition(overlap.who == ["Mike", "Speaker 2"])
print("PASS · overlapping named and unidentified speakers")
let status = try JSONDecoder().decode(Processing.self, from: Data("""
    {"recordings":[{"status":"ready"},{"status":"transcribing"},{"status":"failed"}],
     "conversations":[{"status":"failed"}]}
    """.utf8))
precondition(status.failureCount(pending: 2) == 1 && status.failureCount(pending: 1) == nil)
print("PASS · recording failures exclude summary jobs and mismatched snapshots")

// Exercise the production on-disk outbox with isolated synthetic bytes, including
// process termination at each side of the two atomic writes.
func checkOutboxRecovery() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let disk = Outbox(folder: root)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = UUID().uuidString + "-" + clip.filename
    let pending = Pending(file: file, fingerprint: clip.identity, hash: ble.sha)
    let intent = root.appendingPathComponent("staging.json")
    let target = root.appendingPathComponent(file)
    let payload = try JSONEncoder().encode(pending)
    try Files.write(payload, to: intent)
    let incomplete = try disk.restore()
    precondition(incomplete.needs(clip.identity) && incomplete.pending.isEmpty)
    try Files.write(payload, to: intent)
    try Files.write(ble, to: target)
    let recovered = try disk.restore()
    precondition(recovered.pending.count == 1 && !recovered.needs(clip.identity))
    try Files.write(payload, to: intent)
    let again = try disk.restore()
    precondition(again.pending.count == 1)
    reject { try disk.confirm(file: file, receipt: "different", ledger: again) }
    let retained = try disk.restore()
    let verified = try disk.verifiedFile(pending)
    precondition(retained.sent.isEmpty && retained.pending.count == 1 && verified == target)
    try Files.write(Data([1, 2, 3]), to: target)
    reject { try disk.verifiedFile(pending) }
    precondition(FileManager.default.fileExists(atPath: target.path))
    try Files.write(ble, to: target)
    let second = Pending(file: UUID().uuidString + "-" + clip.filename, fingerprint: "second", hash: ble.sha)
    let both = try disk.enqueue(ble, entry: second, ledger: retained)
    let duplicate = try disk.enqueue(ble, entry: second, ledger: both)
    precondition(duplicate.pending.map(\.file) == [file, second.file])
    _ = try disk.confirm(file: file, receipt: ble.sha, ledger: duplicate)
    let restarted = try disk.restore()
    precondition(restarted.sent.contains(clip.identity) && restarted.pending.map(\.file) == [second.file])
    precondition(FileManager.default.fileExists(atPath: target.path))
    precondition(restarted.awaitingVerification == [pending])
    // A staging intent left behind by an earlier interruption must not authorize deletion.
    try Files.write(payload, to: intent)
    let awaiting = try disk.restore()
    precondition(awaiting.awaitingVerification == [pending] && FileManager.default.fileExists(atPath: target.path))
    reject { try disk.confirm(file: file, receipt: ble.sha, ledger: restarted) }
    _ = try disk.confirm(file: second.file, receipt: ble.sha, ledger: restarted)
    let accepted = try disk.restore()
    precondition(accepted.pending.isEmpty && accepted.sent.count == 2)
    precondition(accepted.awaitingVerification == [pending, second])
    let download = root.appendingPathComponent("verified-download")
    let damaged = Data(ble.dropLast()) + Data([ble.last! ^ 1])
    try damaged.write(to: download)
    reject { try Server.verifyOriginal(download, id: pending.hash, status: 200) }
    let wrong = try Server.verifyOriginal(download, id: damaged.sha, status: 200)
    reject { try disk.release(pending, proof: wrong, ledger: accepted) }
    let afterDamage = try disk.restore()
    precondition(afterDamage.awaitingVerification == [pending, second])
    precondition(FileManager.default.fileExists(atPath: target.path))
    try ble.write(to: download)
    let proof = try Server.verifyOriginal(download, id: pending.hash, status: 200)
    let oneLeft = try disk.release(pending, proof: proof, ledger: accepted)
    precondition(!FileManager.default.fileExists(atPath: target.path))
    precondition(oneLeft.awaitingVerification == [second])
    reject { try disk.release(pending, proof: proof, ledger: oneLeft) }
    // Termination after verified cleanup and before the updated ledger reached disk.
    try disk.persist(accepted)
    let resumable = try disk.restore()
    precondition(!resumable.needs(pending.fingerprint))
    let recoveredAgain = try disk.release(pending, proof: proof, ledger: resumable)
    _ = try disk.release(second, proof: proof, ledger: recoveredAgain)
    let empty = try disk.restore()
    precondition(empty.awaitingVerification.isEmpty && empty.pending.isEmpty && empty.sent.count == 2)
    // An old intent for an already acknowledged clip must never requeue it.
    try Files.write(payload, to: intent)
    try Files.write(ble, to: target)
    let replay = try disk.restore()
    precondition(replay.pending.isEmpty && replay.sent == empty.sent)
    precondition(!FileManager.default.fileExists(atPath: target.path))
    reject { try disk.verifiedFile(Pending(file: "../outside.mp3", fingerprint: "", hash: "")) }
}
try checkOutboxRecovery()
print("PASS · disk queue recovery, repeated launches, local corruption, receipt mismatch and deletion order")

func checkLostResponse() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let disk = Outbox(folder: root)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let entry = Pending(file: UUID().uuidString + "-" + clip.filename, fingerprint: clip.identity, hash: ble.sha)
    let next = Pending(file: UUID().uuidString + "-" + clip.filename, fingerprint: "next", hash: ble.sha)
    let first = try disk.enqueue(ble, entry: entry, ledger: Ledger())
    let staged = try disk.enqueue(ble, entry: next, ledger: first)
    let download = root.appendingPathComponent("server")
    try ble.write(to: download)
    let valid = try Server.verifyOriginal(download, id: entry.hash, status: 200)
    try head.write(to: download)
    let wrong = try Server.verifyOriginal(download, id: head.sha, status: 200)
    reject { try disk.reconcile(entry, serverID: head.sha, proof: valid, ledger: staged) }
    reject { try disk.reconcile(entry, serverID: ble.sha, proof: wrong, ledger: staged) }
    reject { try disk.reconcile(next, serverID: ble.sha, proof: valid, ledger: staged) }
    let before = try disk.restore()
    precondition(before.pending == [entry, next] && before.sent.isEmpty)
    _ = try disk.reconcile(entry, serverID: ble.sha, proof: valid, ledger: before)
    let after = try disk.restore()
    precondition(after.pending == [next] && after.awaitingVerification == [entry])
    _ = try disk.verifiedFile(entry)
    reject { try disk.reconcile(entry, serverID: ble.sha, proof: valid, ledger: after) }
    _ = try disk.release(entry, proof: valid, ledger: after)
    let final = try disk.restore()
    precondition(final.pending == [next] && final.sent == [entry.fingerprint] && final.awaitingVerification.isEmpty)
    _ = try disk.verifiedFile(next)
}
try checkLostResponse()
print("PASS · lost replies require a matching server row and original, retain later entries and survive restart")

// A direct Wi-Fi/cellular handoff can keep NWPath.status satisfied throughout.
precondition(UploadRoute.other.retryNow(after: .cellular, allowCellular: false))
precondition(UploadRoute.cellular.retryNow(after: .other, allowCellular: true))
precondition(!UploadRoute.cellular.retryNow(after: .other, allowCellular: false))
precondition(UploadRoute.other.retryNow(after: .offline, allowCellular: false))
precondition(!UploadRoute.offline.retryNow(after: .other, allowCellular: true))
precondition(!UploadRoute.other.retryNow(after: .other, allowCellular: true))
precondition(!UploadRoute.other.retryNow(after: nil, allowCellular: true))
print("PASS · immediate retry on a newly permitted network path, backoff on repeated path updates")

let jobs = try JSONDecoder().decode(Board.self, from: Data("""
{"recordings":[
 {"id":"a","status":"failed","summary_mode":"business","retry_target":"summary","has_transcript":true},
 {"id":"b","status":"failed","summary_mode":"meeting","retry_target":"full","has_transcript":false},
 {"id":"c","status":"queued","retry_target":"full","has_transcript":false},
 {"id":"d","status":"failed","summary_mode":"automatic","retry_target":"full","has_transcript":true},
 {"id":"e","status":"ready","diagnostic":"Weak speech"},
 {"id":"f","status":"failed","summary_mode":"automatic","retry_target":"full","has_transcript":false,"speakers":"running"},
 {"id":"g","status":"ready"},
 {"id":"h","status":"failed","summary_mode":"detailed","retry_target":"full","has_transcript":false,"job":"transcript"}],
 "conversations":[{"id":"a","status":"failed"}]}
""".utf8))
precondition(jobs.retries.map { $0.job.id } == ["a", "b", "h"])
precondition(jobs.retries[0].query == ["full":"false", "mode":"business"])
precondition(jobs.retries[1].query == ["full":"true", "mode":"meeting"])
precondition(jobs.retries[2].query["transcript_only"] == "true")
precondition(jobs.active && jobs.issues.count == 7 && jobs.issues.contains { $0.id == "e" })
reject { try JSONDecoder().decode(Board.self, from: Data(#"{"recordings":[{}],"conversations":[]}"#.utf8)) }
print("PASS · failed recording selection, summary mode, retained transcript, diagnostic and malformed job handling")

func checkEdits() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var key = ""
    func reopen() -> EditQueue {
        EditQueue(storage: Offline(namespace: "edits-test", root: root, readKey: { key }, writeKey: { key = $0 }))
    }
    for kind in ["task", "memory"] {
        let item = try JSONDecoder().decode(Item.self, from: Data("""
        {"id":"e1","kind":"\(kind)","updated":12.5,"text":"Original","sources":[{"recording":"f","start":4.25}]}
        """.utf8))
        var changed = item
        changed.text = "Private local correction"
        changed.state = "accepted"
        let pending = PendingEdit(original: item, desired: changed)
        let saved = try reopen().insert(pending)
        let recovered = try reopen().load()
        precondition(saved == recovered && saved == [pending])
        let file = reopen().storage.file("pending-edits-v1")
        let bytes = try Data(contentsOf: file)
        precondition(bytes.range(of: Data(changed.text.utf8)) == nil)
        reject { try reopen().insert(pending) }
        precondition(pending.status(item) == .unchanged && pending.status(nil) == .unavailable)
        var concurrent = item
        concurrent.priority = "high"
        precondition(pending.status(concurrent) == .conflicting)
        // The server compares this exactly, so the revision must survive JSON in both directions.
        for revision in [1766560000.1234567, 1766560000.123457, 1766560000] {
            let sent = try JSONSerialization.data(withJSONObject: item.body.merging(["updated": revision]) { $1 })
            let back = try JSONSerialization.jsonObject(with: sent) as? [String: Any]
            precondition(back?["updated"] as? Double == revision && back?["id"] as? String == "e1")
        }
        let retained = try reopen().reconcile([concurrent])
        precondition(retained == [pending])
        try Data(bytes.dropLast()).write(to: file)
        reject { try reopen().insert(pending) }
        try bytes.write(to: file)
        let applied = try reopen().reconcile([changed])
        precondition(applied.isEmpty && !FileManager.default.fileExists(atPath: file.path))
    }
}
try checkEdits()
print("PASS · encrypted task and memory edits, reopen, conflict, corruption and acknowledgement reconciliation")

let withheldSummary = try JSONDecoder().decode(Summary.self, from: Data("""
{"summary":"Supported","withheld_segments":2,"summary_windows":3,
 "important_facts":[{"fact":"Supported","segment_ids":["S4"]}]}
""".utf8))
precondition(!withheldSummary.insufficient && withheldSummary.windows == 3 && withheldSummary.withheld == 2)
precondition(withheldSummary.sections.first?.claims.first?.refs == ["S4"])
let weak = try JSONDecoder().decode(Summary.self, from: Data("""
{"outcome":"insufficient_evidence","action_items":[{"action":"Unverified"}]}
""".utf8))
precondition(weak.insufficient && weak.sections.isEmpty)
print("PASS · insufficient evidence, withheld segments and original summary citation numbers")

func checkOriginalIntegrity() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let audio = Data("ID3-test-audio".utf8)
    try audio.write(to: file)
    try Server.verifyOriginal(file, id: audio.sha, status: 200)
    reject { try Server.verifyOriginal(file, id: audio.sha, status: 206) }
    try Data(audio.dropLast()).write(to: file)
    reject { try Server.verifyOriginal(file, id: audio.sha, status: 200) }
    try (audio.dropLast() + Data([1])).write(to: file)
    reject { try Server.verifyOriginal(file, id: audio.sha, status: 200) }
}
try checkOriginalIntegrity()
print("PASS · playback and export reject partial responses, truncation and equal-length damage")

let legacyLedger = try JSONDecoder().decode(Ledger.self, from: Data(#"{"sent":["old"],"pending":[]}"#.utf8))
precondition(legacyLedger.awaitingVerification.isEmpty && !legacyLedger.needs("old"))
var readback = URLRequest(url: origin.url)
Server.restrictVerification(&readback)
precondition(readback.value(forHTTPHeaderField: "X-Pocket-Verify") == "1")
precondition(!readback.allowsCellularAccess && !readback.allowsExpensiveNetworkAccess && !readback.allowsConstrainedNetworkAccess)
precondition(readback.cachePolicy == .reloadIgnoringLocalCacheData && readback.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
print("PASS · legacy ledger, retained copies, independent readback and unmetered network limits")

func parseStudio(_ stream: String) throws -> [StudioSnapshot] {
    var events = StudioEvents()
    return try stream.utf8.compactMap { try events.consume($0) }
}
let live = """
: heartbeat

data: {"name":"one","stage":"transcribing",
data: "segments":[],"labels":{}}

data: {"name":"one","stage":"ready","segments":[{"ordinal":0,"start":12.5,"text":"Café – 午後","speakers":["s"]}],"labels":{"s":"T"}}


"""
let studioEvents = try parseStudio(live.replacingOccurrences(of: "\n", with: "\r\n"))
precondition(studioEvents.count == 2 && !studioEvents[0].terminal && studioEvents[1].terminal)
let firstLine = studioEvents[1].segments[0]
precondition(firstLine.text == "Café – 午後" && firstLine.start == 12.5 && studioEvents[1].speaker(firstLine) == "T")
let partial = try parseStudio("data: {\"stage\":\"ready\"}\n")
precondition(partial.isEmpty)
reject { try parseStudio("data: {broken}\n\n") }
reject { try parseStudio("event: unavailable\ndata: 404\n\n") }
do {
    _ = try parseStudio("event: unavailable\ndata: 401\n\n")
    fatalError("Accepted expired Studio session")
} catch is SessionExpired {}
print("PASS · streamed Studio snapshots, Unicode, timestamps, speaker labels, heartbeat, truncation and expiry")
