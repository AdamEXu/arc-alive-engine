#ifndef ARC_CORE_ARC_WEB_CONTENTS_INTERNAL_H_
#define ARC_CORE_ARC_WEB_CONTENTS_INTERNAL_H_

#import "arc/api/ArcCore.h"

#include <memory>

#include "base/functional/callback.h"

namespace content {
class WebContents;
struct ContextMenuParams;
}  // namespace content

@interface ArcFindResult ()
- (instancetype)initArcWithNumMatches:(NSInteger)numMatches
                   activeMatchOrdinal:(NSInteger)activeMatchOrdinal;
@end

@interface ArcNavigationAction ()
- (instancetype)initArcWithURL:(NSURL*)url
                      referrer:(NSURL*)referrer
                navigationType:(NSUInteger)navigationType
                   disposition:(NSInteger)disposition;
@end

@interface ArcBackForwardListItem ()
- (instancetype)initArcWithTitle:(NSString*)title
                             url:(NSURL*)url
                        uniqueID:(int)uniqueID;
@property(nonatomic, readonly) int arc_uniqueID;
@end

@interface ArcBackForwardList ()
// Builds the list from `contents`' navigation controller.
- (instancetype)initArcWithWebContents:(content::WebContents*)contents;
@end

@interface ArcSecureContext ()
- (instancetype)initArcWithState:(NSUInteger)state;
@end

@interface ArcPermissionRequest ()
- (instancetype)initArcWithType:(NSInteger)type
                      originUrl:(NSString*)originUrl
                 additionalData:(NSDictionary*)additionalData;
@end

@interface ArcDisplayNameOrOrigin ()
- (instancetype)initArcWithNameOrOrigin:(NSString*)nameOrOrigin
                               isOrigin:(BOOL)isOrigin;
@end

@interface ArcContextMenuElementInfo ()
- (instancetype)initArcWithParams:(const content::ContextMenuParams&)params;
@end

@interface ArcMenuItemModel ()
- (instancetype)initArcWithType:(NSInteger)type
                          label:(NSString*)label
                      isEnabled:(BOOL)isEnabled
                      commandID:(int)commandID;
@property(nonatomic, readonly) int arc_commandID;
@end

@interface ArcMenuModel ()
- (instancetype)initArcWithItems:(NSArray<ArcMenuItemModel*>*)items;
// Runs once, on menuWillClose of a menu the app showed itself.
@property(nonatomic, copy) void (^arc_onClose)(void);
@end

@interface ArcErrorStatus ()
- (instancetype)initArcWithTerminationStatus:(NSInteger)status
                                    exitCode:(int)exitCode;
@end

@interface ArcWebContentsMediaSession ()
@property(nonatomic, readonly) id<ArcWebContentsMediaSessionDelegate>
    arc_delegate;
@end

@interface ArcWebContentsThumbnailsGenerator ()
- (void)arc_deliverThumbnailIfObserved;
@end

// arc_wc_page_info.mm.
@interface ArcWebContentsPDFController ()
- (instancetype)initArcWithOwner:(ArcWebContents*)owner;
@end

@interface ArcFreezingVoteToken ()
- (instancetype)initArcWithOwner:(ArcWebContents*)owner type:(NSInteger)type;
@property(nonatomic, readonly) NSInteger arc_type;
@end

// arc_wc_core_hung_renderer.mm.
@interface ArcHungRendererDialog ()
- (instancetype)initArcWithProcessId:(int)processId
                           restarter:(base::RepeatingClosure)restarter;
// YES until the dialog is answered (wait, crashProcess) or invalidated.
@property(nonatomic, readonly) BOOL arc_isPending;
- (void)arc_invalidate;
@end

@interface ArcWebContents ()
- (void)arc_freezingVoteCleared:(ArcFreezingVoteToken*)token;
- (void)arc_applyConfiguration:(ArcWebContentsConfiguration*)configuration;
- (void)arc_javascriptPopupShown;
- (void)setZoomFactor:(float)zoomFactor;
@end

namespace arc {

// Installs the engine's permission prompt on `contents` (arc_web_contents_
// dialogs.mm).
void InstallPermissionPrompt(content::WebContents* contents);

}  // namespace arc

#endif  // ARC_CORE_ARC_WEB_CONTENTS_INTERNAL_H_
