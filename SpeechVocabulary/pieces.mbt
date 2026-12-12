///|
/// Approximate Parakeet Unified INT8 subword merges from tokens.txt order.
/// This export-specific encoder deliberately accepts single identifiers only.
pub struct ParakeetPieces {
  priv ranks : Map[String, Int32]
}

///|
pub fn ParakeetPieces::from_table(table : String) -> ParakeetPieces {
  let ranks : Map[String, Int32] = Map([])
  for i, line in table.split("\n").collect() {
    let token = line.split(" ").next().unwrap_or("").to_owned()
    if !token.is_empty() {
      ranks[token] = i
    }
  }
  { ranks, }
}

///|
pub fn ParakeetPieces::encode(self : ParakeetPieces, word : String) -> String? {
  if word.is_empty() || word.length() > 128 {
    return None
  }
  let pieces = ["▁"]
  for c in word {
    if !c.is_ascii_alphabetic() && !c.is_ascii_digit() && c != '_' {
      return None
    }
    pieces.push(String::from_array([c]))
  }
  while pieces.length() > 1 {
    let mut best = -1
    let mut rank = 2147483647
    for i in 1..<pieces.length() {
      if self.ranks.get(pieces[i - 1] + pieces[i]) is Some(r) && r < rank {
        best = i
        rank = r
      }
    }
    if best < 0 {
      break
    }
    let suffix = pieces.remove(best)
    pieces[best - 1] = pieces[best - 1] + suffix
  }
  if !pieces.iter().all(p => self.ranks.contains(p)) {
    return None
  }
  Some(pieces.iter().join(" "))
}
