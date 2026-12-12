///|
type Handle

///|
#borrow(folder)
extern "C" fn read_table(folder : Bytes) -> Bytes = "speech_table"

///|
#borrow(lib, folder, vad)
extern "C" fn open_handle(
  lib : Bytes,
  folder : Bytes,
  vad : Bytes,
  qwen : Int32,
  boost : Double,
) -> Handle = "speech_open"

///|
#borrow(h)
extern "C" fn status(h : Handle) -> Int32 = "speech_status"

///|
#borrow(h)
extern "C" fn close_handle(h : Handle) -> Unit = "speech_close"

///|
#borrow(h, path)
extern "C" fn read_wave(h : Handle, path : Bytes) -> FixedArray[Float] = "speech_wave"

///|
#borrow(h, pcm)
extern "C" fn detect_spans(
  h : Handle,
  pcm : FixedArray[Float],
) -> FixedArray[Int32] = "speech_detect"

///|
#borrow(h, pcm, hints)
extern "C" fn decode(
  h : Handle,
  pcm : FixedArray[Float],
  start : Int32,
  end : Int32,
  extra : Int32,
  hints : Bytes,
) -> Int32 = "speech_decode"

///|
#borrow(h)
extern "C" fn text(h : Handle, index : Int32) -> Bytes = "speech_text"

///|
#borrow(h)
extern "C" fn timestamp(h : Handle, index : Int32) -> Double = "speech_time"

///|
#derive(Debug, Eq)
pub(all) enum Failure {
  LibraryUnavailable
  VersionMismatch
  ModelUnavailable
  DetectorUnavailable
  Closed
  InvalidPath
  InvalidWave
  InvalidSamples
  DetectionFailed
  DecodeFailed
  UnsupportedHints
}

///|
pub struct Engine {
  priv handle : Handle
  priv policy : @detect.ChunkPolicy
  priv has_vad : Bool
  priv pieces : @vocab.ParakeetPieces?
}

///|
fn cstr(s : String) -> Bytes {
  @utf8.encode(s + "\u{00}")
}

///|
/// Load a local sherpa-onnx 2.0.4 installation. No downloads or global state.
/// Supply the trusted library directory, extracted model directory and optional Silero file.
pub fn Engine::open(
  library~ : String,
  model~ : String,
  policy~ : @detect.ChunkPolicy,
  vad? : String,
  boost~ : Double = 0.0,
) -> Result[Engine, Failure] {
  let path = vad.unwrap_or("")
  if library.is_empty() ||
    model.is_empty() ||
    vad == Some("") ||
    [library, model, path].iter().any(s => s.contains("\u{00}")) {
    return Err(InvalidPath)
  }
  if !boost.is_finite() ||
    boost < 0.0 ||
    boost > 4.0 ||
    (boost > 0.0 && policy == Qwen3) {
    return Err(UnsupportedHints)
  }
  let handle = open_handle(
    cstr(library),
    cstr(model),
    cstr(path),
    if policy == Qwen3 {
      1
    } else {
      0
    },
    boost,
  )
  let failure : Failure = match status(handle) {
    0 => {
      let pieces = if boost > 0.0 {
        let table = read_table(cstr(model))
        if table.is_empty() {
          close_handle(handle)
          return Err(ModelUnavailable)
        }
        Some(@vocab.ParakeetPieces::from_table(@utf8.decode_lossy(table[:])))
      } else {
        None
      }
      return Ok({ handle, policy, pieces, has_vad: vad is Some(_), })
    }
    code => load_failure(code)
  }
  close_handle(handle)
  Err(failure)
}

///|
/// Release native resources immediately. Safe to call multiple times.
pub fn Engine::close(self : Engine) -> Unit {
  close_handle(self.handle)
}

///|
/// Synchronous inference. Input is mono 16 kHz float PCM. Marks use absolute
/// sample offsets. Token times are relative to the start of the whole take.
pub fn Engine::transcribe(
  self : Engine,
  pcm : FixedArray[Float],
  marks~ : ArrayView[Int32] = [],
  hints~ : ArrayView[String] = [],
) -> Result[@core.Transcript, Failure] {
  let h = self.handle
  if status(h) != 0 {
    return Err(Closed)
  }
  if pcm.is_empty() || pcm.iter().any(x => !x.to_double().is_finite()) {
    return Err(InvalidSamples)
  }
  let encoded = []
  for hint in hints {
    guard self.pieces is Some(pieces) && pieces.encode(hint) is Some(tokens) else {
      return Err(UnsupportedHints)
    }
    if !encoded.contains(tokens) {
      encoded.push(tokens)
    }
  }
  let hotwords = cstr(encoded.iter().join("/"))
  let gate = @detect.level_gate(pcm[:])
  let speech : Array[@detect.Span]? = if !self.has_vad || gate == Silent {
    None
  } else {
    let pairs = detect_spans(h, pcm)
    if pairs.length() % 2 != 0 {
      return Err(DetectionFailed)
    }
    Some(unpack_spans(pairs))
  }
  guard @detect.plan(
      pcm.length(),
      gate,
      speech.map(s => s[:]),
      marks,
      self.policy,
    )
    is Some(plan) else {
    return Err(DetectionFailed)
  }
  let parts = []
  for part in plan {
    let segments = []
    for span in part.chunks {
      let count = decode(
        h,
        pcm,
        span.start,
        span.end,
        if self.policy == Parakeet {
          6400
        } else {
          0
        },
        hotwords,
      )
      if count < 0 {
        return Err(DecodeFailed)
      }
      segments.push(
        segment(span, count, fn(j) { text(h, j) }, fn(j) { timestamp(h, j) }),
      )
    }
    parts.push(@core.Part::{ span: part.span, segments, })
  }
  Ok({ gate, speech, parts, })
}

///|
/// Read a nonempty 16 kHz mono PCM16 WAV and use the same PCM path.
pub fn Engine::transcribe_wav(
  self : Engine,
  path : String,
  marks~ : ArrayView[Int32] = [],
  hints~ : ArrayView[String] = [],
) -> Result[@core.Transcript, Failure] {
  if status(self.handle) != 0 {
    return Err(Closed)
  }
  if path.is_empty() || path.contains("\u{00}") {
    return Err(InvalidPath)
  }
  let samples = read_wave(self.handle, cstr(path))
  if samples.is_empty() {
    return Err(InvalidWave)
  }
  self.transcribe(samples, marks~, hints~)
}

///|
fn load_failure(code : Int32) -> Failure {
  match code {
    1 => LibraryUnavailable
    2 => VersionMismatch
    3 => ModelUnavailable
    4 => DetectorUnavailable
    _ => Closed
  }
}

///|
fn unpack_spans(pairs : FixedArray[Int32]) -> Array[@detect.Span] {
  Array::makei(pairs.length() / 2, i => {
    start: pairs[2 * i],
    end: pairs[2 * i + 1],
  })
}

///|
fn segment(
  span : @detect.Span,
  count : Int32,
  read : (Int32) -> Bytes,
  time : (Int32) -> Double,
) -> @core.Segment {
  let raw = @utf8.decode_lossy(read(-1)[:])
  let tokens = Array::makei(count, fn(i) {
    let offset = time(i)
    let start_seconds = if offset >= 0.0 && offset.is_finite() {
      Some(span.start.to_double() / 16000.0 + offset)
    } else {
      None
    }
    @core.Token::{ piece: @utf8.decode_lossy(read(i)[:]), start_seconds, }
  })
  { span, raw, tokens, }
}

///|
/// Check all required dynamic symbols and the ABI version without opening a model.
pub fn available(library : String) -> Bool {
  if library.is_empty() || library.contains("\u{00}") {
    return false
  }
  probe(cstr(library)) != 0
}

///|
#borrow(lib)
extern "C" fn probe(lib : Bytes) -> Int32 = "speech_probe"
