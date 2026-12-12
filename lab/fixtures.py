"""Create a development set locally, without playing sound or opening a mic."""

import json
import subprocess
import tempfile
from pathlib import Path

# Context is assigned before decoding. Include misleading cases in the editor.
CASES = [
    (
        "I use Sendpoint to take notes in MoonBit.",
        "Sendpoint / MoonBit",
        ["Sendpoint", "MoonBit"],
    ),
    (
        "Open Sendpoint and run MoonBit tests with sherpa onnx.",
        "Sendpoint / MoonBit",
        ["Sendpoint", "MoonBit"],
    ),
    ("Please send points to the team before the meeting.", "Messages", []),
    ("The moon bit was my favorite part.", "Film notes", []),
    ("The moon bit was my favorite part.", "Sendpoint / MoonBit", []),
    ("I use Sendpoint to take notes in MoonBit.", "Messages", ["Sendpoint", "MoonBit"]),
    ("Set the timeout to fifteen milliseconds, not fifty.", "Sendpoint / MoonBit", []),
    ("Do not send it yet.", "Sendpoint / MoonBit", []),
]


def generate(folder):
    folder.mkdir(parents=True, exist_ok=True)
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        for voice in ("Samantha", "Daniel", "Karen", "Rishi"):
            clips = {}
            for i, (text, context, expected) in enumerate(CASES):
                if text not in clips:
                    name = f"{voice}-{i}.wav"
                    source = Path(tmp) / "clip.aiff"
                    subprocess.run(["say", "-v", voice, "-o", source, text], check=True)
                    subprocess.run(
                        [
                            "ffmpeg",
                            "-y",
                            "-loglevel",
                            "error",
                            "-i",
                            source,
                            "-ar",
                            "16000",
                            "-ac",
                            "1",
                            folder / name,
                        ],
                        check=True,
                    )
                    clips[text] = name
                rows.append(
                    {
                        "audio": clips[text],
                        "voice": voice,
                        "case": i,
                        "context": context,
                        "verbatim": text,
                        "expected": expected,
                    }
                )
    (folder / "references.jsonl").write_text(
        "".join(json.dumps(r) + "\n" for r in rows)
    )
