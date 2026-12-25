"""Run a repeatable, local Whisper configuration sweep on private audio files.

Example (run on the server, keep benchmark output in the persistent app data volume):
  POCKET_BENCHMARK_DIR=/var/lib/openpocketpro/benchmarks \
  python -m lab.benchmark /var/lib/openpocketpro/<recording-id>

Transcript text is written to this private directory; stdout contains metrics only.
"""
import argparse
import hashlib
import json
import mimetypes
import os
import re
import time
from datetime import datetime, timezone
from pathlib import Path

import httpx


def phrase_repetitions(text):
    return len(re.findall(r"i love you\s*,?\s*baby", text, re.IGNORECASE))


def repeated_token_runs(text):
    words = re.findall(r"[\w'-]+", text.lower())
    max_run = 1
    for width in range(2, min(8, len(words) // 2 + 1)):
        for i in range(len(words) - width * 2 + 1):
            if words[i:i + width] == words[i + width:i + width * 2]:
                count = 2
                while i + width * (count + 1) <= len(words) and words[i:i + width] == words[i + width * count:i + width * (count + 1)]:
                    count += 1
                max_run = max(max_run, count)
    return max_run


def word_error_rate(reference, hypothesis):
    ref = re.findall(r"[\w'-]+", reference.lower())
    hyp = re.findall(r"[\w'-]+", hypothesis.lower())
    if not ref:
        return None
    previous = list(range(len(hyp) + 1))
    for i, word in enumerate(ref, 1):
        current = [i]
        for j, candidate in enumerate(hyp, 1):
            current.append(min(current[-1] + 1, previous[j] + 1,
                               previous[j - 1] + (word != candidate)))
        previous = current
    return previous[-1] / len(ref)


def configurations():
    runs = []
    for model in ("large-v3-turbo", "large-v3"):
        for vad, previous in ((False, True), (False, False), (True, True), (True, False)):
            runs.append({"model": model, "vad_filter": vad,
                         "condition_on_previous_text": previous,
                         "vad_threshold": 0.5, "vad_min_silence_duration_ms": 1000,
                         "vad_speech_pad_ms": 350})
        for threshold, min_silence, pad in ((0.35, 500, 200), (0.5, 1000, 350), (0.65, 2000, 600)):
            runs.append({"model": model, "vad_filter": True,
                         "condition_on_previous_text": False,
                         "vad_threshold": threshold,
                         "vad_min_silence_duration_ms": min_silence,
                         "vad_speech_pad_ms": pad})
    return runs


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("audio", nargs="+", type=Path)
    parser.add_argument("--url", default=os.getenv("STT_BASE_URL", "http://127.0.0.1:8001/v1"))
    parser.add_argument("--api-key", default=os.getenv("STT_API_KEY", ""))
    parser.add_argument("--configs", type=int, default=14, help="Number of initial matrix configurations")
    parser.add_argument("--reference-dir", type=Path,
                        help="Optional directory with manually checked <audio-stem>.txt references")
    parser.add_argument("--initial-prompt", default=None,
                        help="Optional local vocabulary hint, e.g. names and technical terms")
    args = parser.parse_args()
    if not args.api_key:
        parser.error("Set STT_API_KEY or pass --api-key")
    outdir = Path(os.getenv("POCKET_BENCHMARK_DIR", "./benchmark-results"))
    outdir.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(outdir, 0o700)
    run_id = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    results = []
    for audio_path in args.audio:
        if not audio_path.is_file():
            raise SystemExit(f"Audio file not found: {audio_path}")
        audio_hash = hashlib.sha256()
        with audio_path.open("rb") as source:
            for block in iter(lambda: source.read(1024 * 1024), b""):
                audio_hash.update(block)
        reference_path = args.reference_dir / (audio_path.stem + ".txt") if args.reference_dir else None
        reference = reference_path.read_text(encoding="utf-8") if reference_path and reference_path.is_file() else None
        for index, config in enumerate(configurations()[:args.configs]):
            request_config = {**config, "initial_prompt": args.initial_prompt}
            start = time.perf_counter()
            with audio_path.open("rb") as audio, httpx.Client(timeout=3600, trust_env=False) as client:
                response = client.post(args.url.rstrip("/") + "/audio/transcriptions",
                    headers={"Authorization": "Bearer " + args.api_key},
                    files={"file": (audio_path.name, audio, mimetypes.guess_type(audio_path.name)[0] or "application/octet-stream")},
                    data={**request_config,
                      "response_format": "verbose_json", "beam_size": 5,
                          "temperature": 0.0})
            response.raise_for_status()
            elapsed = time.perf_counter() - start
            result = response.json()
            transcript = result["text"]
            stamp = f"{run_id}-{audio_path.stem}-{index:02d}"
            transcript_path = outdir / (stamp + ".transcript.txt")
            transcript_path.write_text(transcript, encoding="utf-8")
            os.chmod(transcript_path, 0o600)
            audio_duration = result.get("duration")
            segments = result.get("segments", [])
            segment_texts = [s.get("text", "").strip() for s in segments]
            item = {
                "run_id": stamp, "audio_name": audio_path.name,
                "audio_sha256": audio_hash.hexdigest(),
                "audio_duration_seconds": audio_duration,
                "detected_speech_seconds": result.get("detected_speech_seconds", result.get("duration_after_vad")),
                "returned_segment_duration_seconds": result.get("speech_seconds"),
                "processing_seconds": result.get("processing_seconds", elapsed),
                "model_load_seconds": result.get("load_seconds"),
                "end_to_end_seconds": elapsed,
                "request_elapsed_seconds": elapsed,
                "real_time_factor": result.get("real_time_factor"),
                "gpu_memory_baseline_mib": result.get("gpu_memory_baseline_mib"),
                "gpu_memory_peak_mib": result.get("gpu_memory_peak_mib", result.get("gpu_memory_mib")),
                "gpu_memory_delta_mib": result.get("gpu_memory_delta_mib"),
                "model_id": result.get("model_id"), "model": config["model"],
                "language": result.get("language"),
                "transcript_words": len(re.findall(r"\b[\w'-]+\b", transcript)),
                "transcript_characters": len(transcript),
                "target_phrase_repetitions": phrase_repetitions(transcript),
                "max_repeated_token_run": repeated_token_runs(transcript),
                "segments": len(segments),
                "segment_details": [{k: s.get(k) for k in (
                    "start", "end", "text", "avg_logprob", "no_speech_prob",
                    "compression_ratio", "temperature")} for s in segments],
                "low_confidence_segments": sum(
                    s.get("avg_logprob") is not None and s["avg_logprob"] < -1.0
                    or s.get("no_speech_prob", 0) > 0.6 for s in segments),
                "configuration": request_config,
                "transcript_file": transcript_path.name,
                "human_reference": reference_path.name if reference is not None else None,
                "word_error_rate": word_error_rate(reference, transcript) if reference is not None else None,
                "limitations": None if reference is not None else "Accuracy and missing-speech metrics require a manually checked reference transcript.",
            }
            results.append(item)
            with (outdir / f"{run_id}.jsonl").open("a", encoding="utf-8") as f:
                f.write(json.dumps(item, ensure_ascii=False) + "\n")
            os.chmod(outdir / f"{run_id}.jsonl", 0o600)
            print(json.dumps({k: item[k] for k in (
                "run_id", "model", "audio_duration_seconds", "detected_speech_seconds",
                "processing_seconds", "model_load_seconds", "end_to_end_seconds",
                "real_time_factor", "gpu_memory_peak_mib", "transcript_words",
                "target_phrase_repetitions", "max_repeated_token_run", "segments")}))
    print(f"Saved private benchmark records and transcripts under {outdir}")


if __name__ == "__main__":
    main()
