"""Benchmark only the hard-coded public fixture using an independent local session."""
import argparse
import asyncio
import hashlib
import json
import os
from pathlib import Path
import sys
import time

import httpx

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lab import siwc
from lab.calibration import SAMPLE, PROMPT


async def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--session", type=Path, default=Path.home()/".config"/"OpenPocketPro"/"session.json")
    parser.add_argument("--model", help="Select a visible model slug. Omit to list the catalog only.")
    parser.add_argument("--credits-off", action="store_true", help="Confirm plan credit use is disabled")
    opts = parser.parse_args()
    async with httpx.AsyncClient(timeout=120, follow_redirects=False) as http:
        available = await siwc.catalog(http, opts.session)
        if not opts.model:
            for item in available:
                print(item["slug"], item["name"])
            return
        if not opts.credits_off or opts.model not in [x["slug"] for x in available]:
            parser.error("Select a visible model and confirm credit use is disabled.")
        folder = Path("data/comparison/synthetic")
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        target = folder / "chatgpt.json"
        if target.exists():
            parser.error("Synthetic result already exists. Preserve it before another run.")
        messages = [{"role":"system", "content":PROMPT}, {"role":"user", "content":SAMPLE}]
        start = time.monotonic()
        answer = await siwc.infer(http, opts.session, opts.model, PROMPT, SAMPLE)
        elapsed = round(time.monotonic() - start, 3)
        result = dict(model=opts.model, elapsed_seconds=elapsed, input_sha256=hashlib.sha256(
            json.dumps(messages).encode()).hexdigest(), summary=json.loads(answer))
        with target.open("x") as f:
            json.dump(result, f, indent=2)
        print("Saved synthetic output", opts.model, elapsed, "seconds")


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except siwc.PlanError as err:
        raise SystemExit(str(err)) from None
    except (httpx.HTTPError, ValueError, KeyError, OSError):
        raise SystemExit("No valid complete response saved. No retry or fallback.") from None
