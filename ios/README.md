# OpenPocketPro for iPhone

Experimental SwiftUI client for iOS 17+. Hardware acceptance is pending. Leave the Mac gateway installed until the phone passes the checks below.

## Installation

1. Install full [Xcode](https://apps.apple.com/us/app/xcode/id497799835) with iOS support. Open it and complete initial setup. No simulator runtime is required for a physical build. In Xcode Settings, sign in to Apple Accounts. Select your free Personal Team under Signing & Capabilities in the OpenPocketPro target. Use a unique bundle identifier if necessary and keep it stable across reinstalls.
2. Connect the unlocked iPhone using a data cable, approve Trust and enable Developer Mode under Privacy & Security when prompted. Confirm the restart. Open OpenPocketPro.xcodeproj, choose the actual iPhone as the run destination and run. Personal Team profiles expire after seven days. Rebuild in place to keep the queue. [Apple account limits](https://developer.apple.com/help/account/basics/about-your-developer-account).
3. Deploy the matching lab service on Tuna with its existing persistent database, keys and inference endpoints. Title edits and text searches use the shared metadata and full-text search APIs. The mobile extension adds paged voice review, participant history and duration handling for missing timestamps. The old server can still serve the basic timeline but ignores new filters. Confirm that the selected server uses the matching release before relying on results. CT143 continues to run inference.
4. Sign in to the HTTPS origin in setup and choose “Create a new iPhone key” once. An existing dedicated phone key works too. The session cookie, gateway credential, cache encryption key and accessory key use device-only Keychain entries. The server password is used for sign-in only. Signing out of the library leaves the separate gateway credential in place. To retire the gateway, finish queued files, forget the key and revoke it in the server Account page.
5. Use the existing device.session_key from ~/.pocket-libre/config.toml on the Mac. Enter it directly into the secure field on the phone, never in chat, a terminal command, a URL or a diagnostic. Wait for the Mac to disconnect, select your specific PKT01 and test Bluetooth only first. Reopening setup retains downloaded files.

## Transfer behavior

The firmware accepts one central at a time. The app releases the connection after each pass. The Mac and phone may each fetch a recording, with server deduplication by SHA-256 of the received MP3. Use distinct upload keys to separate heartbeats. A rejected accessory key is an error. There is no reset, erase, clock, recording control, USB or firmware write in this target. The existing accessory protocol sends the session key unencrypted over BLE. Only connect to your own Pocket in a trusted setting.

A transfer starts from byte zero after interruption. The phone checks announced bytes, MP3 plausibility, short block repeats on BLE and the Wi-Fi trailer. Pocket supplies a byte count, not a cryptographic source checksum. The app computes SHA-256 before queueing, rechecks the file before upload and compares the authenticated server receipt. One file is buffered at a time up to the server limit of 256 MiB. A verified receipt is committed before removing the phone’s queued copy. The durable ledger tracks device, directory, name and listed duration within one server origin. First sync may download the existing backlog. Pocket originals stay on the recorder.

Automatic tries Wi-Fi for known firmware 1.7/1.8 with battery above 10% in the foreground and falls back to Bluetooth on failure. Wi-Fi with manual retry stops on failure. When prompted, join the displayed Pocket network in Settings using the first eight characters of the existing key, then return. The default target has no Hotspot Configuration entitlement. To test an authorized automatic join on a supporting signing profile, add Hotspot Configuration and define HOTSPOT in Active Compilation Conditions. [Apple requires consent](https://developer.apple.com/documentation/networkextension/nehotspotconfigurationmanager) and [joinOnce has foreground limitations](https://developer.apple.com/documentation/networkextension/nehotspotconfiguration/joinonce). The Wi-Fi socket is bound to Wi-Fi. Local Network approval is required. Cellular preference applies to new recording uploads.

Background sync uses service-filtered CoreBluetooth scans, restoration and file-backed background URLSession uploads. iOS may suspend the process, coalesce discoveries or cancel work after a force-quit. Timers only run when scheduled. Reopen after a force-quit or restart and unlock before retrying. See [Bluetooth background processing](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html) and [background sessions](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/background(withidentifier:)).

The last 40 timeline and opened conversation responses share an encrypted cache. Offline access is read-only. Search, edits, voice review, fresh audio and reprocessing require the server. Playback downloads the original to protected temporary storage and removes it on leaving the view or next launch. Regenerating a transcript reprocesses each source recording and can change conversation boundaries. The server anchors title overrides to the first source segment.

## Local checks

From the repository root with lab dependencies installed, run the following against a temporary library. The smoke test uses simulated inference.

```sh
fixtures=$(mktemp -d)
POCKET_TEST_RESPONSES="$fixtures" python3 -m lab.smoke
swiftc ios/Pocket/Protocol.swift ios/Pocket/Server.swift ios/Tests/main.swift -o "$fixtures/check"
"$fixtures/check" "$fixtures/"
plutil -lint ios/Info.plist ios/OpenPocketPro.xcodeproj/project.pbxproj
xcodebuild -project ios/OpenPocketPro.xcodeproj -scheme OpenPocketPro -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## Physical acceptance log

All rows are **untested**. Record only build/OS versions, timing, byte counts, rates and outcomes. Avoid identity, audio, transcripts and keys in test logs.

| Test | Evidence required |
| --- | --- |
| Phone and Pocket alone | With the Mac out of BLE range, confirm discovery, existing-key login, health results, battery and free/total storage against a separate Mac read. |
| Bluetooth | Stop a short test recording. Sync Now and record the dashboard KiB/s, verified upload and queue drain. |
| Tuna and CT143 | Check the phone heartbeat, one recording in the web library, completed transcription and summary, and correct transcript-to-audio seek. |
| Mac coexistence | Bring the Mac back. Verify it still authenticates and uploads identical bytes with the same receipt and exactly one server row. |
| Wi-Fi | Test another recording with Wi-Fi manual retry. Record permission, join latency, KiB/s and upload after normal connectivity returns. Then deny the join in Automatic and confirm Bluetooth retry. |
| Interruption | Walk out of BLE range mid-download, reconnect and verify one intact receipt. Disable internet during upload and restore it. Confirm pending work drains once. |
| Background | Independently test lock during discovery, BLE transfer and upload. Test force-quit and reboot with a pending file. Record what completes while locked versus after unlock and relaunch. |
| Native library | Edit title, regenerate summary, review a speaker, compare history with web, seek within a multi-file conversation, then open recent details offline. Reconnect, clear cache and verify pending audio survives. |
