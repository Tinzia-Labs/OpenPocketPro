# OpenPocketPro · experimental beta

A single-owner phone library for Pocket recordings. The Mac handles Bluetooth,
Tuna stores audio and queues work, and private OpenAI-compatible endpoints on a
GPU host handle transcription and summaries. The phone can also import files.

This is a source fork of [Pocket Libre by Shah Baig](https://github.com/shahcolate/pocket-libre/tree/2d2094e6f50d11d3be8ec59ca802e38f4fefe9aa)
at `2d2094e6f50d11d3be8ec59ca802e38f4fefe9aa`, imported without GitHub automation.
See the [MIT license](LICENSE), [original manual](UPSTREAM.md) and [protocol](PROTOCOL.md).
The upstream `pocket-libre web` app is unauthenticated. Keep it on localhost.
The lab app below runs separately.

## Tuna server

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

After setup, open the origin in Safari and use Share → Add to Home Screen.
Sessions use persistent secure cookies. The PWA requires connectivity.
iPhone Bluetooth needs a future native bridge.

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

## Mac gateway

Install this checkout in a dedicated Python environment on the Mac. Run
`pocket-libre setup` only if the device is not already configured. The
[original setup notes](UPSTREAM.md#setup) describe pairing and device keys.

```sh
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -e .
export POCKET_SERVER=https://your-private-pocket-origin.example
# Create an upload key in Account settings and supply it at the prompt.
read -rs 'POCKET_UPLOAD_KEY?Upload key: '
export POCKET_UPLOAD_KEY
pocket-libre watch --upload --output-dir "$HOME/OpenPocketPro"
```

Leave watch running. Every 30 seconds the gateway checks **all verified MP3s**
in that folder, including existing ones, against Pocket Libre's .downloads.json.
It verifies the server's SHA-256 receipt before saving a local checkpoint.
Failed transfers retry even if the device leaves. The Mac retains its copy.
The upload key cannot read the library. The BLE key stays on the Mac.
Omit --process to leave inference to the lab.

To install the automatic macOS LaunchAgent, first create a dedicated upload key
in Account settings, then run this from the Mac Terminal where the existing
`pocket-libre` command and pairing are available:

```sh
curl -fsSL https://raw.githubusercontent.com/Tinzia-Labs/OpenPocketPro/main/scripts/install_macos_gateway.sh \
  -o /tmp/install-openpocketpro-gateway.sh
bash /tmp/install-openpocketpro-gateway.sh
```

Paste the upload key at the hidden prompt. The installer reuses
`~/.pocket-libre/config.toml`, leaves the device session key and output directory
untouched, keeps the upload key in a file with mode 0600 under
`~/Library/Application Support/OpenPocketPro`, and starts at login. Gateway
heartbeat, last successful upload and error counts appear in Account settings.
The current macOS watcher uses BLE; Pocket Libre's macOS Wi-Fi transfer still
requires manually joining the Pocket access point, so automatic Wi-Fi-first
transfer remains unimplemented.

## Operations and limits

- Import MP3, WAV, M4A, MP4 or WebM up to 256 MiB. Playback depends on device
  codec support. Lower limits can apply at the proxy and inference servers.
- A valid YYYYMMDDhhmmss filename supplies device wall time without a timezone.
  Other files use import time (UTC for sorting). Identical bytes share the first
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
  `python -m lab.benchmark_speakers <recording_sha256>` on Tuna to sweep
  legacy ECAPA thresholds; only aggregate metrics are written to the protected
  benchmark directory. Diarization quality still needs review against labeled
  speech; very short turns may not yield a usable voice sample.
  On Tuna run `set -a; . /etc/openpocketpro-diarization.env; set +a` followed
  by `/opt/venv/bin/python /opt/lab/benchmark_speakers.py <recording_sha256>`.
- Use encrypted storage. Back up the entire pocket-data volume with the app
  stopped, including library.sqlite3 and the audio files. Keep independent
  backups of device downloads. No automatic deletion or storage quota.
- For a local smoke test use Python 3.12 in a clean environment, then
  `python -m pip install -r lab/requirements.txt` and `python -m lab.smoke`.
  It uses disposable data and mock providers. For loopback development only,
  export both keys and set `POCKET_LOCAL_HTTP=1` when running
  `uvicorn lab.app:app --host 127.0.0.1 --port 8266 --no-access-log`.
