///|
/// Half-open sample interval on the original 16 kHz mono timeline.
#derive(Eq, Debug)
pub(all) struct Span {
  start : Int32
  end : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum Gate {
  Silent
  Relative
  Loud
}

///|
/// DC-removed RMS over 30 ms windows. Relative evidence needs VAD confirmation.
pub fn level_gate(pcm : ArrayView[Float]) -> Gate {
  let levels = []
  let audible = []
  for start = 0; start < pcm.length(); start = start + 480 {
    let n = (pcm.length() - start).min(480)
    let mut sum = 0.0
    let mut squares = 0.0
    for i in 0..<n {
      let x = pcm[start + i].to_double()
      sum += x
      squares += x * x
    }
    let mean = sum / n.to_double()
    let variance = squares / n.to_double() - mean * mean
    let db = 10.0 * @math.log10(variance.max(1.0e-12))
    if db >= -50.0 {
      return Loud
    }
    levels.push(db)
    if db > -120.0 {
      audible.push(db)
    }
  }
  if audible.is_empty() {
    return Silent
  }
  audible.sort()
  let threshold = (audible[(audible.length() - 1) / 10] + 12.0).max(-66.0)
  let mut run = 0
  let mut gap = false
  for db in levels {
    if db >= threshold {
      run += 1
      if run >= 6 {
        return Relative
      }
      gap = false
    } else if gap {
      run = 0
    } else {
      gap = true
    }
  }
  Silent
}

///|
#derive(Eq, Debug)
pub(all) enum ChunkPolicy {
  Parakeet
  Qwen3
}

///|
/// Each user mark starts a new part, even if two marks snap to one pause.
/// Chunks are internal decoder calls. Zero chunks means skip this part.
#derive(Debug)
pub struct Part {
  span : Span
  chunks : Array[Span]
}

///|
/// Credit a pause gets for its length, up to 0.4 s of it.
let pause_credit : Int32 = 6400

///|
/// Where to cut for a mark: the pause nearest to it, before or after, with a
/// longer one winning over a slightly nearer short one. People mark while they
/// finish a sentence or as they start the next, so the nearest pause is the one
/// between the two. A cut never lands in speech.
fn snap(mark : Int32, length : Int32, speech : ArrayView[Span]) -> Int32 {
  if speech.is_empty() {
    return mark
  }
  let mut at = mark
  let mut least : Int64 = length.to_int64()
  for i in 0..<=speech.length() {
    let a = if i == 0 { 0 } else { speech[i - 1].end }
    let b = if i == speech.length() { length } else { speech[i].start }
    let distance = (a - mark).max(mark - b).max(0)
    let cost = distance.to_int64() - (b - a).min(pause_credit).to_int64()
    if cost < least {
      least = cost
      at = a + (b - a) / 2
    }
  }
  at
}

///|
fn chunks(
  span : Span,
  speech : ArrayView[Span],
  policy : ChunkPolicy,
) -> Array[Span] {
  let (minimum, longer, maximum) = match policy {
    Parakeet => (480000, 720000, 960000)
    Qwen3 => (80000, 288000, 320000)
  }
  let pieces = []
  let mut start = span.start
  if span.end - start >= (if policy == Parakeet { maximum } else { minimum }) {
    for i in 1..<speech.length() {
      let left = speech[i - 1].end
      let gap = speech[i].start - left
      let mid = left + gap / 2
      let size = mid - start
      if (size >= minimum && gap >= 10400) ||
        (size >= longer && gap >= 7680) ||
        speech[i].end.min(span.end) - start > maximum {
        pieces.push({ start, end: mid, })
        start = mid
      }
    }
  }
  if start < span.end {
    pieces.push({ start, end: span.end, })
  }
  pieces
}

///|
/// None denotes unavailable VAD. Some([]) denotes observed silence.
/// Loud clips still decode without detected spans, for soft or very short words.
/// Invalid, overlapping or unordered detector spans are rejected.
pub fn plan(
  length : Int32,
  gate : Gate,
  speech : ArrayView[Span]?,
  marks : ArrayView[Int32],
  policy : ChunkPolicy,
) -> Array[Part]? {
  if length < 0 {
    return None
  }
  let spans : ArrayView[Span] = speech.unwrap_or([])
  let mut last = 0
  for s in spans {
    if s.start < last || s.end <= s.start || s.end > length {
      return None
    }
    last = s.end
  }
  let parts = []
  let mut start = 0
  let mut cursor = 0
  for i in 0..<=marks.length() {
    let end = if i == marks.length() {
      length
    } else {
      snap(marks[i].max(0).min(length), length, spans).max(start)
    }
    let span = { start, end, }
    let first = cursor
    while cursor < spans.length() {
      let s = spans[cursor]
      if s.start + (s.end - s.start) / 2 >= end {
        break
      }
      cursor += 1
    }
    let skip = gate == Silent ||
      (spans.is_empty() && gate == Relative) ||
      (!spans.is_empty() && first == cursor)
    parts.push({
      span,
      chunks: if skip {
        []
      } else {
        chunks(span, spans[first:cursor], policy)
      },
    })
    start = end
  }
  Some(parts)
}
