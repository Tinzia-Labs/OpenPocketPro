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
        radio.authenticated = true
        precondition(radio.connectionLabel == "Connected")
        radio.release(idle: true)
        precondition(!radio.connected && radio.connectionLabel == "Paired · Idle")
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
