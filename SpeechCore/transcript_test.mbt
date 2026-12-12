///|
test "joining chunks keeps the untouched token source and preserves empty parts" {
  let part : @SpeechCore.Part = {
    span: { start: 0, end: 300, },
    segments: [
      { span: { start: 0, end: 100, }, raw: "  Hello ", tokens: [], },
      { span: { start: 100, end: 200, }, raw: "", tokens: [], },
      { span: { start: 200, end: 300, }, raw: "world.", tokens: [], },
    ],
  }
  assert_eq(part.text(), "Hello world.")
  assert_eq(part.segments[0].raw, "  Hello ")
  let take : @SpeechCore.Transcript = {
    gate: Loud,
    speech: None,
    parts: [part],
  }
  assert_eq(take.heard(), None)
  let silent = { ..take, speech: Some([]), }
  assert_eq(silent.heard(), Some(false))
}
