"""Evaluate local ECAPA diarization on an existing recording without exporting text.

Run inside the app container with its private database and audio paths mounted:
  DIARIZATION_API_KEY=... python -m lab.benchmark_speakers <recording_sha256>
Results contain metrics and anonymous speaker counts only.
"""
import argparse
import json
import os
import sqlite3
import stat
import time
from datetime import datetime, timezone
from pathlib import Path

import httpx


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("recording_id")
    parser.add_argument("--db", type=Path, default=Path("/var/lib/openpocketpro/library.sqlite3"))
    parser.add_argument("--audio-dir", type=Path, default=Path("/var/lib/openpocketpro"))
    parser.add_argument("--url", default=os.getenv("DIARIZATION_BASE_URL", "http://192.168.1.43:8002"))
    args = parser.parse_args()
    token = os.getenv("DIARIZATION_API_KEY")
    if not token:
        parser.error("Set DIARIZATION_API_KEY")
    db = sqlite3.connect(f"file:{args.db}?mode=ro", uri=True)
    db.row_factory = sqlite3.Row
    row = db.execute("SELECT latest_run_id FROM recordings WHERE id=?", (args.recording_id,)).fetchone()
    if not row:
        raise SystemExit("Recording not found")
    run = db.execute("""WITH RECURSIVE a(id,source_id,depth) AS (
        SELECT id,source_transcription_run_id,0 FROM processing_runs WHERE id=?
        UNION ALL SELECT p.id,p.source_transcription_run_id,a.depth+1 FROM processing_runs p
        JOIN a ON p.id=a.source_id WHERE a.depth<32)
        SELECT id FROM a WHERE id IN (SELECT DISTINCT run_id FROM transcript_segments)
        ORDER BY depth LIMIT 1""", (row["latest_run_id"],)).fetchone()
    if not run:
        raise SystemExit("No timestamped transcript available")
    segments = [dict(s) for s in db.execute(
        "SELECT start,end,text FROM transcript_segments WHERE run_id=? ORDER BY ordinal", (run["id"],))]
    db.close()
    audio_path = args.audio_dir / args.recording_id
    if not audio_path.is_file():
        raise SystemExit("Original audio not found")
    out = Path(os.getenv("POCKET_BENCHMARK_DIR", "/var/lib/openpocketpro/benchmarks"))
    out.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(out, 0o700)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    output = out / f"speakers-{stamp}.jsonl"
    thresholds = (0.25, 0.35, 0.45, 0.55, 0.65)
    with httpx.Client(timeout=1800, trust_env=False) as client:
        for threshold in thresholds:
            started = time.perf_counter()
            with audio_path.open("rb") as audio:
                response = client.post(f"{args.url}/v1/diarize",
                    headers={"Authorization": f"Bearer {token}"},
                    files={"file": ("recording", audio, "application/octet-stream")},
                    data={"segments_json": json.dumps(segments), "distance_threshold": str(threshold)})
            response.raise_for_status()
            result = response.json()
            assignments = result["segments"]
            summary = {"run_id": stamp, "recording_id": args.recording_id,
                "model_id": result["model_id"], "model_version": result["model_version"],
                "threshold": threshold, "audio_duration_seconds": result["audio_duration"],
                "processing_seconds": result["processing_seconds"],
                "request_seconds": time.perf_counter() - started,
                "real_time_factor": result["real_time_factor"],
                "model_load_seconds": result["model_load_seconds"],
                "gpu_name": result["gpu_name"], "gpu_memory_mib": result["gpu_memory_mib"],
                "transcript_segments": len(segments), "assigned_segments": sum(
                    x["speaker_id"] is not None for x in assignments),
                "unidentified_segments": sum(x["speaker_id"] is None for x in assignments),
                "skipped_short_segments": len(result["skipped_segments"]),
                "speaker_segment_counts": {speaker: sum(x["speaker_id"] == speaker for x in assignments)
                    for speaker in sorted({x["speaker_id"] for x in assignments if x["speaker_id"]})},
                "speaker_assignment_accuracy": None,
                "limitations": "Accuracy requires manually checked speaker labels; no identities inferred."}
            with output.open("a", encoding="utf-8") as dest:
                dest.write(json.dumps(summary) + "\n")
            os.chmod(output, stat.S_IRUSR | stat.S_IWUSR)
            print(json.dumps(summary))


if __name__ == "__main__":
    main()
