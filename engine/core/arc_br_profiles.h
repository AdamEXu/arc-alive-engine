#ifndef ARC_CORE_ARC_BR_PROFILES_H_
#define ARC_CORE_ARC_BR_PROFILES_H_

#import "arc/api/ArcCore.h"

class ProfileAttributesEntry;

@interface ArcBrowserApplicationDebugProperty ()
- (instancetype)initArcWithName:(NSString*)name value:(NSString*)value;
@end

namespace arc {

ArcBrowserContextAttributes* AttributesForEntry(ProfileAttributesEntry* entry);

// Sends didChangeBrowserContextAttributes: for Local State profile changes
// from now on. Idempotent.
void ObserveProfileAttributes();

BOOL CreateBrowserContext(NSString* userVisibleName,
                          BOOL hidden,
                          NSUInteger type,
                          void (^completion)(ArcBrowserContext*),
                          NSError** error);
BOOL DeleteBrowserContext(NSString* directoryBasename, NSError** error);
NSString* DevToolsWebSocketDebugURL();
NSArray<ArcBrowserApplicationDebugProperty*>* DebugProperties();

}  // namespace arc

#endif  // ARC_CORE_ARC_BR_PROFILES_H_
