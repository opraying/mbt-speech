# Local speech in MoonBit

Draft for discussion · v0.1

## Implementation status

The [native example](examples/transcribe/README.md) covers file inference and vocabulary hints. The [macOS session](SpeechMacOS/README.md) adds capture, cache management, model loading, cancellation and background decoding. Final results preserve user part boundaries. Incremental results during capture and live vocabulary boosting remain future work.

## First consumer contract

An independent command-line program should be able to transcribe a local WAV file, supply optional vocabulary, inspect timed results and score them without importing Sendpoint, opening a microphone or loading a UI. A live session should feed the same recognition and rendering path. Once the requested models are installed, transcription works offline.

## Boundaries

- **Audio** supplies PCM, sample rate and a monotonic sample position. The macOS adapter owns device changes, conversion and pre-roll. A file source and an in-memory source work without microphone permission.
- **Detection** consumes levels and speech spans. Pure MoonBit decides gating, release tails, pause cuts and chunk limits. A detector can be unavailable, report silence or report speech. Preserve those distinctions.
- **Recognition** owns model instances and returns structured raw text, audio ranges and available evidence. Keep sherpa-onnx handles and memory ownership inside the adapter. Start with Parakeet English and Qwen3-ASR. Expose support for vocabulary, timings and partial results explicitly. Missing confidence stays unknown. The caller chooses cache location and authorizes downloads.
- **Session** schedules work, accepts boundary marks, and reports actual cut positions with stable segment IDs. Finishing drains outstanding work. Cancellation discards late results. An internal chunk boundary never creates an application note.
- **Text** renders a single decode. Verbatim returns the exact decoder string, including any punctuation or omissions the model already produced. Dictation can filter silence phrases, remove hesitations, adjust casing and apply explicit replacements. English rules require opt-in. Later formatting of numbers, paragraph commands and self-corrections must preserve meaning, especially negation. Keep raw output available.
- **Evaluation** replays identical input and scores raw recognition against spoken words and formatted text against intended output. Record model hash, decoder settings, vocabulary version, hardware and timings.

Sendpoint owns shortcuts, selection and Accessibility context, note routing, paste, UI, preferences and retention policy. It supplies terms and timestamped marks. No app-specific configuration, storage paths or event bus enter the pure packages.

## Personal vocabulary

Start with a spelling, optional spoken aliases and an optional hint strength. The caller supplies a short relevant list per request. Adapt hints to the recognizer, initially Parakeet beam search or Qwen prompt terms. A hint changes decoding preference. Model parameters remain frozen.

An optional pronunciation clip belongs to a local speaker profile. Use it to reproduce mistakes and compare hint settings on other sentences. Pair difficult terms with ordinary sound-alikes to measure overcorrection. Adding a term requires no recording. The host controls confirmation, deletion and persistence. No automatic audio retention or model training.

## Quality gates

Keep a personal development split and an untouched personal holdout. Evaluate general defaults separately on speakers absent from tuning, including multiple Indian English speakers and other accents. Report per-speaker and per-condition results alongside the aggregate. Compare the same clips with personalization off and on.

Track normalized word error rate, exact term spelling, false vocabulary insertions, number and negation errors, silence false positives and intended-text edits. Keep normalization rules versioned. Time warm decode separately from model load and live release-to-final latency. Replay key timestamps and pre-roll for endpoint tests. Finished WAVs alone cannot establish microphone capture quality.

## Migration order

1. Establish pure packages and reference tests. Keep Sendpoint unchanged during initial comparison.
2. Capture baseline results with Sendpoint's file probe. Build a standalone sherpa file runner and compare raw transcripts, empty parts and cuts on identical fixtures.
3. Move gating and chunk planning to MoonBit behind parity tests. Migrate Sendpoint to the library and remove duplicate implementations as each path passes.
4. Add live capture and session scheduling, including cancellation, route changes and late events. Verify against both single-take and multi-part workflows.

## Decisions to revisit

- Is a stable final transcript per pause sufficient for v1, or must consumers receive revisable partial text?
- Should an explicit spoken punctuation command require an opt-in mode?
- How much extra release latency is acceptable for vocabulary improvements on a typical laptop?
