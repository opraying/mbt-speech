///|
extern "C" fn authorization() -> Int32 = "mbt_speech_mac_permission"

///|
extern "C" fn authorize() -> Unit = "mbt_speech_mac_authorize"

///|
extern "C" fn english() -> Int32 = "mbt_speech_mac_english"

///|
extern "C" fn capture_start(take : Int32) -> Int32 = "mbt_speech_mac_speech_start"

///|
extern "C" fn capture_release(take : Int32) -> Int32 = "mbt_speech_mac_speech_release"

///|
extern "C" fn capture_end(take : Int32, tail : Int32) -> FixedArray[Float] = "mbt_speech_mac_capture_end"

///|
extern "C" fn capture_cancel() -> Unit = "mbt_speech_mac_speech_cancel"

///|
extern "C" fn warm(enable : Int32) -> Unit = "mbt_speech_mac_mic_set_warm"

///|
extern "C" fn press_frame() -> Int32 = "mbt_speech_mac_speech_press_frame"

///|
pub extern "C" fn frames() -> Int32 = "mbt_speech_mac_speech_frame_count"

///|
pub extern "C" fn level() -> Double = "mbt_speech_mac_speech_level"

///|
#borrow(out)
extern "C" fn levels(out : FixedArray[Double], cap : Int32) -> Int32 = "mbt_speech_mac_speech_frame_levels"

///|
#borrow(path)
extern "C" fn file_pcm(path : Bytes) -> FixedArray[Float] = "mbt_speech_mac_audio_file"

///|
#borrow(path)
extern "C" fn cached(path : Bytes, qwen : Int32) -> Int32 = "mbt_speech_cached"

///|
#borrow(path)
extern "C" fn exists(path : Bytes) -> Int32 = "mbt_speech_exists"

///|
#borrow(root, name, url)
extern "C" fn fetch(
  root : Bytes,
  name : Bytes,
  url : Bytes,
  qwen : Int32,
) -> Unit = "mbt_speech_fetch"

///|
extern "C" fn progress() -> Int32 = "mbt_speech_progress"

///|
extern "C" fn fetch_error() -> Bytes = "mbt_speech_error"

///|
extern "C" fn abort_fetch() -> Unit = "mbt_speech_abort_load"

///|
extern "C" fn now() -> Double = "mbt_speech_now"

///|
fn bytes(s : String) -> Bytes {
  @utf8.encode(s + "\u{00}")
}

///|
extern "C" fn pause() -> Unit = "mbt_speech_pause"
