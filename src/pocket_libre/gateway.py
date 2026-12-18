"""Send only complete watch downloads. The device key never travels to the lab."""
import asyncio
import hashlib
import json
import os
import sqlite3
import time
from contextlib import closing
from urllib.parse import urlsplit

import httpx


def settings():
    url = os.environ.get("POCKET_SERVER", "").rstrip("/")
    token = os.environ.get("POCKET_UPLOAD_KEY", "")
    parsed = urlsplit(url)
    local = parsed.scheme == "http" and parsed.hostname in {"localhost", "127.0.0.1"}
    if not (parsed.scheme == "https" or local) or not parsed.hostname or parsed.username:
        raise ValueError("Set POCKET_SERVER to a private HTTPS origin")
    if len(token) < 32:
        raise ValueError("Set POCKET_UPLOAD_KEY")
    return url + "/api/recordings", token


def telemetry(root, **fields):
    root.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(root / ".gateway.sqlite3")) as db, db:
        db.execute("CREATE TABLE IF NOT EXISTS status (key TEXT PRIMARY KEY, value TEXT)")
        db.executemany("INSERT OR REPLACE INTO status VALUES (?,?)", fields.items())


def record_failure(root, error):
    root.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(root / ".gateway.sqlite3")) as db:
        db.execute("CREATE TABLE IF NOT EXISTS status (key TEXT PRIMARY KEY, value TEXT)")
        saved = dict(db.execute("SELECT key,value FROM status"))
        failures = int(saved.get("failures", "0")) + 1
        with db:
            db.execute("INSERT OR REPLACE INTO status VALUES (?,?)", ("failures", str(failures)))
            db.execute("INSERT OR REPLACE INTO status VALUES (?,?)",
                       ("last_error", type(error).__name__))


async def drain(root, endpoint, token):
    root.mkdir(parents=True, exist_ok=True)
    state = {"last_sync": None, "failures": 0, "last_error": None}
    async with httpx.AsyncClient(timeout=300, trust_env=False, follow_redirects=False) as client:
        with closing(sqlite3.connect(root / ".gateway.sqlite3")) as db:
            db.execute("CREATE TABLE IF NOT EXISTS sent (url, file, stamp, PRIMARY KEY(url,file))")
            db.execute("CREATE TABLE IF NOT EXISTS status (key TEXT PRIMARY KEY, value TEXT)")
            db.commit()
            saved = dict(db.execute("SELECT key,value FROM status"))
            state.update({"last_sync": float(saved["last_sync"]) if saved.get("last_sync") else None,
                          "failures": int(saved.get("failures", "0")),
                          "last_error": saved.get("last_error") or None})
            state["pending"] = 0
            state["device_seen"] = float(saved.get("device_seen") or 0) or None
            battery = saved.get("battery")
            state["battery"] = int(battery) if battery and battery.isdigit() and int(battery)<=100 else None
            state["transport"] = saved.get("transport")
            offline = False
            for book in sorted(root.glob("*/.downloads.json")):
                if book.parent.is_symlink() or book.is_symlink():
                    continue
                try:
                    entries = json.loads(book.read_text())
                except (OSError, ValueError):
                    continue
                if not isinstance(entries, dict):
                    continue
                for path in sorted(book.parent.glob("*.mp3")):
                    entry = entries.get(path.name)
                    if path.is_symlink() or not isinstance(entry, dict) or entry.get("verified") is False:
                        continue
                    try:
                        stat = path.stat()
                        if not stat.st_size or entry.get("size") != stat.st_size:
                            continue
                        stamp = f"{stat.st_size}:{stat.st_mtime_ns}"
                        file = str(path.relative_to(root))
                        if db.execute("SELECT 1 FROM sent WHERE url=? AND file=? AND stamp=?",
                                      (endpoint, file, stamp)).fetchone():
                            continue
                        state["pending"] += 1
                        if offline:
                            continue
                        data = await asyncio.to_thread(path.read_bytes)
                        if len(data) != stat.st_size or path.stat().st_mtime_ns != stat.st_mtime_ns:
                            continue
                        response = await client.post(endpoint, content=data, headers={
                            "Content-Type": "audio/mpeg", "Authorization": f"Bearer {token}",
                            "X-Filename": path.name})
                        response.raise_for_status()
                        if response.json()["id"] != hashlib.sha256(data).hexdigest():
                            raise ValueError("Checksum mismatch")
                        with db:
                            db.execute("INSERT OR REPLACE INTO sent VALUES (?,?,?)", (endpoint, file, stamp))
                            state["last_sync"] = time.time()
                            for field in ("last_sync",):
                                db.execute("INSERT OR REPLACE INTO status VALUES (?,?)",
                                           (field, str(state[field] or "")))
                            saved_state = dict(db.execute("SELECT key,value FROM status"))
                            state["failures"] = int(saved_state.get("failures", "0"))
                            state["last_error"] = saved_state.get("last_error") or None
                        state["pending"] -= 1
                        print("Verified upload to OpenPocketPro.")
                    except (httpx.HTTPError, ValueError, KeyError, OSError) as exc:
                        record_failure(root, exc)
                        state["failures"] += 1
                        state["last_error"] = type(exc).__name__
                        print(f"Upload pending ({type(exc).__name__}). Retrying next pass.")
                        if isinstance(exc, httpx.RequestError):
                            offline = True
    return state


async def forward(root, endpoint, token):
    status_endpoint = endpoint.removesuffix("/api/recordings") + "/api/gateway/status"
    async with httpx.AsyncClient(timeout=15, trust_env=False, follow_redirects=False) as reporter:
        while True:
            try:
                state = await drain(root, endpoint, token)
                response = await reporter.post(status_endpoint, json={"status": "error" if state["pending"] else "running", **state},
                                               headers={"Authorization": f"Bearer {token}"})
                response.raise_for_status()
            except (OSError, sqlite3.Error, httpx.HTTPError) as exc:
                print(f"Gateway unavailable ({type(exc).__name__}). Retrying next pass.")
            await asyncio.sleep(30)

async def main():
    from pathlib import Path
    from pocket_libre.config import get_output_dir, load_config, resolve_address, resolve_session_key
    from pocket_libre.watch import sync_new_recordings, watch_loop

    config = load_config()
    root = Path(get_output_dir(config))
    address, key = resolve_address(config), resolve_session_key(config)
    if not address or not key:
        raise RuntimeError("Pocket Libre pairing is unavailable")
    endpoint, token = settings()

    async def sync():
        return await sync_new_recordings(address,key,root,gateway=True)

    async def failed(exc):
        await asyncio.to_thread(record_failure,root,exc)

    await asyncio.gather(watch_loop(address,sync,poll_interval=30,on_error=failed),
                         forward(root,endpoint,token))


if __name__ == "__main__":
    asyncio.run(main())
