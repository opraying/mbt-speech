///|
fn main {
  guard @env.args()[:] is [_, lib, model, kind, vad, file, .. marks] &&
    (kind == "parakeet" || kind == "qwen3") else {
    println(
      "usage: transcribe LIB_DIR MODEL_DIR parakeet|qwen3 SILERO_FILE|- FILE.wav [MARK_SAMPLES ...]",
    )
    @env.exit(2)
  }
  let cuts = marks
    .iter()
    .map(fn(s) { @string.parse_int(s) catch { _ => @env.exit(2) } })
    .collect()
  let hints = @env.get_env_var("SPEECH_HINTS")
    .unwrap_or("")
    .split(",")
    .filter(s => !s.is_empty())
    .map(s => s.trim().to_owned())
    .collect()
  let engine = match
    @asr.Engine::open(
      library=lib,
      boost=if hints.is_empty() { 0.0 } else { 1.5 },
      model~,
      policy=if kind == "parakeet" { Parakeet } else { Qwen3 },
      vad?=if vad == "-" { None } else { Some(vad) },
    ) {
    Ok(engine) => engine
    Err(e) => {
      debug(e)
      @env.exit(1)
    }
  }
  let result = engine.transcribe_wav(file, marks=cuts[:], hints=hints[:])
  engine.close()
  match result {
    Err(e) => {
      debug(e)
      @env.exit(1)
    }
    Ok(t) => {
      let heard = t.heard()
      for i, part in t.parts {
        let raw = part.text()
        let cleaned = @text.render(
          raw,
          Dictation,
          heard?,
          english=kind == "parakeet",
        )
        println(
          "part[\{i}]: \{part.span.start}..\{part.span.end}, \{part.segments.length()} chunks",
        )
        println("raw[\{i}]: \{raw}")
        println("final[\{i}]: \{cleaned}")
      }
    }
  }
}
