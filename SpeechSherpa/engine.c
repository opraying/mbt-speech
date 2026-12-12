// Only one caller touches an engine at a time. Worker threads own plain C
// storage.
#include "include/sherpa.h"
#include <dlfcn.h>
#include <moonbit.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct {
  void *runtime, *api;
  const SherpaOnnxOfflineRecognizer *model;
  const SherpaOnnxVoiceActivityDetector *vad;
  const SherpaOnnxOfflineRecognizerResult *result;
  int error;
#define FIELD(name) __typeof__(&SherpaOnnx##name) name;
  SHERPA_FUNCTIONS(FIELD)
#undef FIELD
} Engine;

static void clear_result(Engine *e) {
  if (e->result)
    e->DestroyOfflineRecognizerResult(e->result);
  e->result = NULL;
}

void speech_close(void *raw) {
  Engine *e = raw;
  clear_result(e);
  if (e->vad)
    e->DestroyVoiceActivityDetector(e->vad);
  if (e->model)
    e->DestroyOfflineRecognizer(e->model);
  if (e->api)
    dlclose(e->api);
  if (e->runtime)
    dlclose(e->runtime);
  memset(e, 0, sizeof(*e));
  e->error = 5;
}

int32_t speech_status(Engine *e) { return e->error; }

static Engine *initialize(Engine *e, const char *lib, const char *folder,
                          const char *vad, int32_t qwen, double boost) {
  memset(e, 0, sizeof(*e));
  e->error = 1;
  char path[4096];
  if (strlen(lib) > sizeof(path) - 64 ||
      (folder && strlen(folder) > sizeof(path) - 64))
    return e;
#ifdef __APPLE__
  snprintf(path, sizeof(path), "%s/libonnxruntime.dylib", lib);
  e->runtime = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  snprintf(path, sizeof(path), "%s/libsherpa-onnx-c-api.dylib", lib);
#else
  snprintf(path, sizeof(path), "%s/libonnxruntime.so", lib);
  e->runtime = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  snprintf(path, sizeof(path), "%s/libsherpa-onnx-c-api.so", lib);
#endif
  if (!e->runtime || !(e->api = dlopen(path, RTLD_NOW | RTLD_LOCAL)))
    return e;
#define LOAD(name)                                                             \
  if (!(e->name = dlsym(e->api, "SherpaOnnx" #name)))                          \
    return e;
  SHERPA_FUNCTIONS(LOAD)
#undef LOAD
  e->error = 2;
  if (strcmp(e->GetVersionStr(), "2.0.4"))
    return e;

  if (!folder) {
    e->error = 0;
    return e;
  }
  e->error = 3;
  SherpaOnnxOfflineRecognizerConfig c = {0};
  c.feat_config.sample_rate = 16000;
  c.feat_config.feature_dim = 80;
  c.model_config.provider = "cpu";
  c.model_config.num_threads = 4;
  c.decoding_method = boost > 0 ? "modified_beam_search" : "greedy_search";
  c.hotwords_score = boost;
  c.max_active_paths = 4;
  char files[4][4096];
  const char *names[] = {"encoder.int8.onnx", "decoder.int8.onnx",
                         qwen ? "conv_frontend.onnx" : "joiner.int8.onnx",
                         qwen ? "tokenizer" : "tokens.txt"};
  for (int i = 0; i < 4; i++) {
    snprintf(files[i], sizeof(files[i]), "%s/%s", folder, names[i]);
    if (access(files[i], R_OK))
      return e;
  }
  if (qwen) {
    SherpaOnnxOfflineQwen3ASRModelConfig *q = &c.model_config.qwen3_asr;
    q->encoder = files[0];
    q->decoder = files[1];
    q->conv_frontend = files[2];
    q->tokenizer = files[3];
    q->max_total_len = 512;
    q->max_new_tokens = 128;
    q->top_p = 1;
    q->seed = 42;
  } else {
    c.model_config.transducer.encoder = files[0];
    c.model_config.transducer.decoder = files[1];
    c.model_config.transducer.joiner = files[2];
    c.model_config.tokens = files[3];
    c.model_config.model_type = "nemo_transducer";
  }
  e->model = e->CreateOfflineRecognizer(&c);
  if (!e->model)
    return e;
  if (*vad) {
    e->error = 4;
    if (access(vad, R_OK))
      return e;
    SherpaOnnxVadModelConfig v = {0};
    v.silero_vad =
        (SherpaOnnxSileroVadModelConfig){vad, 0.4f, 0.1f, 0.16f, 512, 20.0f};
    v.sample_rate = 16000;
    v.num_threads = 1;
    v.provider = "cpu";
    e->vad = e->CreateVoiceActivityDetector(&v, 120.0f);
    if (!e->vad)
      return e;
  }
  e->error = 0;
  return e;
}

Engine *speech_open(const char *lib, const char *folder, const char *vad,
                    int32_t qwen, double boost) {
  return initialize(moonbit_make_external_object(speech_close, sizeof(Engine)),
                    lib, folder, vad, qwen, boost);
}

float *speech_wave(Engine *e, const char *path) {
  const SherpaOnnxWave *w = e->ReadWave(path);
  int n =
      w && w->sample_rate == 16000 && w->num_samples > 0 ? w->num_samples : 0;
  float *pcm = moonbit_make_float_array_raw(n);
  if (n)
    memcpy(pcm, w->samples, sizeof(float) * n);
  if (w)
    e->FreeWave(w);
  return pcm;
}

static int scan(Engine *e, float *pcm, int n, int32_t **result) {
  int used = 0, cap = 0;
  int32_t *spans = NULL;
  e->VoiceActivityDetectorReset(e->vad);
  // Drain as we feed so long takes never wrap Silero's circular buffer.
  for (int i = 0;;) {
    int done = i == n;
    if (done)
      e->VoiceActivityDetectorFlush(e->vad);
    else {
      int count = n - i > 512 ? 512 : n - i;
      e->VoiceActivityDetectorAcceptWaveform(e->vad, pcm + i, count);
      i += count;
    }
    while (!e->VoiceActivityDetectorEmpty(e->vad)) {
      const SherpaOnnxSpeechSegment *s = e->VoiceActivityDetectorFront(e->vad);
      if (!s)
        goto fail;
      if (s->start >= 0 && s->start < n && s->n > 0) {
        if (used == cap) {
          cap = cap ? cap * 2 : 32;
          int32_t *more = realloc(spans, sizeof(int32_t) * cap);
          if (!more) {
            e->DestroySpeechSegment(s);
            goto fail;
          }
          spans = more;
        }
        spans[used++] = s->start;
        spans[used++] = s->start + s->n > n ? n : s->start + s->n;
      }
      e->DestroySpeechSegment(s);
      e->VoiceActivityDetectorPop(e->vad);
    }
    if (done)
      break;
  }
  *result = spans;
  return used;
fail:
  free(spans);
  return -1;
}

static int32_t *copy_spans(int32_t *spans, int used) {
  if (used < 0)
    return moonbit_make_int32_array(1, -1);
  int32_t *out = moonbit_make_int32_array_raw(used);
  if (used)
    memcpy(out, spans, sizeof(int32_t) * used);
  return out;
}
int32_t *speech_detect(Engine *e, float *pcm) {
  int32_t *spans = NULL;
  int used = scan(e, pcm, Moonbit_array_length(pcm), &spans);
  int32_t *out = copy_spans(spans, used);
  free(spans);
  return out;
}

static int decode_range(Engine *e, float *pcm, int len, int a, int b, int extra,
                        const char *hints) {
  clear_result(e);
  if (a < 0 || b <= a || b > len || b - a > INT32_MAX - extra)
    return -1;
  int n = (b - a < 24000 ? 24000 : b - a) + extra;
  float *buf = calloc(n, sizeof(float));
  if (!buf)
    return -1;
  memcpy(buf, pcm + a, sizeof(float) * (b - a));
  const SherpaOnnxOfflineStream *s =
      *hints ? e->CreateOfflineStreamWithHotwords(e->model, hints)
             : e->CreateOfflineStream(e->model);
  if (s) {
    e->AcceptWaveformOffline(s, 16000, buf, n);
    e->DecodeOfflineStream(e->model, s);
    e->result = e->GetOfflineStreamResult(s);
    e->DestroyOfflineStream(s);
  }
  free(buf);
  if (!e->result || !e->result->text)
    return -1;
  return e->result->tokens_arr ? e->result->count : 0;
}

int32_t speech_decode(Engine *e, float *pcm, int32_t a, int32_t b,
                      int32_t extra, const char *hints) {
  return decode_range(e, pcm, Moonbit_array_length(pcm), a, b, extra, hints);
}

moonbit_bytes_t speech_text(Engine *e, int32_t i) {
  const char *s = i < 0 ? e->result->text : e->result->tokens_arr[i];
  int n = s ? strlen(s) : 0;
  moonbit_bytes_t bytes = moonbit_make_bytes_raw(n);
  if (n)
    memcpy(bytes, s, n);
  return bytes;
}

double speech_time(Engine *e, int32_t i) {
  return e->result->timestamps ? e->result->timestamps[i] : -1;
}

moonbit_bytes_t speech_table(const char *folder) {
  char path[4096];
  if (snprintf(path, sizeof(path), "%s/tokens.txt", folder) >= sizeof(path))
    return moonbit_make_bytes_raw(0);
  FILE *f = fopen(path, "rb");
  if (!f)
    return moonbit_make_bytes_raw(0);
  long size = fseek(f, 0, SEEK_END) == 0 ? ftell(f) : -1;
  rewind(f);
  moonbit_bytes_t out =
      moonbit_make_bytes_raw(size > 0 && size <= 1048576 ? size : 0);
  if (Moonbit_array_length(out) && fread(out, 1, size, f) != (size_t)size) {
    moonbit_decref(out);
    out = moonbit_make_bytes_raw(0);
  }
  fclose(f);
  return out;
}

#include "worker.h"
int32_t speech_probe(const char *lib) {
  Engine local;
  initialize(&local, lib, NULL, NULL, 0, 0);
  int ok = !local.error;
  speech_close(&local);
  return ok;
}
