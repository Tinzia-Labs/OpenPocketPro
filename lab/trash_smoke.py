"""Run python -m lab.trash_smoke in a fresh process. Disposable data only."""
import asyncio
import os
from pathlib import Path
import secrets
import tempfile
from unittest.mock import patch

from fastapi.testclient import TestClient


def check(root):
    from . import app
    assert app.ROOT.resolve() == Path(root).resolve()
    headers = {"X-Pocket": "1"}
    gateway = {"Authorization": "Bearer " + os.environ["POCKET_UPLOAD_KEY"]}
    with patch.object(app, "worker", asyncio.Event().wait), TestClient(
        app.app, base_url="https://testserver"
    ) as c:
        audio = b"ID3" + bytes(512)
        key = c.post("/api/recordings", headers=gateway, content=audio).json()["id"]
        url = "/api/recordings/" + key
        delete = url + "/trash?mode=recording"
        assert c.get("/api/trash").status_code == 401
        assert c.post(delete, headers=gateway).status_code == 401
        assert c.post("/api/setup", json={"setup_key": os.environ["POCKET_SETUP_KEY"],
            "username":"admin","password":"test-password-123"}).is_success
        assert c.post(delete).status_code == 403
        assert c.post(delete, headers=headers).status_code == 409
        with app.database() as db:
            db.execute("""UPDATE recordings SET transcript='testgibberish', latest_run_id='test',
                status='ready',audio_duration=3 WHERE id=?""", (key,))
            db.execute("""INSERT INTO entries VALUES ('a','auto','task','phantomtask','suggested',
                'normal',NULL,NULL,'personal',NULL,1),('b','user','memory','confirmed','accepted',
                'normal',NULL,NULL,'personal',NULL,1)""")
            for entry in ('a','b'):
                db.execute("INSERT INTO evidence VALUES(?, 'c', ?, 0,'S1',NULL)",(entry,key))
        def hits(q):
            return c.post("/api/search", headers=headers, json={"q":q}).json()["results"]
        for mode in ("transcript", "recording"):
            before = c.get("/api/timeline").json()
            cid = before["days"][0]["items"][0]["id"]
            assert hits("testgibberish") and hits("phantomtask")
            assert c.post(url+"/trash?mode="+mode,headers=headers).is_success
            assert c.post(delete,headers=headers).status_code == 409
            assert c.post("/api/recordings",headers=gateway,content=audio).json()["id"] == key
            assert c.get("/api/trash").json()[0]["mode"] == mode
            assert c.get(url).status_code == c.get("/api/conversations/"+cid).status_code == 404
            assert c.post(url+"/retry",headers=headers).status_code == 404
            assert not c.get("/api/recordings").json() and not c.get("/api/processing").json()["recordings"]
            assert c.get("/api/timeline").json()["days"] == []
            assert not hits("testgibberish") and not hits("phantomtask")
            assert [i["id"] for i in c.get("/api/organizer").json()["items"]] == ["b"]
            assert c.get(url+"/audio").status_code == (200 if mode=="transcript" else 404)
            assert c.get(url+"/audio",headers={"X-Pocket-Verify":"1"}).content == audio
            assert c.post(url+"/restore",headers=headers).is_success
            assert c.post(url+"/restore",headers=headers).status_code == 409
            assert c.get(url+"/audio").content == audio
            assert c.get(url).json()["transcript"] == "testgibberish"
            assert c.get("/api/timeline").json()["trash_revision"] == before["trash_revision"]+2
            assert len(c.get("/api/recordings").json()) == 1
            assert not c.get("/api/trash").json()
        with app.database() as db:
            db.execute("UPDATE recordings SET captured='2026-03-28T00:19:19' WHERE id=?", (key,))
            db.execute("""INSERT INTO recordings(id,name,created,captured,transcript,latest_run_id,status,audio_duration)
                VALUES ('extra','keep.mp3',1,'2026-03-28T00:19:23','preservedphrase','extra','ready',3)""")
            db.execute("INSERT OR IGNORE INTO daily_dirty VALUES(1)")
        def sources():
            items = c.get("/api/timeline").json()["days"][0]["items"]
            assert len(items) == 1
            detail = c.get("/api/conversations/"+items[0]["id"]).json()
            return [part["recording"] for part in detail["parts"]]
        assert sources() == [key, "extra"]
        assert c.post(delete, headers=headers).is_success
        assert sources() == ["extra"] and hits("preservedphrase") and not hits("testgibberish")
        assert c.post(url+"/restore", headers=headers).is_success
        assert sources() == [key, "extra"]
        print("PASS · multi-source isolation")
        print("PASS · both removal modes, auth, busy guard, duplicate sync, FTS, suggestions, restore")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    with tempfile.TemporaryDirectory() as root:
        os.environ.update(POCKET_DATA=root, POCKET_SETUP_KEY=secrets.token_hex(32),
                          POCKET_UPLOAD_KEY=secrets.token_hex(32))
        check(root)
