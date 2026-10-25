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
  dispatch_async(dispatch_get_main_queue(), invoke);
}

void ArcPostToMain(dispatch_block_t block) {
  dispatch_async(dispatch_get_main_queue(), block);
}
