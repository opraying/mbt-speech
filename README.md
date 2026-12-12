# mbt-speech

Local speech recognition and dictation tools for MoonBit. The first release is in development. Five pure MoonBit packages support native and JavaScript. The native sherpa-onnx adapter transcribes local audio without Python. The optional macOS adapter handles live capture, model caching and background recognition.

| Package | Available today |
| --- | --- |
| `opraying/speech/SpeechCore` | Inspect parts, decoder segments, token times and detector evidence |
| `opraying/speech/SpeechDetection` | Gate audio, place release tails, snap user marks and plan decoder chunks |
| `opraying/speech/SpeechSherpa` | Synchronous engines and asynchronous workers with optional Silero detection |
| `opraying/speech/SpeechMacOS` | Capture, download, cache, cancel and deliver typed session events |
| `opraying/speech/SpeechText` | Render one raw transcript verbatim or apply optional dictation cleanup |
| `opraying/speech/SpeechEval` | Score token edits and aggregate word error rate across clips |
| `opraying/speech/SpeechVocabulary` | Select contextual hints and encode Parakeet identifiers |

Start with the [native transcription example](examples/transcribe/README.md) for setup and the [live session guide](SpeechMacOS/README.md) for interactive use.

For example, import `opraying/speech/SpeechText` in your MoonBit package and render the same decode twice.

```mbt
let raw = "Um, i agree."
let original = @SpeechText.render(raw, Verbatim)
let cleaned = @SpeechText.render(raw, Dictation, english=true)
// original = "Um, i agree."
// cleaned = "I agree."
```

Run `moon test --target native` and `moon test --target js`. No model, device or network access is required for these tests.

Read the [initial specification](SPEC.md) and [first recording session](RECORDING.md). Keep personal data outside this checkout.

The microphone, download, detection, segmentation, native configuration and text code and tests are adapted from [Sendpoint](https://github.com/saiashirwad/sendpoint/tree/1758fe8/core) under the [MIT license](LICENSE).

The optional [local research lab](lab/README.md) compares vocabulary hints, contextual decoding, CTC rescoring and guarded language-model cleanup. See the [initial observations](lab/RESULTS.md) for limitations.
