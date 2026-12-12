///|
test "failure paths do not require a model or microphone" {
  assert_true(
    @SpeechSherpa.Engine::open(
      library="/no/such/library",
      model="/no/model",
      policy=Parakeet,
    )
    is Err(LibraryUnavailable),
  )
  assert_true(
    @SpeechSherpa.Engine::open(
      library="/tmp",
      model="a\u{00}b",
      policy=Parakeet,
    )
    is Err(InvalidPath),
  )
  assert_true(
    @SpeechSherpa.Engine::open(
      library="/tmp",
      model="a",
      policy=Qwen3,
      boost=1.5,
    )
    is Err(UnsupportedHints),
  )
}

///|
test "optional native fixture exercises reuse, tokens and close" {
  guard @env.get_env_var("SPEECH_TEST_LIB") is Some(library) &&
    @env.get_env_var("SPEECH_TEST_MODEL") is Some(model) else {
    return
  }
  let vad = @env.get_env_var("SPEECH_TEST_VAD")
  guard @SpeechSherpa.Engine::open(
      library~,
      model~,
      policy=Parakeet,
      vad?,
      boost=1.5,
    )
    is Ok(engine) else {
    fail("failed to load Parakeet")
  }
  let file = model + "/test_wavs/0.wav"
  guard engine.transcribe_wav(file) is Ok(first) else {
    fail("fixture decode failed")
  }
  assert_false(first.parts[0].text().is_empty())
  assert_false(first.parts[0].segments[0].tokens.is_empty())
  guard engine.transcribe(FixedArray::make(16000, 0.0)) is Ok(quiet) else {
    fail("silence failed")
  }
  assert_true(quiet.parts[0].segments.is_empty())
  assert_true(
    engine.transcribe_wav(file, hints=["a/b"]) is Err(UnsupportedHints),
  )
  guard engine.transcribe_wav(file, hints=["MoonBit", "Sendpoint"]) is Ok(_) else {
    fail("hinted decode failed")
  }
  guard engine.transcribe_wav(file) is Ok(last) else {
    fail("second decode failed")
  }
  assert_eq(first.parts[0].text(), last.parts[0].text())
  engine.close()
  engine.close()
  assert_true(engine.transcribe_wav(file) is Err(Closed))
}
