# OpenPocketPro beta acceptance · December 22, 2026

Tuna CT2593 is the beta. Pike remains out of scope. The MacBook session owns SwiftUI, phone tests and local evaluation. The server session owns APIs, processing, schema, deployment and web/PWA. The server is authoritative. This tracker is the shared handoff. Server acknowledgement is pending.

## Release blocker · stored original integrity

The isolated [receipt drill](../ios/Tests/ReceiptIntegrity.py) exposed an integrity failure in the application code corresponding to 25867db. A normal repeat upload produced one row, an intact file and the same receipt. For **both truncation and equal-length byte damage**, posting the correct bytes again returned HTTP 200 and the expected digest, yet the stored file was still corrupt. This is a disposable reproduction. There is no observation of damaged originals on Tuna.

The upload handler hashes the incoming request and trusts an existing path with that name. Earlier iPhone versions removed a staged copy on a matching receipt. From 8d09720 the iPhone retains it until an independent authenticated read verifies the stored audio. This adds one full Wi-Fi download for each new receipt and does not recheck old receipts. Preserve Pocket originals, recovery copies and snapshots. Native playback and sharing now reject damaged content on read. They cannot fix an incorrect server acknowledgement.

**Server owner** should verify the stored length and SHA-256 before acknowledging a duplicate. On mismatch preserve both copies, return an explicit recoverable failure without confirming receipt, and coordinate safe recovery. Ensure concurrent identical uploads remain idempotent. Run `PYTHONPATH=. python3 ios/Tests/ReceiptIntegrity.py` on disposable data after the fix. Independently compare stored originals with their identifiers and backups before production. No change to the server API or live data has been made by the native owner.

## Baseline and release evidence

Reviewed [API](API.md), [design system](DESIGN_SYSTEM.md), [iOS handoff](IOS_HANDOFF.md), [tokens](../ios/Pocket/tokens.json), the web client and six commits since the previous Mac checkout.

| Commit | Change |
| --- | --- |
| a86c63f | Native service installation and rollback notes |
| 10c2c2b | Empty voice activity detection before language selection and idle GPU release |
| 4f15238 | Conservative second pass, invalid structured summary retry, UI and streaming diagnostics |
| e522650 | Gateway timeouts, isolated restore verifier and quality probe |
| 25867db | Bounded local summaries, uncertain speech exclusion and original citation positions |
| 370391b | Deployment, restore and repeated synthetic results |

The [deployment record](TUNA_DEPLOYMENT.md) identifies 25867db. No subsequent changes under `lab/` through f19048e. All 16 served static files matched the local bytes, including the shell, worker, manifest, icons, design tokens and JavaScript. Health returned HTTP 200. Unauthenticated processing, system, organizer and providers returned 401. The authenticated Processing page and Studio returned results. Direct SSH to Admin was unavailable before authentication. The running backend marker and all private service files still need a fresh server-side comparison. No service, credential or configuration changes were made here.

## Client parity

Implemented means present in code. Tests below cover contracts and data behavior. Device acceptance is listed separately.

| Area | Web/PWA | SwiftUI | Remaining work |
| --- | --- | --- | --- |
| Today | Briefing, priorities, recent items, suggestions | Implemented, including reviewed follow-ups and library time zone | Check rollover, stale data and reading order on phone |
| Journal | Timeline, bookmarks, playback, summary, transcript, rename, split and merge | Implemented, including source selection, Download Original, speaker review and timestamp seek | Files/share and cross-source seeks on phone, boundary edits in disposable library |
| Tasks | Persistent states, owner, priority, evidence and deadline | Implemented with reported dates separate from confirmed deadlines | Concurrent edits, phone-to-web and web-to-phone review |
| Memory | People, voice samples, matches, relationships, corrections and categorized reviews | Implemented with evidence and active or superseded citations | Recurring identity accuracy on real voices, paraphrase deduplication and contradiction or stale-fact detection remain unverified or missing |
| Search | FTS5, quoted phrases, dates, people and source navigation | Uses the same search endpoint and timestamp targets | Check filtered navigation on phone. No offline full-text search |
| Settings | Accounts, upload keys, processing, appearance, devices, providers | Native provider controls, appearance, diagnostics, transfer settings and Keychain sign-in | Advanced account administration opens the site. Check expiry during playback and provider limits on device |
| Processing Studio | Streaming stages, replay, translation, history and individual retries | Foreground queue polling and selected-recording event stream, warnings, attempts, scheduled retries, original playback, timestamped transcript and summary review, individual retry and retry-all for eligible failed recordings | Web bulk retry and atomic retry preconditions pending. Full replay, translation generation and run history remain web-only |
| Offline | PWA shell, online library | Encrypted timeline, organizer, people and up to 39 recent details. Existing task and memory updates queue after first online sync | Reconnect reconciles applied changes. Other edits require review. Offline creation, blind replay and automatic conflict resolution are disabled |

## Current MacBook changes

- 0a4546f added Studio. The retry list excludes busy jobs, ready warnings, inconsistent targets and unrelated conversations. Each request rechecks the board and preserves the summary mode. A queued response is only an acknowledgement.
- 489feda added encrypted edits, server and account isolation, conflict comparison and reconciliation. Sign-out clears the read cache and hides pending changes. Returning to the same account restores them. One pending change per entry prevents local replacement. A changed or missing server entry stays pending.
- 8a9f7d4 added the disposable restore, restart and evidence drill. 8b345ac added the frozen comparison and scoring checks.
- cff30c8 labels uncertain speech, withheld sections and insufficient evidence. Original lines and evidence positions remain available. No changes to Pocket radio, upload ledger, branding or server APIs.
- efa9717 tests two independent owner sessions and duplicate receipt integrity. 92f4450 verifies audio SHA-256 for native playback, voice samples and sharing using the existing download.
- 8d09720 separates durable upload receipts from verification. Signed-in foreground Wi-Fi reads require the expected SHA-256. Failed checks keep the phone file. A gateway-only setup retains copies until library sign-in.
- 34a04c6 adds the authenticated Studio stream and output review. Installed and launched with Xcode on the physical phone. Studio navigation and seeking need a phone test.
- f19048e reports bounded upload error classes, separates recorder and upload warnings and avoids interrupting a slow read with the periodic poll. An ambiguous response can be reconciled during retry backoff only on matching server row ID and verified full original. The actual recovery observed below preceded this change. Signed locally and pushed, awaiting phone installation.

## Live processing investigation

At the initial December 22 baseline, authenticated run histories showed **18 ready recordings, zero queued recordings and zero pending conversation summaries**. All 18 histories were checked. Five had historical failures. No new retry was submitted against already completed jobs. Counts below describe structure, not accuracy. No private transcript or audio was sent to a model.

| Original failure group | History and present evidence | Acceptance |
| --- | --- | --- |
| Very short clip | Four transcription HTTP 500 attempts, then no detected speech on two passes, original retained, zero transcript rows | Valid no-speech handling. Audible content unverified |
| Roughly nine seconds | Four transcription HTTP 500 attempts, then weak speech and one displayed line | Needs listening before relying on the line |
| Roughly 25 minutes | Four summary ValueError attempts, then a newer ready run, 364 rendered transcript rows, nonempty insights and no Studio error | Structurally recovered. Semantic validation pending |

Two other histories showed a later one-second clip with four transcription failures followed by weak speech, and a long recording with one failed summary followed by a ready run. Three clips in total require audio review. Evidence is consistent with empty voice activity detection causing language detection errors and unsuccessful structured model output. HTTP 500 and ValueError alone cannot prove the precise cause per run. Ask the server owner for sanitized stage and exception evidence. Do not regenerate the originals to reproduce a failure.

At 22:01 Eastern the library contained 22 recording histories, up from 21 immediately before the short physical test, with no queued recordings or summaries. The historical analysis above covers the original 18. Further histories require separate inspection.

## Automated checks

| Check | Result on the Mac |
| --- | --- |
| Python regression suite | 424 passed on a complete rerun, including three scoring tests. An earlier concurrent run stalled after 384 passes |
| Swift executable checks | 24 pass groups at f19048e, including independent readback, interrupted receipts, safe gateway error codes, streamed Studio events, API-shaped synthetic fixtures, token parity, malformed queue data, interrupted staging, bad receipts, recovery, edits, conflicts and summary citations |
| Builds | Signed arm64 Debug and strict signature verification passed for 34a04c6 and f19048e. Clean unsigned Release builds passed at both revisions. Bundled tokens matched. The managed environment needed the Swift compiler macro sandbox workaround for these invocations only. No signing settings committed |
| Lab smoke and provider smoke | Passed locally with simulated inference and test credentials. Covers logout, API denial, provider consent, replay prevention, limits, disconnect and local routing. No live egress audit |
| Two-session synthetic client check | Passed task and memory updates in both directions, independent session expiry, logout and authenticated byte ranges |
| Owner readback contract | In an isolated restored library, matched the recording row and complete original. Rejected absent row, absent file, truncation, equal-length damage and expired session. Rechecked restoration of the test file and independent owner session |
| Duplicate receipt drill | **Failed** on two damaged-file cases. Healthy retries passed. This standalone gate runs separately from the Python regression suite |
| Isolated synthetic restore | Passed SQLite integrity and equality of 11 tables including users, preferences, upload keys, people, speaker assignments, entries, evidence and transcripts. Two original hashes and byte lengths passed. FTS5 rebuilt with equivalent contents and working query |
| Interruption and repeated extraction | Startup requeued interrupted transcription and summary. Mock summary finished with expected transcript and content. Repeated extraction with unchanged cited claims preserved manual edits, dismissals and links without duplicates. Changed wording and new speaker runs remain unproven |

See [local checks](../ios/README.md#local-checks) and [restore procedure](TUNA_DEPLOYMENT.md). The server record reports three isolated archive restores with 17, 17 and 18 originals respectively. The new Mac drill uses only synthetic files. Repeat the full table and index comparison on the latest trusted Tuna backup, separately verify service configuration, secrets and model dependencies, and rehearse a replacement host before considering production. Preserve the source archives and snapshots.

## Physical evidence

**Locked before capture · December 22 · 34a04c6.** No 24th server recording during about 20 minutes of monitoring through 22:55 Eastern. A 22:40:17 iPhone heartbeat had no pending count and the last sync did not advance. Mac ledger unchanged. Locked delivery remains unverified. See the [phone log](../ios/ACCEPTANCE.md). Diagnostics in b6eab1b distinguish stop notifications from file listings. Signed and built locally with 25 Swift groups passing, awaiting device installation.

**34a04c6 installed and launched on the physical iPhone.** Xcode detached. The phone reported four pending items and repeated failures. The owner saw a busy recorder and an HTTP 502. After a new recording the count reached five. At 22:01:29 Eastern the phone reported zero pending and zero failures. The owner saw To verify move from five to zero with a reachable server. Only one new recording appeared across two active gateways. The Mac also received a receipt. This verifies recovery and the phone’s observed verification state, with no independent gateway attribution. A later 22:07 report showed the phone still at zero pending and zero failures. The exact HTTP 502 cause is unresolved. Ask the server owner to correlate sanitized CT2520 and CT2593 logs around 21:55–22:02 Eastern. The longer HTTP/1.1 allowance does not establish the HTTP/2 timeout or the phone's negotiated protocol.

**Separate phone-only delivery passed at 22:10:20 Eastern on 34a04c6.** Mac Bluetooth was off and the Mac receipt ledger remained unchanged. The iPhone reported zero pending and zero failures. Tuna gained exactly one recording (22 to 23), with 27 seconds of audio and 22 seconds of detected speech. Both processing queues drained. The separate To verify count for this clip and locked-screen delivery remain unconfirmed.

Earlier [phone log](../ios/ACCEPTANCE.md) records successful foreground phone-only transfer, pairing, playback, and pickup after force-quit and reopen. One minimized upload arrived after 18 minutes 18 seconds. The acknowledgement remained stale. Locked delivery coincided with reopening. There is no continuous background guarantee. iOS can suspend the app between Bluetooth events and defer file transfers. A force-quit can require reopening.

For each new test, use a unique non-sensitive recording, keep the Mac gateway disconnected, record the byte count and compare the upload SHA-256 to one server receipt. Verify the phone queue drains and the server retains exactly one playable original. Check before reopening. Repeat lock before discovery, during BLE download, during upload, minimized, Bluetooth loss and return, Pocket Wi-Fi loss, internet loss, cellular both ways with cellular disabled and enabled, forced relaunch, reboot with pending work after first unlock and an extended unattended interval. Downloads restart at byte zero. Pocket supplies a length, so the transfer cannot prove source-byte identity without an independent read. Never delete a Pocket original. Check To verify separately in the foreground on unmetered Wi-Fi. Phone staging cleanup requires a durable acknowledgement and an independent hash match.

## Benchmark status

[Protocol and scoring](POCKET_BEE.md). The ignored local cohort locks three roughly 150-second candidates and one public synthetic control. The previously saved local 8B previews passed the input checks. Technical, ordinary and noisy times were 57.720, 101.161 and 59.246 seconds. These are scouting transcripts. Real alignment, human reference, confirmed multi-speaker coverage and scoring are pending. The Mac 14B download stopped around 2.2 of 9.3 GB. Available disk space fell to about 13 GiB. No local 14B real-clip run completed. Bee has no exported audio. Score aligned Bee summaries end-to-end only. Missing capture remains unknown without independent evidence.

The recorded synthetic comparison found six of six target facts and both intended commitments in all three controlled outputs. 8B and 14B each added one unsupported task. The approved ChatGPT synthetic output added none. CPU times were 91.403 and 178.811 seconds versus 9.634 seconds for the earlier provider run. These measurements use different hardware. The separate two-voice synthetic speech control measured 2.38% word error and six of six midpoint assignments. No real-world winner or peak resource comparison yet. Keep Ollama local. Any specific real ChatGPT transcript requires separate owner consent.

## Handoff and decisions

1. Server owner to coordinate conditional entry updates and a supported revision token before automatic replay. The current read-before-write check can race with another client between requests. Add idempotent creation before queuing new items.
2. Server owner to confirm the deployed marker, review sanitized failure evidence, add failed-only retry preconditions and web bulk controls, and test changed wording, corrections across diarization reruns and contradiction handling. Do not replace accepted records or erase history.
3. MacBook owner to install f19048e when idle, execute the physical matrix, and verify offline edits against a disposable web library. Preserve pending uploads and pairing.
4. Owner authorization remains required for external real-data inference or any Pike deployment. Neither is required for local testing.
