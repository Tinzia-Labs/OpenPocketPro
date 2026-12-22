"""Bounded retries and public diagnostics for the private processing worker."""
import json

import httpx


class InvalidSummary(ValueError):
    pass


def error_code(exc):
    if isinstance(exc, httpx.HTTPStatusError):
        return f"HTTP {exc.response.status_code}"
    if isinstance(exc, httpx.TimeoutException):
        return "timeout"
    if isinstance(exc, httpx.TransportError):
        return "connection"
    if isinstance(exc, InvalidSummary):
        return "invalid structured summary"
    if isinstance(exc, FileNotFoundError):
        return "original unavailable"
    return type(exc).__name__


def diagnostic(status, error, metrics, has_transcript):
    outcome = (json.loads(metrics or "{}") or {}).get("outcome")
    if status == "ready" and outcome == "no_speech":
        return "No speech detected on two passes. Original audio retained.", "full"
    if status == "ready" and outcome == "review":
        return "Weak speech signal. Check the audio before relying on the transcript.", "full"
    if status not in ("failed", "queued") or not error:
        return None, None
    stage = "Summary" if has_transcript else "Transcription"
    if "timeout" in error or "connection" in error:
        detail = "the local model did not respond"
    elif "HTTP " in error:
        detail = "the inference service returned " + error.split("HTTP ")[-1]
    elif has_transcript and ("ValueError" in error or "invalid structured summary" in error):
        detail = "the model returned an incomplete or invalid summary"
    else:
        detail = error
    retained = "Transcript retained." if has_transcript else "Original audio retained."
    return f"{stage} failed because {detail}. {retained}", "summary" if has_transcript else "full"


def short_result(segments):
    if not segments:
        return None
    spans = [dict(s) for s in segments]
    if all(p.get("uncertain") for p in spans):
        reason = "Speech needs review"
    elif len(spans)==1 and len(spans[0]["text"].split())<=1 and (
            spans[0].get("end") is not None and spans[0]["end"]-spans[0]["start"] < 1):
        reason = "Brief audio fragment"
    else:
        return None
    return json.dumps({"conversation_title":reason,"outcome":"insufficient_evidence",
                       "summary":"Insufficient reliable speech for a summary. Review the original audio."})


def filter_uncertain(raw, segments):
    """Keep model citations in the original transcript's numbering."""
    if not segments or not any(p.get("uncertain") for p in segments):
        return raw
    allowed = {f"S{i}" for i, part in enumerate(segments, 1) if not part.get("uncertain")}
    data = json.loads(raw)
    data["withheld_segments"] = len(segments) - len(allowed)
    for field, items in data.items():
        if isinstance(items, list):
            data[field] = [
                item for item in items if isinstance(item, dict)
                and isinstance(item.get("segment_ids"), list) and item["segment_ids"]
                and all(isinstance(ref, str) and ref in allowed for ref in item["segment_ids"])
            ]
    return json.dumps(data, ensure_ascii=False)


# Leave room for instructions, generated JSON and chat wrappers in a 24K
# Ollama context. Count UTF-8 bytes conservatively, including timestamp labels.
WINDOW_BYTES = 17000


async def windowed_summary(segments, mode, model, summarize, budget=WINDOW_BYTES):
    windows = []
    used = 0
    for i, part in enumerate(segments, 1):
        if part.get("uncertain"):
            continue
        size = len(part["text"].encode()) + 64
        if size > budget:
            raise InvalidSummary("Oversized transcript segment")
        if not windows or used + size > budget:
            windows.append([])
            used = 0
        windows[-1].append((i, part))
        used += size
    if len(windows) <= 1:
        return None

    merged = {"summary_windows": len(windows)}
    withheld = len(segments) - sum(map(len, windows))
    if withheld:
        merged["withheld_segments"] = withheld
    notes = []
    for window in windows:
        mapping = {f"S{n}": f"S{i}" for n, (i, _) in enumerate(window, 1)}
        parts = [part for _, part in window]
        data = json.loads(await summarize("", mode, parts, model=model))
        if data.get("outcome") == "insufficient_evidence":
            continue
        notes.append(data["summary"])
        if data.get("structured_retry"):
            merged["structured_retry"] = True
        for field in ("participants", "important_facts", "decisions", "commitments",
                      "action_items", "dates_and_deadlines", "open_questions"):
            items = data.get(field)
            for item in items if isinstance(items, list) else []:
                refs = item.get("segment_ids") if isinstance(item, dict) else None
                if (isinstance(refs, list) and refs
                        and all(isinstance(r, str) and r in mapping for r in refs)):
                    merged.setdefault(field, []).append(
                        dict(item, segment_ids=[mapping[r] for r in refs]))
    if not notes:
        return json.dumps(dict(merged, summary="Insufficient reliable speech for a summary.",
                               outcome="insufficient_evidence"))
    # Only reduce narrative text. Evidence IDs and structured claims never
    # pass through the reduction model, which could change their references.
    while len(notes) > 1:
        reduced = []
        for start in range(0, len(notes), 4):
            batch = notes[start:start + 4]
            if len(batch) == 1:
                reduced.extend(batch)
                continue
            body = json.dumps(batch, ensure_ascii=False)
            if len(body.encode()) > WINDOW_BYTES:
                reduced.append(" ".join(batch))
                continue
            result = await summarize(body, model=model, digest=True)
            reduced.append(json.loads(result)["summary"])
        notes = reduced
    merged["summary"] = notes[0]
    return json.dumps(merged, ensure_ascii=False)


def schema(simple):
    props = {"summary":{"type":"string","minLength":1}}
    if not simple:
        props["conversation_title"] = {"type":"string"}
        for name,key in [("important_facts","fact"),("decisions","decision"),
                         ("commitments","commitment"),("action_items","action")]:
            fields = {key:{"type":"string"}, "segment_ids":{"type":"array","items":{"type":"string"}}}
            if key in ("commitment","action"):
                fields.update(owner={"type":["string","null"]},due={"type":["string","null"]})
            props[name] = {"type":"array","items":{"type":"object","properties":fields,
                          "required":[key,"segment_ids"],"additionalProperties":False}}
    return {"type":"object","properties":props,"required":list(props),"additionalProperties":False}


async def ollama(client,url,headers,model,messages,simple):
    for attempt in range(2):
        options = {"temperature":0.1,"num_predict":1400}
        if len(messages[-1]["content"].encode()) > 4800:
            options["num_ctx"] = 24576
        if attempt:
            # Preserve the numbered prompt on retries. A truncated prompt can
            # lose the output schema or the beginning of the conversation.
            options.update(temperature=0,num_predict=2400,num_ctx=24576)
        response = await client.post(url+"/api/chat",headers=headers,json={
            "model":model, "format":schema(simple) if attempt else "json",
            "stream":False,"think":False,"options":options,"messages":messages})
        result = response.raise_for_status().json()
        try:
            data = json.loads(result["message"]["content"])
            if (result.get("done_reason")=="length" or not isinstance(data,dict)
                    or not isinstance(data.get("summary"),str) or not data["summary"].strip()
                    or data["summary"].lstrip().startswith("{")):
                continue
            if attempt:
                data["structured_retry"] = True
            return json.dumps(data,ensure_ascii=False)
        except (KeyError,TypeError,ValueError):
            continue
    raise InvalidSummary("No usable structured output")
