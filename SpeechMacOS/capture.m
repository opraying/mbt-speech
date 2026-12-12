// Adapted from Sendpoint (MIT). Non-ARC.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#include <math.h>
#include <moonbit.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

// Install once on the main thread before starting capture.
static int32_t (*release_host)(void);
static void (*restore_host)(int32_t);
void mbt_speech_host_hooks(int32_t (*release)(void), void (*restore)(int32_t)) {
  release_host = release;
  restore_host = restore;
}
static int mbt_speech_unlock_host(void) {
  return release_host ? release_host() : 0;
}
static void mbt_speech_lock_host(int32_t token) {
  if (restore_host)
    restore_host(token);
}
/* ---- Capture ----
 *
 * One AVAudioEngine tap converts the microphone to 16 kHz mono float. Every
 * converted sample goes into a 10 s ring; while a take is capturing it is also
 * appended to the take buffer. With the microphone kept warm (voice ready,
 * `keep_mic_warm`, input not Bluetooth) the engine runs between takes, so a
 * take starts with 450 ms of pre-roll from the ring. Otherwise each take
 * starts the engine cold and stops it when it finishes, draining the
 * converter so no tail frames are lost.
 *
 * Engine state is main-thread only; the tap runs on the audio thread and only
 * touches the converter (s_conv_mu) and the sample buffers (s_samples_mu). */

#define SP_RATE 16000
#define SP_FRAME 320
#define SP_RING_CAP (SP_RATE * 10)
#define SP_PRE_ROLL (SP_RATE * 450 / 1000)

static AVAudioEngine *s_audio_engine = nil;
static AVAudioFormat *s_target_format = nil;
static AudioDeviceID s_audio_dev = kAudioObjectUnknown;
static int s_engine_running = 0;
static int s_warm_wanted = 0;
static int s_route_listening = 0;

static pthread_mutex_t s_conv_mu = PTHREAD_MUTEX_INITIALIZER;
static AVAudioConverter *s_converter = nil;

static pthread_mutex_t s_samples_mu = PTHREAD_MUTEX_INITIALIZER;
static float s_ring[SP_RING_CAP];
static size_t s_ring_head = 0;
static size_t s_ring_fill = 0;
static int s_capturing = 0;
static float *s_samples = NULL;
static size_t s_sample_len = 0;
static size_t s_sample_cap = 0;
static size_t s_press_samples = 0;
static size_t s_release_samples = 0;
static double *s_frame_db = NULL;
static size_t s_frame_count = 0;
static size_t s_frame_cap = 0;

static _Atomic uint32_t s_meter_bits = 0;
static _Atomic int s_meter_live = 0;
static int32_t s_has_active_take = 0;
static int32_t s_active_take = 0;
static int s_take_cold = 0;

static void sp_take_append_locked(const float *data, size_t count) {
  if (s_sample_len + count > s_sample_cap) {
    size_t next_cap = s_sample_cap ? s_sample_cap : 16384;
    while (next_cap < s_sample_len + count)
      next_cap *= 2;
    float *next = (float *)realloc(s_samples, next_cap * sizeof(float));
    if (next == NULL)
      return;
    s_samples = next;
    s_sample_cap = next_cap;
  }
  memcpy(s_samples + s_sample_len, data, count * sizeof(float));
  s_sample_len += count;
}

static void sp_capture_push(const float *data, size_t count) {
  if (count == 0 || data == NULL)
    return;
  pthread_mutex_lock(&s_samples_mu);
  for (size_t i = 0; i < count; i++) {
    s_ring[s_ring_head] = data[i];
    s_ring_head = (s_ring_head + 1) % SP_RING_CAP;
  }
  s_ring_fill =
      s_ring_fill + count > SP_RING_CAP ? SP_RING_CAP : s_ring_fill + count;
  if (s_capturing)
    sp_take_append_locked(data, count);
  pthread_mutex_unlock(&s_samples_mu);
}

/* Starts a take buffer with the last `pre` ring samples. */
static void sp_take_begin_locked(size_t pre) {
  s_sample_len = 0;
  s_frame_count = 0;
  s_release_samples = 0;
  if (pre > s_ring_fill)
    pre = s_ring_fill;
  size_t start = (s_ring_head + SP_RING_CAP - pre) % SP_RING_CAP;
  size_t first = SP_RING_CAP - start < pre ? SP_RING_CAP - start : pre;
  if (pre > 0) {
    sp_take_append_locked(s_ring + start, first);
    sp_take_append_locked(s_ring, pre - first);
  }
  s_press_samples = s_sample_len;
  s_capturing = 1;
}

/* DC-removed level of one 20 ms frame in dBFS; non-finite audio reads loud so
   it never counts as quiet. */
static double sp_frame_level_db(const float *frame) {
  double mean = 0.0;
  for (int i = 0; i < SP_FRAME; i++)
    mean += frame[i];
  mean /= SP_FRAME;
  double energy = 0.0;
  for (int i = 0; i < SP_FRAME; i++) {
    double d = frame[i] - mean;
    energy += d * d;
  }
  energy /= SP_FRAME;
  if (!isfinite(energy))
    return 0.0;
  return 10.0 * log10(energy > 1e-18 ? energy : 1e-18);
}

static void sp_frames_update_locked(void) {
  size_t frames = s_sample_len / SP_FRAME;
  if (frames > s_frame_cap) {
    size_t next_cap = s_frame_cap ? s_frame_cap : 512;
    while (next_cap < frames)
      next_cap *= 2;
    double *next = (double *)realloc(s_frame_db, next_cap * sizeof(double));
    if (next == NULL)
      return;
    s_frame_db = next;
    s_frame_cap = next_cap;
  }
  for (; s_frame_count < frames; s_frame_count++) {
    s_frame_db[s_frame_count] =
        sp_frame_level_db(s_samples + s_frame_count * SP_FRAME);
  }
}

static void sp_meter_set(float level) {
  uint32_t bits = 0;
  memcpy(&bits, &level, sizeof(bits));
  atomic_store_explicit(&s_meter_bits, bits, memory_order_relaxed);
}

double mbt_speech_mac_speech_level(void) {
  uint32_t bits = atomic_load_explicit(&s_meter_bits, memory_order_relaxed);
  float v = 0.0f;
  memcpy(&v, &bits, sizeof(v));
  return (double)v;
}

static AudioDeviceID sp_default_input_device(void) {
  AudioDeviceID dev = kAudioObjectUnknown;
  UInt32 size = sizeof(dev);
  AudioObjectPropertyAddress addr = {
      kAudioHardwarePropertyDefaultInputDevice,
      kAudioObjectPropertyScopeGlobal,
      kAudioObjectPropertyElementMain,
  };
  AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size,
                             &dev);
  return dev;
}

/* Keeping a Bluetooth headset's microphone open switches it to its hands-free
   profile, which degrades its audio output for as long as it stays open, so
   Bluetooth inputs are never kept warm. */
static int sp_input_is_bluetooth(AudioDeviceID dev) {
  if (dev == kAudioObjectUnknown)
    return 0;
  UInt32 transport = 0;
  UInt32 size = sizeof(transport);
  AudioObjectPropertyAddress addr = {
      kAudioDevicePropertyTransportType,
      kAudioObjectPropertyScopeGlobal,
      kAudioObjectPropertyElementMain,
  };
  if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, &transport) !=
      noErr)
    return 0;
  return transport == kAudioDeviceTransportTypeBluetooth ||
         transport == kAudioDeviceTransportTypeBluetoothLE;
}

static void sp_use_default_input(void) {
  if (s_engine_running)
    return;
  AudioDeviceID now = sp_default_input_device();
  if (s_audio_engine != nil && now == s_audio_dev)
    return;
  if (s_audio_engine != nil) {
    [s_audio_engine release];
    s_audio_engine = nil;
  }
  s_audio_engine = [[AVAudioEngine alloc] init];
  if (s_target_format == nil) {
    s_target_format =
        [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                         sampleRate:16000.0
                                           channels:1
                                        interleaved:NO];
  }
  AudioUnit unit = [[s_audio_engine inputNode] audioUnit];
  if (unit != NULL && now != kAudioObjectUnknown) {
    AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                         kAudioUnitScope_Global, 0, &now, sizeof(now));
  }
  s_audio_dev = now;
  [s_audio_engine prepare];
}

static void sp_tap_buffer(AVAudioPCMBuffer *buffer,
                          AVAudioConverter *converter) {
  float *const *ch = [buffer floatChannelData];
  AVAudioFrameCount frames = [buffer frameLength];
  if (atomic_load(&s_meter_live) && ch != NULL && ch[0] != NULL && frames > 0) {
    double sum = 0.0;
    for (AVAudioFrameCount i = 0; i < frames; i++) {
      double s = (double)ch[0][i];
      sum += s * s;
    }
    double db = 10.0 * log10(sum / (double)frames > 1e-10 ? sum / (double)frames
                                                          : 1e-10);
    float norm = (float)((db + 55.0) / 45.0);
    if (norm < 0.0f)
      norm = 0.0f;
    if (norm > 1.0f)
      norm = 1.0f;
    sp_meter_set(norm);
  }
  double ratio = 16000.0 / [[buffer format] sampleRate];
  AVAudioFrameCount cap = (AVAudioFrameCount)((double)frames * ratio) + 64;
  AVAudioPCMBuffer *outBuf =
      [[AVAudioPCMBuffer alloc] initWithPCMFormat:s_target_format
                                    frameCapacity:cap];
  if (outBuf == nil)
    return;
  NSError *err = nil;
  pthread_mutex_lock(&s_conv_mu);
  if (s_converter == converter) {
    __block BOOL supplied = NO;
    [converter convertToBuffer:outBuf
                         error:&err
            withInputFromBlock:^AVAudioBuffer *(
                AVAudioPacketCount inPackets,
                AVAudioConverterInputStatus *outStatus) {
              (void)inPackets;
              if (supplied) {
                *outStatus = AVAudioConverterInputStatus_NoDataNow;
                return nil;
              }
              supplied = YES;
              *outStatus = AVAudioConverterInputStatus_HaveData;
              return buffer;
            }];
    /* Pushed under the converter lock so a final drain never lands first. */
    float *const *outCh = [outBuf floatChannelData];
    if (err == nil && [outBuf frameLength] > 0 && outCh != NULL &&
        outCh[0] != NULL) {
      sp_capture_push(outCh[0], (size_t)[outBuf frameLength]);
    }
  }
  pthread_mutex_unlock(&s_conv_mu);
  [outBuf release];
}

/* Flushes the frames a sample-rate converter still holds at end of stream.
   Caller holds s_conv_mu. */
static void sp_drain_converter_locked(AVAudioConverter *converter) {
  for (int i = 0; i < 16; i++) {
    AVAudioPCMBuffer *out =
        [[AVAudioPCMBuffer alloc] initWithPCMFormat:s_target_format
                                      frameCapacity:4096];
    if (out == nil)
      return;
    NSError *err = nil;
    AVAudioConverterOutputStatus status =
        [converter convertToBuffer:out
                             error:&err
                withInputFromBlock:^AVAudioBuffer *(
                    AVAudioPacketCount inPackets,
                    AVAudioConverterInputStatus *outStatus) {
                  (void)inPackets;
                  *outStatus = AVAudioConverterInputStatus_EndOfStream;
                  return nil;
                }];
    AVAudioFrameCount got = [out frameLength];
    float *const *ch = [out floatChannelData];
    if (err == nil && got > 0 && ch != NULL && ch[0] != NULL)
      sp_capture_push(ch[0], got);
    [out release];
    if (err != nil || got == 0 ||
        status != AVAudioConverterOutputStatus_HaveData)
      return;
  }
}

/* Stops the engine; with `drain`, the converter's last frames reach the take.
 */
static void sp_engine_stop(int drain) {
  if (!s_engine_running)
    return;
  [s_audio_engine stop];
  [[s_audio_engine inputNode] removeTapOnBus:0];
  pthread_mutex_lock(&s_conv_mu);
  AVAudioConverter *converter = s_converter;
  s_converter = nil;
  if (drain && converter != nil)
    sp_drain_converter_locked(converter);
  pthread_mutex_unlock(&s_conv_mu);
  [converter release];
  s_engine_running = 0;
}

static void sp_apply_warm(void);

static OSStatus
sp_default_input_changed(AudioObjectID obj, UInt32 count,
                         const AudioObjectPropertyAddress *addrs, void *ctx) {
  (void)obj;
  (void)count;
  (void)addrs;
  (void)ctx;
  dispatch_async(dispatch_get_main_queue(), ^{
    sp_apply_warm();
  });
  return noErr;
}

/* A new default input, or an engine the system stopped (its device went away
   or changed format), rebuilds the warm engine once no take is running. */
static void sp_listen_for_route_changes(void) {
  if (s_route_listening)
    return;
  s_route_listening = 1;
  AudioObjectPropertyAddress addr = {
      kAudioHardwarePropertyDefaultInputDevice,
      kAudioObjectPropertyScopeGlobal,
      kAudioObjectPropertyElementMain,
  };
  AudioObjectAddPropertyListener(kAudioObjectSystemObject, &addr,
                                 sp_default_input_changed, NULL);
  [[NSNotificationCenter defaultCenter]
      addObserverForName:AVAudioEngineConfigurationChangeNotification
                  object:nil
                   queue:[NSOperationQueue mainQueue]
              usingBlock:^(NSNotification *note) {
                (void)note;
                sp_apply_warm();
              }];
}

static int sp_engine_start(char *err, size_t err_cap) {
  if (s_engine_running)
    return 1;
  sp_use_default_input();
  if (s_audio_dev == kAudioObjectUnknown) {
    snprintf(err, err_cap, "no input device");
    return 0;
  }
  AVAudioInputNode *input = [s_audio_engine inputNode];
  AVAudioFormat *micFormat = [input inputFormatForBus:0];
  if (micFormat == nil || [micFormat sampleRate] <= 0.0 ||
      [micFormat channelCount] == 0) {
    snprintf(err, err_cap, "input device has no audio format");
    return 0;
  }
  AVAudioConverter *converter =
      [[AVAudioConverter alloc] initFromFormat:micFormat
                                      toFormat:s_target_format];
  if (converter == nil) {
    snprintf(err, err_cap, "cannot convert the input format");
    return 0;
  }
  pthread_mutex_lock(&s_samples_mu);
  s_ring_head = 0;
  s_ring_fill = 0;
  pthread_mutex_unlock(&s_samples_mu);
  pthread_mutex_lock(&s_conv_mu);
  s_converter = converter;
  pthread_mutex_unlock(&s_conv_mu);
  [input removeTapOnBus:0];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  [input installTapOnBus:0
              bufferSize:1024
                  format:micFormat
                   block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
                     (void)when;
                     sp_tap_buffer(buffer, converter);
                   }];
#pragma clang diagnostic pop
  NSError *startErr = nil;
  if (![s_audio_engine startAndReturnError:&startErr]) {
    [input removeTapOnBus:0];
    pthread_mutex_lock(&s_conv_mu);
    s_converter = nil;
    pthread_mutex_unlock(&s_conv_mu);
    [converter release];
    snprintf(err, err_cap, "%s",
             startErr ? [[startErr localizedDescription] UTF8String]
                      : "audio engine did not start");
    return 0;
  }
  s_engine_running = 1;
  return 1;
}

/* Runs the engine between takes exactly when it should stay warm, rebuilding
   it after a route change. A running take is left alone; finishing or
   cancelling it calls this again. */
static void sp_apply_warm(void) {
  if (s_has_active_take)
    return;
  AudioDeviceID dev = sp_default_input_device();
  if (s_engine_running && (dev != s_audio_dev || ![s_audio_engine isRunning])) {
    sp_engine_stop(0);
  }
  if (s_warm_wanted && !sp_input_is_bluetooth(dev)) {
    char err[256];
    if (!sp_engine_start(err, sizeof(err))) {
      fprintf(stderr, "Microphone not kept warm: %s\n", err);
    }
  } else {
    sp_engine_stop(0);
  }
}

void mbt_speech_mac_mic_set_warm(int32_t want) {
  int wanted = want != 0;
  if (wanted == s_warm_wanted)
    return;
  int32_t tok = mbt_speech_unlock_host();
  @autoreleasepool {
    s_warm_wanted = wanted;
    if (wanted)
      sp_listen_for_route_changes();
    sp_apply_warm();
  }
  mbt_speech_lock_host(tok);
}
int32_t mbt_speech_mac_speech_start(int32_t take) {
  int32_t tok = mbt_speech_unlock_host();
  @autoreleasepool {
    if (s_engine_running && (sp_default_input_device() != s_audio_dev ||
                             ![s_audio_engine isRunning])) {
      sp_engine_stop(0);
    }
    int warm = s_engine_running;
    pthread_mutex_lock(&s_samples_mu);
    sp_take_begin_locked(warm ? SP_PRE_ROLL : 0);
    pthread_mutex_unlock(&s_samples_mu);
    s_has_active_take = 1;
    s_active_take = take;
    s_take_cold = !warm;
    atomic_store(&s_meter_live, 1);
    char err[256];
    if (!warm && !sp_engine_start(err, sizeof(err))) {
      fprintf(stderr, "Microphone did not start: %s\n", err);
      pthread_mutex_lock(&s_samples_mu);
      s_capturing = 0;
      s_sample_len = 0;
      pthread_mutex_unlock(&s_samples_mu);
      s_has_active_take = 0;
      atomic_store(&s_meter_live, 0);
    }
  }
  mbt_speech_lock_host(tok);
  return s_has_active_take;
}

/* Marks the key release; returns the frame it falls in, or -1 when `take` is
   not the running take. */
int32_t mbt_speech_mac_speech_release(int32_t take) {
  if (!s_has_active_take || s_active_take != take)
    return -1;
  atomic_store(&s_meter_live, 0);
  sp_meter_set(0.0f);
  pthread_mutex_lock(&s_samples_mu);
  s_release_samples = s_sample_len;
  pthread_mutex_unlock(&s_samples_mu);
  return (int32_t)(s_release_samples / SP_FRAME);
}

/* The frame the key went down in: the pre-roll before it. */
int32_t mbt_speech_mac_speech_press_frame(void) {
  pthread_mutex_lock(&s_samples_mu);
  int32_t frame = (int32_t)(s_press_samples / SP_FRAME);
  pthread_mutex_unlock(&s_samples_mu);
  return frame;
}

int32_t mbt_speech_mac_speech_frame_count(void) {
  pthread_mutex_lock(&s_samples_mu);
  int32_t n = (int32_t)(s_sample_len / SP_FRAME);
  pthread_mutex_unlock(&s_samples_mu);
  return n;
}

/* Copies up to `cap` frame levels (dBFS) of the running take into `out`;
   returns how many. */
int32_t mbt_speech_mac_speech_frame_levels(double *out, int32_t cap) {
  pthread_mutex_lock(&s_samples_mu);
  sp_frames_update_locked();
  size_t n = s_frame_count < (size_t)cap ? s_frame_count : (size_t)cap;
  memcpy(out, s_frame_db, n * sizeof(double));
  pthread_mutex_unlock(&s_samples_mu);
  return (int32_t)n;
}

/* Ends the running take without transcribing it. */
static void sp_take_end(int drain) {
  if (s_has_active_take && s_take_cold)
    sp_engine_stop(drain);
  pthread_mutex_lock(&s_samples_mu);
  s_capturing = 0;
  pthread_mutex_unlock(&s_samples_mu);
  s_has_active_take = 0;
  atomic_store(&s_meter_live, 0);
  sp_meter_set(0.0f);
}
void mbt_speech_mac_speech_cancel(void) {
  int32_t tok = mbt_speech_unlock_host();
  @autoreleasepool {
    sp_take_end(0);
    pthread_mutex_lock(&s_samples_mu);
    s_sample_len = 0;
    pthread_mutex_unlock(&s_samples_mu);
    sp_apply_warm();
  }
  mbt_speech_lock_host(tok);
}

/* ---- Offscreen transcription of an audio file (smoke runner) ---- */

/* Reads `path` as 16 kHz mono float; returns malloc'd samples or NULL. */
static float *sp_read_audio_file(const char *path, size_t *len_out, char *err,
                                 size_t err_cap) {
  *len_out = 0;
  NSError *nsErr = nil;
  AVAudioFile *file = [[AVAudioFile alloc]
      initForReading:[NSURL
                         fileURLWithPath:[NSString stringWithUTF8String:path]]
               error:&nsErr];
  if (file == nil) {
    snprintf(err, err_cap, "cannot open %s", path);
    return NULL;
  }
  AVAudioFormat *fmt = [file processingFormat];
  AVAudioFrameCount frames = (AVAudioFrameCount)[file length];
  AVAudioPCMBuffer *in = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt
                                                       frameCapacity:frames];
  if (in == nil || ![file readIntoBuffer:in error:&nsErr]) {
    [in release];
    [file release];
    snprintf(err, err_cap, "cannot read %s", path);
    return NULL;
  }
  if (s_target_format == nil) {
    s_target_format =
        [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                         sampleRate:16000.0
                                           channels:1
                                        interleaved:NO];
  }
  AVAudioConverter *converter =
      [[AVAudioConverter alloc] initFromFormat:fmt toFormat:s_target_format];
  AVAudioFrameCount cap =
      (AVAudioFrameCount)((double)frames * 16000.0 / [fmt sampleRate]) + 4096;
  AVAudioPCMBuffer *out =
      [[AVAudioPCMBuffer alloc] initWithPCMFormat:s_target_format
                                    frameCapacity:cap];
  float *samples = NULL;
  if (converter != nil && out != nil) {
    __block BOOL supplied = NO;
    [converter convertToBuffer:out
                         error:&nsErr
            withInputFromBlock:^AVAudioBuffer *(
                AVAudioPacketCount inPackets,
                AVAudioConverterInputStatus *outStatus) {
              (void)inPackets;
              if (supplied) {
                *outStatus = AVAudioConverterInputStatus_EndOfStream;
                return nil;
              }
              supplied = YES;
              *outStatus = AVAudioConverterInputStatus_HaveData;
              return in;
            }];
    AVAudioFrameCount got = [out frameLength];
    samples = (float *)malloc((got > 0 ? got : 1) * sizeof(float));
    if (samples != NULL) {
      memcpy(samples, [out floatChannelData][0], got * sizeof(float));
      *len_out = got;
    }
  } else {
    snprintf(err, err_cap, "cannot convert %s to 16 kHz", path);
  }
  [out release];
  [converter release];
  [in release];
  [file release];
  return samples;
}

float *mbt_speech_mac_capture_end(int32_t take, int32_t tail) {
  if (!s_has_active_take || s_active_take != take)
    return moonbit_make_float_array_raw(0);
  int tok = mbt_speech_unlock_host();
  @autoreleasepool {
    sp_take_end(1);
    sp_apply_warm();
  }
  mbt_speech_lock_host(tok);
  pthread_mutex_lock(&s_samples_mu);
  size_t keep = (s_release_samples / SP_FRAME + (size_t)tail) * SP_FRAME;
  size_t len = keep < s_sample_len ? keep : s_sample_len;
  float *pcm = moonbit_make_float_array_raw((int32_t)len);
  if (len)
    memcpy(pcm, s_samples, len * sizeof(float));
  s_sample_len = 0;
  pthread_mutex_unlock(&s_samples_mu);
  return pcm;
}

float *mbt_speech_mac_audio_file(const char *path) {
  size_t len = 0;
  char error[512] = {0};
  float *pcm;
  @autoreleasepool {
    pcm = sp_read_audio_file(path, &len, error, sizeof(error));
  }
  if (!pcm)
    fprintf(stderr, "%s\n", error);
  float *copy = moonbit_make_float_array_raw(pcm ? (int32_t)len : 0);
  if (pcm && len)
    memcpy(copy, pcm, len * sizeof(float));
  free(pcm);
  return copy;
}

static _Atomic int permission;
void mbt_speech_mac_authorize(void) {
  atomic_store(&permission, 0);
  [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                           completionHandler:^(BOOL granted) {
                             atomic_store(&permission, granted ? 1 : -1);
                           }];
}
int32_t mbt_speech_mac_permission(void) { return atomic_load(&permission); }
int32_t mbt_speech_mac_english(void) {
  NSString *lang = [NSLocale preferredLanguages].firstObject;
  return !lang || [lang.lowercaseString hasPrefix:@"en"];
}
double mbt_speech_now(void) {
  return [NSProcessInfo processInfo].systemUptime * 1000;
}
void mbt_speech_pause(void) { [NSThread sleepForTimeInterval:0.005]; }
