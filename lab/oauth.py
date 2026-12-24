"""OAuth 2.1 sign-in that lets ChatGPT, and nothing else, read the library as an assistant.

ChatGPT cannot send a fixed key. The owner approves it once after signing in, then it holds
short-lived tokens. There is no client registration: only ChatGPT's own published client
addresses and return addresses are accepted. The proxy also limits PATH, which includes the
token endpoint, to OpenAI's published addresses.
"""
import base64
import hashlib
import hmac
import os
from pathlib import Path
import re
import secrets
import time
from typing import Literal
from urllib.parse import parse_qsl, urlencode

from fastapi import Depends, HTTPException, Request
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import FileResponse, JSONResponse
from pydantic import BaseModel, Field

PUBLIC = os.getenv("POCKET_PUBLIC_URL", "https://pocket.tinzia.com").rstrip("/")
PATH = "/mcp/chatgpt"
RESOURCE = PUBLIC + PATH
WELL_KNOWN = "/.well-known/oauth-protected-resource"
SCOPE = "library.read"
CHALLENGE = f'Bearer resource_metadata="{PUBLIC}{WELL_KNOWN}{PATH}", scope="{SCOPE}"'
CLIENT = re.compile(r"https://chatgpt\.com/oauth/(?:[A-Za-z0-9_-]{1,200}/)?client\.json")
REDIRECT = re.compile(r"https://chatgpt\.com/"
                      r"(?:connector_platform_oauth_redirect|connector/oauth/[A-Za-z0-9_-]{1,200})")
CODE_LIFE, ACCESS_LIFE, REFRESH_LIFE = 120, 3600, 30 * 86400
RETRY = 60  # A repeated refresh within this many seconds is a network retry, not a stolen token.


def migrate(db):
    if db.execute("SELECT 1 FROM sqlite_master WHERE name='oauth_tokens'").fetchone():
        return
    db.execute("""CREATE TABLE oauth_tokens(
        hash TEXT PRIMARY KEY NOT NULL, kind TEXT NOT NULL, client TEXT NOT NULL, redirect TEXT,
        challenge TEXT, expires REAL NOT NULL, used REAL)""")
    # Fixed ChatGPT keys from the previous release could never be used.
    db.execute("DELETE FROM assistant_keys WHERE name='chatgpt'")


def revoke(db):
    db.execute("DELETE FROM oauth_tokens")
    db.execute("DELETE FROM assistant_keys WHERE name='chatgpt'")


def valid(db, hashed):
    return bool(db.execute("SELECT 1 FROM oauth_tokens WHERE hash=? AND kind='access' AND expires>?",
                           (hashed, time.time())).fetchone())


def redeem(db, hashed, kind, client):
    """Use a code once, or a refresh token once plus prompt retries. Any other reuse ends the connection."""
    now = time.time()
    row = db.execute("SELECT * FROM oauth_tokens WHERE hash=? AND kind=? AND expires>?",
                     (hashed, kind, now)).fetchone()
    if not row:
        return None
    if row["used"] and (kind == "code" or now - row["used"] > RETRY):
        revoke(db)
        return None
    db.execute("UPDATE oauth_tokens SET used=coalesce(used,?) WHERE hash=?", (now, hashed))
    return row if row["client"] == client else None


def proven(row, form):
    verifier = form.get("code_verifier", "")
    if row["redirect"] != form.get("redirect_uri") or not re.fullmatch(r"[A-Za-z0-9._~-]{43,128}", verifier):
        return False
    made = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    return hmac.compare_digest(made, row["challenge"])


class Ask(BaseModel):
    client_id: str = Field("", max_length=400)
    redirect_uri: str = Field("", max_length=400)
    response_type: str = Field("", max_length=40)
    code_challenge: str = Field("", max_length=200)
    code_challenge_method: str = Field("", max_length=20)
    resource: str = Field("", max_length=400)
    state: str = Field("", max_length=4000)
    decision: Literal["allow", "deny"] | None = None


def register(app, database, owner, digest):
    def issue(db, kind, life, client, redirect=None, challenge=None):
        token = secrets.token_urlsafe(32)
        db.execute("INSERT INTO oauth_tokens VALUES(?,?,?,?,?,?,NULL)",
                   (digest(token), kind, client, redirect, challenge, time.time() + life))
        return token

    def exchange(form):
        def refuse(error):
            return JSONResponse({"error": error}, 400)

        kind, field = {"authorization_code": ("code", "code"),
                       "refresh_token": ("refresh", "refresh_token")}.get(form.get("grant_type"), (None, None))
        if not kind:
            return refuse("unsupported_grant_type")
        if not form.get("client_id") or not form.get(field):
            return refuse("invalid_request")
        if form.get("resource", RESOURCE) != RESOURCE:
            return refuse("invalid_target")
        # Return rather than raise below, so using up or revoking a token is saved.
        with database() as db:
            db.execute("BEGIN IMMEDIATE")
            row = redeem(db, digest(form[field]), kind, form["client_id"])
            if not row or (kind == "code" and not proven(row, form)):
                return refuse("invalid_grant")
            now = time.time()
            db.execute("DELETE FROM oauth_tokens WHERE expires<?", (now,))
            if kind == "code":
                # A new approval replaces the earlier connection.
                db.execute("DELETE FROM oauth_tokens WHERE kind!='code'")
                db.execute("""INSERT OR REPLACE INTO assistant_keys(name,token_hash,prefix,created)
                              VALUES('chatgpt','','',?)""", (now,))
            return JSONResponse({"access_token": issue(db, "access", ACCESS_LIFE, row["client"]),
                                 "token_type": "Bearer", "expires_in": ACCESS_LIFE, "scope": SCOPE,
                                 "refresh_token": issue(db, "refresh", REFRESH_LIFE, row["client"])})

    @app.get(WELL_KNOWN)
    @app.get(WELL_KNOWN + PATH)
    def resource():
        return {"resource": RESOURCE, "authorization_servers": [PUBLIC], "scopes_supported": [SCOPE],
                "bearer_methods_supported": ["header"], "resource_name": "OpenPocketPro"}

    @app.get("/.well-known/oauth-authorization-server")
    def server():
        return {"issuer": PUBLIC, "authorization_endpoint": PUBLIC + "/oauth/authorize",
                "token_endpoint": RESOURCE + "/token", "response_types_supported": ["code"],
                "grant_types_supported": ["authorization_code", "refresh_token"],
                "code_challenge_methods_supported": ["S256"], "scopes_supported": [SCOPE, "offline_access"],
                "token_endpoint_auth_methods_supported": ["none"],
                "client_id_metadata_document_supported": True,
                "authorization_response_iss_parameter_supported": True}

    @app.get("/oauth/authorize")
    def page():
        # The sign-in cookie is not sent on arrival from another site. The page asks for it itself.
        return FileResponse(Path(__file__).parent / "static" / "authorize.html")

    @app.post("/api/oauth/authorize", dependencies=[Depends(owner)])
    def authorize(ask: Ask):
        # Never send anyone to an address that is not ChatGPT's own.
        if not CLIENT.fullmatch(ask.client_id) or not REDIRECT.fullmatch(ask.redirect_uri):
            raise HTTPException(400, "Only ChatGPT can connect this way. Nothing was shared.")
        if (ask.response_type != "code" or ask.code_challenge_method != "S256" or
                not re.fullmatch(r"[A-Za-z0-9_-]{43}", ask.code_challenge) or ask.resource not in ("", RESOURCE)):
            raise HTTPException(400, "This request is incomplete. Start again from ChatGPT.")
        if not ask.decision:
            return {"ok": True}
        answer = {"state": ask.state} if ask.state else {}
        if ask.decision == "deny":
            answer["error"] = "access_denied"
        else:
            with database() as db:
                answer["code"] = issue(db, "code", CODE_LIFE, ask.client_id, ask.redirect_uri, ask.code_challenge)
        return {"redirect": ask.redirect_uri + "?" + urlencode({**answer, "iss": PUBLIC})}

    @app.post(PATH + "/token")
    async def token(request: Request):
        body = b""
        async for chunk in request.stream():
            body += chunk
            if len(body) > 16384:
                return JSONResponse({"error": "invalid_request"}, 413)
        try:
            pairs = parse_qsl(body.decode("ascii"), keep_blank_values=True, max_num_fields=30)
        except ValueError:
            pairs = []
        form = dict(pairs)
        if (len(form) != len(pairs) or not request.headers.get("content-type", "").lower()
                .startswith("application/x-www-form-urlencoded")):
            return JSONResponse({"error": "invalid_request"}, 400)
        return await run_in_threadpool(exchange, form)
