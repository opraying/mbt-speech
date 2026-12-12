// The owner polls from MoonBit. A detached job holds a second native reference
// until it publishes completion. No MoonBit allocation or callback on pthreads.
#include <pthread.h>
#include <stdatomic.h>
typedef struct {
  Engine engine;
  atomic_int refs;
  atomic_int busy;
  char *lib, *model, *vad;
  int qwen, len, start, end, count;
  float *pcm;
  int32_t *spans;
} Worker;

static void drop_worker(Worker *w) {
  if (atomic_fetch_sub(&w->refs, 1) != 1)
    return;
  speech_close(&w->engine);
  free(w->pcm);
  free(w->spans);
  free(w->lib);
  free(w->model);
  free(w->vad);
  free(w);
}

static void release_owner(void *raw) {
  Worker **owner = raw;
  if (*owner)
    drop_worker(*owner);
  *owner = NULL;
}

static void *job(void *raw) {
  Worker *w = raw;
  if (w->lib) {
    initialize(&w->engine, w->lib, w->model, w->vad, w->qwen, 0);
    free(w->lib);
    w->lib = NULL;
  } else if (w->end < 0) {
    w->count = w->engine.vad ? scan(&w->engine, w->pcm, w->len, &w->spans) : 0;
  } else {
    w->count = decode_range(&w->engine, w->pcm, w->len, w->start, w->end,
                            w->qwen ? 0 : 6400, "");
  }
  atomic_store(&w->busy, 0);
  drop_worker(w);
  return NULL;
}

static int start_job(Worker *w) {
  pthread_t thread;
  atomic_store(&w->busy, 1);
  atomic_fetch_add(&w->refs, 1);
  if (pthread_create(&thread, NULL, job, w) != 0) {
    atomic_store(&w->busy, 0);
    drop_worker(w);
    return 0;
  }
  pthread_detach(thread);
  return 1;
}

Worker **speech_worker_new(const char *lib, const char *model, const char *vad,
                           int32_t qwen) {
  Worker **owner =
      moonbit_make_external_object(release_owner, sizeof(Worker *));
  Worker *w = *owner = calloc(1, sizeof(Worker));
  if (!w)
    return owner;
  atomic_init(&w->refs, 1);
  atomic_init(&w->busy, 0);
  w->qwen = qwen;
  w->lib = strdup(lib);
  w->model = strdup(model);
  w->vad = strdup(vad);
  if (!w->lib || !w->model || !w->vad || !start_job(w))
    release_owner(owner);
  return owner;
}

int32_t speech_worker_status(Worker **owner) {
  Worker *w = *owner;
  return !w ? 5 : atomic_load(&w->busy) ? -1 : w->engine.error;
}

void speech_worker_reset(Worker **owner) {
  Worker *w = *owner;
  if (!w || atomic_load(&w->busy))
    return;
  free(w->pcm);
  w->pcm = NULL;
  free(w->spans);
  w->spans = NULL;
  clear_result(&w->engine);
  w->len = 0;
}

int32_t speech_worker_scan(Worker **owner, float *pcm) {
  if (speech_worker_status(owner))
    return 0;
  speech_worker_reset(owner);
  Worker *w = *owner;
  w->len = Moonbit_array_length(pcm);
  w->pcm = malloc(sizeof(float) * w->len);
  if (!w->pcm)
    return 0;
  memcpy(w->pcm, pcm, sizeof(float) * w->len);
  w->end = -1;
  return start_job(w);
}

int32_t *speech_worker_spans(Worker **owner) {
  return copy_spans((*owner)->spans, (*owner)->count);
}

int32_t speech_worker_decode(Worker **owner, int32_t a, int32_t b) {
  if (speech_worker_status(owner))
    return 0;
  Worker *w = *owner;
  w->start = a;
  w->end = b;
  return start_job(w);
}

int32_t speech_worker_count(Worker **owner) { return (*owner)->count; }
moonbit_bytes_t speech_worker_text(Worker **owner, int32_t i) {
  return speech_text(&(*owner)->engine, i);
}
double speech_worker_time(Worker **owner, int32_t i) {
  return speech_time(&(*owner)->engine, i);
}
