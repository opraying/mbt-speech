///|
fn main {
  let args = @env.args()
  match args[:] {
    [_, "hints", context, .. terms] =>
      for hint in @SpeechVocabulary.select(terms, context) {
        println(hint)
      }
    [_, "clean", raw] =>
      println(@SpeechText.render(raw, Dictation, english=true))
    [_, "safe", raw, edit] => println(@SpeechText.safe_surface_edit(raw, edit))
    [_, "score", reference, hypothesis] => {
      let words = fn(s : String) {
        s.split(" ").filter(t => !t.is_empty()).map(t => t.to_owned()).collect()
      }
      let score = @SpeechEval.score(words(reference)[:], words(hypothesis)[:])
      println("\{score.errors} \{score.reference_words}")
    }
    _ => @env.exit(2)
  }
}
