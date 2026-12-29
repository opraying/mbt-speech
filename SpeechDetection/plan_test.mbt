///|
test "gate rejects direct current and confirms quiet sustained energy" {
  let pcm : Array[Float] = Array::make(4800, 0.5)
  assert_true(@SpeechDetection.level_gate(pcm[:]) == Silent)
  for i in 0..<4800 {
    let level : Float = if i < 960 { 0.00001 } else { 0.001 }
    pcm[i] = if i % 2 == 0 { level } else { -level }
  }
  assert_true(@SpeechDetection.level_gate(pcm[:]) == Relative)
  pcm[0] = 1.0
  assert_true(@SpeechDetection.level_gate(pcm[:]) == Loud)
}

///|
test "marks snap to the same pause and preserve empty parts" {
  let speech : Array[@SpeechDetection.Span] = [
    { start: 100, end: 22000, },
    { start: 30000, end: 49000, },
  ]
  let parts = @SpeechDetection.plan(
    50000,
    Loud,
    Some(speech[:]),
    [22400, 28200],
    Parakeet,
  ).unwrap()
  assert_eq(parts.length(), 3)
  assert_eq(parts[0].span.end, 26000)
  assert_true(parts[1].chunks.is_empty())
  assert_eq(parts[2].span.start, 26000)
  assert_eq(parts[2].span.end, 50000)
}

///|
test "internal pause cuts do not change the number of parts" {
  let s : Array[@SpeechDetection.Span] = [
    { start: 100, end: 81000, },
    { start: 93000, end: 135000, },
  ]
  let p = @SpeechDetection.plan(140000, Loud, Some(s[:]), [], Qwen3).unwrap()
  assert_eq(p.length(), 1)
  assert_eq(p[0].chunks.length(), 2)
  assert_eq(p[0].chunks[0].end, 87000)
  assert_eq(p[0].chunks[1].start, 87000)
  assert_eq(
    @SpeechDetection.plan(140000, Loud, Some(s[:]), [], Parakeet).unwrap()[0].chunks.length(),
    1,
  )
}

///|
test "no detector, silence and malformed spans" {
  let parts = @SpeechDetection.plan(
    100,
    Loud,
    None,
    [-1, 80, 50, 120],
    Parakeet,
  ).unwrap()
  assert_eq(parts.map(p => p.span.end), [0, 80, 80, 100, 100])
  assert_true(
    @SpeechDetection.plan(100, Relative, None, [], Qwen3).unwrap()[0].chunks.is_empty(),
  )
  assert_true(
    @SpeechDetection.plan(100, Loud, Some([]), [], Qwen3).unwrap()[0].chunks.length() ==
    1,
  )
  assert_true(
    @SpeechDetection.plan(100, Silent, None, [], Parakeet).unwrap()[0].chunks.is_empty(),
  )
  assert_true(
    @SpeechDetection.plan(
      100,
      Loud,
      Some([{ start: 10, end: 110, }]),
      [],
      Parakeet,
    )
    is None,
  )
}

///|
test "a mark cuts at the pause nearest to it" {
  // Three sentences with 0.8 s and 0.4 s between them.
  let speech : Array[@SpeechDetection.Span] = [
    { start: 1600, end: 32000, },
    { start: 44800, end: 68800, },
    { start: 75200, end: 100000, },
  ]
  let cut = mark => {
    @SpeechDetection.plan(112000, Loud, Some(speech[:]), [mark], Parakeet).unwrap()[0].span.end
  }
  // While the second sentence ends: it stays before the cut, though the pause
  // before it is longer.
  assert_eq(cut(65000), 72000)
  // Just after the third began: it goes after the cut.
  assert_eq(cut(80000), 72000)
  assert_eq(cut(40000), 38400)
  // A breath inside a sentence loses to a real pause a little further off.
  let sentence_and_breath : Array[@SpeechDetection.Span] = [
    { start: 0, end: 30000, },
    { start: 31600, end: 36000, },
    { start: 46000, end: 60000, },
  ]
  let parts = @SpeechDetection.plan(
    60000,
    Loud,
    Some(sentence_and_breath[:]),
    [32000],
    Parakeet,
  ).unwrap()
  // The 0.1-second breath is too short to outweigh the real pause.
  assert_eq(parts[0].span.end, 41000)
}
