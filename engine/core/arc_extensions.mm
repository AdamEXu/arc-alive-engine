#import "arc/core/arc_extensions.h"

#import "arc/core/arc_stub_support.h"

namespace arc {

void BrowserExecuteExtensionAction(ArcBrowser* browser, id extensionId) {
  ArcStubLog(browser, @selector(executeExtensionAction:));
}

void BrowserPinExtension(ArcBrowser* browser, id extensionId, BOOL pinned) {
  ArcStubLog(browser, pinned ? @selector(pinExtension:) : @selector(unpinExtension:));
}

void BrowserMoveExtension(ArcBrowser* browser,
                          id extensionId,
                          NSUInteger targetIndex) {
  ArcStubLog(browser, @selector(moveExtension:targetIndex:));
}

void BrowserShowExtensionContextMenu(ArcBrowser* browser, id extensionId) {
  ArcStubLog(browser, @selector(showExtensionContextMenu:));
}

void BrowserTriggerExtensionOmniboxInput(ArcBrowser* browser,
                                         id extensionId,
                                         id inputText,
                                         NSInteger disposition) {
  ArcStubLog(browser, @selector(triggerExtensionOmniboxInput:inputText:disposition:));
}

}  // namespace arc
