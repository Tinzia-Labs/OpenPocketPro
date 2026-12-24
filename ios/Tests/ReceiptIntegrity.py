"""Disposable reproduction for handling a damaged pre-existing file during upload retries."""
import asyncio
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import os
from pathlib import Path
import secrets
from tempfile import TemporaryDirectory
from unittest.mock import patch

from fastapi.testclient import TestClient


def main():
    if not __debug__:
        raise SystemExit("Assertions are required.")
    failures = []
    with TemporaryDirectory() as root:
        token = secrets.token_hex(32)
        os.environ.update(POCKET_DATA=root, POCKET_UPLOAD_KEY=token, POCKET_SETUP_KEY=secrets.token_hex(32))
        from lab import app
        if app.ROOT.resolve() != Path(root).resolve():
            raise RuntimeError("Use a fresh process and a disposable root")
        headers = {"Authorization": "Bearer " + token, "X-Filename": "20260328001919.mp3"}
        with patch.object(app, "worker", asyncio.Event().wait), TestClient(app.app, base_url="https://testserver") as client:
            for mode in ("normal", "truncated", "same-size"):
                audio = b"ID3" + mode.encode() + bytes(512)
                expected = sha256(audio).hexdigest()
                keyfile = Path(root) / expected
                first = client.post("/api/recordings", headers=headers, content=audio)
                assert first.is_success and first.json()["id"] == expected and keyfile.read_bytes() == audio
                damage = {"truncated": audio[:-5], "same-size": audio[:-1] + b"1"}.get(mode)
                if damage:
                    keyfile.write_bytes(damage)
                with ThreadPoolExecutor(4) as pool:  # identical uploads arriving together
                    retries = list(pool.map(lambda _: client.post("/api/recordings", headers=headers, content=audio), range(4)))
                second = retries[0]
                if any((r.status_code, r.text) != (second.status_code, second.text) for r in retries):
                    failures.append(mode + " concurrent retries disagree")
                kept = [f.read_bytes() for f in Path(root).glob(expected + ".damaged-*")]
                if second.is_success and kept != ([damage] if damage else []):
                    failures.append(mode + " must keep exactly one copy of the damaged file")
                receipt = second.is_success and second.json()["id"] == expected
                with app.database() as db:
                    rows = db.execute("SELECT count(*) FROM recordings WHERE id=?", (expected,)).fetchone()[0]
                valid = sha256(keyfile.read_bytes()).hexdigest() == expected
                print(mode, "HTTP", second.status_code, "matching receipt", receipt, "file intact", valid, "rows", rows)
                if rows != 1:
                    failures.append(mode + " changed recording count")
                if mode == "normal" and not (receipt and valid):
                    failures.append("a healthy retry must confirm the original")
                if mode != "normal" and second.is_success and not (receipt and valid):
                    failures.append(mode + " retry acknowledged without valid stored bytes")
                if mode != "normal" and not second.is_success and second.status_code not in (409, 503):
                    failures.append(mode + " retry must report a recoverable integrity failure")
    if failures:
        raise SystemExit("BLOCKED · " + " · ".join(failures))
    print("PASS · duplicate receipts require verified stored originals")


if __name__ == "__main__":
    main()
