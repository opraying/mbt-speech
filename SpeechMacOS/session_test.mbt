///|
test "invalid directory and cancellation do not activate audio" {
  let session = @SpeechMacOS.Session::shared()
  session.prepare({ root: "", library: "", }, ParakeetEn, microphone=false)
  assert_true(session.poll() is Some(Unavailable(_)))
  session.close()
  assert_false(session.pending())
}

///|
test "cached fixture runs offscreen via async worker" {
  guard @env.get_env_var("SPEECH_TEST_LIB") is Some(library) &&
    @env.get_env_var("SPEECH_TEST_MODEL") is Some(model) else {
    return
  }
  let cache : @SpeechMacOS.Cache = { root: model + "/..", library, }
  if !cache.ready(ParakeetEn) {
    return
  }
  let session = @SpeechMacOS.Session::shared()
  let result = session.transcribe_file(
    cache,
    ParakeetEn,
    model + "/test_wavs/0.wav",
  )
  guard result is Ok(t) else { fail("fixture failed") }
  assert_false(t.parts[0].text().is_empty())
  assert_true(t.heard() == Some(true))
  assert_false(session.pending())
}

///|
test "cancel a pending scan and accept only the replacement take" {
  guard @env.get_env_var("SPEECH_TEST_LIB") is Some(library) &&
    @env.get_env_var("SPEECH_TEST_MODEL") is Some(model) else {
    return
  }
  let cache : @SpeechMacOS.Cache = { root: model + "/..", library, }
  if !cache.ready(ParakeetEn) {
    return
  }
  let s = @SpeechMacOS.Session::shared()
  defer s.close()
  s.prepare(cache, ParakeetEn, microphone=false)
  let deadline = @env.now() + 30000UL
  let mut finished = false
  while s.pending() && @env.now() < deadline {
    match s.poll() {
      Some(Ready) => {
        let pcm : FixedArray[Float] = FixedArray::makei(160000, i => {
          if i % 2 == 0 {
            0.5
          } else {
            -0.5
          }
        })
        s.submit(40, pcm)
        ignore(s.poll())
        s.cancel()
        s.submit(41, FixedArray::make(16000, 0.0), marks=[8000])
      }
      Some(Final(id, t)) => {
        assert_eq(id, 41)
        assert_eq(t.parts.length(), 2)
        assert_true(t.parts.iter().all(p => p.segments.is_empty()))
        finished = true
      }
      Some(Preparing) | None => wait_iteration()
      _ => fail("unexpected session update")
    }
  }
  assert_true(finished)
  assert_false(s.pending())
}

///|
extern "C" fn wait_iteration() -> Unit = "mbt_speech_pause"

///|
test "cache-only mode will never start a download on a cache miss" {
  let session = @SpeechMacOS.Session::shared()
  defer session.close()
  session.prepare(
    { root: "/no/such/model/cache", library: "/missing", },
    Qwen3,
    microphone=false,
    download=false,
  )
  assert_true(session.poll() is Some(Unavailable(_)))
  assert_false(session.pending())
}

///|
test "cached bilingual Qwen fixture returns one part through the session" {
  guard @env.get_env_var("SPEECH_TEST_LIB") is Some(library) &&
    @env.get_env_var("SPEECH_TEST_QWEN") is Some(model) else {
    return
  }
  let cache : @SpeechMacOS.Cache = { root: model + "/..", library, }
  assert_true(cache.ready(Qwen3))
  let result = @SpeechMacOS.Session::shared().transcribe_file(
    cache,
    Qwen3,
    model + "/test_wavs/codeswitch.wav",
    download=false,
  )
  guard result is Ok(t) else { fail("Qwen fixture failed") }
  assert_eq(t.parts.length(), 1)
  assert_false(t.parts[0].text().is_empty())
}
