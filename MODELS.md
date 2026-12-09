# Model research

**Checked: 9 December 2026**, against the live OpenRouter catalogue
(`GET https://openrouter.ai/api/v1/models`, 439 models) and with real paid calls.

Every number below was measured, not taken from a model card.

> **The catalogue has moved a long way.** `google/gemini-2.5-flash` no longer exists, and the
> DeepSeek, Qwen, GLM and Gemma families have all turned over. Anything chosen from memory
> would have been wrong, which is why the app populates its pickers live from the endpoint
> rather than shipping a fixed list.

---

## Recommended defaults

| Task | Model | Why |
| --- | --- | --- |
| **Geometry review** (structured JSON) | `google/gemini-2.5-flash-lite` | The only candidate that returned schema-valid JSON **without** needing its reasoning capped, and the cheapest of those that worked out of the box. $0.0009 a room. |
| **Vision OCR** (laser screen) | `google/gemini-2.5-flash-lite` | 19/20 on the synthetic screens — more than twice Apple's on-device recognizer — at $0.000048 an image. |
| **Inventory** (room photos) | `google/gemini-2.5-flash-lite` | Same model, same price, and it already handles photographs well. |

One model covers all three jobs. That was not the intention going in — it is simply what the
measurements said. The runners-up are listed in `DefaultModels` and appear in the app's
pickers, and the pickers are populated live, so none of this is baked into the build.

Total spent on this research: **$0.051**, against a $0.50 cap. Every figure is the
cost OpenRouter itself reported for each call.

---

## (b) and (c) — Vision: reading a laser meter's screen

### Method

Twenty synthetic Bosch DLR130K screens were rendered with Core Graphics
(`LaserLCDRenderer.swift`): true seven-segment digits, with the **unlit segments left faintly
visible**, which is what makes a real LCD hard to read and is exactly how an 8 comes to look
like a 0. The set covers metres, decimal feet and inches, and five photographic conditions —
clean, tilted, out of focus, with a specular highlight, and in poor light. Readings were
chosen to include the confusable digit shapes (8/0, 1/7, 5/6).

Regenerate them with `swift run housescan-samples laser-fixtures test-assets/laser`.

Each image went to each candidate with a strict JSON schema, `temperature: 0`. A reading
counts as correct only if it converts to within **1 mm** of the true value.

### Results

| Model | Correct | Accuracy | Cost for 20 images | Cost per reading |
| --- | --- | --- | --- | --- |
| `google/gemini-2.5-flash-lite` | 19/20 | 95% | $0.0009 | $0.000048 |
| `anthropic/claude-haiku-5.5` | 18/20 | 90% | $0.0029 | $0.000145 |
| `openai/gpt-5-nano` | 14/20 | 70% | $0.0054 | $0.000270 |
| `deepseek/deepseek-v4.1-flash-1017` | 12/20 | 60% | $0.0066 | $0.000330 |
| `qwen/qwen3-vl-30b-a3b-instruct` | 7/20 | 35% | $0.0014 | $0.000070 |
| **Apple Vision, on device** | **8/20** | **40%** | **$0.00** | **$0.00** |

The two leaders both failed only on the dimmest screen; Gemini read it as `102.8 in` instead
of `172.1 in`.

At $0.000048 a reading, a whole house of three hundred readings costs about **1.4 cents**.
Cost is not a reason to avoid the vision model here.

### The on-device recognizer, and why the planned fallback rule had to change

This is the most consequential finding of the research.

The original design was: run Apple's `VNRecognizeTextRequest` on device, and fall back to the
vision model **when its confidence is low**. Measured, that rule does not work.

```
Overall: 8/20 correct (40%)
  clean 4/10   tilt 2/3   blur 1/3   glare 1/2   dim 0/2
  Mean parse confidence when correct: 1.00 (lowest 1.00)
  Mean parse confidence when WRONG:   1.00 (highest 1.00)
```

**The confidence is identical whether it is right or wrong.** Some of the actual misreads:

| Screen shows | Vision read | Confidence |
| --- | --- | --- |
| `12.045 m` | `02.045 m` | 1.00 |
| `172.1 in` | `972.9 in` | 1.00 |
| `23.08 ft` | `29.00 FT` | 1.00 |
| `1.715 m` | `0.7 15 m` | 1.00 |
| `8.880 m` | *(nothing)* | 0.00 |

This is not a defect in Apple's recognizer so much as a mismatch: it is trained on typefaces,
and a seven-segment LCD is not one. The faint unlit segments give it extra strokes to find, so
it hallucinates a plausible digit and is entirely sure about it.

A `972.9 in` misread accepted at face value would put a wall **16 metres** out of place. In an
app whose whole purpose is an inch of accuracy, a confidence threshold alone is not a safe
gate.

**What the app does instead** (`OCRPipeline.swift`): the scan already says roughly how long
the wall is, and RoomPlan is normally within a couple of inches. So an on-device reading is
accepted only when it parses cleanly, shows its units, **and agrees with the scan to within
four inches**. Anything else goes to the vision model for a twentieth of a cent. The confident
`02.045 m` misread is caught immediately, because the scan says the wall is about 12 m.

On-device attempts are still logged at $0, so the ledger shows how often the fallback is
needed.

---

## (a) — Reasoning and structured JSON: the room review

### Method

The **real** review request was used, not a stand-in: the actual system prompt, the actual
compact room payload for the fixture Kitchen (2,403 prompt tokens), and the actual strict JSON
schema. Generate it with
`swift run housescan-samples review-request Kitchen review-request.json`.

A reply passes only if it contains all five required top-level keys and names no element id
that was not in the payload.

### First run — four of five models returned nothing at all

| Model | Result | Cost |
| --- | --- | --- |
| `google/gemini-2.5-flash-lite` | **valid**, 10 tasks, 1 issue | $0.00093 |
| `deepseek/deepseek-v4.1-flash-1017` | empty reply | $0.00296 |
| `z-ai/glm-5.3-flash` | empty reply | $0.00220 |
| `qwen/qwen4-35b-a3b` | empty reply | $0.00255 |
| `openai/gpt-5-nano` | empty reply | $0.00342 |

Diagnosing one of them explained all four:

```
deepseek/deepseek-v4.1-flash-1017, max_tokens 8192
  finish_reason:     length
  completion_tokens: 8192   (reasoning: 8192)
  content length:    0
  reasoning length:  31,954 characters
```

The model spent its **entire budget thinking** and never began its answer — and the call was
still billed. A reworded prompt would not have helped, because the prompt was never the
problem.

### Second run — reasoning capped, budget raised

With `max_tokens: 16000` and `reasoning: {max_tokens: 2000}`:

| Model | Valid JSON | Laser tasks | Reasoning tokens | Cost per review |
| --- | --- | --- | --- | --- |
| `z-ai/glm-5.3-flash` | yes | 5 | 150 | **$0.00065** |
| `google/gemini-2.5-flash-lite` | yes | 10 | n/a | $0.00093 |
| `openai/gpt-5-nano` | yes | 5 | 1,536 | $0.00103 |
| `qwen/qwen4-35b-a3b` | yes | 7 | 3,112 | $0.00206 |
| `deepseek/deepseek-v4.1-flash-1017` | yes | 7 | 5,818 | $0.00269 |

Every candidate works once given room. `z-ai/glm-5.3-flash` is marginally cheaper than
Gemini, but it needed the cap to answer at all; Gemini answered correctly under the default
settings, which is worth more in an app than a 28-hundredths-of-a-cent saving.

**Changes this forced in the code:**

1. Review requests use `max_tokens: 16000` with `reasoning: {max_tokens: 2000}`.
2. `ChatResponse.ranOutOfTokens` detects `finish_reason: length` with an empty message.
3. When the first attempt ran out of room, the single retry **raises the budget and caps the
   reasoning** instead of re-sending a scolding prompt.
4. A call that burned its budget without answering is recorded in the ledger as failed, with
   its cost, so it is visible rather than silent.

### Review quality

Gemini's review of the fixture Kitchen was sound. It noticed the doorway misalignment with the
Living Room that the fixture deliberately contains, prioritised the longest wall first with a
sensible reason, and gave instructions a person could follow:

> "Stand at the southwest corner and measure to the northwest corner along the west wall."

It did use two element ids from the **neighbouring** room — which is correct, since the
neighbour summaries carry their own tokens, and the cross-room checks need them.

---

## Selection criteria used

Filtered from the 439-model catalogue on:

- **Input modalities** — `image` required for the OCR and inventory tasks (275 models qualify).
- **Structured output** — `structured_outputs` in `supported_parameters` (361 text models).
- **Context length** — at least 32k; a room payload is ~2.4k tokens, and photographs add more.
- **Price** — blended as `prompt + 3 × completion`, since these tasks are output-heavy.
- **Excluded**: `:batch` variants (latency is user-facing here), `:free` tiers (rate limited
  and not dependable), and `~` aliases.

The same filter runs inside the app (`ModelCatalogue.candidates(for:)`), so the pickers show
exactly the models that can actually do each job.

---

## Reproducing this

```bash
swift run housescan-samples laser-fixtures test-assets/laser     # render the screens
swift run housescan-samples vision-ocr test-assets/laser .       # measure on-device Vision
swift run housescan-samples review-request Kitchen req.json      # dump the real review request
```

The two bake-off scripts that drive the paid calls are development scratch work and are not
part of the app. They read the key from `.env`; it is never printed, logged or committed.

## Spend

| Run | Cost |
| --- | --- |
| Vision OCR bake-off, 5 models × 20 images | $0.0172 |
| Room review bake-off, first attempt | $0.0121 |
| Diagnosing the empty replies | $0.0156 |
| Room review, reasoning capped | $0.0064 |
| API checks (cost reporting, catalogue) | $0.0001 |
| **Total** | **$0.0514** |

These are the per-call costs OpenRouter reported, summed. The account's own
`/credits` endpoint shows a larger lifetime total ($2.70 as of this run), which includes usage
from before this project started and so is not a measure of what this work cost.
