# Runtime observations (Arc 1.170.0 / ArcCore 156.0.8078.48)

Observed by the Trace agent on 2026-10-24 (US Pacific) in a macOS 15.7.7 test VM
(SIP enabled), against an ad-hoc re-signed copy of the stock Arc 1.170.0. Observation is from the outside only:
lldb breakpoints on exported `Arc*` methods and app-side AppKit entry points,
integer registers and return registers at the boundary, `-class` of boundary
arguments, and thread/run-loop backtraces. No ArcCore instruction stream was
read, disassembled or transcribed. Breakpoint addresses for ArcCore methods
were resolved through the live Objective-C runtime
(`class_getMethodImplementation`) because ArcCore exports no method symbols.

Tools: `tools/trace/resign.sh`, `tools/trace/boot_trace.{py,lldb}`,
`tools/trace/run_trace.sh`, `tools/trace/snapshot.sh`,
`tools/trace/dump_windows.py`.

## 1. Re-signed test copy (open question 5)

`resign.sh` copies the stock bundle and re-signs every Mach-O ad-hoc, bottom
up (dylibs, Sparkle XPC/Updater, non-ArcCore frameworks, the eight ArcCore
helper apps + `app_mode_loader`, `ArcCore.framework`, the DockTile plugin, then
the app). Hardened runtime is removed (signature becomes `adhoc`,
`TeamIdentifier=not set`). `embedded.provisionprofile` is deleted.
`codesign --verify --deep --strict` passes and the bundle satisfies its
designated requirement.

Entitlements removed (all team-bound; cannot survive ad-hoc signing):
`com.apple.application-identifier`, `com.apple.developer.team-identifier`,
`com.apple.developer.aps-environment`,
`com.apple.developer.associated-domains` (`webcredentials:arc.net`),
`com.apple.developer.icloud-container-environment`,
`com.apple.developer.icloud-container-identifiers` (`iCloud.net.arc.sidebar`),
`com.apple.developer.icloud-services` (`CloudKit`),
`com.apple.developer.web-browser.public-key-credential` (passkeys),
`keychain-access-groups`
(`S6N382Y83G.company.thebrowser.browser.{auth,webauthn}`).

Entitlements kept (not provisioning-bound): `device.audio-input`,
`device.camera`, `personal-information.location`.

Entitlements added for debugging: `get-task-allow`,
`cs.disable-library-validation`, `cs.allow-jit`,
`cs.allow-unsigned-executable-memory`, `cs.disable-executable-page-protection`.

With `disable-library-validation` (and ArcCore itself re-signed ad-hoc), the
app loads its re-signed ArcCore and all helpers without complaint, and lldb
attaches/launches with SIP on.

What breaks at runtime on the re-signed copy:

1. **Cookie/password encryption is unavailable.** `isEncryptionAvailable`
   returns NO (observed return value 0). ArcCore logs the non-fatal warning
   the spec predicted, and Chromium's password store logs "Encryption is not
   available." **But the app then treats profile loading as failed and puts up
   a fatal modal alert on the main thread, before `-[NSApplication run]`'s
   normal event loop and before the app delegate is set** (`[NSApp delegate]`
   was nil at that point). The alert (read from the live view tree):
   - title: "Arc needs to close"
   - body: "Arc couldn't load some saved profile data, like tabs, passwords,
     and site logins.\n\nQuit Arc, then open it again to load your profile
     data."
   - single button: "Quit Arc"

   So for the stock app, encryption-unavailable is effectively fatal: the app
   blocks in a nested modal run loop and offers only to quit.

   **Workaround for tracing:** launch with `--use-mock-keychain` (the switch
   the app's `main` handles for tests). Encryption then reports YES (observed
   return value 1), the alert does not appear, and startup proceeds into
   `-[ArcBrowserApplication run]`.

2. **CloudKit aborts the process.** With mock keychain the app proceeds
   further and then crashes with SIGABRT: an uncaught Objective-C exception
   thrown from CloudKit on a background `dispatch_once`, delivered to
   `NSApplicationUncaughtExceptionHandler` and then `abort()`
   (`objc_exception_throw` -> CloudKit -> `_objc_terminate` -> `abort`). This
   is the dropped iCloud/CloudKit entitlement: the app's lazy CloudKit access
   (account status / sidebar sync) throws when the container is not entitled.
   A copy meant to run for extended sessions must avoid or neutralize the
   CloudKit path (disable sidebar iCloud sync, or sign the app with a real
   iCloud-entitled identity).

3. **Firebase auth keychain group is unreadable** (its access group was
   dropped). In the fresh/signed-out VM profile this routes to the signed-out
   state rather than a separate crash; the sign-out gate is discussed in 5.

Conclusion for the project: a bare ad-hoc re-sign is enough to *load* a
replacement framework and to trace early startup, but not to run the stock app
normally. Any real replacement test needs either (a) the vendor to sign, or
(b) `--use-mock-keychain` plus neutralizing CloudKit, plus the Firebase/auth
handling from the network inventory.

## 2. Run loop ownership and startup order (open questions 1, 20)

All boundary calls below were on the main thread, whose name is
**`CrBrowserMain`** and whose queue is `com.apple.main-thread`: Chromium's
browser UI thread is the macOS main thread, as the spec assumed.

Observed order and timing after launch (seconds from first instrumented hit,
`--use-mock-keychain`):

```
+0.278  -[ArcBrowserApplication initialize:]  (arg1 class = ArcBrowserApplicationConfiguration)
+0.442  initialize: returns 0                 (treated as success; ArcResultCode 0 == OK)
+0.458  setFeatureEnabled: feature=0 enabled=0
+0.479  isEncryptionAvailable
+0.495  isEncryptionAvailable returns 1        (YES, with mock keychain)
+0.563  -[ArcBrowserApplication run]  ENTER    (main thread)
 ...    (engine starts; ~1.5 s later the app applies its feature set)
+2.12.. a batch of setFeatureEnabled: calls (see section 3)
```

`initialize:` is synchronous (returns after ~165 ms on the main thread) and
returns `NSInteger` 0, which the app treats as success (it continues). The app
queries `isEncryptionAvailable` synchronously right after `initialize:`
returns, matching the spec's note that the YES/NO answer must be ready
immediately.

**`-[ArcBrowserApplication run]` is called once, on the main thread, after
`initialize:`/`isEncryptionAvailable`, and did not return** for the remainder
of the session (no return was observed across a 70 s trace, and `tryToTerminate:`
was never reached). So `run` blocks and owns the loop; it does not return after
merely scheduling startup.

The engine does not spin a private run loop. With the app idle, the main
thread backtrace was (public frames named; app and engine frames generalized,
no addresses):

```
mach_msg2_trap
__CFRunLoopServiceMachPort / __CFRunLoopRun / CFRunLoopRunSpecific   (CoreFoundation)
RunCurrentEventLoopInMode / ReceiveNextEventCommon                   (HIToolbox)
_DPSNextEvent                                                        (AppKit)
-[NSApplication(NSEventRouting) _nextEventMatchingEventMask:...]     (AppKit)
  <app frame> -> <app frame> -> <ArcCore frame> -> <app frames>      (engine pumps here)
... down to the app's own startup frames and dyld`start
```

So Chromium's UI-thread task runner pumps from the host-owned AppKit /
CoreFoundation event loop via `-[NSApplication nextEventMatchingMask:...]`
(the upstream `MessagePumpNSApplication`/`MessagePumpCFRunLoop` pattern),
reached through the app's `NSApplication` subclass. The stock
`-[NSApplication run]` IMP is never entered (the principal class pumps events
itself), which is why a breakpoint on `-[NSApplication run]` never fires.

The engine also cooperates with nested AppKit modal loops: while the fatal
startup alert (section 1) ran a nested `-[NSApplication _doModalLoop:]` under
`-[NSAlert runModal]`, engine tasks were still being pumped inside
`-[NSApplication _nextEventMatchingEventMask:]` on the main thread.

`didInitializeBrowserProcess` / `didConnectToNetworkProcess` / `didQuitRunLoop`
could not be trapped by IMP: `NSApp.delegate` is `Arc.AppDelegate`, and neither
it nor `ArcBrowserApplicationConfiguration` implements those selectors directly
(messages to them forward), so the `ArcBrowserApplicationDelegate` conformer is
a separate ADK Swift object. Their ordering relative to `run` was not pinned
down and remains open. The feature-set batch at ~+2.1 s (after `run`) is the
app reacting to the browser process having initialized, i.e. it runs from a
callback dispatched inside `run`.

Thread inventory at idle (36 threads), confirming the Chromium model:
`CrBrowserMain` (main), `Chrome_IOThread`, `StackSamplingProfiler`,
`HangWatcher`, `PerfettoTrace`, `MemoryInfra`, `CrShutdownDetector`, several
`NetworkConfigWatcher`, `NetworkNotificationThreadMac`, one `CompositorTileWorker1`,
and many `ThreadPool*` workers (foreground/background/blocking/single-thread).

## 3. ArcFeature raw values (open question 4)

`setFeatureEnabled:(NSUInteger)feature enabled:(BOOL)enabled` is the only
feature API the app called during startup (`isFeatureEnabled:`,
`setStringFeatureValue:value:`, `setIntFeatureValue:value:` were not reached).
Observed `(feature, enabled)` integer pairs crossing the boundary, main thread:

- Pre-`run`: `(0, 0)`.
- Post-`run` batch: `(26,1) (19,1) (18,1) (10,0) (9,1) (2,1) (11,0) (6,0)
  (15,0) (3,1) (29,0) (4,0) (5,0) (7,0) (13,0) (17,0)`.

So `ArcFeature` raw values are a small dense integer enum; values at least
`{0,2,3,4,5,6,7,9,10,11,13,15,17,18,19,26,29}` are used, set as individual
BOOL toggles at startup. The integer-to-name mapping still needs the app-side
constant loads at each call site (observable without touching ArcCore) or
vendor headers. Note `feature=0` is toggled off once before `run` and not in
the post-`run` batch.

## 4. Object type of initialize: argument (open question 2)

The first argument to `-[ArcBrowserApplication initialize:]` was observed to be
an **`ArcBrowserApplicationConfiguration`** instance, not the
`ArcBrowserApplicationDelegate` the spec inferred. The lifecycle delegate is a
distinct ADK object (see section 2). This should be confirmed and the spec's
`initialize:` signature revisited; `createBrowser:withDelegate:forWindow:`
argument classes were not reachable because creating an `ArcBrowser` requires a
signed-in, onboarded profile (not available here, and signing in is out of
scope).

## 5. Sign-out gate (network inventory confirmation)

The re-signed copy cannot read the Firebase auth Keychain group (entitlement
dropped) and the VM profile is fresh/signed-out, so the app presents its
signed-out state; it never created an `ArcBrowser`. This is consistent with the
inventory's gate ("Keychain item lost or unreadable -> session cleanup ->
signed-out UI"). The stronger confirmation the inventory describes (populate a
real session, then make the Keychain item unreadable and watch the cleanup)
was not performed because it requires signing in, which is out of scope. The
observed hard local dependency is encryption/profile load (section 1), which
gates startup before the auth check is reached.

## 6. Still open (after the boot pass)

Superseded by section 7, which used a live signed-in browser. Items that are
still open are listed in 7.14.

## 7. Live-session boundary trace (2026-10-24, keep-alive copy)

Observed at runtime 2026-10-24 by the Trace agent in the test VM, on a
re-signed copy of Arc 1.170.0 with an injected keep-alive layer (vendor
network services stubbed, debug logging on) and a synthetic signed-in profile. The app was signed in, opened browser
windows and loaded pages from a local test site
(`tools/trace/testsite/`, served on `127.0.0.1:8765`) and a local unpacked
MV3 test extension (`tools/trace/testext/`, loaded with `--load-extension`).

### 7.1 Method

- `tools/trace/arcprobe.m` is injected with `DYLD_INSERT_LIBRARIES`. From
  Obj-C metadata only, it lists every method IMP of every class in the
  ArcCore image, every Arc*/Cr* protocol, and the app-side IMPs of app classes
  that conform to those protocols, and hands the list to lldb. It also logs
  KVO registration and delivery on ArcCore objects (by adding
  `addObserver:...`, `willChangeValueForKey:`, `didChangeValueForKey:`
  overrides to ArcCore root classes and wrapping the app observer's
  `observeValueForKeyPath:...`), and drives the UI (menu items, synthetic key
  events, GURL Apple Events, window capture) through a command file.
- `tools/trace/session_trace.py` sets address breakpoints on those IMPs
  (1,428 ArcCore methods of `Arc*` classes, 269 app callback methods) and logs
  each crossing: selector (read from `x1`), receiver class, argument classes
  and values (lldb data formatters; `arcprobe_describe` for ArcCore value
  objects), return value at the caller's return address, thread, and the
  caller image. ArcCore methods are logged only when the caller is outside
  ArcCore. Blocks crossing the boundary get a breakpoint on their invoke
  pointer; the call is attributed by the block's captured words and marked
  synchronous if the owning method is still on the stack. Registration calls
  (`set*Delegate:`, `add*Observer:`, `set*Handler:`) record the argument's
  retain count and Obj-C weak-reference bit before and after the call.
- Scenarios: `tools/trace/scenario.sh` (`all`, `urls`, `layout`), driven by
  `tools/trace/drive.sh`; `tools/trace/session.sh` launches the session;
  `tools/trace/summarize.py` reduces the logs. Raw logs are kept outside the spec.
- Sessions: s4 (first launch: command bar navigation, reload, stop, find,
  zoom, DevTools, Little Arc, window close, quit), s5 (relaunch and restore,
  then external URLs, JS navigation, find, download, `window.open` popup, JS
  confirm, permission prompt, extension `chrome.tabs.create` and
  `chrome.windows.create`, DevTools, tab archive and restore, quit), s6
  (relaunch, split view and Spaces).

Caveats that matter when reading the data:

- **ArcCore folds identical methods.** Many trivial getters share one IMP
  (identical code folding), so an IMP breakpoint is not a selector. Session s4
  labelled some getter calls by the first selector sharing the IMP; s5 and s6
  read the real selector from `x1`. Only s5/s6 data is used for per-selector
  statements below unless stated.
- **Swift block thunks are shared.** All Swift closures of one block type
  share a single invoke function, so block attribution uses captured context
  words. Engine-created blocks with C++ captures can change those words when
  the app copies them; a few engine-block invocations (permission completion)
  were therefore not attributed.
- Breakpoints stop the process on every crossing, so the browser ran 10 to 50
  times slower than normal. Ordering is reliable; timing is not.
- Arguments past the sixth (stack-passed) were not decoded.

### 7.2 Threading (open question 20)

Every logged crossing in both directions ran on the main thread
(`CrBrowserMain`), including every delegate callback, every completion block
and every KVO notification on `ArcWebContents`, with two exceptions, both
app-initiated from a Swift concurrency thread
(`com.apple.root.user-initiated-qos.cooperative`):

- `-[ArcBrowserApplication tracingController]`
- `-[ArcTracingController setDelegate:]`

So the replacement must tolerate these two calls off the main thread (return
the same controller object; store the delegate thread-safely). No other
off-main crossing was seen.

### 7.3 Startup and delegate ordering (open questions 1, 2, 6)

Order of first occurrence on relaunch (s5), main thread throughout:

```
ArcBrowserApplicationConfiguration init:argv:...        argc=6, argv = NSArray of 6 strings,
                                                         profilePath = Application Support/Arc,
                                                         applicationID = 0, isProduction = YES,
                                                         sessionRestorationPolicy = 0
ArcBrowserApplication init:                             arg = ADK.ADKApplication (the delegate)
ArcBrowserApplication setNotificationCenter:            arg = ADK.ADKApplication
ArcBrowserApplication setHistogramSamplesDelegate:
ArcBrowserApplication initialize:                       arg = ArcBrowserApplicationConfiguration -> 0
+ArcPerformanceController setArcPerformanceObserver:
ArcBrowserApplication disableAccessibility
ArcBrowserApplication setFeatureEnabled:enabled:        (startup toggle, see section 3)
ArcBrowserApplication isEncryptionAvailable
ArcBrowserApplication getNonDefaultFlags:               completion fires later with an empty NSArray
ArcBrowserApplication setAccessibilityObserver:
ArcBrowserApplication run                               never returns
  ... (everything below runs inside run)
  availableBrowserContextAttributes, setOnWebContentsCloseDebugLogCallback: (nil block),
  setStringFeatureValue:value: (feature 27, @"")
  getBrowserContext:@"Default" type:0 -> ArcBrowserContext
  ArcBrowserContext setDelegate:, preferences addObserver:, history setDelegate:,
  downloads setDelegate:
  <- didInitializeBrowserProcess
  <- browserContextPreferencesDidUpdateSearchEngines:
  <- didReceiveGPUInfoUpdate: (NO)
  <- didConnectToNetworkProcess
  <- browserContext:downloadManagerInitializedWithItems: (empty NSArray)
  tracingController / ArcTracingController setDelegate:   (off main thread, see 7.2)
  createBrowser:withDelegate:forWindow: -> ArcBrowser
  ArcBrowser type (0), setDelegate:, sidePanel setDelegate:, setWindow:, setWindowIdentifier:,
  ArcBrowserContext extensions setDelegate:, listExtensions
```

Corrections to the static spec:

- **`init:` and `initialize:` arguments are the other way round.** `init:`
  receives the `ArcBrowserApplicationDelegate` (`ADK.ADKApplication`, which is
  also the `ArcNotificationCenter`); `initialize:` receives the
  `ArcBrowserApplicationConfiguration`.
- `argc`/`argv` are the process's own argument vector, unchanged (6 = the
  executable plus the 5 switches this session passed).
- The app looks up the profile with `getBrowserContext:type:` and installs
  the context delegates **before** `didInitializeBrowserProcess` arrives, so
  `getBrowserContext:@"Default" type:0` must succeed as soon as `run` has
  started the engine.
- `didQuitRunLoop` was never delivered (see 7.10).

### 7.4 KVO on `ArcWebContents` (open question 7)

The app registers 26 key paths per `ArcWebContents`, each with
`NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial`, through
Swift `NSKeyValueObservation` (Foundation's helper observer), right after the
web contents is created:

`title`, `url`, `isLoading`, `loadProgress`, `canGoBack`, `canGoForward`,
`favicon`, `backForwardList`, `undoableFieldActive`,
`freeformTextFieldActive`, `passwordTextFieldActive`, `tabTraits`, `state`,
`zoomLevel`, `themeColor`, `selectedText`, `isReadyToDisplay`,
`pendingRenderFrameViewportSize`, `navigationID`, `hadFormOrUserEdits`,
`hasDirtyTextField`, `rootBackgroundColor`, `inputEvent`,
`blockedResourceCount`, `visibility`, `hasFocus`.

So `title`, `url`, `selectedText` and `inputEvent` are KVO-observed too (the
static spec did not mark them). No KVO registration on any other ArcCore class
was seen. All registrations are removed (`removeObserver:forKeyPath:`) when
the app drops the tab.

Change delivery: the engine updates these properties through their public
Obj-C setters (`setIsLoading:`, `setCanGoBack:`, `setLoadProgress:`,
`setNavigationID:`, `setVisibility:`, `setState:`, `setHasFocus:`,
`setIsReadyToDisplay:`, `setBackForwardList:`, ...), which the KVO subclass
turns into notifications (the setters were entered from Foundation's KVO
setter wrappers). Every notification arrived on the main thread. The engine
does not suppress no-op changes: `canGoBack`/`canGoForward` were notified on
every navigation step even while staying NO, and `backForwardList` is a new
`ArcBackForwardList` object on every change; `tabTraits` is a new
`NSMutableIndexSet` each time.

Values seen: `loadProgress` 0.0, 0.1, intermediate, 1.0 (double);
`zoomLevel` float 1.0 / 1.1; `navigationID` int incrementing from 0 per
committed navigation; `visibility` 0 (hidden) and 2 (visible);
`state` 0 for live tabs, set to 2 while a tab was being discarded at quit;
`pendingRenderFrameViewportSize` `NSValue(NSSize)` ({0,0} before first frame);
`inputEvent` a JSON `NSString` such as `{"input":{"id":169,"value":"Enter"}}`;
`rootBackgroundColor` an `ArcColor4f` or nil; `themeColor`, `favicon`,
`selectedText`, `title`, `url` nil initially.

### 7.5 Argument and return classes (open questions 2, 3)

| Crossing | Observed |
|---|---|
| `-[ArcBrowserApplication createBrowser:withDelegate:forWindow:]` | (`ArcBrowserContext`, **nil**, **`NSString` window identifier (UUID)**) -> `ArcBrowser`. The delegate is attached afterwards with `setDelegate:`; the third argument is not an `NSWindow`. |
| `-[ArcBrowserApplication createPopupBrowser:withDelegate:]` | (`ArcBrowserContext`, **nil**) -> `ArcBrowser` (type 1). Used for every Little Arc window. Returned **nil** once (during the last Little Arc open of s5). |
| `-[ArcBrowser setWindow:]` | `NSWindow` subclass (`Arc.BrowserWindow` or `Arc.LittleBrowserWindow`, KVO-subclassed). |
| `-[ArcBrowser setWindowIdentifier:]` | `NSString`. Getter returned **nil** on a browser the engine created itself. |
| `-[ArcBrowser createWebContents:]` | `ArcWebContentsConfiguration` -> `ArcWebContents`. Configuration set first with `setForeground:NO`, `setUntracked:NO`, `setInitiallyHidden:YES`, `setForcedViewSize:{0,0}` and NO for the other flags. |
| `-[ArcBrowserApplication getBrowserContext:type:]` | (`NSString` `@"Default"`, 0) -> `ArcBrowserContext`. |
| `-[ArcWebContentsNavigationController load:initiatorOrigin:transition:fromAddressBar:typedWithHttpScheme:]` | (`NSURL`, nil, 1, YES, NO) -> `ArcNavigation`. |
| `-[ArcWebContentsNavigationController load:initiatorOrigin:]` | (`NSURL`, nil). |
| `-[ArcBrowser autocomplete:cursorPosition:preventInlineAutocomplete:startFresh:keyword:error:completion:]` | (`NSString`, int cursor, NO, YES on the first keystroke then NO, `@""`, error out-pointer, completion on the stack) -> YES. |
| `-[ArcWebContents executeJavascript:reason:completion:]` | (`NSString` script, `NSString` reason, block) -> completion `(NSString *result, BOOL)` with `@"null"`, YES, asynchronously. |
| `-[ArcWebContents find:forward:matchCase:findMatch:completion:]` | (`NSString`, YES, NO, YES, block). Called once per keystroke; the empty string is also sent. Completion gets `ArcFindResult` (`numMatches`, `activeMatchOrdinal`; -1 before any match). |
| `-[ArcBrowserContext favicon:completion:]` | (`NSURL`, block) -> completion with `NSImage` or **nil**. |
| `-[ArcBrowserContext getContentSettingForOrigin:withContentSettingType:]` | (`NSURL`, 29) -> `ArcSiteSettingInfo` (`permissionType` 28, `siteSetting` 0). |
| `-[ArcBrowserApplication loadUrl:withDelegate:]` | (`ArcURLLoadConfiguration`, app delegate object) -> `ArcURLLoadCancellationToken`. Delegate receives `didReceiveHeaders:withFinalURL:withCode:withHeaders:` (`NSString` request id, `NSString` URL, 200, `NSDictionary`), `didReceiveData:withData:` (`NSData`), `didFinish:`, or `didFail:withError:` (-15 when the keep-alive patch blocks the host). |
| `-[ArcBrowserApplication setOnWebContentsCloseDebugLogCallback:]` | **nil** block. |
| `-[ArcBrowserApplication setExcludedDomains:]` | empty Swift array (bridged `NSArray`). |
| `-[ArcWebContents nativeView]` | `WebContentsHostView` (an ArcCore `NSView` subclass). |
| `-[ArcWebContents errorStatus]` | nil for every successful load. |
| `-[ArcWebContents emitFreezingVote:]` | 0 or 1 -> `ArcFreezingVoteToken`; the app later calls `clearVote` on each token. |
| `-[ArcWebContentsMediaSession getMediaContentTypes:]` | NULL out-pointer -> empty `NSIndexSet`. |
| `ArcDownloadItem` getters | `id` `NSString` UUID, `sourceURL` and `targetPath` **`NSString`** (not `NSURL`; `targetPath` is `@""` until the name is chosen), `completedBytes`/`totalBytes` integers, `currentSpeed` 0, `remainingTimeInSeconds` -1 when unknown, `startTime` `NSDate`, `webContents` `ArcWebContents`. |
| `ArcExtensionInfo` getters | `id` `NSString`, `name`, `url` `NSURL` (`chrome-extension://<id>/`), `permissions` `NSArray`, `icon` `NSImage`, `version` `NSString`, `enabled`/`hasAction`/`fromWebstore` BOOL. |
| `ArcExtensionToolbarAction` getters | `id`, `accessibleName`/`tooltipText` (`"Probe\nHas access to this site"` once a matching page is open), `icon` `NSImage`, `enabled` BOOL, `pinnedPosition` **nil** (`NSNumber`). |

### 7.6 Callback arguments and completion blocks (open question 8)

| Callback (engine -> app) | Arguments observed | Completion |
|---|---|---|
| `didReceiveGPUInfoUpdate:` | NO | - |
| `didCreateNewBrowser:` | `ArcBrowser` (type 2) when the extension called `chrome.windows.create` | - |
| `didCloseBrowser:forBrowserContextID:ofType:withRestorationSessionID:` | `NSString` window identifier (UUID), `ArcBrowserContextID` (`directoryBasename` `Default`, `isIncognito` NO), type 0/1/2, restoration session id **nil** in every case | - |
| `browser:didCreateNewWebContents:isActive:` | engine-created tab (`chrome.tabs.create`), `isActive` YES | - |
| `browser:extensionGroupIdForTabWithSessionId:` | `ArcBrowser`, session id integer -> app returns -1 | synchronous return |
| `browser:didUpdateExtensionToolbarAction(s):` | `ArcExtensionToolbarAction` / `NSArray` | - |
| `webContents:decidePolicyForNavigationAction:` | `ArcNavigationAction` (`url`, `navigationType`, `navigationDisposition`) | synchronous `NSInteger` return: 2 for the opener's `window.open` (type 4, disposition 6), 1 for the popup's own first navigation (type 0, disposition 1) |
| `webContents:didCreateNewWebContent:targetURL:disposition:` | opener `ArcWebContents`, new `ArcWebContents`, `NSURL`, disposition 2 | - |
| `webContents:willRunJavaScriptConfirmPanel:withMessage:completion:` | `NSString` title (`"127.0.0.1:8765 says"`), `NSString` message | `void (^)(BOOL)`, called later (asynchronously, after the user answered) with YES |
| `webContentsWillCloseJavaScriptPanel:` | after the panel completion | - |
| `webContents:willAskForPermission:withRequests:withQuietUIReason:completion:` | `ArcDisplayNameOrOrigin` (`nameOrOrigin` origin string, `isOrigin` YES), `NSArray` of 1 `ArcPermissionRequest` (`type` 16, `originUrl` `NSString`), quiet reason 0 | `void (^)(NSUInteger)`; the call was not captured (see 7.1) |
| `browserContext:onDeterminingFilename:defaultFilename:completionTimeout:completion:` | `ArcDownloadItem`, `NSString` `@"file.bin"`, 15.0 | `void (^)(NSString *)` called **synchronously** inside the callback with `@"file.bin"` |
| `browserContext:onDownloadCreated:` / `onDownloadUpdated:` | `ArcDownloadItem`; `currentState` 1 (in progress) then 2 (complete). A different wrapper object can arrive for the same download (key by `id`). | - |
| `webContentsDevTools:displayAs:` / `webContentsDevToolsDidClose:` | `ArcWebContentsDevTools`, display style 3 | - |
| `webContentsClosingImminent:withSessionID:` then `webContents:didCloseWithSessionID:` then `webContentsPiPControllerDestroyed:` | the same `ArcWebContents`; the first carries the tab's real `ArcSessionID`, **the second carries an invalid `ArcSessionID` (`identifier` -1)** when nothing is restorable; for an archived (restorable) tab it carries a new positive restore id (12.1) | - |
| `webContents:thumbnailReady:` | `NSImage` | - |
| `webContents:didChangeVisibleSecurityState:` | `ArcSecureContext` (`state` 0 for http, 1 seen after load) | - |
| `webContents:didChangeMediaSessionState:` / `didChangeCameraState:` / `didChangeMicrophoneState:` | integers 3 / 0 / 0 on a plain page | - |

App -> engine blocks: every completion the app passed was invoked
asynchronously (never while the method was still on the stack) and on the
main thread: `getNonDefaultFlags:` (`NSArray`), `availableImportSourceProfiles:`
(`NSArray`), `ArcImportSourceProfile
availableExtensions:` (`NSArray`), `getTopSitesFromHistory:` (`NSArray`),
`favicon:completion:` (`NSImage` or nil), `ArcImage
decodeFromData:scale:completion:` (`ArcImageRep`), `executeJavascript:...`,
`find:...` (once per request), `tryToCloseSkipBeforeUnloadHandlers:callback:`
(`NSInteger` 0), `tryToTerminate:` (`NSUInteger` 1).

### 7.7 Navigation lifecycle (open question 2)

For each committed load the order was:

```
<- webContents:didChangeStatusText:
<- webContents:didStartProvisionalNavigation: (ArcNavigation with url)
<- (new renderer only) didChangeMediaSessionState:, didChangeCameraState:,
   didChangeMicrophoneState:, didChangeAvailableMediaActions:, webContentsRenderViewReady:
<- browser:extensionGroupIdForTabWithSessionId:
<- webContents:didChangeVisibleSecurityState:
<- browser:didUpdateExtensionToolbarAction:
<- webContents:didCommitNavigation:
<- webContents:didFinishNavigation:
<- webContents:didDetermineSourceLanguage:isTranslateEnabled:targetLanguage:isTranslationPending:
<- webContents:thumbnailReady:
```

with KVO on `isLoading` (YES), `loadProgress` (0.1 ... 1.0), `url`, `title`,
`navigationID`, `canGoBack`/`canGoForward`, `backForwardList`, `favicon` and
`isLoading` (NO) interleaved. A JavaScript `location.href` change produced the
same sequence. Reload went through `-[ArcWebContentsNavigationController
reload]` and produced the same sequence without a new renderer.
`didFailProvisionalNavigation:` and in-page navigation callbacks were not
exercised.

### 7.8 Tab and web contents lifetime (open question 11)

- Wrapper identity: every callback for a given tab passed the same
  `ArcWebContents` pointer as `createWebContents:` returned, so wrappers are
  unique per underlying web contents (pointer identity, not just `isEqual:`).
  Three `ArcWebContents` were never returned by `createWebContents:`: the
  `window.open` child and the `chrome.tabs.create` tab (both first seen in
  callbacks) and the DevTools front end (returned by `devTools.webContents`).
- `ArcSessionID` objects are not unique: a new object is passed each time for
  the same id. `-[ArcSessionID hash]` equals `identifier`; an invalid id has
  `identifier` -1 (hash 0xffffffffffffffff).
- After `webContents:didCloseWithSessionID:` the app still messages the closed
  `ArcWebContents` 3 to 9 seconds later (`navigationController`,
  `thumbnailsGenerator`, then `removeObserver:` on each and KVO
  `removeObserver:forKeyPath:` for all 26 paths). These getters must keep
  returning the same objects after close; the wrapper must stay valid while
  the app holds it.
- `ArcDownloadItem` wrappers are not unique per download (different objects
  for created/updated); the app keys them by `id`.

### 7.9 Browser windows: main window, Little Arc, engine-created windows

- `ArcBrowser.type` values: **0** for a normal window (`createBrowser:`),
  **1** for a Little Arc window (`createPopupBrowser:`), **2** for a window
  the engine created itself (extension `chrome.windows.create` popup,
  announced with `didCreateNewBrowser:`). This also gives the observed
  `ArcBrowserType` values in `didCloseBrowser:...ofType:`.
- External URLs (GURL Apple Event, the path `open <url>` takes) always create
  a Little Arc window: `createPopupBrowser:withDelegate:`, `type`,
  `setDelegate:`, `sidePanel setDelegate:`, `setWindow:`,
  `setWindowIdentifier:`, then `createWebContents:` and a load.
- Closing a window: `-[ArcBrowser tryToCloseSkipBeforeUnloadHandlers:NO
  callback:]`, then `didCloseBrowser:forBrowserContextID:ofType:withRestorationSessionID:`
  (restoration id nil), then `webContentsClosingImminent:` /
  `didCloseWithSessionID:` / `webContentsPiPControllerDestroyed:` for each tab,
  then the callback block with 0.
- `window.open` with popup blocking disabled reached the app as
  `decidePolicyForNavigationAction:` (returned 2) followed by
  `didCreateNewWebContent:targetURL:disposition:` with disposition 2; the app
  places the new contents itself.
- DevTools: `-[ArcWebContentsDevTools open]`, then
  `webContentsDevTools:displayAs:` (3, docked), `devTools.webContents` returns
  the front-end `ArcWebContents`; `close` is followed by
  `webContentsDevToolsDidClose:`.

### 7.10 Termination (open question 4, `ArcTerminateDecision`)

Quit (menu "Quit Arc", then the app's own confirmation sheet):
`-[ArcBrowserApplication tryToTerminate:]` returns **2**, then its block is
called asynchronously with **1**, and the process exits with status 0 shortly
after the app logs "Will terminate". The values match
`NSApplicationTerminateReply` (`NSTerminateCancel` 0, `NSTerminateNow` 1,
`NSTerminateLater` 2): return "later", then deliver "now". No
`didCloseBrowser:` for the open windows, no `didQuitRunLoop`, and `run` did
not return before exit. The app clears its freezing votes around quit.
(Correction 2026-10-25: the one `ArcWebContents setState:2` seen in s5
happened about 105 s before `tryToTerminate:`, during the tab-archive step of
the scenario, so it is not part of the termination sequence.) See 9.7 for the
full quit picture.

### 7.11 Session restore (open question 12)

Relaunching after s4 (several tabs, Little Arc windows) and after s5:
`sessionRestorationPolicy` is 0, and the app never called
`restoreBrowser:withSessionID:...`, `restoreWebContentsWithSessionId:`,
`canRestoreWebContentsWithSessionId:` or `restoreForeignTab:`. It recreated
the main window with `createBrowser:` and recreated tabs from its own
persisted JSON with `createWebContents:` plus a normal load; no Little Arc
windows were restored. `ArcSessionID` integers are fresh per launch
(121874xxx, increasing per tab within a run). So, with this profile, Chromium
session restore is not on the startup path; the restore selectors are only
reachable from paths not exercised here (for example reopening a closed
window), and "Restore Last Closed Tab" did not reach ArcCore in these runs.

### 7.12 Delegate and observer retention (open question 11)

For all 24 registrations observed (`setDelegate:` on `ArcBrowserContext`,
`ArcBrowserContextHistory`, `ArcBrowserContextDownloads`,
`ArcBrowserContextExtensions`, `ArcBrowser`, `ArcBrowserSidePanel`,
`ArcWebContentsDevTools`, `ArcWebContentsMediaSession`,
`ArcWebContentsBoostIDE`, `ArcTracingController`; `setUIDelegate:`,
`setNavigationDelegate:`, `setTopBandColorDelegate:` on `ArcWebContents`;
`addObserver:` on `ArcBrowserContextPreferences`,
`ArcWebContentsNavigationController`, `ArcWebContentsThumbnailsGenerator`;
`setNotificationCenter:`, `setHistogramSamplesDelegate:`,
`setAccessibilityObserver:`, `+setArcPerformanceObserver:`,
`+setArcCrashKeysObserver:`), the argument's retain count was unchanged by the
call and its Obj-C weak-reference bit stayed 0. So ArcCore holds delegates and
observers **unretained and not as zeroing weak references** (a raw pointer
behind a C++ bridge). The app keeps them alive and unregisters explicitly
(`removeObserver:` on navigation controller and thumbnails generator at tab
close). A replacement may use zeroing weak references for safety; it must not
retain them strongly if it wants identical lifetimes. One object (`ADK.WebContentChromium`)
is the UI, navigation, top-band-color, DevTools, media-session and Boost IDE
delegate and the navigation/thumbnail observer of the same tab.

### 7.13 Enum and integer values seen crossing

| Value | Where |
|---|---|
| `ArcBrowserType` 0 / 1 / 2 | normal window / Little Arc (`createPopupBrowser:`) / engine-created window; `getBrowserContext:type:0` for the regular profile |
| `ArcTerminateDecision` 2 then 1 | `tryToTerminate:` return, then block (see 7.10) |
| `ArcSessionRestorationPolicy` 0 | configuration |
| `ArcWebContentsVisibility` 0, 2 | hidden, visible |
| `ArcWebContentsState` 0, 2 | live; set to 2 on tabs being discarded at quit |
| `ArcDevToolsDisplayStyle` 3 | docked DevTools |
| `ArcPermissionRequestType` 16 | notifications prompt from a page that asks for geolocation, then notifications (geolocation did not prompt; see 10.6) |
| `ArcContentSettingsType` 29 | `getContentSettingForOrigin:withContentSettingType:` (result `permissionType` 28, `siteSetting` 0) |
| `ArcFeature` 27 | `setStringFeatureValue:value:` with `@""` |
| `ArcFreezingVoteType` 0, 1 | `emitFreezingVote:` |
| `ArcDownloadItem.currentState` 1, 2 | in progress, complete |
| `ArcSecureContext.state` 0, 1 | |
| navigation `transition` 1 with `fromAddressBar` YES | address-bar load |
| `ArcNavigationAction.navigationType` 4 / 0, `navigationDisposition` 6 / 1 | `window.open` / popup's first load |
| `decidePolicyForNavigationAction:` returns 2 / 1 | same two actions |
| `didCreateNewWebContent:...disposition:` 2 | `window.open` popup |
| URL loader failure code -15 | blocked request |

### 7.14 Not reached in these sessions

- `addBookmarkModelObserver:`, `setGestureHandler:forGestures:` and
  `-[ArcMenuItemModel setDelegate:]` (hidden observer protocols, open question
  10): no scenario here called them.
- `restoreBrowser:...` and the other restore selectors (see 7.11).
- The permission completion value (`ArcPermissionResponseType`): the
  engine-created block's invocation was not attributed.
- `didQuitRunLoop`, `didReceiveGPUCrashNotification:withFallbackCount:`,
  `webContentsProcessGone:`, fullscreen, external protocol, context menus.
- Split view and Space switching: see section 8.

## 8. Split view and Spaces (session s6, not exercised)

Session s6 relaunched the app (again no Little Arc windows were restored and
no restore selector was called, confirming 7.11) and tried "Add Split View",
"New Space…", "Next Space" and "Previous Space" through the menu. Under the
tracer the app had no key window (`-[NSApp keyWindow]` nil; the process is
launched by lldb from an SSH session and does not become the active app), so
AppKit reported these items disabled and nothing reached ArcCore. Space
switching and split view are therefore still unobserved; repeating them needs
a launch through LaunchServices followed by `lldb --attach`, or a login-session
helper that activates the app.

## 9. Answers to implementation questions (2026-10-25)

Sources: the official Arc 1.170.0 (89123) release image, read-only (the app
binary and the framework's string table; app-side call sites only, no ArcCore
code read); the s4/s5 boundary traces above; process listings of the helpers
taken during the keep-alive leak checks; the attributes (not the secret) of
the Keychain item an installed stock Arc uses; and the on-disk state of a
stock Arc 1.169.0 user-data-dir after a normal quit. Question numbers refer to
open-questions.md, "Implementation questions (handoff v1)".

### 9.1 Safe Storage Keychain item (Q1)

- The stock app's item is a generic password in the user's **login keychain**
  (file-based keychain, not the data-protection keychain): service
  **`Arc Safe Storage`**, account **`Arc`**, creator `aapl`, no label,
  comment, description or access group. On the inspected machine it was
  created in January 2024 and has been used unchanged by every version since,
  up to 1.170.0.
- This is Chromium's standard macOS scheme (`"<product> Safe Storage"`,
  account `"<product>"`) with product name `Arc`; the framework's strings
  contain the `%s Safe Storage` pattern. No other Safe Storage item is used
  for cookies or passwords.
- The item's ACL lists the stock app's code signature, so a differently
  signed app gets the macOS "wants to use your confidential information
  stored in "Arc Safe Storage"" prompt (or must be added to the ACL and
  partition list once).
- The key protects more than cookies and passwords: Chromium 156 also
  encrypts the hashes of tracked preferences in `Secure Preferences` with it.
  Running an existing profile with a different key (another item, or
  `--use-mock-keychain`) makes every protected preference look tampered with
  and Chromium resets them on first launch (extensions uninstalled, search
  engine and startup settings lost) and cookies stop decrypting. Observed with
  the keep-alive copy on a real profile, 2026-10-25.

### 9.2 `ArcFeature` values (Q2)

The app's feature-flag bridge (`SharedAppFeature/ADKFeatureFlags.swift`,
`applyValuesToChromium(from:)`) holds a table from app feature-flag keys
(LaunchDarkly keys, cached locally) to `ArcFeature` raw values. The value type
of each flag picks the setter: Bool flags go to `setFeatureEnabled:enabled:`,
string flags to `setStringFeatureValue:value:` (no Int flag is in the table).
The remaining values are set from other app code.

| Raw | Set from | App flag key / source | Setter | Value at startup (s5) |
|---|---|---|---|---|
| 0 | ADK initializer, before `isEncryptionAvailable` | constant | BOOL | NO |
| 2 | flag table | `rename-downloads-using-ai` | BOOL | YES |
| 3 | flag table | `certificate-transparency-enabled` | BOOL | YES |
| 4 | flag table | `skia-graphite-disabled` | BOOL | NO |
| 5 | flag table | `lightweight-accessibility-mode` | BOOL | NO |
| 6 | flag table | `use-session-restoration` | BOOL | NO |
| 7 | flag table | `use-session-restoration-writer` | BOOL | NO |
| 9 | app startup code | computed from other app state, not a flag | BOOL | YES |
| 10 | app startup code | computed from other app state, not a flag | BOOL | NO |
| 11 | flag table | `native-ad-blocker` | BOOL | NO |
| 13 | flag bridge | key not identified | BOOL | NO |
| 15 | flag table | `mac-unified-device-emulation-frame-architecture` | BOOL | NO |
| 17 | flag bridge | key not identified | BOOL | NO |
| 18, 19, 26 | app startup code | constant | BOOL | YES |
| 27 | flag table | `chromium-enabled-features` | string | `@""` |
| 28 | flag table | `chromium-disabled-features` | string | not seen |
| 29 | flag table | `disable-compositor-recycling` | BOOL | NO |

Values 1, 8, 12, 14, 16, 20 to 25 were never sent. `isFeatureEnabled:` was
never called in any trace. Meanings, from the flag names and the app's
behavior (the engine side is not inferred):

- 2: the app names downloads itself. With it YES the engine sent
  `browserContext:onDeterminingFilename:...` for every download and used the
  name the app returned (7.6).
- 3: Certificate Transparency enforcement on.
- 4: YES would disable Skia Graphite (fall back to the older rasterizer).
- 5: a reduced accessibility mode.
- 6, 7: Chromium-side session restore (read, write). NO in all runs, which
  matches the app restoring tabs itself and never calling the restore
  selectors (7.11).
- 11: an engine-side ad blocker (the app also pushes lists with
  `setBlockLists:`).
- 15: an alternative DevTools device-emulation frame layout.
- 27, 28: lists of Chromium feature names to enable or disable, in the form of
  `--enable-features` / `--disable-features`. The app also keeps
  `chromiumEnabledFeatures` / `chromiumDisabledFeatures` in its user defaults
  (one stock profile had `chromiumDisabledFeatures = "CATransactionV2"`).
- 29: YES would stop compositors being recycled across tab switches.

### 9.3 Configuration fields (Q3)

From the single app call site of
`init:argv:profilePath:applicationID:isProduction:sessionRestorationPolicy:shouldLoadAllProfilesAtStartup:quitRunLoopOnTermination:userDefaultsSuiteName:`
and the traces:

- `applicationID`: passed through from the ADK initializer. 0 in every run.
  Every helper process carried `--bcny-app-id=0`, which the app's argv did not
  contain, so the engine puts `--bcny-app-id=<applicationID>` on its own
  command line and Chromium copies it to the children. No other effect was
  observed.
- `isProduction`: a constant YES at the call site. No observable effect.
- `sessionRestorationPolicy`: passed through from the ADK initializer; 0 in
  every run. No other value was observed and no app path that produces one was
  found.
- `shouldLoadAllProfilesAtStartup`, `quitRunLoopOnTermination`: the two Bools
  of one options parameter of the ADK initializer. They are passed on the
  stack and the tracer did not decode them, so their values are not known
  (see open-questions.md for the experiment).
- `userDefaultsSuiteName`: **nil in Arc**. The shared app code builds a name
  only when the app identifies itself as Dia (bundle id
  `company.thebrowser.dia`) and was started with `--user-data-dir`; the name
  is then `com.dia.instance.` plus a suffix derived from that path. With nil,
  the only defaults domain in play is the app's standard one
  (`company.thebrowser.Browser`). A stock 1.169.0 domain held no key that only
  the engine references. Keys referenced by both the app and the engine's
  strings are `NSAppSleepDisabled`, `appearance`, `chromiumDisabledFeatures`,
  `chromiumEnabledFeatures`, `useMetalByDefault`,
  `enableCertificateTransparency`, `disableSkiaGraphite`,
  `disableCompositorRecycling`, `useChromiumAutoPiP`,
  `useChromiumAutoPiPForGMeetOnly`, `macCoalescedResizing`,
  `enablePageContentExtraction`, `autoPictureInPictureOnWindowOccluded`,
  `backForwardCacheEnabled`. Which of these the engine actually reads is not
  established.

### 9.4 `type` for browser contexts (Q4)

The app's profile wrapper passes `type` as `isIncognito ? 1 : 0` to
`getBrowserContext:type:` (the parameter is the app's own `isIncognito` Bool
for that lookup). `loadBrowserContext:type:completion:` and
`createBrowserContext:isHidden:type:completion:error:` are called with a
constant 0 at four of six sites and a passed-through value at the other two.
The app also has an off-the-record context of its hidden profile
(`incognitoBrowserContextInHiddenProfile`, "Hidden profile incognito should
never have preexisting cookies"). So for contexts 0 is the regular profile and
1 is that profile's off-the-record (incognito) context;
`ArcBrowserContextID.isIncognito` is YES for it. This numbering differs from
`ArcBrowser.type` (1 = Little Arc). Only 0 was observed at runtime.

### 9.5 `didReceiveGPUInfoUpdate:` (Q5)

The app's implementation (`ADK.ADKApplication`) is empty: it returns without
reading the argument. Delivered once per launch with NO in s4 and s5, after
`didInitializeBrowserProcess` and before `didConnectToNetworkProcess`. Any
value and any number of deliveries are safe; the name suggests Chromium's GPU
info update notification. `didQuitRunLoop` is also an empty method in the
app.

### 9.6 Engine command line (Q6)

Command lines of the helpers in eight leak-check launches (GPU, network
service and storage service processes; no renderer was running at capture
time). App argv: `--use-mock-keychain --disable-software-updater
--host-resolver-rules=...` only.

```
Browser Helper --type=gpu-process --gpu-recent-crash-count=0
  --user-data-dir=<home>/Library/Application Support/Arc/User Data --bcny-app-id=0
  --gpu-preferences=... --shared-files --metrics-shmem-handle=... --field-trial-handle=...
  --variations-seed-version --pseudonymization-salt-handle=... --trace-process-track-uuid=...
  --seatbelt-client=...
Browser Helper --type=utility --utility-sub-type=network.mojom.NetworkService --lang=en-US
  --service-sandbox-type=network --host-resolver-rules=... --user-data-dir=... --bcny-app-id=0 ...
Browser Helper --type=utility --utility-sub-type=storage.mojom.StorageService --lang=en-US
  --service-sandbox-type=service --host-resolver-rules=... --user-data-dir=... --bcny-app-id=0 ...
```

- Present in the children but not in the app's argv: `--user-data-dir=<profilePath>/User Data`
  and `--bcny-app-id=<applicationID>`. Everything else is standard Chromium
  child plumbing or a switch the app passed.
- All three ran from the plain `Browser Helper.app` (also the GPU process);
  no Aperitif helper was launched.
- Browser-only switches such as `--no-startup-window` or `--no-first-run` are
  not copied to children, so this listing cannot show them.
- Chromium's first-run state does exist in stock data: a stock user-data-dir
  holds a 0-byte `First Run` sentinel (only the framework references that
  name, not the app) and `Last Version`. Stock Arc never shows Chromium
  first-run UI or a Chromium startup window.
- The framework's strings also contain these Arc-specific switch names, with
  meaning not determined: `bcny-app-id`, `cpu-usage-reporting-threshold`,
  `custom-boost-ide`, `use-software-video-decoders`, `override-import-paths`,
  `override-keychain-password`, `import-from-browser-type`.

### 9.7 Termination (Q7)

- Sequence (s4, s5): the app's quit confirmation, then `tryToTerminate:`
  returns 2 (later) and calls the block asynchronously with 1 (now), about 50
  ms later under the tracer (the tracer slows everything 10 to 50 times). No
  engine-to-app callback came after that: no `didCloseBrowser:`, no
  `webContents...didCloseWithSessionID:`, no `didQuitRunLoop`.
- After the block the app kept calling the engine on the main thread for the
  rest of the process lifetime (about 30 s under the tracer):
  `availableBrowserContextAttributes` and its getters every few seconds,
  `navigationController` / `thumbnailsGenerator` / `removeObserver:` on a
  closed tab, and `clearVote` on freezing tokens. The engine must stay usable
  until the process exits.
- The process then exited with status 0 through AppKit's normal termination
  (the app logs "Will terminate"); `run` was still on the stack.
- Chromium did shut down cleanly in stock Arc: a stock 1.169.0 user-data-dir
  after a normal quit had `Local State`
  `user_experience_metrics.stability.exited_cleanly = true` and
  `profile.exit_type = "Normal"` in each of its three profiles' `Preferences`,
  with `Local State` and all three `Preferences` files written in the same
  second. So by the time the process exits, the stock engine has committed
  Local State and profile preferences and marked the exit clean. Whether that
  happens before the block is called or afterwards (for example from AppKit's
  will-terminate notification) was not observed.
- beforeunload handlers at quit were not exercised (no test page had one).
- `quitRunLoopOnTermination`: its value is unknown (9.3). In every observed
  run `run` never returned and `didQuitRunLoop` never came, and the app's
  `didQuitRunLoop` does nothing, so returning from `run` is not something the
  app needs.

## 10. Answers to implementation questions, second batch (2026-10-25)

Sources: the official Arc 1.170.0 (89123) release image, read-only (app-side
call sites, Swift switch tables, app strings and protocol metadata; no
engine code read); the s4/s5 boundary traces and the stock runs of
integration report 001; the on-disk state of a stock user-data-dir last run by
stock 1.170.0; public Chromium 156.0.8078.48 source for what Chromium values
mean. Question numbers refer to open-questions.md, "Implementation questions
(handoff v2)". Scripts: `tools/re/q-handoff2/`.

### 10.1 Chromium-facing feature settings (Q8)

Sources: the on-disk state of a stock user-data-dir last run by stock
1.170.0 (the same profile was also checked after 1.169.0 and after the stock
1.170.0 engine in the keep-alive copy), and the defaults key names both
binaries use. Chromium writes a
`ChromeFeatureState` file into the user-data-dir with the running session's
feature overrides (upstream `app_mode_common.h` `kFeatureStateFileName`, used
by app shims), so it shows what the stock engine applied at startup.

- The engine reads the Chromium-facing settings from the app's standard user
  defaults domain while it builds Chromium's `FeatureList`, not from the
  `ArcFeature` setters. Defaults keys involved (names shared by app and
  engine):
  `chromiumEnabledFeatures`, `chromiumDisabledFeatures`, `disableSkiaGraphite`,
  `disableCompositorRecycling`, `backForwardCacheEnabled`,
  `disableBackForwardCache`, `enableCertificateTransparency`,
  `useMetalByDefault`, `useChromiumAutoPiP`, `useChromiumAutoPiPForGMeetOnly`,
  `macCoalescedResizing`, `enablePageContentExtraction`,
  `enableTopBandColorSampling`, `enableDetailedUserActivityEvents`,
  `homeSurfaceExtensionEnabled`, `autoPictureInPictureOnWindowOccluded`.
- Observed effect: the profile's defaults had `chromiumDisabledFeatures` =
  `"CATransactionV2"` (an `NSString`; no array form seen), and in the same
  session `ArcFeature` 27 was `@""` and 28 was not sent. The stock session's
  feature state disabled `CATransactionV2` through a forced field trial
  `ArcFeatureOverrideStudy_CATransactionV2` with group `Disable`. So each
  listed feature becomes a one-group field trial named
  `ArcFeatureOverrideStudy_<Feature>`, group `Enable` or `Disable`, associated
  with the feature override (visible in `chrome://version` variations and
  `--force-fieldtrials`). A plain `--enable-features` / `--disable-features`
  entry has the same effect on the feature itself.
- `BackForwardCache` was disabled the same way
  (`ArcFeatureOverrideStudy_BackForwardCache/Disable`) in every stock session
  examined, although neither `backForwardCacheEnabled` nor
  `disableBackForwardCache` was set in the defaults. So stock disables the
  back/forward cache unless `backForwardCacheEnabled` is YES (the exact rule
  for the two keys is not observed).
- No evidence that the engine persists values given to `ArcFeature` setters:
  nothing engine-written held them, and the cached flag store had no
  `chromium-disabled-features` flag while the defaults value existed. Values
  set through `setStringFeatureValue:` for 27/28 after `initialize:` did not
  show in that session's feature state.
- `disableSkiaGraphite`, `disableCompositorRecycling`: BOOL defaults keys read
  by the engine (names only; not set in any stock domain examined).

### 10.2 Stock feature state and the keyword database (Q9)

Stock Chromium-side feature overrides, identical in sessions of 1.169.0
(Chromium 155) and 1.170.0 (156) on the same profile:

- Disabled: `AutofillServerCommunication`, `BackForwardCache` (10.1),
  `BrowsingTopics`, `CATransactionV2` (from the user's defaults),
  `ContextualCueingV2`, `ContextualTasks`, `EnforcePrivacySandboxAttestations`,
  `FedCm`, `Glic`, `Indigo`, `LensOverlay`, `LiveCaption`,
  `MacAppCodeSignClone`, `MacAppCodeSignCloneRenameAsBundle`, `MerchantTrust`,
  `NetworkTimeServiceQuerying`, `PageContentCache`, `PageInfoAboutThisSite`,
  `PageInfoAboutThisSiteMoreLangs`, `PreloadMediaEngagementData`,
  `ServiceWorkerAutoPreload`, `TailoredSecurityIntegration`, and the engine's
  own `ArcDisableBluetoothForTests`.
- Enabled: `AnnotatedPageContentExtraction`, `LocationProviderManager` (no
  forced params), `UkmSamplingRate` with param `_default_sampling` =
  `1000000` (trial `UkmSamplingRate`, group `Sampled_NoSeed_Stable`), and
  `CanvasDrawElement`, which came from the user's `chrome://flags` entry
  (`browser.enabled_labs_experiments` = `canvas-draw-element@1`).
- These defaults are attached to trials named after the Chromium source file
  that declares the feature (`autofill_features`, `content_features`,
  `media_switches`, `page_info_features`, ...), each with group `ArcDefault`.
  The trial names are diagnostic only; what matters is the feature state.
- No variations seed is used: `VariationsSeedV2` holds an empty seed, Local
  State has no seed signature or fetch time, and none of Chromium's
  `fieldtrial_testing_config` studies appear (for example no
  `PrepopulatedEnginesMigration`), so stock sessions do not apply Chromium's
  field-trial testing config. A replacement should run with the
  testing config off (`--disable-field-trial-config` in a non-official build).
- Keyword database (`Web Data`, `meta` table) in all three stock profiles
  after 1.170.0: `version` 158, `last_compatible_version` 158,
  `Builtin Keyword Version` **100033** (100032 under 1.169.0),
  `Builtin Keyword Country` 21843 (`US`), `Starter Pack Keyword Version` 13,
  `Is Prepopulated Engines Migration Enabled` **0**. Prepopulated rows:
  ids 1 Google, 3 Bing, 92 DuckDuckGo, 101 Ecosia, 109 Brave, 117 Perplexity;
  starter pack 1 `@bookmarks`, 2 `@history`.
- Consequences with upstream Chromium 156 (from public source): migration
  state 0 matches `PrepopulatedEnginesMigration` and
  `PrepopulatedEnginesShadowVariants` both off (their upstream defaults), so
  a stock profile needs no migration and does not hit the rollback
  `DUMP_WILL_BE_NOTREACHED`. Profiles with migration bits set were not
  written by stock. Upstream's prepopulated data version is 215, below the
  stock 100033, so upstream treats a stock keyword table as newer and leaves
  the prepopulated rows alone (it never "downgrades" them). The stock US list
  has Perplexity (117) beside upstream's five; a replacement only needs it
  for profiles it creates itself.

### 10.3 `executeJavascript:reason:completion:` (Q10)

- `reason` is diagnostic only: the app fills it from the calling source
  file's identifier. It changes nothing observable.
- While a script runs the app holds a freezing vote 1 on the tab and clears it
  in the completion (10.8).
- The app's scripts use only DOM, `window` and `visualViewport` APIs; none
  needs a user gesture.
- Scripts sent to one document must share one persistent world: later
  scripts call functions that earlier scripts defined on `window`.
- Whether that is the page's main world or an isolated world was not
  determined. Running in the main world without a user gesture satisfies
  every script the app sends.

### 10.4 Text-field state (Q11)

From the app's uses of each property:

- `hadFormOrUserEdits`: the page has had form interaction or user edits;
  stays YES until a new document commits.
- `hasDirtyTextField`: some frame has a text field with typed, unsubmitted
  content; goes back to NO when the field is emptied or the form submitted.
  The app uses it to hold off automatic updates ("reported unsaved work").
- `passwordTextFieldActive`: the focused element is an `<input
  type=password>`.
- `undoableFieldActive`: the focused element is editable (undo applies);
  `freeformTextFieldActive`: the focused element accepts free text.

### 10.5 Navigation dispositions and policy (Q12)

These are Arc's own numbering, not `WindowOpenDisposition`. One app
converter handles `ArcNavigationAction.navigationDisposition`, the
`decidePolicyForNavigationAction:` return value and the `disposition` of
`didCreateNewWebContent:...`; it accepts 0 to 11 and stops the app with a
fatal error on 12 or more (Chromium's `NEW_SPLIT_VIEW` is 12).

| Value | Meaning (from the app's mapping; confidence medium-low except 1, 2, 6) |
|---|---|
| 0 | ignore / do not navigate |
| 1 | current tab |
| 2 | new foreground tab |
| 3 | new background tab |
| 4 | picture in picture |
| 5 | new window |
| 6 | popup (`window.open`, also with features) |
| 7 | treated like 3 |
| 8 | incognito |
| 9 | split view (the app turns 1 or 2 into 9 when Option is held) |
| 10 | Little Arc window, without a profile choice (14.2; corrects "special handling") |
| 11 | treated like 3 |

- The policy return is a disposition: with no delegate the app returns the
  action's own disposition; for `window.open` it returned 2 and the engine
  then announced the new contents with disposition 2. So the engine opens the
  navigation with the returned disposition, and 0 means do not navigate.
- `navigationType` must be 0 to 4 (5 or more is a fatal error): 0 link
  (including script `location.href`), 1 form submission, 2 back/forward,
  3 reload, 4 other (including `window.open`). Meanings medium-low; the
  range is high.

### 10.6 Permission request types (Q13)

`ArcPermissionRequestType` is Arc's own enum, 0 to 27; the app asserts
"Unhandled ArcPermissionRequestType" on 28 or more:

0 AR session, 1 camera pan/tilt/zoom, 2 camera, 3 captured surface control,
4 clipboard, 5 top-level storage access, 6 disk quota, 7 file system access,
8 local fonts, 9 geolocation, 10 hand tracking, 11 identity provider,
12 idle detection, 13 microphone, 14 MIDI sysex, 15 multiple downloads,
16 notifications, 17 keyboard lock, 18 pointer lock, 19 protocol handler,
20 sensors, 21 storage access, 22 VR session, 23 web app installation,
24 window management, 25 local network, 26 loopback network, 27 ambient
login.

Correction to 7.6/7.13: the request seen with type 16 was the notifications
prompt; geolocation never prompted in s5. `ArcPermissionResponseType` values
were not found statically.

### 10.7 Secure context state (Q14)

Arc's own enum: 0 none (http, including potentially trustworthy origins
such as `127.0.0.1`; 12 observations), 1 secure (https; 6 observations),
2 insecure. The app asserts "Unknown ADKNative secure context state" on 3 or
more, so Chromium's raw `SecurityLevel` (`SECURE` = 3) must not be passed.
Which Chromium levels map to 2 is inferred (dangerous and warning levels;
medium).

### 10.8 Smaller answers (Q15, Q17, Q18, Q19, Q21)

- Q15: the app never reads `ArcContextMenuElementInfo.inputType` or
  `nodeType`; any value works.
- Q17: vote 1 keeps the tab running (held around script execution, thumbnail
  requests and open DevTools; 11 constant call sites); vote 0 comes from the
  app's freeze/discard policy for hidden tabs and asks for the tab to be
  frozen (medium).
- Q18: `forcedViewSize` `{0,0}` means not forced. Browser tabs set every flag
  NO except `initiallyHidden` YES. The full field set is `foreground`,
  `untracked`, `forceDisplayPDFInline`,
  `transparentBackground`, `disallowDownloads`, `disallowAutoplay`,
  `forceAllowAutoplay`, `disallowContextMenus`, `initiallyMuted`,
  `initiallyHidden`, `forcedViewSize` (`setupForDarkMode` was listed here in error, see 11.2); non-default values come from other
  owners (background content fetches, PDF extraction, Boosts editor,
  extension popups, previews), meanings from names only (low).
- Q19: values are Chromium's media session mojom numbers. State 0 active,
  1 ducking, 2 suspended, 3 inactive (the app clamps to 0..3; a plain page is
  3). Camera state 1 = turned on; microphone state 2 = unmuted. Available
  actions are an index set of `MediaSessionAction` values; the app tests 2
  previous track, 3 next track, 13 toggle microphone, 14 toggle camera. Sent
  once when the engine starts observing a new renderer's media session and
  then on each change, not on every provisional navigation.
- Q21: the app only checks for 0 (closed); any non-zero value means the page
  stayed open.

### 10.9 Context menus (Q16)

The app reads nothing from `ArcMenuModel` items and no URLs from
`ArcContextMenuElementInfo`. Superseded by 12.2 (handoff v4): the app's NO
from `willShowContextMenu:` means "not handled" and the engine then shows
Chromium's native context menu; YES means the app handled it and the engine
shows nothing. The earlier reading here ("YES show it, NO show no menu") was
wrong. `menuWillShow` / `menuWillClose` belong to the app's own-menu path. The tabless UI always answers NO; a
tab answers NO when it has no handler. If item types follow
`ui::MenuModel::ItemType`, a separator is 3, not 2 (the app does not read
them).

### 10.10 DevTools (Q20)

`-[ArcWebContentsDevTools currentPanel:error:]` takes a completion block
(it delivers the panel name asynchronously). The app compares the name with
`console` and `network`, Chromium's DevTools panel ids. The app models dock
sides right, bottom, left and undocked; only 3 (docked right) was observed.
`ArcDevToolsInspectMode` values were not found.

### 10.11 Cookies (Q22)

`ArcCookie.sameSite` is `net::CookieSameSite` + 1: 0 unspecified, 1 none,
2 lax, 3 strict. The app maps `NSHTTPCookie` nil to 0, Lax to 2, Strict to
3, and back 3 to Strict, anything else to Lax; it never produces 1.
`expirationDate` is seconds since 1970, 0 for no expiry. The app does not use
`hostOnly`.

### 10.12 Restore (Q23)

Stock profiles keep Chromium's tab-restore files (`Sessions/Tabs_*`, tab
entries only); a busy profile held exactly 25 entries, Chromium's cap, so
closed tabs are persisted on disk. Whether they restore after a relaunch
through the Arc API was not observed (`ArcSessionID` values are fresh per
launch). `restoreBrowser:...` belongs to the Chromium session-restore path
the app leaves off (`ArcFeature` 6 NO) and was never called. The app asserts
it never receives `didRestoreForeignTab:`, so `restoreForeignTab:` returning
nil is harmless.

### 10.13 Content settings (Q24)

`ArcContentSettingsType` is Arc's own enum, 0 to 36 (other values hit a
Swift unexpected-enum trap): 0 geolocation, 1 a second geolocation entry
(probably geolocation with options; low), 2 camera, 3 camera pan/tilt/zoom,
4 microphone, 5 sensors, 6 notifications, 7 JavaScript, 8 images, 9 popups,
10 window management, 11 ads, 12 background sync, 13 sound, 14 automatic
downloads, 15 MIDI sysex, 16 clipboard, 17 USB, 18 HID, 19 serial, 20 file
system write, 21 local fonts, 22 Bluetooth, 23 Bluetooth scanning, 24 hand
tracking, 25 VR, 26 AR, 27 idle detection, 28 federated identity,
29 automatic picture in picture, 30 captured surface control, 31 automatic
fullscreen, 32 keyboard lock, 33 pointer lock, 34 web app installation,
35 local network, 36 loopback network. The traced query 29 is the app's
auto-PiP check. The app reads `contentSettingsType` and `siteSetting`, never
`permissionType`. `ArcSiteSetting` 0 was seen for "no rule"; the auto-PiP
code special-cases 2. Chromium's `ContentSetting` numbering (1 allow,
2 block, 3 ask) fits but is not confirmed (medium-low).

### 10.14 Favicons (Q25)

Unsettled: the app only calls these through protocol tables, and no
constant was recovered. Chromium 156's `IconType` is no longer a mask
(0 invalid, 1 favicon, 2 touch icon, 3 touch precomposed, 4 web manifest
icon).

### 10.15 Search engines (Q26)

- The app always passes `%s` (all 19 seeded engines and the Google
  fallback). Stock stores `{searchTerms}`.
- URLs returned by the engine are expanded except for the search terms:
  stock `getDefaultSearchEngine` returned
  `https://www.google.com/search?q=%7BsearchTerms%7D&sourceid=chrome&ie=UTF-8`,
  with the other Chromium tokens filled in and the literal `{searchTerms}`
  percent-encoded. The app's placeholder handling recognizes only
  `%7BsearchTerms%7D` and `%s`.
- `status` is Chromium's active status: 0 unspecified, 1 active,
  2 deactivated. Stock gave 0 for the prepopulated Google entry and 1 for
  every engine the app added; the app treats an engine as active when
  `status == 1` or it is prepopulated, so a constant 0 deactivates the app's
  own engines. (Integration report 001 said all 20 had 0; the s5 trace
  shows 1 for the app-added ones.)

### 10.16 Translate (Q27)

`supportedTranslateLanguages` is an `NSArray<NSString *>` of 132 entries
(Chromium 156's list size). The UI inserts the strings directly, so display
names in the app locale are likely (medium-low). With translation not
offered, stock sent `targetLanguage` `@""`.

### 10.17 Downloads and history (Q30 to Q34)

- Q30: the app maps `currentState` 1 in progress (paused when `isPaused`),
  2 complete, 3 cancelled, 4 failed (interrupted): Chromium
  `DownloadState` + 1.
- Q31: the app ignores the `deleteUrlsFromHistory:` status; for
  `expireHistory:` 0 is success and anything else shows an error alert.
- Q32: the argument of `expireHistory:completion:` is an `NSSet<NSURL *>`.
  The only caller passes an empty set to clear all history of an import
  destination profile, so an empty set must expire all history. A non-empty
  set presumably restricts expiry to those URLs, as in Chromium's
  `ExpireHistoryBetween` (medium).
- Q33: `startDownload:error:` takes an `NSURL`.
- Q34: the app always sets `duplicateHandlingPolicy` 0 and
  `matchingAlgorithm` 0; `maxResults` 500, 1, or a clamped caller value.

### 10.18 Autocomplete (Q40, Q41)

- The completion BOOL is "done". The app forwards results to a Combine
  subject and finishes it on YES, ignoring later calls. Stock calls the
  completion once synchronously inside `autocomplete:...` (the app read
  `combinedMatches` while the method was still on the stack, for all 16
  keystrokes), sometimes once more after it returned. A superseded query
  got no further calls (medium).
- `matchType` is Chromium's `AutocompleteMatchType::ToString` string: seen
  `history-url`, `search-what-you-typed`, `url-what-you-typed`; the app's
  table also has `search-suggest`, `search-history`, `search-suggest-entity`,
  `history-title`, `navsuggest`, `search-other-engine`,
  `search-calculator-answer`, `bookmark-title`. `additionalData` keys are
  Chromium's (`typed count`, `visit count`, `last visit`,
  `last visit since epoch`, `relevance_from_server`, `should_prefetch`,
  `should_prerender`).
- Q41: the `providers` value is passed through from Swift with no constant
  call site, and stock runs never called the method. Chromium
  `AutocompleteProvider::Type` bits with 0 for the defaults is acceptable
  (low).

### 10.19 Extensions (Q42 to Q45)

- Q42: the app only distinguishes 0 (success) from non-zero; Chromium's
  `webstore_install::Result` numbering fits. A failed unpacked load also
  sends `browserContext:didFailLoadUnpacked:withManifestError:` (high).
- Q43: `ArcBrowserDelegate` has `browser:didOpenExtensionPopup:webContents:`,
  `browser:didResizeExtensionPopup:size:` (`CGSize`, the popup's
  auto-sized content size in points) and `browser:didCloseExtensionPopup:`,
  sent in that order; the app resizes its popup window on the resize call.
- Q44: the argument is an `NSString` (likely the extension id), with no
  completion, model or callback; stock shows a native extension context menu
  at the pointer itself (medium).
- Q45: stock profiles have `extensions.ui.developer_mode = true` only in the
  profile that holds an unpacked extension (location 4) and no such key in
  the others, so stock does not force it for every profile. Whether
  `installExtensionFromUnpackedPath:` turns it on was not observed; turning
  it on before an unpacked load matches the observed state. Stock traces with
  `--load-extension` also needed
  `--disable-features=DisableLoadExtensionCommandLineSwitch`.

## 11. Answers to implementation questions, third batch (2026-10-25)

Sources: the official Arc 1.170.0 (89123) release image, read-only (app-side
call sites and the constants they pass, Swift type metadata and switch
tables, app and localized UI strings, ArcCore's exported Objective-C
metadata for names only; no engine code read); the s4/s5 boundary traces;
the structure of the owner's archived stock-written 1.170.0 user-data-dir
(key names, schema, counts; no personal content); public Chromium
156.0.8078.48 source. Question numbers refer to open-questions.md,
"Implementation questions (handoff v3)". Scripts: `tools/re/q-handoff3/`.
"Differs" marks answers that contradict arc-alive's current behavior as
described in its question.

### 11.1 Tracked-preference seed (Q74)

Checked on all three profiles of the stock-written user-data-dir with
`pref_mac_check.py` and `pref_mac_pairing.py` (they print counts only):

- Every profile's `Secure Preferences` has `protection.macs`,
  `protection.super_mac` and `protection.super_encrypted_hash`. `Preferences`
  carries no `protection` block.
- Every tracked preference carries both a legacy MAC and an
  `<name>_encrypted_hash` twin: 41/41, 30/30 and 32/32 leaves, no unpaired
  entry. The tracked roots are the same 20 in each profile (extensions
  settings, default search provider, homepage, startup session, pinned tabs,
  Safe Browsing, Google services, media, account values and others).
- Upstream Chromium 156 computes the legacy MAC as HMAC-SHA256 keyed with the
  seed over device id + path + value JSON (`pref_hash_calculator.cc`), with
  the device id from `IOPlatformUUID` (`device_id_mac.cc`). With an **empty
  seed** and the writing Mac's platform UUID, all legacy MACs (103/103) and
  all three `super_mac` values validate. With an empty device id none do.
- The encrypted hash is the OSCrypt encryption of SHA-256(seed + path +
  value), so it depends on the same seed. Encrypted hashes were not
  decrypted (that needs the owner's Keychain key). Integration report 002
  observed the consequence directly: a profile written by stock on the
  VM's key kept its protected preferences under arc-alive.

Conclusion: stock behaves like unbranded upstream Chromium: the seed is
empty for both the legacy MACs and the encrypted hashes. An implementation
using upstream's unbranded `CreateProfilePrefStoreManager` (empty seed) and
the correct `Arc Safe Storage` key validates every protected preference of
a stock profile through the encrypted hash, and on the same Mac through the
legacy MAC as well. Consequences: no seed is needed or may be shipped. On a
different Mac the legacy MACs fail (device id differs), but the encrypted
hashes take priority while the encryptor is available, so preferences
survive as long as the Keychain key moved with the profile. Without the
right key, protected preferences reset as described in 9.1. Confidence:
high.

### 11.2 Navigation and web contents (Q46 to Q48, Q57 to Q64)

- **Q46.** The app's own disposition type has separate cases for new
  foreground tab and popup, so a plain `target=_blank` click should be
  announced as 2 (new foreground tab). Map Chromium dispositions one to one
  onto Arc's table: `NEW_FOREGROUND_TAB` 2, `NEW_BACKGROUND_TAB` 3,
  `NEW_PICTURE_IN_PICTURE` 4, `NEW_WINDOW` 5, `NEW_POPUP` 6,
  `OFF_THE_RECORD` 8. The 6 in 10.5 came from `window.open` with window
  features, which Chromium classifies as a popup; a featureless
  `window.open` is a foreground tab (2). Differs. Confidence: medium (never
  observed for a link); high that 6 means popup.
- **Q47.** `setupForDarkMode` is not part of the interface: the app never
  sets or reads it and `ArcWebContentsConfiguration` has no such property
  (10.8 was wrong to list it). The app copies its configuration in one
  converter, in this order: `foreground`, `untracked`,
  `forceDisplayPDFInline`, `disallowDownloads`, `disallowAutoplay`,
  `forceAllowAutoplay`, `disallowContextMenus`, `initiallyHidden`,
  `initiallyMuted`, `forcedViewSize`, `transparentBackground`. Non-default
  flags come only from background and embedded contents (Boosts editor,
  extension popup, previews, PiP, DevTools, SSO embeds, content fetches),
  never from browser tabs. App side, `untracked` means the contents is
  outside the app's session restoration (the app refuses to hand off an
  untracked browser); keeping such contents out of engine session restore
  and history is consistent. `foreground` and `forceDisplayPDFInline`:
  names only (render a PDF inline even where Chromium would download it).
  Autoplay flags: a sticky per-contents override for every document is the
  reasonable reading; the app has no UI tied to them. Confidence: high for
  the field set and `setupForDarkMode`; low for the meanings.
- **Q48.** The app maps engine 0 none, 1 secure, 2 insecure and shows "Site
  is not secure" for 2, the counterpart of Chrome's "Not secure" chip.
  Recommended: Chromium `NONE` 0, `SECURE` (and policy-installed cert) 1,
  `WARNING` / `DANGEROUS` 2 on any scheme, so plain http on an ordinary
  origin gives 2. All stock observations of 0 were on `127.0.0.1`. Differs.
  Confidence: low (not observed).
- **Q57.** Stylesheets persist per contents until removed and apply to every
  later main-frame document: the app inserts its first stylesheet before the
  first navigation of a new contents starts (8 contents), and re-sends
  inserts later on the same contents; `removeStylesheet:` was never sent
  (34 inserts, 0 removes). Boosts keep several independently replaceable
  stylesheets per contents (user CSS, font, text transform, zaps), so an
  insert with an existing identifier must replace it. Argument order and
  frame scope are not settled statically; keep the current heuristic and
  main frame only. Matches. Confidence: medium-high for persistence, medium
  for replace, low for order and frames.
- **Q58.** The app displays `URL(string: origin)?.host`, falling back to the
  raw string, and shows `programName` as is ("“<site>” wants to open
  “<program>”" with Open / Always Open / Cancel). The current format works.
  `accept:YES` means Always Open (remember for this origin and scheme),
  `accept:NO` means Open once, cancel means Cancel. A new dialog on the same
  frame makes the app cancel the previous pending one. Matches. Confidence:
  high for app handling, medium for the exact stock origin form.
- **Q59.** Called from one place in the app's window logic with no
  arguments; the app proceeds only on YES. The name matches Chromium's
  external-protocol anti-flood permission, which any user interaction (or a
  typed or bookmark navigation) re-arms and each external launch consumes.
  Returning and clearing that shared permission keeps app-initiated and
  engine-initiated launches on one budget. Consuming the frame's transient
  activation is close but would also block a later `window.open` in the same
  gesture. Differs partly. Confidence: low.
- **Q60.** The app passes the rect through unchanged to its Capture feature
  and never called it in traces; keep viewport points, top-left origin,
  image size in points with a backing-scale bitmap. Confidence: low.
- **Q61.** Never sent in either traced session; keep it stored without
  effect. Confidence: medium that it is unused in normal browsing, low on
  meaning.
- **Q62.** `eventType` is the app's key event enum passed through: 0 raw key
  down, 1 key down, 2 key up, 3 char (Blink `kRawKeyDown`, `kKeyDown`,
  `kKeyUp`, `kChar`). `domCode` is the DOM `KeyboardEvent.code` string,
  `key` the DOM `KeyboardEvent.key` string, `windowsVirtualKeyCode` the
  Windows VK code (app table: `KeyA`/`a`/0x41, `Enter`/`Enter`/0x0D,
  `ArrowRight`/`ArrowRight`/0x27, `MetaLeft`/`Meta`/0x5B). `treeId` is the
  accessibility tree id of the target frame (from
  `rootFrameAccessibilityTreeId` / child tree ids); the BOOL presumably
  reports whether the event was dispatched. For char events set the text
  from `key` when it is one character. Differs (stub). Confidence: high for
  values and formats, medium for the return.
- **Q63.** `print` shows Chromium's print preview: stock profiles contain
  `printing.print_preview_sticky_settings`, which only print preview writes.
  `save` is Chrome's save-page flow with a save panel (`savefile.type` and
  `savefile.default_directory` present). The app tail-calls both from its
  menu commands. Differs for print. Confidence: medium (long-lived profile).
- **Q64.** Follow Chromium: no dialog for a scheme without a handler, none for
  `mailto:`. The app's prompt has no special case for an empty
  `programName`, consistent with never receiving one. Matches. Confidence:
  low-medium.

### 11.3 Media and picture in picture (Q50 to Q55)

- **Q50.** `getMediaContentTypes:` holds Chromium
  `media_session::mojom::MediaAudioVideoState` values (1 audio only, 2 audio
  and video, 3 video only), one per player of the session
  (`GetMediaAudioVideoStates()`), empty when none. The app's enum mirrors
  the mojom names; it reports audio-video if the set contains 2, else audio
  only if it contains 1, else nothing. Differs. Confidence: high for values
  and app reading, medium that stock fills it this way.
- **Q51.** Report camera and microphone states only as Chromium produces
  them (page-set Media Session state, else 0); do not synthesize them from
  capture. Plain `getUserMedia` capture and screen sharing reach the app
  through `ArcWebContents.tabTraits` (KVO index set): 0 unknown, 1 media
  recording, 2 tab capturing, 3 audio playing, 4 audio muting, 5 Bluetooth
  connected, 6 Bluetooth scan active, 7 USB connected, 8 HID connected,
  9 serial connected, 10 PiP playing, 11 desktop capturing, 12 VR presenting,
  13 WebRTC connected (Chromium's tab alert list shifted by one, plus 13).
  Differs. Confidence: medium.
- **Q52.** The app passes its 0.0 to 1.0 slider value unchanged and stores
  `didChangeVolume:` as is; clamping is safe. Chromium's per-player volume
  multiplier changes output without touching `HTMLMediaElement.volume`
  (no page `volumechange`), which suits a tab volume control better than
  setting element volume. When stock sends `didChangeVolume:` is open.
  Confidence: medium for range, low for mechanism and timing.
- **Q53.** Seconds. The app reads `currentTime` / `duration` as seconds and
  seeks with whole seconds (truncated, clamped to 0..duration);
  `scrubTo:error:` is never called. Matches. Confidence: high.
- **Q54.** (a) The app's PiP session states treat `webContentsHidePiP:` as
  the acknowledgement of every exit request (page exit, app exit, user close
  or minimize, replacement). Chromium's model: create the controller once per
  contents and reuse it, Show on start, Hide on every normal end, Close only
  when the contents is destroyed with the window present, then
  `webContentsPiPControllerDestroyed:` (stock sends that for every closed
  tab). Differs (close and recreation per session); the app tolerates the
  current behavior. (b) The BOOL is Chromium's "pause the video when leaving";
  NO must not pause; return NO with no effect when no session is active (seen
  in stock on tab discard). (c) `pipFeatureStateChanged:turnedOn:` is the
  app's own enum, 0 to 10 (larger dropped): 0 camera on, 1 hang-up button
  visible, 2 microphone muted, 3 next track, 4 play/pause, 5 previous track,
  6 skip ad, 7 toggle camera, 8 toggle microphone, 9 next slide, 10 previous
  slide button visible; `turnedOn` is the state or visibility. Not
  `MediaSessionAction`. `pipPlaybackStateChanged:` is 0 playing, 1 paused,
  2 ended. Differs. (d) `videoView` should be the bare video surface; the app
  draws all PiP controls itself and drives the media session methods.
  Differs (no engine-drawn buttons). Confidence: (a) medium, (b) medium-low,
  (c) high, (d) medium.
- **Q55.** The app owns video auto-PiP: its setting "Enable Picture in
  Picture when you leave a video tab", per-host and global opt-outs and
  content setting 29 decide, and it calls `requestPictureInPicture:` itself.
  The engine should not run its own auto-PiP for that path. `useChromiumAutoPiP`
  and `useChromiumAutoPiPForGMeetOnly` select Chromium's auto-PiP tab helper
  (all sites or Google Meet only); only then does
  `notifyAutoPipTabActivationChanged:` matter. `autoPictureInPictureOnWindowOccluded`
  corresponds to Chromium's feature of that name (off upstream). None is set in
  stock defaults and stock applied no PiP feature override, so Chromium
  auto-PiP is off by default. `ignoreDisablePiPAttribute:` (sent after every
  load, 0 in test runs; driven by a remote flag) and `skipUserActivationForPiP:`
  apply to engine-initiated entry only; no Blink change for page calls.
  Document Picture-in-Picture is reported as a new engine-created browser
  with `ArcBrowser.type` 3 (the app maps 0 normal, 1 and 2 popup,
  3 picture in picture, traps at 4 or more) and `browserCreateParams.pipSize`.
  Differs. Confidence: medium; medium-high for Document PiP.

### 11.4 Translate, defaults, URL loading and utilities (Q56, Q65 to Q72)

- **Q56.** Send both callbacks of each pair, the `show...` one first: it makes
  the toast ("Translated to <language>" only while the app's state is "in
  progress"; "Translation error (N)" with the raw int), and the `on...` one
  sets the tab state (translated, or unavailable). If `on...Complete` arrives
  first the completion toast is lost. Errors before page translation starts
  need only `showTranslateError:`. Pass `translate::TranslateErrors` raw.
  `webContentsShowTranslateInProgress:` is ignored. The first argument of
  `showTranslateBubble:withTargetLanguage:` is the source language, as a
  display string in the same form as `didDetermineSourceLanguage:` and
  `supportedTranslateLanguages` (the app passes those strings back to
  `translateToTargetLanguage:`). Send the bubble whenever Chromium would show
  its translate UI; nothing is needed after `revertTranslation`. Differs
  (ordering). Confidence: high for app handling, medium that stock sends both.
- **Q65.** Project decision: arc-alive ships no vendor API key. Translation
  works only with a key the user supplies (Chromium's standard key
  mechanism); otherwise it stays disabled. Chromium itself never offers
  translation without a key. Observable behavior when unavailable: send
  `didDetermineSourceLanguage:<name> isTranslateEnabled:NO targetLanguage:@""
  isTranslationPending:NO` (either NO or the empty target alone makes the app
  treat translate as unavailable) and never send the bubble. The app then shows
  no translate UI: no bubble, no "Translation Available" affordance, no
  prompt or toast. If `translateToTargetLanguage:` arrives anyway, send
  `showTranslateError:2` then `onTranslateError:2`: the app shows "Translation
  error (2)" and removes the affordance. Independently, the app hides all
  translate UI unless its remote flag `translate-enabled` is true, and the
  cached value in the stock profile examined is false. Confidence: high.
- **Q66.** `enableTopBandColorSampling`, `enableDetailedUserActivityEvents`
  and `homeSurfaceExtensionEnabled` are never referenced by the app; no-ops
  are safe. The others are cases of the app's defaults key set but are not
  passed across the interface. Stock had only `useMetalByDefault = YES`, with
  no feature-state footprint (matches Chromium's default). Stock enables
  `AnnotatedPageContentExtraction` with `enablePageContentExtraction` unset
  (as a built-in Arc default, not an `ArcFeatureOverrideStudy_*` override),
  so keep it on by default. Engine effects of YES / NO are open. Confidence:
  high for app use and stock values, low for effects.
- **Q67.** The app bridges the array to `[String]` (elements must be
  `NSString`), stores it and logs it once at startup. Empty is always safe.
  Natural content would be `browser.enabled_labs_experiments` entries
  (`name@index`); stock format unobserved. Confidence: high for app handling.
- **Q68.** `method` is the app's enum: **0 GET, 1 HEAD, 2 POST, 3 PUT** (no
  others). `cachePolicy` is 0 default or 1 bypass cache (only these). Both app
  delegates ignore `didProgress:withProgress:` and stock never sent it. Any
  Chromium net error is fine for a `blockLocalRequest` refusal (the app maps
  codes to Chromium's net error list, none special-cased). The app may call
  `cancelUrlLoad:` long after the load failed (seen 17.5 s after error -15);
  cancel must be a silent no-op then. Differs (method). Confidence: high.
- **Q69.** `setExcludedDomains:` is the native ad blocker's per-site exclusion
  list: `NSArray<NSString *>` of hostnames, pushed once after load (empty in
  traces) and on every change of the per-site ad-blocking toggle. It only has
  an effect while the native blocker (`ArcFeature` 11, NO in stock) is on.
  Match rule open. Confidence: high for purpose and type.
- **Q70.** Return the **public suffix itself** (`co.uk` for
  `a.b.example.co.uk`, `com` for `www.example.com`), not eTLD+1, in the
  host's own case. The app removes the result from the end of the host and
  splits the rest into registrable label and subdomains. For IP addresses,
  single-label hosts and hosts that are a registry, return `@""` or nil (the
  app accepts nil, empty, a non-suffix or the whole host as "no
  components"). Differs. Confidence: medium-high.
- **Q71.** The app's only send is in a wrapper that maps nil to "none", and no
  app caller of that wrapper was found; it was never called in traces.
  Returning nil is correct; never expose key material. Matches. Confidence:
  medium.
- **Q72.** `browserPolicy` raw values, read once each into the app's
  application state:

  | Raw | Policy | Class |
  |---|---|---|
  | 0 | `DiaAIRestrictedDomains` | `NSArray<NSString *>` |
  | 1 | `DiaAIRestrictedDomainsExceptions` | `NSArray<NSString *>` |
  | 2 | `DiaEnforceAutomaticUpdates` | `NSNumber` (BOOL) |
  | 3 | `DiaAIRestrictedFileTypes` | `NSArray<NSString *>` |
  | 4 | `DiaManagedUpdatesDeferralLimit` | `NSNumber` (integer; < 1 = unset) |
  | 5 | `DiaMinimumVersion` | `NSString` (3-part version) |
  | 6 | `DiaRestrictLoginDomains` | `NSArray<NSString *>` |
  | 7 | `DiaSyncEscrowPublicKey` | `NSString` (base64, used only if 32 bytes) |
  | 8 | `DiaUpdateAfter` | `NSNumber` (seconds; < 1 = unset) |

  Unset: nil, with or without an error (the app discards the error; a wrong
  class or `NSNull` also counts as unset). On an unmanaged Mac all are unset,
  so nil for every value is stock-equivalent. Confidence: high for values,
  classes and nil handling; medium for the name pairing.

### 11.5 Permissions, settings, favicons, DevTools, import (Q49, Q73, Q76, Q77, Q80, Q86)

- **Q49.** The app sends **0** for Allow, **2** for Not Now (there is no Block
  button; 2 is a dismiss, not a persistent deny) and **3** synchronously,
  inside `willAskForPermission:...`, when `quietUIReason` is non-zero or the
  tab has no UI delegate. No path sends 1 or 5. This is Chromium's
  `PermissionAction` numbering (0 granted, 2 dismissed, 3 ignored). Matches.
  Confidence: high (medium that 1 and 5 never occur).
- **Q73.** `ArcImportSourceID`: 2 Chrome, 3 Firefox, 4 Safari, 5 and 6 Edge
  (the app sends 6), 7 Brave, 8 Vivaldi, 9 Opera, 10 Opera GX, 11 Arc,
  12 Safari exported data (app to engine only); 0, 1 and 13 or more map to no
  source. So stock offers Chromium-family sources as well as Firefox and
  Safari, and arc-alive needs its own Chrome-family importer. Promised data
  (UI text): Chromium family "history, cookies, passwords, autocomplete
  payment info, and bookmarks"; Firefox "history, autocomplete data, and
  bookmarks"; Safari "history, passwords, and bookmarks" (history needs Full
  Disk Access). `ArcImportSourceProfileLoadAccess`: 0 complete (profiles must
  be non-nil), 1 restricted (nil accepted as empty; the UI then asks for Full
  Disk Access for Safari), anything else or an error is failure.
  `importPasswords:` takes an `NSString` path of a Safari-exported
  `Passwords.csv` and should import it into the password store (the app then
  offers to delete the file). The main import call passes
  `allowedExtensions` nil, `bookmarkImportTargets` nil, `skipExistingCookies`
  NO; elsewhere `allowedExtensions` is `NSArray<NSString *>` (extension ids)
  and `skipExistingCookies` follows the "Replace existing cookies with
  imported cookies" option (presumably YES = keep existing). The bookmark
  step reads `getImportedBookmarksTree:` to let the user choose.
  `didImportLockDialogShow:withDialogBody:completion:` is the "Quit Firefox /
  Safari to continue importing" prompt; send it while the source browser
  holds its profile (amended in 12.6: the app answers NO at once and shows
  its own running-browser check instead). Every delegate callback must carry
  the same `sourcePath`. `ArcImportType`, category bits and
  `didImportSessionWindows:`: see 12.6. Also amended in 12.6: the app passes
  nil `allowedExtensions` and NO `skipExistingCookies` at its only call site. Differs (`importPasswords:`, source numbering, lock
  dialog). Confidence: medium-high for source ids, high for load access and
  the `importPasswords:` argument, medium otherwise.
- **Q76.** The collection is an `NSIndexSet` (bridged from a Swift
  `IndexSet`), the origin an `NSURL`, `siteSetting` the same `ArcSiteSetting`.
  No app call site sends `setPermissionsForOrigin:...`, so element numbering
  is unused today. The sibling content-settings write confirms
  `ArcSiteSetting` 1 allow, 2 block: PiP writes `{29}` with 2, and the site
  control centre toggles a type returned by
  `getChangedContentSettingsForOrigin:` between 1 and 2. Confidence: high.
- **Q77.** A bit mask: 1 favicon, 2 touch icon, 4 touch precomposed, 8 web
  manifest. The app passes `iconTypes` 1 (size 0, fallback YES) to
  `favicon:...` and 15 to `faviconTempFileForPage:...`; size 0 means largest
  available. No constant call site for `setFaviconData:...:iconType:`; read it
  the same way. Matches. Confidence: high for the getters.
- **Q80.** The app treats 0 and 1 the same (one "location" label) and never
  originates 1. Report geolocation once as 0 in
  `getChangedContentSettingsForOrigin:` (otherwise the user sees two location
  rows), answer reads of 1 with the plain geolocation value, and alias or
  ignore writes. Differs slightly. Confidence: high.
- **Q86.** The app's DevTools position enum is 0 closed, 1 undocked, 2 docked
  left, 3 docked right, 4 docked bottom; the observed 3 = right matches it,
  suggesting the same numbering for `ArcDevToolsDisplayStyle` (undocked 1, not
  0). The conversion was not located, so this is unconfirmed. Inspect mode:
  presumably 0 off, non-zero element picker active. Confidence: low.

### 11.6 Bookmarks, notifications, save prompts, extension menu (Q78, Q79, Q87 to Q90)

- **Q78.** The app implements no bookmark observer callback; it reads
  `getBookmarksTree` when it needs the tree. Every send to the observer must
  be guarded with `respondsToSelector:`. ArcCore's exported names mirror
  Chromium's `BookmarkModelObserver`: `bookmarkModelLoaded`,
  `bookmarkNodeAddedToParent:atIndex:addedByUser:`,
  `bookmarkNodeMovedFromParent:oldIndex:toParent:newIndex:`,
  `bookmarkNodeRemovedFromParent:oldIndex:node:noLongerBookmarkedURLs:`,
  `bookmarkNodeChanged:`, `bookmarkMetaInfoChanged:`,
  `bookmarkNodeFaviconChanged:`, `bookmarkNodeChildrenReordered:`,
  `bookmarkAllUserNodesRemoved:`; there is no `bookmarkModelChanged`. No
  app-visible difference. Confidence: high that the app ignores them,
  medium for the names, low for argument classes.
- **Q79.** Titles `NSString` (never nil), URLs always `NSURL`, uuid `NSString`
  or nil (never `NSUUID`), node arguments passed through as objects
  (consistent with `ArcBookmarkTreeNode`), indexes `NSInteger`. Nil parent,
  append index and the remove parent: not determinable; keep the lenient
  behavior. Stock profiles hold no Chromium `Bookmarks` file, so stock use is
  rare. Confidence: high for classes, medium for nodes, low for semantics.
- **Q87.** `type` is `message_center::NotificationType` (0 simple, 1 base
  format, 2 image, 3 multiple, 4 progress, 5 custom; others treated as simple).
  `title` raw: the app adds "<progress>% - " itself for type 4 with progress
  0 to 100. `priority` is message_center priority **+ 2** (0 min, 1 low,
  2 default, 3 high, 4 max, 5 system; anything outside 0 to 5 becomes
  default). `category` is copied into the system notification's category
  identifier, and the app registers no categories or actions, so buttons and
  reply fields appear only for a category the engine registered with the
  user notification center (Chromium's notification category model, plus a
  settings action when `showSettingsButton`); empty means no buttons.
  `contextMessage`: the page's raw value; the app builds the origin
  attribution from `origin` itself and prefers a non-empty `contextMessage`.
  `iconURL`: the app never sets it, so the engine must; nil means no favicon
  attachment. `permanent` has no display effect. Profile id strings are kept
  but not parsed; stock format unverified. Differs (type, priority, category,
  contextMessage). Confidence: high for type, title, priority; medium for the
  rest; low for id formats.
- **Q88.** `didReceiveResponse:` gets the system's `UNNotificationResponse`
  unchanged (the dictionary form is never sent); the engine interprets
  default action, dismiss, its own action identifiers and
  `UNTextInputNotificationResponse.userText`, so button indexes must match the
  actions the engine registered. `didClick:input:` takes an int and an
  `NSString` or nil; `didClose:` a BOOL. The body-click index and the
  `didClose:` meaning were not determined. Confidence: high for classes, low
  for the rest.
- **Q89.** For the prompt the app reads only the contents' `url` and
  `isUpdate` ("Save password for <host>", or "Save this password?" without a
  URL). On an update it omits "Never on this site", so `neverAskAgain` is never
  sent for updates. The card prompt has local-save wording only. The app keeps
  no blocklist, so the engine must suppress requests for "never" sites.
  Matches. Confidence: high for app handling.
- **Q90.** The app passes only the extension id; the engine builds and shows
  the menu. ArcCore exposes the identifiers of Chromium's extension context
  menu model, so the likely stock content is Chromium 156's order: name, the
  extension's `chrome.contextMenus` items for the action context, site access,
  Options, Remove, Pin/Unpin, side panel toggle, Manage extension, View web
  permissions, and Inspect popup in developer mode. Differs probably (missing
  items). Confidence: low to medium.

## 12. Answers to implementation questions, fourth batch (2026-10-25)

Sources: the official Arc 1.170.0 (89123) release image, read-only (app-side
call sites and constants, Swift type metadata, conformances and switch
tables, app and localized UI strings; the framework's exported metadata for
names only; no engine code read); the stock and arc-alive boundary traces of
integration rounds 2 and 3 (synthetic test pages only); the structure of the
owner's archived stock-written 1.170.0 user-data-dir (key names, schema,
counts; no personal content); public Chromium 156.0.8078.48 source. Question
numbers refer to open-questions.md, "Implementation questions (handoff v4)".
Scripts: `tools/re/q-handoff4/`. "Differs" marks answers that contradict
arc-alive's current behavior as described in its question.

### 12.1 Closed-tab restore id (Q113)

Observed on stock in two runs (round 2 and round 3 scenarios, steps
`archive-tab` then `restore-closed`):

- Archiving a tab: the app calls `closeWithForegroundCommitTiming:` (1); the
  engine sends `webContents:didCloseWithSessionID:` synchronously inside that
  call. The `ArcSessionID` it carries is a **new positive id**, different from
  the tab's own `sessionId` (tabs in the run had 121875098 to 121875101; the
  close carried 121875103). It comes from the same id space as tab session
  ids (unique within the launch, never reused). The app reads its
  `identifier` inside the callback and stores the integer.
- Restore Last Closed Tab: the app builds `ArcSessionID initWithID:` with
  **exactly that stored integer**, calls `canRestoreWebContentsWithSessionId:`
  (stock YES), builds a second `ArcSessionID` with the same integer and calls
  `restoreWebContentsWithSessionId:`. The engine then announces the new
  contents with `browser:didRestoreWebContents:withSessionId:`, whose id is the
  same integer, and the restored contents' own `sessionId` is that integer too
  (121875103). The restored tab has the closed tab's URL and history.
- `didCloseWithSessionID:` carries -1 for closes that leave nothing to
  restore: a tab that only started a download (no committed page) and a
  `window.open` popup child closed by the page. `webContentsClosingImminent:
  withSessionID:` before a close carries the tab's own id (table in 7.6).
- arc-alive in the same steps sends -1 for the archived tab; the app then
  passes -1 back and arc-alive answers NO.

What the engine must do: when a closing tab becomes a Chromium tab-restore
entry, send that entry's id (allocated like any new session id) in
`didCloseWithSessionID:`; resolve `canRestore...` / `restore...` by exact id
match; give the restored contents that id as its `sessionId` and pass it in
`didRestoreWebContents:withSessionId:`. Send -1 only when no entry was made,
and answer NO for -1, 0 or an unknown id (a "most recent" fallback would
restore a different tab than the one the app asked for). Ids are per launch;
the app does not carry them across relaunches (10.12). Differs. Confidence:
high.

### 12.2 Right click and context menus (Q114, corrects 10.9)

- The right click reaches the page on arc-alive. In the clean round 3 run
  (`r3new`, fresh session, normal test page, the same synthesized click as
  stock) both engines show the same sequence: the engine sets `selectedText`
  (nil), the app reads it, `webContents:willShowContextMenu:withElement:`
  arrives with `ArcMenuModel` and `ArcContextMenuElementInfo`, and the app
  returns **NO (0)**. Stock then shows a native menu (Back, Forward, Reload,
  Save As..., Print..., Cast..., Translate to English, View Page Source,
  Inspect); arc-alive shows none. Report 003's "no callback" came from the
  `r3full` run, where the active tab was the leftover `about:blank` tab with
  DevTools docked (report 003 finding 5), so it is not comparable.
- **Return value (correction to 10.9 and the Q16 answer):** NO means "the app
  did not handle it": the engine shows its own native context menu. YES means
  the app handled it and the engine shows nothing. This is Chromium's
  `WebContentsDelegate::HandleContextMenu` contract
  (`WebContentsImpl::ShowContextMenu` asks the delegate first, then
  `WebContentsView::ShowContextMenu`). The stock menu labels are not in the
  app binary or its localized resources; they are Chromium's
  `RenderViewContextMenu` strings, so the engine builds and shows that menu.
  The app does not call `menuWillShow` / `menuWillClose` in this path; those
  belong to its own-menu (YES) path. The tabless UI answers NO as before.
- Event path in the app: the driver posts right mouse down/up to the app's
  event queue (`postEvent:atStart:`), the same for both engines. The app's
  `NSApplication` subclass and its window `sendEvent:` overrides pass right
  clicks on unchanged (the window only activates the app first when it is
  inactive), so `NSWindow` hit testing delivers `rightMouseDown:` to the
  deepest view under the point. The app overrides right-mouse methods only in
  its own chrome (sidebar, buttons, command bar), not in the view that hosts
  `nativeView`, and its view hosting the web content does not override
  `hitTest:`. Several app local event monitors include right mouse down; they
  behave the same with both engines.
- What the engine must do:
  1. Its views above and around the contents must let hit testing reach
     Chromium's `RenderWidgetHostViewCocoa`, which forwards `rightMouseDown:`
     to the renderer. A right click does not move focus (no `setHasFocus:` in
     the step on either engine).
  2. On the renderer's context-menu request: set `selectedText` from the
     selection (nil when empty) through the public setter, then call
     `willShowContextMenu:withElement:` once on the main thread.
  3. NO: pop up Chromium's context menu as an `NSMenu` at the click location
     in the contents view, run item commands as Chromium does, and on close
     notify the contents that the menu closed, so the next right click is not
     dropped (`WebContentsImpl` ignores requests while a menu is marked as
     showing).
  4. YES: show nothing; keep the model alive until `menuWillClose`.
- Differs. Confidence: high (event path, NO on stock followed by an engine
  menu, request reaching the app on arc-alive); medium that the `r3full`
  failure is only the about:blank / DevTools case.

### 12.3 Typed-load arguments (Q111)

The app never calls
`load:initiatorOrigin:transition:fromAddressBar:typedWithHttpScheme:` (no
selector reference or send in the app binary; the interface marks it `[-]`).
Its only load call is `load:initiatorOrigin:`, from one call site. The
five-argument crossing in the traces is the stock engine forwarding from
inside the app's two-argument call (same timestamp, nested). Stock's
`load:initiatorOrigin:` forwards with (1, YES, NO) for every load: 21 of 21
in four stock runs (typed URLs, extension-created tab, popup and dialog
pages, a download URL); arc-alive's forwards with (0, NO, NO). So no
autocomplete field or timing decides it.

Engine behavior: `load:initiatorOrigin:` loads with
`ui::PAGE_TRANSITION_TYPED` plus `PAGE_TRANSITION_FROM_ADDRESS_BAR` and
`url_typed_with_http_scheme` false. This also makes history count typed
visits (`typed count`), which feeds later autocomplete relevance. Fidelity
items seen while comparing (not affecting the load): stock's history matches
carry `last visit since epoch` in `additionalData` (arc-alive omits it), and
`perProviderMatches` holds only providers that returned matches (2 entries
on stock, 19 on arc-alive). Differs. Confidence: high.

### 12.4 Input events and keys (Q108, Q93, Q91, Q92)

- **Q108 `inputEvent`.** The engine sets it (public setter, KVO); the app
  decodes a one-key JSON object whose key is `click`, `input`,
  `selectionchange`, `copy` or `paste`, with `id` and `value`.
  - `input` in an editable field: one per DOM `input` event, `value` is the
    field's whole current value (`x`, `xy`, `xyz`), password fields included.
  - `input` outside editable elements: one per key press, `value` is DOM
    `KeyboardEvent.key` (`a`, `Enter`, a space), also for keys nothing
    handled.
  - `click`: one per DOM `click` (field, link, and the implicit submit click
    when Return submits a form); a right click gives none.
  - `selectionchange`: after Find selects text, `value` = the selected text.
    `copy` / `paste` not exercised.
  - `id` identifies the target element, not the event: one field keeps one
    id across its click and inputs; fields, button, body and link on a page
    had distinct small ids; values grow within a renderer process and do not
    reset on navigation. Consistent with Blink's DOM node ids.
- **Q108 `didConsumeKey:withModifierFlags:underlyingEventType:`.** Sent only
  for key events the renderer reports as consumed (text keys in a field, Tab
  moving focus, Return submitting), just before the matching `input` JSON;
  not for keys typed on the body without a handler. Values: macOS
  `NSEvent.keyCode` (35 p, 48 Tab, 36 Return, ...), `NSEventModifierFlags`
  (131072 Shift, else 0), and an event type of 3 for text keys and Return,
  0 then 3 for Tab: Blink's keyboard event types counted from raw key down
  (0 raw key down, 1 key down, 2 key up, 3 char), not `NSEventType`. The app
  forwards the three values unchanged. Differs (id meaning, input values,
  non-field input, `selectionchange`, event type). Confidence: high for the
  observed values; medium for the id; low to medium for the type mapping.
- **Q93 `activateTab:`.** Part of the per-contents automation group in the
  app (with the accessibility, `typeText:...` and `sendKeyEvent:treeId:`
  calls). It is an app request that the engine make this contents the
  foreground, focused tab for Chromium (shown, render widget focused,
  activated for extension tab tracking so `tabs.onActivated` fires), not a
  notification; the app selects tabs in its own UI. NO with an error makes
  the app's caller throw; return YES unless the contents is closed or has no
  browser. Never called in any trace. Differs (stub). Confidence: low.
- **Q91 action argument.** The app passes its first argument through as an
  object and never creates `ArcAccessibilityActionData` (no class reference
  or initializer send). Accept `ArcAccessibilityActionData`, `NSNumber`
  (`ax::mojom::Action`) and `NSString` Chromium action names
  (`ui::ParseAXEnum<ax::mojom::Action>`, e.g. `doDefault`, `focus`,
  `setValue`); return YES once dispatched, NO otherwise. Differs (add
  strings). Confidence: low for the class, high that the app never builds
  the data object.
- **Q92 tree.** Correction: the app bridges the result of
  `accessibilityTreeForTreeId:` as `NSArray<ArcAccessibilityTreeNode *>`
  (nil becomes empty), not one node. Return an array (presumably the root,
  children nested). `setAccessibilityOverrideActive:` is the per-contents
  switch for automation (web-contents accessibility for that contents only,
  until NO); `ensureBasicAccessibilityEnabled` is global. The call is
  synchronous and an empty result is accepted, so keep enable-on-first-call
  and return empty until the renderer has sent the tree. Differs (return
  type). Confidence: high for the type, low for call order.

### 12.5 Media, tab traits, notifications, extension tabs (Q94 to Q98, Q110)

- **Q94 trait 13.** The app's tab trait enum ends with WebRTC connected (13).
  Set it while any frame of the tab uses WebRTC in Chromium's own sense (an
  open `RTCPeerConnection` or data channel; performance manager's
  `PageNode::UsesWebRTC`), clear it on `close()` of the last one or when the
  document goes away; publish a new `tabTraits` set when it flips. Differs.
  Confidence: low.
- **Q95 `skipUserActivationForPiP:`.** Never called in any stock trace and
  backed by no app setting or remote flag. If implemented, scope it to
  app-initiated entry: when the app requests PiP, deliver the media session
  `enterpictureinpicture` action with the activation or PiP token Chromium
  already grants, so the page's own request in that handler succeeds; never a
  general "no gesture needed" switch. Stored without effect is acceptable.
  Confidence: low.
- **Q96 `ignoreDisablePiPAttribute:`.** Stock sends 0 after every load in all
  traces, never 1. With YES, a window that opens and is immediately closed by
  Blink is worse than refusing: either exempt that app-initiated entry in the
  renderer or keep refusing up front. Page-initiated requests on such videos
  still reject. Confidence: medium for "0 in practice", low for stock's YES.
- **Q97 context ids.** The app never parses or compares
  `browserContextLocalID` / `browserContextQualifiedID`; it copies them and
  routes by `browserContext.id` (`isIncognito`, `directoryBasename`). It never
  reads `ArcNotification.id`, puts no profile or engine id into the system
  notification, and routes responses through the live `ArcNotification`
  object, so a response to a notification from an earlier launch cannot be
  routed by the app. Keep the current formats and a correct
  `browserContext`. Matches. Confidence: high (medium for the relaunch case).
- **Q98 icon.** Keep `iconURL` the page-provided icon, nil without one. The
  app has its own favicon attachment path for notifications
  (`faviconTempFileForPage:...`), so the favicon fallback is the app's.
  Fill `icon` from the page icon. Matches. Confidence: low.
- **Q110 extension tabs.** Stock, `chrome.tabs.create({url})` from a service
  worker with no `windowId`: the tab went into the browser current for the
  extension, the just-opened Little Arc browser (type 1) hosting the calling
  page; the engine sent `browser:extensionGroupIdForTabWithSessionId:` for the
  new tab, then `browser:didCreateNewWebContents:isActive:` YES, and the
  Little Arc window showed the page. The app never read `ArcBrowser.sessionId`
  or the `windowIdentifier` getter in any run, so extension window ids are
  invisible to it: use the browser's session id (Chromium's value)
  consistently across `chrome.windows`, `chrome.tabs` and events; honor an
  explicit `windowId` by announcing on that `ArcBrowser`; map `active` to
  `isActive`; `index` and `pinned` stay in the engine's tab model (the app
  owns placement). arc-alive's target choice matches; the gap is that it
  announced nothing. Differs. Confidence: high for the observed case, medium
  for windowId, low for index and pinned.

### 12.6 Import and DevTools (Q99 to Q104)

- **Q99 Keychain items.** "<product> Safe Storage" with the product as
  account for Chrome, Microsoft Edge, Brave, Vivaldi, Opera and Arc; Opera GX
  uses the Opera item (no separate product name in the stock framework).
  Standard Application Support directories per browser; stock also knows
  Chrome Canary's directory (presumably reported as Chrome). The app has no
  pre-prompt for Chromium-family Keychain access, so the system prompt
  appears during cookie, password and card categories; a denied prompt ends
  those categories with an error and the app carries on. Matches (Canary is
  the only addition). Confidence: high for item names, medium for
  directories, low for Canary and `appPath`.
- **Q100 `ArcImportType` and categories.** `ArcImportType` = the source id:
  2 Chrome, 3 Firefox, 4 Safari, 6 Edge, 7 Brave, 8 Vivaldi, 9 Opera,
  10 Opera GX, 11 Arc; other values read as unknown. Stock reports profile
  `type` 11 (local Arc) and 4 (Safari) in the VM; arc-alive reports 5 for
  every profile, which the app shows as unknown. `ArcImportCategoryType`
  bits: 0x1 history, 0x2 bookmarks and favicons, 0x4 cookies, 0x8 saved
  passwords, 0x10 search engines, 0x20 home page, 0x40 autofill form data,
  0x80 extensions, 0x100 payments (cards), 0x200 recent history, 0x400 not
  recent history, 0x800 session commands. The app's only import call passes
  the profile's `supportedCategories` minus 0x4 unless the user chose to
  replace cookies (or the target profile is new), minus 0x200, 0x400 and
  0x800 when 0x1 is set (else minus 0x800); `allowedExtensions` and targets
  nil, `skipExistingCookies` NO. There is no bookmarks-only import; the user
  picks bookmarks afterwards from `getImportedBookmarksTree:`. Suggested
  `supportedCategories`: Chromium family 0x1CF, Firefox 0x43, Safari 0x3.
  Differs (type 5, cards at 0x100). Confidence: high (low for the suggested
  masks).
- **Q101.** `availableExtensions:` delivers `NSArray<ArcExtensionInfo *>`,
  requested at launch per profile; the app uses it to find ad blockers.
  `allowedExtensions` is always nil and must mean "no filter": with 0x80
  requested, install the source's importable extensions and report them
  through the normal extension callbacks (the app then runs its ad-blocker
  step). `didImportSessionWindows:` has an empty app implementation and 0x800
  is never requested, so never sending it is fine. Differs (extensions).
  Confidence: high for classes and nil, medium for "nil = all", low for the
  install method.
- **Q102.** No app call of `initWithSafariExportedData:...` and no UI for it;
  a source 12 would be dropped. Keep it not offered. Matches. Confidence:
  high.
- **Q103.** The `for:` string is an opaque key: the app stores the DevTools
  object per profile under it, opens one standalone DevTools window per key,
  and closes it on `didCloseDevTools:` with the same key. Unique per window,
  identical in both calls, stable while open; the agent host id works.
  Targets (from Chromium): workers including extension service workers,
  targets without a tab, chrome://inspect. Matches. Confidence: high for the
  app's use, low for the targets.
- **Q104.** The app only ever answers `deny`, synchronously, when it has no
  handler; it never sends `accept` or `disable`. Make `disable` deny only
  (Chrome's Disable does not change the preference). Approval-mode remote
  debugging is effectively always denied; `--remote-debugging-port` works.
  Differs slightly, no app-visible effect. Confidence: high.
- **Amendments to 11.5 (Q73).** The app's
  `didImportLockDialogShow:withDialogBody:completion:` shows nothing and calls
  the completion with NO synchronously; the "Quit Firefox / Safari" UI is the
  app's own running-application check before import. If the engine sends the
  callback, treat NO as cancel for that profile. Each requested single bit
  gets one `didImportCategoryStart:` before its `didImportCategoryEnd:` (the
  app asserts on an end without a start), with the same `sourcePath`.
  Confidence: high for the lock dialog, medium-high for the pairing.

### 12.7 Metrics, tracing, crash keys, displays, sharing (Q105 to Q107, Q109, Q112, Q106)

- **Q112 CPU samples.** CPU and wakeup samples come in one
  `periodicHistogramSamplesAvailable:` every 120 s (Chromium's long power
  metrics interval), with every memory getter nil. Values are integers equal
  to Chromium's `PerformanceMonitor.AverageCPU10.*` samples: percent of one
  core times 100, averaged over the interval (445 = 4.45 %). On stock total
  equalled browser, and GPU, network, renderer, both extension kinds, AI
  service and `idleWakeupsTotal` were present with 0 (send 0, not nil).
  Wakeups: idle wakeups per second over the interval. Extension split per
  Chromium: persistent background page = persistent, else event. One
  usage-scenario total per interval: `averageTotalCpuWithNavigationPercent`
  was filled (equal to total) in intervals with navigations and nothing in a
  video interval; other scenario mappings, battery and background were not
  exercised. Memory samples come in separate, sporadic deliveries with CPU
  getters nil, in MB, per process then totals (Chromium's memory metrics
  emitter). Differs (units, memory delivery, scenario fill). Confidence: high
  for cadence and shape, medium for x100, low for unexercised scenarios.
- **Q109 crash keys.** No replay at observer registration (first callback
  15 ms later; earlier startup keys such as command-line switches never
  arrive). Each Chromium crash-key set is sent once; a key is re-sent only
  when its value changes (also back to an earlier value); unchanged repeats
  and clears are not sent; empty strings are sent as set. Keys and values
  are `NSString`. Keys seen: `keep_alive_registry`, `num-extensions`,
  `extension-1`, `num-component-extensions`, `component-extension-N`,
  `gpu-venid`, `gpu-devid`, `gpu_count`, `gpu-generation-intel`,
  `gpu-driver`, `gpu-psver`, `gpu-vsver`, `gpu-glver`,
  `SWVersion-old_FHType`, `SWVersion-new_FHType`, `ext_event_name`,
  `extension-function-caller-1`, `extensions-destructing_ext_func_name`,
  `nav_reentrancy_caller1-LoadIf_pending`, `SafeBrowsing-prefix_match`,
  `BFCacheMismatch-navigation_type`, `BFCacheMismatch-did_replace`,
  `SetBindings-bindings`, `SetBindings-bindings_`, `content-debug_label`,
  `ProfileKeepAlive-origin`, the `Autofill-*` form keys and
  `total-discardable-memory-allocated`, all Chromium's own keys with their
  usual formats. Differs (no replay at registration). Confidence: high for
  names and once-per-change, medium for no replay and no clears.
- **Q107 `frameForDisplayId:error:`.** Called only from the app's handler for
  `webContentsDidRequestEnterFullscreen:withDisplayId:requestingOrigin:`,
  which skips the call for -1 (`display::kInvalidDisplayId`) and otherwise
  passes Chromium's display id (the `CGDirectDisplayID` / `NSScreenNumber`).
  The app reads `rectValue`; nil plus error makes it request fullscreen
  without a frame. Keep `NSScreen.frame` in Cocoa coordinates. Matches.
  Confidence: high for class and id, low for the coordinate space with
  displays above or below the primary.
- **Q105 tracing path.** The app always passes an absolute path: it creates
  its trace directory, sets `filePath` to `<dir>/trace_log.perfetto-trace.gz`,
  then `setTracingDuration:` and `setPrivacyFilteringEnabled:`; it may zip the
  whole directory after `didCompleteTracing:` and never parses the file.
  Write a gzip Perfetto proto trace at exactly that path, finished before the
  completion callback. Matches. Confidence: high for the path, medium for
  the format.
- **Q106 cast and tab sharing.** (Cast part amended by 15.3: stock answers
  YES once the browser has a tab.) `cast` backs the app's Cast command; its BOOL
  is returned to the caller (presumably "dialog shown"). Stock reports
  `isCastEnabled` NO and never called it, so NO and nothing shown is
  stock-equivalent. `shareThisTab` / `stopSharingThisTab` are the app's
  "Share this tab instead" and stop buttons of its screen-share bar;
  `webContents:onShareThisTabStateChanged:` YES tells the app to offer
  "Share this tab instead" on that tab (an active switchable tab capture
  exists and this tab is not the captured one), NO when that ends. Matches
  if arc-alive offers no tab-capture switching, else differs. Confidence:
  medium (low for the `cast` BOOL).

## 13. Answers to implementation questions, fifth batch (2026-10-25)

Sources: the official Arc 1.170.0 (89123) release image, read-only (app-side
Swift type metadata, app strings; the framework's exported metadata for names
only; no engine code read); the stock boundary traces of integration rounds 2
and 3 (synthetic test pages only); the structure of the owner's archived
stock-written 1.170.0 user-data-dir (key names and counts; no personal
content); public Chromium 156.0.8078.48 source. Question numbers refer to
open-questions.md, "Implementation questions (handoff v5)". Scripts:
`tools/re/q-handoff5/`. "Differs" marks answers that contradict arc-alive's
current behavior as described in its question.

### 13.1 Input events (Q122 to Q125)

- **Shape (from the app's type metadata).** The app decodes `inputEvent` into
  a five-case enum with associated values: `click(id: Int)`,
  `input(id: Int, value: String)`, `selectionchange(id: Int, value: String)`,
  `copy(id: Int, value: String)`, `paste(id: Int, value: String)`. This is
  Swift's synthesized `Codable` form for enums, so the JSON is
  `{"<case>":{"id":n}}` for `click` and `{"<case>":{"id":n,"value":"..."}}`
  for the others. `id` must be an integer; `value` is a required string for
  the four valued cases (an empty string is accepted, a missing key is a
  decoding failure and the event is dropped). Unknown extra keys are ignored
  by synthesized decoding.
- **Q122.** Stock's `click` JSON has no `value` key: all three stock clicks
  in the traces were `{"click":{"id":n}}`, matching the type. arc-alive's
  `"value":""` decodes the same, but should be dropped to match stock.
  Differs (cosmetic). Confidence: high.
- **Q123.** `copy` and `paste` carry a string value with the same type as
  `selectionchange`; neither was exercised on stock, so the meaning is not
  observed. The current reading (selected text for copy, pasted plain text
  for paste, empty string when there is none) is consistent with the type and
  with `selectionchange` carrying the selection. Always send the `value` key.
  Matches. Confidence: high for the shape, low for the values.
- **Q124.** Not exercised on stock (the test pages had only text fields,
  buttons and links). The observed rule for non-editable targets is one
  `input` per key press with `KeyboardEvent.key`; a checkbox or select with
  focus is a non-editable target, so key presses on them giving the DOM key
  is consistent. Whether their DOM `input` / `change` events send anything is
  open. Keep the current behavior. Confidence: low.
- **Q125.** Not exercised on stock (no iframes on the input test pages). Ids
  are integers and behave like Blink DOM node ids, which are per renderer
  process, so ids from an out-of-process iframe can collide with the main
  frame's; the app keys nothing on `id` across events in any observed path.
  Keep reporting every frame of the primary page. Confidence: low.

### 13.2 Metrics and crash keys (Q117 to Q119)

- **Q118 memory deliveries.** Two stock memory dumps were traced (one at
  launch, one about 150 s in). Each produced three
  `periodicHistogramSamplesAvailable:` deliveries, every one with all CPU
  getters nil:
  1. per-process samples, at most one value per field: utility, browser,
     GPU, network service, and the first renderer or extension process;
  2. immediately after, a delivery holding only the next process of a type
     already used in the first one (a second renderer, or a second extension
     process);
  3. about 5 s later: the totals (`totalRendererMemoryFootprintMb`,
     `totalSharedMemoryFootprintMb`, `totalResidentSetMb`,
     `totalGpuMappedMemoryMb`, `totalTileMemoryMb`,
     `totalMemoryFootprintMb`) together with the remaining per-process
     samples (one more renderer, one more extension).
  So `rendererMemoryFootprintMb` and `extensionMemoryFootprintMb` are one
  value per process, never an aggregate (the aggregate is
  `totalRendererMemoryFootprintMb`: 81 against renderers of 28, 30 and 22).
  A delivery never holds two values for one field; when a second process of
  the same type reports, a new delivery starts. Never filled on stock:
  `totalPrivateSwapFootprintMb` (Chromium records swap footprint only on
  Linux, ChromeOS and Android), `aiServiceMemoryFootprintMb`,
  `audioServiceMemoryFootprintMb` and the four
  `memoryPressureWindowDuration*` samples. The pressure-window samples
  correspond to Chromium's macOS memory-pressure level reporter, which
  records only when the OS pressure level changes; none happened in the runs.
  Engine behavior: one delivery per batch of per-process samples with at
  most one value per field (start a new delivery when a field repeats),
  totals in a delivery of their own or with trailing per-process samples;
  swap and AI service nil on macOS; pressure-window durations only on a
  pressure-level transition. Differs (batching: arc-alive sends one delivery
  per process). Confidence: high for the field contents and the per-process
  meaning, medium for the batching rule and the 5 s gap.
- **Q117 usage-scenario totals.** Observed on stock: intervals with
  navigations filled `averageTotalCpuWithNavigationPercent`, and an interval
  with an embedded video playing filled no scenario total. That is exactly
  Chromium's long-interval scenario order mapped onto the five scenario
  getters, with scenarios that have no getter left nil:

  | Chromium scenario (`GetLongIntervalScenario`) | getter filled |
  |---|---|
  | zero window | none |
  | all tabs hidden (no capture or audio, audio, video capture) | `averageTotalCpuWhileInBackgroundPercent` and `idleWakeupsTotalWhileInBackground` |
  | video capture (camera) with a visible window | none |
  | fullscreen video, single monitor | `averageTotalCpuDuringFullscreenVideoPercent` |
  | embedded video, with or without navigation | none (observed) |
  | audio only | none |
  | navigation | `averageTotalCpuWithNavigationPercent` (observed) |
  | interaction (typing, clicks, no navigation) | `averageTotalCpuWithInteractionPercent` |
  | passive (idle visible foreground) | `averageTotalCpuWhenIdleForegroundPercent` |

  At most one scenario total per delivery. Matches, provided arc-alive's
  mapping is this table. Confidence: medium (high for navigation and
  embedded video, low for the rows not exercised).
- **Q119 empty crash-key values.** One stock crash key arrived with an empty
  value: `Autofill-observed_country`, sent as an empty `NSString`, alongside
  its sibling `Autofill-has_observed_country` after a form submission.
  In Chromium this is a scoped crash key whose value is the form's country
  field or the empty string when the form has none. So stock forwards the
  crash-key set call with the value as given, empty included, rather than
  reading Crashpad's annotation list; clears (scope exits) are not sent
  (12.7). Engine behavior: observe crash keys at the set call, forward an
  empty value as `@""`, keep not forwarding clears, and keep once-per-change
  (a change from a non-empty value to empty is a change). Differs.
  Confidence: high for the observed key, medium for the general rule.

### 13.3 Import (Q116, Q120, Q121)

- **Q120.** In every stock run the engine's user-data-dir held a single
  profile (`availableBrowserContextAttributes` count 1), already loaded and
  the import target, and `availableImportSourceProfiles:` still listed one
  profile of type 11 (Arc) next to one of type 4 (Safari);
  `availableExtensions:` was requested for both. So stock does not leave out
  the loaded or target profile. Matches. Confidence: medium (the VM had no
  other Arc data directory that could be the type 11 entry).
- **Q116.** The app's `ArcImportType` display switch has no Canary case
  (2 Chrome, 3 Firefox, 4 Safari, 6 Edge, 7 Brave, 8 Vivaldi, 9 Opera,
  10 Opera GX, 11 Arc), so a Canary profile can only be presented as type 2.
  Stock's framework knows Chrome Canary's data directory and product name
  (names only), so Canary is a separate source of type 2 named after the
  product; Chrome and Canary
  profiles under type 2 at the same time are expected. Not exercised (no
  Canary in the VM). Matches. Confidence: medium for type 2, low for the
  name and for how the app lists two type 2 sources.
- **Q121.** Not observable statically: upstream Chromium has no extension
  import (its importer item bits end at autofill form data), the app never
  filters `availableExtensions:` beyond its ad-blocker lookup and passes
  `allowedExtensions` nil, and a stock-written profile records no marker of
  an imported extension (all extension entries carry the usual location,
  `from_webstore`, `creation_flags` and `disable_reasons` keys). The
  `ArcExtensionInfo` fields the app reads include `enabled` and
  `fromWebstore`, so it can tell them apart. Suggested behavior until the
  experiment: install Web Store extensions by id from the store, skip
  unpacked ones (their folder belongs to the other browser's profile, and
  enabling developer mode is a security-relevant side effect the user did not
  ask for), and install extensions that are disabled in the source as
  disabled by the user. Differs (unpacked, disabled). Confidence: low.

### 13.4 Extension windows and tab events (Q115)

- The observed stock behavior in 12.5 (a `tabs.create` without `windowId`
  from a service worker went into the most recently activated browser, the
  Little Arc window) is Chromium's "current window" rule for extension
  functions: the dispatcher's window, else the last-activated browser of the
  profile. That requires each `ArcBrowser` to be a window that extension APIs
  enumerate, with activation order tracked.
- Engine behavior (recommended): register each `ArcBrowser` as an extension
  window. `chrome.windows.getAll` / `getCurrent` / `getLastFocused` return
  them with `id` = the browser's session id (as for `tabs.Tab.windowId`),
  `type` `normal` for main windows (type 0) and `popup` for Little Arc
  (type 1) and engine-created popups (type 2), `focused` true for the browser
  whose `NSWindow` (from `setWindow:`) is key, `state` and bounds from that
  window, `incognito` from the context. Tabs owned by a browser
  (`createWebContents:` on `ArcBrowser`, `takeOwnershipOfWebContents:`,
  extension-created tabs) belong to its tab list, so `tabs.onCreated`,
  `onUpdated`, `onRemoved`, `onAttached` / `onDetached` and
  `windows.onCreated` / `onRemoved` / `onFocusChanged` fire as in Chromium;
  `tabs.onActivated` fires on `activateTab:` and when the app makes a
  contents of that browser visible and focused. Contents created on
  `ArcBrowserContext` without a browser have no window (`windowId` -1) and
  send no tab events.
- Not observed on stock (no extension in the traces called the windows API
  or listened for tab events). Differs. Confidence: low (medium that stock
  exposes its browsers as extension windows).

### 13.5 Native context menu items (Q126)

- Stock's page-body menu (12.2) omits several items Chromium 156 builds for a
  Chrome browser window: Search with Google Lens, Send to Your Devices,
  Create QR Code, reading mode. So stock's engine builds Chromium's
  `RenderViewContextMenu` without those browser-window and Google-service
  items. Link, image, selection and editable-field menus were not exercised.
- Commands that open contents: Chromium runs Open Link in New Tab as a
  `NEW_BACKGROUND_TAB` navigation from the page's contents, Open Link in New
  Window as `NEW_WINDOW` and the incognito item as `OFF_THE_RECORD`. Through
  the contents' delegate these reach the app like page-opened contents, in
  Arc's disposition numbering (10.5, 11.2): new background tab 3 (the
  question's "disposition 3"), new window 5, incognito 8, announced with
  `didCreateNewWebContent:targetURL:disposition:`.
- Trap: Chromium 156's link menu also has Open Link in Split View, whose
  navigation is `NEW_SPLIT_VIEW` (12); the app stops with a fatal error on a
  disposition of 12 or more (10.5). The engine must not show that item (or
  must map it to 9, Arc's split view). Likewise leave out items that need a
  Chrome tab strip or window (tab-group and split submenus, Open Link as
  another profile's window unless the profile exists in the engine).
- Engine behavior: Chromium's menu as built without a Chrome browser window,
  minus Lens, Send to Your Devices, QR code, reading mode and split view;
  opening commands go through the contents' delegate as page-opened contents.
  Matches except for the split-view item. Confidence: medium for the
  dispositions and the split-view trap, low for the per-context item lists.
- Amended by 14.2 (Q130): stock's link menu (report 004) also has Open Link
  in Split View and Open Link in Little Arc, both the engine's own items, sent
  as dispositions 9 and 10.
- Amended by 15.1 to 15.3 (Q132): stock's image menu also has Capture
  Image... (engine item, `didCaptureImage:`) and Search <engine> for Image
  (Chromium's web image search, disposition 2), and its page menu's Cast...
  is enabled once a tab exists.

### 13.6 Tab trait 13 (Q127)

- The app's tab trait enum is Chromium's tab alert list shifted by one
  (1 media recording to 12 VR presenting) with one Arc addition at 13, whose
  case name in the app is "WebRTC connected". Chromium has no tab alert for
  WebRTC, so 13 is the engine's own signal. No stock trace used WebRTC.
- The name points at a live connection rather than Chromium's per-document
  `UsesWebRTC` flag. Suggested behavior: set 13 while at least one
  `RTCPeerConnection` in the tab is in a connected state (content's peer
  connection tracking reports each connection's state and its removal on
  `close()`), clear it when the last one closes, fails or the document goes
  away. Keeping Chromium's performance manager state (clears on document
  teardown) is acceptable until the experiment, since the app only shows an
  indicator. Differs (suggested). Confidence: low.

## 14. Answers to implementation questions, sixth batch (2026-10-25)

Sources: the official Arc 1.170.0 (89123) release image, read-only (app-side
call sites, Swift type metadata and switch tables; the framework's load
commands, segment sizes and symbol-table counts, and the presence of menu
labels only; no engine code read or disassembled); the stock boundary traces
of integration rounds 1 to 3 (synthetic test pages only); integration report
004; public Chromium 156.0.8078.48 source. Question numbers refer to
open-questions.md, "Implementation questions (handoff v6)". Scripts:
`tools/re/q-handoff6/`. "Differs" marks answers that contradict arc-alive's
current behavior as described in its question.

### 14.1 Announcing a restored tab (Q129)

- Observed on stock in three runs (rounds 1 to 3, steps `archive-tab` then
  `restore-closed`): `restoreWebContentsWithSessionId:` returns first, then
  `browser:didRestoreWebContents:withSessionId:` arrives on the main thread
  (it had returned 47 to 53 ms after the restore call returned). Nothing
  announces the contents earlier: no `browser:didCreateNewWebContents:isActive:`, no UI
  delegate callback, no `didCreateNewWebContent:` for it.
- Report 004 read the contents' class in that callback (a KVO subclass on
  stock) as "already observed before the callback". The boundary logger
  formats arguments after the call returns, so the class shows the state
  after the app's handler ran. Inside the callback the app wraps the contents
  and attaches itself: `setUIDelegate:`, the DevTools, media session,
  top band color, BoostIDE and navigation delegates, an observer on the
  navigation controller and on the thumbnails generator, a `diagnosticId`
  read and `ignoreDisablePiPAttribute:`; it also adds key-value observers,
  which is what turns the class into the KVO subclass. Then the engine sends
  `didChangeAvailableMediaActions:` and `webContentsRenderViewReady:` for the
  restored contents.
- The app does not load the restored contents: no `load...` call on its
  navigation controller in the step. The app's handler attaches every
  restored contents it is given, as long as the window that owns that
  `ArcBrowser` is still alive; it checks nothing on the contents first.
- So on arc-alive the plain class after the callback means the app's attach
  did not run for that object. Within the interface that happens when the
  callback reaches a browser delegate whose window model is gone (for
  example the delegate of a different `ArcBrowser` than the one
  `restoreWebContentsWithSessionId:` was called on), or when the callback is
  not delivered to `ArcBrowser.delegate` on the main thread. A blank page
  with the URL shown in the sidebar also points at a contents that never
  committed its restored entry.
- Engine behavior: on `restoreWebContentsWithSessionId:` create the
  contents in the receiving browser's context, restore the tab-restore
  entry's navigation history into it and start loading its current entry
  (as Chromium's tab restore does, without waiting for the app), give it the
  restore id as `sessionId`, and return. Afterwards, asynchronously on the
  main thread, call `browser:didRestoreWebContents:withSessionId:` exactly
  once on the delegate of that same `ArcBrowser`, with that contents and the
  requested id. Do not announce it any other way. `url`, `title` and the back
  and forward list must already reflect the restored entry when the callback
  runs, and title changes after the commit must be sent the usual way. The
  contents may be created hidden; the app shows it through `nativeView`.
  Differs (timing and target need checking; the callback and its arguments
  match). Confidence: high for the stock sequence, the absence of an earlier
  announcement and the app not loading; low for the arc-alive cause.

### 14.2 Open Link in Split View and in Little Arc (Q130)

- Both items are the engine's: their labels are in the framework, not in
  the app binary or any app resource, and the app returns NO from
  `willShowContextMenu:withElement:` and makes no call on the `ArcMenuModel`
  (report 004), so it adds nothing to the menu.
- The app's conversion of an engine disposition (the one converter used for
  `navigationDisposition`, the policy return and `didCreateNewWebContent:`,
  10.5) maps 9 to its split-view case and 10 to its Little Arc case. The app's
  Little Arc case carries an optional profile; for 10 the converter sets none,
  so the app picks the profile itself. No other engine value reaches the
  Little Arc case.
- Engine behavior: Open Link in Split View opens the link as page-opened
  contents with disposition 9 (as arc-alive does); Open Link in Little Arc
  does the same with disposition 10, announced with
  `didCreateNewWebContent:targetURL:disposition:` like the other opening
  commands (13.5). Item order on stock: Open Link in New
  Tab, New Window, Split View, Little Arc, Incognito Window, then Save Link
  As..., Copy Link Address, Inspect. Differs (Little Arc item missing).
  Confidence: high that both are engine items and for 10 being the app's
  Little Arc case; medium that the item sends 10 rather than opening a Little
  Arc window another way (no stock trace of the item).

### 14.3 Utility process memory samples (Q128)

- Chromium's memory metrics emitter records one private-footprint sample per
  process. Utility processes are split by service: the network service, the
  audio service and the CDM service each have their own histogram, every
  other utility process records a generic utility sample. Arc's
  `utilityMemoryFootprintMb` is that generic sample, `networkServiceMemory...`
  and `audioServiceMemory...` are the others (the audio one stays nil while no
  audio service process runs).
- Stock traces held one fully logged memory dump (round 2), whose first
  delivery had exactly one utility value (16 MB) next to the browser, GPU,
  network and first renderer values; no other traced run logged a memory
  dump in full. The run had no second generic utility process
  to tell the two readings apart.
- Engine behavior: one `utilityMemoryFootprintMb` per generic utility
  process, under the same batching rule as renderers and extensions (13.2):
  at most one value per field per delivery, so a second utility process
  starts a new delivery. Matches. Confidence: medium (per-process meaning from
  Chromium and the 13.2 rule; one utility process per dump observed).

### 14.4 Stock framework build (Q131)

Observable facts of the stock `ArcCore` binary (Mach-O load commands,
segment sizes, symbol-table counts):

| | stock arm64 | stock x86_64 | arc-alive `b772e12`, arm64 |
|---|---|---|---|
| `__TEXT` | 216.1 MB (code 196.6 MB) | 236.6 MB (code 215.6 MB) | 241.5 MB (code 218.0 MB) |
| `__DATA_CONST` | 10.2 MB | 10.3 MB | 12.2 MB |
| `__DATA` (vm / file) | 3.0 / 1.2 MB | 3.0 / 1.2 MB | 4.1 / 1.3 MB |
| `__LINKEDIT` | 0.7 MB | 2.2 MB | 3.4 MB |
| symbols (local / exported / undefined) | 2947 (0 / 259 / 2688) | 2953 (0 / 259 / 2694) | 3020 (1 / 300 / 2719) |
| function starts, data-in-code load commands | absent | absent | present |
| linked libraries | 67 | 67 | 67 |

- The universal stock binary is about 480 MB on disk (arm64 slice about
  228 MB), stripped of all local symbols.
- Official build: yes. Upstream Chromium adds `-Wl,-no_function_starts` and
  `-Wl,-no_data_in_code_info` on Apple platforms only when
  `is_official_build` is true, and strips at link time only then
  (`enable_stripping`). Stock has neither load command; arc-alive has both. In
  Chromium 156 an official macOS build with lld also turns on ThinLTO with
  optimizations, and by default PGO (phase 2, with the macOS profiles that
  ship in Chromium). Whether stock used PGO cannot be told from the binary.
- Order file: Chromium 156 uses order files only on Android, so a macOS
  build has none unless one is added downstream. Nothing observable suggests
  one.
- What a replacement needs: an official-configuration build
  (`is_official_build=true`, ThinLTO, default PGO profile acceptable,
  stripped, no function starts) of about 216 MB `__TEXT` on arm64, with
  `__DATA_CONST` and `__DATA` no larger than stock's (dirty pages there count
  in every process that maps the framework, helpers included). arc-alive's
  25 MB more `__TEXT` alone is less than the measured RSS gap; resident
  framework pages depend on how scattered the code touched at startup is,
  which ThinLTO and PGO reduce. Confidence: high for the sizes and the
  official-build reading; medium for its effect on RSS.

## 15. Answers to implementation questions, seventh batch (2026-10-25)

Sources: the official Arc 1.170.0 (89123) release image, read-only (app-side
call sites and delegate implementations; for the framework only where menu
labels occur, in the binary or its English locale resources; no engine code
read or disassembled); the stock boundary traces of integration rounds 1 to 3
(synthetic test pages only); integration reports 005 and 006; public Chromium
156.0.8078.48 source. Question numbers refer to open-questions.md,
"Implementation questions (handoff v7)". Scripts: `tools/re/q-handoff7/`.
"Differs" marks answers that contradict arc-alive's current behavior as
described in its question or in report 006.

### 15.1 Search for Image (Q132)

- The label is Chromium's own string: "Search $1 for Image" (title case,
  `$1` the default search engine's short name), present in the framework's
  English locale resources; the app has no such label. It is Chromium's
  "search web for image" command, not the Lens command (whose label, "Search
  Image with $1", stock does not show).
- Chromium 156 adds it only when `GetImageSearchProvider()` returns an
  engine, and that function returns nothing without a Chrome browser window.
  Stock's engine therefore lifts that one condition and keeps the others:
  the clicked element has image contents, search is allowed by policy, the
  default search engine has a valid image search URL (Google and Bing in
  Chromium's prepopulated list; not DuckDuckGo, so the item is then absent),
  and the plain web command is used, never Lens.
- Choosing it runs Chromium's search by image: the engine asks the renderer
  for the image (downscaled thumbnail as Chromium does, at most 600 by 600),
  fills the engine's image URL and POST parameters, and opens the result as
  a browser-initiated POST navigation in a new foreground tab. Through the
  contents' delegate this reaches the app like the other opening commands
  (13.5): page-opened contents with Arc disposition 2, announced with
  `didCreateNewWebContent:targetURL:disposition:`; the target URL is the
  engine's image search URL (for Google, its search-by-image upload
  endpoint). No app callback is involved.
- Vendor service: the request goes to the user's default search engine,
  exactly as in Chromium, with no API key. The replacement must not embed
  any vendor key and must not route it through Lens or any other service.
- Position: Chromium's, in the image block after Copy Image Address.
  Differs (item missing). Confidence: high for the label and that it is the
  engine's search-web-for-image command; medium for the disposition and the
  item's position (no stock trace of choosing it).

### 15.2 Capture Image (Q132)

- An engine item: the label is in the framework binary, like Open Link in
  Little Arc and Open Link in Split View (14.2), not in the app binary or its
  resources as a menu label. Chromium has no such item.
- The interface carries exactly one path for it: the app's UI delegate
  `webContents:didCaptureImage:` (`NSImage *`). The app's main web-contents
  delegate forwards the image to the owner of that tab; the tabless
  delegate ignores it. The app has its own captured-image view with copy,
  save (with a default file name for an image captured from the web) and
  share actions, which is what the ellipsis in "Capture Image..." leads to.
- Engine behavior: show "Capture Image..." in the image menu when the
  clicked element has image contents. On choosing it, obtain the clicked
  image's decoded bitmap from the renderer (as Copy Image does, full size,
  not the search thumbnail), convert it to an `NSImage` (size in points at
  the image's natural size), and call `webContents:didCaptureImage:` once on
  the main thread on the contents' UI delegate. No navigation, no new
  contents, no disposition. If the bitmap cannot be obtained, send nothing.
- Differs (item missing). Confidence: medium that the item ends in
  `didCaptureImage:` (the only matching interface path; no stock trace of
  choosing it); low for full size versus a thumbnail and for the position
  (report 005 lists the items but not their order).

### 15.3 Cast and `isCastEnabled` (Q132, report 006 row; amends 12.7)

- When the app asks: `-[ArcBrowser isCastEnabled]` is read each time the
  app opens its command bar (together with the search engines and
  `isJavaScriptFromAppleEventsAllowed`), to decide whether to offer its
  Cast command. 12.7 saw only NO because those runs never asked after a tab
  existed.
- Stock answers, in all three traced runs: NO at startup and on every ask
  before that browser's first `createWebContents:`, YES on every ask after
  it (report 005's "about 25 s" is when the first tab was created). Nothing
  time-based. This matches Chromium's rule for the Cast command
  (`CanRouteMedia` and the menu's `IsRouteMediaEnabled`): the Media Router
  is enabled for the profile (feature on, not disabled by policy) and the
  browser has a current contents with no web-modal dialog showing.
- Engine behavior: YES when the Media Router is enabled for the browser's
  context and the browser holds a live contents (the one most recently made
  visible) with no web-modal dialog; NO otherwise, in particular before its
  first contents exists.
- The page menu's Cast... item is Chromium's own Cast command, enabled by the
  same rule for the contents clicked; stock shows it enabled once a tab
  exists. `-[ArcWebContents cast]` (the app's Cast command, on the current
  tab) and the menu item do the same thing: open Chromium's Cast dialog for
  that contents. Without a Chrome browser window Chromium places the dialog
  centered at the top of the contents' bounds, which is what the engine
  should do. `cast` returns YES when the dialog was created by the call, NO
  when it was already showing (brought to front) or could not be created.
  No app callback follows; the dialog is the engine's own window.
- Vendor service: device discovery and casting use the local network (the
  system may ask for local network access the first time), with no API key;
  the replacement must not embed any key. Casting to a device needs no
  service beyond what Chromium's Media Router itself contacts.
- Differs (`isCastEnabled` always NO, item disabled). Confidence: high for
  the observed answers and when the app asks; medium for "live contents" as
  the exact condition (no stock trace with all tabs closed again) and for the
  dialog placement; low for the `cast` BOOL (unchanged from 12.7).

### 15.4 `setThemeColor:` (report 006 row)

- Stock in three traced runs: one call per change of the page's theme color,
  never one per load. On the test site only `index.html` declares a theme
  color. New tab with `index.html`: `ArcColor`. Navigate to `page2.html`:
  nil. Back: `ArcColor`. Forward: nil. Reload of `page2.html`: no call. New
  tabs with pages without a theme color: no call (the initial value is
  already nil). Each call comes about 20 ms after `didFinishNavigation:`,
  after the page painted.
- arc-alive (round 3 trace, same steps): nil at commit and then the color
  for the same load, nil twice for one load of `page2.html`, and so on;
  report 006 counts 19 nil against stock's 0 in its steps.
- This is Chromium's `WebContentsObserver::DidChangeThemeColor` contract:
  `WebContentsImpl` notifies only for the primary page, only after its first
  visually non-empty paint, and only when the value differs from the last
  value sent.
- Engine behavior: set `themeColor` only from `DidChangeThemeColor`, with
  `GetThemeColor()` converted to `ArcColor`, or nil when the page has none.
  Do not reset it at navigation start or commit, and do not set it again with
  an equal value. Differs. Confidence: high.

### 15.5 `didDetermineSourceLanguage:...` (report 006 row)

- Stock in every traced run sent the callback only when a language was
  determined: (`@"English"`, NO, `@""`, NO) for `https://example.com/` and
  for `arc://history/`, about 60 ms after the load. For the local test pages (no `lang` attribute, little
  text) it sent nothing, in 15 stock runs. It never sent `@"und"`.
- arc-alive sends (`@"und"`, NO, `@""`, NO) for every local test page load
  (and English for example.com, as stock). Chromium returns `und` when
  neither the page's declared language nor a reliable model result exists.
- Engine behavior: on Chromium's language-determined event for the primary
  page, call the delegate only if the determined code is not `und`; pass its
  display name as today, translate disabled and an empty target while no
  translation key is configured (11.4, Q65). Send nothing for `und`.
  Differs. Confidence: high for "never `und`"; medium for pages without a
  declared language but with enough text for a reliable model result (not
  traced on stock).

## 16. Answers to implementation questions, eighth batch (2026-10-26)

Sources: runtime observation of the stock keep-alive copy of Arc 1.170.0
(89123) in the test VM (macOS 15.7.7), synthetic profile, local test site
and public sites only. Instruments: the boundary call logger (cap 200 calls
per selector), a second test-only logger that records the app's
autocomplete requests with the fields of every `ArcAutocompleteMatch` the
engine returns (read through their public properties), the app's
permission completions with their values and timing, and every tab-trait
set and change; listening UDP sockets per process (`lsof`), helper command
lines, the macOS network-extension log, `footprint`, `ps` and `vmmap
--summary` for memory. No engine code read or disassembled. Question
numbers refer to open-questions.md, "Implementation questions (handoff
v8)". Scripts: `tools/re/q-handoff8/`, test page
`tools/trace/testsite/webrtc.html`. "Differs" marks answers that contradict
arc-alive's current behavior as described in its question or in report 007.

### 16.1 WebRTC mDNS candidates and the Local Network prompt (Q133)

- Stock keeps Chromium's default: a page that creates a peer connection with
  a data channel and gathers candidates gets only mDNS host candidates
  (2 candidates, both `<uuid>.local`, no raw address). With
  `--disable-features=WebRtcHideLocalIpsWithMdns` the same page gets 2 raw
  host candidates, so the feature is on in stock and not among its fixed
  overrides. No helper or main-process command line names the feature.
- UDP 5353: nothing listens on it after launch (browser idle with its
  restored tabs, 10 s after the first window). The network service utility
  process (`network.mojom.NetworkService`) binds `*:5353` when the first page
  gathers candidates and keeps it bound for the rest of the session (still
  bound after navigating away and after the Cast dialog). No other Arc
  process binds it; opening the Cast dialog (Media Router discovery) added
  no other 5353 listener.
- macOS attributes the access to the app: the network-extension log shows
  `LocalNetwork: found bundle id company.thebrowser.Browser` events at the
  moment of the first candidate gathering and none earlier in the session.
  macOS 15 keys its Local Network decision on the signing identifier, here
  the bundle identifier, which both keep-alive copies share; the VM already
  held a rule for that identifier (multicast denied) when stock was tested,
  so stock showed no alert. Stock would therefore raise the same prompt on
  its first WebRTC page on a machine without a decision. In round 7 the
  arc-alive copy ran first, so it met the undecided state first; report
  007's "only arc-alive" does not separate the engines.
- With multicast denied, a page's loopback connection between two of its own
  peer connections never left `connecting` on stock (mDNS names cannot be
  resolved); with the feature disabled it connected. This is Chromium's
  behavior, not an engine difference.
- Answer: keep the feature on and bind 5353 lazily, as Chromium does;
  nothing local-network should start at launch. Matches (if arc-alive also
  binds only on WebRTC pages, as its question says). Confidence: high for
  the feature state and when 5353 is bound; medium that the round 7 alert
  came from order rather than an engine difference (the alert text was
  never captured).

### 16.2 Notification permission prompt left open (Q134)

Notification prompt from `Notification.requestPermission()` on the local
test page (request type 16, `quietUIReason` 0); every completion the app
made carried value 3. Observed sequences on stock:

| Situation | Calls, in order | Page result |
|---|---|---|
| Prompt open, the app opens and shows a new tab (the report 007 "moving on") | engine `webContentsClosePermission:` for the hidden contents; about 0.5 s later the app calls the pending completion with 3 | none: `requestPermission()` stays pending |
| Back to that tab | engine sends a new `willAskForPermission:` for the same contents, origin and type; the prompt shows again | still pending |
| Tab switched away and back again | `webContentsClosePermission:`, completion 3, then a new ask on return | pending |
| Esc on the prompt | completion 3 first, then `webContentsClosePermission:` in the same millisecond | "default" |
| A new ask arriving while the app is closing another tab's prompt | the app answers the new ask with 3 within 30 ms, before any close for it | "default" |

- Rule the stock engine follows (Chromium's permission request manager): when
  the contents is hidden it closes its prompt view
  (`webContentsClosePermission:`) but keeps the requests queued; a completion
  that arrives for an ask the engine has already closed is not a decision;
  when the contents becomes visible again it asks again with a new
  `willAskForPermission:` and a new completion. A completion with 3 that
  arrives while the ask is still open (Esc, or the app declining at once) is
  Chromium's ignore: the request ends and the page sees "default".
- So the engine tells the cases apart by its own order: did it send
  `webContentsClosePermission:` for this ask before the completion came.
  Differs (arc-alive resolves "default" on the 3 that follows its own close).
  Confidence: high for the observed sequences; medium that every hidden
  case (window minimized, Space switch) follows the same rule, since only
  tab switches were run.
- Not observed: a tab closed with its prompt open (the harness's close did
  not close the tab), a reload with the prompt open.

### 16.3 Typed-URL inline completion after a relaunch (Q135)

- Setup as report 007: three typed loads of `127.0.0.1:8765/page2.html?typed`,
  one of `index.html?other` and one of `127.0.0.1:8765/pa` (which itself went
  to `page2.html` by inline completion), quit, relaunch on the same profile,
  open the command bar, type `127.0.0.1:8765/pa` one key at a time.
- The app calls `autocomplete:...` once per keystroke with
  `preventInlineAutocomplete` NO every time, `startFresh` YES on the first
  key only, `cursorPosition` at the end of the text, empty keyword.
- Stock's result for `127.0.0.1:8765/pa` (first delivery not done, second
  done, same three matches in `combinedMatches` order):

| # | `matchType` | provider | `relevance` | `allowedToBeDefaultMatch` | `inlineAutocompleteText` | `hasTabMatch` |
|---|---|---|---|---|---|---|
| 0 | history-url | HistoryURL | 1413 | YES | `ge2.html` | NO |
| 1 | search-what-you-typed | Search | 850 | YES | empty | NO |
| 2 | history-url | HistoryQuick in the first delivery, HistoryURL in the done one | 1412 (1305 in the same session before the relaunch) | YES | `ge2.html?typed` | NO after relaunch, YES in the same session |

  `fillIntoEdit` and `contents` are the full URL without scheme; the first
  match is the default and has an inline completion. The app shows the
  field completed inline (to `page2.html?typed`, its own pick among the
  results, offered as Switch to Tab for an open tab) with the typed text as
  the second and third row.
- Stock therefore does complete inline after a relaunch. Report 007's stock
  observation came from text inserted in one step into a command bar that
  had not opened yet: in the rerun that path produced no `autocomplete:`
  call at all and no command bar. Typing key by key is the valid comparison.
- Answer: keep Chromium's controller as is with the app's
  `preventInlineAutocomplete`; arc-alive's inline completion matches stock.
  The app offers Switch to Tab from its own tab list even when
  `hasTabMatch` is NO, so arc-alive's "Error response" row first is the
  app ranking an open tab that matched the text (that 404 tab existed only
  in arc-alive's run), not an engine ranking difference.
  Matches. Confidence: high for the values; medium for the explanation of
  the report 007 difference.

### 16.4 Deferred experiments resolved: image menu and Cast (Q132a to Q132c; amends 15.1 to 15.3)

- Image menu on stock, right click on an 800 by 300 image with Google as
  default engine, items in order: Open Image in New Tab, Save Image As...,
  Capture Image..., Copy Image, Copy Image Address, Search Google for Image,
  separator, Inspect. Capture Image... sits between Save Image As... and
  Copy Image; Search Google for Image is last before the separator.
- Search Google for Image: `decidePolicyForNavigationAction:` with
  `navigationDisposition` 2 and `navigationType` 0, answered 2 by the app,
  then `didCreateNewWebContent:targetURL:disposition:` with target
  `https://lens.google.com/v3/upload` (one query parameter, `lm`); the new
  foreground tab showed Google's results page. So the request goes to
  Google's current image-search URL from Chromium's prepopulated engine
  data, which is a Lens upload endpoint; 15.1's "not Lens" holds for the
  command (no Lens overlay or side panel, no "Search Image with Google"
  item), not for the host. Use the default engine's image URL as Chromium
  has it. Confidence: high.
- Capture Image...: one `webContents:didCaptureImage:` with an `NSImage`, on
  the main thread, 2.3 s after the menu opened (the app's pick plus the
  image fetch), followed by the contents losing focus; no navigation, no new
  contents. The app showed its capture view over the page: the whole image
  at its natural aspect (all 800 by 300 of it, not the visible crop) with
  Send To, Save to Library, Copy, Save..., Send via iMessage..., Edit,
  Retake and New Easel. Confidence: high for the call; medium for full
  size (judged from the view, pixel size not logged).
- `isCastEnabled`: NO at launch and on the first command-bar open (no tab
  created yet in that window), YES on the next opens after the first
  `createWebContents:`, as 15.3. Choosing Cast... in the page menu opened
  Chromium's Cast dialog ("Cast tab", 320 by 184 points) as its own window,
  centered horizontally on the web view near its top. With Local Network
  access denied for the app the dialog still opened (no devices).
  Confidence: high.

### 16.5 Stock main-process memory on the browse-then-idle workload (report 007 finding 2)

Same workload as report 007's soak (round 5 soak script: 3 Spaces, about 25
tabs of local pages and public sites, Picture in Picture, a Little Arc
window, split view, extension popup, then 20 minutes of tab and Space
switching, scrolling, typing, downloads and short-lived tabs; 124 actions),
then 30 minutes with no input at all, main process sampled every 12 to 13 s.
One stock run.

| Point | Main RSS | Main footprint | Helpers | Total footprint |
|---|---|---|---|---|
| 70 s after launch (separate launch, nothing injected) | 270 MB | 100 MB | 3 | 215 MB |
| Soak start | 458 MB | 256 MB | 35 | 3065 MB |
| Soak 10 min | 478 MB | 241 MB | 34 | 3035 MB |
| Soak 20 min | 482 MB | 244 MB | 35 | 3033 MB |
| Idle 0 to 15.7 min | 478 to 482 MB | 243 to 244 MB | 34 to 35 | 2861 to 3025 MB |
| Idle 15.9 min to 30 min | 491 MB | 250 to 251 MB | 34 | 2893 to 2902 MB |

- During the soak the main process grows slowly (+24 MB RSS in 20
  minutes); footprint moves between 236 and 265 MB from sample to sample
  with no trend.
- Idle: flat to within 4 MB except one step of +13 MB RSS / +8 MB footprint
  between two samples 13 s apart, 15.7 to 15.9 minutes into the idle period,
  with no input; flat again afterwards. Nothing of the size of arc-alive's
  idle step (+159 MB RSS within one second, footprint to 387 MB) occurred in
  30 minutes. Report 007's stock daily-driver step (+128 MB RSS, +59 MB
  footprint at about minute 25, during activity) is the only stock step of
  that size seen so far, and it came during use, not idle.
- `vmmap --summary` of the main process (all images together, not only the
  framework): footprint 99.7 MB at startup, 243.4 MB after the soak,
  250.7 MB after the idle period, peak 292.8 MB. Dirty `__DATA` 9.3 MB
  then 9.9 MB, dirty `__DATA_CONST` about 0.1 MB, `__TEXT` and `__LINKEDIT`
  clean (resident 698 MB and 56 MB at startup, 578 MB and 46 MB after
  idle). IOSurface 21.5 MB at startup, 41.4 MB after the soak, unchanged
  through idle. Between the post-soak and post-idle snapshots the only
  dirty growth is shared memory (11.2 to 18.3 MB, 224 to 229 regions); the
  largest dirty region (memory tag 253) stays
  at 154 MB. So the small stock idle step is shared memory, not heap.
- Answer for the engine: stock's main process stays within about 15 MB
  across 30 idle minutes after this workload. A step of +150 MB or more
  while idle is not stock behavior. Confidence: high for this workload (one
  run, 143 idle samples); medium as a general statement.

### 16.6 Deferred experiment: tab trait 13 (Q127; amends 13.6)

- Stock, loopback page with two peer connections and a data channel (no
  media tracks), run with `WebRtcHideLocalIpsWithMdns` disabled so the
  connection can form in the VM: connected and open, then `close()` on both
  after 15 s, then a second and third page doing the same, one of them
  reloaded while connected. Every `setTabTraits:` on those contents and
  every change seen in the `tabTraits` the app reads: only the empty set at
  creation and at the first load, never 13 or any other trait, before,
  during or after the connection.
- So stock does not raise trait 13 for a data-channel-only connection. It
  may be tied to WebRTC media (not tested: a loopback call with tracks needs
  camera access in the VM). Revised suggestion: do not set 13 for
  data-channel-only peer connections. Confidence: high for data channels;
  the media case stays open.

## 17. Stock on arc-alive's browse_idle memory workload (2026-10-27)

Observed at runtime on 2026-10-27 by the Spec agent in the test VM
(`arc-lab`, macOS 15.7.7, 6 CPUs, 12 GB), stock 1.170.0 keep-alive copy,
synthetic profile `base-real`, only the UI driver injected (no call logger,
no test extension). Question Q136 in open-questions.md. Scripts:
`tools/integration/vm-browse-idle.sh`, `tools/integration/vm-site-frames.sh`.
Only process memory (`ps`, `footprint`, `vmmap --summary`), process counts,
process command lines and chrome:// page text were recorded; no engine code
read.

### 17.1 Workload

The same site list and timing as arc-alive's `browse_idle` host group
(`tests/host/scenario_browse_idle.m`, run by `tests/tools/hunt_memory.sh`
with `--browse-idle-seconds=120`): 5 tabs, 20 loads of 10 public sites
(Wikipedia "Web browser", Hacker News, MDN HTML, github.com/chromium/chromium,
BBC News, Stack Overflow questions, OpenStreetMap, YouTube, duolingo.com,
Reddit), each site twice in that order, one load about every 5.5 s, each tab
loaded 4 times; then every site tab hidden (a local page selected) and
120 s idle. The first 5 loads open the tabs, later loads navigate an existing
tab from the command bar. arc-alive's tab for each load differs slightly
(round robin there, sidebar order here); the site sequence and pace match
arc-alive's logged loads phase (about 107 s for 20 loads). Main process
sampled every 5 s: RSS, physical footprint, helper and renderer count.

### 17.2 Result: stock shows the same step

| Run | Before the step: footprint / renderers | Step at | Peak footprint | End of idle footprint / renderers | Main RSS before / peak |
|---|---|---|---|---|---|
| 1 | 208 MB / 23 | idle +10 s | 489 MB | 485 MB / 67 | 451 / 716 MB |
| 2 | 206 MB / 23 | idle +10 s | 264 MB | 260 MB / 45 | 446 / 504 MB |
| 3 | 208 MB / 22 | load 17 | 281 MB | 263 MB / 22 | 454 / 530 MB |
| 4 | 208 MB / 13 (load 15) | load 16 to 17 | 558 MB | 553 MB / 63 | 456 / 813 MB |
| 5 | 205 MB / 22 | load 17 | 674 MB | 646 MB / 66 | 445 / 916 MB |
| 6 | 198 MB / 12 | load 17 | 454 MB | 375 MB / 21 | 444 / 699 MB |
| 7 (extra) | 198 MB / 12 | load 17 | 714 MB | 697 MB / 69 | 451 / 970 MB |
| 8 (extra) | 210 MB / 23 | idle +10 s | 409 MB | 405 MB / 59 | 464 / 664 MB |

- Startup footprint 103 to 110 MB. Through the first 16 loads (0 to 15) every run
  follows the same path (about 200 to 230 MB, at most 37 renderers).
- Then, in 4 of the 6 planned runs (6 of 8 in all), the footprint jumps by
  250 to 510 MB within one or two 5 s samples, at load 17 (the second
  YouTube load) or about 10 s into the idle period, and the renderer count
  rises at the same sample from 12 to 23 to between 62 and 75 (main RSS
  "before" in the table is at load 15). The renderer
  process limit shown by chrome://process-internals is 72, so the burst
  reaches the limit. Runs 2 and 3 had a smaller step (+60 to +75 MB, 47 to
  52 renderers).
- After the step the footprint stays: within 3% for the rest of the 2 idle
  minutes in runs 1, 4, 5 and 7, even where renderers exit. In run 6 it
  falls from 441 to 375 MB when the renderers drop from 61 to 21, still
  175 MB above the level before the step. It never returned to the pre-step
  level in any run.
- The growth is in the main process's `Memory Tag 253` region (the tag of
  Chromium's own allocator): dirty 403 MB at the end of run 1, 566 MB at the
  end of run 5, against 154 MB after the report 007 soak workload (16.5).
  The system malloc zones stay at a few MB; shared memory 18 to 23 MB.
- No single site reproduces it alone: each of duolingo.com, YouTube, Reddit,
  OpenStreetMap and BBC News loaded in a fresh session gives 103 to 152 MB
  footprint and 2 to 5 renderers 40 s later. The burst depends on the
  sequence (5 tabs, second round of loads), not on one page.

Compared with arc-alive's logged hunt (4 of 6 runs, peaks 420 to 500 MB
footprint, then 340 to 370 MB): stock's step comes at the same point of the
workload, as often, and is at least as large (peaks 454 to 714 MB), from a
higher baseline (stock about 105 MB at startup, arc-alive's test host about
75 MB). It is Chromium behavior on this workload, not arc-alive-specific.
16.5's "not stock behavior" applies to an idle step after report 007's soak
workload, not to this one.

### 17.3 Process model and switches (stock)

- chrome://process-internals, General Info: Renderer Process Limit 72
  (soft limit, 12 GB VM), ProcessPerSite for main frames "on (limit 2)",
  Over Process Limit "No" (69 of 72 after run 1). Site Isolation: mode
  "Site Per Process"; isolated by default: `https://accounts.google.com`,
  `https://chrome.google.com`, `https://chromewebstore.google.com`
  (Built-in), nothing else.
- Command line (chrome://version and `ps` of the main process and all
  helpers): only the keep-alive's switches (`--disable-software-updater`,
  `--host-resolver-rules=...` mapping vendor hosts to NOTFOUND) and the
  harness's `--load-extension` / `--disable-features=DisableLoadExtensionCommandLineSwitch`
  when the test extension is used; `--flag-switches-begin --flag-switches-end`
  empty. No `--site-per-process`, `--disable-site-isolation-trials`,
  `--isolate-origins`, `--renderer-process-limit`, `--process-per-*` or
  `--single-process` in any stock process.
- chrome://version "Command-line Variations" (`?show-variations-cmd`): the
  engine's own feature overrides as forced field trials, with
  `--disable-field-trial-config`; the same set as 10.2 (for example
  `BackForwardCache` disabled through `ArcFeatureOverrideStudy_BackForwardCache/Disable`).
  None of them is a process-model or site-isolation feature.
- arc-alive's `LOG.md` names no site-isolation mode, process limit or
  process-model switch, and its test host's launcher passes none (it adds
  only keychain, scenario, extension, autoplay, host-resolver and the
  `--arc-alive-*` diagnostic switches). So no difference in process model is
  visible from the outside; the replacement should keep Chromium's default
  (site per process, memory-based renderer limit). Not checked here:
  arc-alive's own chrome://process-internals page.

## 18. Keyboard shortcut routing and the `arc://` scheme (2026-10-27)

Observed at runtime on 2026-10-27 by the Spec agent in the test VM
(`arc-lab`, macOS 15.7.7), stock 1.170.0 keep-alive copy against the
arc-alive copy at `4e83a42` (integration report 008), synthetic profile
`base-real`, local test pages and the local test extension (popup with a
text field). Questions Q137 to Q141 in open-questions.md. Scripts:
`tools/integration/vm-keys8.sh`, `vm-scheme8.sh`, `vm-schemehist8.sh`,
`keyprobe.m` (test-only logger of AppKit key and menu routing through the
Obj-C runtime: `sendEvent:`, `performKeyEquivalent:`, `keyDown:`,
`interpretKeyEvents:`, `sendAction:to:from:`, menu validation, with the
caller's image), `keys8-summary.py`, `scheme8-summary.py`. Keys were posted
as `NSEvent`s into the app's queue. No engine code read or disassembled.

### 18.1 How a key pressed in a page reaches Arc's menus (stock)

1. `-[NSApplication sendEvent:]` (the app's subclass, then AppKit) offers a
   Command key to the key window (`performKeyEquivalent:`). The app's window
   content view takes its own shortcuts first and returns YES without the
   page seeing the key: Cmd-L (`toggleOpenOmnibox:`), Cmd-T
   (`newWindowForTab:`), Cmd-W, Cmd-[ / Cmd-] (`navigateTabBack:` /
   `navigateTabForward:`), Cmd-Shift-T.
2. Otherwise the view walk reaches the engine's web content view
   (`RenderWidgetHostViewCocoa`), which, as first responder, returns YES to
   `performKeyEquivalent:` for every Command key and forwards the event to
   the renderer (`keyEvent:wasKeyEquivalent:`, `interpretKeyEvents:` yields
   `noop:`). The page gets `keydown` with `metaKey` true.
3. When the renderer reports the key as not consumed, the engine calls
   `-[NSMenu performKeyEquivalent:]` on `NSApp.mainMenu` with the original
   `NSEvent`, on the main thread, about 1 ms after the original
   `sendEvent:` returned (the key-up has been delivered by then). The call
   comes from ArcCore, not from AppKit, and is the only step between the
   page and the menu: no `Arc*` delegate method precedes it, and
   `didConsumeKey:...` is not sent for these keys (12.4: consumed keys only).
4. AppKit validates and matches the item and sends its action with a nil
   target (`sendAction:to:from:` from the menu item): Refresh the Page
   `reloadPage:`, Stop Loading (Cmd-.), Find... `arc_performFindPanelAction:`,
   Zoom In `zoomIn:` (Cmd-= and Cmd-+), Zoom Out `zoomOut:`, Zoom to Actual
   Size `resetZoom:`, Developer Tools `toggleDevTools:` (Cmd-Opt-I),
   JavaScript Console `javaScriptConsole:` (Cmd-Opt-J), View History
   `showAllHistory:` (Cmd-Y), Go to Sidebar Item n `switchToTab:` (Cmd-1 to
   Cmd-9), and the Edit items Select All `selectAll:`, Copy (the app's
   `copyAction:`, then `copy:`), Cut `cut:`, Paste `paste:`, Undo `undo:`,
   Redo `redo:`. The editing actions travel the responder chain to the web
   content view, which performs them in the page (cut empties the field and
   fills the pasteboard; paste inserts the pasteboard).
5. The app then calls the engine through the documented API, e.g.
   `-[ArcWebContentsNavigationController reload]` for Cmd-R (then
   `didStartProvisionalNavigation:`, `didCommitNavigation:`,
   `didFinishNavigation:`), `-[ArcWebContents setZoomFactor:]` (1.1, 1.25,
   1.0) for zoom.

Unconsumed keys without Command are passed to the main menu the same way
(Shift-Space, Down arrow seen); nothing matches and they have no further
effect beyond the page's default action (scrolling happened in the page).

With focus in the sidebar (a sidebar collection view is first responder) or
in the command bar (`NSTextView`), AppKit's own key-equivalent pass reaches
the main menu directly; the engine is not involved and arc-alive matches
stock.

### 18.2 Extension popups (stock)

The popup is its own key window (`BrowserExtensionWindow`) with a web
content view as first responder; keys follow 18.1 steps 2 to 4 unchanged:

- Cmd-A / Cmd-C / Cmd-X / Cmd-V / Cmd-Z in the popup's field: popup page
  `keydown`, engine to `NSApp.mainMenu`, the Edit action performed in the
  popup.
- Cmd-W: popup `keydown` (meta), engine to the main menu, Archive Tab
  (Cmd-W) sends `closeCurrentItem:`; with the popup window key the app
  closes the popup and the tab behind stays. The engine then sends
  `browser:didCloseExtensionPopup:` with the extension id, and the main
  window becomes key with the page view as first responder.
- Esc: handled by the popup contents (not via the menu); the popup closes
  with the same `browser:didCloseExtensionPopup:`.
- Cmd-R: the menu matches Refresh the Page and returns YES; the page behind
  is not reloaded.

### 18.3 arc-alive difference (integration report 008, finding 1)

Steps 1 and 2 are identical (same views, same YES, the page sees the same
`keydown`), step 3 never happens: no `performKeyEquivalent:` reaches the
main menu from the engine, so no action is sent and no engine call follows.
Affected: every menu shortcut while a page or popup has focus (Cmd-R, Cmd-.,
Cmd-F, Cmd-G, zoom, Cmd-Opt-I/J, Cmd-Y, Cmd-1 to 9, Cmd-A/C/X/V/Z,
Cmd-Shift-Z, popup Cmd-W). Choosing Edit > Paste from the menu works on
arc-alive, so the commands themselves are intact.

### 18.4 The `arc://` scheme (stock)

- Autocomplete: typed `arc://<host>` is a URL. The first match is
  url-what-you-typed with destination `arc://<host>/` (canonical, trailing
  slash), relevance 1203, ahead of search-what-you-typed (850); typing
  `arc://settings` also offers `arc://settings/autofill` and
  `arc://settings/clearBrowserData` (the app asks `favicon:completion:` for
  them).
- The app passes the URL through unchanged: `load:initiatorOrigin:` with
  `arc://<host>/` (or `chrome://<host>/` when that was typed; URL events pass
  `arc://version` without the slash).
- The engine loads the `chrome://<host>` WebUI page and reports the virtual
  URL in the `arc` scheme: KVO `url` is `arc://<host>/` for `arc://` and for
  `chrome://` input alike; path, query and fragment are kept
  (`arc://settings/searchEngines`, `arc://version/?x=1#frag`, and the page's
  own fragment change `arc://inspect/#devices`). The command bar therefore
  shows `arc://` even for typed `chrome://`.
- Title sequence: the first title delivered is the `chrome://` spec without a
  trailing slash (`chrome://settings`, `chrome://version/?x=1#frag`), then
  the page's title (Settings, Extensions, History, Download History, About
  Version, Experiments, "Inspect with Chrome Developer Tools", "Chrome URLs"
  for `arc://about`, "Settings - Manage search engines and site search").
- Callbacks: the usual start, commit, finish; reload of an `arc://` page
  reloads it with the same `url`.
- `arc://newtab`, `arc://new-tab-page` and `chrome://newtab`: start, then
  `didFailProvisionalNavigation:withError:`; titles "New Tab", then
  `chrome://new-tab-page/`; no page. `arc://no-such-page`: provisional
  failure, titles `chrome://no-such-page` and `chrome://no-such-page/`.
- URL event (`GURL`) `arc://version` or `chrome://version`: opens a Little
  Arc window with About Version, `url` `arc://version/`.
- Renderer-initiated: a page link to `arc://version` or `chrome://version`
  does nothing (no navigation callback). `window.open("arc://version")` from
  a click returns a window; the app gets
  `didCreateNewWebContent:targetURL:disposition:` with target
  `about:blank#blocked`. `window.open("chrome://version")` returns null and
  creates nothing.
- History: neither scheme is recorded (the history page shows only web
  visits).
- Branding: the version page labels the product "Arc" with The Browser
  Company's copyright line, and the sidebar shows Arc's icon for it.

### 18.5 arc-alive difference (integration report 008, finding 2)

`arc` is not a known scheme: autocomplete offers only search matches
(search-what-you-typed 1300 and suggestions), the first typed
`arc://settings` was loaded as `arc://settings` and failed provisionally,
and every later typed `arc://...` became a Google search (also entering
history). `chrome://<host>` loads with `url` `chrome://<host>/`;
`chrome://newtab` loads a New Tab page; a page link to `arc://` starts a
navigation that fails; `window.open("arc://version")` reaches the app with
target `arc://version`, disposition 2. The version page says Chromium.

## 19. Arc 1.171.0 to 1.174.3, static (2026-11-25)

Sources: the ten official release archives 1.170.0 to 1.174.3 (hashes in the research repository's release manifest), extracted to scratch copies and never launched. Read: Obj-C metadata of the app and of ArcCore (arm64 slices), the app's call sites into ArcCore and the app's own delegate implementations, Swift conformance records, framework strings (names and messages only) and the C headers ArcCore ships under `Resources/arc/services/`. No engine code was read or disassembled. Interface results are in arccore-interface.md, "Releases after 1.170.0"; this section holds the evidence. Scripts: `tools/re/q-handoff12/`.

### 19.1 Versions and linking

- ArcCore `CFBundleShortVersionString` per release: 156.0.8078.48 (1.170.0), 156.0.8078.74 (1.171.0), 157.0.8103.39 (1.172.0, 1.172.1), 157.0.8103.51 (1.172.2), 157.0.8103.79 (1.173.1), 158.0.8127.37 (1.174.0 to 1.174.2), 158.0.8127.89 (1.174.3). The framework's `LC_ID_DYLIB` current version is `<build>.0.<patch>` and the app's `LC_LOAD_DYLIB` records the same value as compatibility version.
- Imports: the app binds 67 ArcCore symbols in 1.170.0 to 1.173.1 and 59 in 1.174.0 to 1.174.3 (the eight ranking and nomic-embed classes dropped; same four C symbols). ArcCore exports 259 symbols in 1.170.0 and 260 from 1.171.0 on (`_OBJC_CLASS_$_ArcImportLockDialogData` added); none removed.
- Unchanged in all ten: install name, strong load command, framework bundle identifier and executable name, minimum macOS 13.0, the framework's top-level layout, the helper app set and the file list of `Libraries/`.

### 19.2 Interface diff method and result

Class, category, method and property lists of every `Arc*` class in ArcCore, and every `Arc*` protocol in both binaries (with the app's extended type encodings), compared release to release, plus the set of ArcCore selectors in the app's selector references. Differences are exactly the twelve rows of the table in arccore-interface.md; 1.172.0, 1.172.1, 1.172.2, 1.174.1, 1.174.2 and 1.174.3 show no interface difference to their predecessor. The ArcCore metadata of 1.172.1, 1.172.2, 1.174.1 and 1.174.2 was not dumped (their app binaries show no change in what they use, and their engine versions repeat or are patch builds of a dumped one).

### 19.3 App-side use of the additions

- Every new selector the app references is sent from a thin ADK wrapper with no `respondsToSelector:` check: compact-Bert from three Swift `async` functions (continuation-based) in the `ArcAIService` wrapper; `stringFeatureValue:` from an `ADKApplication` method whose result goes through `String._unconditionallyBridgeFromObjectiveC` (nil becomes `""`); both Web Store install selectors from the app's `BrowserContext` protocol implementation (two call paths for the new one, four for the old one, all with `unattended` YES); `claimForBrowserUse:` / `releaseFromBrowserUse:` from two `throws` methods of `WebContentChromium` that convert NO into a Swift error with `_convertNSErrorToError` and are entries 51 and 52 of its `WebContent` protocol witness table.
- Callers of those wrappers were not resolved: they are reached only through Swift dynamic dispatch (class method tables, protocol witness tables, async function pointers). A scan for witness-table calls with the expected throwing-call shape found no genuine call for the claim and release entries (one candidate turned out to be an unrelated call), and no method-table call was found for `stringFeatureValue:`. They may be dormant in these builds; that is why Q142, Q143 and Q145 are open.
- Block types recovered from the app's block literals: compact-Bert load `void (^)(NSInteger)`, loaded `void (^)(BOOL, NSInteger)`, classification `void (^)(NSArray *, NSInteger)`; Web Store install with details `void (^)(NSString *, NSUInteger, NSInteger, NSInteger, NSInteger, NSInteger)`. Compact-Bert model and config paths come from `URL.path`; no model file ships in the app bundle.
- `ADK.ImportDelegate` implements `didImportLockDialogShow:completion:` from 1.171.0 on and not the 1.170.0 three-argument method. The implementation logs one line and calls the completion with NO synchronously, never touching the data object, exactly like the 1.170.0 method (12.6). The app never sends `dialogTitle`, `dialogBody` or `confirmButtonCaption`.
- Not referenced by any of the ten app binaries: `addBrowserPolicyChangeCallback:error:`, `removeBrowserPolicyChangeCallback:error:`, `pasteText:completion:`, and the `ArcImportLockDialogData` class symbol.

### 19.4 Strings and headers

- Framework messages present from 1.173.1 on, next to the two new selectors: "already claimed for browser use", "not claimed for browser use", "browser use helper is not found". Absent in 1.172.0.
- App strings: `browserUseSafetyReport` (1.174.x only, an analytics field); `browse-for-me-enabled` and `browse-for-me-pip-enabled` flags (all ten); five analytics attribute names added in 1.171.0 in one table: `extensions.sandboxUnpackFailureReason`, `extensions.crxCopyInitialFailure`, `extensions.crxCopyInitialWin32Error`, `extensions.crxCopyFallbackResult`, `extensions.crxCopyFallbackWin32Error`.
- `Resources/arc/services/ai/public/mojom/ai_service.mojom-c_api.h` gains `AIService_LoadCompactBertClassifier(handle, model_file_path, config_file_path, maximum_token_count, callback(AIServiceError))`, `AIService_IsCompactBertClassifierLoaded(handle, callback(AIErrorOrLoaded*))` and `AIService_GetCompactBertClassificationFor(handle, input, callback(AIErrorOrClassification*))`; the bridge header and the content-conversion headers are unchanged.

## 20. Picture in picture (2026-11-26)

Observed at runtime on 2026-11-26 by the integration agent in the test VM
(`arc-lab`, macOS 15.7.7, 8 GB), stock keep-alive copies of Arc 1.171.0
(engine 156.0.8078.74) and 1.174.3 (158.0.8127.89) against arc-alive
157.0.8103.26 (1.171.0) and 159.0.8154.34 (1.174.3), integration report 010.
Synthetic profile `base-real`, the stored PiP frame default pinned before
every launch, `--autoplay-policy=no-user-gesture-required` on every copy so
the audible test videos start without engagement. Local test page
`pip10.html` (VP9/Opus files served with byte ranges, Media Session
handlers, two videos, a cross-site iframe, Document PiP) with a command
channel and an event log (`pipserver.py`); boundary calls through the call
logger; window lifecycle, geometry and the PiP members with struct
arguments or returns through `pipprobe.m`; Arc's PiP overlay driven with a
real cursor (one VNC session to the VM's own Screen Sharing, `vncd.py`)
because its controls only appear on hover. Questions Q150 to Q154 in
open-questions.md. Scripts: `tools/integration/vm-pip10.sh`, `r10lib.sh`,
`vm-build10.sh`, `pip10-diff.py`, `pip10-events.py`. No engine code read
or disassembled.

### 20.1 Who owns the PiP window

- The window is the app's: `ARCUI.MovableWindow` (app class), window level 3,
  collection behavior 0x105, style mask 0x88, not key, not hidden on
  deactivation. It is created and ordered in by the app the first time and
  closed by the app at the end of every session; a new window object per
  session.
- Inside it the app hosts the engine's `videoView` (stock class `PiPNSView`,
  layer-backed with a plain `CALayer`) under `PictureInPicture.PIPWindowContent`
  and draws every control itself in a SwiftUI overlay
  (`PictureInPicture.PIPOverlayHostView`). The overlay is invisible until the
  pointer is over the window: back to tab (top left), the source title (top
  middle), Minimize and Close (top right; they widen to labelled pills on
  hover), play/pause in the middle, -15 s / +15 s next to it when the page
  handles `seekbackward` / `seekforward`, and a progress bar at the bottom.
  Clicking the window makes an app-owned 10 x 10 `ARCUI.ProxyKeyWindow` key;
  the main window loses key status.
- The `videoView` frame stays 842 x 474 points (the first value it gets)
  while the window is 320 x 180; stock's picture fills the window anyway, at
  every session. Its first window is 320 x 180 at the bottom right of the
  screen, 10 points from the right edge, above the Dock; a moved window
  reopens where it was left (the app stores the frame in its defaults
  under `LastPiPPosition`, which survives profile restores).
- Before ordering the window in, the app reads `sourceElementBounds`
  (`{{0, 181}, {1572, 885}}` for a full-viewport video, window points of the
  source element at device scale) and receives
  `webContents:pipVideoResolutionChanged:` with the natural video size
  (640 x 360).
- The page sees `enterpictureinpicture` with a `PictureInPictureWindow` of
  the window's size, 320 x 180 (one run also showed 272 x 153, Q150), and no
  `resize` while the window keeps its size.

### 20.2 Session sequence (stock)

- Entry from the page (click, key, the media context menu): the engine
  sends `pipControllerCreated:` (one controller object per contents, reused
  for later sessions of that contents), `pipPlaybackStateChanged:` 0,
  `pipFeatureStateChanged:turnedOn:` for all eleven features (4 play/pause
  on; 3, 5 and 6 on as well when the page handles `nexttrack`,
  `previoustrack` and `skipad`; the rest off; repeated on every playback or
  action change),
  `pipFaviconImagesChanged:`, `pipSourceTitleChanged:` (the host); the app
  reads `mediaSession.pipController.videoView`, calls `play:` on the media
  session, and the engine sends `webContentsShowPiP:`. While PiP is open
  the app polls `mediaSession.position` about once a second and the engine
  repeats `pipSourceTitleChanged:`. Tab trait 10 (PiP playing) is set.
- Exit by the page (`document.exitPictureInPicture()`): only
  `webContentsHidePiP:`; the app closes its window.
- Exit by the app (overlay Close, Minimize, back to tab, returning to the
  source tab after an automatic PiP): the app calls
  `exitPictureInPicture:NO error:`; inside that call the engine sends
  `webContentsClosePiP:` and then `webContentsHidePiP:` twice, and the call
  returns YES. Minimize leaves the video playing in the tab; Close leaves it
  playing when the page has Media Session handlers and the app pauses it
  through `pause:` otherwise; back to tab also selects the source tab.
  This corrects 11.3 Q54 (a): `webContentsClosePiP:` is not only sent on
  contents destruction.
- Contents destroyed while in PiP (Archive Tab with Cmd-W, closing the window
  that holds the tab, closing a Little Arc window): `webContentsClosePiP:`,
  `webContentsHidePiP:`, then `webContentsPiPControllerDestroyed:`, all
  before `didCloseBrowser:...` when the browser goes too; the app closes the
  PiP window and the page sees `leavepictureinpicture`. Archive Tab from the
  menu first ends the session as an app exit (above), then the same three
  callbacks without a second hide.
- Replacement (a second video of the same page, or a video in another tab
  entering PiP): the old element gets `leavepictureinpicture`, the new one
  `enterpictureinpicture`; one PiP window at a time.
- Navigation away, reload, removing the cross-site iframe that holds the
  video: the session ends as a page exit (`webContentsHidePiP:` only) and
  the window closes. Removing the video element from the DOM does not end
  the session: no callback, the window stays and keeps playing until the
  next entry replaces it.
- Overlay play/pause, progress bar, -15/+15: through the media session
  (`play:`, `pause:`, `seekTo:error:` with whole seconds); a page with
  Media Session handlers gets `play`, `pause`, `seekto` (whole seconds),
  `seekbackward` / `seekforward` actions; without handlers the element
  itself plays, pauses and seeks.

### 20.3 Automatic PiP (stock)

- Switching away from a tab whose video is playing and audible (new tab,
  next or previous tab) makes the app call `requestPictureInPicture:` about
  3 s later, when the tab is hidden; the engine answers as for a page entry,
  and the page gets `enterpictureinpicture` while `visibilityState` is
  hidden. A page `enterpictureinpicture` Media Session action handler is
  delivered first and may request PiP itself.
- Muted and paused videos get no automatic PiP; a playing muted video is
  paused when its tab is hidden (no app call precedes the page's `pause`).
- Returning to the source tab ends the session as an app exit
  (`exitPictureInPicture:NO`), and the app calls `skipUserActivationForPiP:`
  with NO after every app-initiated entry and exit.
- PiP survives: a new window and closing it, another app becoming active,
  hiding Arc (Cmd-H) and unhiding, minimizing and restoring the main window;
  the PiP window stays at level 3 on the active space throughout.

### 20.4 Document Picture-in-Picture (stock)

- `documentPictureInPicture.requestWindow({width: 400, height: 300})` after a
  click: the engine creates a browser of type 3, the app sets its
  `windowIdentifier` to `DOCUMENT_PIP` and gets `didCreateNewBrowser:`; the
  engine then reports the new contents through the opener's
  `webContents:didCreateNewWebContent:targetURL:disposition:` with
  `about:blank` and disposition 4, the app reads `browserCreateParams`, and
  shows the contents in an `ARCUI.MovableWindow` of 400 x 300 at the stored
  PiP position. The page's PiP window reports 0 x 0 at open and then grows
  to 392 x 233 through `resize` events as the window animates in.
- Closing it from the page (`pipWindow.close()`): the engine sends
  `webContentsClosingImminent:withSessionID:`, `webContents:didCloseWithSessionID:`
  and `webContentsPiPControllerDestroyed:` for the PiP contents and the app
  closes the window. Closing the opener tab closes it the same way.

### 20.5 Rules for the engine (from 20.1 to 20.4)

- Stock 1.171.0 and 1.174.3 behave the same in every step of the round;
  nothing in this section depends on the release.
- The picture in `videoView` fills the bounds the app gives it (its window's
  content) from the first frame of every session, whatever the view's own
  frame is; the app never resizes the view to the window.
- Destroying a contents that is in PiP sends `webContentsClosePiP:`,
  `webContentsHidePiP:` and `webContentsPiPControllerDestroyed:` in that
  order, before the browser's close callback; without the hide the app's
  PiP window stays on screen and its controls stop working.
- `exitPictureInPicture:NO error:` from the app sends `webContentsClosePiP:`
  and then `webContentsHidePiP:` (twice on stock) before returning YES.
- The `PictureInPictureWindow` reported to the page is the app window's size
  (Q150), not the video view's frame.
- Document PiP contents are reported through the opener's
  `webContents:didCreateNewWebContent:targetURL:disposition:` with
  disposition 4 after `didCreateNewBrowser:` of the type 3 browser, never
  through `browser:didCreateNewWebContents:isActive:`.

## 21. Picture in picture follow-up, full screen and DRM (2026-11-26)

Observed at runtime on 2026-11-26 by the integration agent in `arc-lab`
(macOS 15.7.7, 12 GB), stock keep-alive copy of Arc 1.174.3 (engine
158.0.8127.89) against arc-alive 159.0.8154.34 (`fe3ea20`), integration
report 011. Same harness as section 20; profile `r11-2sp` (`base-real` with
a second Space "Two"). No engine code read or disassembled.

### 21.1 User resizing of the PiP window (stock; answers Q151, part of Q150)

- The app's PiP window resizes from its corners and edges with the real
  cursor (320 x 180 to 519 x 292 by the top-left corner, 551 x 310 by the
  left edge, down to 249 x 140), keeping 16:9. No boundary call is made
  during or after the resize: no `pipVideoResolutionChanged:`, no
  `sourceElementBounds` read, and the `videoView` frame stays 842 x 474.
  Stock's picture fills the window at every size.
- The page gets no `resize` on its `PictureInPictureWindow`, and its
  `width`/`height` stay at the entry size (320 x 180) until PiP ends. The
  next entry reports the new window size (249 x 140) and the app reopens the
  window at that size.

### 21.2 Spaces and full screen with PiP open (stock; answers Q153)

- Switching to another Arc Space (menu Spaces > Two) while a video is in PiP
  keeps the session and the window; the page turns `visibilityState`
  hidden. Returning to the source Space ends the session like returning to
  the source tab (`exitPictureInPicture:NO error:`, then
  `webContentsClosePiP:` and `webContentsHidePiP:` twice). Switching away
  from a Space whose current tab plays audible video starts automatic PiP,
  as a tab switch does.
- With the main window in macOS full screen (View > Enter Full Screen),
  entering PiP shows the window on the full-screen space; Ctrl-Left to the
  desktop and Ctrl-Right back keep it visible on both (collection behavior
  0x105). The page turns hidden on the desktop and visible again.
- Element full screen and PiP exclude each other: `requestPictureInPicture()`
  on a full-screen video leaves full screen first (`fullscreenchange`, then
  `enterpictureinpicture`); `requestFullscreen()` while in PiP ends PiP.

### 21.3 Full-screen callbacks (stock)

- Page `requestFullscreen()`: `webContentsDidRequestEnterFullscreen:withDisplayId:requestingOrigin:`
  (display -1, the requesting origin), then
  `browser:didChangeFullscreenState:initiatedBy:` with (1, 2).
- View > Enter Full Screen: `browser:didChangeFullscreenState:initiatedBy:`
  (1, 1).
- Esc while a page is full screen: the engine handles the key itself (the
  page gets no `keydown`), sends `webContentsDidRequestExitFullscreen:` and
  `browser:didChangeFullscreenState:initiatedBy:` (0, 0). Every exit sends
  (0, 0).

### 21.4 Document PiP opener policy (stock; adds to 20.4)

- Before creating the type 3 browser, the engine asks the opener's UI
  delegate `webContents:decidePolicyForNavigationAction:` with an action
  whose `url` is `about:blank`, `navigationDisposition` 4, `navigationType`
  4 and `referrer` the opener's URL; the app returns 4. After
  `didCreateNewBrowser:` and before
  `webContents:didCreateNewWebContent:targetURL:disposition:`, the app
  reads the new contents' `nativeView` and the browser's
  `browserCreateParams`, then shows the window. Without the policy question
  (arc-alive 159 `fe3ea20`) the app reads neither and shows no window.
- Tab traits of the new contents: {3} set after creation, then {} (stock).

### 21.5 DRM (stock keep-alive copy)

- `navigator.requestMediaKeySystemAccess('com.widevine.alpha', ...)`
  succeeds for mp4 (cenc, avc1, mp4a) and webm (vp9) configurations and
  `createMediaKeys()` resolves; `org.w3.clearkey` too; `com.apple.fps` is
  not supported. arc://components lists "Widevine Content Decryption
  Module", version 4.10.3112.0, among 19 components, downloaded at runtime
  with the keep-alive patch in place (its resolver rules and in-process
  blocks do not cover Google's update or download hosts).
- Vimeo video 76979871 plays; on an engine without Widevine the Vimeo
  player shows "Rights issue". Logged-out Spotify track pages offer no
  playback (sign-up dialog) on any engine.

## 22. Engine location, Widevine on a fresh profile, Esc, Document PiP (2026-11-26)

Observed at runtime on 2026-11-26 by the integration agent in `arc-lab`
(macOS 15.7.7, 12 GB), Arc 1.174.3 with the keep-alive login-bypass patch
on its stock engine 158.0.8127.89, against arc-alive 159.0.8154.34
(`c4f8b50`), integration report 012. Same harness as sections 20 and 21.
No engine code read or disassembled.

### 22.1 ArcCore.framework outside the app bundle (stock)

- With `Contents/Frameworks/ArcCore.framework` a symlink to a framework
  outside `Arc.app` (`/Users/Shared/...`), dyld loads the engine into the
  main process from the resolved path, and the engine starts its helpers
  through the bundle path (`Arc.app/Contents/Frameworks/ArcCore.framework/
  Versions/A/Helpers/<helper>.app`).
- The helpers then fail under the seatbelt sandbox, whose checks see the
  resolved path outside the bundle: the stock renderer helper
  (`Browser Helper (Aperitif)`) stops with EXC_BREAKPOINT in `ChromeMain`
  on every start, and the GPU process exits (`exit_code=5`) repeatedly; the
  main process keeps running with no usable renderer. On arc-alive the
  helper's own `dlopen` of `../../../../ArcCore` is refused with
  `file system sandbox blocked open()`, and the browser process ends with
  `GPU process isn't usable. Goodbye.`
- Consequence for an engine meant to be updated outside the signed bundle:
  the helper sandbox profiles must allow reading the framework's resolved
  location; stock does not.

### 22.2 Widevine on a fresh profile (stock)

- On a profile with no `User Data` (only a session file), arc://components
  lists 19 components at launch with Widevine at 0.0.0.0; the CDM is in
  `User Data/WidevineCdm/4.10.3112.0` within the first minute, with the
  keep-alive patch in place.
- A full license exchange works: Google's public Sintel Widevine DASH
  stream with the Shaka demo's no-auth license proxy plays (key system
  `com.widevine.alpha`, about 24 decoded frames per second, none dropped).
  The protected video surface is blank in screen captures.

### 22.3 Esc, full screen state and Document PiP (stock, unchanged; arc-alive differences)

- Stock behaves as in sections 21.3 and 21.4. arc-alive `c4f8b50` now sends
  `browser:didChangeFullscreenState:initiatedBy:` (1, 2) on page entry and
  (1, 1) / (0, 0) for window full screen, but Esc in page full screen is
  still delivered to the page as `keydown` and does not leave full screen.
- Document PiP on stock: the page's window is 0 x 0 at `requestWindow`
  resolution, then `resize` to 392 x 233; tab traits of the new contents
  {3}; when the opener tab closes with a Document PiP window open, the
  window closes and only the tab's own `didCloseBrowser:` (type 0) is
  sent, none for the `DOCUMENT_PIP` browser. arc-alive reports
  392 x 233 at once, sets {3, 10}, and sends that extra close.

### 22.4 App-side, relevant to signing (stock app)

- When Arc's defaults name an app icon (`currentAppIconName`), Arc writes an
  empty `Icon\r` file with `com.apple.FinderInfo`, `com.apple.ResourceFork`
  and `com.apple.quarantine` into the root of its own bundle at launch.
  `codesign --verify --strict` of the bundle fails afterwards ("resource
  fork, Finder information, or similar detritus not allowed"); the code
  signature and cdhash are unchanged.

## 23. External engine store, Esc, crash reporter, account and icon behavior (2026-11-26)

Observed at runtime on 2026-11-26 by the integration agent in `arc-lab`
(macOS 15.7.7, 12 GB), Arc 1.174.3 with the keep-alive login-bypass patch
on its stock engine 158.0.8127.89, against arc-alive 159.0.8154.34
(`3b380b0`), integration report 013. Same harness as sections 20 to 22.
No engine code read or disassembled.

### 23.1 ArcCore.framework outside the app bundle (arc-alive 3b380b0)

- With `Contents/Frameworks/ArcCore.framework` an absolute symlink into
  `/Users/Shared/...` (section 22.1 layout), arc-alive `3b380b0` runs
  normally: dyld maps the engine from the resolved path, helpers are
  started through the bundle path and come up sandboxed (GPU, renderer,
  network, storage and audio services, each with `--seatbelt-client`);
  browsing, media, picture in picture, downloads, web notifications and
  renderer crash dumps work. The earlier build (`c4f8b50`) still fails as
  in 22.1, so the behavior depends on the engine build, not on the layout.
- Replacing the framework behind the symlink does not change the app's
  cdhash; the "Arc Safe Storage" item stays readable with no prompt.

### 23.2 Esc in page full screen (arc-alive 3b380b0)

- Esc, as a synthetic AppKit key event or a real key, leaves page (element)
  full screen and the page receives no `keydown`, with
  `browser:didChangeFullscreenState:initiatedBy:` (0, 0), as stock
  (sections 21.3, 22.3).

### 23.3 Crash reporter location

- Stock 158.0.8127.89 starts no `chrome_crashpad_handler` process.
- arc-alive starts one with
  `--database=~/Library/Application Support/Chromium/Crashpad`; a renderer
  crash (`arc://crash`) leaves a `.dmp` in its `pending/` folder.
- `arc://sandbox` is not served by arc-alive (ERR_INVALID_URL); stock not
  checked.

### 23.4 PiP feature-state callback (stock and arc-alive, also in round 12 data)

- Stock sends `webContents:pipFeatureStateChanged:turnedOn:` for features
  0, 1, 2 and 10 again on every PiP and full screen transition (29 to 49
  calls per feature in one full screen pass); arc-alive sends it once per
  contents at start (3 per feature). Every call carries `turnedOn: 0` on
  both; nothing visible depends on it in these runs.

### 23.5 App side: account, sign-out and member document (stock app)

- Arc > Sign Out is an `NSMenuItem` with action `signOut:` and target
  `Arc.AppDelegate`, no key equivalent.
- The member document Arc subscribes to for the signed-in user is
  `users/<uid>` in Firestore; with that document present (all fields
  optional, report 012 A.3) Arc logs
  `[firebase] Successfully converted member` and sets no
  `shouldHandleRemoteUserConversionError`.
- Without a Firebase user for a stored session, Arc logs
  `Prompt user to sign out current session because Firebase UserID doesn't
  exist`, replaces the auth file with the signed-out object and shows
  "Sign In to Arc"; it also sets `shouldHandleRemoteUserConversionError = 1`
  and tries to clear Firestore persistence.
- Arc's strings name further sign-out entries in the calendar and mail
  preview context menus ("Sign out from google calendar account",
  "... outlook calendar account", "... outlook mail account"), reachable
  only with a Google or Microsoft account connected (not exercised), and a
  sync error message whose click signs out of Arc.

### 23.6 App side: the bundle icon (stock app)

- Arc calls `-[NSWorkspace setIcon:forFile:options:]` on its own bundle at
  launch also on a profile with no Arc defaults (section 22.4 saw it with
  `currentAppIconName` set). The result is an empty `Icon\r` with
  `com.apple.FinderInfo` (32 bytes) and a resource fork of about 92 KB, and
  root Finder info with only the custom-icon flag (byte 8 = 0x04).
- `codesign --verify --deep --strict` rejects Finder info and resource
  forks only on the bundle root; the same attributes on `Contents`,
  `Contents/Info.plist` or other items inside, and any
  other extended attribute, do not fail it. A resource fork on the main
  executable does.
