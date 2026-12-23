import json
import pytest
from scripts.score_clips import CLIPS, SAMPLE, SPEECH, SUMMARY, lock, run, score


def test_lock_rejects_changed_clip_or_result(tmp_path):
    for name in (*CLIPS, "synthetic"):
        folder = tmp_path / name
        folder.mkdir()
        (folder / "transcript.txt").write_text(SAMPLE)
        (folder / "source.json").write_text('{"seconds":150}')
        (folder / "listen.mp3").write_bytes(b"fixture")
    first = lock(tmp_path)
    assert lock(tmp_path) == first
    folder = tmp_path / CLIPS[0]
    (folder / "qwen3-8b.json").write_text(json.dumps({"input_sha256": "stale"}))
    with pytest.raises(ValueError, match="frozen input"):
        run(tmp_path)
    (folder / "listen.mp3").write_bytes(b"changed")
    with pytest.raises(ValueError, match="Cohort changed"):
        lock(tmp_path)


def test_speech_is_separate_from_missing_capture(tmp_path):
    (tmp_path / "reference.txt").write_text("One two three four")
    (tmp_path / "hypothesis.txt").write_text("one three four")
    row = dict.fromkeys(SPEECH, [0, 0])
    row.update(mode="speech", aligned=True, confirmed_missing_seconds=None, followup_errors=1)
    result = score(row, {"seconds": 150}, tmp_path)
    assert result["wer"] == 0.25 and result["terms"] is None
    assert result["confirmed_missing_seconds"] is None and "actions" not in result
    row.update(confirmed_missing_seconds=151)
    with pytest.raises(ValueError):
        score(row, {"seconds": 150}, tmp_path)


def test_modes_and_counts(tmp_path):
    row = dict.fromkeys(SUMMARY, [1, 2])
    row.update(aligned=True, mode="controlled", invented=1, contradictions=0, usefulness=3, input_sha256="a")
    result = score(row, {"input_sha256": "a"}, tmp_path)
    assert result["actions"] == .5 and result["missed_actions"] == 1
    assert result["missed_deadlines"] == 1 and "wer" not in result
    with pytest.raises(ValueError, match="Mismatched"):
        score(row, {"input_sha256": "b"}, tmp_path)
    row["mode"] = "end-to-end"
    assert score(row, {}, tmp_path)["mode"] == "end-to-end"
    row["aligned"] = False
    with pytest.raises(ValueError, match="alignment"):
        score(row, {}, tmp_path)
    row.update(aligned=True, facts=[3, 2])
    with pytest.raises(ValueError, match="More correct"):
        score(row, {}, tmp_path)
