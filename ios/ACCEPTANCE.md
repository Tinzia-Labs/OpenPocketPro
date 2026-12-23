# iPhone sync acceptance

## December 20, 2026

**Phone-only transfer passed for the observed backlog.** The unplugged iPhone continued a manually started Bluetooth sync while the Mac gateway was unable to connect to Pocket. The live server gained four recordings. Keep the Mac gateway available as a fallback until locked, minimized, reconnect and network handoff tests pass.

| Check | Observed outcome |
| --- | --- |
| Build | Xcode 27.3. Unsigned device Debug and Release and simulator builds passed. No simulator runtime test. |
| Signing | Xcode completed the signed arm64 Debug build at 02:44 Central using the Personal Team. The profile expires December 27 at 01:48 Central. The built app declares `bluetooth-central`. A separate command-line signature check returned `CSSMERR_TP_NOT_TRUSTED`. |
| Physical installation | Passed on the USB iPhone running iOS 27.2.1. After the owner enabled Developer Mode and restarted, Xcode prepared the phone and reported “Successfully installed” for the signed app. |
| First launch and server connection | Passed by owner report. After iOS refused the initial launch, the owner trusted the Personal Team certificate, opened the installed app and confirmed a server connection. The live health check also passed. The phone gateway was subsequently confirmed in the authenticated server report. |
| Discovery retest | The original scan gave no feedback with Bluetooth permission enabled. Xcode installed and launched the revised scan screen on the iPhone 15 Pro Max. The debugger was detached. Swift name-matching checks and all three build configurations passed. The owner reported pairing and a Pocket Wi-Fi join prompt after tapping Sync Now. Reaching that prompt requires successful accessory authentication and a nonempty recording list. The prompt alone does not confirm file transfer. |
| Mac cross-check | At 11:40 Central the Mac ledger still showed its last verified upload at 21:28 on December 19. The Mac received 22,841,248 of 72,000,762 announced bytes before disconnection. Retries reported Bluetooth off. No receipt for this transfer appeared on the Mac. A fresh read at 11:59 confirmed the same Mac receipt time and no later Mac downloads completed. |
| Recovery on disk | Swift tests passed with synthetic audio and the app's file store. Interrupted staging before audio leaves the item eligible for download. Complete staged audio returns to the queue once across repeated loads. Corruption and a bad receipt retain the file. A matching receipt persists before cleanup. |
| Local integration | Swift decoded responses from the lab smoke suite and tested BLE framing, Wi-Fi framing, encrypted cache and transcript seeks. The in-process API test used a temporary database, mock inference and a stand-in password verifier. It did not test production credentials or a physical radio. |
| Live server | Health and authenticated system, timeline, conversation, people, voices, organizer, preferences and processing reads succeeded in the browser. The sampled conversation had 20 segments from one file. Before installation the Mac gateway was running and no phone gateway was reporting. The active Bluetooth gateway reported zero pending and a last error of OSError. Seven of ten recordings were ready. Two transcription jobs reported HTTP 500 and one recording summary reported ValueError. A separate conversation summary returned to ValueError after a retry. These failures predate phone testing. |

## Live iPhone observations

The owner reported the app open with its download bar advancing. The phone ran build `2a3e35e` with the debugger detached. The owner unplugged the phone while downloading. The Mac USB inventory went from one iPhone at 12:05 to none at 12:05:39. The Mac gateway remained online but reported no new Pocket contact after 11:28:31. Only the active phone gateway had fresh device readings. Times are Central. Pending includes recordings still on Pocket and completed downloads awaiting a verified server receipt.

| Observed | Phone report | Pending | Last sync | Upload failures | Library count |
| --- | --- | ---: | --- | ---: | ---: |
| 11:59:07 | Running over Bluetooth, 96% battery, 244 of 59,634 MB used | 8 | 11:58:53 | 0 | 10 |
| 11:59:42 | Running over Bluetooth | 6 | 11:59:17 | 0 | 10 |
| 12:06:12 | Unplugged, Bluetooth report updated at 12:05:44 | 6 | 11:59:17 | 0 | 10 |
| 12:08:17 | Running over Bluetooth | 4 | 12:07:25 | 0 | 10 |
| 12:14:29 | Running over Bluetooth, owner also saw three remaining | 3 | 12:12:46 | 0 | 10 |
| 12:20:44 | Running over Bluetooth | 3 | 12:12:46 | 0 | 10 |
| 23:34:34 | Last report at 16:23:44, no current Pocket reading | 0 | 16:23:43 | 0 | 14 |

The server deduplicates recordings by content. The initial library's newest entry was from December 19. The falling pending count with unchanged library size was consistent with receipts for existing files. After the gap in live observation, authenticated recording details confirmed four distinct new filenames and server creation times.

| Received (Central) | Bytes | Server outcome | Timed segments | With speaker IDs |
| --- | ---: | --- | ---: | ---: |
| 12:31:22 | 72,000,762 | Transcript and recording summary ready | 524 | 522 |
| 12:45:07 | 55,800,188 | Transcript and recording summary ready | 613 | 607 |
| 12:45:07 | 4,066 | Uploaded, transcription returned HTTP 500 after four attempts | 0 | 0 |
| 14:05:01 | 5,524,312 | Transcript and recording summary ready | 169 | 164 |

The first size exactly matches the transfer interrupted on the Mac. The Mac ledger still had nine receipts, no later device contact and no upload since December 19. The recording API does not retain a gateway ID. Attribution rests on the isolated phone run, Mac ledger and server records. The later phone report was stale and lacked a device reading. The installed build could report zero before listing Pocket, so that reading alone cannot confirm an empty recorder or continuous background operation. No lock or minimize time was recorded for this run.

The December 20 timeline showed 12 of 13 conversation summaries ready. One single-segment conversation from the new recordings failed with `ValueError`. The server waits for all conversation summaries before creating a digest. A sampled ready conversation from the new files had a summary and 17 timestamped, speaker-labeled parts. These are server API checks. The owner subsequently confirmed native playback. Tap-to-seek still needs a physical check.

The later Wi-Fi instructions and download percentage in `8b1e14a`, network retry and heartbeat changes in `b4d8369`, and unknown backlog and error reporting in `ab30fa9` were built separately. Swift tests passed for unknown counts, retained local uploads and route changes with cellular uploads both enabled and disabled. These changes still need installation and physical testing.

## December 21, 2026 · Locked test

Times in this section are Eastern. The owner enabled Background sync, locked the unplugged phone before recording and confirmed it stayed locked through the short recording and initial observation. The debugger was detached. The Mac still had nine verified receipts and had not connected to Pocket since December 20.

| Time | Evidence |
| --- | --- |
| 00:38:26 | The server held 14 recordings before the test. |
| 00:40:07 | Last sync time in the phone report. An empty foreground check can also set this time. |
| 00:41:15 | The phone reported Pocket contact. |
| 00:41:44 | The phone reported Bluetooth, 95% Pocket battery, idle, one pending and zero upload failures. |
| 00:47:44 | The report had not advanced. The library still held 14 recordings. |
| 00:49 | Owner confirmed power and Wi-Fi. The exact time charging started is unknown. |
| 00:51:52 | The phone reported new Pocket contact at 00:50:35 and an idle heartbeat at 00:51:47, still one pending, zero upload failures and the same last sync. No new server recording. |

One pending item on this build can mean either a recording awaiting download or a staged upload. The idle status alone cannot distinguish a completed download from a failed download. No server receipt was observed in the ten minutes following the initial pending report. These observations cannot establish why the transfer waited.

The server still showed 14 recordings at 00:53:44. At 00:53:51 it accepted one 97,670-byte recording lasting 24.444 seconds. The phone reported Pocket contact at 00:53:56 and last sync at 00:53:58. On opening the app, the owner saw zero downloads, zero uploads and “Disconnected”. The 00:54:15 report agreed on zero pending with no upload failures. The recording had a transcript. The exact unlock time was not measured, so this counts as recovery around reopening. Locked end-to-end delivery remains unproven.

The app releases the Bluetooth link after a successful foreground pass. Commit `c5c2646` distinguishes this normal idle state from an unexpected disconnect. The Swift radio state test and Debug, Release and simulator builds passed. This change was not on the tested phone.

### Force-quit test

The owner dismissed the app card from the app switcher before making another recording. As of 00:57:15 Eastern the server had 15 recordings and the last phone report was at 00:55:49. This tests a new recording after a force-quit. It does not establish recovery of a previously staged upload or behavior when minimized.

The owner confirmed relaunch without tapping Sync Now. The iPhone reported Bluetooth contact at 00:57:28, and a single new 102,860-byte file arrived at 00:57:34, matching the phone's last sync to the second. The library reached 16 recordings. Both the owner and the gateway reported an empty queue. Automatic pickup on relaunch passed. Server processing is separate from receipt.

### Minimized test

The owner started with Clock in front and OpenPocketPro left in the app switcher. The baseline was 16 files. The iPhone reported one pending item over Bluetooth at 00:59:15 Eastern, then another Pocket contact at 01:12:36 with one still pending at 01:12:43. The server still held 16 recordings at 01:17:11. A single 66,850-byte file arrived at 01:17:33, 18 minutes 18 seconds after the first pending report. The Mac gateway's last sync remained December 19. At 01:20:05 the new file had a transcript, duration 16.74 seconds, and a summary in progress. The phone's most recent report still predated delivery. The delay measures time from the pending report to server receipt. It does not establish a typical iOS scheduling interval.

The owner confirmed that both devices remained untouched after recording. **Unattended delivery succeeded once after minimizing.** The screen may have auto-locked. The time of any lock and the app's suspension state are unknown. This run cannot establish continuous background operation or delivery with the phone locked before recording.

At 07:04 Eastern all three new recordings were ready and the server held 17 files. The last iPhone report was still 01:12:43 with one pending, zero failures and last sync at 00:57:34. That report predates receipt by 4 minutes 50 seconds. It cannot establish whether the phone verified the receipt or cleared its local queue. The Mac ledger still showed nine receipts and last sync at 22:28:43 Eastern on December 19. Check the next fresh phone report for zero pending and confirm that the server still has a single copy before starting the next trial.

The tested build can release its iOS background callback while the receipt status request is still running. This is one possible cause of stale status. The revised source allows up to three additional seconds after queue handling for that request to finish. Isolated checks cover absent, timely and late reports. The change still needs a phone test comparing the next gateway report with the server receipt before the app reopens.

## Physical test results and outstanding checks

Use a dedicated phone gateway key and a different short, non-sensitive recording per case. Finish any backlog first. Record the end time, gateway, size, transfer time, queue depth, receipt match and server row count. Verify the phone's gateway heartbeat separately from processing status. Keep credentials, identifiers, audio and transcript contents out of this record.

| Scenario | Pass criteria | Result |
| --- | --- | --- |
| Pair and check health | Find the intended Pocket, authenticate, read battery, storage and file list. A rejected key leaves the saved pairing usable. | Discovery, authentication, listing, battery, storage and the phone gateway report passed. Deliberate key rejection pending. |
| Foreground without Mac | With the Mac unable to connect, download over BLE. Verify new server entries, queue status, transcript, summary and audio seek from the phone. | Phone-only transfer and processing verified as above. Owner confirmed playback. Tap-to-seek pending. |
| Minimized | Enable background sync, leave the app and let it suspend. Start and stop a fresh recording. Check the server before reopening the app. | Unattended server delivery confirmed in one run after 18 minutes 18 seconds. Phone acknowledgment and repeat with known screen state pending. |
| Locked | Separately lock before discovery, during a download and during upload. Record what reached the server before unlock and what needed a foreground retry. | Phone locked before recording. One file arrived around reopening after more than ten minutes pending. Separate lock transitions during transfer still pending. |
| Bluetooth interruption | Disable Bluetooth in Settings during transfer. Restore it and repeat by going out of range. Verify rediscovery, restart of the interrupted file from byte zero, one intact upload and no duplicate. | Pending |
| Wi-Fi to cellular and back | With cellular uploads off, start a new upload on cellular and verify the queue waits for Wi-Fi. With cellular enabled, switch paths mid-upload both ways. Verify one receipt per file. | Pending |
| Relaunch | Queue a complete download offline, force-quit and reopen. Repeat after reboot and first unlock. Restore internet and verify the same queued file drains once. | Pending |
| Original audio export | On the updated build, use Download Original beside playback. Save to Files and share a single source, then choose each source of a merged conversation and compare each file's size and SHA-256 to its original. Test cancel, offline and expired sign-in. | Installed in build 3. Owner confirmed the Home Screen icon. Files and share-sheet checks pending. |
| Offline library | Open a recent summary and transcript offline, reconnect and verify the timeline refreshes. Clearing library cache must preserve pending audio. | Pending |

A server entry that appears only after reopening counts as recovery. Record that separately from background completion. A recording already on the server cannot establish gateway independence. Check [platform limits and additional manual cases](README.md#transfer-behavior) before evaluating delays. The free signing profile also requires periodic renewal through Xcode.

## December 21 · Build 3

Xcode built the signed arm64 app on the MacBook. The compiled bundle identified build 3 with the AppIcon asset and contained both Download Original and AI Providers. Xcode reported OpenPocketPro running on the physical iPhone. The owner verified the five waveform bars inside the mint pocket on the Home Screen. The debugger was detached. The previous overnight test used a different build.

The installed export needs a Files and share-sheet check, including a conversation with multiple originals. The installed provider page requires the matching server API. At 07:37 Eastern the live health check succeeded, but the provider route and new PWA PNG returned 404. The local web test used a disposable account. Keep deployment, registration and live synthetic inference as separate checks.

## December 22 · Foreground recovery with two gateways

All times are Eastern. Xcode launched the signed Debug build from `34a04c6` on the physical iPhone running iOS 27.2.1. The debugger was detached. The local signed product passed strict verification, matched the design tokens and still uses build number 3. Its Personal Team profile expires December 27 at 02:48 Eastern. Use commit and installation time to distinguish this build from December 21.

| Time | Evidence |
| --- | --- |
| 21:24–21:25 | Three new Mac ledger entries predated the Xcode launch. The library grew from the earlier 18 to 21. |
| 21:56–21:59 | Phone gateway online. Four pending, with failures rising from two to four. A second Bluetooth gateway also had current device readings. The owner reported Pocket busy and HTTP 502. |
| 22:00 | A short test recording was made. The Mac ledger recorded a new 118,984-byte file. The Mac gateway reported sync at 22:00:30. At 22:00:33 the iPhone reported five pending and four failures. The owner saw downloading, then uploading. |
| 22:01:29 | The iPhone reported a new sync time, zero pending and zero failures. The library showed 22 recording histories, no queued recordings and no queued summaries. |
| After receipt | The owner saw **To verify** at five, then zero with the server reachable. The gateway pending field excludes this verification queue. |

The phone recovered from the observed upload failure and completed its independent checks. Both gateways were active. A single added entry is consistent with deduplication. No claim of exclusive iPhone delivery or byte-for-byte identity with the recorder follows from the count. Neither a new phone-only run nor new background behavior is established by this trial. The live error's upstream cause requires server logs. Preserve the original.

The later `f19048e` diagnostics and ambiguous-response reconciliation passed local synthetic tests. They were absent during the observed recovery. Retest with an isolated phone, no competing gateway and a disposable slow upload. Measure the time to receipt separately from foreground verification. Repeat a server timeout with a committed file and a missing file. Confirm that only a verified, matching stored original clears a staged copy. Never inject damage on the shared beta.

### December 22 · Isolated phone transfer on 34a04c6

**Phone-only delivery passed.** The owner turned off Mac Bluetooth and made one short recording. USB checks before and after delivery showed no attached iPhone. The Mac gateway continued reporting to Tuna, but its last Pocket contact remained 22:08:36 Eastern, last sync 22:00:30 and local ledger 21 receipts through 22:11:13.

Tuna had 22 recording histories before the new iPhone contact at 22:10:14. The phone reported a sync at 22:10:20 with zero pending and zero failures. The library rose to 23 histories and remained there as the summary queue drained from one to zero. The newest recording showed ready, 27 seconds of audio, 22 seconds of detected speech and speakers ready. This supports delivery of one new recording without the Mac gateway. The recording row does not carry a gateway ID.

The phone's separate To verify counter was not observed for this clip. Screen state, manual interaction, content accuracy and playback were not independently checked. Keep the recording. This trial does not establish locked or minimized delivery.

### December 22 · Locked before capture on 34a04c6

**No delivery observed within about 20 minutes.** The owner confirmed locking before capture and estimated the stop around 22:34 Eastern. The server was checked before asking for an unlock. The Mac remained at 21 receipts with no Pocket contact since 22:08:36 and no sync since 22:00:30. USB checks showed no iPhone.

| Time (Eastern) | Tuna observation |
| --- | --- |
| 22:34 | 23 histories. The iPhone's zero pending count was from 22:28:18, before capture. |
| 22:40:17 | Fresh iPhone heartbeat, pending count unreported, zero failures. Last sync stayed at 22:26:39 and Pocket contact at 22:28:14. |
| 22:55 | Still 23 histories and no queued processing. Requested foreground recovery without Sync Now. |

The installed build only sets the device contact time on a new authentication. Reusing a subscribed connection need not update that time. A missing pending count does not identify the transfer stage. A heartbeat cannot establish a completed file listing, an attempted upload or the cause of the delay. No new build was installed during the trial.

Commit `b6eab1b` adds in-memory timestamps for an authenticated stop event and completed file list. It includes those events in the existing device contact timestamp without changing the age of battery readings. Signed Debug, signature verification, unsigned Release and 25 Swift check groups passed locally. Physical validation remains pending.
