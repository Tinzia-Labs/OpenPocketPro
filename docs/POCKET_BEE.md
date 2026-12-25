# Pocket and Bee listening test

Keep private files under the ignored `data/comparison/` folder on the Mac, outside shared or cloud-synced folders. Keep personal details out of git, external transcripts, analytics and remote inference. Three paired samples are an initial screen. They cannot establish an overall winner.

## Match before scoring

1. Take 150 seconds each of technical discussion, ordinary conversation and noisy speech. Use the same interval for every system. Match the source clock and two distinctive spoken moments near opposite ends. Account for recorder clock offsets. Mark unaligned windows as unmatched. Keep a source hash, start, duration, device and transcript version locally.
2. Listen to the original before reading either transcript. Make a reference list of names, technical terms, values with units, corrections, negations and commitments. Flag unintelligible spans and exclude them from word scoring. Two listeners should resolve consequential disagreements when possible.
3. Use the actual Pocket transcript and the corresponding Bee text. Record correct occurrences divided by audible reference occurrences in each category. Count substitutions, omissions and additions separately. Flag each change to a task, owner, due date, quantity or decision. Flag wrong assignments separately from misspellings. Preserve missing denominators as unknown.
4. Log confirmed recording gaps in seconds separately from transcription misses. A silent or damaged interval needs independent evidence of what happened. Bee provides no audio in this setup. A gap in its text is an omission with unknown capture status. An ASR scouting pass can help locate passages but cannot serve as the reference or the product transcript.
5. For the summarizer-only comparison, freeze one transcript per excerpt. Use the same text and the exact prompt in [compare_pocket.py](../scripts/compare_pocket.py) for Qwen3 8B, Qwen3 14B and the single approved ChatGPT model. Check the input hashes before comparing. Score against what that input actually says. Keep input transcription errors in the transcript sheet.
6. Score Bee's existing summary against the audible reference as **end-to-end**. Use it only when the intervals align. If its summary covers more time, exclude out-of-window claims from scoring when attributable, otherwise mark the sample unmatched. Do not call them inventions. Keep these results separate from the controlled ranking.

## Scorecard

Use one row per system and excerpt. First list the expected facts and action items, then break each response into atomic claims. An action is complete only if its task, owner and stated deadline agree, including unknowns. Report missed actions even when the summary is otherwise fluent.

| Metric | Measurement |
| --- | --- |
| Factual precision | Supported claims / all checkable claims |
| Fact coverage | Correct expected facts / reference facts |
| Missed actions | Missing or materially wrong actions / reference actions |
| Invented details | Count claims absent from the evidence, including fabricated owners or deadlines |
| Contradictions | Count claims directly contradicted by the evidence |
| Consequential errors | Log exact timestamp and change to the follow-up, with severity |

Zero denominator means N/A. Retain counts for each clip and pool numerators and denominators only within the same evaluation mode. Do not average away a wrong technical instruction.

## Local execution

Use Python 3 and a loopback-only Ollama installation with both local models. The runner does not send anything to ChatGPT or Bee. It uses the two fixed local model tags, disables proxies and redirects, and refuses silent input changes. Supply one file named `transcript.txt` per sample.

```sh
python3 scripts/compare_pocket.py data/comparison/synthetic --synthetic
python3 scripts/compare_pocket.py data/comparison/technical
python3 scripts/compare_pocket.py data/comparison/ordinary
python3 scripts/compare_pocket.py data/comparison/noisy
```

For ChatGPT, use only the synthetic sample until the owner reviews and approves the exact selected transcript for one external request. Never send audio. Record the model and date with its response. No real content from the local test belongs in this document.

## Synthetic calibration

The public fixture in the runner covers a corrected unit, protocol versions, a proposed change, a passed snapshot and an untested restore. This in-session ChatGPT exercise is a scoring example, with the rubric visible. It is not an independent API call or evidence of real recording performance.

```json
{
  "facts": [
    "Lab cluster Cedar should use NFSv4.1, not NFSv3.",
    "The test used two 25 GbE links.",
    "The corrected copy size was 18 GiB.",
    "The snapshot succeeded.",
    "The restore has not been tested.",
    "SMB Multichannel next month was suggested but not approved."
  ],
  "actions": [
    {"task": "Verify the DS460C serial numbers", "owner": "Dev Ortiz", "due": "Tuesday 14:30 UTC"},
    {"task": "Send the checksum report to Mei Lin", "owner": "Rina Shah", "due": null}
  ],
  "uncertainties": ["No deadline was set for the checksum report."]
}
```

Manual calibration score for this example is 6/6 expected factual points, 0/2 missed actions, zero inventions and zero contradictions. Six points count the facts above and action details are graded separately. The corrected unit is GiB. Approving the switch, asserting a successful restore, or applying Tuesday's deadline to both tasks would each change a follow-up.

### Measured synthetic calibration

The local runner and the live OpenPocketPro ChatGPT plan connection used identical prompt and transcript text. Their input fingerprints matched. Each result is one run, scored with the model visible. Usefulness reflects whether the action list can be followed as written.

| Model | Facts covered | Missed commitments | Invented tasks | Elapsed | Usefulness |
| --- | --- | --- | --- | --- | --- |
| Qwen3 8B | 6/6 | 0/2 | 1 | 46.824 s | 1/5 |
| GPT-6.3-Astra | 6/6 | 0/2 | 0 | 9.634 s | 5/5 |

GPT-6.3-Astra kept the requested recipient and the unknown deadline in the action list. It distinguished the proposal from an approved change and the successful snapshot from an untested restore. Its elapsed time includes network and streaming time. Neither recording nor personal transcript content was part of the synthetic test.

The local Qwen3 8B run (model digest prefix `500a1f067a9f`, input fingerprint prefix `3e5b0e728707`) included 8.252 seconds of model loading. Two of its three proposed tasks were supported.

The extra task was consequential. The facts correctly said that the SMB Multichannel switch had no approval, yet the action list instructed someone to switch. Count this as one invented task that contradicts the evidence. The uncertainties also questioned the stated restore and approval status. The checksum recipient appeared only in the facts, and unknown values appeared as the string `"null"`. This single synthetic check cannot rank models on real recordings.

## Timing and usefulness

Use one frozen input per window. Record the model ID, digest where available, wall-clock seconds from request to complete response, load time if reported, and whether the model was already warm. Keep download time and transcription time separate. Compare Bee end-to-end time only if the recording stop and final summary times are observable. Otherwise record N/A. Score usefulness blind before revealing the model.

| Rating | What the reviewer can do with the result |
| --- | --- |
| 5 | Act on it immediately with every relevant task, owner and deadline supported |
| 4 | Act after minor wording edits |
| 3 | Recover the main point but recheck details in the source |
| 2 | Reconstruct a missed or materially wrong commitment |
| 1 | Discard it because a fabricated or contradictory instruction would mislead someone |

The Mac helper can benchmark the single public fixture before transferring its session to the server. Run `python3 scripts/compare_chatgpt_synthetic.py` to list models and add `--model SLUG --credits-off` only after verifying the usage settings. This runner accepts no recording, transcript path or free-text input. Never run it against a server-owned session. An input fingerprint must match the Qwen runs before comparing the results.

## Inference server follow-up, 2026-12-22

These controls contain no user audio or private transcript text. Both Qwen3
runs used the same fixture and prompt as the earlier ChatGPT control
(`3e5b0e728707`). A temporary CPU-only Ollama instance on the inference server used
three inference threads, 12,288 context tokens, temperature 0, thinking off,
JSON, and a 1,500 token output limit. It was removed after testing. The
normal GPU services remained available. Times include model loading.

| Control | Six target facts | Intended commitments present | Unsupported tasks | Time |
| --- | --- | --- | --- | --- |
| Qwen3 8B | 6/6 | 2/2 | 1 | 91.403 s |
| Qwen3 14B | 6/6 | 2/2 | 1 | 178.811 s |
| GPT-6.3-Astra, earlier approved synthetic result | 6/6 | 2/2 | 0 | 9.634 s |

8B converted a proposed protocol switch into a task, dropped the report
recipient from the action field and supplied literal null strings. 14B
kept both complete commitments but assigned the protocol requirement to
Rina without evidence that she took ownership. Both models unnecessarily
questioned facts that were explicit in the input. CPU timings are not GPU
latencies. There was no new external request.

### Two-voice speech control

Run `python -m lab.quality_probe` on the app host with the private STT,
Sortformer, ECAPA and Ollama environment loaded. The control uses eSpeak NG
and makes no library inserts. Two synthetic voices alternate across six
turns. Separate utterances enroll each voice in memory. Do not use this test
to infer recognition accuracy for actual people.

| Check | Measured result |
| --- | --- |
| Audio | 35.312 seconds |
| Whisper Large V3 Turbo | 35.150 s after VAD, 1.005 s decode, 0.0285 real-time factor |
| Word error rate | 2.38% using the repository word tokenizer |
| Time order and repetitions | Ordered, no repeated adjacent phrase run |
| Sortformer | Two groups, 6/6 correct turn midpoints after one-to-one mapping |
| ECAPA | 6/6 held-out utterances correctly matched with known turn boundaries, zero abstentions at 0.78 |
| Qwen3.5 9B | Both intended tasks extracted, neither proposal promoted to a task, one owner name misspelled |
| Candidate memories | Five of five extracted facts supported, five of six target facts covered |

The six target facts are cable count, backup day, untested restore, upgrade
approval status, copied amount and destination. The upgrade status was omitted.
The owner name error matters even with a low word error rate. Action counts
measure the action array before organizer review. These are single-run synthetic
measurements. Real Bee text, aligned intervals, reviewed speech, and confirmed
speaker labels are still required for a matched comparison.

The post-deployment repeat on `25867db` measured 1.576 seconds of
transcription time and 35.118 seconds after VAD on the same synthetic audio.
The word error rate, speaker results, action coverage, owner spelling issue
and five supported facts were unchanged. Latencies vary with concurrent work.

## Repeatable local scoring

Run `python -m scripts.score_clips` from the checkout with lab dependencies installed.
The first run freezes local source metadata, excerpt bytes and the exact prompt and
transcript digest in the ignored `data/comparison/cohort-v1.json`. Repeat runs reject
drift in those files or model input hashes. Keep that manifest and all reviews
local. To change a window, use a fresh versioned root as the argument. Never
overwrite originals. The public synthetic transcript must match the repository
control. Include the six-turn synthetic speaker test above and record the actual
speaker count for each real window. Until a real multi-speaker window is confirmed,
report that part as outstanding.

Place one reviewed `review.json` under `<clip>/reviews/<system-run>/` per mode.
No review means unscored. Include `"aligned": true` only after verifying boundaries.
Store timestamped reference decisions locally. Keep observed and reported deadlines
separate. Use a pair of integers for each rate, correct count followed by total.
With no opportunities use `[0,0]`, which prints as null. Rates range from 0 to 1.

- For `speech`, put the aligned and intelligible portions of both texts in
  `reference.txt` and `hypothesis.txt` next to the review. Exclude confirmed missing
  audio from both. The script computes word error rate with the lab tokenizer.
  Supply `terms`, `names`, `numbers`, `dates`, `turns` (correct midpoint cluster
  after one-to-one mapping), `speakers` (correct identities), integer
  `followup_errors` and `confirmed_missing_seconds` (null if unknown). Never infer
  missing audio from Bee text alone. Midpoint accuracy does not measure overlap duration.
- For `controlled`, copy the exact `input_sha256` from the verified output.
  Use `end-to-end` for Bee on its own transcription. Supply pairs for `claims`
  (supported / checkable), `facts`, `actions`, `deadlines` and `memories` (correct /
  expected), and `memory_precision` (supported / emitted). Include integer
  `invented` and `contradictions`. Rate `usefulness` from 1 (misleading) to 3
  (usable after correction) to 5 (ready without edits). Compare the controlled
  summaries against the shared text, then compare end-to-end performance against
  the original audio. Keep the results separate.
- Record `seconds`, `peak_ram_mib` and `peak_vram_mib` only when measured.
  Include the host, model digest, warm/cold condition and speaker count in local notes.
  New Ollama results also capture token counts, evaluation durations and weight size.
  Model size is not a peak memory measurement. The score command makes no inference calls.
