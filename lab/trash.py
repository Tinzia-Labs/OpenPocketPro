"""Owner-only, reversible removal. Keep source rows for deduplication and restore."""
import time
from typing import Literal

from fastapi import Depends, HTTPException

from . import daily, search


def migrate(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS recording_trash(
          recording TEXT PRIMARY KEY NOT NULL REFERENCES recordings(id),
          mode TEXT NOT NULL CHECK(mode IN ('recording','transcript')), deleted REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS trash_state(id INTEGER PRIMARY KEY, revision INTEGER NOT NULL);
        INSERT OR IGNORE INTO trash_state VALUES(1,0);
        CREATE VIEW IF NOT EXISTS library_recordings AS
          SELECT * FROM recordings WHERE id NOT IN (SELECT recording FROM recording_trash);
        CREATE VIEW IF NOT EXISTS library_entries AS
          SELECT * FROM entries WHERE state!='suggested' OR fingerprint IS NULL
          OR NOT EXISTS(SELECT 1 FROM evidence WHERE entry=entries.id)
          OR EXISTS(SELECT 1 FROM evidence WHERE entry=entries.id
                    AND recording NOT IN (SELECT recording FROM recording_trash));
    """)


def change(db, key, mode):
    db.execute("BEGIN IMMEDIATE")
    row = db.execute("SELECT status FROM recordings WHERE id=?", (key,)).fetchone()
    if not row:
        raise HTTPException(404, "Recording not found")
    if row[0] not in ("ready", "failed") or db.execute(
        "SELECT 1 FROM diarization_runs WHERE recording_id=? AND status='running'", (key,)
    ).fetchone():
        raise HTTPException(409, "Wait for processing to finish, then try again.")
    if mode == "restore":
        changed = db.execute("DELETE FROM recording_trash WHERE recording=?", (key,))
    else:
        changed = db.execute("INSERT OR IGNORE INTO recording_trash VALUES(?,?,?)",
                             (key, mode, time.time()))
    if not changed.rowcount:
        raise HTTPException(409, "The library changed. Refresh and try again.")
    db.execute("UPDATE trash_state SET revision=revision+1 WHERE id=1")
    db.execute("INSERT OR IGNORE INTO daily_dirty VALUES(1)")
    daily.rebuild(db)
    # A day losing its last conversation no longer has a digest job.
    db.execute("DELETE FROM digests WHERE day NOT IN (SELECT day FROM conversations WHERE active=1)")
    db.execute("INSERT OR IGNORE INTO search_dirty VALUES(1)")
    search.sync(db)
    return {"ok": True}


def register(app, database, owner):
    auth = [Depends(owner)]

    @app.get("/api/trash", dependencies=auth)
    def removed():
        with database() as db:
            return [dict(row) for row in db.execute("""
                SELECT r.id,r.name,t.mode,t.deleted FROM recording_trash t
                JOIN recordings r ON r.id=t.recording ORDER BY t.deleted DESC""")]

    @app.post("/api/recordings/{key}/trash", dependencies=auth)
    def remove(key: str, mode: Literal["recording", "transcript"]):
        with database() as db:
            return change(db, key, mode)

    @app.post("/api/recordings/{key}/restore", dependencies=auth)
    def restore(key: str):
        with database() as db:
            return change(db, key, "restore")
