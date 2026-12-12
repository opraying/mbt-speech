///|
pub fn default_model() -> @core.VoiceModel {
  if english() != 0 {
    ParakeetEn
  } else {
    Qwen3
  }
}

///|
pub(all) struct Cache {
  root : String
  library : String
}

///|
fn Cache::dir(self : Cache, model : @core.VoiceModel) -> String {
  self.root + "/" + model.id()
}

///|
fn Cache::vad(self : Cache) -> String? {
  let file = self.root + "/silero_vad.onnx"
  if exists(bytes(file)) != 0 {
    Some(file)
  } else {
    None
  }
}

///|
pub fn Cache::ready(self : Cache, model : @core.VoiceModel) -> Bool {
  cached(bytes(self.dir(model)), if model == Qwen3 { 1 } else { 0 }) != 0 &&
  self.vad() is Some(_)
}

///|
/// One process-wide live input and download coordinator. Call on the main
/// thread. Independent offline engines and workers need no capture session.
pub struct Session {
  priv mut state : State
  priv mut worker : @asr.Worker?
  priv mut event : Event?
  priv mut microphone : Bool
}

///|
priv enum State {
  Empty
  Authorizing(Cache, @core.VoiceModel, Bool)
  Fetching(Cache, @core.VoiceModel, Int32)
  Loading
  Ready
  Recording(Int32)
  Tail(Int32, Int32, Double, Array[Int32])
  Decoding(Int32)
}

///|
pub(all) enum Event {
  Preparing
  Downloading(Int32)
  Ready
  Unavailable(String)
  Final(Int32, @core.Transcript)
  MicFailed(Int32)
  DecodeFailed(Int32)
}

///|
let shared : Session = {
  state: Empty,
  worker: None,
  event: None,
  microphone: false,
}

///|
pub fn Session::shared() -> Session {
  shared
}

///|
pub fn Session::set_warm(self : Session, enable : Bool) -> Unit {
  warm(if enable && self.microphone { 1 } else { 0 })
}

///|
pub fn Session::cancel(self : Session) -> Unit {
  match self.state {
    Recording(_) | Tail(_, _, _, _) => {
      capture_cancel()
      self.state = Ready
    }
    Decoding(_) => {
      if self.worker is Some(w) {
        w.cancel()
      }
      self.state = Ready
    }
    _ => ()
  }
  if self.event is Some(MicFailed(_) | DecodeFailed(_) | Final(_, _)) {
    self.event = None
  }
}

///|
pub fn Session::close(self : Session) -> Unit {
  self.cancel()
  self.set_warm(false)
  abort_fetch()
  self.worker = None
  self.microphone = false
  self.event = None
  self.state = Empty
}

///|
fn Session::load(
  self : Session,
  cache : Cache,
  model : @core.VoiceModel,
  download : Bool,
) -> Unit {
  if cache.ready(model) {
    self.open_model(cache, model)
  } else if download {
    self.fetch_model(cache, model)
  } else {
    self.state = Empty
    self.event = Some(Unavailable("Speech model is not cached"))
  }
}

///|
fn Session::open_model(
  self : Session,
  cache : Cache,
  model : @core.VoiceModel,
) -> Unit {
  self.worker = Some(
    @asr.Worker::open(
      library=cache.library,
      model=cache.dir(model),
      policy=model.policy(),
      vad?=cache.vad(),
    ),
  )
  self.state = Loading
}

///|
fn Session::fetch_model(
  self : Session,
  cache : Cache,
  model : @core.VoiceModel,
) -> Unit {
  fetch(
    bytes(cache.root),
    bytes(model.id()),
    bytes(model.archive()),
    if model == Qwen3 {
      1
    } else {
      0
    },
  )
  self.state = Fetching(cache, model, -1)
}

///|
/// Passing microphone=false supports file-only use without a permission prompt.
/// Assets are fetched only when explicitly preparing a model.
pub fn Session::prepare(
  self : Session,
  cache : Cache,
  model : @core.VoiceModel,
  microphone~ : Bool = true,
  download~ : Bool = true,
) -> Unit {
  self.close()
  if cache.root.is_empty() ||
    cache.library.is_empty() ||
    cache.root.contains("\u{00}") ||
    cache.library.contains("\u{00}") {
    self.event = Some(Unavailable("Invalid speech directory"))
    return
  }
  self.event = Some(Preparing)
  if microphone {
    self.state = Authorizing(cache, model, download)
    authorize()
  } else {
    self.load(cache, model, download)
  }
}

///|
pub fn Session::start(self : Session, take : Int32) -> Unit {
  self.cancel()
  guard self.state is Ready else {
    self.event = Some(DecodeFailed(take))
    return
  }
  if self.microphone && capture_start(take) != 0 {
    self.state = Recording(take)
  } else {
    self.event = Some(MicFailed(take))
  }
}

///|
/// Marks are absolute PCM sample offsets including pre-roll.
pub fn Session::finish(
  self : Session,
  take : Int32,
  marks~ : ArrayView[Int32] = [],
) -> Unit {
  guard self.state is Recording(id) && id == take else { return }
  let release = capture_release(take)
  if release < 0 {
    self.cancel()
    self.event = Some(MicFailed(take))
    return
  }
  self.state = Tail(take, release, now(), marks.to_owned())
}

///|
fn Session::decode(
  self : Session,
  take : Int32,
  pcm : FixedArray[Float],
  marks : ArrayView[Int32],
) -> Unit {
  guard self.worker is Some(w) else {
    self.event = Some(DecodeFailed(take))
    return
  }
  w.submit(pcm, marks~)
  self.state = Decoding(take)
}

///|
pub fn Session::submit(
  self : Session,
  take : Int32,
  pcm : FixedArray[Float],
  marks~ : ArrayView[Int32] = [],
) -> Unit {
  self.cancel()
  guard self.state is Ready else {
    self.event = Some(DecodeFailed(take))
    return
  }
  self.decode(take, pcm, marks)
}

///|
pub fn Session::pending(self : Session) -> Bool {
  if self.event is Some(_) {
    return true
  }
  match self.state {
    Empty | Recording(_) => false
    Ready => self.worker is Some(w) && w.pending()
    _ => true
  }
}

///|
/// Poll while pending, every 10–20 ms. At most one transition per call.
pub fn Session::poll(self : Session) -> Event? {
  if self.event is Some(e) {
    self.event = None
    return Some(e)
  }
  match self.state {
    Authorizing(cache, model, download) =>
      match authorization() {
        0 => ()
        1 => {
          self.microphone = true
          self.load(cache, model, download)
        }
        _ => {
          self.state = Empty
          return Some(Unavailable("Microphone access denied"))
        }
      }
    Fetching(cache, model, prev) => {
      let pct = progress()
      if pct == -2 {
        self.state = Empty
        return Some(Unavailable(@utf8.decode_lossy(fetch_error()[:])))
      }
      if pct == 101 {
        self.open_model(cache, model)
      } else if pct != prev {
        self.state = Fetching(cache, model, pct)
        return Some(if pct < 0 { Preparing } else { Downloading(pct) })
      }
    }
    Tail(take, release, at, marks) => {
      let data = FixedArray::make(frames(), 0.0)
      let n = levels(data, data.length())
      if @detect.release_tail_frames(
          data[:n],
          press=press_frame(),
          release~,
          waited_ms=(now() - at).to_int(),
        )
        is Some(tail) {
        self.decode(take, capture_end(take, tail), marks[:])
      }
    }
    Loading | Decoding(_) | Ready =>
      if self.worker is Some(w) {
        match (self.state, w.poll()) {
          (Loading, Some(Ready)) => {
            self.state = Ready
            return Some(Ready)
          }
          (Loading, Some(Failed(e))) => {
            self.state = Empty
            self.worker = None
            return Some(
              Unavailable("Speech model failed to open: " + @debug.to_string(e)),
            )
          }
          (Decoding(take), Some(Final(t))) => {
            self.state = Ready
            return Some(Final(take, t))
          }
          (Decoding(take), Some(Failed(_))) => {
            self.state = Ready
            return Some(DecodeFailed(take))
          }
          _ => ()
        }
      }
    _ => ()
  }
  None
}

///|
/// Blocking file utility for command-line programs. Uses the same worker as
/// live input, including optional downloads, without touching the microphone.
pub fn Session::transcribe_file(
  self : Session,
  cache : Cache,
  model : @core.VoiceModel,
  path : String,
  marks~ : ArrayView[Int32] = [],
  download~ : Bool = true,
) -> Result[@core.Transcript, String] {
  guard self.state is Empty else { return Err("Speech session already in use") }
  if path.contains("\u{00}") {
    return Err("Invalid audio path")
  }
  let pcm = file_pcm(bytes(path))
  if pcm.is_empty() {
    return Err("Could not read audio")
  }
  self.prepare(cache, model, microphone=false, download~)
  defer self.close()
  while self.pending() {
    match self.poll() {
      Some(Ready) => self.submit(0, pcm, marks~)
      Some(Unavailable(message)) => return Err(message)
      Some(Final(_, result)) => return Ok(result)
      Some(DecodeFailed(_)) | Some(MicFailed(_)) =>
        return Err("Speech decoding failed")
      _ => pause()
    }
  }
  Err("Speech session ended without a result")
}
