#ifndef ARC_CORE_ARC_AUTOFILL_H_
#define ARC_CORE_ARC_AUTOFILL_H_

#import "arc/api/ArcCore.h"

// For webContents:didAutoFillWebLoginDialog: (HTTP authentication).
@interface ArcLoginCredentials ()
- (instancetype)initArcWithURL:(NSURL*)url
                      username:(NSString*)username
                      password:(NSString*)password;
@end

#endif  // ARC_CORE_ARC_AUTOFILL_H_
