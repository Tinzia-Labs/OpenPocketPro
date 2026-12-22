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
`21e3cd22a23201acc5b9d0613bb3655e106eda66`. The running release identifier is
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
existing configuration in place; do not recreate the account or device upload
keys.
