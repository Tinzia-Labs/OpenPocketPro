"""Conversation index. All edits are boundaries in original recording time."""
import hashlib
import json
import os
import re
import time
from collections import defaultdict
from datetime import datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

from . import organizer, recovery
from fastapi import Depends, HTTPException

ZONE = ZoneInfo(os.getenv("POCKET_TIMEZONE", "America/Chicago"))


def captured(name):
    stem = Path(name).stem
    for pattern, fmt in [(r"PH\d{12}", "PH%y%m%d%H%M%S"), (r"\d{14}", "%Y%m%d%H%M%S")]:
        if re.fullmatch(pattern, stem, re.I):
            try:
                return datetime.strptime(stem.upper(), fmt).isoformat()
            except ValueError:
                pass


def migrate(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS boundaries (
            recording TEXT, at REAL, split INTEGER NOT NULL, PRIMARY KEY(recording,at));
        CREATE TABLE IF NOT EXISTS conversations (
            id TEXT PRIMARY KEY, day TEXT, start TEXT, title TEXT, parts TEXT,
            summary TEXT, status TEXT, error TEXT, active INTEGER, attempts INTEGER DEFAULT 0,
            retry_at REAL DEFAULT 0, model TEXT, mode TEXT);
        CREATE INDEX IF NOT EXISTS daily_active ON conversations(active, start);
        CREATE TABLE IF NOT EXISTS preferences (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE IF NOT EXISTS digests (
            day TEXT PRIMARY KEY, version TEXT, overview TEXT, model TEXT, created REAL);
        CREATE TABLE IF NOT EXISTS digest_queue (
            day TEXT PRIMARY KEY, retry_at REAL DEFAULT 0, error TEXT);
        CREATE TRIGGER IF NOT EXISTS changed_summary AFTER UPDATE OF status ON conversations
            WHEN NEW.active=1 BEGIN
            INSERT OR IGNORE INTO digest_queue(day) VALUES(NEW.day); END;
        CREATE TABLE IF NOT EXISTS daily_dirty (id INTEGER PRIMARY KEY);
        INSERT OR IGNORE INTO daily_dirty VALUES(1);
        UPDATE conversations SET status='queued' WHERE status='running';
        UPDATE diarization_runs SET status='failed',error='Interrupted' WHERE status='running';
    """)
    for table, columns in [("speaker_assignments", {"sample_id":"TEXT"}),
                           ("gateway_reports", {"battery":"INTEGER", "pending":"INTEGER",
                             "device_seen":"REAL", "transport":"TEXT"}),
                           ("recordings", {"job":"TEXT DEFAULT 'all'", "selected_stt":"TEXT",
                                            "selected_llm":"TEXT"})]:
        existing = {row[1] for row in db.execute(f"PRAGMA table_info({table})")}
        for column, kind in columns.items():
            if column not in existing:
                db.execute(f"ALTER TABLE {table} ADD COLUMN {column} {kind}")
    db.execute("""UPDATE speaker_assignments SET sample_id=(SELECT id FROM person_samples ps
        WHERE ps.diarization_run_id=speaker_assignments.diarization_run_id AND
        ps.speaker_id=speaker_assignments.speaker_id) WHERE sample_id IS NULL AND person_id IS NOT NULL""")
    for table in ("recordings", "speaker_assignments", "people", "boundaries", "diarization_runs"):
        for event in ("INSERT","UPDATE","DELETE"):
            db.execute(f"""CREATE TRIGGER IF NOT EXISTS dirty_{table}_{event} AFTER {event} ON {table}
                BEGIN INSERT OR IGNORE INTO daily_dirty VALUES(1); END""")
    for row in db.execute("SELECT id,name FROM recordings WHERE captured IS NULL"):
        stamp = captured(row["name"])
        if stamp:
            db.execute("UPDATE recordings SET captured=? WHERE id=?", (stamp,row["id"]))


def transcript_source(db, latest):
    seen = set()
    while latest and latest not in seen:
        seen.add(latest)
        if db.execute("SELECT 1 FROM transcript_segments WHERE run_id=? LIMIT 1", (latest,)).fetchone():
            return latest
        parent = db.execute("SELECT source_transcription_run_id FROM processing_runs WHERE id=?",
                            (latest,)).fetchone()
        latest = parent[0] if parent else None


def local_parts(db):
    for rec in db.execute("SELECT * FROM library_recordings WHERE latest_run_id IS NOT NULL"):
        key = rec["id"]
        base = (datetime.fromisoformat(rec["captured"]).replace(tzinfo=ZONE) if rec["captured"]
                else datetime.fromtimestamp(rec["created"], ZONE))
        source = transcript_source(db, rec["latest_run_id"])
        turns = db.execute("""SELECT id FROM diarization_runs WHERE recording_id=?
            AND status='ready' ORDER BY created DESC LIMIT 1""",(key,)).fetchone()
        names = {a[0]:a[1] for a in db.execute("""SELECT a.speaker_id,p.name FROM speaker_assignments a
            JOIN people p ON p.id=a.person_id WHERE diarization_run_id=?""",(turns[0],))} if turns else {}
        segments = list(db.execute("""SELECT start,end,text,speaker_ids_json,uncertain FROM
            transcript_segments WHERE run_id=? ORDER BY ordinal""",(source,)))
        if not segments and rec["transcript"]:
            segments = [(0,rec["audio_duration"],rec["transcript"],"[]",0)]
        edits = {}
        for at, split in db.execute("SELECT at,split FROM boundaries WHERE recording=?", (key,)):
            if segments:
                closest = min(range(len(segments)), key=lambda i: abs(segments[i][0]-at))
                edits[closest] = split
        for i,(start,end,body,ids,uncertain) in enumerate(segments):
            moment = datetime.fromtimestamp(base.timestamp()+start, ZONE)
            yield dict(source=source,ordinal=i,recording=key, file=rec["name"], start=start, end=end, text=body,
                       local=moment.isoformat(), epoch=moment.timestamp(), uncertain=uncertain,
                       edit=edits.get(i), speakers=[names.get(s, f"Speaker {int(s.split('_')[-1])+1}")
                       for s in json.loads(ids)], people=sorted({names[s] for s in json.loads(ids) if s in names}),
                       mode=rec["summary_mode"], model=rec["selected_llm"] or os.getenv("LLM_MODEL","qwen3:14b"))


def boundary(a, b):
    if a["local"][:10] != b["local"][:10]:
        return True
    if b["edit"] is not None:
        return bool(b["edit"])
    if a["end"] is None:
        return True
    gap = b["epoch"] - a["epoch"] - (a["end"] - a["start"])
    if gap >= 90 or (a["recording"] != b["recording"] and gap < -2):
        return True
    restart = re.search(r"^(hello|hi there|good (morning|evening)|next (topic|item)|moving on)\b",
                        b["text"].strip(), re.I)
    goodbye = re.search(r"\b(bye|see you|talk later|take care)\W*$", a["text"], re.I)
    changed = a["people"] and b["people"] and set(a["people"]).isdisjoint(b["people"])
    return gap >= 12 and bool(restart or goodbye or changed)


def rebuild(db):
    if not db.execute("SELECT 1 FROM daily_dirty").fetchone():
        return
    db.execute("DELETE FROM daily_dirty")
    parts = sorted(local_parts(db), key=lambda p:(p["epoch"],p["recording"],p["start"]))
    groups = []
    for part in parts:
        if not groups or boundary(groups[-1][-1], part):
            groups.append([])
        groups[-1].append(part)
    db.execute("UPDATE conversations SET active=0 WHERE active=1")
    db.executemany("INSERT OR IGNORE INTO digest_queue(day) VALUES(?)",
                   [(day,) for day in {group[0]["local"][:10] for group in groups}])
    for group in groups:
        first = group[0]
        fingerprint = [(p["recording"],p["start"],p["end"],p["text"],p["mode"],p["model"]) for p in group]
        cid = hashlib.sha256(json.dumps(fingerprint).encode()).hexdigest()[:32]
        title = " ".join(" ".join(p["text"] for p in group).split()[:10])[:90] or "Unclear speech"
        db.execute("""INSERT INTO conversations(id,day,start,title,parts,status,active,model,mode)
            VALUES(?,?,?,?,?,'queued',1,?,?) ON CONFLICT(id) DO UPDATE SET
            active=1,parts=excluded.parts,day=excluded.day,start=excluded.start""",
            (cid,first["local"][:10], first["local"],title,json.dumps(group),first["model"],first["mode"]))


def load(db, cid):
    rebuild(db)
    row = db.execute("SELECT * FROM conversations WHERE id=? AND active=1",(cid,)).fetchone()
    if not row:
        raise HTTPException(404, "Conversation changed. Return to the timeline.")
    data = dict(row)
    data["parts"] = json.loads(data["parts"])
    title, data["marked"] = organizer.metadata(db,data["parts"][0])
    data["title"] = title or data["title"]
    previous = db.execute("""SELECT id FROM conversations WHERE day=? AND active=1
       AND (julianday(start),id)<(julianday(?),?) ORDER BY julianday(start) DESC,id DESC LIMIT 1""",
       (data["day"],data["start"],cid)).fetchone()
    data["previous"] = previous[0] if previous else None
    for part in data["parts"]:
        part["translations"] = dict(db.execute("SELECT language,translation FROM translations WHERE source=? AND ordinal=?",
                                                (part.get("source"),part.get("ordinal"))))
    data["summary"] = json.loads(data["summary"] or "{}")
    return data


async def process(database, summarize):
    with database() as db:
        rebuild(db)
        row = db.execute("""SELECT * FROM conversations WHERE active=1 AND status='queued'
            AND retry_at<=? ORDER BY start LIMIT 1""", (time.time(),)).fetchone()
        if not row:
            return False
        cid = row["id"]
        db.execute("UPDATE conversations SET status='running' WHERE id=?", (cid,))
    try:
        parts = json.loads(row["parts"])
        raw = await summarize("", row["mode"], parts, model=row["model"])
        data = json.loads(raw)
        if not data.get("summary","").strip() or data["summary"].lstrip().startswith("{"):
            raise ValueError("Invalid summary")
        title = data.get("conversation_title")
        if not isinstance(title,str) or not title.strip():
            try:
                title = json.loads(await summarize(data["summary"],model=row["model"],title_only=True))["summary"]
            except Exception:
                title = ""
            if not title.strip() or len(title.split())>15:
                title = " ".join(data["summary"].split()[:9]) or "Unclear speech"
        data["conversation_title"] = title.strip()[:120]
        for field,items in list(data.items()):
            if isinstance(items,list):
                data[field] = [item for item in items if isinstance(item,dict)
                    and isinstance(item.get("segment_ids"),list) and item["segment_ids"]
                    and all(isinstance(ref,str) and re.fullmatch(r"S[1-9]\d*",ref) and
                            int(ref[1:])<=len(parts) for ref in item["segment_ids"])]
        with database() as db:
            db.execute("""UPDATE conversations SET status='ready',title=?,summary=?,error=NULL
                WHERE id=?""",(title.strip()[:120],json.dumps(data),cid))
    except Exception as exc:
        with database() as db:
            db.execute("""UPDATE conversations SET status=CASE WHEN attempts>=2 THEN 'failed' ELSE 'queued' END,
                attempts=attempts+1,error=?,retry_at=? WHERE id=?""",
                (recovery.error_code(exc),time.time()+30,cid))
    return True




def collect_digest(db, day):
    rows = db.execute("""SELECT id,title,summary,status FROM conversations WHERE day=? AND active=1
                         ORDER BY julianday(start),id""",(day,)).fetchall()
    if not rows or any(r["status"]!="ready" for r in rows):
        return None,None
    sources = [(r["id"], r["title"], json.loads(r["summary"])["summary"]) for r in rows]
    return hashlib.sha256(json.dumps(sources).encode()).hexdigest(), sources


async def digest_one(database, summarize):
    with database() as db:
        row = db.execute("""SELECT day FROM digest_queue WHERE retry_at<=?
            AND NOT EXISTS(SELECT 1 FROM conversations c WHERE c.active=1 AND c.day=digest_queue.day
                           AND c.status!='ready') ORDER BY day DESC LIMIT 1""",(time.time(),)).fetchone()
        if not row:
            return False
        day = row[0]
        version,sources = collect_digest(db, day)
        if not sources or db.execute("SELECT 1 FROM digests WHERE day=? AND version=?",(day,version)).fetchone():
            db.execute("DELETE FROM digest_queue WHERE day=?",(day,))
            return True
        model = choices(db)["llm"]
    try:
        notes = [title+" — "+summary for _,title,summary in sources] if len(sources)>1 else [sources[0][2]]
        # Bound each call and combine in chronological order on long days.
        while len(notes)>1:
            reduced = []
            for i in range(0,len(notes),8):
                batch = [n[:1600] for n in notes[i:i+8]]
                raw = await summarize(json.dumps(batch,ensure_ascii=False), model=model, digest=True)
                brief = json.loads(raw)["summary"].strip()
                if not brief or brief.startswith("{"):
                    raise ValueError("Empty digest")
                reduced.append(brief)
            notes = reduced
        with database() as db:
            if collect_digest(db,day)[0]==version:
                db.execute("INSERT OR REPLACE INTO digests VALUES(?,?,?,?,?)",
                           (day,version,notes[0],model,time.time()))
                db.execute("DELETE FROM digest_queue WHERE day=?",(day,))
    except Exception as exc:
        with database() as db:
            db.execute("UPDATE digest_queue SET error=?,retry_at=? WHERE day=?",
                       (type(exc).__name__,time.time()+300,day))
    return True



def carry_reviews(db, recording, new_run):
    """Match reviewed voice groups by audio coverage. Never transfer by model slot number."""
    prior = db.execute("""SELECT id FROM diarization_runs WHERE recording_id=? AND status='ready'
                           ORDER BY created DESC LIMIT 1""",(recording,)).fetchone()
    if not prior:
        return
    old = list(db.execute("""SELECT t.start,t.end,t.speaker_id,a.person_id,a.dismissed_person_ids_json,a.sample_id
        FROM diarization_turns t JOIN speaker_assignments a USING(diarization_run_id,speaker_id)
        WHERE t.diarization_run_id=? AND t.overlap=0""",(prior[0],)))
    groups = defaultdict(list)
    for start,end,speaker in db.execute("""SELECT start,end,speaker_id FROM diarization_turns
            WHERE diarization_run_id=? AND overlap=0""",(new_run,)):
        groups[speaker].append((start,end))
    for speaker, spans in groups.items():
        matched = defaultdict(float)
        dismissed = set()
        samples = set()
        for start,end in spans:
            for left,right,_,person,excluded,sample in old:
                extent = min(end,right)-max(start,left)
                if extent > 0:
                    matched[person] += extent
                    samples.add(sample)
                    dismissed.update(json.loads(excluded))
        if not matched:
            continue
        who = max(matched,key=matched.get)
        if len(matched)>1 or matched[who] < .85 * sum(end-start for start,end in spans):
            who = None
        db.execute("""UPDATE speaker_assignments SET person_id=?,sample_id=?,dismissed_person_ids_json=?
                      WHERE diarization_run_id=? AND speaker_id=?""",
                   (who,next(iter(samples)) if who and len(samples)==1 else None,json.dumps(sorted(dismissed)),new_run,speaker))


def choices(db):
    options = {}
    for kind,default,allowed in (("stt",os.getenv("STT_MODEL","large-v3-turbo"),"large-v3,large-v3-turbo"),
                                 ("llm",os.getenv("LLM_MODEL","qwen3:14b"),os.getenv("POCKET_LOCAL_MODELS",""))):
        values = list(dict.fromkeys([default]+[v.strip() for v in allowed.split(",") if v.strip()]))
        selected = db.execute("SELECT value FROM preferences WHERE key=?", (kind,)).fetchone()
        options[kind] = selected[0] if selected and selected[0] in values else default
        options[kind+"_choices"] = values
    return options


def register(app, database, owner):
    protected = [Depends(owner)]

    @app.get("/api/timeline", dependencies=protected)
    def timeline(q: str="", offset: int=0, date: str="", marked: bool=False, participant: str=""):
        with database() as db:
            rebuild(db)
            days = {}
            query = q.strip().casefold()
            for row in db.execute("""SELECT * FROM conversations WHERE active=1
                    ORDER BY day DESC, julianday(start),id"""):
                parts = json.loads(row["parts"])
                custom, saved = organizer.metadata(db,parts[0])
                title = custom or row["title"]
                summary = json.loads(row["summary"] or "{}")
                names = sorted({name for part in parts for name in part["people"]})
                content = " ".join([title,json.dumps(summary,ensure_ascii=False),*names,
                                    *(p["file"]+" "+p["text"] for p in parts)])
                day = days.setdefault(row["day"],dict(date=row["day"],items=[],digest=[],actions=[],pending=0))
                previous = day.get("last")
                day["last"] = row["id"]
                if row["status"]=="ready":
                    day["digest"].append(dict(id=row["id"],title=title,text=summary["summary"]))
                    for field,prop in (("decisions","decision"),("commitments","commitment"),("action_items","action")):
                        for item in summary.get(field) or []:
                            if isinstance(item,dict) and item.get(prop):
                                day["actions"].append(dict(id=row["id"],kind=field,text=item[prop],
                                                           owner=item.get("owner"),due=item.get("due")))
                else:
                    day["pending"] += 1
                if (query in content.casefold() and (not date or date==row["day"]) and (not marked or saved)
                        and (not participant or participant in names)):
                    duration = None
                    if all(p["end"] is not None for p in parts):
                        duration = max(p["epoch"] + p["end"] - p["start"] for p in parts) - parts[0]["epoch"]
                    day["items"].append(dict(id=row["id"],start=row["start"],title=title,marked=saved,
                        duration=duration,
                        people=names,status=row["status"],previous=previous,summary=summary.get("summary",""),
                        files=len({p["recording"] for p in parts})))
            for digest in db.execute("""SELECT day,overview FROM digests
                    WHERE day NOT IN (SELECT day FROM digest_queue)"""):
                if digest[0] in days:
                    days[digest[0]]["overview"] = digest[1]
            results = [day for day in days.values() if day["items"]]
            start = max(0,offset)
            return dict(timezone=str(ZONE),
                        trash_revision=db.execute("SELECT revision FROM trash_state WHERE id=1").fetchone()[0],
                        days=results[start:start+7], more=len(results)>start+7,
                        processing=db.execute("SELECT count(*) FROM library_recordings WHERE status!='ready'").fetchone()[0])

    @app.get("/api/conversations/{cid}", dependencies=protected)
    def conversation(cid: str):
        with database() as db:
            return load(db,cid)

    @app.post("/api/conversations/{cid}/edit", dependencies=protected)
    def edit(cid: str, action: str, index: int=0, previous: str=""):
        with database() as db:
            db.execute("BEGIN IMMEDIATE")
            entry = load(db,cid)
            parts = entry["parts"]
            if action=="merge":
                ids = [r[0] for r in db.execute("""SELECT id FROM conversations WHERE active=1
                    AND day=? ORDER BY julianday(start),id""",(entry["day"],))]
                position = ids.index(cid)
                if position==0 or ids[position-1]!=previous or index!=0:
                    raise HTTPException(409,"Refresh the timeline before merging.")
            elif action=="split":
                if not 0<index<len(parts):
                    raise HTTPException(400,"Select a later transcript segment.")
            elif action=="summary":
                if entry["status"]=="running":
                    raise HTTPException(409,"Summary already running.")
                db.execute("""UPDATE conversations SET status='queued',attempts=0,retry_at=0,error=NULL,
                            model=? WHERE id=?""",(choices(db)["llm"],cid))
                return {"id":cid}
            else:
                raise HTTPException(400,"Unknown action")
            p = parts[index]
            db.execute("INSERT OR REPLACE INTO boundaries VALUES(?,?,?)",
                       (p["recording"],p["start"],int(action=="split")))
            rebuild(db)
            return {"ok":True}

    @app.get("/api/processing", dependencies=protected)
    def dashboard():
        with database() as db:
            rebuild(db)
            rows = db.execute("""SELECT r.id,r.name,r.status,r.error,r.attempts,r.retry_at,r.audio_duration,
                r.speech_duration,r.job,r.summary_mode,length(r.transcript)>0 AS has_transcript,p.stt_model,p.llm_model,p.stt_metrics,
                d.status AS speakers,d.error AS speaker_error,d.model_id AS diarizer,
                json_extract(d.metrics_json,'$.embedding_error') AS embedding_error
                FROM library_recordings r LEFT JOIN processing_runs p ON p.id=r.latest_run_id
                LEFT JOIN diarization_runs d ON d.id=(SELECT id FROM diarization_runs
                WHERE recording_id=r.id ORDER BY created DESC LIMIT 1)
                ORDER BY r.status='ready',r.created DESC""")
            records = []
            for row in rows:
                record = dict(row)
                record["has_transcript"]=bool(record["has_transcript"])
                record["diagnostic"],record["retry_target"] = recovery.diagnostic(
                    row["status"],row["error"],row["stt_metrics"],record["has_transcript"])
                records.append(record)
            return dict(digests=[dict(r) for r in db.execute("SELECT * FROM digest_queue")],
                models=choices(db),recordings=records,
                conversations=[dict(r) for r in db.execute("""SELECT id,title,status,error,model,attempts,retry_at FROM
                    conversations WHERE active=1 AND status!='ready' ORDER BY start DESC""")],
                gateways=[dict(r) for r in db.execute("""SELECT k.id,k.name,d.firmware,d.used_mb,d.total_mb,d.preference,d.applied,g.updated,g.last_sync,g.battery,
                    g.pending,g.transport,g.device_seen,g.failures,g.last_error,g.status
                    FROM upload_keys k LEFT JOIN device_info d ON d.key_id=k.id LEFT JOIN gateway_reports g ON g.upload_key_id=k.id
                    WHERE k.revoked IS NULL ORDER BY g.updated DESC""")])

    @app.post("/api/processing/models", dependencies=protected)
    def models(stt: str, llm: str):
        with database() as db:
            config = choices(db)
            for kind,value in (("stt",stt),("llm",llm)):
                if value not in config[kind+"_choices"]:
                    raise HTTPException(400,"Select a configured local model.")
                db.execute("INSERT OR REPLACE INTO preferences VALUES(?,?)",(kind,value))
            return choices(db)


def align(db, recording, source):
    turns = list(db.execute("""SELECT start,end,speaker_id FROM diarization_turns
        WHERE diarization_run_id=(SELECT id FROM diarization_runs
        WHERE recording_id=? AND status='ready' ORDER BY created DESC LIMIT 1)
        ORDER BY start""",(recording,)))
    if not turns:
        return
    cursor = 0
    for ordinal,start,end in db.execute("""SELECT ordinal,start,end FROM transcript_segments
                                           WHERE run_id=? ORDER BY start""",(source,)):
        while cursor<len(turns) and turns[cursor][1]<=start:
            cursor += 1
        lengths = defaultdict(float)
        for index in range(cursor,len(turns)):
            left,right,speaker = turns[index]
            if left>=end:
                break
            lengths[speaker] += max(0,min(right,end)-max(left,start))
        ids = [s for s in sorted(lengths,key=lengths.get,reverse=True)
               if lengths[s]>=min(.12,max(.04,(end-start)*.1))]
        db.execute("""UPDATE transcript_segments SET speaker_id=?,speaker_ids_json=?
                      WHERE run_id=? AND ordinal=?""",(ids[0] if ids else None,json.dumps(ids),source,ordinal))
