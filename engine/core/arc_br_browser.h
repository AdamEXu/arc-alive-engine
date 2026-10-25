#ifndef ARC_CORE_ARC_BR_BROWSER_H_
#define ARC_CORE_ARC_BR_BROWSER_H_

#import "arc/api/ArcCore.h"

namespace content {
class WebContents;
}  // namespace content

@interface ArcBrowserCreateParams ()
- (instancetype)initArcWithInitialBounds:(CGRect)initialBounds
                  initialOriginSpecified:(BOOL)initialOriginSpecified
                                 pipSize:(CGSize)pipSize
                               userTitle:(NSString*)userTitle;
@end

@interface ArcBrowser ()
// For browsers the engine creates itself (type 2).
- (void)arc_setBrowserCreateParams:(ArcBrowserCreateParams*)params;
// Must be called by -[ArcWebContents arc_closeNotifyingDelegate] while the
// web contents still exists, so that the tab can be restored later.
- (void)arc_webContentsWillClose:(ArcWebContents*)webContents;
@end

namespace arc {

// Must be called from WebContentsDelegate::BeforeUnloadFired of every engine
// web contents; resumes a pending -[ArcBrowser
// tryToCloseSkipBeforeUnloadHandlers:NO callback:].
void BrowserBeforeUnloadFired(content::WebContents* contents, bool proceed);

}  // namespace arc

#endif  // ARC_CORE_ARC_BR_BROWSER_H_
