#ifndef ARC_CORE_ARC_WC_MISC_H_
#define ARC_CORE_ARC_WC_MISC_H_

#import "arc/api/ArcCore.h"

namespace content {
class WebContents;
}  // namespace content

namespace arc {

// Installs the translate UI, external protocol prompt and blocked popup
// handling of engine web contents. Idempotent; must run once the browser
// process has started, before the first web contents navigates.
void InstallWebContentsFeatureHooks();

// Starts the per-contents observers of this file group (confirm infobars,
// blocked popups, stylesheets) and installs the hooks above if needed.
// Idempotent; call for every engine web contents after its tab helpers are
// attached.
void AttachWebContentsFeatures(content::WebContents* contents);

// Lets Chrome's tab-modal dialogs (print preview) open over the tab's view
// (arc_wc_modal_host.mm).
void AttachModalDialogHost(content::WebContents* contents);
bool CanHostModalDialog(content::WebContents* contents);

using UIDelegateCall = void (^)(ArcWebContents* wrapper,
                                id<ArcWebContentsUIDelegate> delegate);

// Runs `call` asynchronously on the main thread with the wrapper of
// `contents` and its UI delegate, unless the wrapper is gone or closed, it has
// no UI delegate, or termination has started by then.
void PostToUIDelegate(content::WebContents* contents, UIDelegateCall call);
void PostToUIDelegate(ArcWebContents* wrapper, UIDelegateCall call);

}  // namespace arc

#endif  // ARC_CORE_ARC_WC_MISC_H_
