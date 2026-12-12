///|
test "context cannot invent, duplicate or partially match terms" {
  let terms = ["MoonBit", "Sendpoint", "moonbit", "C++"]
  assert_eq(
    @SpeechVocabulary.select(terms[:], "sendpoints / MOONBIT, moonbit C"),
    ["MoonBit"],
  )
  assert_eq(@SpeechVocabulary.select(terms[:], "sendpoint moonbit", limit=1), [
    "MoonBit",
  ])
  assert_eq(@SpeechVocabulary.select(terms[:], ""), [])
  assert_eq(@SpeechVocabulary.select(terms[:], "MoonBit", limit=0), [])
}
