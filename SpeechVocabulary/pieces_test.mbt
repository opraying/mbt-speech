///|
test "identifier encoding follows ranked merges and rejects hotword syntax" {
  let encoder = @SpeechVocabulary.ParakeetPieces::from_table(
    "▁M 0\no 1\non 2\n▁ 3\nM 4\nn 5",
  )
  assert_eq(encoder.encode("Moon"), Some("▁M o on"))
  for word in ["", "Moon/No", "Moon:5", "Moon\nMoon", "Mars"] {
    assert_eq(encoder.encode(word), None)
  }
}
