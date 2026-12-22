"""Private GPU speaker embedding and within-recording clustering service."""
import asyncio
import hmac
import io
import json
import logging
import os
import string
import subprocess
import tempfile
import time
from pathlib import Path

import numpy as np
import soundfile as sf
import torch
from fastapi import FastAPI, File, Form, Header, HTTPException, UploadFile
from scipy.spatial.distance import cosine
from sklearn.cluster import AgglomerativeClustering
from speechbrain.inference.speaker import EncoderClassifier

API_KEY = os.environ["DIARIZATION_API_KEY"]
MODEL_DIR = os.getenv("SPEAKER_MODEL_DIR", "/models/ecapa-voxceleb")
MODEL_ID = "speechbrain/spkrec-ecapa-voxceleb"
DEVICE = "cuda" if torch.cuda.is_available() else "cpu"
MODEL_VERSION = "speechbrain-ecapa-voxceleb"
app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
log = logging.getLogger("openpocket.speakers")
_classifier = None
_model_lock = asyncio.Lock()
_inference_stage = "idle"


def authenticate(authorization, x_api_key):
    supplied = x_api_key or (authorization[7:] if authorization.startswith("Bearer ") else "")
    if not supplied or not hmac.compare_digest(supplied, API_KEY):
        raise HTTPException(401, "Unauthorized")


def load_model():
    global _classifier
    if _classifier is None:
        Path(MODEL_DIR).mkdir(parents=True, exist_ok=True)
        _classifier = EncoderClassifier.from_hparams(
            source=MODEL_ID, savedir=MODEL_DIR, run_opts={"device": DEVICE})
        _classifier.eval()
    return _classifier


def decode(path):
    result = subprocess.run([
        "ffmpeg", "-nostdin", "-v", "error", "-i", str(path),
        "-f", "wav", "-ac", "1", "-ar", "16000", "-acodec", "pcm_f32le", "-"
    ], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=1200)
    samples, rate = sf.read(io.BytesIO(result.stdout), dtype="float32")
    if rate != 16000:
        raise ValueError("Unexpected decoded sample rate")
    return np.asarray(samples, dtype=np.float32)


def cluster_audio(path, rows, threshold):
    global _inference_stage
    started = time.perf_counter()
    _inference_stage = "decode"
    audio = decode(path)
    duration = len(audio) / 16000
    model_started = time.perf_counter()
    _inference_stage = "model_load"
    classifier = load_model()
    model_load_seconds = time.perf_counter() - model_started
    if DEVICE == "cuda":
        torch.cuda.reset_peak_memory_stats(0)
    valid, skipped = [], []
    for i, row in enumerate(rows):
        _inference_stage = "embedding"
        start = max(0, float(row["start"]))
        end = min(duration, float(row["end"]))
        if end - start < 1.0:
            skipped.append(i)
            continue
        samples = audio[int(start * 16000):int(end * 16000)]
        if len(samples) < 16000:
            skipped.append(i)
            continue
        with torch.inference_mode():
            embedding = classifier.encode_batch(torch.from_numpy(samples).unsqueeze(0).to(DEVICE))
        vector = torch.nn.functional.normalize(embedding.reshape(1, -1), dim=-1)[0].cpu().numpy()
        valid.append((i, vector))

    labels = np.full(len(rows), -1, dtype=int)
    if len(valid) == 1:
        labels[valid[0][0]] = 0
    elif len(valid) > 1:
        _inference_stage = "clustering"
        vectors = np.stack([item[1] for item in valid])
        clustered = AgglomerativeClustering(
            n_clusters=None, distance_threshold=threshold, metric="cosine", linkage="average"
        ).fit_predict(vectors)
        # Make IDs stable by first appearance within this recording.
        remap = {}
        for (index, _), label in zip(valid, clustered):
            remap.setdefault(int(label), len(remap))
            labels[index] = remap[int(label)]

    centroids = {}
    for (index, vector), label in zip(valid, labels[[index for index, _ in valid]]):
        centroids.setdefault(int(label), []).append(vector)
    means = {label: np.mean(vectors, axis=0) for label, vectors in centroids.items()}
    output = []
    all_vectors = {index: vector for index, vector in valid}
    for i, row in enumerate(rows):
        label = int(labels[i])
        vector = all_vectors.get(i)
        confidence = None
        if label >= 0 and vector is not None:
            confidence = max(0.0, min(1.0, 1.0 - float(cosine(vector, means[label]))))
            if confidence < 0.35:
                label = -1
        output.append({"ordinal": i, "speaker_id": f"SPEAKER_{label:02d}" if label >= 0 else None,
                       "confidence": confidence,
                       "embedding": vector.astype(float).tolist() if vector is not None else None})
    seconds = time.perf_counter() - started
    return {"segments": output, "speakers": len(means), "audio_duration": duration,
            "processing_seconds": seconds, "model_load_seconds": model_load_seconds,
            "real_time_factor": seconds / duration if duration else None,
            "gpu_name": torch.cuda.get_device_name(0) if DEVICE == "cuda" else None,
            "gpu_memory_mib": int(torch.cuda.max_memory_allocated(0) / 1024**2) if DEVICE == "cuda" else None,
            "skipped_segments": skipped, "model_id": MODEL_ID, "model_version": MODEL_VERSION}


def embed_audio(path, rows):
    started = time.perf_counter()
    audio = decode(path)
    duration = len(audio) / 16000
    model_started = time.perf_counter()
    classifier = load_model()
    model_load_seconds = time.perf_counter() - model_started
    if DEVICE == "cuda":
        torch.cuda.reset_peak_memory_stats()
    output, skipped = [], []
    for index, row in enumerate(rows):
        start = max(0, float(row["start"]))
        end = min(duration, float(row["end"]))
        if end - start < 1.0:
            skipped.append(index)
            output.append({"ordinal": index, "embedding": None})
            continue
        samples = audio[int(start * 16000):int(end * 16000)]
        with torch.inference_mode():
            embedding = classifier.encode_batch(torch.from_numpy(samples).unsqueeze(0).to(DEVICE))
        vector = torch.nn.functional.normalize(embedding.reshape(1, -1), dim=-1)[0].cpu().numpy()
        output.append({"ordinal": index, "embedding": vector.astype(float).tolist()})
    seconds = time.perf_counter() - started
    return {"segments": output, "duration": duration, "processing_seconds": seconds,
            "model_load_seconds": model_load_seconds,
            "real_time_factor": seconds / duration if duration else None,
            "gpu_name": torch.cuda.get_device_name(0) if DEVICE == "cuda" else None,
            "gpu_memory_mib": int(torch.cuda.max_memory_allocated() / 1024**2) if DEVICE == "cuda" else None,
            "skipped_segments": skipped, "model_id": MODEL_ID, "model_version": MODEL_VERSION}


@app.get("/healthz")
def health():
    return {"ok": True, "device": DEVICE, "loaded_model": MODEL_ID if _classifier else None,
            "gpu_name": torch.cuda.get_device_name(0) if DEVICE == "cuda" else None,
            "model_version": MODEL_VERSION}


@app.post("/v1/diarize")
async def diarize(
    file: UploadFile = File(...),
    segments_json: str = Form(...),
    distance_threshold: float = Form(0.25),
    authorization: str = Header(""),
    x_api_key: str | None = Header(None),
):
    authenticate(authorization, x_api_key)
    if not 0.05 <= distance_threshold <= 0.8:
        raise HTTPException(400, "Invalid speaker distance threshold")
    try:
        rows = json.loads(segments_json)
        if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
            raise ValueError
        for row in rows:
            start, end = float(row["start"]), float(row["end"])
            if start < 0 or end <= start:
                raise ValueError
    except (ValueError, KeyError, TypeError, json.JSONDecodeError):
        raise HTTPException(400, "Invalid timestamped segments")
    tmpdir = tempfile.TemporaryDirectory(prefix="openpocket-speaker-")
    path = Path(tmpdir.name) / (Path(file.filename or "recording.mp3").name or "recording.mp3")
    try:
        size = 0
        with path.open("xb") as dest:
            while chunk := await file.read(1024 * 1024):
                size += len(chunk)
                if size > 256 * 1024 * 1024:
                    raise HTTPException(413, "Audio file exceeds 256 MiB")
                dest.write(chunk)
        async with _model_lock:
            result = await asyncio.to_thread(cluster_audio, path, rows, distance_threshold)
        return result
    except HTTPException:
        raise
    except Exception as exc:
        # Decoder exceptions may contain chunks of binary audio in their message.
        message = str(exc).replace("\n", " ")
        printable = all(ch in string.printable for ch in message)
        detail = message[:160] if printable and len(message) < 200 else "details suppressed"
        log.error("Speaker inference failed at %s (%s): %s", _inference_stage, type(exc).__name__, detail)
        raise HTTPException(500, f"Speaker inference failed: {type(exc).__name__}") from None
    finally:
        tmpdir.cleanup()
        await file.close()


@app.post("/v1/embeddings")
async def embeddings(
    file: UploadFile = File(...),
    segments_json: str = Form(...),
    authorization: str = Header(""),
    x_api_key: str | None = Header(None),
):
    authenticate(authorization, x_api_key)
    try:
        rows = json.loads(segments_json)
        if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
            raise ValueError
        for row in rows:
            if float(row["start"]) < 0 or float(row["end"]) <= float(row["start"]):
                raise ValueError
    except (ValueError, KeyError, TypeError, json.JSONDecodeError):
        raise HTTPException(400, "Invalid timestamped segments")
    with tempfile.TemporaryDirectory(prefix="openpocket-embedding-") as directory:
        path = Path(directory) / (Path(file.filename or "recording.mp3").name or "recording.mp3")
        size = 0
        try:
            with path.open("xb") as dest:
                while chunk := await file.read(1024 * 1024):
                    size += len(chunk)
                    if size > 256 * 1024 * 1024:
                        raise HTTPException(413, "Audio file exceeds 256 MiB")
                    dest.write(chunk)
            async with _model_lock:
                try:
                    return await asyncio.to_thread(embed_audio, path, rows)
                finally:
                    # Release unused blocks from long turns before Ollama runs.
                    if DEVICE == "cuda":
                        torch.cuda.empty_cache()
        except HTTPException:
            raise
        except Exception as exc:
            log.error("Speaker embedding failed (%s)", type(exc).__name__)
            raise HTTPException(500, f"Embedding failed: {type(exc).__name__}") from None
        finally:
            await file.close()
