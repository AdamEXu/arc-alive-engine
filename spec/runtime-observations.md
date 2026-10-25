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
| `webContentsClosingImminent:withSessionID:` then `webContents:didCloseWithSessionID:` then `webContentsPiPControllerDestroyed:` | the same `ArcWebContents`; the first carries the tab's real `ArcSessionID`, **the second carries an invalid `ArcSessionID` (`identifier` -1)** | - |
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
| `ArcPermissionRequestType` 16 | first request from a page that asks for geolocation, then notifications |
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
