# fork-m4-stubs: daily-use stub replacement (milestone 4)

Materials: `spec/` (handoff v4), upstream Chromium 156.0.8078.48 at /Volumes/T9/chromium/src, public docs. Nothing under the forbidden paths. Nothing committed.

## Status

The framework builds and links with these changes (last locked cycle, before the parent changed the process: build and package OK, then the host build failed in another fork's `tests/host/scenario_import.m` with `-Warc-retain-cycles` errors, so no scenario ran). Every changed engine file passes `scripts/compile_one.sh`. `tests/host/scenario_app_services.m` passes `clang -fsyntax-only -Wall -Werror`. **No host scenario run yet for this fork.**

READY 2026-10-25 (after cycle 3): groups to run: `browser devtools app_services`.

## Changed paths

New:
- `engine/core/arc_web_login.mm`: HTTP auth (`ArcWebLoginDialog`, `ArcLoginHandler`)
- `engine/core/arc_context_devtools.mm`: `ArcBrowserContextDevTools`, `ArcDevToolsConnectionDialog`, DevTools open and connection hooks
- `engine/core/arc_tracing.mm`: `ArcTracingController`
- `engine/core/arc_value_classes.mm`: `ArcColor`, `ArcColor4f`, `ArcHSLAMatrix`
- `engine/core/arc_wc_page_info.mm`: `ArcWebContents (PageInfo)` (certificate, cookies, cast, share) and `ArcWebContentsPDFController`
- `engine/core/arc_app_services.mm`: `+[ArcPerformanceController simulateLowBatteryStateForDuration:]`
- `engine/core/arc_engine_hooks.h`
- `chromium-patches/0074-embedder-devtools-window-and-connection-dialog-hooks.patch` (devtools_window.cc, devtools_connection_dialog.cc)
- `chromium-patches/0075-embedder-http-auth-login-handler-factory.patch` (login_handler_views.cc). Both are already applied in the checkout.
- `tests/host/scenario_app_services.m`, `tests/host/auth_server.py` (401 Basic auth at /secret for user/pass, one-page PDF at /doc.pdf)
- `engine/gen/stubs/{ArcBrowserContextDevTools,ArcColor,ArcColor4f,ArcDevToolsConnectionDialog,ArcHSLAMatrix,ArcTracingController,ArcWebContentsPDFController,ArcWebLoginDialog}.inc` (from `tools/gen_api.py`; the run also regenerated `arc_stub_classes.mm` and other forks' .inc files)

Changed (own files):
- `engine/core/arc_browser_application.mm`: showTaskManager, frameForDisplayId:error:, getEnterpriseDeviceID, setBlockLists:, setArtifactAllowedScriptSources:; installs the login and DevTools hooks in `arc_browserProcessDidStart`
- `engine/core/arc_browser_context.mm`: getAdBlockDebugInfo:completion:
- `engine/core/arc_web_contents_dialogs.mm`: Q49 TODO closed. Also fixed: an answer the app gives synchronously inside `willAskForPermission:` (3 for the quiet UI, per 11.5) is now deferred to a fresh main-loop task. Before, it ran while the permission manager was still building the prompt.

Minimal edits in files I do not own:
- `engine/core/arc_web_contents.mm`: the `pdfController` getter uses `initArcWithOwner:self` (one line)
- `engine/core/arc_web_contents_internal.h`: declares `-[ArcWebContentsPDFController initArcWithOwner:]`
- `engine/core/arc_app_misc.mm`: `-Wincomplete-implementation` pragma around `@implementation ArcPerformanceController` (one selector now lives in a category)
- `engine/BUILD.gn`: 8 sources; deps `//chrome/browser/ui/views/site_data`, `//components/enterprise`, `//components/pdf/browser`, `//components/performance_manager`, `//services/tracing/public/cpp`, `//third_party/perfetto:libperfetto`, `//third_party/zlib/google:compression_utils`; `SecurityInterface.framework`; the inputs list now holds every gen/stubs .inc it had plus mine (sorted)
- `tests/host/run_all.sh`: `app_services` group added

## Behavior per method

- **ArcWebLoginDialog** (`accept:with:`, `cancel`, `close`): patch 0075 lets the engine create the `LoginHandler` for any contents that has an ArcWebContents wrapper. Other contents keep the views dialog. Chrome's own flow is unchanged: `HttpAuthCoordinator`, then `LoginTabHelper` for main frames.
  - `BuildViewImpl` sends `webContents:showWebLoginDialog:`. `authority` is Chromium's dialog authority (`FormatUrlForSecurityDisplay`), `isURLPotentiallyTrustworthy` is YES when Chromium shows no "not private" explanation, and `isProxyLogin` comes from the challenge. If the UI delegate lacks the selector, Chromium cancels the auth.
  - Saved HTTP-auth passwords arrive as `webContents:didAutoFillWebLoginDialog:` with `ArcLoginCredentials` (visible URL, username, password).
  - Every dialog close (answered, superseded by another handler, navigation away, tab closed) sends `webContentsDidCloseWebLoginDialog:` once, as JS dialogs do.
  - `accept:with:` is `SetAuth(username, password)`; `cancel` and `close` are `CancelAuth`. A second or late answer is ignored.
- **ArcBrowserContextDevTools** (`close`, `webContents`): patch 0074 routes `DevToolsWindow::OpenDevToolsWindow(agent host)` and the tab-toggle path to the engine. Typical callers: chrome://inspect, extension service workers and background pages, Inspect popup.
  - If the target's web contents is an app tab (has a UI delegate), the engine calls `[wrapper.devTools open]`.
  - Otherwise it creates a bundled front end (worker_app for workers, devtools_app otherwise) bound with `DevToolsUIBindings`, and sends `browserContext:showDevTools:for:` with the agent host id.
  - `webContents` is the front end's ArcWebContents. `close` (also triggered when the front end or the inspected contents closes, or the profile is destroyed) tears it down and sends `browserContext:didCloseDevTools:` with the same id.
  - With no context delegate the request is dropped with a warning, so no Chrome DevTools browser window ever opens. External front ends still go to Chrome.
- **ArcDevToolsConnectionDialog** (`accept`, `deny`, `disable`): patch 0074 replaces Chrome's remote-debugging approval dialog with `didRequestDevToolsDebugging:` on the app delegate. `accept` allows, `deny` denies. `disable` clears local-state `devtools.remote_debugging.user-enabled` (the server stops on that pref change) and denies. If the delegate is missing or the dialog is released unanswered, the engine denies.
- **ArcTracingController** (`start:`, `stop`, `abort`, `setDelegate:`, `isTracing`): a Perfetto session on Chromium's tracing service (`kCustomBackend`, `GetDefaultPerfettoConfig` with the default categories and `privacyFilteringEnabled`). `tracingDuration > 0` becomes the session's `duration_ms`.
  - `tracingControllerDidStartTracing:` is sent when the session starts.
  - On stop or timeout the engine reads the proto trace and writes it on the thread pool, gzip-compressed when the path ends in `.gz`, then sends `tracingController:didCompleteTracing:<path>`.
  - `abort`, an error or a failed write sends `tracingControllerDidAbortTracing:`.
  - `start:` while tracing returns NO. `stop` / `abort` while idle return NO.
  - The delegate is stored under `@synchronized`, since the app sets it off the main thread (7.2). Callbacks run on the main thread.
- **showTaskManager**: `chrome::ShowTaskManager(nullptr)`, Chrome's views Task Manager window.
- **showCertificateDialog**: the visible entry's certificate chain in an `SFCertificatePanel` sheet on the tab's window. Without a certificate or window it only logs. Only one at a time.
- **showCookiesDialog**: `PageSpecificSiteDataDialogController::CreateAndShowForWebContents`. It opens through the tab-modal host if one exists (another fork added `arc_wc_modal_host.mm`), otherwise as a window of its own.
- **frameForDisplayId:error:**: an `NSValue` holding the `NSScreen` frame whose `NSScreenNumber` matches, in Cocoa screen coordinates. Unknown id: nil plus an error (Q9x-stubs-5).
- **getEnterpriseDeviceID**: Chromium's `BrowserDMTokenStorage` client id while a valid DM token exists, else nil (unmanaged Mac: nil).
- **setBlockLists:** and **setArtifactAllowedScriptSources:**: stored only. The engine has no native ad blocker (ArcFeature 11 is off in stock).
- **getAdBlockDebugInfo:completion:**: `@""`, asynchronously.
- **simulateLowBatteryStateForDuration:**: sets local-state `performance_tuning.battery_saver_mode.state` to kEnabled for `duration` seconds, then restores the user's value or clears it. The app hears it through the existing `onBatterySaverModeChanged:` observer.
- **ArcWebContentsPDFController** (`availablePages:error:`, `getAvailableTextOn:callback:error:`): run on Chromium's `PDFDocumentHelper` for a full-page PDF, after document load. Page count comes from `GetPdfBytes(0)` and text from `GetPageText`. On a non-PDF page they return NO with an error. `didFinishPDFRendering:` is still never sent: that needs a hook in arc_web_contents.mm, which I do not own; follow-up for its owner.
- **cast**, **shareThisTab**, **stopSharingThisTab**: `cast` returns NO and the other two are no-ops (Q9x-stubs-4).
- **ArcColor**, **ArcColor4f**: value objects with equality. **ArcHSLAMatrix** `initWithMatrix:` copies 20 floats into m0..m19 (NULL gives the identity).

## New spec questions (TODO(arc-alive): spec-questions.md Q9x-stubs-N)

1. **Q9x-stubs-1. `for:` argument of `browserContext:showDevTools:for:` and `didCloseDevTools:`.** What string does stock send, and what does the app do with it (window title, identifier matched against the close)? Which targets reach this path in stock: service workers, extension background pages, Inspect popup, chrome://inspect? Current behavior: the DevTools agent host id, the same string in both calls.
2. **Q9x-stubs-2. `ArcDevToolsConnectionDialog disable`.** Does disable turn remote debugging off for good, or does it only deny and send the user to a settings page, as Chrome's "Disable" button does? Current behavior: clears `devtools.remote_debugging.user-enabled`, then denies.
3. **Q9x-stubs-3. `ArcTracingConfiguration.filePath`.** Absolute or relative, and is the `.gz` file gzip of a Perfetto proto trace or JSON? Current behavior: relative paths and nil go under `NSTemporaryDirectory()` (nil becomes `trace_log.perfetto-trace.gz`); proto trace, gzip when the name ends in `.gz`.
4. **Q9x-stubs-4. `cast`, `shareThisTab`, `stopSharingThisTab`.** When does the app call them, what does the BOOL from `cast` mean, and when is `webContents:onShareThisTabStateChanged:` sent? Current behavior: `cast` returns NO; the other two are no-ops; the callback is never sent.
5. **Q9x-stubs-5. `frameForDisplayId:error:`.** What class is returned, in which coordinate space, and is `displayId` a `CGDirectDisplayID`? Current behavior: `NSValue` of the `NSScreen` frame in Cocoa coordinates; nil plus an error for an unknown id.

## Stub coverage

`tools/stub_coverage.py`, used methods 345:
- Fork start: 253 implemented (73%), 92 stubs.
- Now: 289 implemented (84%), 56 stubs. This includes other forks' work. Every method assigned to this fork is out of the stub list.
- Remaining non-AI stubs: Boosts effects (color filter and scheme, `ArcBrowserContextEffects`), `ArcWebContentsBoostIDE`, `activateTab:`, `bootstrapRendering` / `bootstrapRenderingComplete`, `setGestureHandler:forGestures:`.

## Tests

`tests/host/scenario_app_services.m` (group `app_services`, written but not yet run). It checks:
- value classes;
- `frameForDisplayId:error:` hit and miss, enterprise id nil, block lists;
- ad block info is `@""`, asynchronously;
- HTTP auth: the dialog, its fields, cancel closes it, a second load, `accept:with:` signs in (title `authorized`), each dialog closed exactly once, a late answer to the old dialog ignored;
- PDF: page count 1 and page text; HTML page gives an error;
- tracing: controller and delegate set off main, start/refuse/started, stop then complete with a gzip file over 1 KB, second trace abort, idle afterwards;
- context DevTools: chrome://inspect `inspect` of a tab without a UI delegate sends `showDevTools:for:` with the target id, the front end loads `devtools://`, close sends `didCloseDevTools:` with the same id;
- Task Manager, cookies dialog and certificate sheet each show a window, which the test then closes;
- battery saver simulation on, then off after 2 s.

Risks to watch in the first run: PDF viewer support in engine tabs (`MaybeGetForFullPagePdf`); whether `BatterySaverModeManager` reports kEnabled on a desktop Mac; the certificate sheet needs the initial https://example.com load to have a certificate. Groups `browser` and `devtools` are unchanged by me except through the shared build.

## Round 2 (app_services hang after "chrome://inspect loaded")

Cause: the scenario waited without a timeout for the reply to `Target.getTargetInfo` on the chrome://inspect tab's own CDP session, and that reply never came. If `execute:` had returned NO, the completion would never have run at all. Fix in `tests/host/scenario_app_services.m`:
- every CDP command now gets a 10 s timeout and a one-shot completion;
- when `getTargetInfo` gives no target id, the scenario asks `Target.getTargets` through the host tab and picks the `chrome://inspect` page;
- with no target id at all it records a failed check, closes the page and moves on.

All other waits in the scenario already had timeouts. Engine unchanged. Syntax-checked with clang `-Wall -Werror`.

READY 2026-10-25 round 2: groups to run: app_services (browser and devtools unchanged).

## Round 3

- **Inspected page target id.** Round 2 showed that neither the chrome://inspect tab's own `Target.getTargetInfo` nor the fallback `Target.getTargets` on the host tab ever answered: no `->` or `not sent` line in the log, both timed out after 10 s. CDP Target commands through `ArcWebContentsDevTools execute:` get no reply at all, not even an error, while Runtime commands work (devtools scenario). I did not investigate further; it is an open item in `arc_devtools.mm` (not my file).
  - The scenario no longer uses CDP. It reads the target id from the chrome://inspect page's own list (`#pages-list .row` whose text contains `chrome://inspect`; inspect.js stores the id in `row.targetId`), polling up to 15 s, then sends `chrome.send('inspect', ['local', id])` as before. The unused CDP helpers are removed.
  - If chrome://inspect does not list its own tab, or `executeJavascript` runs in an isolated world (no `row.targetId`), the check fails and the scenario continues.
- **PDF (for the wc fork, which now owns making the PDF viewer load in engine tabs and `didFinishPDFRendering:`).** `ArcWebContentsPDFController` lives in `engine/core/arc_wc_page_info.mm`. It needs `pdf::PDFDocumentHelper::MaybeGetForFullPagePdf(contents)` to be non-null; in round 2 it was null for `http://127.0.0.1:<port>/doc.pdf` ("the page is not a PDF document"), so the PDF viewer did not load in the engine tab. Once it loads, `availablePages:` and `getAvailableTextOn:` should work unchanged; the app_services PDF checks (1 page, text "Hello arc-alive PDF") test it. `didFinishPDFRendering:` can pass `tab.pdfController` (created with `initArcWithOwner:`). Feel free to edit the PDF controller part of arc_wc_page_info.mm.

READY 2026-10-25 round 3: groups to run: app_services.

## Round 4: engine fix for Target-domain commands (arc_devtools.mm)

- Cause: `-[ArcWebContentsDevTools execute:completion:error:]` registered the completion only after `DevToolsAgentHost::DispatchProtocolMessage` returned. Domains the browser process handles itself (`Target`, `Browser`, ...) reply synchronously inside that call, so the reply found no completion and was dropped. Runtime commands go to the renderer and reply later, which is why they worked. Client trust flags were not the problem: TargetHandler always answers, with an error at worst.
- Fix: `arc_sendMethod:params:completion:` registers the completion before sending and removes it if the send fails. `execute:` completions are now always delivered on a later main-loop turn (`ArcPostToMain`), so they never run inside `execute:`, as the app's other completions do. Compile-checked.
- New devtools check: `Target.getTargetInfo` answers asynchronously with the page's targetId (type `page`, url = the tab's url).
- app_services: switched back to `Target.getTargetInfo` on the chrome://inspect tab's own session (10 s timeout). The chrome://inspect row lookup is removed; it is no longer needed.
- Files: `engine/core/arc_devtools.mm`, `tests/host/scenario_devtools.m`, `tests/host/scenario_app_services.m`.

READY 2026-10-25 round 4: groups to run: devtools app_services.

## Round 5: engine tabs as DevTools "page" targets

- New `chromium-patches/0076-embedder-tabs-as-devtools-page-targets.patch` (applied in the checkout; not compiled by me, since `compile_one.sh` covers engine files only). It adds an embedder predicate `SetEmbedderIsTabContents` to `chrome_devtools_manager_delegate.cc`. Contents it accepts are treated like tab-strip tabs: `GetTargetType` returns `page` and `ShouldReportAsTabTarget` returns true.
- Engine predicate (`IsEngineTab` in `engine/core/arc_context_devtools.mm`, installed with the other DevTools hooks): accepts every contents with an ArcWebContents wrapper that is not closed, not configured `untracked` and not showing a `devtools://` front end. Untracked contents (previews, embeds, background fetches) and DevTools front ends stay `other`. Extension popups count as `page` unless the app creates them `untracked`.
- The devtools check from round 4 (type `page`) needs no change. Effect on clients: chrome://inspect lists engine tabs under Pages; Puppeteer and `chrome.debugger` see them as tabs.

READY 2026-10-25 round 5: groups to run: devtools app_services (full build needed: Chromium file changed).

## Round 6: integration report 003 items 2, 4 and DevTools

**Item 4, Restore Last Closed Tab** (`engine/core/arc_browser.mm`).
- Hypothesis, unconfirmed: the app passes the id it last received for the tab. That is the invalid id (-1) from `webContents:didCloseWithSessionID:`, which stock also sends as -1, and stock still answers YES. That fits stock treating an invalid id as "the most recently closed tab". The host test used the tab's real `sessionId`, which is why it passed while the app failed.
- Change: `canRestoreWebContentsWithSessionId:` and `restoreWebContentsWithSessionId:` now take an id of -1 or below, 0 or nil to mean the most recently closed tab of this browser's context. Positive ids behave as before (exact id or Chromium tab-id alias). `didRestoreWebContents:withSessionId:` carries the restored tab's id.
- Both calls now log at INFO (`ArcCore: canRestoreWebContentsWithSessionId <id> -> <result>`), so the next integration run shows which id the app really passes.
- New TODO Q9x-stubs-6.
- Test: `scenario_browser.m` has a fifth closer, "close, restored by the invalid id (-1)": close, then check and restore through `initWithID:-1`, expecting the tab's id in `didRestoreWebContents:`.

**Item 2, context menu.**
- Engine wiring checked: the `WebContentsBridge` is the WebContentsDelegate of every engine tab (nothing else replaces it), `HandleContextMenu` goes to `arc_handleContextMenu:`, and the right mouse goes through `BaseView rightMouseDown:` to the RWHV `mouseEvent:` to Blink's `MouseContextMenu` on mouse down. On that path the engine suppresses the callback only when the configuration disallows context menus or the UI delegate does not implement the selector.
- I found nothing that would separate the real app from the host by code reading. Not tested: whether the real app's view hierarchy hit-tests a right click to another view, for example an overlay or a second `RenderWidgetHostViewCocoa`.
- Added: an INFO log line per renderer context-menu request in `arc_handleContextMenu:` (`ArcCore: context menu requested (disallowed N, delegate N, responds N)`, a minimal edit in `arc_web_contents.mm`). With it, the next integration run tells "never requested" apart from "requested but suppressed".
- New host check in `app_services`: a plain local page in a fresh tab, focus in a different control (an NSTextField standing in for the command bar), the page view not first responder, and the right mouse down/up posted through `[NSApp postEvent:]` the way a real click arrives (the old checks call `[NSWindow sendEvent:]` directly). It expects `willShowContextMenu:withElement:` within 5 s, and logs SKIP when the host window is not key. If this fails, the cause is reproducible in the host; if it passes, the real-app difference is in the app's view hierarchy and needs the integration log line above. `auth_server.py` serves `/page` for it.

**DevTools content empty on about:blank** (`engine/core/arc_devtools.mm`).
- Likely cause: a tab that never committed a document (created without a load, or whose only navigation turned into a download) has no live render frame, so the front end attached to the tab target shows nothing.
- Change: when DevTools opens on such a tab (no live main frame, no pending entry, empty or about:blank URL), the engine loads about:blank in it first.
- New devtools checks: the Elements panel has a DOM tree for a never-loaded tab and for an about:blank tab. Normal pages were already covered by `CheckLayout`.

New questions:
- **Q9x-stubs-6.** Which `ArcSessionID` does the app pass to `canRestoreWebContentsWithSessionId:` / `restoreWebContentsWithSessionId:` after archiving a tab: the -1 from `didCloseWithSessionID:`, the tab's `sessionId`, or another stored integer? Current behavior: positive ids match exactly; -1, 0 or nil means the most recently closed tab of the browser's context.
- **Q9x-stubs-7.** For a right click on a page in stock, which view receives the `rightMouseDown:` (the RWHV `RenderWidgetHostViewCocoa`, or an app view that forwards it), and does the app intercept right clicks before AppKit dispatch (local event monitor, `sendEvent:` override)?

Changed this round: `engine/core/arc_browser.mm`, `engine/core/arc_devtools.mm`, `engine/core/arc_web_contents.mm` (log only), `tests/host/scenario_browser.m`, `tests/host/scenario_devtools.m`, `tests/host/scenario_app_services.m`, `tests/host/auth_server.py`. All three engine files pass compile_one; the scenario files pass clang -Wall -Werror.

READY 2026-10-25 round 6: groups to run: browser devtools app_services.
