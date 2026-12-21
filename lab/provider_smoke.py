"""Disposable provider contract tests. No live data, real credentials or external requests."""
import asyncio
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import secrets
import tempfile
import time
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

from cryptography.hazmat.primitives.asymmetric import rsa
from fastapi.testclient import TestClient
import httpx
import jwt

from . import calibration, connect_chatgpt, siwc


def check_browser(root):
    """Exercise both sides of the actual loopback listener with a fake issuer."""
    folder = root / "helper"

    def browser(url):
        with httpx.Client(trust_env=False, timeout=5) as client:
            redirect = client.get(url)
            query = parse_qs(urlsplit(redirect.headers["location"]).query)
            uri = query["redirect_uri"][0]
            assert client.get(uri, params={"state": "wrong"}).status_code == 400
            result = client.get(uri, params={"state": query["state"][0],
                                "client_id": "issued", "code": "one-use-fixture"})
            assert "one-use-fixture" not in result.text and "private-error" not in result.text
            assert result.headers["cache-control"] == "no-store"
            return query["client_id"][0], result

    with ThreadPoolExecutor(max_workers=1) as pool:
        calls = []

        def launch(url):
            calls.append(pool.submit(browser, url))

        with (patch("sys.argv", ["helper", "--open", "--folder", str(folder)]),
              patch("webbrowser.open", side_effect=launch),
              patch("builtins.print"),
              patch.object(siwc, "discovery", return_value="https://example.invalid/keys"),
              patch.object(siwc, "document", side_effect=httpx.ConnectError("private-error"))):
            try:
                asyncio.run(connect_chatgpt.main())
            except httpx.ConnectError:
                pass
            else:
                raise AssertionError("A blocked exchange must fail")
            client, result = calls.pop().result()
            assert client == siwc.DYNAMIC and result.status_code == 502
            assert "Connection incomplete" in result.text and "Sign-in verified" not in result.text
            assert not (folder / "session.json").exists()
            with (patch.object(siwc, "exchange", return_value={"client_id": "issued", "subject": "test"}),
                  patch.object(siwc, "catalog", return_value=[])):
                asyncio.run(connect_chatgpt.main())
            client, result = calls.pop().result()
            assert client == "issued" and result.status_code == 200
            assert "Sign-in verified" in result.text and "Mac only" in result.text
            assert not (folder / "pending-client.json").exists()
            assert siwc.read(folder / "registration.json")["client_id"] == "issued"


def check(root):
    from .app import app
    check_browser(root)
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    jwk = json.loads(jwt.algorithms.RSAAlgorithm.to_jwk(key.public_key()))
    host = siwc.host_id(root / "browser")
    assert host == siwc.host_id(root / "browser")
    url, attempt = siwc.authorize(host, "http://127.0.0.1:12345/auth/callback")
    assert "agent_name_hint=OpenPocketPro" in url and "dynamic_agent_client" in url
    assert "agent_name_hint" not in siwc.authorize(host, attempt["redirect_uri"], "issued")[0]
    assert attempt["verifier"] not in url
    fixture = {"sub": "person", "aud": "issued", "exp": int(time.time())+600,
               "iss": siwc.ISSUER, "nonce": attempt["nonce"]}
    tokens = dict(access_token="access-test", token_type="Bearer", refresh_token="refresh-test",
                  scope=siwc.SCOPES, expires_in=600,
                  id_token=jwt.encode(fixture, key, algorithm="RS256", headers={"kid": "fixture"}))
    inputs = []
    mode = ["ok"]

    def mock(req):
        path = req.url.path
        if path == "/.well-known/openid-configuration":
            return httpx.Response(200, json=dict(issuer=siwc.ISSUER, jwks_uri=siwc.ISSUER + "/keys",
                                                 revocation_endpoint=siwc.ISSUER + "/revoke"))
        if path == "/keys":
            return httpx.Response(200, json={"keys": [dict(jwk, kid="fixture")]})
        if path == "/api/accounts/oauth/token":
            args = parse_qs(req.content.decode())
            assert args["client_id"] == ["issued"] and args["resource"] == [siwc.RESOURCE]
            if "refresh_token" in args:
                assert "scope" not in args
                return httpx.Response(200, json=dict(access_token="rotated", refresh_token="rotated-refresh",
                                                      expires_in=3600, token_type="Bearer"))
            assert args["code_verifier"] == [attempt["verifier"]]
            return httpx.Response(200, json=tokens)
        if path == "/revoke":
            assert b"token=rotated-refresh" in req.content
            return httpx.Response(200)
        if path == "/api/show":
            return httpx.Response(200, json={"details": {"family": "qwen"}})
        if path == "/api/chat":
            return httpx.Response(200, json={"done": True, "message": {"content": "Local result"}})
        assert req.headers["Authorization"] == "Bearer rotated"
        if path == "/v1/models":
            return httpx.Response(200, json={"models": [
                {"slug": "hidden", "display_name": "Hidden", "visibility": "hide"},
                {"slug": "test", "display_name": "Test", "visibility": "list"}]})
        assert path == "/v1/responses" and req.url.host == "api.openai.com"
        body = json.loads(req.content)
        assert set(body) == {"model", "input", "instructions", "stream", "store"}
        assert body["store"] is False and body["stream"] is True and len(body["input"]) == 1
        assert body["input"][0]["role"] == "user"
        inputs.append(body["input"][0]["content"])
        if mode[0] == "limit":
            return httpx.Response(429, json={"error":{"code":"subscription_sharing_usage_limit_exceeded"}})
        output = json.dumps({"facts":["Synthetic"], "actions":[], "uncertainties":[]})
        events = [dict(type="response.output_text.delta", delta=output)]
        if mode[0] != "truncated":
            events.append(dict(type="response.completed", response=dict(status="completed")))
        return httpx.Response(200, text="".join("data: " + json.dumps(e) + "\n\n" for e in events))

    original = httpx.AsyncClient

    def test_http(**kwargs):
        return original(transport=httpx.MockTransport(mock), **kwargs)

    async def fake_sign_in():
        async with test_http() as http:
            params = dict(state=attempt["state"], code="test", client_id="issued")
            for changes in (dict(state="wrong"), dict(client_id=""), dict(error="access_denied")):
                try:
                    await siwc.exchange(http, attempt, dict(params, **changes))
                except siwc.PlanError:
                    continue
                raise AssertionError("Invalid callback accepted")
            for field in ["iss", "aud", "nonce", "exp"]:
                invalid = jwt.encode(dict(fixture, **{field: 1 if field=="exp" else "other"}),
                                     key, algorithm="RS256", headers={"kid":"fixture"})
                try:
                    await siwc.identity(http, invalid, "issued", attempt["nonce"])
                except siwc.PlanError:
                    continue
                raise AssertionError("Unverified claim accepted")
            try:
                siwc.credentials(dict(tokens, scope="openid"), {})
            except siwc.PlanError:
                pass
            else:
                raise AssertionError("Missing plan scope accepted")
            pending = root / "pending-client.json"
            with patch.object(http, "request", side_effect=httpx.ConnectError("blocked")):
                try:
                    await siwc.exchange(http, attempt, params, pending=pending)
                except httpx.ConnectError:
                    pass
                else:
                    raise AssertionError("Blocked token exchange succeeded")
            assert siwc.read(pending) == {"client_id": "issued"}
            assert pending.stat().st_mode & 0o777 == 0o600
            return await siwc.exchange(http, attempt, params)

    account = asyncio.run(fake_sign_in())
    account["saved_at"] = time.time()-590
    base = "/api/providers"
    with patch.object(httpx, "AsyncClient", test_http), TestClient(app, base_url="https://testserver") as c:
        assert c.get(base).status_code == 401
        assert c.post("/api/setup", json={"setup_key": os.environ["POCKET_SETUP_KEY"], "username": "admin",
                                          "password": "test-password-123"}).is_success
        assert c.post(base+"/pair").status_code == 403
        def post(route, **payload):
            return c.post(base+"/"+route, json=payload, headers={"X-Pocket":"1"})
        assert set(c.get(base).json()["routes"].values()) == {"ollama"}
        assert post("local").is_success
        assert post("link", **account).status_code == 403
        link = {"X-Pocket-Link": post("pair").json()["code"]}
        vm = c.get(base+"/link", headers=link).json()["host"]
        assert vm != host
        assert c.post(base+"/link", headers=link, json=account).is_success
        assert c.post(base+"/link", headers=link, json=account).status_code == 403
        assert post("route", task="summary", provider="chatgpt").status_code == 409
        assert post("available").json()["models"] == [{"slug":"test","name":"Test"}]
        path = root/"chatgpt"/"session.json"
        assert path.stat().st_mode & 0o777 == 0o600 and siwc.read(path)["ext_agent_host_id"] == vm
        assert "rotated" not in c.get(base).text
        assert post("check", model="test").status_code == 400 and not inputs
        mode[0] = "truncated"
        assert post("check", model="test", credits_off=True).status_code == 409
        assert not c.get(base).json()["ready"]
        mode[0] = "ok"
        assert post("check", model="test", credits_off=True).json()["ready"]
        assert inputs == [calibration.SAMPLE]*2
        doc = {"parts":[{"text":"Selected words", "file":"private.mp3", "recording":"private-id"}]}
        target = dict(task="summary", source="one")
        with patch("lab.providers.daily.load", return_value=doc):
            def ticket():
                return post("preview", **target).json()["ticket"]
            assert post("run", ticket=ticket(), **target).json()["result"] == "Local result"
            routes = post("route", task="summary", provider="chatgpt").json()["routes"]
            assert routes["tasks"] == "ollama" and routes["summary"] == "chatgpt"
            assert post("run", ticket=ticket(), **target).status_code == 403
            old = ticket()
            doc["parts"][0]["text"] = "Changed words"
            assert post("run", ticket=old, send_to_chatgpt=True, **target).status_code == 409
            assert len(inputs) == 2
            approved = dict(target, ticket=ticket(), send_to_chatgpt=True)
            assert post("run", **approved).is_success and inputs[-1] == "Changed words"
            assert post("run", **approved).status_code == 409 and len(inputs) == 3
            mode[0] = "limit"
            assert post("run", ticket=ticket(), send_to_chatgpt=True, **target).status_code == 429
            assert post("preview", **target).status_code == 409
            assert c.get(base).json()["limited"] and len(inputs) == 4
        assert not post("disconnect").json()["connected"] and not path.exists()
        assert set(c.get(base).json()["routes"].values()) == {"ollama"}
    print("PASS · loopback failure and retry, PKCE, signed OIDC, scope, owner, pairing, rotation, catalog, synthetic gate, local routing, consent, replay, limits and disconnect")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        os.environ.update(POCKET_DATA=temp, POCKET_SETUP_KEY=secrets.token_hex(32),
                          POCKET_UPLOAD_KEY=secrets.token_hex(32), LLM_BASE_URL="http://127.0.0.1:11434",
                          LLM_MODEL="local-test", LLM_API_KEY="")
        check(Path(temp))
