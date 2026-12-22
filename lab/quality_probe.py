"""Synthetic-only local speech and recognition calibration. No library writes."""

import asyncio
import io
import ipaddress
import json
import os
import subprocess
import wave
from urllib.parse import urlsplit

import httpx

from . import app, benchmark

LINES = [
    "My name is Rina. The lab server uses two network cables. The backup completed on Friday.",
    "My name is David. The restore has not been tested. I will check the serial numbers on Tuesday.",
    "I will send the report to David. We have not agreed on a deadline.",
    "The storage upgrade was only a suggestion. We have not approved it.",
    "We copied eighteen gigabytes. The destination was the blue server in the lab.",
    "We should keep both original files until the review is complete.",
]
ENROLL = [
    "It is a beautiful morning and I can see the green trees outside the kitchen window.",
    "The train will leave the station soon. Please put your ticket away before the next stop.",
]
VOICES = ("en-us+f3", "en-gb+m3")


def synth(lines):
    audio = io.BytesIO()
    spans = []
    with wave.open(audio, "wb") as out:
        out.setparams((1, 2, 22050, 0, "NONE", "NONE"))
        for i, line in enumerate(lines):
            data = subprocess.check_output(
                ["espeak-ng", "--stdout", "-s", "148", "-v", VOICES[i % 2], line]
            )
            with wave.open(io.BytesIO(data)) as part:
                assert part.getparams()[:3] == (1, 2, 22050)
                out.writeframes(bytes(22050))
                start = out.tell() / 22050
                out.writeframes(part.readframes(22050 * 60))
                spans.append({"start": start, "end": out.tell() / 22050})
    return audio.getvalue(), spans


def require_private(url):
    origin = urlsplit(url)
    if (
        origin.scheme in ("http", "https")
        and not origin.username
        and not origin.password
        and not origin.query
        and not origin.fragment
        and origin.hostname
        and (origin.hostname == "localhost" or ipaddress.ip_address(origin.hostname).is_private)
    ):
        return
    raise ValueError("Speech controls require private service addresses")


async def main():
    for address in (
        app.SORTFORMER_BASE_URL,
        app.DIARIZATION_BASE_URL,
        os.getenv("STT_BASE_URL", ""),
    ):
        require_private(address)
    if not app.studio.local_ollama():
        raise ValueError("Set a private native Ollama endpoint")
    model = os.getenv("LLM_MODEL", "qwen3:14b")
    sample, spans = synth(LINES)
    enrollment, enroll_spans = synth(ENROLL)
    async with httpx.AsyncClient(timeout=300, trust_env=False) as client:
        await app.providers.ollama(client, model)

        async def send(base, path, secret, audio, data):
            res = await client.post(
                base + path,
                headers={"Authorization": "Bearer " + secret},
                files={"file": ("control.wav", audio, "audio/wav")},
                data=data,
            )
            res.raise_for_status()
            return res.json()

        async def embed(audio, rows):
            result = await send(
                app.DIARIZATION_BASE_URL,
                "/v1/embeddings",
                app.DIARIZATION_API_KEY,
                audio,
                {"segments_json": json.dumps(rows)},
            )
            return [app.normalized_embedding([p["embedding"]]) for p in result["segments"]]

        async with app.endpoint("STT") as stt:
            response = await stt.post(
                "audio/transcriptions",
                files={"file": ("control.wav", sample, "audio/wav")},
                data={
                    **app.stt_configuration({"model": "large-v3-turbo", "initial_prompt": None}),
                    "response_format": "verbose_json",
                },
            )
            result = response.raise_for_status().json()
        print(
            json.dumps(
                {
                    "model": result["model"],
                    "duration": result["duration"],
                    "speech": result["duration_after_vad"],
                    "seconds": result["processing_seconds"],
                    "wer": benchmark.word_error_rate(" ".join(LINES), result["text"]),
                    "chronological": all(
                        a["start"] <= b["start"]
                        for a, b in zip(result["segments"], result["segments"][1:], strict=False)
                    ),
                    "repetitions": benchmark.repeated_token_runs(result["text"]),
                }
            )
        )
        turns = await send(
            app.SORTFORMER_BASE_URL, "/v1/diarize", app.DIARIZATION_API_KEY, sample, {}
        )
        observed = []
        for span in spans:
            mid = (span["start"] + span["end"]) / 2
            active = [r["speaker_id"] for r in turns["segments"] if r["start"] <= mid < r["end"]]
            observed.append(active[0] if len(active) == 1 else None)
        # A one-to-one speaker mapping. Misses and overlaps count as unresolved.
        labels = set(observed) - {None}
        best = max(
            (
                sum(s is not None and s == (a, b)[i % 2] for i, s in enumerate(observed))
                for a in labels | {None}
                for b in labels | {None}
                if a != b
            ),
            default=0,
        )
        print(
            "Sortformer active groups",
            turns["speakers"],
            "correct midpoints",
            best,
            "of",
            len(spans),
        )
        profiles = await embed(enrollment, enroll_spans)
        samples = await embed(sample, spans)
        correct = rejected = 0
        for i, v in enumerate(samples):
            score, j = max((app.cosine_similarity(v, p), j) for j, p in enumerate(profiles))
            if score < app.VOICE_MATCH_THRESHOLD:
                rejected += 1
            elif i % 2 == j:
                correct += 1
        print(
            "ECAPA correct",
            correct,
            "abstained",
            rejected,
            "of",
            len(spans),
            "threshold",
            app.VOICE_MATCH_THRESHOLD,
        )
        summary = json.loads(
            await app.summarize(result["text"], segments=result["segments"], model=model)
        )
        for field, key in [
            ("important_facts", "fact"),
            ("commitments", "commitment"),
            ("action_items", "action"),
        ]:
            values = [
                item for item in summary.get(field, []) if isinstance(item, dict) and key in item
            ]
            print(field, json.dumps(values, ensure_ascii=False)[:1600])


if __name__ == "__main__":
    asyncio.run(main())
