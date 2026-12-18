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
  decisions against the recording. No speaker attribution in the lab app yet.
- Use encrypted storage. Back up the entire pocket-data volume with the app
  stopped, including library.sqlite3 and the audio files. Keep independent
  backups of device downloads. No automatic deletion or storage quota.
- For a local smoke test use Python 3.12 in a clean environment, then
  `python -m pip install -r lab/requirements.txt` and `python -m lab.smoke`.
  It uses disposable data and mock providers. For loopback development only,
  export both keys and set `POCKET_LOCAL_HTTP=1` when running
  `uvicorn lab.app:app --host 127.0.0.1 --port 8266 --no-access-log`.
