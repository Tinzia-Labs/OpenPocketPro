# Deployment

This covers a native systemd installation behind Traefik. For Compose, start with the [README](../README.md#install-the-server).
Replace `recordings.example.com` and `app-host.example` with your own names.

## Layout

| Item | Location |
| --- | --- |
| Service | `openpocketpro.service`, run as its own unprivileged user |
| Application source | `/opt`, with Python in `/opt/venv` |
| Library, originals and ChatGPT sign-in | `/var/lib/openpocketpro` (`POCKET_DATA`) |
| Settings and keys | `/etc/openpocketpro.env`, readable by root only |

```ini
[Service]
User=pocket
Group=pocket
EnvironmentFile=/etc/openpocketpro.env
WorkingDirectory=/opt
ExecStart=/opt/venv/bin/uvicorn lab.app:app --host 127.0.0.1 --port 8266 --workers 1 --no-access-log
Restart=always
```

Use one worker. Never run two copies of the same library with a network at the same time: they share one ChatGPT sign-in, and
one can sign the other out.

## Update and roll back

1. Check that nothing is uploading or processing, then stop the service.
2. Back up `/opt` and `/var/lib/openpocketpro`.
3. Install the new source, and its dependencies from `lab/requirements.txt`. Start the service and check `/healthz`.

For an ordinary rollback restore only the source. Restore the data only if the library is damaged, because that drops newer
recordings and returns the ChatGPT sign-in to an older token. Do not recreate the account or the device upload keys.

## Backups

Back up the whole data folder and, separately, the settings file. Encrypt both, and keep the encryption key away from the server.
Test a restore on a machine with no network. `scripts/verify_restore.sh` checks an archive made of `opt.tar.gz`,
`openpocketpro-data.tar.gz` and `SHA256SUMS` in `/var/backups/openpocketpro-*`. It works on an isolated copy.

## Reverse proxy

The files in [deploy/traefik](../deploy/traefik) are an example for Traefik 3.7. They expect an entry point named `websecure`, a certificate
resolver named `cf`, and the middlewares `crowdsec`, `middlewares-rate-limit`, `middlewares-secure-headers` and `chain-no-auth`.
Change these to match yours.

Traefik stops reading a request after 60 seconds by default, which breaks slow uploads. The example sends HTTP/1.1 to a second Traefik on
`127.0.0.1:18443` that allows 300 seconds. Other sites keep their limits, and HTTP/2 stays on the main Traefik.

| File | Install as |
| --- | --- |
| `pocket-https.toml` | `/etc/traefik/dynamic/pocket.toml` |
| `pocket-upload.toml` | `/etc/traefik/dynamic/pocket-upload.toml` |
| `config.yml` | `/etc/openpocket-ingress/config.yml` |
| `pocket.toml` | `/etc/openpocket-ingress/routes/pocket.toml`, beside links to or copies of your middleware files |
| `openpocket-ingress.service` | `/etc/systemd/system/` |
| `chatgpt-allowlist.py` and its service and timer | `/usr/local/lib/openpocket/` and `/etc/systemd/system/`. Run the service once before adding the routes |

* Every rule in `pocket-https.toml` must use `HostRegexp`. One plain `Host` rule takes HTTP/1.1 away from the upload route.
  `grep -n 'Host(' deploy/traefik/pocket-https.toml` must print nothing.
* Keep the router priorities, and keep `pocket-approval-headers` first in its list.
* The assistant rules depend on real visitor addresses. If your access log shows one internal address for everyone, fix that first.
* Test with an empty copy of the app: send a made-up audio file over HTTP/1.1, slowly enough to take over 60 seconds, and check that the
  returned `id` equals its SHA-256.

## TLS

The iPhone app requires TLS 1.3 for its default server. Leave `curvePreferences` unset, so current Traefik builds offer the hybrid key exchange X25519MLKEM768.
Check with OpenSSL 3.5 or newer and require six passes:

```sh
python3 scripts/verify_pocket_tls.py --host recordings.example.com
```

Between Traefik and the app, the example uses a private certificate for the name `pocket-origin.internal`. Create your own CA and certificate, install
[origin-tls.conf](../deploy/traefik/origin-tls.conf) on the app host and the CA at `/etc/traefik/certs/pocket-origin-ca.pem` on the
proxy. If the proxy is on another machine, let only that machine reach port 8266. Never set `insecureSkipVerify`.
