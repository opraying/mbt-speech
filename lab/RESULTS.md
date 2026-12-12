# Lab 1 observations

Exploratory development run on Apple M5, 32 GB, CPU Parakeet Unified English INT8, four threads, sherpa-onnx 2.0.4. No human recordings. Four macOS voices each read six sentences. Two sentences per voice were replayed with a different title, giving 32 cases from 24 distinct clips. Exact spelling includes capitalization. A false hit means at least one exact target name in a negative case. The two glossary terms were Sendpoint and MoonBit.

| Decoder | Exact terms / 24 | False hits / 20 | Word edits / 244 | Median decode ms |
|---|---:|---:|---:|---:|
| Greedy | 0 | 0 | 49 | 83 |
| Beam only | 0 | 0 | 49 | 128 |
| Fixed 1.5 | 23 | 0 | 25 | 274 |
| Fixed 2 | 24 | 2 | 23 | 264 |
| Context 2 | 16 | 1 | 28 | 202 |
| Fixed 4 | 24 | 8 | 39 | 285 |
| Context 2 with CTC challenger | 12 | 0 | 34 | — |

Word scoring ignores case and punctuation except ASCII apostrophes. Digit and spoken forms differ. Timing counts unique decodes per condition including padding, excluding model load. The CTC row has no end-to-end timing. Timing is illustrative, with a single pass in fixed order. A spelling miss can be just casing. The same audio in two contexts can count twice.

**What changed our minds.** Plain beam did little. Fixed 2 minimized word edits, but fixed 1.5 avoided two unwanted insertions for one fewer exact term. Context missed every target in the deliberately uninformative title. A two-tier glossary with a small persistent list and project-specific additions is worth testing. The CTC challenger removed one false hit at the cost of four correct spellings. It cannot distinguish case. In the first iteration an abstention fell back to plain beam and lost two more spellings. We corrected that rule and replayed the same fixtures. This makes the data development evidence only.

## Text-only experiment

Ten hand-authored English cases, one exact intended reference each. Qwen2.5 1.5B Instruct Q4_K_M, llama-completion build 12774, temperature zero. Median process time was 418 ms including startup. The deterministic baseline matched 2, adding a final period when the last character was alphanumeric matched 8, the model matched 8 and the guarded model matched 7. Several targets deliberately test punctuation. This does not establish general editing quality.

The model fixed “I think I think this works” and the guard rejected the deletion. It also produced “Let's ship on Tuesday, sorry, on Wednesday.” The guard rejected that too. Exact match alone conflates harmless variation, wrong facts and unsupported deletions. Keep a separate human judgment for ambiguity. No semantic rewriting is enabled.

## Next decision

Test light boosting against greedy and unhinted beam on real speech. Keep an untouched holdout. Audit every changed number, negation and identifier, missing boundary word and false insertion. Review blind pairs for meaning and editing effort. Report per-speaker counts, release-to-paste latency and memory alongside corpus scores. A single critical meaning regression warrants investigation before enabling automatic edits. This experiment has no live capture or insertion data.
