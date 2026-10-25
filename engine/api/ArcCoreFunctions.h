// C-level symbols of ArcCore.framework (spec/arccore-interface.md, "C-level
// symbols").

#ifndef ARC_API_ARCCOREFUNCTIONS_H_
#define ARC_API_ARCCOREFUNCTIONS_H_

#import <Foundation/Foundation.h>

#include <stdint.h>

#ifndef ARC_EXPORT
#define ARC_EXPORT __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

ARC_EXPORT extern NSErrorDomain const ArcErrorDomain;

ARC_EXPORT void CallWithEHFrame(void (^block)(void));

ARC_EXPORT const unsigned char* arcCategoryEnabledFlag(const char* category);

// Parameter meaning is spec open question 14; the widths follow the arm64
// register usage described in the spec.
ARC_EXPORT void emitTraceEvent(char phase,
                               NSString* name,
                               int64_t value,
                               const void* pointer,
                               NSString* arg1,
                               NSString* arg2,
                               NSString* arg3);

// Exported only; no caller is known (spec, "C-level symbols").
ARC_EXPORT void SetLogMessageHandler(void* handler);

#ifdef __cplusplus
}
#endif

#endif  // ARC_API_ARCCOREFUNCTIONS_H_
