// Media session and Picture-in-Picture (spec: Media session,
// picture-in-picture, capture indicators). Implemented in arc_wc_media.mm and
// arc_wc_media_pip.mm.

#ifndef ARC_CORE_ARC_WC_MEDIA_H_
#define ARC_CORE_ARC_WC_MEDIA_H_

#import "arc/api/ArcCore.h"

#include <memory>
#include <vector>

namespace content {
enum class PictureInPictureResult;
class VideoPictureInPictureWindowController;
class WebContents;
}  // namespace content

namespace media_session {
struct MediaImage;
struct MediaPosition;
}  // namespace media_session

namespace arc {

class EngineVideoOverlayWindow;

// WebContentsDelegate::EnterPictureInPicture / ExitPictureInPicture of the
// engine's web contents delegate forward here.
content::PictureInPictureResult MediaEnterPictureInPicture(
    content::WebContents* web_contents);
void MediaExitPictureInPicture(content::WebContents* web_contents);

// WebContentsDelegate::AddNewContents with NEW_PICTURE_IN_PICTURE: reports
// the Document Picture-in-Picture window as an engine-created browser of type
// 3 with browserCreateParams.pipSize (runtime-observations.md 11.3). Returns
// the child contents, or nullptr when it was refused.
content::WebContents* MediaAddDocumentPictureInPicture(
    ArcWebContents* opener,
    std::unique_ptr<content::WebContents> child);

// Makes Chrome create EngineVideoOverlayWindow instead of its views window
// (chromium-patches/0060). Idempotent.
void InstallVideoOverlayWindowFactory();

void CloseDocumentPictureInPictureForOpener(ArcWebContents* opener);

}  // namespace arc

@interface ArcWebContents (EngineMediaEmit)
// Defined in arc_web_contents.mm: runs `callback` now or after the callbacks
// deferred by a navigation call on the stack.
- (void)arc_emit:(dispatch_block_t)callback;
@end

@interface ArcMediaPosition ()
- (instancetype)initArcWithPosition:
    (const media_session::MediaPosition&)position;
@end

@interface ArcMediaImage ()
- (instancetype)initArcWithImage:(const media_session::MediaImage&)image;
@end

@interface ArcWebContentsMediaSessionPiPController ()
- (instancetype)initArcWithWindow:(arc::EngineVideoOverlayWindow*)window;
- (void)arc_windowDestroyed;
- (void)arc_closeNow;
@end

@interface ArcWebContentsMediaSession ()
@property(nonatomic, readonly) BOOL arc_ignoreDisablePiPAttribute;
@property(nonatomic, readonly) BOOL arc_skipUserActivationForPiP;
- (void)arc_setIgnoreDisablePiPAttribute:(BOOL)ignore;
- (void)arc_setSkipUserActivationForPiP:(BOOL)skip;
- (void)arc_pipControllerCreated:
    (ArcWebContentsMediaSessionPiPController*)controller;
- (void)arc_pipControllerGone:
    (ArcWebContentsMediaSessionPiPController*)controller;
// webContentsClosePiP: and webContentsHidePiP: while the owner is being
// closed, before webContentsPiPControllerDestroyed:. The emit forms are
// ordered with the owner's other callbacks.
- (void)arc_sendClosePiPNow;
- (void)arc_sendHidePiPNow;
- (void)arc_closePiPForBrowserClose;
- (void)arc_sendPiPControllerDestroyedNow;
- (void)arc_emitClosePiP;
- (void)arc_emitHidePiP;
// Sends `callback` to the delegate, ordered with the owner's other callbacks.
- (void)arc_emitToDelegate:
    (void (^)(ArcWebContents* owner,
              id<ArcWebContentsMediaSessionDelegate> delegate))callback;
@end

#endif  // ARC_CORE_ARC_WC_MEDIA_H_
