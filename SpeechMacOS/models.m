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
static int sp_file_exists(const char *path) {
  if (path == NULL || path[0] == '\0')
    return 0;
  struct stat st;
  return stat(path, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0;
}
typedef struct {
  const char *id;
  const char *url;
  int is_qwen3;
} sp_model_spec_t;

#define SP_VAD_FILE "silero_vad.onnx"
#define SP_VAD_URL                                                             \
  "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"        \
  "silero_vad.onnx"

static _Atomic int32_t s_load_gen;
static pthread_mutex_t state_lock = PTHREAD_MUTEX_INITIALIZER;
static int progress;
static char failure[512];
static void publish(int gen, int value, const char *msg) {
  pthread_mutex_lock(&state_lock);
  if (gen == atomic_load(&s_load_gen)) {
    progress = value;
    strlcpy(failure, msg, sizeof(failure));
  }
  pthread_mutex_unlock(&state_lock);
}
static int sp_model_dir_ready(const char *dir, int is_qwen3) {
  char p[2048];
  if (is_qwen3) {
    snprintf(p, sizeof(p), "%s/conv_frontend.onnx", dir);
    if (!sp_file_exists(p))
      return 0;
    snprintf(p, sizeof(p), "%s/encoder.int8.onnx", dir);
    if (!sp_file_exists(p))
      return 0;
    snprintf(p, sizeof(p), "%s/decoder.int8.onnx", dir);
    if (!sp_file_exists(p))
      return 0;
    snprintf(p, sizeof(p), "%s/tokenizer/vocab.json", dir);
    return sp_file_exists(p);
  }
  snprintf(p, sizeof(p), "%s/encoder.int8.onnx", dir);
  if (!sp_file_exists(p))
    return 0;
  snprintf(p, sizeof(p), "%s/decoder.int8.onnx", dir);
  if (!sp_file_exists(p))
    return 0;
  snprintf(p, sizeof(p), "%s/joiner.int8.onnx", dir);
  if (!sp_file_exists(p))
    return 0;
  snprintf(p, sizeof(p), "%s/tokens.txt", dir);
  return sp_file_exists(p);
}

@interface MbtSpeechDownloader : NSObject <NSURLSessionDownloadDelegate> {
@public
  int32_t _gen;
  int32_t _lastPct;
  BOOL _report;
  dispatch_semaphore_t _sem;
  NSString *_destArchivePath;
  NSString *_errorMsg;
  BOOL _ok;
}
@end

@implementation MbtSpeechDownloader

- (void)URLSession:(NSURLSession *)session
                 downloadTask:(NSURLSessionDownloadTask *)downloadTask
                 didWriteData:(int64_t)bytesWritten
            totalBytesWritten:(int64_t)totalBytesWritten
    totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
  (void)session;
  (void)bytesWritten;
  if (atomic_load(&s_load_gen) != _gen) {
    [downloadTask cancel];
    return;
  }
  if (totalBytesExpectedToWrite > 0) {
    int32_t pct =
        (int32_t)((totalBytesWritten * 100) / totalBytesExpectedToWrite);
    if (pct < 0)
      pct = 0;
    if (pct > 100)
      pct = 100;
    if (_report && pct != _lastPct) {
      _lastPct = pct;
      publish(_gen, pct, "");
    }
  }
}

- (void)URLSession:(NSURLSession *)session
                 downloadTask:(NSURLSessionDownloadTask *)downloadTask
    didFinishDownloadingToURL:(NSURL *)location {
  (void)session;
  NSHTTPURLResponse *http =
      [downloadTask.response isKindOfClass:[NSHTTPURLResponse class]]
          ? (NSHTTPURLResponse *)downloadTask.response
          : nil;
  if (http != nil && http.statusCode != 200) {
    _errorMsg = [[NSString stringWithFormat:@"Download failed (HTTP %ld)",
                                            (long)http.statusCode] retain];
    return;
  }
  NSFileManager *fm = [NSFileManager defaultManager];
  [fm removeItemAtPath:_destArchivePath error:nil];
  NSError *err = nil;
  if (![fm moveItemAtURL:location
                   toURL:[NSURL fileURLWithPath:_destArchivePath]
                   error:&err]) {
    _errorMsg = [[NSString stringWithFormat:@"Download save failed: %@",
                                            err.localizedDescription] retain];
    return;
  }
  _ok = YES;
}

- (void)URLSession:(NSURLSession *)session
                    task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
  (void)session;
  (void)task;
  if (error != nil && _errorMsg == nil) {
    _errorMsg = [[NSString stringWithFormat:@"Download failed: %@",
                                            error.localizedDescription] retain];
  }
  dispatch_semaphore_signal(_sem);
}

@end

/* Downloads `url` to `dest_path`, reporting progress when `report`. Returns 0
   with `err_buf` set on failure, or with it empty when a newer load superseded
   this one. */
static int sp_download_url(const char *url_str, NSString *dest_path,
                           int32_t gen, BOOL report, char *err_buf,
                           size_t err_cap) {
  NSFileManager *fm = [NSFileManager defaultManager];
  [fm removeItemAtPath:dest_path error:nil];
  if (report)
    publish(gen, 0, "");

  MbtSpeechDownloader *dl = [[MbtSpeechDownloader alloc] init];
  dl->_gen = gen;
  dl->_lastPct = 0;
  dl->_report = report;
  dl->_sem = dispatch_semaphore_create(0);
  dl->_destArchivePath = [dest_path retain];
  dl->_errorMsg = nil;
  dl->_ok = NO;

  NSOperationQueue *q = [[NSOperationQueue alloc] init];
  q.maxConcurrentOperationCount = 1;
  NSURLSessionConfiguration *cfg =
      [NSURLSessionConfiguration ephemeralSessionConfiguration];
  cfg.timeoutIntervalForRequest = 30.0;
  cfg.timeoutIntervalForResource = 1800.0;
  NSURLSession *sess = [NSURLSession sessionWithConfiguration:cfg
                                                     delegate:dl
                                                delegateQueue:q];
  NSURL *url = [NSURL URLWithString:[NSString stringWithUTF8String:url_str]];
  NSURLSessionDownloadTask *task = [sess downloadTaskWithURL:url];
  [task resume];

  while (dispatch_semaphore_wait(
      dl->_sem, dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC))) {
    if (atomic_load(&s_load_gen) != gen)
      [task cancel];
  }
  [sess finishTasksAndInvalidate];
  [q release];

  BOOL ok = dl->_ok;
  NSString *errMsg = dl->_errorMsg ? [dl->_errorMsg autorelease] : nil;
  [dl->_destArchivePath release];
  dispatch_release(dl->_sem);
  [dl release];

  if (atomic_load(&s_load_gen) != gen) {
    [fm removeItemAtPath:dest_path error:nil];
    return 0;
  }
  if (!ok) {
    [fm removeItemAtPath:dest_path error:nil];
    snprintf(err_buf, err_cap, "%s",
             errMsg ? [errMsg UTF8String] : "Voice model download failed");
    return 0;
  }
  return 1;
}

static int sp_download_and_extract(const sp_model_spec_t *spec,
                                   const char *models_root,
                                   const char *final_dir, int32_t gen,
                                   char *err_buf, size_t err_cap) {
  @autoreleasepool {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *rootPath = [NSString stringWithUTF8String:models_root];
    NSError *mkdirErr = nil;
    if (![fm createDirectoryAtPath:rootPath
            withIntermediateDirectories:YES
                             attributes:nil
                                  error:&mkdirErr]) {
      snprintf(err_buf, err_cap, "Cannot create cache directory");
      return 0;
    }

    NSString *uid = [NSUUID UUID].UUIDString;
    NSString *archivePath = [rootPath
        stringByAppendingPathComponent:[@".download-"
                                           stringByAppendingString:uid]];
    NSString *stagePath = [rootPath
        stringByAppendingPathComponent:[@".stage-"
                                           stringByAppendingString:uid]];
    if (!sp_download_url(spec->url, archivePath, gen, YES, err_buf, err_cap))
      return 0;

    publish(gen, -1, "");
    [fm createDirectoryAtPath:stagePath
        withIntermediateDirectories:YES
                         attributes:nil
                              error:nil];

    NSTask *tar = [[NSTask alloc] init];
    tar.executableURL = [NSURL fileURLWithPath:@"/usr/bin/tar"];
    tar.arguments =
        @[ @"-xjf", archivePath, @"--strip-components=1", @"-C", stagePath ];
    NSError *tarErr = nil;
    BOOL launched = [tar launchAndReturnError:&tarErr];
    if (launched) {
      [tar waitUntilExit];
    }
    int status = launched ? tar.terminationStatus : -1;
    [tar release];
    [fm removeItemAtPath:archivePath error:nil];

    if (status != 0 ||
        !sp_model_dir_ready(stagePath.fileSystemRepresentation,
                            spec->is_qwen3) ||
        atomic_load(&s_load_gen) != gen) {
      [fm removeItemAtPath:stagePath error:nil];
      snprintf(err_buf, err_cap, "Voice model extraction failed");
      return 0;
    }

    NSString *finalPath = [NSString stringWithUTF8String:final_dir];
    if (sp_model_dir_ready(final_dir, spec->is_qwen3)) {
      [fm removeItemAtPath:stagePath error:nil];
      return 1;
    }
    // Keep the old directory intact if installation fails.
    BOOL installed;
    if ([fm fileExistsAtPath:finalPath]) {
      installed = [fm replaceItemAtURL:[NSURL fileURLWithPath:finalPath]
                         withItemAtURL:[NSURL fileURLWithPath:stagePath]
                        backupItemName:nil
                               options:0
                      resultingItemURL:nil
                                 error:nil];
    } else {
      installed = [fm moveItemAtPath:stagePath toPath:finalPath error:nil];
    }
    if (!installed) {
      [fm removeItemAtPath:stagePath error:nil];
      snprintf(err_buf, err_cap, "Voice model install failed");
      return 0;
    }
    return 1;
  }
}

int32_t mbt_speech_cached(const char *path, int32_t qwen) {
  return sp_model_dir_ready(path, qwen);
}
int32_t mbt_speech_exists(const char *path) { return sp_file_exists(path); }

void mbt_speech_abort_load(void) { atomic_fetch_add(&s_load_gen, 1); }

void mbt_speech_fetch(const char *root, const char *name, const char *url,
                      int32_t qwen) {
  int32_t gen = atomic_fetch_add(&s_load_gen, 1) + 1;
  publish(gen, -1, "");
  NSString *base = [NSString stringWithUTF8String:root];
  NSString *key = [NSString stringWithUTF8String:name];
  NSString *source = [NSString stringWithUTF8String:url];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    @autoreleasepool {
      sp_model_spec_t spec = {key.UTF8String, source.UTF8String, qwen};
      NSString *dir = [base stringByAppendingPathComponent:key];
      char err[512] = {0};
      if (!sp_model_dir_ready(dir.fileSystemRepresentation, qwen) &&
          !sp_download_and_extract(&spec, base.fileSystemRepresentation,
                                   dir.fileSystemRepresentation, gen, err,
                                   sizeof(err))) {
        publish(gen, -2, err);
        return;
      }
      if (gen != atomic_load(&s_load_gen))
        return;
      NSString *file = [base stringByAppendingPathComponent:@SP_VAD_FILE];
      if (!sp_file_exists(file.fileSystemRepresentation)) {
        NSString *part = [base
            stringByAppendingPathComponent:
                [@".vad-" stringByAppendingString:[NSUUID UUID].UUIDString]];
        if (sp_download_url(SP_VAD_URL, part, gen, NO, err, sizeof(err))) {
          [[NSFileManager defaultManager] moveItemAtPath:part
                                                  toPath:file
                                                   error:nil];
        }
        [[NSFileManager defaultManager] removeItemAtPath:part error:nil];
      }
      publish(gen, 101, "");
    }
  });
}

int32_t mbt_speech_progress(void) {
  pthread_mutex_lock(&state_lock);
  int value = progress;
  pthread_mutex_unlock(&state_lock);
  return value;
}
moonbit_bytes_t mbt_speech_error(void) {
  pthread_mutex_lock(&state_lock);
  int n = strlen(failure);
  moonbit_bytes_t out = moonbit_make_bytes_raw(n);
  if (n)
    memcpy(out, failure, n);
  pthread_mutex_unlock(&state_lock);
  return out;
}
