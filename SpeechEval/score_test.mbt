///|
test "edit distance handles insertions, substitutions and deletions" {
  assert_eq(@SpeechEval.score(["a", "b", "c"], ["a", "b", "c"]).errors, 0)
  assert_eq(@SpeechEval.score(["a", "b", "c"], ["b", "c", "d"]).errors, 2)
  assert_eq(@SpeechEval.score(["ship", "it"], ["skip", "it"]).errors, 1)
  assert_eq(@SpeechEval.score(["no"], []).errors, 1)
  assert_eq(@SpeechEval.score(["a"], ["a", "b", "c"]).wer(), Some(2.0))
}

///|
test "silent clips count insertions without inventing a word error rate" {
  let silence = @SpeechEval.score([], ["thanks"])
  assert_eq(silence.wer(), None)
  assert_eq(silence.errors, 1)
  let speech = @SpeechEval.score(["ship", "it"], ["ship", "it"])
  assert_eq(silence.combine(speech).wer(), Some(0.5))
  assert_eq(@SpeechEval.score([], []).errors, 0)
}
