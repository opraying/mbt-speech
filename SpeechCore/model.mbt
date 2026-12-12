///|
#derive(Eq, Debug)
pub(all) enum VoiceModel {
  /// Parakeet: English only.
  ParakeetEn
  /// Qwen3-ASR: many languages.
  Qwen3
}

///|
/// The id the native speech engine and the config file use.
pub fn VoiceModel::id(self : VoiceModel) -> String {
  match self {
    ParakeetEn => "parakeet-unified-en-0.6b-int8"
    Qwen3 => "qwen3-asr-0.6b-int8"
  }
}

///|
pub fn VoiceModel::parse(s : String) -> VoiceModel? {
  match s {
    "parakeet-unified-en-0.6b-int8" => Some(ParakeetEn)
    "qwen3-asr-0.6b-int8" => Some(Qwen3)
    _ => None
  }
}

///|
pub fn VoiceModel::policy(self : VoiceModel) -> @detect.ChunkPolicy {
  match self {
    ParakeetEn => Parakeet
    Qwen3 => Qwen3
  }
}

///|
pub fn VoiceModel::archive(self : VoiceModel) -> String {
  let file = match self {
    ParakeetEn =>
      "sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming.tar.bz2"
    Qwen3 => "sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25.tar.bz2"
  }
  "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/" + file
}
