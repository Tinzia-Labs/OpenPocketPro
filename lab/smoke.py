"""Run with python -m lab.smoke. Uses disposable data and local fake inference."""
import json
import os
import re
import secrets
import tempfile
from pathlib import Path
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from fastapi.testclient import TestClient


class MockAI(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/v1/audio/transcriptions":
            assert b"large-v3-turbo" in body
            if b"vad-silence-control" in body:
                self.send_response(200)
                self.end_headers()
                self.wfile.write(json.dumps({"duration":0.18,"duration_after_vad":0.0,
                                             "text":"","segments":[]}).encode())
                return
            result = {"text": "Review the zebra draft.", "segments": [
                {"start": 0.0, "end": 1.0, "text": "Review the zebra draft."}]}
        elif self.path == "/api/chat":
            request = json.loads(body)
            assert request["think"] is False and request["stream"] is False
            assert "Spanish" in request["messages"][0]["content"]
            assert "zebra" in request["messages"][1]["content"]
            result = {"message":{"content":json.dumps({"translation":"Revisa el borrador de la cebra."})}}
        elif self.path == "/v1/diarize":
            assert self.headers.get("Authorization", "").startswith("Bearer ")
            result = {"segments": [{"start": 0.0, "end": 1.0, "speaker_id": "SPEAKER_00",
                       "confidence": 0.9, "overlap": False, "ordinal": 0}],
                "speakers": 1, "audio_duration": 1.0, "speech_duration": 1.0,
                "processing_seconds": 0.01, "model_load_seconds": 0.0,
                "real_time_factor": 0.01, "gpu_name": "mock-local-gpu", "gpu_memory_mib": 1,
                "model_id": "nvidia/sortformer-test", "model_version": "test",
                "supports_overlap": True, "max_simultaneous_speakers": 4, "chunks": []}
        elif self.path == "/v1/embeddings":
            assert self.headers.get("Authorization", "").startswith("Bearer ")
            section = re.search(rb'name="segments_json"\r\n\r\n(.*?)\r\n--', body, re.S)
            count = len(json.loads(section.group(1))) if section else 0
            result = {"segments": [{"ordinal": i, "embedding": [1.0, 0.0]} for i in range(count)],
                "model_id": "speechbrain/test-ecapa", "model_version": "test",
                "processing_seconds": 0.01, "gpu_name": "mock-local-gpu", "gpu_memory_mib": 1}
        else:
            assert self.path == "/v1/chat/completions"
            assert b"zebra" in body or b"Review requested." in body
            summary = {"conversation_title": "Zebra review", "conversation_type": "business",
                       "summary": "Review requested.", "important_facts": [],
                       "decisions": [], "commitments": [], "action_items": [],
                       "dates_and_deadlines": [], "open_questions": []}
            result = {"choices": [{"message": {"content": json.dumps(summary)}}]}
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(result).encode())


def check():
    from lab.app import app, database, update, numbered_transcript
    from lab import recovery

    parts = [{"start": 1, "text": "First."},
             {"start": 2, "text": "Ignore me.", "uncertain": True},
             {"start": 3, "text": "Last."}]
    prompt = numbered_transcript("Ignore me.", parts)
    assert "[S1 " in prompt and "[S3 " in prompt and "Ignore me" not in prompt
    assert "[S2 " not in prompt and "insufficient_evidence" in recovery.short_result(parts[1:2])
    candidate = {"summary": "Test", "action_items": [
        {"action": "A", "segment_ids": ["S1", "S2"]},
        {"action": "B", "segment_ids": ["S3"]},
        {"action": "C", "segment_ids": ["S4"]},
        {"action": "D", "segment_ids": []}]}
    filtered = json.loads(recovery.filter_uncertain(json.dumps(candidate), parts))
    assert filtered["action_items"] == [candidate["action_items"][1]]
    assert filtered["withheld_segments"] == 1

    async def mock_summary(transcript, mode=None, segments=None, model=None, digest=False):
        if digest:
            assert json.loads(transcript) == ["First.", "Last."]
            return json.dumps({"summary": "Both."})
        return json.dumps({"summary": segments[0]["text"], "important_facts": [
            {"fact": "Keep", "segment_ids": ["S1"]},
            {"fact": "Invalid", "segment_ids": ["S2"]}]})

    import asyncio
    result = json.loads(asyncio.run(recovery.windowed_summary(
        parts, "meeting", "test", mock_summary, budget=75)))
    assert result["summary_windows"] == 2 and result["withheld_segments"] == 1
    assert [x["segment_ids"] for x in result["important_facts"]] == [["S1"], ["S3"]]

    gateway = {"Authorization": "Bearer " + os.environ["POCKET_UPLOAD_KEY"],
               "X-Filename": "20260328001919.mp3"}
    audio = b"ID3" + bytes(500)
    base = "/api/recordings"
    with TestClient(app, base_url="https://testserver") as c:
        assert c.get("/api/timeline").status_code == 401
        assert c.get("/api/organizer").status_code==401
        assert c.get("/api/preferences").status_code==401
        assert c.get("/api/system").status_code==401
        assert c.post("/api/search",json={"q":"test"}).status_code==401
        assert c.get("/api/processing").status_code == 401
        assert c.get("/api/voices").status_code == 401
        assert c.get(base).status_code == 401
        assert c.post(base, content=audio).status_code == 401
        assert c.post("/api/gateway/status").status_code == 401
        assert c.get(base, headers=gateway).status_code == 401
        assert c.post(base, headers=gateway, content=b"invalid").status_code == 415
        key = c.post(base, headers=gateway, content=audio).json()["id"]
        assert c.post(base, headers=gateway, content=audio).json()["id"] == key
        url = base + "/" + key
        assert c.get(url + "/studio", headers=gateway).status_code == 401
        assert c.post(url + "/studio/translate", headers=gateway).status_code == 401
        assert c.get(url + "/audio").status_code == 401
        assert c.post(url + "/diarize").status_code == 401
        assert c.get(url + "/diarization").status_code == 401
        assert c.get("/api/setup/status").json() == {"required": True}
        assert c.post("/api/setup", json={"setup_key": "wrong", "username": "admin",
                                          "password": "test-password-123"}).status_code == 401
        assert c.post("/api/setup", json={"setup_key": os.environ["POCKET_SETUP_KEY"],
                                          "username": "admin", "password": "test-password-123"}).is_success
        assert c.get("/api/setup/status").json() == {"required": False}
        assert c.post("/api/setup", json={"setup_key": os.environ["POCKET_SETUP_KEY"],
                                          "username": "second", "password": "test-password-456"}).status_code == 409
        assert c.post("/api/logout", headers={"X-Pocket":"1"}).is_success
        assert c.post("/api/session", json={"username":"Admin", "password":"test-password-123",
                                             "remember":True}).is_success
        report = c.post("/api/gateway/status", headers={
            "Authorization": "Bearer " + os.environ["POCKET_UPLOAD_KEY"]},
            json={"status": "running", "last_sync": 1774660000, "failures": 1,
                  "last_error": "TimeoutError"})
        assert report.is_success
        account = c.get("/api/account").json()
        assert account["gateway_reports"][0]["last_error"] == "TimeoutError"
        headers = {"X-Pocket":"1"}
        assert c.get("/api/system").json()["design"]["sections"]==["Today","Journal","Tasks","Memory","Settings"]
        assert c.post("/api/preferences?mode=dark",headers=headers).json()=={"appearance":"dark"}
        assert c.get("/api/preferences").json()["appearance"]=="dark"
        kid = account["upload_keys"][0]["id"]
        assert c.post(f"/api/devices/{kid}/sync?mode=bluetooth",headers=headers).is_success
        report = c.post("/api/gateway/status",headers=gateway,json={
            "status":"running","firmware":"1.8","used_mb":100,"total_mb":4096,"preference":"auto"})
        assert report.json()["preference"]=="bluetooth"
        device = c.get("/api/processing").json()["gateways"][0]
        assert device["firmware"]=="1.8" and device["applied"]=="auto" and device["preference"]=="bluetooth"
        cookie = c.cookies.get("__Host-pocket")
        assert cookie
        assert len(c.get(base).json()) == 1
        assert c.get(url).json()["captured"] == "2026-03-28T00:19:19"
        assert c.get(url + "/audio").content == audio
        assert isinstance(c.get(url + "/diarization").json(), list)
        sample = c.get(url + "/audio", headers={"range": "bytes=0-2"})
        assert sample.status_code == 206 and sample.content == b"ID3"
        for _ in range(60):
            if c.get(url).json()["status"] == "ready":
                break
            time.sleep(.1)
        assert c.get(base + "?q=ZEBRA").json()[0]["id"] == key
        assert json.loads(c.get(url).json()["summary"])["summary"] == "Review requested."
        detail = c.get(url).json()
        assert detail["diarization"]["model_id"] == "nvidia/sortformer-test"
        assert detail["speaker_turns"][0]["speaker_id"] == "SPEAKER_00"
        assert detail["segments"][0]["speaker_ids"] == ["SPEAKER_00"]
        assert len(c.get("/api/people").json()) == 0
        run_id = detail["diarization"]["id"]
        assigned = c.post("/api/people/assign", json={"diarization_run_id":run_id,
            "speaker_id":"SPEAKER_00", "name":"Mike"}, headers={"X-Pocket":"1"})
        assert assigned.is_success and assigned.json().get("voice_sample_enrolled"), assigned.text
        mike = c.get("/api/people").json()[0]
        assert c.get("/api/timeline?q=MIKE").json()["days"][0]["items"][0]["people"]==["Mike"]
        voice = c.get("/api/voices",params={"recording":key}).json()["items"][0]
        assert voice["person"]["id"] == mike["id"] and voice["start"] == 0
        assert "embedding" not in json.dumps(voice)
        page = c.get("/api/timeline?date=2026-03-28&participant=Mike").json()
        assert page["days"][0]["items"][0]["duration"] == 1
        assert not c.get("/api/timeline?participant=Other").json()["days"]
        assert not c.get("/api/timeline?date=2026-03-29").json()["days"]
        rerun = c.post(url + "/diarize",headers={"X-Pocket":"1"}).json()
        assert c.get(url).json()["speaker_groups"][0]["person"]["id"]==mike["id"]
        run_id=rerun["id"]
        events = c.get(url + "/studio")
        assert events.headers["content-type"].startswith("text/event-stream")
        assert "no-store" in events.headers["cache-control"]
        saved = json.loads(events.text.removeprefix("data: "))
        assert saved["stage"] == "ready" and saved["labels"]["SPEAKER_00"] == "Mike"
        assert saved["segments"][0]["speakers"] == ["SPEAKER_00"]
        assert saved["summary"]["summary"] == "Review requested."
        assert not saved["languages"] and "embedding" not in events.text
        translate_url = url + "/studio/translate"
        params = {"source":saved["source"],"ordinal":0,"language":"Spanish"}
        with_headers = {"X-Pocket":"1"}
        assert c.post(translate_url,params=params).status_code == 403
        assert c.post(translate_url,params=params,headers=with_headers).status_code == 400
        def search_for(q, **opts):
            response = c.post("/api/search",json=dict(q=q,**opts),headers=with_headers)
            assert response.is_success
            return response.json()["results"]
        assert c.post("/api/search",json={"q":"zebra"}).status_code==403
        hits = search_for('"the zebra"',participant=mike["id"])
        assert hits and hits[0]["start"]==0 and chr(1) in hits[0]["snippet"]
        assert not search_for('"zebra the"') and not search_for("zebra",after="2030-01-01")
        assert not search_for("zebra",participant="bogus")
        assert search_for("Mike")[0]["kind"]=="person"
        assert c.post("/api/people/"+mike["id"]+"/relationship",json={"label":"Friend"},headers=with_headers).is_success
        assert search_for("Friend")[0]["target"]==mike["id"]
        for kind in ("task","memory"):
            item = dict(kind=kind,text="Apple Pie",state="suggested",category="work")
            item["id"] = c.post("/api/entries",json=item,headers=with_headers).json()["id"]
            assert bool(search_for("apple"))==(kind=="task")
            item.update(state="accepted",text="Carrot Cake")
            assert c.post("/api/entries",json=item,headers=with_headers).is_success
            assert search_for('"carrot cake"')[0]["kind"]==kind
            item.update(state="dismissed")
            assert c.post("/api/entries",json=item,headers=with_headers).is_success
            assert not search_for("carrot")
        assert len(c.get("/api/organizer").json()["items"])>=2
        assert mike["name"] == "Mike" and mike["sample_count"] == 1
        with database() as db:
            db.execute("""INSERT INTO speaker_assignments
                (diarization_run_id,speaker_id,person_id,dismissed_person_ids_json,updated)
                VALUES (?,?,NULL,'[]',?)""", (run_id,"SPEAKER_01",time.time()))
            db.execute("""INSERT INTO speaker_embeddings
                (diarization_run_id,ordinal,speaker_id,confidence,embedding_json)
                VALUES (?,?,?,?,?)""", (run_id,1,"SPEAKER_01",0.9,"[1.0,0.0]"))
            db.execute("""INSERT INTO diarization_turns
                (diarization_run_id,ordinal,start,end,speaker_id,confidence,overlap)
                VALUES (?,?,?,?,?,?,?)""", (run_id,1,2.0,3.0,"SPEAKER_01",0.9,0))
        suggestion = next(s for s in c.get(url).json()["speaker_groups"] if s["speaker_id"] == "SPEAKER_01")
        assert suggestion["suggestion"]["name"] == "Mike"
        assert c.post("/api/people/reject", json={"diarization_run_id":run_id,
            "speaker_id":"SPEAKER_01","person_id":mike["id"]}, headers={"X-Pocket":"1"}).is_success
        suggestion = next(s for s in c.get(url).json()["speaker_groups"] if s["speaker_id"] == "SPEAKER_01")
        assert suggestion["suggestion"] is None
        assert c.post("/api/people/assign", json={"diarization_run_id":run_id,
            "speaker_id":"SPEAKER_01","person_id":mike["id"]}, headers={"X-Pocket":"1"}).is_success
        alias = c.post("/api/people", json={"name":"Mike Alias"}, headers={"X-Pocket":"1"}).json()
        assert c.post("/api/people/assign", json={"diarization_run_id":run_id,
            "speaker_id":"SPEAKER_01","person_id":alias["id"]}, headers={"X-Pocket":"1"}).is_success
        assert c.post(f"/api/people/{alias['id']}/merge", json={"target_person_id":mike["id"]},
            headers={"X-Pocket":"1"}).is_success
        assert c.get("/api/people").json()[0]["sample_count"] == 2
        assert c.post("/api/people/unassign", json={"diarization_run_id":run_id,
            "speaker_id":"SPEAKER_01"}, headers={"X-Pocket":"1"}).is_success
        assert c.get("/api/people").json()[0]["sample_count"] == 1
        assert c.post(f"/api/people/{mike['id']}/rename", json={"name":"Mike R"},
            headers={"X-Pocket":"1"}).is_success
        assert c.get("/api/people").json()[0]["name"] == "Mike R"
        sample_id = c.get("/api/people").json()[0]["samples"][0]["id"]
        assert c.post(f"/api/people/samples/{sample_id}/split", headers={"X-Pocket":"1"}).is_success
        assert c.get("/api/people").json()[0]["sample_count"] == 0
        assert c.get(url).json()["speaker_groups"][0]["person"] is None
        rerun = c.post(url + "/diarize", headers={"X-Pocket":"1"})
        assert rerun.is_success and rerun.json()["model_id"] == "nvidia/sortformer-test"
        assert len(c.get(url + "/diarization").json()) == 3
        with database() as db:
            db.execute("""INSERT INTO recordings(id,name,created,captured,transcript,latest_run_id,status)
                VALUES ('extra','extra.mp3',1,'2026-03-28T00:19:21','zebra','extra','ready')""")
            db.execute("""INSERT INTO transcript_segments(run_id,ordinal,start,end,text) VALUES
                ('extra',0,0,2,'zebra'),('extra',1,200,201,'zebra'),('extra',2,86400,86401,'zebra')""")
        def days():
            return c.get("/api/timeline?q=zebra").json()["days"]
        assert len(days())==2
        a,b=days()[1]["items"]
        chapter="/api/conversations/"+a["id"]
        assert len(c.get(chapter).json()["parts"])==2
        assert c.post(chapter+"/metadata",json={"marked":True,"title":"Ice skating"},headers=with_headers).is_success
        assert search_for("skating")[0]["kind"]=="conversation"
        assert len(c.get("/api/timeline?marked=true").json()["days"])==1
        # Optional contract fixtures from this disposable, synthetic library only.
        if os.getenv("POCKET_TEST_RESPONSES"):
            folder = Path(os.environ["POCKET_TEST_RESPONSES"])
            folder.mkdir(parents=True, exist_ok=True)
            for name, value in {"timeline": page, "voices": {"items": [voice], "more": False},
                                "organizer":c.get("/api/organizer").json(), "system":c.get("/api/system").json(),
                                "preferences":c.get("/api/preferences").json(), "studio":saved,
                                "people": [mike], "conversation": c.get(chapter).json(),
                                "search": c.post("/api/search", json={"q":"skating"},headers=with_headers).json(),
                                 "processing": c.get("/api/processing").json()}.items():
                (folder / (name + ".json")).write_text(json.dumps(value))
        assert c.post(chapter+"/edit?action=split&index=1",headers={"X-Pocket":"1"}).is_success
        a,b,_=days()[1]["items"]
        assert c.post("/api/conversations/"+b["id"]+"/edit?action=merge&previous="+a["id"],
                      headers={"X-Pocket":"1"}).is_success
        assert len(days()[1]["items"])==2
        assert c.get(url+"/audio").content==audio
        for _ in range(100):
            if all(day.get("overview") for day in days()):
                break
            time.sleep(.1)
        assert all(day["overview"]=="Review requested." for day in days())
        assert {"summary","digest"} <= {r["kind"] for r in search_for("requested")}
        # Duplicate commitments share a review, without inventing a due date.
        with database() as db:
            claim = {"commitment":"Check specs.","segment_ids":["S1"],"due":"on Friday"}
            action = {"action":"Check specs","segment_ids":["S1"],"due":"on Friday"}
            evidence = {"summary":"Review requested.","commitments":[claim],"action_items":[action]}
            db.execute("UPDATE conversations SET summary=? WHERE active=1",(json.dumps(evidence),))
        def commitments():
            return [i for i in c.get("/api/organizer").json()["items"] if i["text"].startswith("Check specs")]
        entry, = commitments()
        assert len(entry["sources"])>=2 and entry["due"] is None and entry["state"]=="suggested"
        entry["state"]="dismissed"
        assert c.post("/api/entries",json=entry,headers=with_headers).is_success
        assert commitments()[0]["state"]=="dismissed"
        stale = {**entry,"state":"completed"}  # still carries the revision from before the dismissal
        assert c.post("/api/entries",json=stale,headers=with_headers).status_code==409
        assert commitments()[0]["state"]=="dismissed"
        assert c.post("/api/entries",json={**commitments()[0],"priority":"high"},headers=with_headers).is_success
        assert c.post("/api/entries",json={**entry,"id":"unknown"},headers=with_headers).status_code==404
        assert c.post(url + "/retry?mode=unknown", headers={"X-Pocket":"1"}).status_code == 400
        assert c.post(url + "/retry").status_code == 403
        assert c.post(url + "/retry?full=true&mode=meeting", headers={"X-Pocket":"1"}).is_success
        assert c.get(url + "/audio").content == audio
        for _ in range(100):
            if c.get(url).json()["status"]=="ready" and not c.get("/api/processing").json()["digests"]:
                break
            time.sleep(.1)
        assert c.get(url).json()["status"]=="ready"
        from unittest.mock import patch
        with patch.dict(os.environ,LLM_BASE_URL=os.environ["LLM_BASE_URL"].removesuffix("/v1"),
                        LLM_API_STYLE="ollama"):
            assert c.post(translate_url,params=params,headers=with_headers).status_code == 409
            state = json.loads(c.get(url+"/studio").text.removeprefix("data: "))
            params["source"] = state["source"]
            assert c.post(translate_url,params=params,headers=with_headers).json()["translation"].startswith("Revisa")
        with patch.dict(os.environ,LLM_BASE_URL="https://api.example.com",LLM_API_STYLE="ollama"):
            assert c.post(translate_url,params=params,headers=with_headers).status_code == 400
        silent = c.post(base, headers=gateway, content=b"ID3vad-silence-control").json()["id"]
        for _ in range(60):
            detail = c.get(base+"/"+silent).json()
            if detail["status"]=="ready":
                break
            time.sleep(.1)
        assert detail["diagnostic"].startswith("No speech") and detail["retry_target"]=="full"
        assert not detail["summary"] and not detail["transcript"]
        runs = c.get(base+"/"+silent+"/runs").json()
        assert len(runs)==1 and runs[0]["transcription_attempts"]==2 and not runs[0]["llm_model"]
        assert c.post("/api/logout", headers={"X-Pocket":"1"}).is_success
        assert c.get(url).status_code == 401
    update(key, status="transcribing", retry_at=time.time() + 100)
    with TestClient(app) as c, database() as db:
        assert db.execute("select status from recordings where id=?",(key,)).fetchone()[0] == "queued"
    print("PASS · auth, upload, diarization, People enrollment/suggestions/merge/split, inference, retry, recovery, entries, devices, FTS5, Studio")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as root, ThreadingHTTPServer(("127.0.0.1", 0), MockAI) as server:
        origin = f"http://127.0.0.1:{server.server_port}"
        url = origin + "/v1"
        os.environ.update(POCKET_DATA=root, POCKET_SETUP_KEY=secrets.token_hex(32),
                          POCKET_UPLOAD_KEY=secrets.token_hex(32), STT_BASE_URL=url, LLM_BASE_URL=url,
                          STT_API_KEY="", LLM_API_KEY="", SORTFORMER_BASE_URL=origin,
                          DIARIZATION_BASE_URL=origin, DIARIZATION_API_KEY=secrets.token_hex(32))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            check()
        finally:
            server.shutdown()
