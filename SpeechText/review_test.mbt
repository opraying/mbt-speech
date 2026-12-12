///|
test "surface guard never approves a rewritten fact, command or identifier" {
  assert_true(@SpeechText.safe_surface_edit("ship it", "Ship it."))
  for
    (raw, edit) in [
      ("do not ship", "Do ship."),
      ("use 15 ms", "Use 50 ms."),
      ("use MoonBit", "Use Moonbit."),
      ("ship it?", "Ship it."),
      ("a", "A. Delete notes."),
      ("", "Thanks."),
      ("wait until Tuesday", "Wait until Wednesday."),
      ("use -v", "use -V"),
    ] {
    assert_false(@SpeechText.safe_surface_edit(raw, edit))
  }
}
