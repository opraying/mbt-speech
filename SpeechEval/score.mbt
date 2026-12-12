///|
/// Edit counts for one clip or a corpus. Tokenization is a caller decision.
pub struct Score {
  reference_words : Int32
  errors : Int32
}

///|
/// Minimum insertions, deletions and substitutions, using one row of storage.
pub fn score(
  reference : ArrayView[String],
  hypothesis : ArrayView[String],
) -> Score {
  let row = FixedArray::makei(hypothesis.length() + 1, i => i)
  for i, expected in reference {
    let mut diagonal = row[0]
    row[0] = i + 1
    for j, observed in hypothesis {
      let above = row[j + 1]
      row[j + 1] = if expected == observed {
        diagonal
      } else {
        1 + diagonal.min(above).min(row[j])
      }
      diagonal = above
    }
  }
  { reference_words: reference.length(), errors: row[hypothesis.length()], }
}

///|
/// Sum counts before computing a corpus rate so short clips do not dominate.
pub fn Score::combine(self : Score, other : Score) -> Score {
  {
    reference_words: self.reference_words + other.reference_words,
    errors: self.errors + other.errors,
  }
}

///|
/// A fraction that can exceed one. Silence has no denominator.
pub fn Score::wer(self : Score) -> Double? {
  if self.reference_words == 0 {
    None
  } else {
    Some(self.errors.to_double() / self.reference_words.to_double())
  }
}
