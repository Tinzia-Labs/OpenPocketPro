"""Owner-only OAuth helper for the computer running the system browser."""
import argparse
import asyncio
from getpass import getpass
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import secrets
import time
from urllib.parse import parse_qs, urlsplit

import httpx

from . import siwc


def callback(client, host):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass  # The callback URL contains a single-use authorization code.

        def do_GET(self):
            parsed = urlsplit(self.path)
            if self.headers.get("Host") != address:
                self.send_error(400)
                return
            if self.path == "/":
                self.send_response(302)
                self.send_header("Cache-Control", "no-store")
                self.send_header("Referrer-Policy", "no-referrer")
                self.send_header("Location", url)
                self.end_headers()
                return
            params = parse_qs(parsed.query)
            if (parsed.path != "/auth/callback" or params.get("state") != [attempt["state"]]
                    or any(len(v) != 1 for v in params.values())):
                self.send_error(400)
                return
            self.server.result = {k: v[0] for k, v in params.items()}
            self.send_response(200)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; frame-ancestors 'none'")
            self.end_headers()
            self.wfile.write(b"<title>OpenPocketPro</title><script>history.replaceState(null,'','/done')</script>"
                             b"<h1>OpenPocketPro</h1>Return to the connection helper to check sign-in.")

    with HTTPServer(("127.0.0.1", 0), Handler) as listener:
        address = "127.0.0.1:" + str(listener.server_port)
        url, attempt = siwc.authorize(host, "http://" + address + "/auth/callback", client)
        print("Continue with ChatGPT in your browser at http://" + address + "/", flush=True)
        listener.timeout = 1
        listener.result = None
        deadline = time.monotonic() + 900
        while not listener.result and time.monotonic() < deadline:
            listener.handle_request()
        if not listener.result:
            raise siwc.PlanError("Timed out. Restart the connection helper.")
        return attempt, listener.result


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", help="Your own OpenPocketPro HTTPS origin")
    parser.add_argument("--folder", type=Path, default=Path.home()/".config"/"OpenPocketPro")
    parser.add_argument("--transfer", action="store_true", help="Transfer the saved session without another sign-in")
    parser.add_argument("--disconnect", action="store_true", help="Sign out a local helper session")
    args = parser.parse_args()
    folder = args.folder.expanduser()
    path = folder / "session.json"
    registration = folder / "registration.json"
    prior = siwc.read(registration)
    if args.server:
        dest = urlsplit(args.server)
        if dest.scheme != "https" or not dest.hostname or dest.username or dest.password or dest.query or dest.fragment or dest.path not in ("", "/"):
            parser.error("Use only your own HTTPS server origin.")
    async with httpx.AsyncClient(timeout=30, follow_redirects=False) as http:
        if args.disconnect:
            try:
                ok = await siwc.revoke(http, siwc.read(path))
            finally:
                path.unlink(missing_ok=True)
            print("Disconnected." if ok else "Check revocation in ChatGPT settings.")
            return
        pairing = None
        if args.server:
            target = args.server.rstrip("/") + "/api/providers/link"
            print("Transfer this OpenPocketPro session only to your trusted server", args.server)
            pairing = {"X-Pocket-Link": getpass("One-time code from AI Providers: ").strip()}
            info = await siwc.document(http, "GET", target, headers=pairing)
            if info.get("client_id"):
                if prior and prior["client_id"] != info["client_id"]:
                    raise siwc.PlanError("Registration mismatch. Check the selected account.")
                prior = {"client_id": info["client_id"], "subject": info["subject"]}
        if args.transfer:
            if not args.server or not path.exists():
                parser.error("--transfer requires --server and a local session")
            account = siwc.read(path)
        else:
            host = siwc.host_id(folder)
            if pairing and prior:
                host = info["host"]
            attempt, params = callback(prior.get("client_id", siwc.DYNAMIC), host)
            account = await siwc.exchange(http, attempt, params, prior)
            siwc.save(registration, {k: account[k] for k in ("subject", "client_id")})
            siwc.save(path, account)
        if pairing:
            await siwc.document(http, "POST", target, headers=pairing, json=account)
            path.unlink()
            print("Connected. The server now owns refresh. Check AI Providers before using the plan.")
        else:
            models = await siwc.catalog(http, path)
            print("OpenPocketPro registered locally. Visible model count:", len(models))


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except siwc.PlanError as err:
        raise SystemExit(str(err)) from None
    except (httpx.HTTPError, OSError, KeyError, ValueError, TypeError):
        raise SystemExit("Connection incomplete. Verify network and registration, then retry.") from None
