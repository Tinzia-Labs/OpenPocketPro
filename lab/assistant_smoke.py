"""Run python -m lab.assistant_smoke in a fresh process. Disposable data only."""
import asyncio
import json
import os
from pathlib import Path
import secrets
import tempfile
from unittest.mock import patch

from fastapi.testclient import TestClient

SUMMARY = {"summary": "Sam agreed to send the budget.", "conversation_title": "Budget call",
    "commitments": [{"commitment": "Send the budget", "owner": "Sam", "due": "Friday", "segment_ids": ["S1"]}],
    "important_facts": [{"fact": "The budget is final", "segment_ids": ["S1"]}],
    "stray_field": "straysecret"}


def check(root):
    from . import app, assistant
    assert app.ROOT.resolve() == Path(root).resolve()
    owner = {"X-Pocket": "1"}
    gateway = {"Authorization": "Bearer " + os.environ["POCKET_UPLOAD_KEY"]}
    with patch.object(app, "worker", asyncio.Event().wait), TestClient(
        app.app, base_url="https://testserver"
    ) as c:
        keys = [c.post("/api/recordings", headers={**gateway, "X-Filename": f"filesecret{n}.mp3"},
                       content=b"ID3" + bytes(512 + n)).json()["id"] for n in range(2)]
        make = "/api/account/assistants/claude/key"
        assert c.post(make).status_code == 401
        assert c.post("/api/setup", json={"setup_key": os.environ["POCKET_SETUP_KEY"],
            "username": "admin", "password": "test-password-123"}).is_success
        assert c.post(make).status_code == 403
        assert c.post("/api/account/assistants/other/key", headers=owner).status_code == 422
        assert c.get("/api/account").json()["assistants"] == [{"name": "claude"}, {"name": "chatgpt"}]
        with app.database() as db:
            for n, key in enumerate(keys):
                db.execute("""UPDATE recordings SET captured=?,transcript=?,latest_run_id='t',status='ready',
                    audio_duration=3 WHERE id=?""", (f"2026-03-2{n+1}T10:00:00", f"spokensecret{n} words", key))
            db.execute("INSERT INTO people VALUES('p','Sam',1),('q','Ana',1)")
            db.execute("INSERT INTO relationships VALUES('p','Brother')")
        c.get("/api/timeline")
        with app.database() as db:
            # The first conversation is finished. The second still has a transcript title.
            cid = db.execute("SELECT id FROM conversations WHERE active=1 ORDER BY day").fetchone()[0]
            db.execute("""UPDATE conversations SET status='ready',title='Budget call',summary=?,
                parts=json_set(parts,'$[0].people',json('["Sam"]')) WHERE id=?""", (json.dumps(SUMMARY), cid))
            db.execute("INSERT OR IGNORE INTO search_dirty VALUES(1)")
            for eid, kind, state in (("m", "memory", "accepted"), ("d", "task", "dismissed"), ("w", "task", "completed")):
                db.execute("INSERT INTO entries VALUES(?,?,?,?,?,'normal',NULL,NULL,'personal',NULL,1)",
                           (eid, eid, kind, "entry-" + eid, state))

        token, other = (c.post(f"/api/account/assistants/{name}/key", headers=owner).json()["key"]
                        for name in ("claude", "chatgpt"))
        c.cookies.clear()
        seen = []

        def raw(message, status=200, **headers):
            r = c.post("/mcp", headers={"Authorization": "Bearer " + token, **headers}, json=message)
            assert r.status_code == status, (r.status_code, r.text)
            seen.append(r.text)
            return r.json() if r.content else None

        def legacy(method, params=None, **options):
            return raw({"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}}, **options)

        def modern(method, params=None, status=200, version=assistant.MODERN, **headers):
            meta = {assistant.META + "protocolVersion": version, assistant.META + "clientCapabilities": {}}
            return raw({"jsonrpc": "2.0", "id": "a", "method": method, "params": {**(params or {}), "_meta": meta}},
                status, **{"MCP-Protocol-Version": version, "Mcp-Method": method,
                           "Mcp-Name": (params or {}).get("name", ""), **headers})

        def use(name, failed=False, **arguments):
            result = legacy("tools/call", {"name": name, "arguments": arguments})["result"]
            assert result["isError"] is failed, result
            text = result["content"][0]["text"]
            return text if failed else json.loads(text)

        # Access: only the assistant key opens this, and it opens nothing else.
        hello = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
        for wrong in ({}, gateway, {"Authorization": "Bearer "}, {"Authorization": "Basic " + token}):
            assert c.post("/mcp", headers=wrong, json=hello).status_code == 401
        bearer = {"Authorization": "Bearer " + token, **owner}
        for path in ("/api/organizer", "/api/timeline", "/api/account", "/api/recordings/" + keys[0],
                     "/api/recordings/" + keys[0] + "/audio", "/api/conversations/" + cid):
            assert c.get(path, headers=bearer).status_code == 401, path
        for path in ("/api/recordings", "/api/entries", "/api/search", "/api/gateway/status", make):
            assert c.post(path, headers=bearer, content=b"{}").status_code == 401, path
        for path, right, wrong, origin in (("/mcp", token, other, "https://claude.ai"),
                                           ("/mcp/chatgpt", other, token, "https://chatgpt.com")):
            assert c.get(path).status_code == c.delete(path).status_code == 405
            for value, sent, code in ((right, origin, 200), (wrong, origin, 401), (right, "https://evil.example", 403)):
                r = c.post(path, headers={"Authorization": "Bearer " + value, "Origin": sent}, json=hello)
                assert r.status_code == code, (path, sent, r.status_code)
        assert c.post("/mcp?name=chatgpt", headers={"Authorization": "Bearer " + other}, json=hello).status_code == 401
        assert c.post("/%6Dcp/chatgpt", headers={"Authorization": "Bearer " + other}, json=hello).status_code == 200
        raw(hello, 403, Origin="https://evil.example")
        raw(hello, Origin="https://claude.ai")

        # Both protocol generations.
        started = legacy("initialize", {"protocolVersion": "2025-06-18"})["result"]
        assert started["protocolVersion"] == "2025-06-18" and started["capabilities"] == {"tools": {}}
        assert legacy("initialize", {"protocolVersion": "1999-01-01"})["result"]["protocolVersion"] == "2025-11-25"
        assert raw({"jsonrpc": "2.0", "method": "notifications/initialized"}, 202) is None
        assert legacy("ping")["result"] == {}
        assert legacy("resources/list")["error"]["code"] == -32601
        assert legacy("tools/list", status=400, **{"MCP-Protocol-Version": "1999-01-01"})["error"]["code"] == -32022
        assert assistant.MODERN in modern("server/discover")["result"]["supportedVersions"]
        tools = modern("tools/list")["result"]
        assert tools["resultType"] == "complete" and tools["cacheScope"] == "private"
        assert len(tools["tools"]) == 4 and all(t["annotations"]["readOnlyHint"] for t in tools["tools"])
        assert not modern("tools/call", {"name": "list_people"})["result"]["isError"]
        assert modern("tools/list", status=400, version="2099-01-01")["error"]["data"]["requested"] == "2099-01-01"
        for header in ({"Mcp-Method": "ping"}, {"MCP-Protocol-Version": "2025-11-25"}):
            assert modern("tools/list", status=400, **header)["error"]["code"] == -32020
        assert modern("tools/call", {"name": "list_people"}, 400, **{"Mcp-Name": "x"})["error"]["code"] == -32020
        assert modern("initialize", status=404)["error"]["code"] == -32601
        assert legacy("tools/list", status=400, **{"MCP-Protocol-Version": assistant.MODERN})["error"]["code"] == -32602
        for bad in ([], [hello], "x", {"id": 1}, {**hello, "id": None}, {**hello, "id": True},
                    {**hello, "params": [1]}, {**hello, "params": {"_meta": 1}}):
            raw(bad, 400)
        for content, status in ((b"{", 400), (b"[" * 60000, 400), (b" " * 70000, 413)):
            assert c.post("/mcp", headers=bearer, content=content).status_code == status

        # Lookups.
        listed = use("find_conversations")
        assert [i["id"] for i in listed["conversations"]] == [cid] and not listed["more"]
        assert listed["conversations"][0]["people"] == ["Sam"]
        for hit in (dict(query="budget"), dict(query="Sam"), dict(person="sam"), dict(after="2026-03-21", before="2026-03-21")):
            assert len(use("find_conversations", **hit)["conversations"]) == 1, hit
        for miss in (dict(query="spokensecret0"), dict(query="spokensecret1"), dict(query="straysecret"), dict(query='"*()'),
                     dict(query="entry"), dict(person="Ana"), dict(after="2026-03-22"), dict(before="2026-03-20"), dict(offset=1)):
            assert not use("find_conversations", **miss)["conversations"], miss
        detail = use("get_conversation", id=cid)
        assert detail["commitments"] == [{"commitment": "Send the budget", "owner": "Sam", "due": "Friday"}]
        tasks = use("list_tasks")["tasks"]
        assert [(t["text"], t["state"], t["conversations"], t["due_as_spoken"]) for t in tasks] == [
            ("Send the budget", "suggested", [cid], ["Friday"])]
        assert [t["text"] for t in use("list_tasks", status="completed")["tasks"]] == ["entry-w"]
        assert len(use("list_tasks", status="all")["tasks"]) == 2
        assert use("list_people")["people"] == [
            {"name": "Ana", "relationship": "", "conversations": 0, "last_conversation": None},
            {"name": "Sam", "relationship": "Brother", "conversations": 1, "last_conversation": "2026-03-21"}]
        for name, arguments in (("get_conversation", dict(id="missing")), ("get_conversation", {}),
                                ("find_conversations", dict(after="soon")), ("list_tasks", dict(status="dismissed")),
                                ("list_people", dict(extra=1)), ("find_conversations", dict(offset=-1))):
            use(name, True, **arguments)
        assert legacy("tools/call", {"name": "delete_everything"})["error"]["code"] == -32602

        # Nothing private beyond the agreed fields, in any reply above.
        for secret in ("spokensecret", "filesecret", "straysecret", "entry-m", "entry-d", *keys):
            assert not any(secret in text for text in seen), secret

        # Deleting a recording removes it here. Replacing or revoking the key ends access at once.
        assert c.post("/api/session", json={"username": "admin", "password": "test-password-123"}).is_success
        assert c.post(f"/api/recordings/{keys[0]}/trash?mode=transcript", headers=owner).is_success
        assert not use("find_conversations")["conversations"] and not use("list_tasks")["tasks"]
        use("get_conversation", True, id=cid)
        claude, chatgpt = c.get("/api/account").json()["assistants"]
        assert claude["lookups"] > 20 and claude["prefix"] == token[:8] and "token_hash" not in claude
        assert chatgpt["lookups"] == 0 and chatgpt["prefix"] == other[:8]
        old, token = token, c.post(make, headers=owner).json()["key"]
        assert c.post("/mcp", headers={"Authorization": "Bearer " + old}, json=hello).status_code == 401
        assert legacy("tools/list")["result"]
        assert c.post("/api/account/assistants/claude/revoke", headers=owner).is_success
        assert c.post("/mcp", headers={"Authorization": "Bearer " + token}, json=hello).status_code == 401
        assert c.post("/mcp/chatgpt", headers={"Authorization": "Bearer " + other}, json=hello).is_success

        # The first release's single key keeps working after the upgrade, and stays off once revoked.
        with app.database() as db:
            db.execute("""CREATE TABLE assistant_key(id INTEGER PRIMARY KEY CHECK(id=1), token_hash TEXT NOT NULL,
                prefix TEXT NOT NULL, created REAL NOT NULL, used REAL, lookups INTEGER NOT NULL DEFAULT 0)""")
            db.execute("INSERT INTO assistant_key VALUES(1,?,'old',1,2,3)", (app.digest(token),))
            assistant.migrate(db)
        assert legacy("tools/list")["result"]
        assert c.get("/api/account").json()["assistants"][0]["lookups"] == 3
        assert c.post("/api/account/assistants/claude/revoke", headers=owner).is_success
        with app.database() as db:
            assistant.migrate(db)
        assert c.post("/mcp", headers={"Authorization": "Bearer " + token}, json=hello).status_code == 401
        print("PASS · assistant access, both protocols, lookups, privacy, deletion, revocation, separate keys, upgrade")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    with tempfile.TemporaryDirectory() as root:
        os.environ.update(POCKET_DATA=root, POCKET_SETUP_KEY=secrets.token_hex(32),
                          POCKET_UPLOAD_KEY=secrets.token_hex(32))
        check(root)
