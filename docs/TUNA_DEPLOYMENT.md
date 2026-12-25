# Deployment

**The live server moved from Tuna to the Pike site on 2026-12-24.** Tuna is the lab. The live server uses the same
systemd installation, not Docker Compose, so the paths and procedures below still apply. CT2593 and CT2520 are Tuna's
app and proxy containers. Dated sections record work done there before the move.

| Item | Location |
| --- | --- |
| Service | `openpocketpro.service` |
| Application source | `/opt` |
| Persistent library and SQLite database | `/var/lib/openpocketpro` |
| Environment configuration | `/etc/openpocketpro.env` |
| Local health check | `curl --cacert /etc/openpocketpro-tls/ca.pem --resolve pocket-origin.internal:8266:127.0.0.1 https://pocket-origin.internal:8266/healthz` |

The live server runs release `42928f4`. The running release identifier is
recorded at `/opt/.deployed-commit` because the native installation does not
contain Git metadata.

## Update and rollback

Keep the existing native service and environment. Before replacing source,
check for active processing and uploads, then stop the service and make full
archives of `/opt` and `/var/lib/openpocketpro`. Install the requested source
and dependencies from `lab/requirements.txt`, restart the service, and verify
the local health endpoint. Retain the original data archive until the release
has passed its acceptance checks.

To roll back, stop `openpocketpro.service`, restore both full archives to their
original paths, and start the service. Keep `/etc/openpocketpro.env` and other
existing configuration in place. Do not recreate the account or device upload
keys.

## December 22 recovery revision

Release `4f15238315c25e869a882e083664bd7c4b844445` includes the CT143
inference changes in `10c2c2b`. The private service marker is
`/opt/.deployed-commit`. Check for newer changes before deploying. No
Pike production cutover was performed.

The subsequent release `25867db` also excludes uncertain evidence and
batches long local summaries. The gateway configuration in `e522650` runs
on CT2520. The application and inference servers use separate release
procedures. Only the application service restarted for the summary change.

Two existing archive pairs were restored under root-only temporary directories
on CT2593. Both passed SHA-256, SQLite integrity, 17 original file hash and size
checks, account, organizer, timeline, people, voices, processing, search and
authenticated audio range reads. The second test used the archived Python
environment. A third isolated restore passed with 18 originals after a
gateway recovery. The live snapshot used the SQLite backup API, copied the
immutable originals referenced by that snapshot, and excluded temporary
uploads and live WAL files. This captured the queue while it was running.
These checks cover application and library restore on the same OS.
They do not exercise a replacement host, restore the separate credential files
or prove disaster recovery from loss of Tuna.

To repeat against a trusted service backup, use
`bash scripts/verify_tuna_restore.sh /var/backups/openpocketpro-YYYYMMDDTHHMMSSZ`.
The test runs the archived code on an isolated copy without starting an inference
worker or an HTTP listener. A temporary owner session exists only inside the copy.
Protect archives like the live library. Preserve the two environment files and
service unit separately in the operator's secure backup system.

## Large gateway uploads

The existing CT2520 Traefik 3.7.10 rejected the newer router-specific timeout
field in a disposable test. The private HTTP/1.1 gateway previously lost
requests at 60 seconds. The [Pocket ingress files](../deploy/tuna/pocket-http1)
scope a 300-second read timeout to a secondary loopback listener. The primary
Traefik service retains TLS, certificate management, other services and the
original HTTP/2 path. No shared listener timeout was increased.

* Install `config.yml` under `/etc/openpocket-ingress` and the inner `pocket.toml`
  under its `routes` directory. Link the existing `crowdsec.yml` and
  `middlewares.toml` from `/etc/traefik/dynamic` into that directory. Do not
  copy API credentials to the repository.
* Install and enable `openpocket-ingress.service`. Confirm the process only
  listens on 127.0.0.1 port 18443. Preserve client IP with PROXY v2 and
  retain the rate limiter, secure headers and CrowdSec. Verify an unauthenticated
  API request returns 401. Keep host validation and cookie checks active.
* In `/etc/traefik/dynamic`, install `pocket-upload.toml` and install
  `pocket-https.toml` as `pocket.toml`. The anchored regex permits the
  same single DNS name. The previous exact HTTP Host matcher took precedence
  over the TCP route. The SNI router handles clients that do not offer h2.
  The regular HTTPS router still handles h2. Validate both protocols.
  Every rule in `pocket-https.toml` must use HostRegexp. Before installing it,
  `grep -n 'Host(' deploy/tuna/pocket-http1/pocket-https.toml` must print nothing.
* Test a throttled upload lasting longer than 60 seconds. Compare the
  returned SHA-256 to the source. A synthetic duplicate passed in 67 seconds.
  Monitor new uploads and the reported pending count independently.
* Roll back by restoring `/etc/traefik/pocket.toml.pre-large-upload` as
  `/etc/traefik/dynamic/pocket.toml` and moving `pocket-upload.toml` out of
  the dynamic directory. Verify the regular HTTPS route before disabling
  the secondary unit. A future proxy release with per-router read timeouts
  can simplify this deployment after validation.

## Hybrid TLS acceptance for the PWA and iPhone

CT2520 terminates TLS for both the HTTP/2 web route and the HTTP/1.1
upload router. Keep the primary Traefik build on a supported Go release
with hybrid TLS enabled (Go 1.24 added X25519MLKEM768 by default).
Leave `curvePreferences` unset in the effective TLS options. Check the
shared default as well as router overrides for classical-only lists
and check for `GODEBUG=tlsmlkem=0`. Do not replace the shared default
for other sites or switch the HostRegexp rule to Host. The latter
would interfere with the upload route. Keep certificate verification,
SNI and ALPN intact. The loopback listener does not terminate TLS.

Before rolling out the iPhone build, and after each ingress update, run
from the client network with OpenSSL 3.5 or newer. Check each address
if split DNS or an additional proxy is present.

```sh
python3 scripts/verify_pocket_tls.py
# Direct ingress check using its actual IP while retaining SNI and trust checks
python3 scripts/verify_pocket_tls.py --connect "${CT2520_IP}:443"
```

Require six passes. Each route must negotiate X25519MLKEM768 when
offered both shares in either order and still accept X25519 from a
classical TLS 1.3 client. This checks fresh TLS handshakes only. It sends
no HTTP content, identifiers, or audio. A failing result blocks acceptance.
Check DNS, the certificate chain, OpenSSL version, effective TLS options
and proxy build before changing configuration. Repeat the authenticated
sync test separately. Preserve queued files during any rollback.

iOS 26+ URLSession advertises the hybrid share automatically. The app's
ATS minimum for pocket.tinzia.com is TLS 1.3, including background uploads.
Custom hosts retain system defaults. Browsers negotiate before JavaScript
runs. Check the actual browser connection's key exchange in DevTools.
For device acceptance, confirm the selected ServerHello group on a fresh
iPhone connection to each route using ingress-side TLS metadata, without
logging payloads. Record version, route and group. TLS 1.3 alone is
insufficient evidence. Older clients may negotiate classical key exchange.

The hop from CT2520 to CT2593 has its own TLS connection, described below.
These checks do not cover HTTP/3,
recorder Bluetooth/Wi-Fi, storage, inference traffic or certificate signatures.

## December 24 release: delete and restore

CT2593 moved from `25867db` to `15f8509` with 1.4 seconds of downtime. All 39
files in `/opt/lab` match the commit. The release adds the tables
`recording_trash` and `trash_state` and the views `library_recordings` and
`library_entries`. It does not rewrite existing rows. Deleting hides a recording
until it is restored. It never erases audio or text and frees no space.

The backup is `/var/backups/openpocketpro-20261224T064632Z`. Its isolated restore
passed with 29 originals. The folder also holds `library.sqlite3.at-cutover`. On
a private copy of the library, all 29 recordings were deleted and restored in
both modes without losing a task, memory or source link. Each action took about
0.2 seconds. The copy was removed.

For an ordinary rollback restore only `/opt/lab` and `/opt/.deployed-commit`.
Deleted recordings then reappear until the release is installed again. Do not
restore the data archive unless the library is damaged. It would drop later
recordings and return the ChatGPT session to an older rotating token.

This release did not fix the damaged-original acknowledgement found by
`ios/Tests/ReceiptIntegrity.py`. The next section does.

## December 24 release: verified uploads and conflict-safe edits

A repeat upload is acknowledged only when the stored original still matches its
SHA-256. A damaged file is kept as `<id>.damaged-<random>` and replaced by the
verified upload. Task and memory edits carry the `updated` value the client read,
and a stale edit returns 409 instead of overwriting. There is no schema change.
Downtime was 1.3 seconds.

All live originals matched their identifiers before the release. On a private
copy of the library, both kinds of damage were repaired, a second edit from the
same view was refused, and every entry stayed editable. The backup is
`/var/backups/openpocketpro-20261224T180252Z`. Roll back by restoring `/opt/lab`.

## December 24 release: assistant endpoint

Adds `/mcp`, described in [API.md](API.md#assistant-access-mcp), and one empty table,
`assistant_key`. Access stays off until the owner creates a key. Both Traefik route files gained
an `openpocketAssistant` router that admits only Anthropic's two published ranges. The other
routes, upload timeout, PROXY protocol and TLS defaults are unchanged.

Before the switch, `python -m lab.assistant_smoke` passed on Tuna, and every conversation and
task was read from a private copy in at most 30 ms per lookup. Downtime was 1.2 seconds.
Outside callers received 403 on HTTP/2 and HTTP/1.1, including encoded and rewritten paths and a
forged forwarding header. Addresses in both permitted ranges reached the key check and received 401.

The backup is `/var/backups/openpocketpro-20261224T185601Z`. Earlier routes are in
`/etc/traefik/backup-pre-assistant` on CT2520. To stop access quickly, revoke the key in Account.

## December 24 release: separate ChatGPT access

Adds `/mcp/chatgpt` with its own key and moves the single key into `assistant_keys`. The Claude key
was unchanged by the upgrade. The `openpocketChatGPT` router admits only OpenAI's published ranges.
OpenAI changes that list, so CT2520 runs `chatgpt-allowlist.py` daily from a systemd timer. Install it
in `/usr/local/lib/openpocket` with its service and timer, and run the service once before adding the
routers. It keeps the previous list if the new one is malformed, too small, too broad or not public. If
the generated file is missing, the path is refused.

On HTTP/2 and HTTP/1.1, each company's addresses reached only its own path, and all others received 403.
Downtime was 1.2 seconds. The backup is `/var/backups/openpocketpro-20261224T195836Z`. Earlier routes
are in `/etc/traefik/backup-pre-chatgpt` on CT2520. Before returning to the previous release, copy the Claude
row back into `assistant_key`, or create a new Claude key afterwards.

## December 24 release: ChatGPT sign-in

The previous release gave ChatGPT a fixed key, which it cannot send. This release replaces that key with the
OAuth sign-in described in [API.md](API.md#chatgpt-sign-in) and adds the `oauth_tokens` table. The unused key was
removed. The Claude key was unchanged. The token endpoint sits under `/mcp/chatgpt`, so the existing OpenAI
allowlist covers it. The `openpocketApproval` router keeps other sites from framing the approval page and lets
ChatGPT open it as a popup.

`python -m lab.oauth_smoke` passed on Tuna before the switch. Downtime was 1.2 seconds. The backup is
`/var/backups/openpocketpro-20261224T201250Z`. Earlier routes are in `/etc/traefik/backup-pre-oauth` on CT2520.

## December 24: move to Pike

The library, account, keys and assistant connections moved with the server, and `pocket.tinzia.com` kept its name.
Afterwards the owner confirmed web sign-in, an iPhone sync, and one Claude and one ChatGPT lookup. A large
recording arrived with a matching SHA-256 and was processed. Fresh HTTP/2 and HTTP/1.1
connections passed all six hybrid TLS checks. ChatGPT's automatic hourly renewal has not been observed.

Tuna's proxy still forwards the old address to Pike. CT2593 is stopped, does not start on boot, and is kept until at
least 2027-01-07. Its library is out of date, so never start it as the live server.

### Correction: upload route

The three assistant releases above added plain `Host` rules to `pocket-https.toml`. Traefik then sent every HTTP/1.1
request to the HTTPS routers instead of the upload route, so HTTP/1.1 uploads lost the 300-second limit. The access
limits on the assistant paths still applied. The rules now use HostRegexp at both sites and in this repository.

A disposable Traefik 3.7.10 on CT2520 reproduced it. With the old rules, all four HTTP/1.1 test paths missed the upload
route. With the new ones all four reached it, while HTTP/2 paths and the assistant allowlists behaved as before.

## Replacement machine rehearsal

On 2026-12-24 the nightly Proxmox Backup Server copy of CT2593 was restored to a
new container without a network interface, so it could not reach the live service,
the inference servers or the ChatGPT session. The restore took 459 seconds. The app
was healthy 5 seconds after power-on with its environment files and certificates.
SQLite integrity, every original hash, every main page, search and audio ranges
passed. The container was then destroyed.

These backups are encrypted. Keep a copy of the encryption key away from the host,
because the backups cannot be opened without it. This rehearsal ran on the same host, so it
does not cover rebuilding Proxmox itself. To repeat it, use `pct restore` with an
unused ID, delete `net0` before the first start, and never give the copy a network
while the original is running.

## Authenticated TLS from CT2520 to CT2593

Live since 2026-12-24. Uvicorn terminates TLS on port 8266 through
[`origin-tls.conf`](../deploy/tuna/origin-tls.conf). Both Traefik processes trust
`/etc/traefik/certs/pocket-origin-ca.pem` and require the name
`pocket-origin.internal`. Never set `insecureSkipVerify`. The leaf and key are in
`/etc/openpocketpro-tls`, readable by root and the `pocket` group. The CA key was
discarded after signing.

**The leaf expires on 2028-12-22.** To renew, issue a new CA and leaf, install the
CA on CT2520 and the leaf on CT2593 together, then restart `openpocketpro`.

Before the switch, a temporary Traefik and an empty copy of the app returned 200
with the correct name and 500 with a wrong name or without the CA. An upload of
68 seconds matched its SHA-256. After the switch, the live hop negotiated TLS 1.3
with X25519MLKEM768, plain HTTP to port 8266 was refused, both public routes
returned 200, and all six public TLS checks passed. The slow upload was not
repeated on the live route, to avoid adding a test recording to the library.

To roll back, remove
`/etc/systemd/system/openpocketpro.service.d/origin-tls.conf`, run
`systemctl daemon-reload`, restart `openpocketpro`, and copy the two files in
`/etc/traefik/backup-pre-origin-tls` on CT2520 back to
`/etc/traefik/dynamic/pocket.toml` and
`/etc/openpocket-ingress/routes/pocket.toml`. Both sides must change together.

References: [Apple](https://support.apple.com/en-us/122756),
[Traefik](https://doc.traefik.io/traefik/reference/routing-configuration/http/tls/tls-options/),
[Go TLS](https://pkg.go.dev/crypto/tls#Config).
