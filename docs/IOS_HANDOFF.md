# Native client handoff

This document tracks the server and web implementation. The MacBook session
owns native development, signing, simulator testing and physical device tests.
The server is Tuna CT2593 at https://pocket.tinzia.com. Use the private network.
The native client needs no direct CT143, SQLite or model access.

## Integration order

1. Use the existing cookie session for the owner. Maintain a separate Keychain
   entry for the scoped gateway key. Do not save a password for background sync.
   See [API.md](API.md) for headers, schemas, statuses and session renewal behavior.
2. Bundle [tokens.json](../lab/static/tokens.json). Read GET /api/system and
   GET /api/preferences after login. [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md)
   describes the five sections, appearance and responsive behavior.
3. Build Today from timeline, organizer and processing. Use the server's IANA
   timezone to pick today's date. Show pending reviews separately from facts.
4. In Journal, refetch conversations after splitting, merging or regenerating.
   The ID can change. Use part.recording and part.start to seek to evidence.
   Handle nullable end times. When a saved translation is missing, retain the
   original line. Use the original source run ID and ordinal for translation.
5. Save full entry objects with POST /api/entries. Re-read organizer after
   writes. A suggested deadline is unconfirmed. Manual completion and dismissal
   survive repeated extraction of the same normalized wording. Older inactive
   citations can still open original audio.
6. Use GET /api/voices for review samples. Voice suggestions and enrolled
   identities are separate. Use a confirmed name for timeline participant
   filtering and an ID for global search. Clear stale profile references on merge.
7. Place search on every tab. POST /api/search with quoted phrases, optional
   inclusive date filters, participant ID and offset. Convert U+0001 and U+0002
   to highlight ranges. Preserve Unicode. Never parse highlights as markup.
   Token-prefix matching and lexical ranking run on Tuna.
8. Studio can consume authenticated SSE with URLSession bytes. Read complete
   events separated by blank lines, ignore comments, and disconnect at ready,
   failed or backgrounding. Use original playback time for accelerated replay.
   Facts appear at the last cited segment's end. The final summary and any
   uncited output appear at the end. No reasoning or estimated model progress.
9. Report firmware and used/total MB only when known. A compatible gateway
   reads the desired preference from POST /api/gateway/status and reports
   the applied preference on its next heartbeat. Existing clients can omit
   those fields. Preserve the current transport and pairing until supported.
   Verify the server's digest before treating any upload as complete.

## What is live

The authenticated backend supports journal metadata, source-linked entries,
voice review, relationships, per-line local translations, lexical search,
settings, gateway telemetry, recording jobs, and Studio. Both clients share
one library. The PWA exposes all five tabs and the private search dialog.
The server accepts the native session's voice and timeline API additions.

## Outstanding validation

* Native presentation, background behavior, accessibility, simulator tests,
  physical iPhone tests and Bluetooth/Wi-Fi validation remain with the MacBook session.
* Verify audio byte ranges with session cookies, logout during streaming,
  offline recovery, timestamp seeking across file boundaries and large text.
* Device firmware, storage and preference acknowledgment require gateway support.
  An old gateway may keep reporting only its previous telemetry.
* Retention is indefinite. Work and personal categories are organizational filters
  for one owner. No separate ACLs, automatic deletion or semantic search exist.
* Existing failed jobs remain reviewable in Settings. Never infer success from a
  recording being present. Queue actions operate on original recording IDs.

## Synthetic API fixtures

With the server's Python requirements installed, generate responses in a
temporary directory on a development machine.

```sh
export POCKET_TEST_RESPONSES="$(mktemp -d)"
python -m lab.smoke
ls "$POCKET_TEST_RESPONSES"
```

The test starts a disposable database and mock inference provider. It writes
timeline, voices, people, conversation, search, processing, organizer, system,
preferences and Studio snapshots. These are decoder examples from different
points in the test lifecycle. Do not commit generated library data or substitute
these snapshots for API calls in the app.

## Recovery and synchronization on Tuna

Read `diagnostic` and `retry_target` from processing, recording detail or
Studio. A ready job may have no detected speech or need audio review.
Render `insufficient_evidence` as a notice and keep the player available.
Offer the appropriate retry from [the API contract](API.md#recovery-and-diagnostics).
Wait for a new run before clearing an error and preserve the selected mode.
A summary may include `withheld_segments` or `summary_windows`. Keep all
raw lines accessible and resolve S-number links by their original positions
even when uncertain lines are hidden. A batch is not a Journal boundary.

Keep the durable queue and local originals. An HTTP response alone does
not confirm delivery. Compare its `id` to SHA-256 of the submitted bytes.
A retry with identical bytes is safe. A gateway heartbeat can retain an
old `last_error` alongside a successful sync. Show historical failure counts
separately from current status, pending uploads and the last confirmed sync.

On Tuna the longer request-body allowance covers HTTP/1.1 clients that do
not offer h2. URLSession can negotiate HTTP/2 with the existing shorter
timeout. Exercise a slow transfer, lock, interruption, reconnect and relaunch
on the phone. Confirm the local acknowledgment, a single server entry and
zero pending items. A server-side arrival alone cannot prove this sequence.

Automatic processing remains local. Provider preferences affect manual
analysis only. Never retry an external approval in the background. See
[manual provider analysis](API.md#manual-provider-analysis).
