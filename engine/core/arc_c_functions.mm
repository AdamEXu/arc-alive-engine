#include "arc/api/ArcCoreFunctions.h"

#include "base/apple/call_with_eh_frame.h"
#include "base/logging.h"

NSErrorDomain const ArcErrorDomain = @"ArcErrorDomain";

void CallWithEHFrame(void (^block)(void)) {
  base::apple::CallWithEHFrame(block);
}

const unsigned char* arcCategoryEnabledFlag(const char* category) {
  // TODO(arc-alive): tracing area. Perfetto's enabled-flag pointers exist only
  // for compile-time categories, so runtime categories from the app need their
  // own registry. Until then tracing from the app stays disabled.
  static const unsigned char kDisabled = 0;
  LOG(WARNING) << "ArcCore stub called: arcCategoryEnabledFlag("
               << (category ? category : "") << ")";
  return &kDisabled;
}

void emitTraceEvent(char phase,
                    NSString* name,
                    int64_t value,
                    const void* pointer,
                    NSString* arg1,
                    NSString* arg2,
                    NSString* arg3) {}

void SetLogMessageHandler(void* handler) {
  LOG(WARNING) << "ArcCore stub called: SetLogMessageHandler";
}
