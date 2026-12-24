"""Run python -m lab.oauth_smoke in a fresh process. Disposable data only."""
import asyncio
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import re
import secrets
import tempfile
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

from fastapi.testclient import TestClient

HOST = "https://testserver"
CLIENT = "https://chatgpt.com/oauth/client.json"
RETURN = "https://chatgpt.com/connector_platform_oauth_redirect"
LIST = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
PEOPLE = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "list_people", "arguments": {}}}


def check(root):
    from . import app, oauth
    assert app.ROOT.resolve() == Path(root).resolve()
    owner = {"X-Pocket": "1"}
    with patch.object(app, "worker", asyncio.Event().wait), TestClient(app.app, base_url=HOST) as c:
        chatgpt = TestClient(app.app, base_url=HOST)
        assert c.post("/api/setup", json={"setup_key": os.environ["POCKET_SETUP_KEY"],
            "username": "admin", "password": "test-password-123"}).is_success

        def pair():
            verifier = secrets.token_urlsafe(48)
            return verifier, base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()

        def ask(challenge, decision="allow", who=c, headers=owner, **changes):
            return who.post("/api/oauth/authorize", headers=headers, json={"client_id": CLIENT, "redirect_uri": RETURN,
                "response_type": "code", "code_challenge": challenge, "code_challenge_method": "S256",
                "resource": oauth.RESOURCE, "state": "s&t=1", "decision": decision, **changes})

        def code(**changes):
            verifier, challenge = pair()
            answer = parse_qs(urlsplit(ask(challenge, **changes).json()["redirect"]).query)
            return verifier, answer["code"][0]

        def token(**form):
            return chatgpt.post(tokens, data={"client_id": CLIENT, "resource": oauth.RESOURCE, **form})

        def redeem(verifier, value, **changes):
            return token(**{"grant_type": "authorization_code", "code": value, "code_verifier": verifier,
                            "redirect_uri": RETURN, **changes})

        def refresh(value, **changes):
            return token(**{"grant_type": "refresh_token", "refresh_token": value, **changes})

        def use(access, message=LIST, path="/mcp/chatgpt"):
            return chatgpt.post(path, headers={"Authorization": "Bearer " + access}, json=message)

        def age(seconds, kind):
            with app.database() as db:
                db.execute("UPDATE oauth_tokens SET expires=expires-?,used=used-? WHERE kind=?", (seconds, seconds, kind))

        def state():
            return c.get("/api/account").json()["assistants"][1]

        # Discovery, exactly as a client follows it from the first refusal.
        refused = chatgpt.post("/mcp/chatgpt", json=LIST)
        header = refused.headers["www-authenticate"]
        assert refused.status_code == 401 and 'scope="library.read"' in header and "error" not in header
        assert 'error="invalid_token"' in use("wrong").headers["www-authenticate"]
        assert chatgpt.post("/mcp", json=LIST).headers["www-authenticate"] == "Bearer"
        about = chatgpt.get(re.search('resource_metadata="([^"]+)"', header)[1]).json()
        assert about == chatgpt.get("/.well-known/oauth-protected-resource").json()
        assert about["resource"] == HOST + "/mcp/chatgpt" and about["authorization_servers"] == [HOST]
        server = chatgpt.get("/.well-known/oauth-authorization-server").json()
        assert server["issuer"] == HOST and server["code_challenge_methods_supported"] == ["S256"]
        assert server["client_id_metadata_document_supported"] and server["authorization_response_iss_parameter_supported"]
        assert server["token_endpoint_auth_methods_supported"] == ["none"] and "registration_endpoint" not in server
        tokens = server["token_endpoint"]
        page = chatgpt.get(server["authorization_endpoint"] + "?client_id=x")
        assert page.status_code == 200 and "<script>" not in page.text and "default-src 'self'" in page.headers["content-security-policy"]

        # Only the signed-in owner, on this site, can approve.
        _, challenge = pair()
        assert ask(challenge, who=chatgpt).status_code == 401
        assert ask(challenge, headers={}).status_code == 403
        assert state() == {"name": "chatgpt"}
        assert ask(challenge, decision=None).json() == {"ok": True}
        denied = parse_qs(urlsplit(ask(challenge, decision="deny").json()["redirect"]).query)
        assert denied == {"error": ["access_denied"], "state": ["s&t=1"], "iss": [HOST]}
        with app.database() as db:
            assert not db.execute("SELECT count(*) FROM oauth_tokens").fetchone()[0]

        # Nobody is ever sent anywhere but ChatGPT.
        for bad in ("https://evil.example/", RETURN + ".evil.example", RETURN + "/x", RETURN + "?next=https://evil.example",
                    "http://chatgpt.com/connector_platform_oauth_redirect", "https://chatgpt.com.evil.example/connector_platform_oauth_redirect",
                    "https://chatgpt.com@evil.example/connector_platform_oauth_redirect", "https://chatgpt.com/connector/oauth/../../x",
                    "https://chatgpt.com/connector/oauth/", "https://chatgpt.com/connector/oauth/a%2f..", RETURN + "\n", "javascript:alert(1)", ""):
            for decision in ("allow", "deny", None):
                r = ask(challenge, decision=decision, redirect_uri=bad)
                assert r.status_code == 400 and "redirect" not in r.json(), bad
        for bad in ("https://evil.example/client.json", "https://chatgpt.com/oauth/../client.json", CLIENT + "x", "chatgpt", ""):
            assert ask(challenge, client_id=bad).status_code == 400, bad
        for change in ({"response_type": "token"}, {"code_challenge_method": "plain"}, {"code_challenge": "short"},
                       {"code_challenge": ""}, {"resource": HOST + "/mcp"}):
            assert ask(challenge, **change).status_code == 400, change
        assert ask(challenge, decision="maybe").status_code == 422
        for path in ("https://chatgpt.com/connector/oauth/abc_DEF-1",):
            assert ask(challenge, redirect_uri=path, client_id="https://chatgpt.com/oauth/abc_DEF-1/client.json").json()[
                "redirect"].startswith(path + "?")

        # A code works once, for the client that asked, with its secret, for two minutes.
        verifier, value = code()
        for change in ({"code_verifier": pair()[0]}, {"code_verifier": ""}, {"redirect_uri": "https://chatgpt.com/connector/oauth/x"},
                       {"client_id": "https://chatgpt.com/oauth/x/client.json"}):
            verifier, value = code()
            assert redeem(verifier, value, **change).json() == {"error": "invalid_grant"}, change
            assert redeem(verifier, value).status_code == 400, "a failed code must not be reusable"
        verifier, value = code()
        assert redeem(verifier, value, resource=HOST + "/mcp").json() == {"error": "invalid_target"}
        age(121, "code")
        assert redeem(verifier, value).status_code == 400 and state() == {"name": "chatgpt"}
        verifier, value = code()
        first = redeem(verifier, value)
        assert first.status_code == 200 and "no-store" in first.headers["cache-control"]
        first = first.json()
        assert first["token_type"] == "Bearer" and first["expires_in"] == 3600 and first["scope"] == "library.read"

        # The access token opens the same four read-only lookups and nothing else.
        tools = use(first["access_token"]).json()["result"]["tools"]
        assert len(tools) == 4 and all(t["annotations"]["readOnlyHint"] and t["securitySchemes"][0]["type"] == "oauth2"
                                       and t["_meta"]["securitySchemes"] == t["securitySchemes"] for t in tools)
        assert not use(first["access_token"], PEOPLE).json()["result"]["isError"] and state()["lookups"] == 1
        assert use(first["access_token"], path="/mcp").status_code == 401
        for wrong in (first["refresh_token"], value, verifier):
            assert use(wrong).status_code == 401
        bearer = {"Authorization": "Bearer " + first["access_token"], **owner}
        for path in ("/api/organizer", "/api/timeline", "/api/account", "/api/recordings"):
            assert chatgpt.get(path, headers=bearer).status_code == 401
        assert chatgpt.post("/api/recordings", headers=bearer, content=b"ID3").status_code == 401
        assert chatgpt.post("/api/oauth/authorize", headers=bearer, json={}).status_code == 401
        claude = c.post("/api/account/assistants/claude/key", headers=owner).json()["key"]
        assert use(claude).status_code == 401 and use(claude, path="/mcp").status_code == 200
        assert "securitySchemes" not in use(claude, path="/mcp").text
        assert use(claude, PEOPLE, "/mcp").is_success and state()["lookups"] == 1
        assert c.post("/api/account/assistants/claude/revoke", headers=owner).is_success
        assert use(claude, path="/mcp").status_code == 401 and use(first["access_token"]).status_code == 200
        claude = c.post("/api/account/assistants/claude/key", headers=owner).json()["key"]
        assert c.post("/api/account/assistants/chatgpt/key", headers=owner).status_code == 422
        with app.database() as db:
            stored = str([tuple(r) for r in db.execute("SELECT * FROM oauth_tokens")])
        assert not any(x in stored for x in (first["access_token"], first["refresh_token"], value))

        # Tokens expire and renew without signing in again.
        age(3601, "access")
        assert use(first["access_token"]).status_code == 401
        second = refresh(first["refresh_token"]).json()
        assert use(second["access_token"]).status_code == 200 and state()["lookups"] == 1
        retry = refresh(first["refresh_token"]).json()
        assert use(retry["access_token"]).status_code == use(second["access_token"]).status_code == 200
        assert refresh(second["refresh_token"], client_id="https://chatgpt.com/oauth/x/client.json").status_code == 400
        assert refresh(second["access_token"]).status_code == 400
        # An old refresh token coming back means it leaked. End the connection.
        age(61, "refresh")
        assert refresh(first["refresh_token"]).json() == {"error": "invalid_grant"}
        assert use(second["access_token"]).status_code == use(retry["access_token"]).status_code == 401
        assert refresh(retry["refresh_token"]).status_code == 400 and state() == {"name": "chatgpt"}
        # So does a code used twice.
        verifier, value = code()
        third = redeem(verifier, value).json()
        assert redeem(verifier, value).status_code == 400 and use(third["access_token"]).status_code == 401

        # At the same moment: a code still works once at most. Refreshes from several workers all succeed.
        with ThreadPoolExecutor(8) as pool:
            verifier, value = code()
            replies = list(pool.map(lambda _: redeem(verifier, value), range(8)))
            assert sorted(r.status_code for r in replies) == [200] + [400] * 7
            assert use(next(r for r in replies if r.is_success).json()["access_token"]).status_code == 401
            shared = redeem(*code()).json()["refresh_token"]
            replies = list(pool.map(lambda _: refresh(shared), range(8)))
            assert all(use(r.json()["access_token"]).is_success for r in replies)

        # A new approval replaces the old connection. Turning off ends it at once and leaves Claude alone.
        old, new = redeem(*code()).json(), redeem(*code()).json()
        assert use(old["access_token"]).status_code == 401 and refresh(old["refresh_token"]).status_code == 400
        assert use(new["access_token"]).status_code == 200
        pending = code()
        assert chatgpt.post("/api/account/assistants/chatgpt/revoke", headers=owner).status_code == 401
        assert c.post("/api/account/assistants/chatgpt/revoke", headers=owner).is_success
        assert use(new["access_token"]).status_code == 401 and refresh(new["refresh_token"]).status_code == 400
        assert redeem(*pending).status_code == 400 and state() == {"name": "chatgpt"}
        assert use(claude, path="/mcp").status_code == 200
        # Thirty idle days end it too.
        idle = redeem(*code()).json()
        age(30 * 86400 + 1, "refresh")
        assert refresh(idle["refresh_token"]).status_code == 400 and state() == {"name": "chatgpt"}

        # Malformed token requests.
        good = {"grant_type": "refresh_token", "refresh_token": "x", "client_id": CLIENT}
        assert chatgpt.post(tokens, json=good).json() == {"error": "invalid_request"}
        form = {"Content-Type": "application/x-www-form-urlencoded"}
        for content, status in ((b"grant_type=refresh_token&grant_type=x", 400), (b"\xff\xfe", 400), (b"", 400),
                                (b"&".join(b"a%d=1" % n for n in range(50)), 400), (b"a" * 20000, 413)):
            assert chatgpt.post(tokens, headers=form, content=content).status_code == status
        assert token(grant_type="password", username="admin", password="x").json() == {"error": "unsupported_grant_type"}
        assert token(grant_type="refresh_token").json() == {"error": "invalid_request"}
        assert chatgpt.get(tokens).status_code in (404, 405)

        # Upgrading drops the previous release's unusable fixed ChatGPT key and keeps Claude's.
        with app.database() as db:
            db.execute("DROP TABLE oauth_tokens")
            db.execute("INSERT OR REPLACE INTO assistant_keys(name,token_hash,prefix,created) VALUES('chatgpt',?,'x',1)",
                       (app.digest("fixed"),))
            oauth.migrate(db)
        assert use("fixed").status_code == 401 and state() == {"name": "chatgpt"}
        assert use(claude, path="/mcp").status_code == 200
        print("PASS · discovery, approval, return addresses, codes, tokens, refresh, replay, revocation, upgrade")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    with tempfile.TemporaryDirectory() as root:
        os.environ.update(POCKET_DATA=root, POCKET_SETUP_KEY=secrets.token_hex(32),
                          POCKET_UPLOAD_KEY=secrets.token_hex(32), POCKET_PUBLIC_URL=HOST)
        check(root)
