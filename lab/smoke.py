"""Run with python -m lab.smoke. Uses disposable data and local fake inference."""
import json
import os
import secrets
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from fastapi.testclient import TestClient


class MockAI(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/v1/audio/transcriptions":
            assert b"large-v3-turbo" in body
            result = {"text": "Review the zebra draft."}
        else:
            assert self.path == "/v1/chat/completions"
            assert b"zebra" in body
            summary = {"conversation_title": "", "conversation_type": "business",
                       "summary": "Review requested.", "important_facts": [],
                       "decisions": [], "commitments": [], "action_items": [],
                       "dates_and_deadlines": [], "open_questions": []}
            result = {"choices": [{"message": {"content": json.dumps(summary)}}]}
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(result).encode())


def check():
    from lab.app import app, database, update

    gateway = {"Authorization": "Bearer " + os.environ["POCKET_UPLOAD_KEY"],
               "X-Filename": "20260328001919.mp3"}
    audio = b"ID3" + bytes(500)
    base = "/api/recordings"
    with TestClient(app, base_url="https://testserver") as c:
        assert c.get(base).status_code == 401
        assert c.post(base, content=audio).status_code == 401
        assert c.post("/api/gateway/status").status_code == 401
        assert c.get(base, headers=gateway).status_code == 401
        assert c.post(base, headers=gateway, content=b"invalid").status_code == 415
        key = c.post(base, headers=gateway, content=audio).json()["id"]
        assert c.post(base, headers=gateway, content=audio).json()["id"] == key
        url = base + "/" + key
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
        cookie = c.cookies.get("__Host-pocket")
        assert cookie
        assert len(c.get(base).json()) == 1
        assert c.get(url).json()["captured"] == "2026-03-28T00:19:19"
        assert c.get(url + "/audio").content == audio
        assert c.get(url + "/diarization").json() == []
        sample = c.get(url + "/audio", headers={"range": "bytes=0-2"})
        assert sample.status_code == 206 and sample.content == b"ID3"
        for _ in range(60):
            if c.get(url).json()["status"] == "ready":
                break
            time.sleep(.1)
        assert c.get(base + "?q=ZEBRA").json()[0]["id"] == key
        assert json.loads(c.get(url).json()["summary"])["summary"] == "Review requested."
        assert c.post(url + "/retry?mode=unknown", headers={"X-Pocket":"1"}).status_code == 400
        assert c.post(url + "/retry").status_code == 403
        assert c.post(url + "/retry?full=true&mode=meeting", headers={"X-Pocket":"1"}).is_success
        assert c.get(url + "/audio").content == audio
        assert c.post("/api/logout", headers={"X-Pocket":"1"}).is_success
        assert c.get(url).status_code == 401
    update(key, status="transcribing", retry_at=time.time() + 100)
    with TestClient(app) as c, database() as db:
        assert db.execute("select status from recordings").fetchone()[0] == "queued"
    print("PASS · auth, upload, deduplication, timestamp, byte ranges, inference, search, retry, recovery")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as root, ThreadingHTTPServer(("127.0.0.1", 0), MockAI) as server:
        url = f"http://127.0.0.1:{server.server_port}/v1"
        os.environ.update(POCKET_DATA=root, POCKET_SETUP_KEY=secrets.token_hex(32),
                          POCKET_UPLOAD_KEY=secrets.token_hex(32), STT_BASE_URL=url, LLM_BASE_URL=url,
                          STT_API_KEY="", LLM_API_KEY="")
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            check()
        finally:
            server.shutdown()
