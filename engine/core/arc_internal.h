// Engine-side extensions of the public classes. Not part of the ArcCore API.

#ifndef ARC_CORE_ARC_INTERNAL_H_
#define ARC_CORE_ARC_INTERNAL_H_

#import "arc/api/ArcCore.h"

#include <memory>

class Profile;
class SessionID;

namespace content {
class NavigationHandle;
struct OpenURLParams;
class WebContents;
}  // namespace content

@interface ArcBrowserApplication ()
+ (ArcBrowserApplication*)arc_current;
@property(nonatomic, readonly) id<ArcBrowserApplicationDelegate> arc_delegate;
@property(nonatomic, readonly) id<ArcNotificationCenter> arc_notificationCenter;
// Browsers created through the API or by the engine that are not closed.
@property(nonatomic, readonly) NSArray<ArcBrowser*>* arc_openBrowsers;
- (void)arc_addEngineCreatedBrowser:(ArcBrowser*)browser;
- (void)arc_browserProcessDidStart;
- (void)arc_gpuInfoDidUpdate;
- (void)arc_networkProcessDidConnect;
- (void)arc_didCloseBrowser:(ArcBrowser*)browser;
- (void)arc_didCloseBrowser:(ArcBrowser*)browser
       notifyingApplication:(BOOL)notifyApplication;
@end

@interface ArcBrowserContext ()
// Returns the unique wrapper for `profile`.
+ (ArcBrowserContext*)arc_contextForProfile:(Profile*)profile;
@property(nonatomic, readonly) Profile* arc_profile;
@property(nonatomic, readonly) id<ArcBrowserContextDelegate> arc_delegate;
- (ArcWebContents*)arc_createWebContents:(ArcWebContentsConfiguration*)config
                                 browser:(ArcBrowser*)browser;
- (ArcWebContents*)arc_createNonTabWebContentsForBrowser:(ArcBrowser*)browser;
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
- (void)arc_closeNow;
- (void)arc_closeNowNotifyingApplication:(BOOL)notifyApplication;
@property(nonatomic, readonly) id<ArcBrowserDelegate> arc_delegate;
@property(nonatomic, readonly) NSWindow* arc_window;
@property(nonatomic, readonly) NSArray<ArcWebContents*>* arc_webContentsList;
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
// The unique wrapper for a web contents the engine does not own (for example a
// DevTools front end), created on first use.
+ (ArcWebContents*)arc_wrapperForUnownedWebContents:
    (content::WebContents*)webContents;
@property(nonatomic, readonly) ArcBrowser* arc_browser;
@property(nonatomic, readonly) id<ArcWebContentsUIDelegate> arc_uiDelegate;
@property(nonatomic, readonly) id<ArcWebContentsNavigationDelegate>
    arc_navigationDelegate;
@property(nonatomic, readonly) content::WebContents* arc_webContents;
@property(nonatomic, readonly) ArcBrowserContext* arc_context;
@property(nonatomic, readonly) BOOL arc_isClosed;
@property(nonatomic, readonly) BOOL arc_isUntracked;
- (void)arc_closeNotifyingDelegate;
- (void)arc_setSessionId:(ArcSessionID*)sessionId;
- (instancetype)initArcNonTabWithWebContents:
                    (std::unique_ptr<content::WebContents>)webContents
                                     context:(ArcBrowserContext*)context
                                     browser:(ArcBrowser*)browser;
// Takes url and title from the entry about to load, before it commits.
- (void)arc_seedFromPendingEntry;
// Logs a request the app sent to a contents that is already closed.
- (void)arc_logIgnoredRequest:(SEL)request;
@end

@interface ArcWebContentsDevTools ()
// Implemented in arc_devtools.mm.
- (instancetype)initArcWithOwner:(ArcWebContents*)owner;
@end

@interface ArcWebContentsBoostIDE ()
// Implemented in arc_boost_ide.mm.
- (instancetype)initArcWithOwner:(ArcWebContents*)owner;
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

namespace arc {

// Opens `params` from `source` as page-opened contents with an Arc
// disposition that has no Chromium equivalent (10, Little Arc).
void OpenURLWithArcDisposition(content::WebContents* source,
                               const content::OpenURLParams& params,
                               NSInteger arc_disposition);

}  // namespace arc

#endif  // ARC_CORE_ARC_INTERNAL_H_
