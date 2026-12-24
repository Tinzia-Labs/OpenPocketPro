# OpenPocketPro for iPhone

Experimental SwiftUI client for iOS 17+. A physical iPhone transferred new recordings to the live server while unplugged and the Mac gateway had no Pocket connection. Keep the Mac gateway available as a fallback until background and interruption testing is complete. See the [acceptance record](ACCEPTANCE.md).

## Sections

The app follows the web library's five sections ([DESIGN_SYSTEM.md](../docs/DESIGN_SYSTEM.md)). Use the magnifying glass on a tab to search. Tap the battery indicator to open Pocket directly. Find People under Memory, with suggested matches and unidentified speakers under Review.

| Tab | Contents |
| --- | --- |
| Today | Briefing for the library's current local day, sync and processing state, review counts, priorities, today's conversations |
| Journal | Days of conversations. Filter by bookmark, participant or day. Detail has Summary and Transcript views, cited evidence that plays the original audio, split, merge, bookmark, title, regenerate and speaker correction |
| Tasks | Open, suggested, waiting, completed and dismissed entries. A reported deadline stays separate until you set one |
| Memory | Review (voice matches, suggested memories), Saved memories by category, and People (samples, relationship, rename, merge, delete, history) |
| Settings | Library sign-in, appearance (saved on the server), Pocket dashboard and health checks, transfer options, AI Providers, Processing Studio, offline storage and advanced administration |

Search uses `POST /api/search` with participant ID and inclusive dates. The app reads the API in [docs/API.md](../docs/API.md) and adds no server endpoints. `ios/Pocket/tokens.json` is a copy of `lab/static/tokens.json`. The test suite fails if they differ.

In a conversation, tap **Download Original** beside **Play original** and choose a source if prompted. Select **Save to Files** or a share destination. For private comparisons choose **On My iPhone**. The export includes the entire source recording, which may cover other conversations. It uses the authenticated audio request and checks the original file hash before sharing. A network connection is required. Dismissing the sheet removes the temporary copy. Files saved elsewhere are under your control.

## Installation

1. Install full [Xcode](https://apps.apple.com/us/app/xcode/id497799835) with iOS support. Open it and complete initial setup. No simulator runtime is required for a physical build. In Xcode Settings, sign in to Apple Accounts. Select your free Personal Team under Signing & Capabilities in the OpenPocketPro target. Use a unique bundle identifier if necessary and keep it stable across reinstalls.
2. Connect the unlocked iPhone using a data cable, approve Trust and enable Developer Mode under Privacy & Security when prompted. Confirm the restart and turn on Developer Mode after unlocking. Open OpenPocketPro.xcodeproj, choose the actual iPhone as the run destination and run. If installation succeeds but iOS reports an untrusted developer, open **Settings → General → VPN & Device Management → Developer App** on the iPhone. Select only your own signing account, confirm Trust, then open OpenPocketPro from the Home Screen. Personal Team profiles expire after seven days. Rebuild in place to keep the queue. [Apple account limits](https://developer.apple.com/help/account/basics/about-your-developer-account).
3. Deploy the matching lab service on Tuna with its existing persistent database, keys and inference endpoints. Title edits and text searches use the shared metadata and full-text search APIs. The mobile extension adds paged voice review, participant history and duration handling for missing timestamps. The old server can still serve the basic timeline but ignores new filters. Confirm that the selected server uses the matching release before relying on results. CT143 continues to run inference.
4. Sign in to the HTTPS origin and choose **Open library** to start without a recorder. To pair or sync a Pocket, turn on **Set up device sync** and choose **Create a new iPhone key** once. An existing dedicated phone key works too. The session cookie, gateway credential, cache encryption key and accessory key use device-only Keychain entries. The server password is used for sign-in only. Signing out of the library leaves the separate gateway credential in place. To retire the gateway, finish queued files, forget the key and revoke it in the server Account page.
5. Wait for the Mac gateway and any other Pocket apps to disconnect. Tap **Allow Bluetooth and scan**. The foreground scan runs for 15 seconds once Bluetooth is ready. You can scan before entering a key. If no device appears, keep Pocket close and idle, confirm Bluetooth permission and tap **Scan again**.
6. Enter the existing `device.session_key` from `~/.pocket-libre/config.toml` directly into the secure field on the phone, never in chat, a terminal command, a URL or a diagnostic. Select your specific PKT01 to authenticate and test **Bluetooth only** first. Reopening setup retains downloaded files. To reuse the existing library session and phone upload key, enable **Set up device sync**, leave **Create a new iPhone key** off and leave the credential fields blank.

## Transfer behavior

The firmware accepts one central at a time. Foreground passes release the connection. With background sync enabled, the phone can keep the authenticated control connection open while in the background to hear recording-stop events. This can prevent the Mac from connecting. Bring the app to the foreground and disable background sync before testing another gateway. The Mac and phone may each fetch a recording, with server deduplication by SHA-256 of the received MP3. Use distinct upload keys to separate heartbeats. A rejected accessory key is an error. There is no reset, erase, clock, recording control, USB or firmware write in this target. The existing accessory protocol sends the session key unencrypted over BLE. Only connect to your own Pocket in a trusted setting.

A transfer starts from byte zero after interruption. The phone checks announced bytes, MP3 plausibility, short block repeats on BLE and the Wi-Fi trailer. Pocket supplies a byte count, not a cryptographic source checksum. The app computes SHA-256 before queueing, rechecks the file before upload and compares the authenticated server receipt. One file is buffered at a time up to the server limit of 256 MiB. A matching upload receipt moves the staged file to **To verify**. It survives relaunch without blocking other uploads. The app keeps the copy until a separate authenticated GET returns the expected SHA-256. The durable ledger tracks device, directory, name and listed duration within one server origin. First sync may download the existing backlog. Pocket originals stay on the recorder.

Verification runs one original at a time on unmetered Wi-Fi in the foreground, after signing in to the library. It downloads the full original again, consuming bandwidth and temporary storage. This is separate from the cellular upload switch. If verification fails, keep the Pocket original, investigate the server copy and use **Verify server copies** from the Pocket dashboard after recovery. Upload-key-only operation keeps local copies until the owner signs in. A zero upload count or fresh heartbeat alone does not confirm readback. Existing receipts from older builds cannot be checked retroactively from the ledger.

The dashboard reports Pocket and upload errors separately. For example, **Pocket is busy** can occur during capture while HTTP 502 means a gateway failed to return a successful upload response. Keep the queue and pairing intact. The gateway heartbeat sends a short error class such as `UploadHTTP502`. While waiting to retry an ambiguous request, the app can match the recording ID in the signed-in processing list and independently verify the complete stored original on unmetered Wi-Fi. Both must match the staged SHA-256. A missing or damaged server copy leaves the item pending. The periodic poll waits for ongoing verification. Leaving the foreground suspends verification.

Unattended checks use Bluetooth to avoid prompting for a network change. For a manual sync, Automatic tries Wi-Fi for known firmware 1.7/1.8 with battery above 10% in the foreground and falls back to Bluetooth on failure. Wi-Fi with manual retry stops on failure. Pocket advertises a hidden access point. When prompted, use **Settings → Wi-Fi → Other…** and enter the exact name displayed in the app. Choose WPA2, use the first eight characters of the existing Pocket session key, then return to the app. The network carries audio directly from Pocket and has no internet. After the download, the queue needs normal Wi-Fi or permitted cellular data to reach the server. A successful device check alone does not confirm a server upload. The default target has no Hotspot Configuration entitlement. To test an authorized automatic join on a supporting signing profile, add Hotspot Configuration and define HOTSPOT in Active Compilation Conditions. [Apple requires consent](https://developer.apple.com/documentation/networkextension/nehotspotconfigurationmanager) and [joinOnce has foreground limitations](https://developer.apple.com/documentation/networkextension/nehotspotconfiguration/joinonce). The Wi-Fi socket is bound to Wi-Fi. Local Network approval is required. Cellular preference applies to new recording uploads.

Background sync uses service-filtered CoreBluetooth scans, state restoration and file-backed background URLSession uploads. The phone listens for the firmware’s recording-stop notification while connected and idle. Sleep timers do not wake a suspended app. iOS can coalesce discoveries and lengthen scan intervals. Apple describes roughly ten seconds to handle a Bluetooth wake. A long download may require reopening the app. iOS can continue a submitted file upload during suspension. Force-quitting cancels system transfers and prevents automatic relaunch until the user opens the app again. Unlock after a restart to make protected files and keys available. These are platform constraints. See the [acceptance record](ACCEPTANCE.md) for measured outcomes. See [Bluetooth background processing](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html) and [background sessions](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/background(withidentifier:)).

For a file submitted to a background session **while the app is already in the background**, [iOS chooses the transfer start time](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/isdiscretionary) even with `isDiscretionary = false`. The system can wait for [conditions such as power or Wi-Fi](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background). A Bluetooth wake, an idle gateway or zero reported failures cannot establish that the server received a file. Check for a new server entry before unlocking. The gateway's pending count combines recorder downloads with staged uploads. The Pocket screen shows them separately.

Today lists conversations in capture order in the server’s time zone. Follow-ups use the current task state from the organizer. Completed and dismissed tasks leave this list. Tap a follow-up to open its supporting transcript line. For conversations with multiple source files, use **Play original** to choose a file or tap a transcript line to play from its timestamp.

The timeline, organizer (tasks and memories), people and the last 39 opened conversations share an encrypted cache. **Available offline** in Journal opens recent conversations even if they are older than the cached timeline. The library refreshes on reconnect. Existing task and memory edits are stored in a separate encrypted queue scoped to the server and signed-in owner. Connect once before editing offline. On reconnect, edits already reflected by the server clear automatically. Review the remaining edits under Tasks or Memory. The app compares the displayed version again before sending, but the server currently lacks conditional updates. Simultaneous writes can still race. Creating entries, search, voice review, fresh audio and reprocessing require the server. Playback verifies the downloaded original against its SHA-256 identifier in protected temporary storage and removes it on leaving the view or next launch. Regenerating a transcript reprocesses each source recording and can change conversation boundaries. The server anchors title overrides to the first source segment.

Under Settings, Processing Studio shows server stages, scheduled retries and speech warnings. Choose **Inspect output** for an issue or expand **Review completed recordings**. A selected recording streams stage changes in the foreground. Check the summary against the original and tap a timestamped speaker line to seek. If the stream stops early, use **Reconnect**. Retry all includes only eligible failed recordings and preserves the original summary mode. Conversation summaries are retried separately. Review the output after a retry. A ready status can still mean no usable speech.

## Local checks

From the repository root with lab dependencies installed, run the following against a temporary library. The smoke test uses simulated inference.

```sh
fixtures=$(mktemp -d)
POCKET_TEST_RESPONSES="$fixtures" python3 -m lab.smoke
PYTHONPATH=. python3 ios/Tests/Recovery.py
swiftc ios/Pocket/Protocol.swift ios/Pocket/Outbox.swift ios/Pocket/OriginalAudio.swift ios/Pocket/StudioStream.swift ios/Pocket/Server.swift ios/Pocket/Records.swift ios/Pocket/Theme.swift ios/Tests/main.swift -o "$fixtures/check"
"$fixtures/check" "$fixtures/"
swiftc ios/Pocket/Protocol.swift ios/Pocket/Server.swift ios/Pocket/Records.swift ios/Pocket/Theme.swift ios/Pocket/Radio.swift ios/Tests/RadioState.swift -o "$fixtures/check-radio"
"$fixtures/check-radio"
swiftc ios/Pocket/Protocol.swift ios/Pocket/Outbox.swift ios/Pocket/Server.swift ios/Pocket/Records.swift ios/Pocket/Theme.swift ios/Pocket/Uploads.swift ios/Tests/UploadEvents.swift -o "$fixtures/check-events"
"$fixtures/check-events"
plutil -lint ios/Info.plist ios/OpenPocketPro.xcodeproj/project.pbxproj
xcodebuild -project ios/OpenPocketPro.xcodeproj -scheme OpenPocketPro -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Run the separate release gate with `PYTHONPATH=. python3 ios/Tests/ReceiptIntegrity.py`. This starts only an in-process service with an isolated temporary database, injects damage in synthetic copies and checks the response to a duplicate upload. The [tracker](../docs/DEVELOPMENT_TRACKER.md) records the server fix of December 24. Keep originals on Pocket even after receiving a matching upload receipt.

## Physical acceptance log

Use the [acceptance record](ACCEPTANCE.md) for current results. Record only build/OS versions, timing, byte counts, rates and outcomes. Avoid identity, audio, transcripts and keys in test logs.

| Test | Evidence required |
| --- | --- |
| Phone and Pocket alone | With the Mac out of BLE range, confirm discovery, existing-key login, health results, battery and free/total storage against a separate Mac read. |
| Bluetooth | Stop a short test recording. Sync Now and record the dashboard KiB/s, verified upload and queue drain. |
| Tuna and CT143 | Check the phone heartbeat, one recording in the web library, completed transcription and summary, and correct transcript-to-audio seek. |
| Mac coexistence | Bring the Mac back. Verify it still authenticates and uploads identical bytes with the same receipt and exactly one server row. |
| Wi-Fi | Test another recording with Wi-Fi manual retry. Record permission, join latency, KiB/s and upload after normal connectivity returns. Then deny the join in Automatic and confirm Bluetooth retry. |
| Interruption | Walk out of BLE range mid-download, reconnect and verify one intact receipt. Disable internet during upload and restore it. Confirm pending work drains once. |
| Background | Independently test lock during discovery, BLE transfer and upload. Test force-quit and reboot with a pending file. Record what completes while locked versus after unlock and relaunch. |
| Five sections | In Light, Dark and System appearance with large Dynamic Type and VoiceOver, check each tab, the search sheet and the Pocket battery indicator. Change appearance on the phone and confirm the web app follows |
| Tasks and memory | Accept, complete, wait on and dismiss a suggestion. Set a due date and confirm the reported date stays separate. Confirm a voice match after listening. Merge and delete a test person |
| Gateway preference | Request Bluetooth only in the web app. Confirm the phone switches on its next heartbeat and reports it as applied. Confirm firmware and used/total MB appear in the library report only when Pocket answered |
| Native library | Edit title, regenerate summary, review a speaker, compare history with web, seek within a multi-file conversation, then open recent details offline. Reconnect, clear cache and verify pending audio survives. |
