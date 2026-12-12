# A live session on macOS

Use `opraying/speech/SpeechMacOS` from a native macOS host linked with AVFoundation, AudioToolbox, CoreAudio and Foundation. Give the host a microphone usage description and the audio input entitlement where required. The adapter has one process-wide input device, model fetch and live session. Only call the session from your main thread. Independent file jobs can use `SpeechSherpa.Engine` or `SpeechSherpa.Worker` directly.

## Lifecycle

1. Obtain `@speech.Session::shared()`. Create a `@speech.Cache` with `root` pointing at a writable model cache and `library` at the folder containing both sherpa-onnx 2.0.4 dylibs. See the [local runtime setup](../examples/transcribe/README.md).
2. Call `session.prepare(cache, ParakeetEn)` or choose `Qwen3`. Use `download=false` on startup to prohibit automatic network access. `cache.ready(model)` checks the expected files, including Silero. The model registry lives in SpeechCore. A missing Silero download permits a degraded level-only fallback. Use `microphone=false` for a PCM-only session.
3. After each command, schedule a main-loop timer while `session.pending()` is true. Call `session.poll()` every 10–20 ms. Preparation reports Preparing, optional Downloading(percent), then Ready or Unavailable. Polling only delivers events on your own thread. Stop the timer when pending becomes false, including while just recording.
4. On Ready you can call `session.set_warm(true)` for 450 ms of pre-roll on eligible devices. Bluetooth inputs stay cold. Start with `session.start(take)`, using a unique integer per recording. The meter is `@speech.level()` and the current position is `@speech.frames()` in 20 ms frames, including pre-roll.
5. On key release call `session.finish(take, marks=marks[:])` and resume polling. Marks are 16 kHz sample offsets, so multiply each frame index by 320. The tail is adaptive. A completed take reports Final(take, transcript). Process one note per part, never one per model chunk. The other terminal outcomes are MicFailed and DecodeFailed.
6. Call `session.cancel()` to discard a take, including pending output. It cannot interrupt a running ONNX kernel. Its result is discarded and subsequent work waits for the worker to be free. `session.close()` also abandons preparation, disables warm capture and releases the session's worker.

A PCM source can use `session.submit(take, samples, marks=marks[:])` after Ready. The PCM is copied. For a command-line process with no active session, `session.transcribe_file(cache, model, path)` runs the same asynchronous pipeline to completion and converts supported AVAudioFile inputs to mono 16 kHz. This convenience method blocks and never requests microphone permission.

## Scheduling and boundaries

The main thread owns the session state, level gate, pause planner and construction of typed transcript objects. AVAudioEngine provides audio on its tap thread. NSURLSession downloads assets to staging paths. A worker initializes the model and runs VAD and each decoder call on background threads, one operation at a time per worker. It owns native copies during inference. Each job retains its worker until completion, even if the caller switches models or closes the session.

The live session currently uses greedy decoding after release. It does not emit partial hypotheses during recording. The offline engine additionally supports opt-in Parakeet vocabulary boosting. Neither layer stores recordings or accesses the focused application.

## Verification

Set the three SPEECH_TEST variables from the [example](../examples/transcribe/README.md) to enable offscreen cached-model tests. They cover loading, file conversion, silence, cancellation and a replacement take. No automated test opens the microphone.

For the optional bilingual Qwen test, set `SPEECH_TEST_QWEN` to the extracted Qwen model directory containing `test_wavs/codeswitch.wav`. This test requires a cached Silero model and prohibits downloads.
