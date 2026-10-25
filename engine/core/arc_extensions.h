#ifndef ARC_CORE_ARC_EXTENSIONS_H_
#define ARC_CORE_ARC_EXTENSIONS_H_

#import "arc/api/ArcCore.h"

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

void BrowserTriggerExtensionOmniboxInput(ArcBrowser* browser,
                                         id extensionId,
                                         id inputText,
                                         NSInteger disposition);

}  // namespace arc

#endif  // ARC_CORE_ARC_EXTENSIONS_H_
