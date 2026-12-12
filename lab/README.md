# Lab 1 · When should a recognizer trust a name?

Start with one question. If two sentences sound alike, which evidence should change the spelling? Predict the answer before reading the [observations](RESULTS.md).

This is an English research harness. The package code for selecting hints, scoring words and reviewing edits is MoonBit. A small native [bridge](bridge/main.mbt) calls those packages. Python hosts experimental model integrations so we can discard losing approaches cheaply. No microphone, UI, training, or app runtime is involved.

## Four ideas

1. **Search and vocabulary.** Parakeet predicts tokens from the recording and the prefix decoded so far. Greedy decoding commits to one path. Four-path modified beam search keeps multiple partial hypotheses alive. A vocabulary bonus rewards paths matching pieces of a term. Conceptually, rank by model log score plus a weighted hint score. This is an intuition for search, not a calibrated probability. A pruned spelling may never come back. A large bonus can make an ordinary phrase disappear. Inspect [pieces and decode](experiment.py) and the [sherpa NeMo implementation](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/sherpa-onnx/csrc/offline-recognizer-transducer-nemo-impl.h). This lab approximates tokenization using token order, specific to this export.
2. **Context.** A caller supplies a title or project name along with a glossary. [MoonBit](../SpeechVocabulary/context.mbt) matches complete identifiers, deduplicates and caps the list. The resulting hints go into the decoder for this stream. Compare the same audio with and without the project in view. Never use a reference transcript to generate context.
3. **Acoustic rescoring.** [Wav2Vec2](https://huggingface.co/facebook/wav2vec2-base-960h) outputs scores for letters, word separators and a blank at each time step. CTC collapses adjacent repeats, then drops blanks. For example, A A blank B and A blank B B both spell AB. A blank A spells AA. [The forward algorithm](acoustic.py) adds the probabilities of all valid alignments using log space to avoid underflow. A small [test](test_acoustic.py) enumerates all 27 paths for three frames and checks the sums. Read [Sequence Modeling With CTC](https://distill.pub/2017/ctc/) and trace one row by hand.
4. **Editing.** A text-only [Qwen2.5 1.5B Instruct](https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF) receives the deterministic English cleanup result. It cannot listen again. Freeze the prompt, use greedy generation, cap output and compare with a cheap baseline. [Review](../SpeechText/review.mbt) only accepts surrounding whitespace, initial capitalization and an optional final period. Preserve the raw result. Even these edits can matter in code. No experimental output is pasted.

## Replay on macOS

Requires MoonBit, uv, Python 3.11–3.13, llama.cpp with llama-completion, ffmpeg and macOS voices Samantha, Daniel, Karen and Rishi. Run from the repository root. Internet is required for initial dependency and model downloads. Keep all data and results outside the checkout. The local lab passes text through process arguments, so use non-sensitive examples.

```sh
moon build --target native lab/bridge
moon test --target native
moon test --target js
uv run lab/test_acoustic.py

D="$HOME/Library/Caches/mbt-speech/lab"
P="$HOME/Library/Caches/app.sendpoint/models/parakeet-unified-en-0.6b-int8"
mkdir -p "$D"
root="$PWD"
(cd "$P" && shasum -a 256 -c "$root/lab/parakeet.sha256")
(cd "$D" && shasum -a 256 -c "$root/lab/models.sha256")
uv run lab/experiment.py --synthetic --model "$P" --output "$D/results.json"
python3 lab/report.py "$D/results.json"
python3 lab/cleanup.py "$D/cleanup.gguf" "$D/cleanup.json"
```

For a fresh setup, extract the [Parakeet Unified offline archive](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming.tar.bz2) anywhere and set P to the directory containing tokens.txt. Save the [quantized acoustic model](https://huggingface.co/Xenova/wav2vec2-base-960h/resolve/main/onnx/model_quantized.onnx) as acoustic.onnx, [vocabulary](https://huggingface.co/Xenova/wav2vec2-base-960h/resolve/main/vocab.json) as vocab.json and [Q4_K_M weights](https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf) as cleanup.gguf under D before verifying. Use --skip-acoustic to omit CTC. The text experiment is independent.

Replace --synthetic with --data followed by a directory containing mono 16 kHz PCM16 WAVs (up to 60 seconds) and references.jsonl. Use --terms followed by single ASCII identifiers to replace the default glossary. The first two fields below are required. Context is optional. Supply expected terms separately for scoring, including an empty list for negative examples. This lab scores verbatim recognition only on WAVs. Intended text is evaluated separately on the fixed cleanup examples.

```json
{"audio":"01.wav","verbatim":"Open MoonBit.","context":"MoonBit workspace","expected":["MoonBit"]}
```

## Exercises

- Hold the recording fixed. Change only the context for one row and predict which paths change. Check the recorded hints and the output.
- Inspect a negative CTC delta. It equals log P(context transcript | audio) minus log P(beam transcript | audio) under the second model. Negative favors plain beam. Zero, an unsupported alphabet, or identical normalized text leaves the contextual result intact. This is a whole-sentence challenger. A mistake elsewhere can outweigh the target word. No cross-model probability calibration is assumed.
- Find a valid edit rejected by the guard. Write a counterexample where approving that class of edit loses meaning. For instance, compare an accidental repeat with “very very important.”
- Freeze a candidate before testing a fresh speaker. Compare the same recordings in each condition. Analyze regressions by speaker, microphone and task. Never count reused audio as independent evidence.
