"""Private GPU-backed OpenAI-compatible Whisper endpoint with explicit decode controls."""
import asyncio
import logging
import os
import subprocess
import threading
import time
from pathlib import Path

from faster_whisper import WhisperModel, decode_audio
from faster_whisper.vad import VadOptions, get_speech_timestamps
from fastapi import FastAPI, File, Form, Header, HTTPException, UploadFile

MODELS = {
    "large-v3-turbo": "deepdml/faster-whisper-large-v3-turbo-ct2",
    "large-v3": "Systran/faster-whisper-large-v3",
}
SERVER_VERSION = "0.2.1"
API_KEY = os.environ["INFERENCE_API_KEY"]
MODEL_CACHE = os.getenv("WHISPER_MODEL_CACHE", "/models")
app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
log = logging.getLogger("openpocket.whisper")
_model = None
_model_name = None
_model_lock = asyncio.Lock()


def gpu_memory_mib():
    try:
        out = subprocess.check_output([
            "nvidia-smi", "--query-gpu=memory.used", "--format=csv,noheader,nounits"
        ], text=True, timeout=3)
        return int(out.strip().splitlines()[0])
    except Exception:
        return None


class GpuMemorySampler:
    """Sample device-wide allocation; delta is approximate when Ollama is active."""
    def __init__(self):
        self.before = gpu_memory_mib()
        self.peak = self.before
        self.stop_event = threading.Event()
        self.thread = threading.Thread(target=self._sample, daemon=True)

    def _sample(self):
        while not self.stop_event.wait(0.2):
            current = gpu_memory_mib()
            if current is not None:
                self.peak = max(self.peak or 0, current)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.stop_event.set()
        self.thread.join(timeout=2)
        current = gpu_memory_mib()
        if current is not None:
            self.peak = max(self.peak or 0, current)


def authenticate(authorization, x_api_key):
    supplied = x_api_key or (authorization[7:] if authorization.startswith("Bearer ") else "")
    if not supplied or not __import__("hmac").compare_digest(supplied, API_KEY):
        raise HTTPException(401, "Unauthorized")


def transcribe_sync(path, model_name, options):
    global _model, _model_name
    load_seconds = 0.0
    if _model is None or _model_name != model_name:
        _model = None
        _model_name = None
        import gc
        gc.collect()
        start = time.perf_counter()
        _model = WhisperModel(MODELS[model_name], device="cuda", compute_type="float16",
                              download_root=MODEL_CACHE)
        _model_name = model_name
        load_seconds = time.perf_counter() - start

    audio = decode_audio(str(path), sampling_rate=16000)
    duration = len(audio) / 16000
    vad_parameters = {
        "threshold": options["vad_threshold"],
        "min_silence_duration_ms": options["vad_min_silence_duration_ms"],
        "speech_pad_ms": options["vad_speech_pad_ms"],
    }
    started = time.perf_counter()
    with GpuMemorySampler() as memory:
        try:
            segments, info = _model.transcribe(
                audio, language=options["language"], beam_size=options["beam_size"],
                temperature=options["temperature"], vad_filter=options["vad_filter"],
                vad_parameters=vad_parameters.copy() if options["vad_filter"] else None,
                condition_on_previous_text=options["condition_on_previous_text"],
                word_timestamps=options["word_timestamps"], initial_prompt=options["initial_prompt"],
                no_speech_threshold=options["no_speech_threshold"],
                log_prob_threshold=options["log_prob_threshold"],
                compression_ratio_threshold=options["compression_ratio_threshold"],
                hallucination_silence_threshold=options["hallucination_silence_threshold"])
        except ValueError:
            # Older faster-whisper attempts language detection on an empty VAD
            # result. Verify this case without suppressing decoder failures.
            if (not duration or not options["vad_filter"] or
                    get_speech_timestamps(audio, VadOptions(**vad_parameters))):
                raise
            segments, info = (), None
        # Faster-whisper is lazy: consume the generator inside the measurement.
        rows = []
        for s in segments:
            row = {"id": s.id, "start": s.start, "end": s.end, "text": s.text,
               "avg_logprob": s.avg_logprob, "no_speech_prob": s.no_speech_prob,
               "compression_ratio": s.compression_ratio, "temperature": s.temperature}
            if s.words is not None:
                row["words"] = [{"start": w.start, "end": w.end, "word": w.word,
                             "probability": w.probability} for w in s.words]
            rows.append(row)
    processing_seconds = time.perf_counter() - started
    text = "".join(r["text"] for r in rows).strip()
    speech_seconds = sum(max(0.0, r["end"] - r["start"]) for r in rows)
    return {
        "text": text,
        "segments": rows,
        "language": info.language if info else None,
        "language_probability": info.language_probability if info else None,
        "duration": duration,
        "duration_after_vad": info.duration_after_vad if info else 0.0,
        "detected_speech_seconds": info.duration_after_vad if info else 0.0,
        "speech_seconds": speech_seconds,
        "processing_seconds": processing_seconds,
        "load_seconds": load_seconds,
        "real_time_factor": processing_seconds / duration if duration else None,
        "gpu_memory_baseline_mib": memory.before,
        "gpu_memory_peak_mib": memory.peak,
        "gpu_memory_delta_mib": (memory.peak - memory.before) if memory.peak is not None and memory.before is not None else None,
        "gpu_memory_mib": memory.peak,
        "model": model_name,
        "model_id": MODELS[model_name],
        "vad_filter": options["vad_filter"],
        "vad_parameters": vad_parameters if options["vad_filter"] else None,
        "condition_on_previous_text": options["condition_on_previous_text"],
        "inference_server_version": SERVER_VERSION,
    }


@app.get("/healthz")
def health():
    return {"ok": True, "device": "cuda", "loaded_model": _model_name,
            "models": sorted(MODELS), "gpu_memory_mib": gpu_memory_mib(),
            "inference_server_version": SERVER_VERSION}


@app.post("/v1/audio/transcriptions")
async def transcribe(
    file: UploadFile = File(...),
    model: str = Form("large-v3-turbo"),
    response_format: str = Form("verbose_json"),
    language: str | None = Form(None),
    vad_filter: bool = Form(True),
    condition_on_previous_text: bool = Form(False),
    word_timestamps: bool = Form(True),
    vad_threshold: float = Form(0.5),
    vad_min_silence_duration_ms: int = Form(1000),
    vad_speech_pad_ms: int = Form(350),
    beam_size: int = Form(5),
    temperature: float = Form(0.0),
    no_speech_threshold: float = Form(0.6),
    log_prob_threshold: float = Form(-1.0),
    compression_ratio_threshold: float = Form(2.4),
    hallucination_silence_threshold: float | None = Form(2.0),
    initial_prompt: str | None = Form(None),
    authorization: str = Header(""),
    x_api_key: str | None = Header(None),
):
    authenticate(authorization, x_api_key)
    if model not in MODELS:
        raise HTTPException(400, "Unsupported model")
    if not 0.0 < vad_threshold <= 1.0 or vad_min_silence_duration_ms < 100 or vad_speech_pad_ms < 0:
        raise HTTPException(400, "Invalid VAD settings")
    if not 1 <= beam_size <= 10 or not 0.0 <= temperature <= 1.0:
        raise HTTPException(400, "Invalid decoding settings")
    tmp = Path("/tmp") / f"opp-{os.getpid()}-{time.time_ns()}{Path(file.filename or '').suffix}"
    try:
        with tmp.open("xb") as dest:
            while chunk := await file.read(1024 * 1024):
                dest.write(chunk)
        options = locals().copy()
        async with _model_lock:
            result = await asyncio.to_thread(transcribe_sync, tmp, model, options)
    except Exception as exc:
        log.exception("Whisper inference failed (%s)", type(exc).__name__)
        raise HTTPException(500, f"Transcription failed: {type(exc).__name__}") from exc
    finally:
        tmp.unlink(missing_ok=True)
        await file.close()
    if response_format == "verbose_json":
        return result
    if response_format == "json":
        return {"text": result["text"]}
    raise HTTPException(400, "Supported response_format values: json, verbose_json")
