# OpenPocketPro HTTP API

Examples use `https://recordings.example.com` for your own private origin. Paths below include the API prefix.
The application uses JSON unless specified. All examples use synthetic values.
Send requests over trusted HTTPS. Keep recordings, response bodies, queries, cookies,
and keys out of logs and analytics. Responses are private and must not be cached by proxies.

## Transport and authorization

* Except for setup, sign-in and liveness, access requires the owner's session cookie.
  Use a cookie-aware session and send `X-Pocket: 1` on **every owner POST**, including search.
  Send `Content-Type: application/json` for JSON. An empty POST needs no JSON body.
* Production returns the HTTP-only, Secure, SameSite Strict `__Host-pocket` cookie on sign-in.
  The short session lasts 12 hours. Remembered sessions last 30 days. Retain the cookie
  across launches only if the user opted in. Sign out with the API before discarding it.
* Upload keys are separate bearer credentials. They authorize only the two gateway operations
  below. They cannot search, list, read, export or administer the library.
* Optional assistant credentials are also separate. Each authorizes only its own MCP path.
* Successful requests return HTTP 200 unless noted. Errors use `{detail: string | validation[]}`.
  Handle 400 invalid value, 401 missing session or incorrect credentials, 403 missing header,
  404 missing or superseded object, 409 busy/stale, 413 too large, 415 unsupported media,
  422 malformed fields and 502/503 unavailable service. Refetch after a conflict.
* IDs are opaque strings. Timestamps such as `created`, `updated`, `last_sync` and
  `retry_at` are Unix seconds. Audio offsets and durations are seconds, possibly fractional.
  Local days are YYYY-MM-DD. A question mark in the descriptions means nullable or optional.
  Clients should ignore unknown keys. OK below means `{"ok":true}`.

## Access and settings

| Operation | Inputs | Success |
| --- | --- | --- |
| GET /api/setup/status | Public | `{required:bool}` |
| POST /api/setup | Public once, JSON `{setup_key,username,password}` | OK, session cookie |
| POST /api/session | JSON `{username,password,remember:bool}` | OK, session cookie |
| POST /api/logout | Empty | OK, revoked cookie |
| GET /api/account | None | `{username,upload_keys:[{id,name,prefix,created,revoked?}],gateway_reports:[{upload_key_id,name,status,updated,last_sync?,failures,last_error?}]}` |
| POST /api/account/password | JSON `{current_password,new_password}`, at least 12 characters | OK, new session, other sessions revoked |
| POST /api/account/upload-keys | JSON `{name}` | `{id,name,key}`, secret shown once |
| POST /api/account/upload-keys/{id}/revoke | Empty | OK |
| GET /api/system | None | `{worker,timezone,recordings:int,audio_bytes:int,retention,index,languages:[string],design:Tokens}` |
| GET /api/preferences | None | `{appearance}` |
| POST /api/preferences?mode=system | One of system, light, dark | `{appearance}` |
| GET /healthz | Public liveness only | OK or 503 |

Names are case-insensitive at login. Rotate an upload key by creating a new one, switching
the device and revoking the old ID. `design` matches [tokens.json](../lab/static/tokens.json).
`retention` is indefinite. No automatic removal or remote wipe is provided.

## Gateways and device preferences

**POST /api/recordings** accepts the raw bytes as the body with URL-encoded basename
in `X-Filename`. Use `Authorization: Bearer <upload key>` or an owner session.
The limit is 256 MiB. Supported formats are MP3, WAV, M4A, MP4 and WebM.
The returned `{id}` is the lowercase SHA-256 digest of the original bytes. Verify it
before marking a transfer complete. Identical files return the original ID and metadata.
A repeat upload is acknowledged only when the stored file still matches that digest. If
it does not, the damaged file is kept beside it as `<id>.damaged-<random>` and the
uploaded bytes take its place.

**POST /api/gateway/status** requires the bearer key. A minimal body is
`{"status":"running"}`. Use running, idle or error. Other fields are optional.

```json
{
  "status":"running", "last_sync":1797600000, "failures":0, "last_error":null,
  "battery":78, "pending":0, "transport":"Bluetooth", "device_seen":1797600000,
  "firmware":"1.8", "used_mb":105, "total_mb":8192, "preference":"auto"
}
```

`battery` is a percent. `transport` is Wi-Fi or Bluetooth, `last_error` a short
alphanumeric error class. Return `{ok:true,preference:"auto"|"bluetooth"}`.
A compatible gateway reads the preference and reports the actually applied value
in the next request. Older gateways can omit the field.

**POST /api/devices/{key_id}/sync?mode=auto** uses the owner cookie. The mode
is auto (Wi-Fi preferred with Bluetooth fallback) or bluetooth. Returns
`{preference}`. This stores a desired preference. Only show it as applied
when the device reports a matching value. GET /api/processing supplies each
gateway's state by active key ID. Unknown data should remain unknown.

## Assistant access (MCP)

Assistants such as Claude Duet and ChatGPT can read the library through MCP. Each is off until the
owner connects it. Claude uses `/mcp` with a fixed key created under Account. ChatGPT cannot send a
fixed key, so it uses `/mcp/chatgpt` and signs in with OAuth. Each credential opens only its own path,
and no other credential opens that path.

| Operation | Inputs | Success |
| --- | --- | --- |
| POST `/api/account/assistants/claude/key` | Owner session, empty body | `{key}`, shown once. Replaces the earlier key |
| POST `/api/account/assistants/{name}/revoke` | Owner session, `claude` or `chatgpt`, empty body | OK. Access ends at once |
| POST `/mcp`, `/mcp/chatgpt` | That assistant's key or access token, one JSON-RPC message up to 64 KiB | MCP result. GET and DELETE return 405 |

`GET /api/account` includes `assistants`: `{name}` when off, otherwise `{name,prefix,created,used?,lookups}`.

The tools are `find_conversations`, `get_conversation`, `list_tasks` and `list_people`. All are
read-only. They return finished summaries and their decisions, commitments, actions, facts,
deadlines and questions, plus tasks, names and relationships. They never return transcripts,
audio, voice samples, file names, memories, dismissed tasks or removed recordings. A conversation
without a finished summary is omitted because its temporary title is transcript text.

The endpoint is stateless. It supports MCP 2026-07-28 and the `initialize` handshake of
2025-11-25, 2025-06-18 and 2025-03-26. Requests with a browser Origin other than the assistant's own are refused.
The proxy accepts `/mcp` only from [Anthropic's published outbound addresses](https://platform.claude.com/docs/en/api/ip-addresses)
and `/mcp/chatgpt` only from [OpenAI's](https://openai.com/chatgpt-connectors.json), refreshed daily.
Other customers share those addresses, so the key remains the real control.

To connect Claude:

1. In OpenPocketPro on the web, open Settings, Account, Assistant access and create the Claude key.
2. In Claude, open the connector settings and add a custom connector with the address
   `https://recordings.example.com/mcp`.
3. Choose API key as the sign-in method, send it as `Authorization: Bearer`, and paste the key.
4. Keep approval on for connectors that can send, buy or change something. Recorded speech can
   contain text that looks like an instruction.

To connect ChatGPT, add a custom MCP server on the ChatGPT website with the address
`https://recordings.example.com/mcp/chatgpt` and choose OAuth. ChatGPT opens OpenPocketPro, where the owner signs in
and approves. OpenAI limits custom servers to some plans. The desktop app's own MCP form connects from the computer
instead of from OpenAI, so it is refused.

### ChatGPT sign-in

| Operation | Access | Purpose |
| --- | --- | --- |
| GET `/.well-known/oauth-protected-resource/mcp/chatgpt` | Public | Resource metadata, also at the root well-known path |
| GET `/.well-known/oauth-authorization-server` | Public | Authorization server metadata |
| GET `/oauth/authorize` | Public page | Sign-in and approval. Holds no private data |
| POST `/api/oauth/authorize` | Owner session and `X-Pocket` | Checks a request, then allows or denies it |
| POST `/mcp/chatgpt/token` | OpenAI addresses | Exchanges a code or refresh token |

There is no client registration. Only ChatGPT's published client and return addresses are accepted, and
S256 PKCE is required. Codes last two minutes and work once. Access tokens last one hour. Refresh tokens rotate
and last 30 days from their last use. Reusing a code, or a refresh token more than a minute after its first use,
ends the connection. Only token hashes are stored. A new approval replaces the earlier one.
Set `POCKET_PUBLIC_URL` to your own address. The built-in default is the maintainer's server.

Everything the assistant reads leaves the private network and goes to its provider.

## Today, Journal and conversations

**GET /api/timeline** accepts optional query parameters `offset` (number of matching
days to skip), `date`, `marked=true`, `participant` (confirmed display name)
and `q` (case-folded substring). Use POST /api/search for library-wide queries.
Returns up to seven dates, newest first. Items inside each day are chronological.

```text
{timezone, more:bool, processing:int, days:[{
  date, overview?, pending:int, last?,
  digest:[{id,title,text}], actions:[{id,kind,text,owner?,due?}],
  items:[{id,title,start,marked:bool,duration:number?,people:[name],status,
          previous?,summary,files:int}]
}]}
```

Day overviews and actions cover the entire day, including when items are filtered.
Start is local ISO 8601 with UTC offset. Processing counts recordings whose state
is not ready, including failures. Today combines the current local day with
GET /api/organizer and GET /api/processing. Never present yesterday's briefing as today's.

**GET /api/conversations/{id}** returns
`{id,day,start,title,marked,previous?,parts:[Part],summary:Summary,status,error?,model,mode,attempts,retry_at,active}`.
Part contains `recording,file,start,end?,local,epoch,text,uncertain,speakers:[label],people:[name],source?,ordinal?,translations:{language:text},edit?,mode,model`.
The source is the transcript run ID and ordinal is its zero-based line number.
Audio offsets always refer to the Part's original recording, even in multi-file conversations.

Summary may be empty while pending. Its available fields include `conversation_title`,
`conversation_type`, `summary` (text), and arrays of cited objects. The primary keys
are participants/name, important_facts/fact, decisions/decision, commitments/commitment,
action_items/action, dates_and_deadlines/date_or_deadline and open_questions/question.
Each object may contain owner, due, kind, context and `segment_ids` such as
`["S1","S3"]`. These are one-based labels in this result, separate from source ordinals.

| Operation | Inputs | Success |
| --- | --- | --- |
| POST /api/conversations/{id}/metadata | JSON `{title?:string,marked?:bool}`, max 120 characters, blank resets title | `{title?,marked}` |
| POST /api/conversations/{id}/edit?action=split&index=N | N is the zero-based first line of the second conversation, greater than zero | OK |
| POST /api/conversations/{id}/edit?action=merge&previous=ID | Immediate same-day predecessor | OK |
| POST /api/conversations/{id}/edit?action=summary | Empty | `{id}` queued |

Refetch the timeline after edits. IDs can change. Manual titles and bookmarks
follow the first source timestamp. Split and merge never alter original bytes.

## Tasks and memories

**GET /api/organizer** returns `{items:[Entry],relationships:{personID:label},reviews:[{recording,run,speaker,name,person}]}`.
Reviews are unconfirmed voice candidates. Entries are materialized from cited
local summaries and manual input. Each generated entry retains evidence.

**POST /api/entries** creates a manual entry or updates an existing one when
`id` is included. Send the entire editable object, including unchanged values.
Returns `{id}`. Evidence and update times are server-managed.
When updating, send back the `updated` value you read. If the entry has changed since,
the server saves nothing and returns 409. Without `updated` the last write wins, which
keeps earlier clients working.

```json
{
  "kind":"task", "text":"Check the draft", "state":"accepted", "priority":"high",
  "due":null, "owner":null, "category":"work", "person":null
}
```

* `kind` is task or memory. Text is required and limited to 1500 characters.
* `state` is suggested, accepted, waiting, completed or dismissed. Only tasks
  support waiting and completed. Accepting a memory confirms it for search.
* `priority` is low, normal or high. `due` is an explicit YYYY-MM-DD date or null.
  `owner` is optional free text up to 100 characters. `person` is a linked person ID or null.
* Categories are personal, work, interests, dates and people. Categories separate
  views within the same private library. They are not separate access-control domains.
* Read objects add `id,updated,sources:[{entry,conversation,recording,start,ref,stated_due?,active}]`.
  If active is zero use the recording and start, since the conversation changed.
  A reported deadline is evidence only. No completion or calendar date is inferred.
* Repeated suggestions with matching normalized kind, wording, owner and reported
  due text share one entry. Corrections and dismissals persist. Paraphrases can differ.

## Global search

**POST /api/search** with JSON and the owner request header. Search text stays
out of the request URL. All filters except q are optional.

```json
{"q":"\"draft review\" project","after":"2026-01-01","before":"2026-12-31","participant":"","offset":0}
```

Returns `{results:[{kind,target,title,day,recording?,start?,snippet}],more:bool}`.
Pass the confirmed **person ID** here, unlike the timeline name filter. Dates are
inclusive. Results are ranked, 40 per page. Add 40 to offset for the next page.
Terms are ANDed token prefixes. Quotes require adjacent complete tokens under
SQLite's Unicode tokenizer. Punctuation and accent normalization follow FTS5.
The snippet contains U+0001 before each hit and U+0002 after it. Render as attributed
plain text. Never interpret snippets, titles, transcripts or model output as HTML.

| Kind | Target |
| --- | --- |
| segment, conversation, summary | Conversation ID |
| recording | Recording ID for unsegmented transcript fallback |
| digest | Local date |
| person | Person ID |
| task, memory | Entry ID |

If a recording and start are present, play the original at that timestamp.
For overview matches this may be the conversation start. A cited claim uses the
first supporting line. A missing timestamp has no synthetic fallback. Date and
participant filters use source conversations where available, manual entry
update day and linked person otherwise. Only accepted memories and non-dismissed
tasks enter their respective indexes. Source transcripts remain searchable.
The private SQLite document table separates object locators from FTS ranking.
A future local retriever can reuse the locators and filters. No cloud indexing
or semantic search is enabled.

## People and speaker review

* GET /api/people returns `[{id,name,created,sample_count,samples:[{id,recording_id,recording_name,diarization_run_id,speaker_id,created,start?,end?}]}]`.
* GET /api/voices accepts `recording` and `offset` and returns `{items:[Voice],more}`.
  Offset is in recordings, 30 at a time. Each Voice contains
  `diarization_run_id,recording_id,name,speaker_id,start?,end?,person?{id,name},suggestion?{id,name,similarity}`.
  A suggestion requires review. Similarity is a cosine measure, never a probability.
  No endpoint exposes voice embeddings.
* For history, use GET /api/timeline with participant set to the confirmed name.
  For linked facts, filter organizer items by person ID and accepted memory state.

| POST path | JSON | Success |
| --- | --- | --- |
| /api/people | `{name}`, max 80 characters | `{id,name}` |
| /api/people/{id}/relationship | `{label}`, max 100 characters | OK |
| /api/people/{id}/rename | `{name}` | `{id,name}` |
| /api/people/{id}/merge | `{target_person_id}` | OK, source removed |
| /api/people/{id}/delete | Empty | OK, voice assignments cleared |
| /api/people/assign | `{diarization_run_id,speaker_id,person_id}` or name in place of person_id | `{person_id,name,voice_sample_enrolled:bool}` |
| /api/people/unassign | `{diarization_run_id,speaker_id}` | OK |
| /api/people/reject | `{diarization_run_id,speaker_id,person_id}` | OK |
| /api/people/samples/{id}/split | Empty | OK |

## Processing and playback

* GET /api/recordings accepts q and offset. Returns up to 50 objects with
  `id,name,created,captured?,bytes,status,error?`. Captured is device wall time.
* GET /api/recordings/{id} adds `audio_duration?,speech_duration?,transcript?,summary?,summary_mode,
  latest_run_id?,job,attempts,retry_at,selected_stt?,selected_llm?,segments,speaker_groups,
  speaker_turns,diarization?`. The recording summary is a serialized JSON string or legacy
  text. Conversation summaries are objects. Segments include ordinal, start, end, text,
  uncertain, speaker_ids, words and available decoding metrics. Speaker turns include
  ordinal, start, end, speaker_id, overlap and nullable confidence.
* GET /api/recordings/{id}/audio returns original bytes and supports Range with HTTP 206.
  Supply the owner session on every byte-range request.
* GET /api/recordings/{id}/runs returns processing attempts with id, parent_run_id,
  source_transcription_run_id, created, completed, status, error, summary_mode, stt_model,
  stt_parameters, stt_metrics, transcription_attempts, llm_model and llm_api_style.
  Parameters and metrics are nullable JSON strings.
* GET /api/recordings/{id}/diarization returns run records with id, created, completed,
  status, model metadata, metrics and errors when available.
* POST /api/recordings/{id}/retry takes query parameters `mode` (automatic, personal,
  business, meeting or detailed), `full=true` for all stages or `transcript_only=true`
  for speech with existing turns. Without flags it regenerates the recording summary.
  Returns OK when queued. Transcript-only clears the previous recording-level summary.
* POST /api/recordings/{id}/diarize waits for the local service and returns
  `{id,status,error?,...metrics}`. Inspect status even on HTTP 200.
* GET /api/processing returns the following live dashboard structure.

```text
{
 models:{stt,llm,stt_choices:[string],llm_choices:[string]},
 recordings:[{id,name,status,error?,attempts,retry_at,audio_duration?,speech_duration?,
   job,summary_mode,stt_model?,llm_model?,stt_metrics?,speakers?,speaker_error?,diarizer?,embedding_error?,
   has_transcript:bool,diagnostic?,retry_target?}],
 conversations:[{id,title,status,error?,model,attempts,retry_at}], digests:[{day,retry_at,error?}],
 gateways:[{id,name,updated?,last_sync?,battery?,pending?,transport?,device_seen?,
   failures?,last_error?,status?,firmware?,used_mb?,total_mb?,preference?,applied?}]
}
```

POST /api/processing/models?stt=NAME&llm=NAME applies allowed choices to future work.
Returns the models object. Use the returned lists, never arbitrary provider URLs.

## Processing Studio

GET /api/recordings/{id}/studio is a cookie-authenticated SSE stream. Each data
event is a complete JSON snapshot. It sends the current state on connection,
updates on observed changes, and periodic comment heartbeats while waiting.

```text
{name,status,stage,error?,job,source?,segments:[{ordinal,start,end,text,uncertain,speakers:[id]}],
 labels:{speakerID:name},transcript?,summary?,speakers?{id,status,error?,model_id?,transcript_run_id},
 languages:[string]}
```

Stages include queued, transcribing, diarizing, summarizing, ready and failed.
Some jobs skip stages or finish between observations. Close the stream at ready
or failed. Refresh on a new job. The named event `unavailable` has a numeric
HTTP status as data. Handle 401 by discarding private state and signing in.
Replay is a client-side presentation of stored audio offsets. It never starts a job.

POST /api/recordings/{id}/studio/translate?source=RUN&ordinal=N&language=LANG
accepts one existing segment and a language from the stream. It returns
`{translation,model}`. Only configured local Ollama is eligible. An idle worker
and current source are required. Handle 409 by refreshing or waiting. Translation
is explicit and stored separately, available on the conversation part after refetch.
Keep original text visible for untranslated lines.

## Recovery and diagnostics

Recording detail, processing rows, and Studio snapshots add nullable
`diagnostic` and `retry_target`. The targets are `summary` and `full`.
Send the existing retry request with no flags for the former and
`full=true` for the latter. The server restarts from audio if there is no
transcript. Use the returned summary_mode when preserving a user's selection.
Processing recording rows include `has_transcript:bool`. Unfinished
conversation rows include attempts and retry_at.

A terminal job can have insufficient evidence. Inspect diagnostic and
`stt_metrics` (JSON string) before displaying success. A first pass with
no detected speech triggers one more conservative decode without a prompt
at a lower VAD threshold. The resulting stt_metrics.outcome can be:

* `no_speech` means neither pass detected speech. Keep the audio accessible.
  There is no transcript, summary or action to present.
* `review` means a second pass returned possible speech. Its segments are
  uncertain. Offer audio review and full retry.

A summary with `outcome: "insufficient_evidence"` is a review notice rather
than an AI conclusion. It has no extracted tasks or facts. A
`structured_retry: true` flag records a successful local schema-constrained
retry after invalid or truncated output. No provider credentials are returned.

### Long summaries and uncertain speech

Automatic summaries omit lines flagged uncertain from the model input.
The optional integer `withheld_segments` counts omitted lines for mixed
transcripts. If all lines are uncertain the outcome is insufficient evidence.
Raw transcript lines and original audio remain available. Never renumber
segments in the client. For example, a citation to S3 still means the third
original segment when the second one was withheld.

The optional integer `summary_windows` counts the batches used to fit a long
input into local model context. Do not render these as new conversations.
Structured claims retain their original one-based evidence references across
batches. Only the narrative is consolidated. Both fields are inside the
summary object, which is JSON-encoded in recording detail.

## Manual provider analysis

All paths below are relative to `/api/providers`. Use the owner's authenticated
cookie and usual POST header. The link helper uses a separate single-use
capability as described below. Upload credentials do not authorize analysis.

`State` has `{local,connected:bool,email?,model?,models:[{slug,name}],limited:bool,
ready:bool,routes:{summary,briefing,tasks,memory,assistant},notice?,result?}`.
Route values are `ollama` or `chatgpt`. A route is a manual analysis preference.
Ingestion and automatic retries always use the configured local pipeline.

| Method and path | Body | Response |
| --- | --- | --- |
| GET /api/providers | None | State |
| POST /local | Empty | State after checking local weights |
| POST /pair | Empty | `{code}` valid 15 minutes, only while disconnected |
| POST /disconnect | Empty | State with revocation notice |
| POST /available | Empty | State after refreshing external models |
| POST /check | `{model,credits_off:true}` | State with external synthetic result as a JSON string |
| POST /route | `{task,provider}` | State |
| POST /preview | Selection | `{text,provider,model,task,source,ticket}` |
| POST /run | Selection plus `{ticket,send_to_chatgpt:bool}` | `{result:string,seconds:number}` |

Selection is `{task,source,question?}`. Use the local YYYY-MM-DD date for
`briefing`, otherwise a conversation ID. `assistant` requires a question
(up to 1,000 characters). Reject or narrow inputs over 96,000 UTF-8 bytes.
Display the exact text, model and provider before each run. A ticket is
bound to that preview and session for five minutes. Always preview again
after expiry, changes or submission. Only send true for an explicitly
approved external preview. Never automate `/check` or cloud approval.
Provider failures include 403 for missing destination consent, 409 for
changed state, 413 for excess input, 429 for plan limits and 502 for
upstream failure. There is no automatic provider fallback. Manual results
do not change library records.

The [local connection helper](CHATGPT_SUMMARIES.md) uses `X-Pocket-Link`
with the pairing code for GET and POST `/api/providers/link`. GET returns
`{host,client_id?,subject?}`. POST consumes the code, accepts
`{client_id,issuer,nonce,id_token,access_token,refresh_token,token_type,
expires_in,scopes:[string],saved_at}` up to 65,536 bytes and returns
`{ok:true}`. Keep this exchange in the helper. Never persist the link
code or log credentials in client diagnostics.

## Recently Deleted

Both clients use the same owner session. POST requires X-Pocket: 1.
These actions are reversible library changes. No cleanup timer or permanent erase.
Source devices, previous exports, independent tasks and confirmed memories are preserved.

* GET /api/trash returns an array of {id,name,mode,deleted} with Unix seconds.
* POST /api/recordings/{id}/trash?mode=recording moves one complete source
  and its generated text to Recently Deleted. Use mode=transcript to remove
  the text and summaries while keeping authenticated original playback there.
  This affects all conversations built from that source, including splits.
* POST /api/recordings/{id}/restore returns the source to the active library.
  Both writes return {ok:true}. Refresh the timeline after each action.
  Busy and stale actions return 409. A gateway receipt never restores an item.
* GET /api/timeline includes trash_revision. Invalidate offline read caches
  when it changes. Preserve pending edits and the durable audio queue.
* For pending upload verification, the signed-in owner's audio GET may use
  `X-Pocket-Verify: 1` to read back a retained original even after removal.
  This flag does not grant authentication. Removal is reversible and does
  not reclaim storage or erase the underlying audio or text.
