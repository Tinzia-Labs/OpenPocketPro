"""Dedicated local NVIDIA Sortformer diarization endpoint."""
import asyncio
import hmac
import json
import logging
import os
import subprocess
import string
import tempfile
import time
import traceback
from pathlib import Path

import numpy as np
import soundfile as sf
import torch
from fastapi import FastAPI, File, Header, HTTPException, UploadFile
from scipy.optimize import linear_sum_assignment
from scipy.spatial.distance import cosine

API_KEY = os.environ["DIARIZATION_API_KEY"]
MODEL_ID = os.getenv("SORTFORMER_MODEL", "nvidia/diar_sortformer_4spk-v1")
HF_HOME = os.getenv("HF_HOME", "/models/huggingface")
SAMPLE_RATE = 16000
FRAME_SECONDS = 0.08
CHUNK_SECONDS = 90
OVERLAP_SECONDS = int(os.getenv("SORTFORMER_OVERLAP_SECONDS", "30"))
SPEECH_THRESHOLD = float(os.getenv("SORTFORMER_SPEECH_THRESHOLD", "0.5"))
MODEL = None
LOCK = asyncio.Lock()
STAGE = "idle"
app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
log = logging.getLogger("openpocket.sortformer")


def authenticate(authorization, x_api_key):
    supplied = x_api_key or (authorization[7:] if authorization.startswith("Bearer ") else "")
    if not supplied or not hmac.compare_digest(supplied, API_KEY):
        raise HTTPException(401, "Unauthorized")


def load_model():
    global MODEL
    if MODEL is None:
        os.environ["HF_HOME"] = HF_HOME
        from nemo.collections.asr.models import SortformerEncLabelModel
        MODEL = SortformerEncLabelModel.from_pretrained(MODEL_ID)
        MODEL.eval().to("cuda" if torch.cuda.is_available() else "cpu")
    return MODEL


def decode(path):
    global STAGE
    STAGE = "ffmpeg_decode"
    with tempfile.TemporaryDirectory(prefix="openpocket-sortformer-decode-") as directory:
        pcm_path = Path(directory) / "audio.pcm"
        subprocess.run([
            "ffmpeg", "-nostdin", "-v", "error", "-i", str(path), "-f", "s16le",
            "-ac", "1", "-ar", str(SAMPLE_RATE), "-acodec", "pcm_s16le", "-y", str(pcm_path)
        ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=1800)
        STAGE = "pcm_decode"
        samples = np.frombuffer(pcm_path.read_bytes(), dtype="<i2").astype(np.float32) / 32768.0
    return samples


def probabilities(model, wav_path):
    result = model.diarize(audio=str(wav_path), batch_size=1, include_tensor_outputs=True)
    if not isinstance(result, tuple) or len(result) < 2:
        raise RuntimeError("Sortformer did not return speaker activity probabilities")
    probs = result[1]
    if isinstance(probs, (list, tuple)):
        probs = probs[0]
    if isinstance(probs, torch.Tensor):
        probs = probs.detach().float().cpu().numpy()
    probs = np.asarray(probs, dtype=np.float32)
    while probs.ndim > 2 and probs.shape[0] == 1:
        probs = probs[0]
    if probs.ndim != 2 or probs.shape[1] != 4:
        raise RuntimeError("Unexpected Sortformer activity tensor shape")
    return np.nan_to_num(probs, nan=0.0, posinf=0.0, neginf=0.0)


def active_columns(probs):
    return [i for i in range(probs.shape[1])
            if np.max(probs[:, i], initial=0) >= SPEECH_THRESHOLD
            and np.count_nonzero(probs[:, i] >= SPEECH_THRESHOLD) * FRAME_SECONDS >= 0.3]


def merge_speakers(tracks, current, current_start, covered_until):
    """Match Sortformer's local output slots across overlapping audio windows."""
    overlap_start = current_start
    overlap_end = min(covered_until, current_start + current.shape[0])
    if overlap_end <= overlap_start:
        return {}
    b = current[overlap_start - current_start:overlap_end - current_start]
    old_speakers = [speaker for speaker, values in tracks.items()
                    if np.max(values[overlap_start:overlap_end], initial=0) >= SPEECH_THRESHOLD]
    new_cols = active_columns(b)
    if not old_speakers or not new_cols:
        return {}
    costs = np.ones((len(old_speakers), len(new_cols)), dtype=float)
    for i, old in enumerate(old_speakers):
        for j, new in enumerate(new_cols):
            prior = tracks[old][overlap_start:overlap_end]
            if np.linalg.norm(prior) > 0 and np.linalg.norm(b[:, new]) > 0:
                costs[i, j] = cosine(prior, b[:, new])
    rr, cc = linear_sum_assignment(costs)
    return {new_cols[j]: old_speakers[i] for i, j in zip(rr, cc) if costs[i, j] < 0.45}


def turns_from_tracks(tracks):
    active = {speaker: values >= SPEECH_THRESHOLD for speaker, values in tracks.items()}
    events = []
    for speaker, mask in active.items():
        indices = np.flatnonzero(mask)
        if not len(indices):
            continue
        groups = np.split(indices, np.where(np.diff(indices) > 1)[0] + 1)
        for group in groups:
            if len(group) * FRAME_SECONDS < 0.3:
                continue
            start_frame, end_frame = int(group[0]), int(group[-1]) + 1
            conf = float(np.mean(tracks[speaker][start_frame:end_frame]))
            simultaneous = any(
                other != speaker and np.any(other_mask[start_frame:end_frame])
                for other, other_mask in active.items())
            events.append({"start": start_frame * FRAME_SECONDS,
                           "end": end_frame * FRAME_SECONDS,
                           "speaker_id": f"SPEAKER_{speaker:02d}",
                           "confidence": conf, "overlap": simultaneous})
    events.sort(key=lambda x: (x["start"], x["end"], x["speaker_id"]))
    for ordinal, event in enumerate(events):
        event["ordinal"] = ordinal
    return events


def infer(path):
    global STAGE
    started = time.perf_counter()
    STAGE = "decode"
    audio = decode(path)
    duration = len(audio) / SAMPLE_RATE
    device = "cuda" if torch.cuda.is_available() else "cpu"
    if device == "cuda":
        STAGE = "gpu_memory_init"
        torch.cuda.reset_peak_memory_stats()
    model_started = time.perf_counter()
    STAGE = "model_load"
    model = load_model()
    model_load_seconds = time.perf_counter() - model_started
    step = CHUNK_SECONDS - OVERLAP_SECONDS
    starts = list(range(0, max(1, len(audio)), int(step * SAMPLE_RATE)))
    starts = [start for start in starts if start < len(audio)]
    tracks = {}
    covered_until = 0
    next_speaker = 0
    chunk_details = []
    with tempfile.TemporaryDirectory(prefix="openpocket-sortformer-") as directory:
        for index, sample_start in enumerate(starts):
            STAGE = "diarize_chunk"
            sample_end = min(len(audio), sample_start + int(CHUNK_SECONDS * SAMPLE_RATE))
            chunk = audio[sample_start:sample_end]
            wav_path = Path(directory) / f"chunk-{index:04d}.wav"
            sf.write(wav_path, chunk, SAMPLE_RATE, subtype="PCM_16")
            with torch.inference_mode():
                probs = probabilities(model, wav_path)
            STAGE = "merge_chunk"
            expected_frames = int(np.ceil(len(chunk) / SAMPLE_RATE / FRAME_SECONDS))
            probs = probs[:expected_frames]
            if probs.shape[0] < expected_frames:
                probs = np.pad(probs, ((0, expected_frames - probs.shape[0]), (0, 0)))
            frame_start = int(round(sample_start / SAMPLE_RATE / FRAME_SECONDS))
            mapping = merge_speakers(tracks, probs, frame_start, covered_until)
            for column in active_columns(probs):
                if column not in mapping:
                    mapping[column] = next_speaker
                    next_speaker += 1
            for column, speaker in mapping.items():
                end = frame_start + probs.shape[0]
                if speaker not in tracks:
                    tracks[speaker] = np.zeros(int(np.ceil(duration / FRAME_SECONDS)), dtype=np.float32)
                usable = min(end, len(tracks[speaker]))
                if usable > frame_start:
                    tracks[speaker][frame_start:usable] = np.maximum(
                        tracks[speaker][frame_start:usable], probs[:usable-frame_start, column])
            covered_until = max(covered_until, frame_start + probs.shape[0])
            chunk_details.append({"index": index, "start": sample_start / SAMPLE_RATE,
                                  "end": sample_end / SAMPLE_RATE,
                                  "seconds": time.perf_counter() - started})
    segments = turns_from_tracks(tracks)
    STAGE = "serialize"
    elapsed = time.perf_counter() - started
    return {"segments": segments, "speakers": len(tracks), "audio_duration": duration,
            "speech_duration": float(sum(x["end"] - x["start"] for x in segments)),
            "processing_seconds": elapsed, "model_load_seconds": model_load_seconds,
            "real_time_factor": elapsed / duration if duration else None,
            "gpu_name": torch.cuda.get_device_name(0) if device == "cuda" else None,
            "gpu_memory_mib": int(torch.cuda.max_memory_allocated(0) / 1024**2) if device == "cuda" else None,
            "model_id": MODEL_ID, "model_version": "nvidia-sortformer-4spk-v1",
            "frame_seconds": FRAME_SECONDS, "chunk_seconds": CHUNK_SECONDS,
            "overlap_seconds": OVERLAP_SECONDS, "chunks": chunk_details,
            "supports_overlap": True, "max_simultaneous_speakers": 4}


@app.get("/healthz")
def health():
    return {"ok": True, "device": "cuda" if torch.cuda.is_available() else "cpu",
            "loaded_model": MODEL_ID if MODEL is not None else None,
            "gpu_name": torch.cuda.get_device_name(0) if torch.cuda.is_available() else None}


@app.post("/v1/diarize")
async def diarize(file: UploadFile = File(...), authorization: str = Header(""),
                  x_api_key: str | None = Header(None)):
    authenticate(authorization, x_api_key)
    with tempfile.TemporaryDirectory(prefix="openpocket-sortformer-upload-") as directory:
        path = Path(directory) / (Path(file.filename or "recording.audio").name or "recording.audio")
        size = 0
        try:
            with path.open("xb") as target:
                while chunk := await file.read(1024 * 1024):
                    size += len(chunk)
                    if size > 256 * 1024 * 1024:
                        raise HTTPException(413, "Audio file exceeds 256 MiB")
                    target.write(chunk)
            async with LOCK:
                return await asyncio.to_thread(infer, path)
        except HTTPException:
            raise
        except Exception as exc:
            message = str(exc).replace("\n", " ")
            detail = message[:160] if len(message) < 180 and all(c in string.printable for c in message) else "details suppressed"
            log.error("Sortformer inference failed at %s (%s): %s", STAGE, type(exc).__name__, detail)
            log.error("Sortformer traceback: %s", traceback.format_exc()[-1200:])
            raise HTTPException(500, f"Diarization failed: {type(exc).__name__}") from None
        finally:
            await file.close()
