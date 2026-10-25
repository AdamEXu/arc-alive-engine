# Fork m5 extmedia: Q110, Q94, Q95, Q96, Q97, Q98

Materials: spec/ (v5, runtime-observations.md 12.5), upstream Chromium 156.0.8078.48, this repo. Compile-checked only (scripts/compile_one.sh for arc_extensions.mm, arc_wc_media.mm, arc_notifications.mm; clang -fsyntax-only for scenario_extensions.m, scenario_media.m, scenario_notifications.m). Nothing built or run.

## Changes

- Q110 (`engine/core/arc_extensions.{h,mm}`). Report 003 tested the milestone 3 build, before patch 0077; the milestone 4 hook already announced with `isActive`. Now:
  - `chrome.tabs.create` with an explicit `windowId` targets the open `ArcBrowser` of that profile whose `sessionId.identifier` equals it; unknown id: error `No window with id: N.` (Chrome's wording).
  - Without `windowId`: opener's browser, else the key, main, visible browser of the profile of any type (Little Arc type 1 included, stock put the tab there), normal browsers winning ties.
  - Before `browser:didCreateNewWebContents:isActive:` the engine asks `browser:extensionGroupIdForTabWithSessionId:` for the new tab (stock order). The commit-time ask in arc_web_contents.mm stays.
  - New `arc::SetExtensionWindowForTab(content::WebContents*, ArcBrowser*)`: sets the tab's `SessionTabHelper` window id to the browser's session id, so `tabs.Tab.windowId` is the browser's session id. The hook calls it for tabs it creates (so the returned tab object already carries it). Index and pinned: unchanged (engine side, Chrome reports false/-1 since engine tabs have no tab strip).
- Q94 (`engine/core/arc_wc_media.mm`): trait 13 from performance manager: the media observer is a `PageNodeObserver`, `OnPageUsesWebRTCChanged` for its page recomputes traits, and `UpdateTabTraits` adds 13 when the primary page node `UsesWebRTC()` (Blink's `kWebRTC` scheduler feature: peer connection with remote candidates or `addIceCandidate`, or an open data channel; cleared on `close()` and document teardown). A bare `new RTCPeerConnection()` does not count, as in Chromium.
- Q96: `ignoreDisablePiPAttribute:YES` now refuses up front like NO (no flash window). Q95: stored without effect. TODOs closed, comment updated.
- Q97: TODO removed (formats kept). Q98: `icon` and `iconURL` were already the page icon only; no change.

## Edits for the parent

1. Window id for every engine tab (Q110, "use the browser's session id consistently"). In `engine/core/arc_browser.mm`, after the browser takes a contents, in both `-createWebContents:` (after `contents` is created and before returning) and `-takeOwnershipOfWebContents:`:

   ```objc
   arc::SetExtensionWindowForTab(contents.arc_webContents, self);   // createWebContents:
   arc::SetExtensionWindowForTab(webContents.arc_webContents, self); // takeOwnershipOfWebContents:
   ```

   (`arc/core/arc_extensions.h` is already imported there.) If tabs can move between browsers through `-[ArcWebContents arc_setBrowser:]`, call it there too: `arc::SetExtensionWindowForTab(self.arc_webContents, browser);`.
2. No BUILD.gn change (`//components/performance_manager` is already a dep). No Chromium change.

## Host groups

- `extensions` (scenario_extensions.m): background.js now chains a second `chrome.tabs.create({url: '...?tabs-window=' + t.windowId, windowId: t.windowId, active: false})`. New checks: group id asked before the announcement; `tabs.Tab.windowId` equals the announcing browser's `sessionId.identifier`; the explicit-window tab is announced on that browser with `isActive` NO. The existing first-tab check now uses the first announcement's flag.
- `media` (scenario_media.m): new step, loopback `RTCPeerConnection` pair with a data channel and an `addIceCandidate`: expects trait 13, then after `close()` of both expects 13 cleared. The `disablePictureInPicture` step now expects no window with `ignoreDisablePiPAttribute:YES` (pipShow stays 1), then a second session after clearing the attribute (pipShow 2, pipHide 2; previously 3/3).
- `notifications`: unchanged.

## Risks

- Trait 13 depends on `PerformanceManager::IsAvailable()` in the embedded browser process and on engine tabs having page nodes (Chrome's tab helpers, patch 0006). If the media check fails with 13 never set, check that first.
- `chrome.windows.*` still knows no engine browsers (Chrome's `WindowControllerList` only has Chrome browsers), so `windows.getAll` / `getCurrent` return nothing and tabs events (`tabs.onCreated` etc.) do not fire for engine tabs. Implementing an `extensions::WindowController` per `ArcBrowser` would be the fix; not done (larger change, app never reads window ids).

## Proposed spec questions (text only)

- Q115 (suggested). `chrome.windows.getAll` / `getCurrent` and `tabs.onCreated` / `onActivated` / `onRemoved` for engine browsers: does stock report Arc windows (main and Little Arc) to extensions, with which `type` and `focused` values, and do tab events fire for app-created tabs? arc-alive reports no windows and fires no tab events for engine tabs.
