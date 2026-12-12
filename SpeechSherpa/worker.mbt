///|
type Owner

///|
#borrow(lib, model, vad)
extern "C" fn worker_new(
  lib : Bytes,
  model : Bytes,
  vad : Bytes,
  qwen : Int32,
) -> Owner = "speech_worker_new"

///|
#borrow(o)
extern "C" fn worker_status(o : Owner) -> Int32 = "speech_worker_status"

///|
#borrow(o)
extern "C" fn worker_reset(o : Owner) -> Unit = "speech_worker_reset"

///|
#borrow(o, pcm)
extern "C" fn worker_scan(o : Owner, pcm : FixedArray[Float]) -> Int32 = "speech_worker_scan"

///|
#borrow(o)
extern "C" fn worker_spans(o : Owner) -> FixedArray[Int32] = "speech_worker_spans"

///|
#borrow(o)
extern "C" fn worker_decode(o : Owner, a : Int32, b : Int32) -> Int32 = "speech_worker_decode"

///|
#borrow(o)
extern "C" fn worker_count(o : Owner) -> Int32 = "speech_worker_count"

///|
#borrow(o)
extern "C" fn worker_text(o : Owner, i : Int32) -> Bytes = "speech_worker_text"

///|
#borrow(o)
extern "C" fn worker_time(o : Owner, i : Int32) -> Double = "speech_worker_time"

///|
priv enum Phase {
  Loading
  Idle
  Draining
  Waiting(FixedArray[Float], Array[Int32])
  Scanning(Int32, @detect.Gate, Array[Int32])
  Decoding(@core.Transcript, Array[(@detect.Span, Int32)], Int32)
}

///|
pub struct Worker {
  priv owner : Owner
  priv policy : @detect.ChunkPolicy
  priv vad : Bool
  priv mut phase : Phase
}

///|
pub(all) enum Update {
  Ready
  Final(@core.Transcript)
  Failed(Failure)
}

///|
/// Start loading immediately. Poll on the owning thread. The worker never
/// invokes MoonBit from a native thread or borrows PCM after submit returns.
pub fn Worker::open(
  library~ : String,
  model~ : String,
  policy~ : @detect.ChunkPolicy,
  vad? : String,
) -> Worker {
  let owner = worker_new(
    cstr(library),
    cstr(model),
    cstr(vad.unwrap_or("")),
    if policy == Qwen3 {
      1
    } else {
      0
    },
  )
  { owner, policy, vad: vad is Some(_), phase: Loading, }
}

///|
/// Abandon pending output. A running ONNX call can finish but its result is
/// never delivered. The next request waits for the handle to be idle.
pub fn Worker::cancel(self : Worker) -> Unit {
  if self.phase is Loading {
    return
  }
  self.phase = Draining
  worker_reset(self.owner)
}

///|
/// Replaces any pending take. Snapshot the input so callers can reuse it.
pub fn Worker::submit(
  self : Worker,
  pcm : FixedArray[Float],
  marks~ : ArrayView[Int32] = [],
) -> Unit {
  self.phase = Waiting(FixedArray::from_array(pcm[:]), marks.to_owned())
}

///|
pub fn Worker::pending(self : Worker) -> Bool {
  !(self.phase is Idle) || worker_status(self.owner) < 0
}

///|
fn Worker::advance(
  self : Worker,
  t : @core.Transcript,
  jobs : Array[(@detect.Span, Int32)],
  i : Int32,
) -> Update? {
  if i >= jobs.length() {
    worker_reset(self.owner)
    return Some(Final(t))
  }
  let (s, _) = jobs[i]
  if worker_decode(self.owner, s.start, s.end) == 0 {
    return Some(Failed(DecodeFailed))
  }
  self.phase = Decoding(t, jobs, i)
  None
}

///|
pub fn Worker::poll(self : Worker) -> Update? {
  let o = self.owner
  let code = worker_status(o)
  if code < 0 {
    return None
  }
  let phase = self.phase
  self.phase = Idle
  if phase is (Idle | Draining) {
    worker_reset(o)
    return None
  }
  if code != 0 {
    return Some(Failed(load_failure(code)))
  }
  match phase {
    Idle | Draining => None
    Loading => Some(Ready)
    Waiting(pcm, marks) => {
      worker_reset(o)
      if pcm.iter().any(x => !x.to_double().is_finite()) {
        return Some(Failed(InvalidSamples))
      }
      let gate = @detect.level_gate(pcm[:])
      if gate != Silent && worker_scan(o, pcm) == 0 {
        return Some(Failed(DetectionFailed))
      }
      self.phase = Scanning(pcm.length(), gate, marks)
      None
    }
    Scanning(length, gate, marks) => {
      let speech : Array[@detect.Span]? = if self.vad && gate != Silent {
        let pairs = worker_spans(o)
        if pairs.length() % 2 != 0 {
          return Some(Failed(DetectionFailed))
        }
        Some(unpack_spans(pairs))
      } else {
        None
      }
      guard @detect.plan(
          length,
          gate,
          speech.map(s => s[:]),
          marks[:],
          self.policy,
        )
        is Some(plan) else {
        return Some(Failed(DetectionFailed))
      }
      let jobs = []
      let parts = []
      for i, p in plan {
        parts.push(@core.Part::{ span: p.span, segments: [], })
        for s in p.chunks {
          jobs.push((s, i))
        }
      }
      self.advance({ gate, speech, parts, }, jobs, 0)
    }
    Decoding(t, jobs, i) => {
      let count = worker_count(o)
      if count < 0 {
        return Some(Failed(DecodeFailed))
      }
      let (span, index) = jobs[i]
      t.parts[index].segments.push(
        segment(span, count, fn(j) { worker_text(o, j) }, fn(j) {
          worker_time(o, j)
        }),
      )
      self.advance(t, jobs, i + 1)
    }
  }
}
