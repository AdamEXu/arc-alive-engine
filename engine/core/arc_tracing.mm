#import "arc/api/ArcCore.h"

#include <memory>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_stub_support.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/memory/ref_counted.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/thread_pool.h"
#include "base/trace_event/trace_config.h"
#include "services/tracing/public/cpp/perfetto/perfetto_config.h"
#include "third_party/perfetto/include/perfetto/tracing/tracing.h"
#include "third_party/zlib/google/compression_utils.h"

@interface ArcTracingController ()
- (void)arc_sessionStarted:(int)generation;
- (void)arc_sessionStopped:(int)generation;
- (void)arc_traceRead:(std::string)data generation:(int)generation;
- (void)arc_traceWritten:(BOOL)written generation:(int)generation;
@end

namespace {

struct TraceBuffer : public base::RefCountedThreadSafe<TraceBuffer> {
  std::string data;

 private:
  friend class base::RefCountedThreadSafe<TraceBuffer>;
  ~TraceBuffer() = default;
};

bool WriteTrace(const base::FilePath& path, std::string data) {
  if (base::EndsWith(path.value(), ".gz",
                     base::CompareCase::INSENSITIVE_ASCII)) {
    std::string compressed;
    if (!compression::GzipCompress(data, &compressed)) {
      return false;
    }
    data = std::move(compressed);
  }
  if (!path.DirName().empty() && !base::CreateDirectory(path.DirName())) {
    return false;
  }
  return base::WriteFile(path, data);
}

// The app always sets an absolute <dir>/trace_log.perfetto-trace.gz
// (runtime-observations.md 12.7); anything else goes to the temporary
// directory.
base::FilePath ResolveTracePath(NSString* filePath) {
  NSString* path = filePath.length ? filePath : @"trace_log.perfetto-trace.gz";
  path = path.stringByExpandingTildeInPath;
  if (!path.absolutePath) {
    path = [NSTemporaryDirectory() stringByAppendingPathComponent:path];
  }
  return base::FilePath(base::SysNSStringToUTF8(path));
}

}  // namespace

// Records a Perfetto trace of every process through Chromium's tracing service
// (the same data chrome://tracing records) and writes it to the configured
// file, gzip-compressed when the name ends in .gz. The app reads the
// controller and sets its delegate off the main thread (runtime-observations.md
// 7.2); every other call and every callback is on the main thread.
@implementation ArcTracingController {
  __weak id<ArcTracingControllerDelegate> _delegate;
  std::unique_ptr<perfetto::TracingSession> _session;
  base::FilePath _path;
  int _generation;
  BOOL _tracing;
  BOOL _stopping;
  BOOL _aborting;
}

- (BOOL)isTracing {
  return _tracing;
}

- (void)setDelegate:(id<ArcTracingControllerDelegate>)delegate {
  @synchronized(self) {
    _delegate = delegate;
  }
}

- (id<ArcTracingControllerDelegate>)arc_delegate {
  @synchronized(self) {
    return _delegate;
  }
}

- (BOOL)start:(ArcTracingConfiguration*)start {
  if (_tracing || arc::IsShuttingDown()) {
    return NO;
  }
  perfetto::TraceConfig config = tracing::GetDefaultPerfettoConfig(
      base::trace_event::TraceConfig(), start.privacyFilteringEnabled);
  if (start.tracingDuration > 0) {
    config.set_duration_ms(
        static_cast<uint32_t>(start.tracingDuration * 1000.0));
  }
  _session = perfetto::Tracing::NewTrace(perfetto::BackendType::kCustomBackend);
  if (!_session) {
    return NO;
  }
  _path = ResolveTracePath(start.filePath);
  _tracing = YES;
  _stopping = NO;
  _aborting = NO;
  int generation = ++_generation;
  __weak ArcTracingController* weakSelf = self;
  _session->Setup(config);
  _session->SetOnStartCallback([weakSelf, generation] {
    ArcPostToMain(^{
      [weakSelf arc_sessionStarted:generation];
    });
  });
  auto stopped = [weakSelf, generation] {
    ArcPostToMain(^{
      [weakSelf arc_sessionStopped:generation];
    });
  };
  _session->SetOnStopCallback(stopped);
  _session->SetOnErrorCallback([stopped](perfetto::TracingError error) {
    LOG(ERROR) << "ArcCore: tracing error " << error.message;
    stopped();
  });
  _session->Start();
  return YES;
}

- (BOOL)stop {
  if (!_tracing || _stopping) {
    return NO;
  }
  _stopping = YES;
  _session->Stop();
  return YES;
}

- (BOOL)abort {
  if (!_tracing) {
    return NO;
  }
  _aborting = YES;
  if (!_stopping) {
    _stopping = YES;
    _session->Stop();
  }
  return YES;
}

- (void)arc_sessionStarted:(int)generation {
  if (generation != _generation || !_tracing || _stopping) {
    return;
  }
  id<ArcTracingControllerDelegate> delegate = [self arc_delegate];
  if (!arc::IsShuttingDown() &&
      [delegate respondsToSelector:@selector(tracingControllerDidStartTracing:)]) {
    [delegate tracingControllerDidStartTracing:self];
  }
}

- (void)arc_sessionStopped:(int)generation {
  if (generation != _generation || !_tracing || !_session) {
    return;
  }
  _stopping = YES;
  if (_aborting) {
    [self arc_finish:nil];
    return;
  }
  __weak ArcTracingController* weakSelf = self;
  auto buffer = base::MakeRefCounted<TraceBuffer>();
  _session->ReadTrace(
      [weakSelf, generation,
       buffer](perfetto::TracingSession::ReadTraceCallbackArgs args) {
        if (args.size) {
          buffer->data.append(args.data, args.size);
        }
        if (args.has_more) {
          return;
        }
        ArcPostToMain(^{
          [weakSelf arc_traceRead:std::move(buffer->data)
                       generation:generation];
        });
      });
}

- (void)arc_traceRead:(std::string)data generation:(int)generation {
  if (generation != _generation || !_tracing) {
    return;
  }
  if (_aborting) {
    [self arc_finish:nil];
    return;
  }
  __weak ArcTracingController* weakSelf = self;
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE,
      {base::MayBlock(), base::TaskPriority::USER_VISIBLE,
       base::TaskShutdownBehavior::SKIP_ON_SHUTDOWN},
      base::BindOnce(&WriteTrace, _path, std::move(data)),
      base::BindOnce(^(bool written) {
        [weakSelf arc_traceWritten:written generation:generation];
      }));
}

- (void)arc_traceWritten:(BOOL)written generation:(int)generation {
  if (generation != _generation || !_tracing) {
    return;
  }
  if (!written) {
    LOG(ERROR) << "ArcCore: could not write the trace to " << _path.value();
  }
  [self arc_finish:written && !_aborting
                       ? base::SysUTF8ToNSString(_path.value())
                       : nil];
}

// A nil path reports an abort.
- (void)arc_finish:(NSString*)path {
  _tracing = NO;
  _stopping = NO;
  _aborting = NO;
  _session.reset();
  ++_generation;
  id<ArcTracingControllerDelegate> delegate = [self arc_delegate];
  if (arc::IsShuttingDown()) {
    return;
  }
  if (path) {
    if ([delegate respondsToSelector:@selector(tracingController:
                                              didCompleteTracing:)]) {
      [delegate tracingController:self didCompleteTracing:path];
    }
  } else if ([delegate respondsToSelector:@selector
                       (tracingControllerDidAbortTracing:)]) {
    [delegate tracingControllerDidAbortTracing:self];
  }
}

- (BOOL)isEqual:(id)other {
  return self == other;
}

- (NSUInteger)hash {
  return reinterpret_cast<NSUInteger>(self);
}

#include "arc/gen/stubs/ArcTracingController.inc"

@end
