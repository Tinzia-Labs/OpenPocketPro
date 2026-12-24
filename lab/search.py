"""Local lexical retrieval. Documents and locators are independent of the ranking engine."""
from datetime import date, datetime
import hashlib
import json
import re

from fastapi import Depends, HTTPException
from pydantic import BaseModel, Field

from . import daily, organizer


def migrate(db):
    db.executescript("""
      CREATE VIRTUAL TABLE IF NOT EXISTS library_fts USING fts5(
        body, handle UNINDEXED, tokenize='unicode61 remove_diacritics 2');
      CREATE TABLE IF NOT EXISTS search_documents(
        handle TEXT PRIMARY KEY, version TEXT, kind TEXT, target TEXT, title TEXT,
        day TEXT, participants TEXT, recording TEXT, start REAL);
      CREATE TABLE IF NOT EXISTS search_dirty(id INTEGER PRIMARY KEY);
      INSERT OR IGNORE INTO search_dirty VALUES(1);
    """)
    for table in ("conversations","journal_meta","digests","entries","evidence","people",
                  "relationships","speaker_assignments","recordings"):
        for op in ("INSERT","UPDATE","DELETE"):
            db.execute(f"""CREATE TRIGGER IF NOT EXISTS search_{table}_{op} AFTER {op} ON {table}
                BEGIN INSERT INTO search_dirty SELECT 1 WHERE NOT EXISTS(SELECT 1 FROM search_dirty); END""")


def documents(db):
    people = dict(db.execute("SELECT id,name FROM people"))
    names = {name:pid for pid,name in people.items()}
    links, byday, seen = {}, {}, set()
    for cid,day,title,parts,summary,status in db.execute(
            "SELECT id,day,title,parts,summary,status FROM conversations WHERE active=1"):
        parts = json.loads(parts)
        title = organizer.metadata(db,parts[0])[0] or title
        ids = sorted({names[n] for p in parts for n in p["people"] if n in names})
        links[cid] = (day,ids)
        byday.setdefault(day,set()).update(ids)
        for i,p in enumerate(parts):
            seen.add(p["recording"])
            yield ("segment",cid+":"+str(i),cid,title,day,ids,p["recording"],p["start"],p["text"])
        first = parts[0]
        yield ("conversation",cid,cid,title,day,ids,first["recording"],first["start"],title)
        if status!="ready" or not summary:
            continue
        data = json.loads(summary)
        if data.get("summary"):
            yield ("summary",cid,cid,title,day,ids,first["recording"],first["start"],data["summary"])
        for field,items in data.items():
            if not isinstance(items,list):
                continue
            for i,item in enumerate(items):
                if not isinstance(item,dict):
                    continue
                text = " ".join(v for k,v in item.items() if isinstance(v,str) and k!="kind")
                refs = item.get("segment_ids") or []
                ref = str(refs[0]) if isinstance(refs,list) and refs else ""
                part = parts[int(ref[1:])-1] if re.fullmatch(r"S[1-9]\d{0,7}",ref) and int(ref[1:])<=len(parts) else None
                if text:
                    yield ("summary",f"{cid}:{field}:{i}",cid,title,day,ids,
                           part and part["recording"],part and part["start"],text)
    for r in db.execute("SELECT id,name,created,captured,transcript FROM library_recordings WHERE transcript IS NOT NULL"):
        if r[0] not in seen:
            day = r[3][:10] if r[3] else datetime.fromtimestamp(r[2],daily.ZONE).date().isoformat()
            yield ("recording",r[0],r[0],r[1],day,[],r[0],None,r[4])
    for day,overview in db.execute("SELECT day,overview FROM digests WHERE day NOT IN (SELECT day FROM digest_queue)"):
        yield ("digest",day,day,day,day,sorted(byday.get(day,[])),None,None,overview)
    for pid,name,created,label in db.execute("""SELECT p.id,p.name,p.created,r.label FROM people p
                                                LEFT JOIN relationships r ON p.id=r.person"""):
        days = [d for d,pids in byday.items() if pid in pids]
        for day in days or [datetime.fromtimestamp(created,daily.ZONE).date().isoformat()]:
            yield ("person",pid+day,pid,name,day,[pid],None,None,name+" "+(label or ""))
    sources = {}
    for eid,cid,recording,start in db.execute("SELECT entry,conversation,recording,start FROM evidence ORDER BY start"):
        if cid in links:
            sources.setdefault(eid,{}).setdefault(cid,(recording,start))
    for row in db.execute("""SELECT * FROM library_entries WHERE state!='dismissed'
                             AND (kind='task' OR state='accepted')"""):
        eid = row["id"]
        text = " ".join(filter(None,[row["text"],row["owner"],row["due"],people.get(row["person"])]))
        for cid,(recording,start) in sources.get(eid,{"":(None,None)}).items():
            day,ids = links.get(cid,(datetime.fromtimestamp(row["updated"],daily.ZONE).date().isoformat(),[]))
            if row["person"] in people:
                ids = sorted(set(ids+[row["person"]]))
            yield (row["kind"],eid+cid,eid,row["category"],day,ids,recording,start,text)


def sync(db):
    if not db.execute("SELECT 1 FROM search_dirty").fetchone():
        return
    db.execute("DELETE FROM search_dirty")
    old = {k:(i,v) for k,i,v in db.execute("SELECT handle,rowid,version FROM search_documents")}
    for kind,key,target,title,day,ids,recording,start,body in documents(db):
        handle = kind+":"+key
        meta = (kind,target,title,day,json.dumps(ids),recording,start)
        version = hashlib.sha256(json.dumps([meta,body]).encode()).hexdigest()
        rowid, prior = old.pop(handle,(None,None))
        if version==prior:
            continue
        if rowid:
            db.execute("DELETE FROM library_fts WHERE rowid=?",(rowid,))
        rowid = db.execute("INSERT OR REPLACE INTO search_documents VALUES(?,?,?,?,?,?,?,?,?)",
                           (handle,version,*meta)).lastrowid
        db.execute("INSERT INTO library_fts(rowid,body,handle) VALUES(?,?,?)",
                   (rowid,body.replace(chr(1),"").replace(chr(2),""),handle))
    for rowid,_ in old.values():
        db.execute("DELETE FROM library_fts WHERE rowid=?",(rowid,))
        db.execute("DELETE FROM search_documents WHERE rowid=?",(rowid,))


def match(q):
    tokens = re.findall(r'"([^"]+)"|([^\s"]+)',q)
    return " AND ".join('"'+(phrase or term)+'"'+('' if phrase else '*')
                        for phrase,term in tokens if re.search(r'\w',phrase or term))


class Query(BaseModel):
    q: str = Field(max_length=300)
    after: date | None = None
    before: date | None = None
    participant: str = ""
    offset: int = Field(0,ge=0)


def register(app,database,owner):
    @app.post("/api/search",dependencies=[Depends(owner)])
    def search(query: Query):
        expression = match(query.q)
        if not expression:
            return {"results":[],"more":False}
        if query.after and query.before and query.before<query.after:
            raise HTTPException(400,"End date precedes start date.")
        with database() as db:
            daily.rebuild(db)
            organizer.harvest(db)
            sync(db)
            rows = db.execute("""SELECT kind,target,title,day,recording,start,
                    snippet(library_fts,0,char(1),char(2),'…',24) AS snippet
                FROM library_fts JOIN search_documents d ON d.rowid=library_fts.rowid
                WHERE library_fts MATCH ? AND day BETWEEN ? AND ?
                AND (?='' OR EXISTS (SELECT 1 FROM json_each(d.participants) WHERE value=?))
                ORDER BY rank,day DESC,d.rowid LIMIT 41 OFFSET ?""",
                (expression,str(query.after or date.min),str(query.before or date.max),
                 query.participant,query.participant,query.offset)).fetchall()
            return {"results":[dict(r) for r in rows[:40]],"more":len(rows)>40}
