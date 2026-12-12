///|
/// Narrow English experiment. Only allow surrounding whitespace,
/// first-letter capitalization and an optional final period. Preserve case
/// elsewhere, including names. Ambiguous rewrites require human review.
pub fn safe_surface_edit(baseline : String, proposal : String) -> Bool {
  let expected = baseline.trim().to_owned()
  let actual = proposal.trim().to_owned()
  if expected.is_empty() || actual.is_empty() {
    return false
  }
  if expected == actual {
    return true
  }
  let chars = expected.to_array()
  if chars[0].is_ascii_lowercase() {
    chars[0] = chars[0].to_ascii_uppercase()
  }
  let capitalized = String::from_array(chars)
  if capitalized == actual {
    return true
  }
  let end = chars[chars.length() - 1]
  (end.is_ascii_alphabetic() || end.is_ascii_digit()) &&
  (actual == expected + "." || actual == capitalized + ".")
}
