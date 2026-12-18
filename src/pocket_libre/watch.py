"""Background sync: wait for the device to appear, then pull new recordings.

Runs an indefinite loop that scans for the configured device, syncs anything
new when it shows up, and backs off when it doesn't. Intended to be left
running — drop the Pocket on the desk and recordings land on disk.
"""

from __future__ import annotations

import asyncio
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from pathlib import Path

from rich.console import Console

console = Console()

# Back off from `poll_interval` up to this ceiling after repeated misses,
# so an absent device does not mean a scan every few seconds all day.
MAX_BACKOFF_SECONDS = 300.0


@dataclass
class WatchStats:
    """Running totals for the current watch session."""

    scans: int = 0
    sync_runs: int = 0
    recordings_synced: int = 0
    failures: int = 0


async def device_present(address: str, timeout: float = 5.0) -> bool:
    """True if the device is currently advertising."""
    from bleak import BleakScanner

    try:
        device = await BleakScanner.find_device_by_address(address, timeout=timeout)
        return device is not None
    except Exception:
        return False


def next_backoff(current: float, base: float, ceiling: float = MAX_BACKOFF_SECONDS) -> float:
    """Double the wait after a miss, capped at `ceiling`."""
    if current < base:
        return base
    return min(current * 2, ceiling)


async def watch_loop(
    address: str,
    sync_once: Callable[[], Awaitable[int]],
    poll_interval: float = 60.0,
    presence_check: Callable[[str], Awaitable[bool]] | None = None,
    max_iterations: int | None = None,
    sleep: Callable[[float], Awaitable[None]] = asyncio.sleep,
    on_error: Callable[[Exception], Awaitable[None]] | None = None,
) -> WatchStats:
    """Poll for the device and run `sync_once` whenever it is present.

    `sync_once` returns how many recordings it pulled. The callable seams
    (`presence_check`, `sleep`, `max_iterations`) exist so the loop can be
    driven deterministically in tests without BLE hardware or real waiting.
    """
    check = presence_check or device_present
    stats = WatchStats()
    # Starts below `poll_interval` so the first miss waits the base interval
    # rather than immediately doubling it.
    backoff = 0.0
    iterations = 0

    while max_iterations is None or iterations < max_iterations:
        iterations += 1
        stats.scans += 1

        present = await check(address)
        if present:
            console.print("[green]Device found — syncing...[/green]")
            stats.sync_runs += 1
            try:
                count = await sync_once()
                stats.recordings_synced += count
                if count:
                    console.print(f"[bold green]Synced {count} new recording(s).[/bold green]")
                else:
                    console.print("[dim]Nothing new.[/dim]")
            except Exception as e:
                stats.failures += 1
                if on_error:
                    await on_error(e)
                console.print(f"[yellow]Sync failed: {e}[/yellow]")
            # Clear the backoff so the next miss starts from the base
            # interval again rather than from wherever it had grown to.
            backoff = 0.0
            await sleep(poll_interval)
        else:
            backoff = next_backoff(backoff, poll_interval)
            console.print(
                f"[dim]Device not found. Next check in {backoff:.0f}s.[/dim]"
            )
            await sleep(backoff)

    return stats


async def sync_new_recordings(
    address: str,
    session_key: str,
    out_root: Path,
    process: bool = False,
    whisper_model: str = "base.en",
    summary_style: str = "meeting",
    anthropic_key=None,  # an llm.LLM (or an Anthropic API key); None: no summaries
    hf_token: str | None = None,
    gateway: bool = False,
) -> int:
    """Download every recording not already on disk. Returns the count."""
    from pocket_libre.commands import (
        PocketCommander,
        download_checked,
        needs_download,
        save_recording,
    )

    import os
    import sys
    import time
    from pocket_libre.gateway import telemetry, record_failure
    from pocket_libre.commands import mark_unverified, record_download

    def pending(recs):
        return [r for r in recs if needs_download(out_root / r.date / r.filename)]

    synced = 0
    async with PocketCommander(address) as cmd:
        if not await cmd.authenticate(session_key):
            raise RuntimeError("Authentication failed.")
        all_recs = await cmd.list_all_recordings()
        if gateway:
            battery = None
            try:
                battery = await cmd.get_battery()
            except Exception:
                pass
            telemetry(out_root, device_seen=time.time(), battery=battery)
            if (pending(all_recs) and sys.platform == "darwin" and not process
                    and os.getenv("POCKET_WIFI", "auto") == "auto"
                    and battery is not None and 10 < battery <= 100):
                from pocket_libre.wifi import (DEFAULT_HOST, FILES_PER_AP_SESSION, WifiSession,
                                               files_per_ap_session, firmware_line)
                from pocket_libre.hostwifi import MacWifi
                try:
                    firmware = await cmd.get_firmware()
                    if firmware_line(firmware) in FILES_PER_AP_SESSION:
                        host = MacWifi(DEFAULT_HOST,None,lambda *_: None)
                        async with WifiSession(cmd,host,files_per_session=files_per_ap_session(firmware),
                                               join_timeout=25,ready_timeout=35) as session:
                            for rec in pending(all_recs):
                                path = out_root / rec.date / rec.filename
                                path.parent.mkdir(parents=True,exist_ok=True)
                                mark_unverified(path)
                                result = await session.download(rec,path)
                                if result.size <= 0 or result.size != path.stat().st_size:
                                    raise ValueError("Incomplete Wi-Fi transfer")
                                with path.open("rb") as stream:
                                    header = stream.read(3)
                                if not (header == b"ID3" or len(header)>=2 and header[0]==255 and header[1]&224==224):
                                    raise ValueError("Invalid Wi-Fi MP3")
                                record_download(path,result.size,rec.duration_s)
                                telemetry(out_root,transport="Wi-Fi")
                                synced += 1
                except Exception as exc:
                    record_failure(out_root,exc)
                    console.print("Wi-Fi unavailable. Trying remaining files over Bluetooth.")

    new_recs = pending(all_recs)
    for rec in new_recs:
        rec_dir = out_root / rec.date
        rec_dir.mkdir(parents=True, exist_ok=True)
        audio_path = rec_dir / f"{rec.timestamp}.mp3"

        console.print(f"[dim]Downloading {rec.date}/{rec.timestamp}...[/dim]")
        data, verified = await download_checked(address, session_key, rec)
        if not data:
            if gateway:
                record_failure(out_root,IOError())
            continue

        save_recording(audio_path, data, verified, rec)  # already trimmed to the first MP3 frame
        if gateway:
            if not verified:
                record_failure(out_root,ValueError())
                continue
            telemetry(out_root,transport="Bluetooth")
        synced += 1

        if process:
            try:
                _process_recording(
                    audio_path, rec.timestamp, rec_dir,
                    whisper_model, summary_style, anthropic_key, hf_token,
                )
            except Exception as e:
                console.print(f"[yellow]Processing failed for {rec.timestamp}: {e}[/yellow]")

    return synced


def _process_recording(
    audio_path: Path,
    timestamp: str,
    rec_dir: Path,
    whisper_model: str,
    summary_style: str,
    anthropic_key,  # an llm.LLM, an Anthropic API key, or None
    hf_token: str | None,
) -> None:
    """Transcribe, diarize, and summarize one downloaded recording."""
    import whisper

    from pocket_libre.diarize import diarize_auto, merge_transcript_with_speakers
    from pocket_libre.summarize import format_transcript_for_summary

    model = whisper.load_model(whisper_model)
    result = model.transcribe(str(audio_path), verbose=False)
    segments = result.get("segments", [])

    try:
        speakers = diarize_auto(
            segments, audio_path=str(audio_path),
            hf_token=hf_token, anthropic_key=anthropic_key,
        )
        labeled = merge_transcript_with_speakers(segments, speakers)
    except Exception:
        labeled = [
            {"start": s["start"], "end": s["end"], "speaker": "Speaker", "text": s["text"]}
            for s in segments
        ]

    transcript_text = format_transcript_for_summary(labeled)
    (rec_dir / f"{timestamp}_transcript.txt").write_text(transcript_text, encoding="utf-8")

    if not anthropic_key:
        return

    from pocket_libre.summarize import summarize_transcript, summary_stamp

    summary = summarize_transcript(
        transcript_text=transcript_text, api_key=anthropic_key, style=summary_style,
    )
    if summary:
        stamp = summary_stamp()
        doc = (
            f"# {timestamp} ({stamp})\n\n{summary}\n\n---\n\n"
            f"## Full Transcript\n\n{transcript_text}"
        )
        (rec_dir / f"{timestamp}_summary.md").write_text(doc, encoding="utf-8")
