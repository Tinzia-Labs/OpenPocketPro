"""Owner-only OAuth helper for the computer running the system browser."""
import argparse
import asyncio
from getpass import getpass
from html import escape
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import sys
import time
import webbrowser
from urllib.parse import parse_qs, urlsplit

import httpx

from . import siwc


def make_http_client():
    try:
        return httpx.AsyncClient(timeout=30, follow_redirects=False)
    except ImportError as exc:
        if "SOCKS proxy" in str(exc):
            raise siwc.PlanError(
                "This Mac uses a SOCKS proxy. Install httpx[socks]==0.28.1 in .venv-chatgpt."
            ) from exc
        raise


def callback(client, host, finish, open_browser=False):
    class Handler(BaseHTTPRequestHandler):
        timeout = 5  # A speculative browser connection must not block the callback.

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
            self.server.finished = True
            try:
                message = finish(attempt, {k: v[0] for k, v in params.items()})
                title = "Sign-in verified"
                status = 200
            except Exception as exc:
                self.server.failure = exc
                title = "Connection incomplete"
                status = 502
                message = (str(exc) if isinstance(exc, siwc.PlanError) else
                           "Could not complete the secure exchange. Check network access and restart the helper.")
            self.send_response(status)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; frame-ancestors 'none'")
            self.end_headers()
            page = ("<meta charset=utf-8><title>OpenPocketPro</title>"
                    "<script>history.replaceState(null,'','/done')</script>"
                    f"<h1>OpenPocketPro</h1><h2>{title}</h2><p>{escape(message)}</p>")
            self.wfile.write(page.encode())

    with HTTPServer(("127.0.0.1", 0), Handler) as listener:
        address = "127.0.0.1:" + str(listener.server_port)
        url, attempt = siwc.authorize(host, "http://" + address + "/auth/callback", client)
        print("Continue with ChatGPT in your browser at http://" + address + "/", flush=True)
        listener.timeout = 1
        listener.finished = False
        listener.failure = None
        if open_browser:
            webbrowser.open("http://" + address + "/")
        deadline = time.monotonic() + 900
        while not listener.finished and time.monotonic() < deadline:
            listener.handle_request()
        if not listener.finished:
            raise siwc.PlanError("Timed out. Restart the connection helper.")
        if listener.failure:
            raise listener.failure


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--open", action=argparse.BooleanOptionalAction, default=sys.stdin.isatty(),
                        help="Open the fresh link in the default browser (automatic in a terminal)")
    parser.add_argument("--server", help="Your own OpenPocketPro HTTPS origin")
    parser.add_argument("--folder", type=Path, default=Path.home()/".config"/"OpenPocketPro")
    parser.add_argument("--transfer", action="store_true", help="Transfer the saved session without another sign-in")
    parser.add_argument("--disconnect", action="store_true", help="Sign out a local helper session")
    args = parser.parse_args()
    folder = args.folder.expanduser()
    path = folder / "session.json"
    registration = folder / "registration.json"
    pending = folder / "pending-client.json"
    prior = siwc.read(registration)
    if args.server:
        dest = urlsplit(args.server)
        if dest.scheme != "https" or not dest.hostname or dest.username or dest.password or dest.query or dest.fragment or dest.path not in ("", "/"):
            parser.error("Use only your own HTTPS server origin.")
    async with make_http_client() as http:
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
            # Check connectivity before asking the owner for another approval.
            await siwc.discovery(http, "jwks_uri")

        async def complete(account):
            if pairing:
                try:
                    await siwc.document(http, "POST", target, headers=pairing, json=account)
                except (httpx.HTTPError, siwc.PlanError) as exc:
                    raise siwc.PlanError("Your Mac saved the session. Server transfer is unconfirmed. "
                                         "Check AI Providers before retrying with --transfer.") from exc
                path.unlink()
                message = "Connected to your server. Refresh the model list in AI Providers."
            else:
                try:
                    models = await siwc.catalog(http, path)
                except (httpx.HTTPError, siwc.PlanError) as exc:
                    raise siwc.PlanError("Your Mac saved the verified session, but the model list is "
                                         "unavailable. Check access and usage before running a test.") from exc
                message = f"Connected on this Mac only. Visible models: {len(models)}. No transcript was sent."
            print(message, flush=True)
            return message

        if args.transfer:
            await complete(account)
            return

        async def verify(attempt, params):
            account = await siwc.exchange(http, attempt, params, prior, pending)
            siwc.save(registration, {k: account[k] for k in ("subject", "client_id")})
            siwc.save(path, account)
            pending.unlink(missing_ok=True)
            return await complete(account)

        loop = asyncio.get_running_loop()

        def finish(attempt, params):
            return asyncio.run_coroutine_threadsafe(verify(attempt, params), loop).result()

        client = (prior or siwc.read(pending)).get("client_id", siwc.DYNAMIC)
        await asyncio.to_thread(callback, client, host, finish, args.open)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except siwc.PlanError as err:
        raise SystemExit(str(err)) from None
    except (httpx.HTTPError, OSError, KeyError, ValueError, TypeError):
        raise SystemExit("Connection incomplete. Verify network and registration, then retry.") from None
