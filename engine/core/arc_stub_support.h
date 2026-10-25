#ifndef ARC_CORE_ARC_STUB_SUPPORT_H_
#define ARC_CORE_ARC_STUB_SUPPORT_H_

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

// Logs the first call of each unimplemented selector per class.
void ArcStubLog(id receiver, SEL selector);

// Error returned through `error:` out-parameters of unimplemented methods.
NSError* ArcStubError(id receiver, SEL selector);

// Calls `invoke` asynchronously on the main thread if `block` is non-nil.
void ArcPostCompletion(id block, dispatch_block_t invoke);

// Runs `block` asynchronously on the main thread.
void ArcPostToMain(dispatch_block_t block);

#ifdef __cplusplus
}
#endif

#endif  // ARC_CORE_ARC_STUB_SUPPORT_H_
