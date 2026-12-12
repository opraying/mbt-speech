///|
#derive(Debug)
pub(all) struct Token {
  piece : String
  start_seconds : Double?
}

///|
#derive(Debug)
pub(all) struct Segment {
  span : @detect.Span
  raw : String
  tokens : Array[Token]
}

///|
#derive(Debug)
pub(all) struct Part {
  span : @detect.Span
  segments : Array[Segment]
}

///|
#derive(Debug)
pub(all) struct Transcript {
  gate : @detect.Gate
  speech : Array[@detect.Span]?
  parts : Array[Part]
}

///|
pub fn Part::text(self : Part) -> String {
  self.segments
  .iter()
  .map(s => s.raw.trim().to_owned())
  .filter(s => !s.is_empty())
  .join(" ")
}

///|
/// Unknown means the detector was absent or the level gate skipped it.
pub fn Transcript::heard(self : Transcript) -> Bool? {
  self.speech.map(spans => !spans.is_empty())
}
