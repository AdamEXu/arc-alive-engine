// Engine-side extensions of the public classes. Not part of the ArcCore API.

#ifndef ARC_CORE_ARC_INTERNAL_H_
#define ARC_CORE_ARC_INTERNAL_H_

#import "arc/api/ArcCore.h"

#include <memory>

class Profile;
class SessionID;

namespace content {
class NavigationHandle;
class WebContents;
}  // namespace content

@interface ArcBrowserApplication ()
+ (ArcBrowserApplication*)arc_current;
- (void)arc_browserProcessDidStart;
- (void)arc_gpuInfoDidUpdate;
- (void)arc_networkProcessDidConnect;
- (void)arc_didCloseBrowser:(ArcBrowser*)browser;
@end

@interface ArcBrowserContext ()
// Returns the unique wrapper for `profile`.
+ (ArcBrowserContext*)arc_contextForProfile:(Profile*)profile;
@property(nonatomic, readonly) Profile* arc_profile;
- (ArcWebContents*)arc_createWebContents:(ArcWebContentsConfiguration*)config
                                 browser:(ArcBrowser*)browser;
@end

@interface ArcBrowserContextID ()
- (instancetype)initArcWithDirectoryBasename:(NSString*)directoryBasename
                                  isIncognito:(BOOL)isIncognito;
@end

@interface ArcBrowserContextAttributes ()
- (instancetype)initArcWithDirectoryBasename:(NSString*)directoryBasename
                              userVisibleName:(NSString*)userVisibleName
                                    userColor:(ArcColor*)userColor;
@end

@interface ArcBrowser ()
- (instancetype)initArcWithContext:(ArcBrowserContext*)context
                               type:(NSInteger)type
                   windowIdentifier:(NSString*)windowIdentifier;
- (void)arc_webContentsDidClose:(ArcWebContents*)webContents;
@end

@interface ArcWebContents ()
// Every wrapper whose web contents has not been closed.
+ (NSArray<ArcWebContents*>*)arc_allWebContents;
// Returns the wrapper for `webContents` if one exists.
+ (ArcWebContents*)arc_wrapperForWebContents:(content::WebContents*)webContents;
- (instancetype)initArcWithWebContents:
                    (std::unique_ptr<content::WebContents>)webContents
                                context:(ArcBrowserContext*)context
                                browser:(ArcBrowser*)browser;
@property(nonatomic, readonly) content::WebContents* arc_webContents;
@property(nonatomic, readonly) ArcBrowserContext* arc_context;
@property(nonatomic, readonly) BOOL arc_isClosed;
- (void)arc_closeNotifyingDelegate;
@end

@interface ArcWebContentsNavigationController ()
- (instancetype)initArcWithOwner:(ArcWebContents*)owner;
- (NSArray*)arc_observers;
@end

@interface ArcNavigation ()
- (instancetype)initArcWithNavigationHandle:(content::NavigationHandle*)handle;
- (instancetype)initArcWithNavigationId:(int64_t)navigationId
                                     url:(NSString*)url;
@end

@interface ArcSessionID ()
- (instancetype)initArcWithSessionID:(const SessionID&)sessionID;
@end

#endif  // ARC_CORE_ARC_INTERNAL_H_
