///|
/// Match complete identifier tokens. A caller supplies a bounded context
/// (e.g. active project and document title), never the reference transcript.
fn identifiers(text : String) -> Array[String] {
  let words = []
  let token = StringBuilder()
  for c in text {
    if c.is_ascii_alphabetic() ||
      c.is_ascii_digit() ||
      c == '_' ||
      (c.to_int() > 127 && !c.is_whitespace()) {
      token.write_char(c.to_ascii_lowercase())
    } else if !token.is_empty() {
      words.push(token.to_string())
      token.reset()
    }
  }
  if !token.is_empty() {
    words.push(token.to_string())
  }
  words
}

///|
/// Select single identifier hints by exact ASCII-case-insensitive match.
/// Preserve glossary order and spelling. Repeated evidence cannot amplify a hint.
pub fn select(
  terms : ArrayView[String],
  context : String,
  limit~ : Int32 = 16,
) -> Array[String] {
  let evidence = identifiers(context)
  let hints = []
  let seen : Map[String, Bool] = Map([])
  for term in terms {
    if hints.length() >= limit {
      break
    }
    let words = identifiers(term)
    guard words is [word] && word.length() == term.length() else { continue }
    if evidence.contains(word) && !seen.contains(word) {
      hints.push(term)
      seen[word] = true
    }
  }
  hints
}
