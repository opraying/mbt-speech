# Offline transcription

The example runs entirely on-device. It reads a local mono 16 kHz PCM16 WAV, plans parts and chunks, and prints both raw and cleaned results. It does not record, download, or call Sendpoint. The following paths reuse existing files on a Sendpoint development machine. Any directory containing the same trusted assets works.

```sh
cd ~/code/mbt-speech
export SPEECH_TEST_LIB="$HOME/code/sendpoint/vendor/sherpa-onnx/lib"
export SPEECH_TEST_MODEL="$HOME/Library/Caches/app.sendpoint/models/parakeet-unified-en-0.6b-int8"
export SPEECH_TEST_VAD="$HOME/Library/Caches/app.sendpoint/models/silero_vad.onnx"

moon test --target native
moon run examples/transcribe --target native -- \
  "$SPEECH_TEST_LIB" "$SPEECH_TEST_MODEL" parakeet "$SPEECH_TEST_VAD" \
  "$SPEECH_TEST_MODEL/test_wavs/0.wav"
```

For independent setup use the [sherpa-onnx 2.0.4 shared libraries](https://github.com/k2-fsa/sherpa-onnx/releases/tag/v2.0.4), [Parakeet Unified English INT8 export](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming.tar.bz2) and optional [Silero file](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx). The library directory must contain both ONNX Runtime and the sherpa C API. Tested on macOS arm64. The C declarations are a subset of [the upstream header](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/sherpa-onnx/c-api/c-api.h) under [Apache 2.0](../../SpeechSherpa/include/LICENSE). The loader checks the version before creating model objects. No model or binary is checked in.

- Use a dash in place of the Silero file to disable detection. The level gate still runs. Supply Silero for long takes as chunks need detected gaps. Without usable gaps a long input can decode in one piece.
- Add integer sample marks after the filename. A mark at two seconds is 32000. For Sendpoint's 20 ms frame counts multiply by 320. Marks and timestamps include any pre-roll already in the buffer.
- Set `SPEECH_HINTS=Sendpoint,MoonBit` for the example's optional four-path beam search at 1.5. Otherwise it uses greedy decoding. The vocabulary experiment is specific to the Parakeet export. Use single ASCII identifiers up to 128 characters. Unsupported hints fail explicitly.
- The alternative `qwen3` uses the conv_frontend, tokenizer and INT8 encoder and decoder layout. Its model loading and inference still need a real fixture. Its pause policy has pure tests.

## Embedding in a host

Open one `Engine` per worker with explicit library and model directories. Use the same handle for multiple takes. Call it serially off the UI thread and close it when done. Closing is idempotent. The synchronous API has no cancellation or microphone ownership. Pass normalized mono samples as `FixedArray[Float]` to `transcribe`, or a file to `transcribe_wav`. A positive boost selects beam search when opening Parakeet. Pass a fresh hints list per call. The host owns term selection and any personal data.

Each successful call returns one part per marked interval, including empty parts. Associate notes by part index. Each part may contain multiple model calls. Preserve `segment.raw` for exact decoder output. `part.text()` trims and joins nonempty chunks for display. Token timestamps, when available, are absolute seconds from the start of the take. Spans are half-open sample ranges.

Pass `transcript.heard()` to the text layer for silence filtering. It is unknown when detection was skipped or unavailable. The gate distinguishes a very quiet skipped clip from a model error. An explicit detector load failure is an error so the host can decide whether to retry without detection.

## Verification

The native fixture test activates when SPEECH_TEST_LIB and SPEECH_TEST_MODEL are set. It exercises repeated inference, token extraction, hints, invalid hints, silence and double close. The model directory must include test_wavs/0.wav. The pure packages and failure tests run without assets.

Before changing a consumer, replay a shared fixture with hints off through both entry points. Compare raw and final strings for each part, including empty ones. In the initial macOS comparison the Parakeet sample matched Sendpoint, as did a doubled sample with one second of trailing silence per copy and marks at 128000 and 129600. Both marks snapped to sample 128992 in the new runner. This is a small parity check, not a speech accuracy benchmark.
