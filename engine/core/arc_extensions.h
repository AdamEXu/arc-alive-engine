#ifndef ARC_CORE_ARC_EXTENSIONS_H_
#define ARC_CORE_ARC_EXTENSIONS_H_

#import "arc/api/ArcCore.h"

namespace content {
class WebContents;
}  // namespace content

namespace gfx {
class Size;
}  // namespace gfx

class GURL;
class Profile;

namespace input {
struct NativeWebKeyboardEvent;
}  // namespace input

namespace arc {

// Back the ArcBrowser selectors of the same names (arc_browser.mm).
void BrowserExecuteExtensionAction(ArcBrowser* browser, id extensionId);
void BrowserPinExtension(ArcBrowser* browser, id extensionId, BOOL pinned);
void BrowserMoveExtension(ArcBrowser* browser,
                          id extensionId,
                          NSUInteger targetIndex);
void BrowserShowExtensionContextMenu(ArcBrowser* browser, id extensionId);
// Every toolbar action of the browser's profile, pinned ones first.
NSArray<ArcExtensionToolbarAction*>* ToolbarActionsForBrowser(
    ArcBrowser* browser);

// Must be called from WebContentsDelegate::ResizeDueToAutoResize of every
// engine web contents; returns whether `contents` is an extension popup.
bool ExtensionPopupDidAutoResize(content::WebContents* contents,
                                 const gfx::Size& size);

// Must be called from WebContentsDelegate::HandleKeyboardEvent of every engine
// web contents; Esc the page did not handle closes an extension popup, as
// Chrome's popup does. Returns whether the event was used.
bool ExtensionPopupHandleKeyboardEvent(content::WebContents* contents,
                                       const input::NativeWebKeyboardEvent& event);

// Makes the extension APIs report `browser`'s session id as the tab's window
// id (runtime-observations.md 12.5). Call whenever a tab joins a browser.
void SetExtensionWindowForTab(content::WebContents* contents,
                              ArcBrowser* browser);

// Opens `url` as a new tab of the profile's frontmost app window (the
// opener's window first), as chrome.tabs.create does. Null without a window.
content::WebContents* OpenTabInAppWindow(Profile* profile,
                                         const GURL& url,
                                         bool active,
                                         content::WebContents* opener);

void BrowserTriggerExtensionOmniboxInput(ArcBrowser* browser,
                                         id extensionId,
                                         id inputText,
                                         NSInteger disposition);

}  // namespace arc

#endif  // ARC_CORE_ARC_EXTENSIONS_H_
