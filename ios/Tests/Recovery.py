"""Exercise the shared API on disposable lab.smoke data. Run from repo root with PYTHONPATH=."""
import asyncio
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import sqlite3
import tempfile
import threading
import time
from contextlib import closing
from http.server import ThreadingHTTPServer
from unittest.mock import patch

from fastapi.testclient import TestClient

from lab.smoke import MockAI, check

TABLES = ("recordings", "transcript_segments", "conversations", "entries", "evidence", "users",
          "upload_keys", "preferences", "people", "speaker_assignments", "processing_runs")


def snapshot(db):
    return {name: db.execute(f"SELECT * FROM {name} ORDER BY rowid").fetchall() for name in TABLES}


def originals(db, folder):
    # lab.smoke also inserts a timeline-only fixture called extra.
    sizes = db.execute("SELECT id,bytes FROM recordings WHERE id!='extra'").fetchall()
    assert sizes
    for key, size in sizes:
        assert len(key) == 64 and all(c in "0123456789abcdef" for c in key)
        path = folder / key
        assert path.stat().st_size == size
        assert hashlib.sha256(path.read_bytes()).hexdigest() == key
    return sizes


def check_clients(app, db, restored, key):
    # The restore is disposable. Never use the application's configured live service.
    assert app.ROOT.resolve() == restored.resolve()
    base = "https://testserver"
    headers = {"X-Pocket": "1"}
    with closing(TestClient(app.app, base_url=base)) as phone, closing(TestClient(app.app, base_url=base)) as web:
        for client in (phone, web):
            assert client.post("/api/session", json={"username": "admin", "password": "test-password-123"}).is_success
        assert phone.cookies[app.COOKIE] != web.cookies[app.COOKIE]

        def read(client, entry):
            return next(item for item in client.get("/api/organizer").json()["items"] if item["id"] == entry)

        for kind in ("task", "memory"):
            change = {"kind": kind, "text": "Original", "state": "suggested", "priority": "normal"}
            entry = web.post("/api/entries", headers=headers, json=change).json()["id"]
            change = read(phone, entry)
            change.update(text="Reviewed", state="accepted", priority="high")
            assert phone.post("/api/entries", headers=headers, json=change).json()["id"] == entry
            other = read(web, entry)
            assert (other["text"], other["state"], other["priority"]) == ("Reviewed", "accepted", "high")
            other.update(state="dismissed")
            assert web.post("/api/entries", headers=headers, json=other).is_success
            assert read(phone, entry)["state"] == "dismissed"

        original = (restored / key).read_bytes()
        audio = "/api/recordings/" + key + "/audio"
        # A gateway can lose the POST response after the original is committed.
        # Use the same two owner reads as iOS. This clone has no running worker.
        def proven(client, digest):
            report = client.get("/api/processing")
            rows = report.json()["recordings"] if report.status_code == 200 else []
            if sum(row["id"] == digest for row in rows) != 1:
                return False
            result = client.get(f"/api/recordings/{digest}/audio", headers={"Cache-Control": "no-cache"})
            return result.status_code == 200 and hashlib.sha256(result.content).hexdigest() == digest

        assert proven(phone, key)
        assert not proven(phone, hashlib.sha256(b"uncommitted").hexdigest())
        # Inject faults only into the isolated synthetic clone. Retain the
        # original at its own path until the check finishes.
        path = restored / key
        saved = restored / (key + ".retained")
        path.rename(saved)
        try:
            with closing(TestClient(app.app, base_url=base, raise_server_exceptions=False)) as probe:
                probe.cookies.update(phone.cookies)
                assert probe.get("/api/processing").is_success
                assert not proven(probe, key)
                for damaged in (original[:-1], original[:-1] + bytes([original[-1] ^ 1])):
                    path.write_bytes(damaged)
                    assert not proven(probe, key)
        finally:
            saved.replace(path)
        assert proven(phone, key)
        ranges = {"Range": "bytes=1-8"}
        first = phone.get(audio, headers=ranges)
        assert first.status_code == 206 and first.content == original[1:9]
        with db:
            assert db.execute("UPDATE sessions SET expires=0 WHERE token_hash=?",
                              (app.digest(phone.cookies[app.COOKIE]),)).rowcount == 1
        assert phone.get(audio, headers=ranges).status_code == 401
        assert not proven(phone, key) and proven(web, key)
        print("PASS · stored row plus full audio rejects absent, truncated, changed and unauthorized copies")
        assert phone.get("/api/organizer").status_code == 401
        assert phone.post("/api/entries", headers=headers, json=change).status_code == 401
        assert web.get(audio, headers=ranges).status_code == 206
        assert web.post("/api/logout", headers=headers).is_success
        assert web.get(audio, headers=ranges).status_code == 401
        print("PASS · two owner sessions, task and memory round trips, range reads, expiry and logout")


def drill(source, restored):
    from lab import app, organizer, search
    assert app.ROOT.resolve() == source.resolve() and source != restored
    dbfile = "library.sqlite3"
    with closing(sqlite3.connect(source / dbfile)) as db, closing(sqlite3.connect(restored / dbfile)) as copy:
        db.row_factory = copy.row_factory = sqlite3.Row
        # The smoke test removes the enrollment. Seed a confirmed synthetic assignment.
        with db:
            db.execute("""INSERT OR REPLACE INTO speaker_assignments(diarization_run_id,speaker_id,person_id,dismissed_person_ids_json,updated)
                SELECT id, 'SPEAKER_00', (SELECT id FROM people LIMIT 1), '[]', ?
                FROM diarization_runs WHERE status='ready' ORDER BY created DESC LIMIT 1""", (time.time(),))
            assert db.execute("SELECT count(*) FROM speaker_assignments WHERE person_id IS NOT NULL").fetchone()[0]
            assert {r[0] for r in db.execute("SELECT DISTINCT kind FROM entries")} == {"task", "memory"}
            search.sync(db)
        expected = snapshot(db)
        assert all(expected.values())
        db.backup(copy)
        for key, _ in originals(db, source):
            shutil.copyfile(source / key, restored / key)
        assert copy.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
        assert snapshot(copy) == expected
        files = originals(copy, restored)
        print("PASS · isolated SQLite snapshot, all comparison tables and SHA-256 for", len(files), "originals")

        def index(conn):
            return conn.execute("SELECT handle,body FROM library_fts ORDER BY handle").fetchall()
        with copy:
            copy.execute("DELETE FROM library_fts")
            copy.execute("DELETE FROM search_documents")
            copy.execute("INSERT OR IGNORE INTO search_dirty VALUES(1)")
            search.sync(copy)
            assert index(copy) and index(copy) == index(db)
            assert copy.execute("SELECT count(*) FROM library_fts WHERE library_fts MATCH 'zebra'").fetchone()[0]
            print("PASS · isolated FTS5 rebuild, indexed text, links and query")

            # Force a second extraction from the same citation after an owner correction.
            cid = copy.execute("SELECT id FROM conversations WHERE active=1 AND parts!='[]' LIMIT 1").fetchone()[0]
            sample = {"important_facts": [{"fact": "Test fact", "segment_ids": ["S1"]}],
                      "commitments": [{"commitment": "Test commitment", "segment_ids": ["S1"]}]}
            copy.execute("UPDATE conversations SET status='ready',summary=? WHERE id=?", (json.dumps(sample), cid))
            organizer.harvest(copy)
            assert copy.execute("UPDATE entries SET text='Edited', state='accepted' WHERE text='Test fact'").rowcount == 1
            assert copy.execute("UPDATE entries SET state='dismissed' WHERE text='Test commitment'").rowcount == 1
            before = snapshot(copy)
            sample["summary"] = "Revised"
            copy.execute("UPDATE conversations SET summary=? WHERE id=?", (json.dumps(sample), cid))
            organizer.harvest(copy)
            after = snapshot(copy)
            assert before["entries"] == after["entries"] and before["evidence"] == after["evidence"]
            assert copy.execute("""SELECT count(*) FROM evidence JOIN entries ON entries.id=evidence.entry
                WHERE entries.text IN ('Edited','Test commitment') AND start IS NOT NULL AND recording IS NOT NULL""").fetchone()[0] >= 2
            print("PASS · repeated extraction retains edits, dismissals and timestamp evidence without duplication")
            key = copy.execute("SELECT id FROM recordings WHERE status='queued' AND transcript IS NOT NULL LIMIT 1").fetchone()[0]
            copy.execute("UPDATE recordings SET status='summarizing',retry_at=0 WHERE id=?", (key,))

        async def restart():
            # Hold the regular worker while inspecting startup, then run exactly one job.
            with patch.object(app, "ROOT", restored), patch.object(app, "worker", asyncio.Event().wait):
                async with app.lifespan(app.app):
                    assert copy.execute("SELECT status FROM recordings WHERE id=?", (key,)).fetchone()[0] == "queued"
                    await app.process_one()
                    row = copy.execute("SELECT status,transcript,summary FROM recordings WHERE id=?", (key,)).fetchone()
                    assert row[0] == "ready" and "zebra" in row[1] and json.loads(row[2])["summary"] == "Review requested."
        asyncio.run(restart())
        with patch.object(app, "ROOT", restored):
            check_clients(app, copy, restored, key)
        assert originals(copy, restored) == files
        assert snapshot(db) == expected
        print("PASS · restart requeues interrupted summary, validates transcript and summary, source unchanged")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions are required.")
    with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(("127.0.0.1", 0), MockAI) as mock:
        source, restored = Path(tmp) / "source", Path(tmp) / "restore"
        restored.mkdir()
        origin = f"http://127.0.0.1:{mock.server_port}"
        os.environ.update(POCKET_DATA=str(source), POCKET_SETUP_KEY=secrets.token_hex(32),
                          POCKET_UPLOAD_KEY=secrets.token_hex(32), STT_BASE_URL=origin + "/v1",
                          LLM_BASE_URL=origin + "/v1", STT_API_KEY="", LLM_API_KEY="",
                          SORTFORMER_BASE_URL=origin, DIARIZATION_BASE_URL=origin,
                          DIARIZATION_API_KEY=secrets.token_hex(32))
        os.environ.pop("POCKET_TEST_RESPONSES", None)
        threading.Thread(target=mock.serve_forever, daemon=True).start()
        try:
            check()
            drill(source, restored)
        finally:
            mock.shutdown()
