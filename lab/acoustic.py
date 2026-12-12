"""English CTC second opinion. No training and no text generation."""

import json
import re

import numpy as np


def log_probability(logp, tokens, blank=0):
    """Sum over all valid time alignments, including repeated labels."""
    labels = np.full(2 * len(tokens) + 1, blank, dtype=int)
    labels[1::2] = tokens
    skip = (labels[2:] != blank) & (labels[2:] != labels[:-2])
    state = np.full(len(labels), -np.inf)
    state[0] = 0.0
    for frame in logp:
        nxt = state.copy()
        nxt[1:] = np.logaddexp(nxt[1:], state[:-1])
        nxt[2:] = np.logaddexp(nxt[2:], np.where(skip, state[:-2], -np.inf))
        state = nxt + frame[labels]
    return float(np.logaddexp.reduce(state[-2:]))


class Acoustic:
    def __init__(self, folder):
        import onnxruntime as ort

        options = ort.SessionOptions()
        options.intra_op_num_threads = 4
        self.model = ort.InferenceSession(
            str(folder / "acoustic.onnx"), options, providers=["CPUExecutionProvider"]
        )
        self.vocab = json.loads((folder / "vocab.json").read_text())

    def compare(self, samples, first, second):
        # Strip sentence punctuation only. Never silently discard digits or
        # identifiers this character model cannot score.
        def encode(text):
            text = re.sub(r"[.,!?]", "", text.upper())
            return [self.vocab[c] for c in "|".join(text.split())]

        try:
            a, b = encode(first), encode(second)
        except KeyError:
            return None
        if a == b or not a or not b or len(samples) < 400:
            return None
        x = (samples - samples.mean()) / np.sqrt(samples.var() + 1e-7)
        logits = self.model.run(None, {"input_values": x[None].astype(np.float32)})[0][
            0
        ]
        logp = logits - np.logaddexp.reduce(logits, axis=1, keepdims=True)
        delta = log_probability(logp, b) - log_probability(logp, a)
        return round(delta, 3) if np.isfinite(delta) else None
