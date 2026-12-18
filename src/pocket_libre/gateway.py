"""Send only complete watch downloads. The device key never travels to the lab."""
import asyncio
import hashlib
import json
import os
import sqlite3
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


async def drain(root, endpoint, token):
    root.mkdir(parents=True, exist_ok=True)
    async with httpx.AsyncClient(timeout=300, trust_env=False, follow_redirects=False) as client:
        with closing(sqlite3.connect(root / ".gateway.sqlite3")) as db:
            db.execute("CREATE TABLE IF NOT EXISTS sent (url, file, stamp, PRIMARY KEY(url,file))")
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
                        print("Verified upload to OpenPocketPro.")
                    except (httpx.HTTPError, ValueError, KeyError, OSError) as exc:
                        print(f"Upload pending ({type(exc).__name__}). Retrying next pass.")
                        if isinstance(exc, httpx.RequestError):
                            return


async def forward(root, endpoint, token):
    while True:
        try:
            await drain(root, endpoint, token)
        except (OSError, sqlite3.Error) as exc:
            print(f"Gateway unavailable ({type(exc).__name__}). Retrying next pass.")
        await asyncio.sleep(30)
