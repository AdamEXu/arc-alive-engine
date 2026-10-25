# Fork report: wc-core (milestone 3)

Commits: `c1842ea` (engine), `00db198` (tests), `5c5486c` (pane host views, clone). Every engine file compile-checked with `scripts/compile_one.sh`; test files syntax-checked. Nothing was built or run.

## What was implemented

1. **Q12 dispositions and policy** (`arc_web_contents.mm`)
   - Every disposition and navigation type crossing the API goes through `arc_navigation_values.h`. The policy throttle sends disposition 1 with `ArcNavigationTypeFromTransition(transition, IsFormSubmission())`. Script `location.href` navigations get it too: they pass through `DidStartNavigation`, so they are type 0.
   - The policy return is a disposition. `arc_decidePolicy:` returns the action's own disposition when there is no delegate or the app returns something outside 0-11.
     - 0 cancels.
     - In the throttle, 1 proceeds. Any other value cancels the same-tab navigation and reopens it (posted to main) in new contents, announced with that disposition. Back/forward and reload always proceed.
   - `AddNewContents` (window.open) sends type 4 and disposition 6 for Chromium `NEW_FOREGROUND_TAB` / `NEW_POPUP`, otherwise `ArcDispositionFromChromium`. The return is honored: 0 drops the contents, 1 loads the target in the opener, others announce `didCreateNewWebContent:` with the returned value.
   - `OpenURLFromTab` with a non-current disposition works the same way, using `ArcDispositionFromChromium` and the transition type (form = `post_data`).
2. **Q13 permission types** (`arc_web_contents_dialogs.mm`): an explicit switch over every macOS `permissions::RequestType` onto Arc's 0-27 table (geolocation 9, notifications 16). Every macOS type has a namesake in Arc's table, so nothing had to be approximated. The unreachable fallback after the switch is 21 (storage access). The switch has no default, so a new upstream type fails the compile.
3. **Q14 secure state**: `SECURE` maps to 1 and `DANGEROUS` to 2. `WARNING` maps to 2 only on cryptographic schemes (HTTPS with mixed content, legacy TLS, failed HTTPS upgrade) and to 0 otherwise, because Chromium 156 rates every plain http page `WARNING` while stock reports http as 0. `NONE` maps to 0. Nothing reaches 3.
4. **Q11 text-field state**
   - On a focus change in an editable node, a script in `ISOLATED_WORLD_ID_CHROME_INTERNAL` in the focused frame classifies the element:
     - password field: `passwordTextFieldActive` and `freeformTextFieldActive` YES.
     - text, search, url, email, tel, textarea and contenteditable: freeform YES.
     - other editable elements (number, date, ...): only `undoableFieldActive` YES.
     - Stale answers are dropped.
   - Key events in an editable field set `hadFormOrUserEdits`. They also schedule a check about 300 ms later in every live frame: a field counts as dirty when its value is neither empty nor its default value. So `hasDirtyTextField` goes back to NO when the field is emptied.
   - A main-frame form-submission navigation clears `hasDirtyTextField`, and a new document clears both properties.
5. **Q16 context menu**
   - `willShowContextMenu:` YES makes `HandleContextMenu` return false. Content's view delegate (`ChromeWebContentsViewDelegateViewsMac`) then shows Chromium's own `RenderViewContextMenuMacCocoa`. Its items open links through `OpenURLFromTab`, so new tabs reach the app.
   - NO, no handler, or `disallowContextMenus` shows no menu.
   - The `ArcMenuModel` item types are now `ui::MenuModel::ItemType` (command 0, separator 3).
   - `menuWillShow` / `menuWillClose` stay no-ops: the spec says the app calls them on the model.
6. **Q17 freezing votes**
   - The page is frozen (`SetPageFrozen`) while it is HIDDEN, a vote 0 is held and no vote 1 is held.
   - The state is re-evaluated when a vote is emitted or cleared and when visibility changes.
   - Content unfreezes a page that is shown. A process crash resets the state.
   - Script execution works because the app holds vote 1 around it, and vote 1 unfreezes.
7. **Q27**: `targetLanguage` is `@""` unless `LanguageState::translate_enabled()` (TranslateManager has decided by the time observers run). `isTranslateEnabled` now uses `translate_enabled()` too, instead of `CanManuallyTranslate()`, matching stock's NO for an English page. Supported languages remain display names.
8. **Configuration flags and Q10/Q15/Q18**
   - Q10, Q15 and Q18 TODOs removed, and the comments now cite 10.3/10.8.
   - Flags now applied:
     - `disallowDownloads`: `WebContentsDelegate::CanDownload` refuses.
     - `forcedViewSize`: `{0,0}` means not forced; otherwise the page view keeps that size inside any host view.
     - Already applied before: `initiallyMuted`, `transparentBackground`, `disallowContextMenus`. `initiallyHidden` is applied in `arc_browser_context.mm`.
   - `setupForDarkMode` is not in the generated header (the spec's class listing lacks it), so it cannot be applied.
   - Remaining flags have a TODO for Q47.
9. **Media**: removed `arc_emitMediaCaptureState` (per provisional navigation) and the available-media-actions emission at render-view-ready. `_mediaSession` is created in `initArcWithContents:` with `owner` set, and the getter is unchanged. I kept `webContentsPiPControllerDestroyed:` in the close path because the brief did not list it. Agent media may want to own it, in which case delete those 5 lines in `arc_closeNotifyingDelegate`.
10. **Hung renderer**
    - New `engine/core/arc_wc_core_hung_renderer.mm` hand-writes `ArcHungRendererDialog`. `wait` runs the hang monitor restarter; `crashProcess` calls `RenderProcessHost::Shutdown(RESULT_CODE_HUNG)`.
    - `RendererUnresponsive` sends `webContents:showHungRendererDialog:`. The dialog is kept only when the app answers YES, and a new one is offered only after the previous one was answered.
    - `RendererResponsive`, or process gone while a dialog is pending, sends `webContentsHideHungRendererDialog:`.
    - `webContentsProcessGone:` and the report-001 item 7 callbacks (renderViewReady, security state, thumbnailReady, didDetermineSourceLanguage, extensionGroupId) exist. Available media actions is now media's.
11. **Other stubs**: `createPaneHostView`, `attachToPaneHostView:`, `detachFromPaneHostView:` (the page view moves between host views; detach returns it to `nativeView`) and `clone` (`WebContents::Clone`, same browser, `LoadIfNecessary`).
12. **Not related to a question**: `@implementation ArcWebContents` is wrapped in `#pragma clang diagnostic ignored "-Wincomplete-implementation"`. Without it the category files (`arc_wc_translate.mm`, `arc_wc_media.mm`) make the main implementation fail with `-Werror`, because gen_api drops their selectors from the stubs. `arc_browser_context.mm` already uses the same pragma for its categories.

## spec-questions.md lines

- Q10: Answered (v3, 10.3): reason is diagnostic; scripts share the page's main world, no user gesture; implemented as before, TODO removed.
- Q11: Answered (v3, 10.4): password field tracked from the focused element; hasDirtyTextField is NO again when the field is emptied (value empty or default) or a form is submitted; hadFormOrUserEdits stays YES until a new document.
- Q12: Answered (v3, 10.5): Arc dispositions 0-11 and types 0-4 via arc_navigation_values.h; the policy return is the disposition to open with (0 cancels), honored for same-tab, window.open and OpenURL navigations; window.open is announced as 6.
- Q13: Answered (v3, 10.6): request types map explicitly onto Arc's 0-27 table (geolocation 9, notifications 16); response values remain open as Q49.
- Q14: Answered (v3, 10.7): 0 none, 1 secure, 2 dangerous or (on HTTPS) warning; plain http stays 0 (see Q48).
- Q15: Answered (v3, 10.8): the app reads neither; values unchanged, TODO removed.
- Q16: Answered (v3, 10.9): YES shows Chromium's native context menu, NO or no handler shows none; separator type 3.
- Q17: Answered (v3, 10.8): vote 1 keeps running, vote 0 freezes hidden tabs unless a vote 1 is held; clearing re-evaluates.
- Q18: Answered (v3, 10.8): forcedViewSize {0,0} not forced, otherwise the page view has that size; disallowDownloads applied; remaining flags in Q47.
- Q27: Answered (v3, 10.16): targetLanguage @"" (and isTranslateEnabled NO) when translation is not offered; supported languages stay display names in the app locale.

## New questions

### Q46. Disposition of target=_blank link clicks

Chromium creates new windows both for `window.open` and for links with `target=_blank` (both reach `AddNewContents` with `NEW_FOREGROUND_TAB`). Stock announced `window.open` with 6 (10.5). Does a plain `target=_blank` link click carry 6 too, or 2 (new foreground tab)?

Current behavior: `NEW_FOREGROUND_TAB` and `NEW_POPUP` from `AddNewContents` are 6; `NEW_BACKGROUND_TAB` (modifier clicks) 3.

### Q47. Remaining ArcWebContentsConfiguration flags

What do `foreground`, `untracked` and `forceDisplayPDFInline` change in the engine (for example, does `untracked` keep a contents out of history, session restore or tab lists)? Should `disallowAutoplay` / `forceAllowAutoplay` set Chromium's per-page autoplay policy, and does stock apply them to every document of the contents? The spec's 10.8 field list also names `setupForDarkMode`, but it is missing from the interface listing of `ArcWebContentsConfiguration`. Is it a property the app sets, and what does it do?

Current behavior: accepted, no effect. Chromium recomputes `autoplay_policy` after each navigation in `ChromeContentBrowserClient`, so a sticky per-contents policy would need a Chromium patch.

### Q48. Secure state for http pages on ordinary origins

Stock reported 0 for http, but the 12 observations may all have been `127.0.0.1` (potentially trustworthy, Chromium level NONE). Chromium 156 rates plain http on other origins `WARNING`. Does stock send 0 or 2 for, say, `http://example.com/`?

Current behavior: 0 (`WARNING` counts as 2 only on cryptographic schemes).

### Q49. ArcPermissionResponseType values

10.6 says the response values were not found. Which value means grant, deny, dismiss, grant once?

Current behavior: `permissions::PermissionAction` numbering (0 granted, 1 denied, 2 dismissed, 3 ignored, 5 granted once).

## BUILD.gn changes (engine/BUILD.gn)

- `sources`: add `"core/arc_wc_core_hung_renderer.mm",`
- `inputs`: add `"gen/stubs/ArcHungRendererDialog.inc",`
- deps: none new (`//chrome/common` for `chrome_isolated_world_ids.h`, `//ui/base` for `menu_model.h` and `//content/public/common` for `result_codes.h` are already deps).
- Run `python3 tools/gen_api.py` after merging. I committed `engine/gen/stubs/ArcHungRendererDialog.inc`, but not `engine/gen/arc_stub_classes.mm` or other gen files, because they also hold other agents' uncommitted changes. The stub `ArcHungRendererDialog` in `arc_stub_classes.mm` must go, or linking sees two classes.

## run.sh / main.m changes

None. `scenario_wc_core` needs no extra switches (it opens no popups). Run with `tests/host/run.sh <url> web_contents,wc_core`. wc_core takes about 70 s (two 15 s hang-monitor waits).

## Hook lines for other files

None required. Optional: agent media can take over `webContentsPiPControllerDestroyed:` in `arc_closeNotifyingDelegate`.

## Chromium patches

None.

## Scenarios

- `tests/host/scenario_web_contents.m` (updated):
  - The probe answers like the app: own disposition, 6 becomes 2.
  - window.open action is 6/4 and the new contents is announced with the returned 2.
  - Every policy action is in 0-11 / 0-4.
  - Script `location.href` asks with 1/0.
  - Geolocation is type 9.
  - A context menu the delegate declines shows no native menu (`NSMenuDidBeginTrackingNotification`), and item types are 0 or 3.
  - The media checks that are now agent media's were removed; `mediaSession.owner` is set at creation.
- `tests/host/scenario_wc_core.m` (new):
  - Policy: 0 cancels a script navigation; 3 reopens it in new contents announced with 3 while the tab stays.
  - Notifications request is type 16.
  - Secure state is 0 for http and stays in 0-2. It is 1 for https://example.com, checked only when the network reaches it.
  - Text fields: the password field sets password/freeform/undoable, a number field only undoable, blur clears all. Typing makes the field dirty and backspace clean; form submission clears both properties.
  - YES from `willShowContextMenu:` opens a native menu, cancelled automatically.
  - Pane host attach/detach, and `clone` with history.
  - Freezing on a hidden tab, counted with `freeze`/`resume` events: vote 0 freezes, vote 1 resumes for a script, clearing vote 1 refreezes, no votes runs.
  - Hung renderer: a 24 s busy loop gives show then hide; an infinite loop gives show, then `crashProcess` gives `webContentsProcessGone:`.

## Not finished / risks

- Nothing was run. Things to watch on the first run:
  - `RenderViewContextMenuMacCocoa` without a Chrome `Browser` (some items may assume one).
  - Synthetic key events reaching the render widget (the dirty-field checks rely on them).
  - Hang detection timing.
- `typedWithHttpScheme` in `load:...` is still not applied (pre-existing navigation-area TODO, no spec question).
- Item 11 stubs left: `activateTab:`, `bootstrapRendering*`, `setSafeAreaInsets:...`, `isScrollOffsetAtTop`, `applyColorScheme:` / `removeColorScheme`, `applyColorFilter:`, accessibility and share-tab methods. Their meanings are not in the spec.

## Round 2

Changes:
- `arc_openInNewContents:` (reopening a navigation the policy moved to another disposition) now clears `frame_tree_node_id`, `should_replace_current_entry` and `reload_type` from the copied params. This fixes `FATAL navigation_controller_impl.cc:4449 Check failed: !FrameTreeNode::GloballyFindByID(params.frame_tree_node_id)`.
- `clone` now publishes the copied URL, title and back/forward state (`arc_updateNavigationState`) at once, instead of only after the copy's first commit.
- `scenario_wc_core.m`:
  - The input-driven checks (typed text field, form submission, native context menu, hung renderer) run only when the host window is visible and key, and otherwise log `SKIP ...`. In these runs the second host process of a cycle was never allowed to activate (key 0), and synthetic clicks into a non-key window never reach the page.
  - The clone check compares the copy's history with the original's.

Result (5 cycles, `scripts/locked_cycle.sh web_contents wc_core`):
- web_contents PASS 60/60.
- wc_core PASS 20/20, with 4 input-driven groups skipped because the host window never became key.

Not verified at run time: password/dirty-field state from real typing, the native context menu on YES, and the hung renderer dialog. They need a host that can activate, for example run first in an unlocked, frontmost session.

## Round 3 (integration report 002)

Changes (`arc_web_contents.mm`):
- **Policy callback only for page-started navigations.** `decidePolicyForNavigationAction:` is sent only for renderer-initiated, non-history, non-reload main-frame navigations: links, forms, scripts, and a popup's own first load. It is no longer sent for `load:...`, `goBack`, `goForward`, `goToBackForwardListItem:` or `reload`, matching stock's reload trace in 002 finding 4. The milestone-2 code sent it for every navigation, with raw transition values: the type 8 that trapped the app was `PAGE_TRANSITION_RELOAD`. Report 001 item 13 still holds: a script same-tab navigation asks with disposition 1, type 0.
- **Referrer.** `ArcNavigationAction.referrer` is the referring page's committed URL, not the policy-trimmed Referer header. It falls back to the Referer header for a new contents' first load.
- **Per-document setters (002 finding 8).** On every committed cross-document navigation the engine now calls `setFavicon:` (nil, before the favicon driver delivers the new icon), `setTabTraits:` (a new `NSMutableIndexSet`), `setThemeColor:`, `setHasFocus:` and `setState:` (0 unless the tab is being discarded). Per runtime-observations.md 7.4 these are the stock engine's own setter calls.
- **ArcSecureContext.state** is 0/1/2 since round 1. The "3" in 002 is milestone-2's raw `SECURE`. 002 also lists stock 1 for an http page after a tab switch, which contradicts 10.7 (http is 0). Arc-alive sends 0 for http; see Q48.

Finding 4 (canGoBack never YES) **did not reproduce** in the host. `scenario_wc_core` now drives a new tab with the app's exact call pattern:
- `load:` (NSURL, nil, 0, NO, NO), then (NSURL, nil, 1, YES, NO), then a link click in the page.

All of these pass:
- canGoBack YES through KVO after the second commit.
- backItem is the first page, backList has 1 item, forwardItem is nil.
- No policy callback for the two loads.
- The link asks the policy with 1/0 and the referring page.
- goBack, goForward and reload return ArcNavigation, navigate, and get no policy callback.

The milestone-2 build the report tested asked the app's policy delegate for the app's own loads and history navigations, with raw transition types. That is the most likely difference, now removed. If finding 4 persists in report 003, the call logger should record every `setCanGoBack:` / `backForwardList` call, not just the first three. The engine sets `canGoBack` many times per load (every title or entry change), so a 3-call cap can show only the NOs of the first load.

Result: `scripts/locked_cycle.sh web_contents wc_core` gives web_contents PASS 62/62 and wc_core PASS 29/29. The same 4 input-driven groups are skipped because the host window cannot become key in this environment.
