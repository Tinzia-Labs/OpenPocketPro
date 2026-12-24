"""Private task, memory, device and journal metadata. Never modifies a source recording."""
from datetime import date
import hashlib
import json
import re
import time
from uuid import uuid4

from fastapi import Depends, HTTPException
from pydantic import BaseModel, Field
from typing import Literal


def migrate(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS entries(
            id TEXT PRIMARY KEY, fingerprint TEXT UNIQUE, kind TEXT NOT NULL, text TEXT NOT NULL,
            state TEXT NOT NULL, priority TEXT NOT NULL, due TEXT, owner TEXT,
            category TEXT NOT NULL, person TEXT, updated REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS evidence(
            entry TEXT, conversation TEXT, recording TEXT, start REAL, ref TEXT, stated_due TEXT,
            PRIMARY KEY(entry,conversation,ref));
        CREATE TABLE IF NOT EXISTS journal_meta(
            anchor TEXT PRIMARY KEY, title TEXT, marked INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS relationships(person TEXT PRIMARY KEY, label TEXT);
        CREATE TABLE IF NOT EXISTS indexed_summaries(id TEXT PRIMARY KEY, version TEXT);
        CREATE TABLE IF NOT EXISTS device_info(
            key_id TEXT PRIMARY KEY, firmware TEXT, used_mb INTEGER, total_mb INTEGER,
            preference TEXT DEFAULT 'auto', applied TEXT);
        CREATE TABLE IF NOT EXISTS translations(
            source TEXT, ordinal INTEGER, language TEXT, translation TEXT, model TEXT,
            PRIMARY KEY(source,ordinal,language));
    """)


def anchor(part):
    return f'{part["recording"]}:{part["start"]:.3f}'


def metadata(db, part):
    row = db.execute("SELECT title,marked FROM journal_meta WHERE anchor=?", (anchor(part),)).fetchone()
    return (row[0], bool(row[1])) if row else (None, False)


def normalized(value):
    return " ".join(re.findall(r"\w+", value.casefold()))


def harvest(db):
    # A review is keyed independently of generated text revisions and manual edits.
    rows = db.execute("""SELECT c.id,c.summary,i.version FROM conversations c
        LEFT JOIN indexed_summaries i ON i.id=c.id
        WHERE c.active=1 AND c.status='ready' AND c.summary IS NOT NULL""").fetchall()
    for cid, raw, prior in rows:
        version = hashlib.sha256(raw.encode()).hexdigest()
        if version == prior:
            continue
        summary = json.loads(raw)
        parts = json.loads(db.execute("SELECT parts FROM conversations WHERE id=?", (cid,)).fetchone()[0])
        for field, prop, kind, category in [
                ("commitments","commitment","task","personal"), ("action_items","action","task","personal"),
                ("important_facts","fact","memory","personal"), ("dates_and_deadlines","date_or_deadline","memory","dates")]:
            values = summary.get(field)
            for item in values if isinstance(values,list) else []:
                if not isinstance(item,dict) or not isinstance(item.get(prop),str):
                    continue
                text = item[prop].strip()
                if category=="dates" and isinstance(item.get("context"),str):
                    text += " · " + item["context"]
                ids = item.get("segment_ids")
                refs = [int(x[1:])-1 for x in (ids if isinstance(ids,list) else [])
                        if isinstance(x,str) and re.fullmatch("S[1-9][0-9]{0,7}",x) and int(x[1:])<=len(parts)]
                if not refs or any(parts[i].get("uncertain") for i in refs) or not normalized(text):
                    continue
                owner = item.get("owner") if isinstance(item.get("owner"),str) else ""
                due = item.get("due") if isinstance(item.get("due"),str) else ""
                fingerprint = json.dumps([kind,normalized(text),normalized(owner),normalized(due)])
                eid = hashlib.sha256(fingerprint.encode()).hexdigest()[:32]
                db.execute("""INSERT OR IGNORE INTO entries VALUES(?,?,?,?,?,?,?,?,?,?,?)""",
                           (eid,fingerprint,kind,text[:1500],"suggested","normal",None,owner[:100],
                            category,None,time.time()))
                for index in refs:
                    p = parts[index]
                    db.execute("INSERT OR IGNORE INTO evidence VALUES(?,?,?,?,?,?)",
                               (eid,cid,p["recording"],p["start"],f"S{index+1}",due[:100]))
        db.execute("INSERT OR REPLACE INTO indexed_summaries VALUES(?,?)",(cid,version))


class Entry(BaseModel):
    id: str | None = None
    kind: Literal["task","memory"]
    text: str = Field(min_length=1,max_length=1500)
    state: Literal["suggested","accepted","waiting","completed","dismissed"] = "accepted"
    priority: Literal["normal","high","low"] = "normal"
    due: date | None = None
    owner: str | None = Field(None,max_length=100)
    category: Literal["personal","work","interests","dates","people"] = "personal"
    person: str | None = None
    updated: float | None = None


class Journal(BaseModel):
    title: str | None = Field(None,max_length=120)
    marked: bool | None = None


class Relationship(BaseModel):
    label: str = Field(max_length=100)


def register(app, database, owner, groups):
    auth = [Depends(owner)]

    @app.get("/api/organizer", dependencies=auth)
    def organizer():
        with database() as db:
            harvest(db)
            items = {r["id"]:{**dict(r),"sources":[]} for r in db.execute("""SELECT id,kind,text,state,
                priority,due,owner,category,person,updated FROM library_entries
                ORDER BY priority='high' DESC,due IS NULL,due,updated DESC""")}
            for r in db.execute("""SELECT entry,conversation,recording,e.start,ref,stated_due,c.active
                                  FROM evidence e LEFT JOIN conversations c ON c.id=e.conversation WHERE e.recording IN (SELECT id FROM library_recordings) AND entry IN (SELECT id FROM library_entries)"""):
                items[r["entry"]]["sources"].append(dict(r))
            reviews = []
            if db.execute("SELECT 1 FROM person_samples LIMIT 1").fetchone():
                for run,key in db.execute("""SELECT d.id,d.recording_id FROM diarization_runs d
                    WHERE d.recording_id IN (SELECT id FROM library_recordings) AND d.status='ready' AND d.id=(SELECT id FROM diarization_runs
                    WHERE recording_id=d.recording_id AND status='ready' ORDER BY created DESC LIMIT 1)"""):
                    ids = [x[0] for x in db.execute("""SELECT speaker_id FROM speaker_assignments
                        WHERE diarization_run_id=? AND person_id IS NULL""",(run,))]
                    for group in groups(db,run,ids) if ids else []:
                        if group["suggestion"]:
                            reviews.append(dict(recording=key,run=run,speaker=group["speaker_id"],
                                                name=group["suggestion"]["name"],person=group["suggestion"]["id"]))
            return dict(items=list(items.values()),reviews=reviews,
                        relationships=dict(db.execute("SELECT person,label FROM relationships")))

    @app.post("/api/entries", dependencies=auth)
    def save(item: Entry):
        if not item.text.strip() or (item.kind=="memory" and item.state in ("completed","waiting")):
            raise HTTPException(400,"Check the title and review state.")
        with database() as db:
            if item.person and not db.execute("SELECT 1 FROM people WHERE id=?", (item.person,)).fetchone():
                raise HTTPException(400,"Select an existing person.")
            eid = item.id or uuid4().hex
            values = (item.text.strip(),item.state,item.priority,item.due.isoformat() if item.due else None,
                      item.owner,item.category,item.person,time.time(),eid,item.kind)
            if item.id:
                if not db.execute("""UPDATE entries SET text=?,state=?,priority=?,due=?,owner=?,category=?,
                    person=?,updated=? WHERE id=? AND kind=? AND updated=coalesce(?,updated)""",
                    (*values,item.updated)).rowcount:
                    if db.execute("SELECT 1 FROM entries WHERE id=? AND kind=?",(item.id,item.kind)).fetchone():
                        raise HTTPException(409,"This changed somewhere else. Refresh to see the latest version, then edit again.")
                    raise HTTPException(404)
            else:
                db.execute("""INSERT INTO entries(text,state,priority,due,owner,category,person,updated,id,kind)
                              VALUES(?,?,?,?,?,?,?,?,?,?)""",values)
            return {"id":eid}

    @app.post("/api/conversations/{cid}/metadata", dependencies=auth)
    def journal(cid: str, change: Journal):
        with database() as db:
            row = db.execute("SELECT parts FROM conversations WHERE active=1 AND id=?",(cid,)).fetchone()
            if not row:
                raise HTTPException(404,"This conversation changed. Refresh Journal.")
            part = json.loads(row[0])[0]
            title, marked = metadata(db,part)
            if change.title is not None:
                title = change.title.strip() or None
            if change.marked is not None:
                marked = change.marked
            db.execute("INSERT OR REPLACE INTO journal_meta VALUES(?,?,?)",(anchor(part),title,marked))
            return dict(title=title,marked=marked)

    @app.post("/api/people/{pid}/relationship", dependencies=auth)
    def relation(pid: str, data: Relationship):
        with database() as db:
            if not db.execute("SELECT 1 FROM people WHERE id=?",(pid,)).fetchone():
                raise HTTPException(404)
            db.execute("INSERT OR REPLACE INTO relationships VALUES(?,?)",(pid,data.label.strip()))
        return {"ok":True}

    @app.post("/api/devices/{key}/sync", dependencies=auth)
    def preference(key: str, mode: Literal["auto","bluetooth"]):
        with database() as db:
            if not db.execute("SELECT 1 FROM upload_keys WHERE id=? AND revoked IS NULL",(key,)).fetchone():
                raise HTTPException(404)
            db.execute("""INSERT INTO device_info(key_id,preference) VALUES(?,?)
                          ON CONFLICT(key_id) DO UPDATE SET preference=excluded.preference""",(key,mode))
        return {"preference":mode}

    @app.get("/api/preferences", dependencies=auth)
    def preferences():
        with database() as db:
            row = db.execute("SELECT value FROM preferences WHERE key='appearance'").fetchone()
            return {"appearance":row[0] if row else "system"}

    @app.post("/api/preferences", dependencies=auth)
    def appearance(mode: Literal["system","light","dark"]):
        with database() as db:
            db.execute("INSERT OR REPLACE INTO preferences VALUES('appearance',?)",(mode,))
            return {"appearance":mode}
