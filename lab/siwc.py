"""OpenPocketPro's own public OAuth client. No API keys or ambient credentials."""
import base64
import hashlib
import json
import os
from pathlib import Path
import secrets
import tempfile
import time
from urllib.parse import urlencode, urlsplit
from uuid import uuid4

import httpx
import jwt

ISSUER = "https://auth.openai.com"
RESOURCE = "https://api.openai.com/v1"
TOKEN = ISSUER + "/api/accounts/oauth/token"
DYNAMIC = "dynamic_agent_client"
DIRECT = "chatgpt.tokens.use.direct"
SCOPES = "openid profile email offline_access resource.invoke " + DIRECT


class PlanError(Exception):
    """Safe for display. Never pass through remote error text or credentials."""


class Limited(PlanError):
    pass


def save(path, value):
    path = Path(path)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as f:
        try:
            os.fchmod(f.fileno(), 0o600)
            json.dump(value, f)
            f.flush()
            os.fsync(f.fileno())
            os.replace(f.name, path)
        finally:
            Path(f.name).unlink(missing_ok=True)


def read(path):
    return json.loads(path.read_text()) if path.exists() else {}


def host_id(folder):
    path = folder / "host.json"
    if not path.exists():
        save(path, {"id": "urn:uuid:" + str(uuid4())})
    return read(path)["id"]


def authorize(host, redirect, client=DYNAMIC):
    uri = urlsplit(redirect)
    if not uri.port or redirect != f"http://127.0.0.1:{uri.port}/auth/callback":
        raise PlanError("Invalid loopback callback.")
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    query = dict(client_id=client, ext_agent_host_id=host, response_type="code",
                 redirect_uri=redirect, scope=SCOPES, resource=RESOURCE,
                 state=secrets.token_urlsafe(32), nonce=secrets.token_urlsafe(32),
                 code_challenge_method="S256", code_challenge=challenge)
    if client == DYNAMIC:
        query["agent_name_hint"] = "OpenPocketPro"
    return ISSUER + "/api/accounts/authorize?" + urlencode(query), dict(query, verifier=verifier)


def check_error(data, status):
    err = data.get("error") or {}
    code = err.get("code") if isinstance(err, dict) else err
    if code == "subscription_sharing_usage_limit_exceeded" or status == 429:
        raise Limited("Usage limit reached. Review Manage usage, then run the synthetic check again.")
    if status in (401, 403) or code in ("invalid_grant", "invalid_client"):
        raise PlanError("ChatGPT access expired or was declined. Reconnect in AI Providers.")
    if status != 200 or err:
        raise PlanError("ChatGPT request declined or unavailable. No alternative provider was used.")


async def document(http, method, url, **kwargs):
    r = await http.request(method, url, **kwargs)
    try:
        data = r.json()
    except ValueError:
        data = {}
    if not isinstance(data, dict):
        raise PlanError("Unexpected provider response.")
    check_error(data, r.status_code)
    return data


async def discovery(http, field):
    config = await document(http, "GET", ISSUER + "/.well-known/openid-configuration")
    url = config.get(field, "")
    if config.get("issuer") != ISSUER or not url.startswith(ISSUER + "/"):
        raise PlanError("OpenAI discovery failed.")
    return url


async def identity(http, token, client, nonce):
    try:
        header = jwt.get_unverified_header(token)
        keys = await document(http, "GET", await discovery(http, "jwks_uri"))
        key = next(k for k in keys["keys"] if k["kid"] == header["kid"] and k["kty"] == "RSA")
        claims = jwt.decode(token, jwt.PyJWK.from_dict(key, algorithm="RS256").key,
                             algorithms=["RS256"], audience=client, issuer=ISSUER,
                             options={"require": ["exp", "iss", "aud", "sub", "nonce"]})
        if (not nonce or not secrets.compare_digest(claims["nonce"], nonce)
                or not claims["sub"] or claims.get("azp", client) != client
                or (isinstance(claims["aud"], list) and len(claims["aud"]) > 1 and "azp" not in claims)):
            raise ValueError
        return claims
    except (StopIteration, jwt.PyJWTError, ValueError, KeyError, TypeError) as exc:
        raise PlanError("Could not verify the ChatGPT account.") from exc


def credentials(tokens, old):
    scopes = tokens["scope"].split() if "scope" in tokens else old.get("scopes", [])
    if DIRECT not in scopes or "resource.invoke" not in scopes:
        raise PlanError("ChatGPT plan usage was not granted.")
    result = dict(old, scopes=scopes, saved_at=time.time())
    for k in ("refresh_token", "id_token", "access_token", "expires_in", "token_type"):
        if k in tokens:
            result[k] = tokens[k]
    if (not tokens.get("access_token") or not result.get("refresh_token")
            or result.get("token_type", "").lower() != "bearer"
            or not isinstance(tokens.get("expires_in"), int) or tokens["expires_in"] <= 0):
        raise PlanError("Incomplete ChatGPT credentials.")
    return result


async def exchange(http, attempt, params, prior=None, pending=None):
    if not secrets.compare_digest(params.get("state", ""), attempt["state"]):
        raise PlanError("Sign-in state did not match.")
    if params.get("error") or not params.get("code"):
        raise PlanError("ChatGPT sign-in canceled.")
    expected = attempt["client_id"]
    client = params.get("client_id", expected)
    if not client or client == DYNAMIC or (expected != DYNAMIC and client != expected):
        raise PlanError("Invalid OpenPocketPro registration.")
    # Save only the public client ID before the exchange. A failed network request
    # must not cause another dynamic registration or persist a callback code.
    if pending is not None and expected == DYNAMIC:
        save(pending, {"client_id": client})
    response = await document(http, "POST", TOKEN, data=dict(grant_type="authorization_code",
        client_id=client, code=params["code"], code_verifier=attempt["verifier"],
        redirect_uri=attempt["redirect_uri"], resource=RESOURCE))
    verified = await identity(http, response["id_token"], client, attempt["nonce"])
    if prior and (prior["subject"] != verified["sub"] or prior["client_id"] != client):
        raise PlanError("The selected ChatGPT account changed.")
    return credentials(response, dict(subject=verified["sub"], email=verified.get("email"),
        client_id=client, issuer=ISSUER, nonce=attempt["nonce"], ext_agent_host_id=attempt["ext_agent_host_id"]))


async def access(http, path):
    # Caller serializes refresh and disconnect for this single-owner session.
    account = read(path)
    if not account or DIRECT not in account["scopes"]:
        raise PlanError("Connect ChatGPT in AI Providers.")
    if account["saved_at"] + account["expires_in"] <= time.time() + 90:
        tokens = await document(http, "POST", TOKEN, data=dict(grant_type="refresh_token",
            client_id=account["client_id"], refresh_token=account["refresh_token"], resource=RESOURCE))
        account = credentials(tokens, account)
        save(path, account)
    return {"Authorization": "Bearer " + account["access_token"]}


async def revoke(http, account):
    if not account:
        return True
    endpoint = await discovery(http, "revocation_endpoint")
    response = await http.post(endpoint, data=dict(client_id=account["client_id"],
        token=account["refresh_token"], token_type_hint="refresh_token"))
    return response.status_code == 200 and not response.content.strip()


async def catalog(http, path):
    data = await document(http, "GET", RESOURCE + "/models", headers=await access(http, path))
    return [dict(slug=m["slug"], name=m["display_name"]) for m in data.get("models", [])
            if m.get("visibility") == "list" and m.get("slug") and m.get("display_name")]


async def infer(http, path, model, instructions, text):
    payload = dict(model=model, instructions=instructions, input=[dict(role="user", content=text)],
                   stream=True, store=False)
    async with http.stream("POST", RESOURCE + "/responses", headers=await access(http, path),
                           json=payload) as stream:
        if stream.status_code != 200:
            await stream.aread()
            try:
                info = stream.json()
            except ValueError:
                info = {}
            check_error(info, stream.status_code)
        chunks = []
        async for line in stream.aiter_lines():
            if not line.startswith("data:"):
                continue
            value = line[5:].strip()
            if value == "[DONE]":
                break
            event = json.loads(value)
            kind = event.get("type")
            if kind == "response.output_text.delta":
                chunks.append(event["delta"])
            elif kind == "response.completed":
                response = event["response"]
                check_error(response, 200)
                if response.get("status") != "completed":
                    break
                output = "".join(chunks) or "".join(
                    part["text"] for item in response.get("output", []) if item.get("type") == "message"
                    for part in item.get("content", []) if part.get("type") == "output_text")
                if output.strip():
                    return output.strip()
                break
            elif kind in ("error", "response.failed", "response.incomplete", "response.refusal.delta"):
                detail = event.get("response", event)
                check_error(detail if "error" in detail else {"error": detail}, 400)
    raise PlanError("The ChatGPT response was incomplete. Nothing was replaced.")
