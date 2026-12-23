import Foundation

/// No central manager is activated and no pairing is written to disk.
@main
struct RadioState {
    @MainActor static func main() {
        let radio = Radio()
        precondition(radio.connectionLabel == "Not paired")
        UserDefaults.standard.register(defaults: ["peer": UUID().uuidString])
        radio.power = .poweredOn
        radio.connected = true
        let initial = Date(timeIntervalSince1970: 100)
        let stopped = Date(timeIntervalSince1970: 110)
        radio.seen = initial
        radio.noteControl("STO", at: stopped)
        precondition(radio.lastContact == initial && radio.lastStop == nil)
        radio.authenticated = true
        radio.noteControl("STA", at: stopped)
        precondition(radio.lastStop == nil)
        radio.noteControl("STO", at: stopped)
        precondition(radio.lastStop == stopped && radio.lastContact == stopped && radio.seen == initial)
        precondition(radio.connectionLabel == "Connected")
        radio.release(idle: true)
        precondition(!radio.connected && radio.connectionLabel == "Paired · Idle")
        radio.noteControl("STO", at: Date())
        precondition(radio.lastContact == stopped && radio.lastList == nil)
        print("PASS · stop events require an authenticated connection and preserve reading age")
        radio.connected = true
        radio.release()
        precondition(radio.connectionLabel == "Disconnected")
        radio.connected = true
        radio.authenticated = false
        radio.release(idle: true)
        precondition(radio.connectionLabel == "Disconnected")
        radio.power = .poweredOff
        precondition(radio.connectionLabel == "Bluetooth off")
        print("PASS · intentional idle release, disconnection, rejected key and Bluetooth off")
    }
}
