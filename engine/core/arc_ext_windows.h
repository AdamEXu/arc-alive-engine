#ifndef ARC_CORE_ARC_EXT_WINDOWS_H_
#define ARC_CORE_ARC_EXT_WINDOWS_H_

#import <Foundation/Foundation.h>

@class ArcBrowser;
@class ArcWebContents;

namespace arc {

// Every open ArcBrowser is an extension window (runtime-observations.md 13.4):
// id = the browser's session id, normal for type 0, popup for 1 and 2.
void ExtensionWindowsBrowserOpened(ArcBrowser* browser);
void ExtensionWindowsBrowserClosed(ArcBrowser* browser);

// A contents joined `browser`'s tab list: tabs.onCreated the first time,
// tabs.onDetached / onAttached when it moves between browsers.
void ExtensionWindowsTabAdded(ArcBrowser* browser, ArcWebContents* contents);

// A tab of `browser` changed visibility: tabs.onActivated when the browser's
// visible tab is a different one.
void ExtensionWindowsTabVisibilityChanged(ArcBrowser* browser,
                                          ArcWebContents* contents);

// A contents left `browser`. Sends tabs.onRemoved once the contents is
// closed; a move to another browser is reported by the next TabAdded.
void ExtensionWindowsTabRemoved(ArcBrowser* browser, ArcWebContents* contents);

}  // namespace arc

#endif  // ARC_CORE_ARC_EXT_WINDOWS_H_
