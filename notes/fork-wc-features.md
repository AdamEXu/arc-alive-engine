# fork-wc-features report (milestone 3)

Commit: 751d7d5 "Add translate, capture, external protocol and web contents extras" (compile-checked only; nothing built or run).

## What was implemented

### 1. Translate (`engine/core/arc_wc_translate.{h,mm}`)
- `arc::InstallTranslateUI()` installs a `TranslateBubbleFactory` (Chromium's own hook: `TranslateBubbleFactory::SetFactory`). With no Chrome `Browser`, `ChromeTranslateClient::ShowBubble` calls the factory for every step, so no Chromium patch is needed. Steps map to the UI delegate (posted to the main queue, after the triggering call returns):
  - BEFORE_TRANSLATE: `webContents:showTranslateBubble:withTargetLanguage:` (source name, target name)
  - TRANSLATING: `webContentsShowTranslateInProgress:`
  - AFTER_TRANSLATE: `webContents:showTranslateComplete:` and `webContents:onTranslateCompleteToLanguage:` (target name)
  - error (any `TranslateErrors` other than NONE, including the script download NETWORK error): `webContents:showTranslateError:` and `webContents:onTranslateError:` with the raw `translate::TranslateErrors` value (1 network ... 10 script load error)
  - AFTER_UNDO: nothing.
- Language strings are display names in the application locale (same as wc-core's `didDetermineSourceLanguage:` and `supportedTranslateLanguages`); "und" passes through.
- `translateToTargetLanguage:` accepts a language code (case-insensitive), a display name in the app locale, in English or in the language itself, or an `NSLocale`; anything unresolved or empty translates to `TranslateManager::GetTargetLanguage`. Source is the detected language ("und" if none). Calls `TranslateManager::TranslatePage(..., triggered_from_menu=true, kManualUiInitialTranslation)`.
- `revertTranslation` calls `TranslateManager::RevertTranslation()`.

### 2. Capture (`engine/core/arc_wc_capture.mm`)
- `captureFullPage:` attaches an in-process DevTools client (`DevToolsAgentHost::GetOrCreateFor`), sends `Page.getLayoutMetrics`, then `Page.captureScreenshot` with `captureBeyondViewport`, `fromSurface` and a clip of the CSS content size. The PNG becomes an `NSImage` whose `size` is the document size in points (CSS size times page zoom, from `contentSize`/`cssContentSize`). Heights are capped at 16384 points. 20 s timeout; nil on any failure; completion always async on the main thread.
- `captureRegion:completion:` uses `RenderWidgetHostView::CopyFromSurface` with the region (points, top-left origin of the viewport, clipped to it); image `size` = region size in points, bitmap at device scale.

### 3. External protocol (`engine/core/arc_wc_external_protocol.{h,mm}`, chromium-patches/0020)
- Chromium's `ExternalProtocolHandler` flow is unchanged (block state, mailto allowed, denied schemes, anti-flood, remembered per-origin allows, "Chrome is the default handler" check, no prompt when no app handles the scheme). Only the final `ExternalProtocolHandler::RunExternalProtocolDialog` (views, mac) gets a hook: for engine web contents the engine sends `webContents:showExternalProtocolDialog:` with an `ArcExternalProtocolDialog` instead of the views dialog.
- `ArcExternalProtocolDialog` (hand-written): `programName` (the handler app name from LaunchServices, e.g. "System Settings"), `origin` (initiating origin as `url_formatter::FormatOriginForSecurityDisplay` shows it, e.g. `http://127.0.0.1:19200`; @"" for none/opaque). `accept:(BOOL remember)` launches through `ExternalProtocolHandler::LaunchUrlWithoutSecurityCheck` (platform_util::OpenExternal) and, if `remember` and the origin is potentially trustworthy, stores the per-origin allow via `SetBlockState` (what Chromium's checkbox does). `cancel` / `close` drop the request. Only the first answer counts; the dialog holds a WeakPtr to the contents, so late answers after the tab closed do nothing.
- `consumeExternalProtocolLaunchPermission` consumes the transient user activation of the focused frame (main frame if none) and returns whether there was one.
- The hook is installed by `arc::InstallExternalProtocolPrompt()` (called from `InstallWebContentsFeatureHooks`).

### 4. Misc (`engine/core/arc_wc_misc.{h,mm}`)
- Per-contents state `EngineWebContentsFeatures` (`WebContentsUserData` + observer), created by `arc::AttachWebContentsFeatures(contents)` or lazily by the methods below.
- `insertStylesheet:stylesheet:` / `removeStylesheet:`: first argument identifier, second CSS (swapped if only the first contains `{`). Applied as a constructed `CSSStyleSheet` in `document.adoptedStyleSheets` from the Chrome-internal isolated world (not subject to the page's `style-src`, page scripts cannot reach the map). Kept per contents and re-applied on every new primary main document until removed. Inserting the same identifier again replaces its CSS.
- `clearSiteDataAndReload:`: removes cookies, DOM storage, cache and media licenses of the committed URL's registrable domain (host for IPs) with `BrowsingDataRemover` + filter, then reloads; returns YES once started; NO with an `ArcErrorDomain` error for non-http(s) pages.
- Blocked popups: replaces `ChromeContentBrowserClient`'s popup navigation delegate factory (its public `GetPopupNavigationDelegateFactoryForTesting()` reference). Chrome's own delegate would `Navigate()` and open a Chrome browser window. The engine delegate opens a shown popup through the source contents' `OpenURL` (wc-core's `OpenURLFromTab`, so the app gets `decidePolicyForNavigationAction:` / `didCreateNewWebContent:...` as usual). `webContents:hasBlockedPopupWindowsChanged:` YES when a popup is blocked, NO after `showBlockedPopups` or when a new document commits.
- `showBlockedPopups`: `PopupBlockerTabHelper::ShowAllBlockedPopups()`.
- `print` (and `basicPrint`): `printing::StartBasicPrint`, the system print panel (print preview needs a Chrome browser window for its dialog).
- `save`: `WebContents::OnSavePage()` when `IsSavable()` (Chrome's save-page flow with the system save panel on the contents' window).
- `setSafeAreaInsets:left:bottom:right:` stores the insets only (see Q61).
- `typeText:inFrameWIthAccessibilityTreeId:`: `WebContents::Replace(text)` in the focused frame; NO without a focused frame or when the tree id names another frame.
- Confirm infobars: hand-written `ArcConfirmInfobar` (`messageText`, `accept` -> `ConfirmInfoBarDelegate::Accept()` and removal if it returns true). The per-contents state observes `ContentInfoBarManager` and sends `webContents:willShowConfirmInfobar:` / `webContents:willCloseConfirmInfobar:`. Needs the attach hook below.
- `arc::PostToUIDelegate(...)`: shared helper (async on main, skipped when the wrapper is gone/closed, has no UI delegate, or termination started).
- Not implemented: `sendKeyEvent:treeId:` (left as generated stub, Q62).

## Spec-question resolutions (for spec-questions.md)
- Q27: Answered (v3, 10.16): `supportedTranslateLanguages` is an NSArray<NSString> of display names in the app locale; `targetLanguage` @"" when translation is not offered. The translate UI callbacks of arc_wc_translate.mm use the same display names, and `translateToTargetLanguage:` accepts those names (or codes).

## New questions
- Q56. Translate completion and error callbacks. The UI delegate has `showTranslateComplete:` / `onTranslateCompleteToLanguage:` and `showTranslateError:` / `onTranslateError:`. Does stock send both of each pair, and when (bubble UI vs. event)? What are the error ints (Chromium's `translate::TranslateErrors`: 1 network, 2 initialization, 3 unknown language, 4 unsupported language, 5 identical languages, 6 translation error, 7 timeout, 8 unexpected script error, 9 bad origin, 10 script load error)? What is the first argument of `showTranslateBubble:withTargetLanguage:` (assumed: source language display name), and is it sent automatically when a foreign page loads? Is anything sent after `revertTranslation`? Current behavior: both of each pair, raw TranslateErrors values, source display name, bubble sent whenever Chromium would offer translation, nothing after revert.
- Q57. `insertStylesheet:stylesheet:` argument order and lifetime. Which argument is the identifier and which the CSS (the identifier is presumably what `removeStylesheet:` takes)? Does the stylesheet apply only to the current document, or also to later documents of the same contents until removed? Main frame only or all frames? Current behavior: (identifier, CSS), swapped if only the first looks like CSS; kept until removed, re-applied on each new main-frame document; main frame only.
- Q58. `ArcExternalProtocolDialog.origin` and `programName` format. Is `origin` a serialized origin (`https://example.com`), a display form, or a host? What is it for browser-initiated launches? Is `programName` the handler application name? Current behavior: `FormatOriginForSecurityDisplay` (scheme shown, default port omitted), @"" when there is no or an opaque initiator; programName from LaunchServices.
- Q59. What does `-[ArcWebContents consumeExternalProtocolLaunchPermission]` mean and when does the app call it? Current behavior: consumes the transient user activation of the focused (else main) frame and returns whether there was one.
- Q60. `captureRegion:completion:` coordinates. Is `region` in points of the `nativeView` (top-left origin, viewport-relative), in page (document) coordinates, or in device pixels? What `NSImage.size` does the app expect from the capture methods (points or pixels)? Current behavior: viewport points, top-left origin, clipped to the viewport; image sizes in points with device-scale bitmaps (full page and region).
- Q61. `setSafeAreaInsets:left:bottom:right:`. What does the app use it for (CSS `env(safe-area-inset-*)` for content under a toolbar, or view layout insets)? Chromium supports safe-area insets from the embedder only on Android. Current behavior: stored, no effect.
- Q62. `sendKeyEvent:treeId:` and `ArcKeyEventData.eventType` values (key down, key up, raw key down, char?), and whether `domCode` / `key` are DOM `code` / `key` strings. Current behavior: stub.
- Q63. Does stock `print` show print preview or the system print panel, and does `save` show a save panel or save somewhere directly? Current behavior: system print panel; Chrome's save-page flow with a save panel on the contents' window.
- Q64. Does stock ask the app with `showExternalProtocolDialog:` for a scheme no application handles (Chromium only logs a console error), and for `mailto:` (Chromium launches without asking)? Current behavior: Chromium's rules, no dialog in either case.

## BUILD.gn changes (engine/BUILD.gn, `arc_core`)
sources:
```
    "core/arc_wc_capture.mm",
    "core/arc_wc_external_protocol.h",
    "core/arc_wc_external_protocol.mm",
    "core/arc_wc_misc.h",
    "core/arc_wc_misc.mm",
    "core/arc_wc_translate.h",
    "core/arc_wc_translate.mm",
```
inputs:
```
    "gen/stubs/ArcConfirmInfobar.inc",
    "gen/stubs/ArcExternalProtocolDialog.inc",
```
deps (new ones; the rest are already listed):
```
    "//chrome/browser/external_protocol",
    "//chrome/browser/printing",
    "//components/blocked_content",
    "//components/infobars/content",
    "//components/infobars/core",
    "//components/language_detection/core",
    "//ui/accessibility:ax_base",
```
`python3 tools/gen_api.py` must be rerun (it removes the now hand-written ArcWebContents selectors from `gen/stubs/ArcWebContents.inc` and the two classes from `gen/arc_stub_classes.mm`; these generated files are shared and were not committed by me).

## Hook lines for other files
1. Required (for confirm infobars and to install the hooks before the first navigation), `engine/core/arc_web_contents.mm` (wc-core): in `ArcTabHelpersAdoption::Adopt`, right after `TabHelpers::AttachTabHelpers(contents);`:
   ```
       arc::AttachWebContentsFeatures(contents);
   ```
   with `#import "arc/core/arc_wc_misc.h"` among the imports. Any per-contents creation point after tab helpers works; it must run for every engine web contents (also popups and engine-opened tabs).
2. Optional, `engine/core/arc_engine.mm` `ArcBrowserMainExtraParts::PostBrowserStart()`: `arc::InstallWebContentsFeatureHooks();` (+ the same import). Not needed if hook 1 is in place (Attach installs them), and translate installs itself on first `translateToTargetLanguage:`.

Without hook 1: translate works once `translateToTargetLanguage:` was called once (earlier automatic bubble offers are lost), external protocol prompts use Chromium's views dialog, blocked popups open through Chrome's `Navigate()`, infobars are not reported.

## Chromium patches
- `chromium-patches/0020-chrome-external-protocol-dialog-hook-for-arccore.patch`: `chrome/browser/ui/views/external_protocol_dialog.cc` only (a .cc, one file rebuild). Adds `arc::SetExternalProtocolDialogHook()` and a function-pointer check in `ExternalProtocolHandler::RunExternalProtocolDialog` after the empty-program-name check; the hook returns false to fall back to the views dialog. The declaration is repeated in `arc_wc_external_protocol.mm` (no header change). Already applied in /Volumes/T9/chromium/src.

## run.sh / main.m
- No main.m changes.
- `wc_misc` must run without `--disable-popup-blocking` (run.sh adds it only for `web_contents`; do not run both in the same invocation, or the blocked-popup checks fail).
- `translate` needs network to translate.googleapis.com for the completion path; with no network it passes via the error path.

## Scenarios
All use `host.webContents`, set their own UI delegate (reset to nil at the end), and serve pages from a temporary directory with python3 http.server (ports 19000/19100/19200/19300 + pid % 1000). No `tests/host/pages/wcf_*` files were needed; the pages are written inline with `wcf_` names.
- `scenario_translate.m` (`translate`): French page -> `didDetermineSourceLanguage:` "French"; `supportedTranslateLanguages` contains "English"; `translateToTargetLanguage:@"English"` -> `webContentsShowTranslateInProgress:` then either `showTranslateComplete:`/`onTranslateCompleteToLanguage:` "English", page text changes, `revertTranslation` restores it; or an error 1..10 delivered to both error callbacks (tolerated).
- `scenario_capture.m` (`capture`): 700x2600 page; `captureFullPage:` image size equals `scrollWidth x scrollHeight` (+-1 pt) and the bitmap has at least one row per point; `captureRegion:{10,20,120,60}` gives a 120x60 point image; completions on the main thread.
- `scenario_external_protocol.m` (`external_protocol`): clicking (script) a `x-apple.systempreferences:` link -> one `showExternalProtocolDialog:` on the main thread, `programName` non-empty, `origin` contains 127.0.0.1; `consumeExternalProtocolLaunchPermission` is NO without a gesture; the dialog is cancelled (then closed), the page stays. The scenario never calls `accept:`, so nothing is launched. Uses a scheme System Settings handles because Chromium (and so the engine) only prompts for schemes with a handler (Q64).
- `scenario_wc_misc.m` (`wc_misc`): stylesheet applies under `style-src 'none'`, survives a navigation, is removed; `typeText:` types into a focused input (accepted as skipped if there is no focused frame); `window.open` without gesture -> `hasBlockedPopupWindowsChanged:` YES, `showBlockedPopups` -> `didCreateNewWebContent:` with the popup URL and `hasBlockedPopupWindowsChanged:` NO; `clearSiteDataAndReload:` returns YES, clears localStorage and reloads.

## Not finished / caveats
- `sendKeyEvent:treeId:` stub (Q62); safe-area insets have no effect (Q61).
- print, save and confirm infobars have no scenario (modal panels; no simple way to raise a confirm infobar in the host).
- `webContents:didCaptureImage:` is never sent (not in my items).
- Full-page capture attaches a DevTools client for a moment; if wc-core or DevTools code observes agent-host attachment it will see it.
- `typeText:` cannot move focus into another frame (content has no public API for it).

## Round 2

Final result (`scripts/locked_cycle.sh translate capture wc_misc external_protocol`, 3 cycles): translate PASS 6/6, capture PASS 8/8, wc_misc PASS 16/16, external_protocol PASS 8/8.

Root causes and changes:
- The host window is occluded during test runs (`visibility` goes 2 -> 1 about 1 s after start, also after activating the app), so the renderer produces no frames. Two consequences:
  - Language detection never ran: Chromium detects the page language on the first full lifecycle update after parsing (`DidMeaningfulLayout(kFinishedParsing)`), which hidden/occluded pages never get until shown. That is Chromium behavior for background tabs too, so the engine is unchanged; `scenario_translate.m` forces one frame with `captureFullPage:` when the window is not visible. With that, `didDetermineSourceLanguage:` arrives as "French".
  - `captureRegion:completion:` timed out in `CopyFromSurface`. It now uses the same DevTools path as the full page (`Page.captureScreenshot` with a clip from `cssVisualViewport`, no `captureBeyondViewport`), which works while hidden or occluded.
- `captureFullPage:` image size was 2x: `Page.getLayoutMetrics` `contentSize` is in physical pixels, not DIPs. Points are now `contentSize / deviceScaleFactor` (page zoom = that / `cssContentSize`).
- Capture scenario: the document size was read as 0x0 because `NSJSONSerialization` needs `NSJSONReadingFragmentsAllowed` for the JSON string that `executeJavascript:` returns.
- wc_misc: `hasBlockedPopupWindowsChanged: NO` arrives a few ms after `didCreateNewWebContent:`; the scenario now waits for it.
- Translate never completed or failed: the arc-alive build has no Google API key, so Chromium's `TranslateManager::CanManuallyTranslate()` is false (it also disables the offer: `isTranslateEnabled` NO) and `TranslatePage` hangs after the TRANSLATING step. `translateToTargetLanguage:` now reports an error instead when `CanManuallyTranslate()` is false: `showTranslateError:` / `onTranslateError:` with 1 (NETWORK) when offline, else 2 (INITIALIZATION_ERROR), and no progress callback. The scenario accepts that path and checks progress only on the completion path.

New question:
- Q65. Translation needs a Google API key in the build (`google_api_key` / `google_default_client_id` in build/args.gn, or the `GOOGLE_API_KEY` environment variable); without one Chromium never offers or performs translation. Does stock ship with its own key, and should arc-alive ship one, let users provide one, or treat translation as unavailable? Current behavior: unavailable, with error 2 on `translateToTargetLanguage:`.

Remaining: nothing failing in my groups. Translation itself was not seen end to end (needs an API key, Q65).
