#import "arc/core/arc_stub_support.h"

#import <objc/runtime.h>

#include "arc/api/ArcCoreFunctions.h"
#include "base/logging.h"
#include "base/strings/sys_string_conversions.h"

namespace {

NSString* DescribeCall(id receiver, SEL selector) {
  BOOL is_class = object_isClass(receiver);
  Class cls = is_class ? (Class)receiver : [receiver class];
  return [NSString stringWithFormat:@"%c[%s %@]", is_class ? '+' : '-',
                                    class_getName(cls),
                                    NSStringFromSelector(selector)];
}

}  // namespace

void ArcStubLog(id receiver, SEL selector) {
  static NSMutableSet<NSString*>* logged = [NSMutableSet set];
  NSString* call = DescribeCall(receiver, selector);
  @synchronized(logged) {
    if ([logged containsObject:call]) {
      return;
    }
    [logged addObject:call];
  }
  LOG(WARNING) << "ArcCore stub called: " << base::SysNSStringToUTF8(call);
}

NSError* ArcStubError(id receiver, SEL selector) {
  NSString* message = [NSString
      stringWithFormat:@"%@ is not implemented", DescribeCall(receiver, selector)];
  return [NSError errorWithDomain:ArcErrorDomain
                             code:-1
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}

void ArcPostCompletion(id block, dispatch_block_t invoke) {
  if (!block) {
    return;
  }
  ArcPostToMain(invoke);
}

// A run loop block rather than the main dispatch queue: completions must also
// run in nested AppKit loops started from inside a main-queue block (for
// example NSTerminateLater), which the serial main queue would not service.
void ArcPostToMain(dispatch_block_t block) {
  CFRunLoopRef main_loop = CFRunLoopGetMain();
  CFRunLoopPerformBlock(main_loop, kCFRunLoopCommonModes, block);
  CFRunLoopWakeUp(main_loop);
}
