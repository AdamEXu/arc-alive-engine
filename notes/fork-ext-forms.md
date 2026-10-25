# ext-forms (milestone 3): autocomplete, extensions, DevTools, browser, notifications, autofill

Materials: `spec/` (v3), `integration-reports/001.md`, upstream Chromium 156.0.8078.48, public documentation. Compile-only: every engine file compile-checked with `scripts/compile_one.sh`, the four patched Chromium files compiled to `/tmp` with their own `siso query commands`, scenario files syntax-checked. Nothing was built into `out/Release` or run.

Commits: `f2d5814`, `45c7a09`, `ff11de8`, `19c2ba6`, `85dc8e1`, `897a9ec`.

## What was implemented

1. **Q40 autocomplete** (`engine/core/arc_autocomplete.mm`): `Start()` suppresses observer notifications while `AutocompleteController::Start` runs, then calls the completion once synchronously with the current result (`done` = `controller->done()`) before `autocomplete:...` returns. Later updates stay posted (so a query started from the completion does not re-enter the controller while it notifies observers) and are dropped by generation once a newer query starts. Q40/Q41 TODOs removed.
2. **Extensions** (`engine/core/arc_extensions.{h,mm}`):
   - Failed unpacked load already sent `browserContext:didFailLoadUnpacked:withManifestError:` (UnpackedInstaller runs the completion callback on every failure); kept, Q42 TODO removed.
   - Popups: auto-resize enabled on the popup's `RenderWidgetHostView` with Chrome's popup bounds (25x25 to 800x600) at creation, `RenderViewReady` and main-frame host changes. New `arc::ExtensionPopupDidAutoResize(contents, size)` clamps the size and sends `browser:didResizeExtensionPopup:size:` (points = DIP) whenever it changes. Order: `didOpenExtensionPopup:webContents:` (sent synchronously in `executeExtensionAction:`), resizes, `didCloseExtensionPopup:`. **Needs the hook line below.**
   - `showExtensionContextMenu:` shows a native NSMenu at the pointer (`popUpMenuPositioningItem:atLocation:[NSEvent mouseLocation]`, with `ScopedAllowApplicationTasksInNativeNestedLoop`), modeled on `ExtensionContextMenuModel` (which needs a `BrowserWindowInterface`, so it is not used): extension name (opens the homepage), "This Can Read and Change Site Data" submenu (on click / on site / on all sites via `PermissionsManager` + `SitePermissionsHelper::UpdateSiteAccess`, or "Can't Read or Change Site's Data"), Options, "Remove..." (NSAlert confirm, then `UninstallExtension`) or "Installed by your administrator", Pin/Unpin, Manage Extension (`chrome://extensions/?id=`). URLs open through the active tab's `OpenURL(NEW_FOREGROUND_TAB)`, i.e. through wc-core's new-tab path. Actions run after the menu loop ends.
   - Q45: developer mode still turned on only before an unpacked load; TODO closed.
   - `triggerExtensionOmniboxInput:...disposition:` now reads Arc's disposition (`ChromiumDispositionFromArc(ClampArcDisposition())`, 0 = do nothing).
   - Audit: no other integer my files hand to the app is constrained by the spec (install results 0/non-zero, DevTools display style, autocomplete strings).
3. **DevTools** (`engine/core/arc_devtools.mm`): `currentPanel:error:` returns YES while DevTools is open and delivers the shown panel id asynchronously (`console`, `network`, `elements`, ...), read from the front end's `UI.panels` registry with `RenderFrameHost::ExecuteJavaScript` (allowed on `devtools://`), falling back to the panel last requested through `open*View`. Queued until the front end has loaded. Display style constant renamed to docked right (3); undocked stays 0 and inspect mode 0 under new Q86. **Browser** (`engine/core/arc_browser.mm`): Q21 and Q23 TODOs closed with comments per 10.8/10.12 (behavior unchanged: 1 = stayed open; 25 closed tabs restorable within the launch; `restoreForeignTab:` nil).
4. **Web notifications** (new `engine/core/arc_notifications.mm`, `chromium-patches/0050`): an `EngineNotificationPlatformBridge` replaces `NotificationPlatformBridgeMac` (and with it the Alerts helper) through a factory hook in `NotificationPlatformBridge::Create()`, installed from `+load` so no boot-path call is needed. `Display` builds an `ArcNotification` (with `ArcNotificationButton`/`ArcNotificationItem`), keeps it until `close:` or the app's `didClose:`, and calls `display:` on `arc_notificationCenter`; `Close` sends `close:` with the id; `GetDisplayed*` report the kept ids. `didClick:input:`, `didClose:`, `didReceiveResponse:` go to `NotificationDisplayServiceImpl::ProcessNotificationOperation`. `didClickSettings` opens `chrome://settings/content/siteDetails?site=<origin>` in a new tab of one of the profile's browsers, because Chrome's settings operation opens a tabbed Chrome Browser. Field mapping: `type` = `NotificationHandler::Type` (0 persistent, 1 page), `contextMessage` = the notification's own context message, else the origin as Chrome's macOS code shows it, `documentURL` = the page URL (non-persistent) or the service worker scope, `permanent` = `never_timeout` (requireInteraction), `icon` rasterized with the profile's theme color provider, `category` empty, `browserContextLocalID` = profile directory basename, `browserContextQualifiedID` = basename plus `|incognito` for off-the-record. The notification permission prompt itself is wc-core's (type 16).
5. **Autofill and password prompts** (new `engine/core/arc_autofill.{h,mm}`, `chromium-patches/0051`): `ChromePasswordManagerClient` and `ChromeAutofillClient` are already attached by `TabHelpers::AttachTabHelpers` (`enable_browser_autofill` defaults to true); only the save UIs need a Browser. Embedder hooks in front of the bubbles (`PromptUserToSaveOrUpdatePassword`, `ConfirmSaveAddressProfile`, `ShowSaveCreditCardLocally`), installed from `+load`. A hook returns false (Chrome's own controller keeps it, as today) when the tab's UI delegate does not implement the callback, and for blocklisted password sites. Otherwise:
   - `webContents:didSubmitCredentials:` with `ArcLoginCredentialsSaveRequest` (`isUpdate`; `save` = `Save()`, `neverAskAgain` = `OnNeverClicked()` / `OnNopeUpdateClicked()` for updates, `cancel` = `OnNoInteraction(false)` / `OnNopeUpdateClicked()`).
   - `didSubmitAddressEntry:` (`save` = kAccepted, `cancel` = kDeclined).
   - `didSubmitCreditCardInfo:` (local save; `save` = kAccepted, `cancel` = kDeclined; `show_prompt == false` answers kIgnored like Chrome's icon-only state).
   - Delivered from a posted task. The form managers and callbacks live in a per-tab `WebContentsUserData` and are resolved as ignored / no interaction when the tab goes away. Request objects are retained by the engine until answered or the tab's wrapper dies. A newer password submission replaces the older pending one, as in Chrome.
   - `ArcLoginCredentials` gets an internal initializer (`arc_autofill.h`) for whoever implements `didAutoFillWebLoginDialog:`.
   - `ArcFormControlInfo` / `ArcSelectOption` belong to content extraction (spec: exported only), so they are not part of this. `<select>` popups are content's native Mac popup and need nothing.

## spec-questions.md resolutions

- Q20: Answered (v3, 10.10): `currentPanel:error:` delivers the shown DevTools panel id (`console`, `network`, ...) asynchronously through its completion; 3 is docked right. The values for undocked, bottom, left and `ArcDevToolsInspectMode` remain open (Q86).
- Q21: Answered (v3, 10.8): the app only checks for 0 (closed); the engine sends 1 when a beforeunload handler keeps the page open.
- Q23: Answered (v3, 10.12): up to 25 closed tabs (Chromium's cap) are restorable within the launch (`ArcSessionID`s are per launch); `restoreBrowser:...` belongs to the session-restore path the app leaves off; `restoreForeignTab:` returning nil is harmless.
- Q40: Answered (v3, 10.18): the completion runs once synchronously inside `autocomplete:...` with the first result, later asynchronously; YES = done; a superseded query gets no further calls; `matchType` is `AutocompleteMatchType::ToString`.
- Q41: Answered (v3, 10.18): Chromium `AutocompleteProvider::Type` bits, 0 for the defaults.
- Q42: Answered (v3, 10.19): the app only tells 0 from non-zero (`webstore_install::Result` numbering kept); a failed unpacked load also sends `browserContext:didFailLoadUnpacked:withManifestError:`.
- Q43: Answered (v3, 10.19): `browser:didOpenExtensionPopup:webContents:`, then `browser:didResizeExtensionPopup:size:` with the auto-sized content size in points (again on each change), then `browser:didCloseExtensionPopup:`.
- Q44: Answered (v3, 10.19): the argument is the extension id; the engine shows a native extension context menu at the pointer itself, with no reply.
- Q45: Answered (v3, 10.19): developer mode is turned on only for the profile, and only before an unpacked load, matching stock profiles.

## New questions (Q86 to Q90)

- **Q86. DevTools dock side and inspect mode values.** 10.10 gives 3 = docked right and says the app models bottom, left and undocked. Which `ArcDevToolsDisplayStyle` values are bottom, left and undocked, and which `ArcDevToolsInspectMode` values does `webContentsDevTools:inspectModeDidChange:` take? Current behavior: 3 when the front end docks (always on open), 0 when it undocks, inspect mode 0 when the element picker ends.
- **Q87. ArcNotification field semantics.**
  - Is `type` Chromium's `NotificationHandler::Type` (0 persistent / service worker, 1 page, 2 extension) or `message_center::NotificationType`?
  - What are the formats of `browserContextLocalID` and `browserContextQualifiedID`?
  - Is `permanent` requireInteraction (`never_timeout`)?
  - What does `category` hold?
  - Is `priority` message_center's -2...2?
  - Is `title` raw, or prefixed with the progress percentage as Chrome's macOS code does?
  - Does `contextMessage` carry the origin attribution when the page gives none?
  - Does the app set `iconURL` itself (it is the only readwrite property)?

  Current behavior: Handler type; profile directory basename and basename plus `|incognito`; `never_timeout`; empty category; message_center priority; raw title; context message or the formatted origin; `iconURL` nil until the app sets it.
- **Q88. ArcNotification responses.**
  - Which `didClick:` value means a click on the notification body (rather than a button), and which class is `input`?
  - Which class does `didReceiveResponse:` take?
  - Does `didClose:`'s BOOL mean "closed by the user"?

  Current behavior: a negative index is a body click, 0... are action buttons, an `NSString` input is the reply. `didReceiveResponse:` accepts a `UNNotificationResponse` (default action = click, dismiss = close, a number in the action identifier = button index, `UNTextInputNotificationResponse.userText` = reply) or an `NSDictionary` with `operation` (Chromium `NotificationOperation`), `buttonIndex` and `reply`. `didClose:` passes its BOOL as `by_user`.
- **Q89. Save prompt requests.** The request classes carry no username, origin or card details. Does the app read anything else from them or from the web contents when it shows its prompt? Does stock send `didSubmitCredentials:` for sites the user chose "never" for, and does `neverAskAgain` on an update request mean "nope" (keep the old password)? Is the credit card request also sent for server (upload) saves? Current behavior: blocklisted sites get no request (Chrome keeps its icon-only state); `neverAskAgain` on an update is "nope"; only local card saves are routed.
- **Q90. Extension context menu contents.** Which items does stock's native menu show, in which order, and does it include the extension's `chrome.contextMenus` items for the `action` context, "Inspect popup" in developer mode, and side panel toggles? Current behavior: name, site access submenu, Options, Remove..., Pin/Unpin, Manage Extension; no `contextMenus` items, inspect or side panel entries.

## BUILD.gn changes (engine/BUILD.gn, `arc_core`)

- `sources`: add `"core/arc_notifications.mm"`, `"core/arc_autofill.h"`, `"core/arc_autofill.mm"`.
- `inputs`: add `"gen/stubs/ArcNotification.inc"`, `"gen/stubs/ArcNotificationButton.inc"`, `"gen/stubs/ArcNotificationItem.inc"`, `"gen/stubs/ArcLoginCredentials.inc"`, `"gen/stubs/ArcLoginCredentialsSaveRequest.inc"`, `"gen/stubs/ArcAddressEntrySaveRequest.inc"`, `"gen/stubs/ArcCreditCardInfoSaveRequest.inc"`.
- `deps` (for gn check; the files compile with the current flags and the symbols are in the same framework): `"//chrome/browser/notifications"`, `"//chrome/browser/themes"`, `"//chrome/common/notifications"`, `"//ui/message_center/public/cpp"`, `"//components/autofill/core/browser"`, `"//components/password_manager/core/browser"`, `"//components/strings"`. `//components/url_formatter` and `//extensions/browser` are already there.
- Regenerate with `python3 tools/gen_api.py`. I committed only my new `.inc` files, not `engine/gen/arc_stub_classes.mm`, which other agents' uncommitted classes also change. Until it is regenerated it still holds stub `@implementation`s of the seven classes above (duplicate class definitions).

## Hook lines for other files

- `engine/core/arc_web_contents.mm` (wc-core), in `WebContentsBridge`'s `content::WebContentsDelegate` overrides (next to `OpenURLFromTab`), plus `#import "arc/core/arc_extensions.h"`:

  ```cpp
  void ResizeDueToAutoResize(content::WebContents* source,
                             const gfx::Size& new_size) override {
    arc::ExtensionPopupDidAutoResize(source, new_size);
  }
  ```

  Without it, popups never get `browser:didResizeExtensionPopup:size:`.
- No main.m changes. The notifications scenario swaps the application's notification center to its own probe and restores `host` afterwards. Scenarios use their own tabs with probe UI delegates.
- run.sh: no changes needed. The passwords scenario must not run with `--enable-automation` (it turns password saving off). An optional `--host-pages-dir=<repo>/tests/host/pages` overrides the exe-relative path.

## Chromium patches

- `chromium-patches/0050-embedder-notification-platform-bridge-factory.patch`: `chrome/browser/notifications/mac/notification_platform_bridge_mac.cc`, `SetEmbedderNotificationPlatformBridgeFactory()` and its use at the top of `NotificationPlatformBridge::Create()`.
- `chromium-patches/0051-embedder-password-address-card-save-prompts.patch`:
  - `chrome/browser/password_manager/chrome_password_manager_client.cc`: `SetEmbedderPasswordSavePromptHook`, global namespace, non-Android; called after the `CanShowBubbleOnURL` check.
  - `chrome/browser/ui/autofill/chrome_autofill_client.cc`: `autofill::SetEmbedderAddressSavePromptHook`.
  - `chrome/browser/ui/autofill/payments/chrome_payments_autofill_client.cc`: `autofill::payments::SetEmbedderCardSavePromptHook`.

All are .cc only; the edits are applied in `/Volumes/T9/chromium/src`.

## Scenarios

- `autocomplete` (extended):
  - Each query records how many completions ran before `autocomplete:...` returned; "exam" expects exactly one.
  - New `CheckSuperseded`: "exa" then immediately "exam" expects one synchronous call each, and none for "exa" after "exam" started; "exam" still finishes with done.
- `extensions` (extended):
  - The written test extension now has `popup.html` (a 320x180 box that grows to 400x250 after 1 s).
  - `CheckPopup`: `executeExtensionAction:` shows the popup's native view in the host window. Order is open, then resize; one resize is 320x180 and a later one 400x250; the popup shows a chrome-extension URL; executing again closes it with exactly one `didCloseExtensionPopup:`.
  - `CheckContextMenu`: `showExtensionContextMenu:` tracks a native menu (cancelled after 0.3 s from `NSMenuDidBeginTrackingNotification`) whose first item is "Probe" and which has "Pin" and "Manage Extension".
  - The failed unpacked load check (nonzero result plus `didFailLoadUnpacked:`) was already there.
- `devtools` (extended): after `openConsoleView`, `currentPanel:error:` returns YES, its completion runs after the method returned, and it delivers `console`; after `openNetworkView` it delivers `network`.
- `notifications` (new):
  - A tab on `https://example.com/?ef-notifications` with a probe UI delegate (answers permission prompts with 0, accept in wc-core's current Q49 mapping) runs `Notification.requestPermission()` with a user gesture (CDP `Runtime.evaluate userGesture`). Expects "granted"; a prompt, if shown, must be type 16 (a profile granted earlier is not asked again).
  - A page `Notification` reaches `display:`: title, body, `https://example.com` origin, type 1, context "example.com", requireInteraction gives `permanent`, `browserContext`, id and local id.
  - `didClick:-1 input:nil` fires `onclick`; the page's `close()` sends `close:` with the id; for a second notification, the app's `didClose:YES` fires its `onclose`.
- `passwords` (new):
  - `tests/host/pages/ef_login.html`'s form is put into `https://example.com/?ef-login`, because the password manager ignores file:// (`CanShowBubbleOnURL`: not a web-safe scheme) and opaque data: origins (`kPasswordBlockOpaqueOrigins`).
  - A unique username and a password are typed with CDP `Input.insertText` (trusted input), then `requestSubmit()`.
  - Expects one `didSubmitCredentials:` with `isUpdate` NO; calls `save` (then a late `cancel` that must be ignored).

## Not finished / caveats

- Nothing was run. The popup resize depends on the wc-core hook above; the password and notification scenarios depend on the form parse after an `innerHTML` swap, a granted permission and example.com being reachable.
- Not routed:
  - The autofill suggestion dropdown (Chrome's views popup, which on macOS may attach to a non-views window; untested).
  - Credit card upload saves, the address edit dialog, password generation and manual-fallback icons.
  - `didAutoFillWebLoginDialog:` / `ArcWebLoginDialog` (HTTP auth).
- Notifications: `GetDisplayed` knows only this launch's notifications. Chrome's extra UA buttons (unsubscribe and similar, off by default) are passed through as ordinary buttons. TRANSIENT notifications still go to Chrome's message center bridge as before.
- The extension context menu has no `chrome.contextMenus` items, no inspect popup and no side panel entry (Q90).

## Round 2

- **extensions** (3 failures, no `didResizeExtensionPopup:size:`): `arc_createWebContents:nil` makes the popup's web contents initially hidden, and the host window is occluded about 1 s into a run (KVO visibility 2 then 1). The popup's renderer therefore never laid out and auto-resize never reported anything. The wc-core `ResizeDueToAutoResize` hook is fine.
  - Fix in `arc_extensions.mm`: `PopupObserver` holds a non-hidden capture (`IncrementCapturerCount(stay_hidden=false)`) while the popup is open. The app sizes and places its popup window from the reported size, so the page has to lay out whatever its window's on-screen state.
  - Auto-resize is also re-enabled after the popup page commits.
  - Result: popup events `open, resize 320x180, resize 400x250`.
- **autocomplete** (1 failure, no example.com history match): an earlier group expires all history, and visits reach the providers asynchronously. The scenario now visits `https://example.com/?ef-autocomplete` in its own tab and queries "exam" (up to 10 times, 1 s apart) until the visit appears.
- Commits: `a560136` (scenario), `77b5ef1` (popup).
- Final (`scripts/locked_cycle.sh extensions autocomplete`, 3 cycles used): extensions PASS 34/34, autocomplete PASS 21/21. The integrator's run already had notifications 14/14, passwords 6/6, devtools 16/16 and browser 39/39.

## Round 3 (integration report 002)

- **Finding 1, toolbar update loop** (`72c9ecb`): `listExtensions` posted a full toolbar announcement to every browser of the profile. The app lists extensions in answer to each `didUpdateExtensionToolbarActions:`, so the two fed each other (30 to 90 per second, also with no extensions). Now:
  - A browser is announced once, on the first listing after it exists; later listings never announce.
  - ToolbarActionsModel notifications are coalesced per main loop turn, and `didUpdateExtensionToolbarActions:` is sent only when the toolbar (ids, pinned position, enabled, name) reads differently from what that browser last got.
  - `didUpdateExtensionToolbarAction:` is coalesced per action per turn.
  - Checked for the same pattern elsewhere: autocomplete, DevTools and notifications send only on Chromium events, never from getters.
- **New scenario `toolbar_idle`** (`tests/host/scenario_toolbar_idle.m`):
  - Its browser delegate lists extensions and reads every ArcExtensionInfo/ArcExtensionToolbarAction property (icons too) and every search engine URL inside each callback.
  - It asserts one announcement, zero updates over 5 s idle, and for a page load at most one list update and about one action update per action.
  - Run it as group `extensions,toolbar_idle` (with the extension: 2 list and 2 action updates at start, then 0 idle and 1 action update per load) and as group `toolbar_idle` alone (no extension: 1 list update, 0 idle).
  - run.sh needs no change, since `--load-extension` follows the `extensions` group name. **run_all.sh**: change `extensions` to `extensions,toolbar_idle` and add a `toolbar_idle` group.
- **Finding 3, typed loads** (`d3d8ab2`, check only): the spec types `transition` as an NSString the app does not use (`[-]`), and the match fields follow Chromium (`url-what-you-typed`, 1203 for a fresh URL, 1413 is Chromium's inlineable what-you-typed score, `transition` "typed"). The report tested `5f4e5b3`, before the synchronous first delivery (round 1, Q40). There Return could act on an empty or stale result, and the loop starved the main thread. New check: the synchronous first result for `example.org/typed` already has `url-what-you-typed`, allowed as default, transition "typed". Not verifiable further without the real app.
- **Finding 5, restore** (`37c2435`): each tab tracked by `createWebContents:` / `takeOwnershipOfWebContents:` keeps a snapshot of its history from its last commit. The snapshot is stored when its web contents is destroyed by any path, so restore no longer depends on `arc_webContentsWillClose:`. Closed tabs are also found by Chromium's SessionTabHelper id. The browser scenario restores after `close`, `closeWithForegroundCommitTiming:`, `discard` and page `window.close()`: browser 54/54.
  - Integrator hook (`arc_web_contents.mm`, wc-core): in `arc_closeNotifyingDelegate`, call `[_browser arc_webContentsWillClose:self]` before `webContentsClosingImminent:withSessionID:`, so a tab is already restorable when the app hears about the close (in case the app asks `canRestore...` from that callback).
- **Finding 6, DevTools drawn a third wide** (`11b2379`): the front end was opened with `can_dock=true`, so it laid itself out around a placeholder for the inspected page. It now opens without `can_dock` (still `displayAs:` 3 to the app). `openInspectView` on an open front end now also shows the Elements panel. The devtools scenario checks the Elements panel width (1100 of 1100) and that the DOM tree is drawn (139 html/head/body labels): devtools 19/19.
- Final: `extensions,toolbar_idle` 39/39, `toolbar_idle` 5/5, autocomplete 22/22, browser 54/54, devtools 19/19 (5 cycles).
