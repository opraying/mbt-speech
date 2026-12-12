# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["sherpa-onnx==2.0.4", "numpy==2.3.5", "onnxruntime==1.23.2"]
# ///
"""Run from repository root with uv run lab/experiment.py --help."""

import argparse
import itertools
import json
import re
import subprocess
import time
import wave
from pathlib import Path

import numpy as np
from acoustic import Acoustic
from fixtures import generate

ROOT = Path(__file__).resolve().parents[1]
BRIDGE = ROOT / "_build/native/debug/build/lab/bridge/bridge.exe"
CACHE = Path.home() / "Library/Caches/mbt-speech/lab"


def mbt(*args):
    return subprocess.check_output([BRIDGE, *args], text=True).removesuffix("\n")


def pieces(ids, term):
    # Approximate BPE using the exported Parakeet token ordering. This
    # heuristic is model-specific. Verify the pieces round-trip exactly.
    seq = list("▁" + term)
    while len(seq) > 1:
        rank, i = min(
            (ids.get(x + y, float("inf")), i)
            for i, (x, y) in enumerate(itertools.pairwise(seq))
        )
        if rank == float("inf"):
            break
        seq[i : i + 2] = ["".join(seq[i : i + 2])]
    if not all(t in ids for t in seq):
        raise ValueError(f"Unsupported term {term!r}")
    return " ".join(seq)


def engine(folder, beam, weight):
    import sherpa_onnx

    paths = {
        key: str(folder / f"{key}.int8.onnx")
        for key in ("encoder", "decoder", "joiner")
    }
    return sherpa_onnx.OfflineRecognizer.from_transducer(
        **paths,
        tokens=str(folder / "tokens.txt"),
        num_threads=4,
        model_type="nemo_transducer",
        provider="cpu",
        max_active_paths=4,
        decoding_method="modified_beam_search" if beam else "greedy_search",
        hotwords_score=weight,
    )


def read(path):
    with wave.open(str(path)) as f:
        if (f.getnchannels(), f.getframerate(), f.getsampwidth()) != (1, 16000, 2):
            raise ValueError("Expected mono 16 kHz PCM16")
        if not 0 < f.getnframes() <= 16000 * 60:
            raise ValueError("Lab accepts clips up to 60 seconds")
        return (
            np.frombuffer(f.readframes(f.getnframes()), dtype="<i2").astype(np.float32)
            / 32768
        )


def decode(model, x, hints):
    start = time.perf_counter()
    stream = model.create_stream(hotwords=hints) if hints else model.create_stream()
    stream.accept_waveform(16000, np.pad(x, (0, max(24000 - len(x), 0) + 6400)))
    model.decode_stream(stream)
    return stream.result.text.strip(), round((time.perf_counter() - start) * 1000, 1)


def run(args):
    folder = args.data
    if args.synthetic:
        folder = args.cache / "synthetic"
        generate(folder)
    rows = [
        json.loads(line)
        for line in (folder / "references.jsonl").read_text().splitlines()
    ]
    if not rows or any(r.get("verbatim") is None for r in rows):
        raise ValueError(
            "Supply a verbatim reference for each clip, including empty silence"
        )
    terms = args.terms
    if any(not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*", t) for t in terms):
        raise ValueError("Use single ASCII identifiers in this English lab")
    ids = {
        s: int(i)
        for s, i in (
            line.rsplit(maxsplit=1)
            for line in (args.model / "tokens.txt").read_text().splitlines()
            if line.strip()
        )
    }
    tokens = {term: pieces(ids, term) for term in terms}
    audio = {
        name: read(folder / name) for name in dict.fromkeys(r["audio"] for r in rows)
    }
    for row in rows:
        row["hints"] = mbt("hints", row.get("context", ""), *terms).splitlines()
        row["runs"] = {}
    for label, beam, weight in [
        ("greedy", False, 0),
        ("beam", True, 2),
        ("light", True, 1.5),
        ("fixed", True, 2),
        ("context", True, 2),
        ("strong", True, 4),
    ]:
        recognizer = engine(args.model, beam, weight)
        cache = {}
        for row in rows:
            name = row["audio"]
            active = (
                row["hints"]
                if label == "context"
                else terms
                if label in ("fixed", "strong", "light")
                else []
            )
            hints = "/".join(tokens[t] for t in active)
            if (name, hints) not in cache:
                cache[name, hints] = decode(recognizer, audio[name], hints)
            text, ms = cache[name, hints]
            row["runs"][label] = {"text": text, "ms": ms}
        del recognizer
        print(label, "done", flush=True)
    if not args.skip_acoustic:
        acoustic = Acoustic(args.cache)
        for row in rows:
            runs = row["runs"]
            a, b = runs["beam"]["text"], runs["context"]["text"]
            delta = acoustic.compare(audio[row["audio"]], a, b)
            # Diagnostic challenger only. A tie or unsupported alphabet abstains.
            runs["ctc"] = {
                "text": a if delta is not None and delta < 0 else b,
                "delta": delta,
            }
    for row in rows:
        for result in row["runs"].values():
            norm = lambda s: " ".join(re.findall("[a-z0-9']+", s.lower()))
            err, n = mbt("score", norm(row["verbatim"]), norm(result["text"])).split()
            result.update(errors=int(err), words=int(n))
    args.output.write_text(json.dumps(rows, indent=2) + "\n")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    source = p.add_mutually_exclusive_group(required=True)
    source.add_argument("--synthetic", action="store_true")
    source.add_argument("--data", type=Path)
    p.add_argument("--model", type=Path, required=True)
    p.add_argument("--cache", type=Path, default=CACHE)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--terms", nargs="+", default=["Sendpoint", "MoonBit"])
    p.add_argument("--skip-acoustic", action="store_true")
    run(p.parse_args())
