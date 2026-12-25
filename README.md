# OpenPocketPro

A single-owner phone library for Pocket recordings. See the [native iPhone app](ios/README.md) for direct synchronization and the [release notes](docs/RELEASE_NOTES.md) for what each version includes.

The native iPhone client or the Mac handles Bluetooth and Wi-Fi,
your server stores audio and queues work, and private OpenAI-compatible endpoints on a
GPU host handle transcription and summaries. The phone can also import files.

This is a source fork of [Pocket Libre by Shah Baig](https://github.com/shahcolate/pocket-libre/tree/2d2094e6f50d11d3be8ec59ca802e38f4fefe9aa)
at `2d2094e6f50d11d3be8ec59ca802e38f4fefe9aa`, imported without GitHub automation.
See the [MIT license](LICENSE), [original manual](UPSTREAM.md) and [protocol](PROTOCOL.md).
The upstream `pocket-libre web` app is unauthenticated. Keep it on localhost.
The lab app below runs separately.

[AI Providers](docs/CHATGPT_SUMMARIES.md) keeps automatic processing local and supports optional, explicitly approved ChatGPT plan requests for manual analyses.

## Live server

The live server uses the native systemd installation described in
[docs/TUNA_DEPLOYMENT.md](docs/TUNA_DEPLOYMENT.md). The Compose command below is
for installations that already use the repository's Compose configuration.

Clone this repo. In its root generate two different random keys once, then
store them in a password manager. Keep .env and all data off GitHub.

```sh
umask 077
( set -C
  {
    echo "POCKET_SETUP_KEY=$(openssl rand -hex 32)"
    echo "POCKET_UPLOAD_KEY=$(openssl rand -hex 32)"
  } > .env
)
```

Add the following to .env, replacing the example host and model IDs with
the private services actually running on your GPU box. Use a trusted encrypted
network or TLS. A container's loopback points to itself.

```ini
STT_BASE_URL=http://gpu-host.example:8000/v1
STT_MODEL=large-v3-turbo
LLM_BASE_URL=http://gpu-host.example:11434/v1
LLM_MODEL=qwen3:14b
```

Set `STT_API_KEY` and `LLM_API_KEY` only if required. The speech server must
accept multipart POST /v1/audio/transcriptions and return JSON with text.
Speech activity filtering is enabled by default (`STT_VAD_FILTER=true`) to
prevent long silent stretches from turning into repeated hallucinated phrases;
set it to `false` only for a provider that does not support this request field.
Ollama or another local server must support POST /v1/chat/completions.
Defaults use loopback. There is no automatic fallback to a hosted provider.
Changing either URL changes who receives the audio or transcript.

### Local faster-whisper controls and benchmark

`lab/whisper_flex.py` is a private, CUDA-backed OpenAI-style transcription
endpoint. It accepts Turbo and Large V3, VAD controls, previous-text
conditioning, decoding thresholds and word timestamps. Keep it on a trusted
private network; require `INFERENCE_API_KEY`. The application records the model,
decode parameters, timing and GPU memory readings for each processing run.
Set `STT_INITIAL_PROMPT` to a short, privacy-safe vocabulary hint for relevant
names and technical terms. Validate it on representative speech; the synthetic
sample recovered “Thanh” with this hint and reduced WER from 12.5% to 9.4%.

`lab/benchmark.py` runs a repeatable matrix for both model sizes, VAD on/off,
previous-text conditioning on/off, and three VAD threshold/silence/padding
combinations. It writes JSONL metric records and transcript files with mode
0600 into `POCKET_BENCHMARK_DIR`; protect that directory like the audio library.
Place manually checked transcripts in a separate private directory using the
matching audio basename plus `.txt` to calculate WER. Without that reference,
the benchmark reports repetition, confidence, segment timing, RTF and GPU
memory, but cannot measure missing speech or lexical accuracy.

```sh
RECORDING_SHA256='replace-with-recording-file-id'
POCKET_BENCHMARK_DIR=/var/lib/openpocketpro/benchmarks \
  python -m lab.benchmark "/var/lib/openpocketpro/$RECORDING_SHA256"
```

The default sweep uses the configured private STT endpoint and API key. Benchmark
transcripts and references must never be committed or sent to a hosted provider.

The recording view supports Automatic, Personal, Business, Meeting and Detailed
summary modes. Structured JSON is stored per processing run and its factual list
items cite transcript segment labels; those labels jump to the supporting audio
time in the PWA. Older plain-text summaries continue to display as-is. Re-run a
summary without audio inference from the recording view.

For Ollama's native chat API, set `LLM_API_STYLE=ollama`, set `LLM_BASE_URL`
to the Ollama origin without `/v1`, and set `LLM_MODEL` to an installed model.
This mode disables Qwen thinking and caps generated output so summaries are
returned in the `content` field. Other OpenAI-compatible providers use the
default `LLM_API_STYLE=openai` behavior.

```sh
docker compose -p openpocketpro up -d --build
curl -f http://127.0.0.1:8266/healthz
```

Use a dedicated private HTTPS origin on your existing VPN or reverse proxy,
forwarding to 127.0.0.1:8266. Allow large audio bodies, byte ranges and the
Authorization header. Disable proxy caching and request logging for this
origin. Keep all three services off the public internet.

### Assistants on a Docker installation

Claude and ChatGPT access is off until you connect it, and needs two extra steps on your own installation.
[docs/API.md](docs/API.md#assistant-access-mcp) describes what each assistant can read.

1. Set your own public address in .env before connecting ChatGPT. The default is
   `https://pocket.tinzia.com`, so without this ChatGPT is sent to the wrong site to sign in.

   ```ini
   POCKET_PUBLIC_URL=https://recordings.example.com
   ```

2. Limit who can reach the assistant paths in your reverse proxy. The container does not check
   source addresses. It only requires the key or sign-in.

   | Path | Allow only |
   | --- | --- |
   | `/mcp/chatgpt` and below | [OpenAI's published addresses](https://openai.com/chatgpt-connectors.json), which change |
   | `/mcp` | Anthropic: `160.79.104.0/21` and `153.61.208.0/20` |

   Match `/mcp/chatgpt` before `/mcp`. OpenAI's servers must also reach `/.well-known/oauth-protected-resource`,
   the same path followed by `/mcp/chatgpt`, and `/.well-known/oauth-authorization-server`. These hold no
   private data. Everything else, including the `/oauth/authorize` approval page your own browser opens,
   can stay on your VPN.

The [Traefik files for `pocket.tinzia.com`](deploy/tuna/pocket-http1/) are a working example, including a daily update of
OpenAI's addresses.

After setup, open the origin in Safari and use Share → Add to Home Screen.
Sessions use persistent secure cookies. The PWA requires connectivity.
For Bluetooth sync and offline reading, use the [SwiftUI iPhone app](ios/README.md).

On first visit, create the administrator account with the one-time
`POCKET_SETUP_KEY`. The setup route becomes unavailable after account creation.
Passwords use Argon2id; browser sessions are stored in SQLite and protected by
secure, HTTP-only cookies. “Remember me” keeps a session for 30 days; unchecked
sessions expire after 12 hours. Change the password or manage device upload keys
from Account settings. New upload keys are displayed only once; the page lists
their name, prefix, creation date and revocation status. Revoking a key stops
future uploads from that device. Reset an administrator password on the server
with `POCKET_DATA=/var/lib/openpocketpro /opt/venv/bin/python /opt/lab/cli.py reset-admin-password`;
this revokes all browser sessions.

Keep `POCKET_SETUP_KEY` and `POCKET_UPLOAD_KEY` separate. The setup key is
bootstrap-only and can be removed from the server environment after setup.
Automated gateways use upload keys, never the administrator password.

## Web and client integration

See the [authenticated API](docs/API.md), [design system](docs/DESIGN_SYSTEM.md),
[shared tokens](lab/static/tokens.json) and [native client handoff](docs/IOS_HANDOFF.md).

**Today** combines the local briefing, recent conversations and review queues.
Use **Tasks** to accept or dismiss suggested commitments and **Memory** to
review facts and people. Select **Search everything** or press Command-K or
Control-K to find quoted phrases, filter by date and participant, and play
timestamped matches. **Settings → Processing Studio** displays actual job
events or replays saved results against the original audio. Translations are
requested one segment at a time and remain on the server.

## Daily use

Open **Journal** to browse local days and play a conversation. Search matches
transcripts, titles, summaries, confirmed people and filenames. Pick a transcript
line to hear the original. Split before a later line or merge with the preceding
conversation on the same day. Edits are stored as offsets in the source audio
and reattached to the nearest segment on reprocessing. They never cut audio.

Set `POCKET_TIMEZONE` to an IANA zone (default `America/Chicago`). The timeline
can join adjacent files and divide long recordings. A new date or a speech gap
of at least 90 seconds starts a new conversation. After 12 seconds of silence,
a greeting, closing, topic cue or change of confirmed people can also start one.
These rules are estimates. Use **People** to check names. Reanalysis carries
forward unambiguous speaker corrections based on turn overlap. Review uncertain
groups again before identifying them.

Titles and summaries run automatically. Expand the daily digest for a local
overview, conversation links, decisions and follow-ups. **Settings → Processing queue & history** shows
jobs, errors, timing, gateway activity and model choices. Choose Large V3 or
Turbo and use `POCKET_LOCAL_MODELS` for a comma-separated list of additional
installed local summary models. Selections apply to future work.

### Owner API

Use the signed-in browser session. Send `X-Pocket: 1` on changes. Upload keys
can only send recordings and gateway status. Do not log search queries.

- `GET /api/timeline?q=&offset=0` returns seven matching local dates per page.
  A day's digest covers the whole day even when a filter hides some entries.
- `GET /api/conversations/{id}` returns a summary and ordered parts with
  recording IDs and audio offsets. Refetch the timeline after edits.
- `POST /api/conversations/{id}/edit` accepts query parameters
  `action=split&index=N` (zero-based start of the new conversation),
  `action=merge&previous=ID` or `action=summary`.
- `GET /api/processing` returns queues, gateways and model choices.
  `POST /api/processing/models?stt=NAME&llm=NAME` sets allowed defaults.
- `POST /api/recordings/{id}/retry` regenerates the recording summary.
  Add `?transcript_only=true` to refresh speech using existing speaker turns,
  or `?full=true` for the full pipeline. Use `POST /api/recordings/{id}/diarize`
  to rerun speaker analysis separately.

## Mac gateway

On the paired Mac, install Git and Python 3.10 or newer if missing. Leave the
existing Pocket Libre pairing intact. Stop any separate watcher using the same
device. In **Account**, create an upload key if this is the first installation.
Run these commands once to install or update the login agent:

```sh
curl -fsSL https://raw.githubusercontent.com/Tinzia-Labs/OpenPocketPro/main/scripts/install_macos_gateway.sh \
  -o /tmp/install-openpocketpro-gateway.sh
bash /tmp/install-openpocketpro-gateway.sh
```

Paste the upload key at the hidden prompt or press Return to reuse the saved
key. The installer reads `~/.pocket-libre/config.toml`, retains the configured
output directory and stores its own runtime, logs and mode-0600 gateway.env
under `~/Library/Application Support/OpenPocketPro`. The agent starts on login.
Allow Bluetooth and Wi-Fi access if prompted.

The gateway detects the Pocket over Bluetooth. With supported firmware, battery
above 10% and a visible home network, it tries the Pocket Wi-Fi access point.
This temporarily interrupts the Mac's normal Wi-Fi connection. The gateway
attempts to rejoin the previous network and retries remaining files over
Bluetooth if Wi-Fi transfer fails. If the Mac stays offline, reconnect it to
the usual network. Verified downloads stay on disk and retry upload on the
next pass. The agent checks the server's SHA-256 receipt before marking a file
sent. Check **Settings → Pocket & gateways** for the last device contact, battery when reported,
transfer method, pending uploads, errors and last verified synchronization.

## Operations and limits

- Import MP3, WAV, M4A, MP4 or WebM up to 256 MiB. Playback depends on device
  codec support. Lower limits can apply at the proxy and inference servers.
- Valid YYYYMMDDhhmmss and PHYYMMDDhhmmss filenames supply device wall time.
  Other files use import time in the configured timezone. Identical bytes share the first
  import's metadata. Clock drift and time-zone changes are not corrected.
- One process and one worker per volume. SQLite records the queue and results.
  Interrupted jobs resume on startup. Failures retry after 15, 30 and 60 seconds.
  A failed summary keeps its transcript. Redo summary and Reprocess audio replace
  existing generated results. Original audio is retained.
- The model receives the whole transcript. Check its context window and verify
  decisions against the recording.
- An isolated ECAPA-TDNN service is deployed on CT143 at its private port 8002.
  Its embeddings enroll local voice samples; ECAPA does not decide where speech
  turns or speaker activity begin. Dedicated diarization uses NVIDIA NeMo's
  offline Sortformer service on private port 8003. The service processes
  overlapping 90-second windows, returns chronological speaker turns and overlap
  flags, and supports up to four simultaneous speakers. Transcript and turn
  timestamps remain attached to the original audio timeline. New transcriptions
  run it automatically; reprocessing is available from the recording view.
  The People page lets the owner assign and rename people, review or dismiss
  local voice-match suggestions, merge profiles, and split samples back to
  unidentified. Embeddings and profiles stay in the local SQLite database.
  Matches are suggestions only and require owner confirmation. No person is
  identified from the words or topic of a conversation. Use
  `python -m lab.benchmark_speakers <recording_sha256>` on the server to sweep
  legacy ECAPA thresholds; only aggregate metrics are written to the protected
  benchmark directory. Diarization quality still needs review against labeled
  speech; very short turns may not yield a usable voice sample.
  On the server run `set -a; . /etc/openpocketpro-diarization.env; set +a` followed
  by `/opt/venv/bin/python /opt/lab/benchmark_speakers.py <recording_sha256>`.
- Use encrypted storage. Back up the entire pocket-data volume with the app
  stopped, including library.sqlite3 and the audio files. Keep independent
  backups of device downloads. No automatic deletion or storage quota.
- For a local smoke test use Python 3.12 in a clean environment, then
  `python -m pip install -r lab/requirements.txt` and `python -m lab.smoke`.
  It uses disposable data and mock providers. For loopback development only,
  export both keys and set `POCKET_LOCAL_HTTP=1` when running
  `uvicorn lab.app:app --host 127.0.0.1 --port 8266 --no-access-log`.
