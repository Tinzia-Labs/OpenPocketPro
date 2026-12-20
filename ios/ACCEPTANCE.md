# iPhone sync acceptance

## December 20, 2026

**Keep the Mac gateway available.** No independent phone upload has been verified. Hardware results require a new recording with the Mac gateway out of Bluetooth range and the Xcode debugger detached.

| Check | Observed outcome |
| --- | --- |
| Build | Xcode 27.3. Unsigned device Debug and Release and simulator builds passed. No simulator runtime test. |
| Signing | Xcode completed the signed arm64 Debug build at 02:44 Central using the Personal Team. The profile expires December 27 at 01:48 Central. The built app declares `bluetooth-central`. A separate command-line signature check returned `CSSMERR_TP_NOT_TRUSTED`. |
| Physical installation | Passed on the USB iPhone running iOS 27.2.1. After the owner enabled Developer Mode and restarted, Xcode prepared the phone and reported “Successfully installed” for the signed app. |
| First launch and server connection | Passed by owner report. After iOS refused the initial launch, the owner trusted the Personal Team certificate, opened the installed app and confirmed a server connection. The live health check also passed. This does not establish a phone gateway heartbeat or recording transfer. |
| Discovery retest | The original scan gave no feedback with Bluetooth permission enabled. Xcode installed and launched the revised scan screen on the iPhone 15 Pro Max. The debugger was detached. Swift name-matching checks and all three build configurations passed. The owner reported pairing and a Pocket Wi-Fi join prompt after tapping Sync Now. Reaching that prompt requires successful accessory authentication and a nonempty recording list. The prompt alone does not confirm file transfer. |
| Mac cross-check | At 11:40 Central the Mac ledger still showed its last verified upload at 21:28 on December 19. The Mac received 22,841,248 of 72,000,762 announced bytes before disconnection. Retries reported Bluetooth off. No receipt for this transfer appeared on the Mac. A phone receipt or a new server entry still needs verification. |
| Recovery on disk | Swift tests passed with synthetic audio and the app's file store. Interrupted staging before audio leaves the item eligible for download. Complete staged audio returns to the queue once across repeated loads. Corruption and a bad receipt retain the file. A matching receipt persists before cleanup. |
| Local integration | Swift decoded responses from the lab smoke suite and tested BLE framing, Wi-Fi framing, encrypted cache and transcript seeks. The in-process API test used a temporary database, mock inference and a stand-in password verifier. It did not test production credentials or a physical radio. |
| Live server | Health and authenticated system, timeline, conversation, people, voices, organizer, preferences and processing reads succeeded in the browser. The sampled conversation had 20 segments from one file. Before installation the Mac gateway was running and no phone gateway was reporting. The active Bluetooth gateway reported zero pending and a last error of OSError. Seven of ten recordings were ready. Two transcription jobs reported HTTP 500 and one recording summary reported ValueError. A separate conversation summary returned to ValueError after a retry. These failures predate phone testing. |

## Physical test results and outstanding checks

Use a dedicated phone gateway key and a different short, non-sensitive recording per case. Finish any backlog first. Record the end time, gateway, size, transfer time, queue depth, receipt match and server row count. Verify the phone's gateway heartbeat separately from processing status. Keep credentials, identifiers, audio and transcript contents out of this record.

| Scenario | Pass criteria | Result |
| --- | --- | --- |
| Pair and check health | Find the intended Pocket, authenticate, read battery, storage and file list. A rejected key leaves the saved pairing usable. | Discovery, authentication and listing passed by owner report and the verified code path. Battery, storage and rejection test pending. |
| Foreground without Mac | With only Pocket and iPhone in range, download a new file over BLE. Verify one matching server receipt, an empty queue, transcript, summary and audio seek from the phone. | Pending |
| Minimized | Enable background sync, leave the app and let it suspend. Start and stop a fresh recording. Check the server before reopening the app. | Pending |
| Locked | Separately lock before discovery, during a download and during upload. Record what reached the server before unlock and what needed a foreground retry. | Pending |
| Bluetooth interruption | Disable Bluetooth in Settings during transfer. Restore it and repeat by going out of range. Verify rediscovery, restart of the interrupted file from byte zero, one intact upload and no duplicate. | Pending |
| Wi-Fi to cellular and back | With cellular uploads off, start a new upload on cellular and verify the queue waits for Wi-Fi. With cellular enabled, switch paths mid-upload both ways. Verify one receipt per file. | Pending |
| Relaunch | Queue a complete download offline, force-quit and reopen. Repeat after reboot and first unlock. Restore internet and verify the same queued file drains once. | Pending |
| Offline library | Open a recent summary and transcript offline, reconnect and verify the timeline refreshes. Clearing library cache must preserve pending audio. | Pending |

A server entry that appears only after reopening counts as recovery. Record that separately from background completion. A recording already on the server cannot establish gateway independence. Check [platform limits and additional manual cases](README.md#transfer-behavior) before evaluating delays. The free signing profile also requires periodic renewal through Xcode.
