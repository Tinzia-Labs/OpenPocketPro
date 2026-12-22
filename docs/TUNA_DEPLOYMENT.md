# Tuna deployment

The OpenPocketPro beta on Tuna uses the native systemd installation. It is not
managed by Docker Compose.

| Item | Location |
| --- | --- |
| Service | `openpocketpro.service` |
| Application source | `/opt` |
| Persistent library and SQLite database | `/var/lib/openpocketpro` |
| Environment configuration | `/etc/openpocketpro.env` |
| Local health check | `http://127.0.0.1:8266/healthz` |

The deployment verified on 2026-12-22 runs release
`25867db1ea5bd4510594fbce0ce32df6494e0f10`. The running release identifier is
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
* Test a throttled upload lasting longer than 60 seconds. Compare the
  returned SHA-256 to the source. A synthetic duplicate passed in 67 seconds.
  Monitor new uploads and the reported pending count independently.
* Roll back by restoring `/etc/traefik/pocket.toml.pre-large-upload` as
  `/etc/traefik/dynamic/pocket.toml` and moving `pocket-upload.toml` out of
  the dynamic directory. Verify the regular HTTPS route before disabling
  the secondary unit. A future proxy release with per-router read timeouts
  can simplify this deployment after validation.
