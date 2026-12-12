# mbt-speech

Local speech recognition and dictation tools for MoonBit. The first release is in development. This checkout contains four independently usable pure packages. Microphone capture and model inference are planned.

| Package | Available today |
| --- | --- |
| `opraying/speech/SpeechDetection` | Decide how much audio to keep after release from 20 ms frame levels |
| `opraying/speech/SpeechText` | Render one raw transcript verbatim or apply optional dictation cleanup |
| `opraying/speech/SpeechEval` | Score token edits and aggregate word error rate across clips |
| `opraying/speech/SpeechVocabulary` | Select glossary identifiers from caller-supplied context |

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

The release-tail and text algorithms and tests are adapted from [Sendpoint](https://github.com/saiashirwad/sendpoint/tree/1758fe8/core) under the [MIT license](LICENSE).

The optional [local research lab](lab/README.md) compares vocabulary hints, contextual decoding, CTC rescoring and guarded language-model cleanup. See the [initial observations](lab/RESULTS.md) for limitations.
