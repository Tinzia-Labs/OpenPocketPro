"""Offline-only cohort lock and scoring. No inference, credential access or network calls."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path

from lab.calibration import PROMPT, SAMPLE

CLIPS = ("technical", "ordinary", "noisy")
SPEECH = ("terms", "names", "numbers", "dates", "turns", "speakers")
SUMMARY = ("claims", "facts", "actions", "deadlines", "memories", "memory_precision")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def fingerprint(folder):
    text = (folder / "transcript.txt").read_text().strip()
    if not text:
        raise ValueError("Empty transcript")
    messages = [{"role": "system", "content": PROMPT}, {"role": "user", "content": text}]
    return digest(json.dumps(messages).encode())


def lock(root):
    cohort = {}
    for name in CLIPS:
        folder = root / name
        source = (folder / "source.json").read_bytes()
        duration = json.loads(source)["seconds"]
        if not 120 <= duration <= 180:
            raise ValueError("Expected a two to three minute interval")
        cohort[name] = dict(source=digest(source), audio=digest((folder / "listen.mp3").read_bytes()),
                            seconds=duration, input_sha256=fingerprint(folder))
    if (root / "synthetic/transcript.txt").read_text().strip() != SAMPLE.strip():
        raise ValueError("Changed synthetic control")
    cohort["synthetic"] = dict(input_sha256=fingerprint(root / "synthetic"))
    path = root / "cohort-v1.json"
    if not path.exists():
        with path.open("x") as out:
            json.dump(cohort, out, indent=2)
    elif json.loads(path.read_text()) != cohort:
        raise ValueError("Cohort changed. Preserve the original and version the new cohort separately.")
    return cohort


def count(n):
    if type(n) is not int or n < 0:
        raise ValueError("Expected a non-negative count")
    return n


def rate(pair):
    correct, total = map(count, pair)
    if correct > total:
        raise ValueError("More correct observations than opportunities")
    return correct / total if total else None


def score(review, clip, folder):
    mode = review["mode"]
    if mode not in ("speech", "controlled", "end-to-end"):
        raise ValueError("Choose a separate evaluation mode")
    if review.get("aligned") is not True:
        raise ValueError("Require reviewed alignment before scoring")
    result = {"mode": mode}
    if mode == "controlled":
        if review["input_sha256"] != clip["input_sha256"]:
            raise ValueError("Mismatched transcript or prompt")
    if mode == "speech":
        from lab.benchmark import word_error_rate
        # Both files are trimmed by the listener to intelligible, jointly captured speech.
        reference = (folder / "reference.txt").read_text()
        hypothesis = (folder / "hypothesis.txt").read_text()
        result["wer"] = word_error_rate(reference, hypothesis)
        if result["wer"] is None:
            raise ValueError("Empty speech reference")
        missing = review["confirmed_missing_seconds"]
        if missing is not None and not 0 <= missing <= clip["seconds"]:
            raise ValueError("Invalid missing duration")
        result["confirmed_missing_seconds"] = missing
        result["followup_errors"] = count(review["followup_errors"])
    else:
        result["invented"] = count(review["invented"])
        result["contradictions"] = count(review["contradictions"])
        usefulness = count(review["usefulness"])
        if not 1 <= usefulness <= 5:
            raise ValueError("Usefulness is scored from 1 to 5")
        result["usefulness"] = usefulness
    for metric in SPEECH if mode == "speech" else SUMMARY:
        pair = review[metric]
        result[metric] = rate(pair)
        if metric in ("actions", "facts", "deadlines", "memories"):
            result["missed_" + metric] = pair[1] - pair[0]
    for metric in ("seconds", "peak_ram_mib", "peak_vram_mib"):
        value = review.get(metric)
        if value is not None and (not math.isfinite(value) or value < 0):
            raise ValueError("Invalid resource measurement")
        result[metric] = value
    return result


def run(root):
    cohort = lock(root)
    for name, clip in cohort.items():
        folder = root / name
        for model in ("qwen3-8b", "qwen3-14b", "chatgpt"):
            path = folder / (model + ".json")
            if path.is_file():
                saved = json.loads(path.read_text())
                if saved["input_sha256"] != clip["input_sha256"]:
                    raise ValueError("Stored model run differs from frozen input")
                print(name, model, saved["elapsed_seconds"], "seconds, input verified")
        for path in sorted((folder / "reviews").glob("*/review.json")):
            review = json.loads(path.read_text())
            result = score(review, clip, path.parent)
            print(name, path.parent.name, json.dumps(result, allow_nan=False))


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, nargs="?", default=Path("data/comparison"))
    run(parser.parse_args().root)
