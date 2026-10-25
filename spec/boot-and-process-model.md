# Boot sequence and process model (Arc 1.170.0 / ArcCore 156.0.8078.48)

Scope: what a replacement `ArcCore.framework` must provide so that the unmodified `Arc.app` binary starts and runs. Everything here is observed from the outside: bundle layout, load commands, Info.plists, entitlements, the app's call sites and files on disk. Nothing is taken from ArcCore's implementation.

## 1. Linking contract

- The app has one load command for the engine: `LC_LOAD_DYLIB @executable_path/../Frameworks/ArcCore.framework/Versions/A/ArcCore`, compatibility version 8078.0.48, current version 8078.0.48. It is a strong (non-weak) import. dyld refuses to load a framework whose own compatibility version is lower than 8078.0.48, so the replacement must set `-compatibility_version` to at least `8078.0.48`. Its install name must be `@executable_path/../Frameworks/ArcCore.framework/Versions/A/ArcCore`.
- The app binds exactly 67 symbols from ArcCore (two-level namespace, all strong): 63 `_OBJC_CLASS_$_Arc*` class objects plus `_ArcErrorDomain`, `_CallWithEHFrame`, `_arcCategoryEnabledFlag`, `_emitTraceEvent`. Any missing one aborts the launch in dyld. The full list of the 63 classes is in arccore-interface.md (status "class symbol linked by the app").
- Both slices must exist: the app is universal (x86_64 + arm64) and so is ArcCore. Minimum macOS for both is 13.0 (`LC_BUILD_VERSION minos 13.0`).
- The framework uses the standard versioned layout: `ArcCore.framework/{ArcCore,Helpers,Libraries,Resources}` are symlinks into `Versions/Current`, and `Versions/Current -> A`.
- Framework `Info.plist` (in `Versions/A/Resources/Info.plist`): `CFBundleIdentifier = company.thebrowser.browser.framework`, `CFBundleExecutable = ArcCore`, `CFBundlePackageType = FMWK`, `CFBundleShortVersionString = 156.0.8078.48`, `CFBundleVersion = 8078.48`. The app does not read these keys itself (no string references), so they matter only to the framework's own code and to code signing.

## 2. Code signing and entitlements

- Every Mach-O in the bundle is signed by Team ID `S6N382Y83G` with the hardened runtime (`flags=0x10000(runtime)`).
- The app's entitlements do not include `com.apple.security.cs.disable-library-validation`, so library validation is on: the app process will only load an `ArcCore` signed by the same Team ID (or by Apple). A replacement framework therefore cannot be dropped into a stock, notarized Arc.app. Either the whole app is re-signed with the replacement's identity (which breaks the app's team-bound entitlements: iCloud container `iCloud.net.arc.sidebar`, keychain groups `S6N382Y83G.company.thebrowser.browser.{auth,webauthn}`, associated domain `webcredentials:arc.net`, push `aps-environment`, `web-browser.public-key-credential`, all backed by `embedded.provisionprofile`), or the replacement is signed by The Browser Company. This is a deployment constraint, not an API one, but it decides how testing can happen.
- App entitlements that the engine relies on at runtime: `com.apple.security.device.audio-input`, `com.apple.security.device.camera`, `com.apple.security.personal-information.location`, `com.apple.developer.web-browser.public-key-credential` (passkeys), keychain access groups above.
- Helper entitlements (from `codesign -d --entitlements`):

| Helper | Bundle id | Entitlements |
|---|---|---|
| `Browser Helper.app` | `company.thebrowser.browser.helper` | `com.apple.security.cs.disable-library-validation` |
| `Browser Helper (Renderer).app` | `company.thebrowser.browser.helper.renderer` | `com.apple.security.cs.allow-jit` |
| `Browser Helper (GPU).app` | `company.thebrowser.browser.helper` | `com.apple.security.cs.allow-jit` |
| `Browser Helper (Alerts).app` | `company.thebrowser.browser.framework.AlertNotificationService` | none |
| `Browser Helper (Aperitif).app` | `company.thebrowser.browser.helper` | `com.apple.security.cs.disable-library-validation` |
| `Browser Helper (Aperitif Renderer).app` | `company.thebrowser.browser.helper.renderer` | `com.apple.security.cs.allow-jit` |
| `Browser Helper (Aperitif GPU).app` | `company.thebrowser.browser.helper` | `com.apple.security.cs.allow-jit` |
| `Browser Helper (Aperitif Alerts).app` | `company.thebrowser.browser.framework.AlertNotificationService` | none |

  These match upstream Chromium's helper variants (plain, Renderer, GPU, Alerts) with "Chromium" replaced by the product name "Browser" and `CFBundleName` "Arc Helper (...)".
- `Resources/ArcCore.sig` (1452 bytes, DER certificate data) sits next to the framework binary, in the place where Chromium-based browsers ship a Widevine VMP signature for the framework. If that is what it is, protected-media playback (Widevine) in a replacement needs its own VMP signing arrangement. Unconfirmed; see open-questions.md.

## 3. Bundle contents the replacement owns

The app never references anything inside `ArcCore.framework` by path: no strings for `Helpers/`, `Browser Helper`, `.pak` files, `libaperitif`, `DevTools/protocol.json` or helper bundle ids appear in the app binary. So everything below is private to the framework and can be reorganized freely by a replacement, as long as the framework itself finds it:

- `Helpers/`: the eight helper apps above, plus `app_mode_loader` (Chromium app-shim loader for installed web apps; it `dlopen`s the framework and looks up `ChromeAppModeStart_v8`).
- `Libraries/`: `libaperitif.dylib` (exports only `AperitifCheckInitialized`; linked by the four Aperitif helpers), `libvk_swiftshader.dylib`, `libvulkan.dylib`, `vk_swiftshader_icd.json`, and preloaded component data (`MEIPreload`, `IwaKeyDistribution`, `PrivacySandboxAttestationsPreloaded`).
- `Resources/`: `resources.pak`, `chrome_100_percent.pak`, `chrome_200_percent.pak`, `icudtl.dat`, `v8_context_snapshot.{arm64,x86_64}.bin`, `gpu_shader_cache.bin`, `product_logo_32.png`, `install.sh` (stock Chromium "install from disk image" script), `app_mode-Info.plist` (template for web-app shims, bundle id pattern `company.thebrowser.browser.app.@APP_MODE_SHORTCUT_ID@`), `DevTools/protocol.json`, about 230 `*.lproj` locale folders, and the generated AI/content-conversion headers under `Resources/arc/services/...` (see arccore-interface.md, Enums).

## 4. Helper executables and `ChromeMain`

- The browser process is the Arc app process itself. The app binary does not import or call `ChromeMain`. It starts the engine through `ArcBrowserApplication` (section 5).
- Child processes use the helper apps. Two loading styles are present:
  - Standard helpers (`Browser Helper`, `(Renderer)`, `(GPU)`, `(Alerts)`) link only `libSystem` and `libsandbox`, `dlopen` the framework at `@executable_path/../../../../ArcCore` (from `Helpers/<Helper>.app/Contents/MacOS/` that resolves to `Versions/A/ArcCore`) and `dlsym` `ChromeMain`. This is upstream Chromium's `chrome_exe_main_mac.cc` pattern.
  - "Aperitif" helpers link `@executable_path/../../../../ArcCore` and `@executable_path/../../../../Libraries/libaperitif.dylib` directly and call `ChromeMain` and `AperitifCheckInitialized`. ArcCore contains a feature name `kAperitifHelpers` and the helper-name suffixes ` (Aperitif)`, ` (Aperitif Renderer)`, ` (Aperitif GPU)`, ` (Aperitif Alerts)`, so which variant is launched is decided inside the framework. A replacement can ship only the standard variants.
- `ChromeMain` signature is Chromium's: `int ChromeMain(int argc, const char **argv)`.
- Helper `Info.plist` requirements, all helpers: `LSUIElement = 1`, `LSMinimumSystemVersion = 13.0`, `LSFileQuarantineEnabled = 1`, `LSEnvironment.MallocNanoZone = "0"`, `NSSupportsAutomaticGraphicsSwitching = 1`, `CFBundleDisplayName = Arc`, camera keys `NSCameraReactionEffectGesturesEnabledDefault = 0`, `NSCameraUseContinuityCameraDeviceType = 1`. Alerts helpers add `NSUserNotificationAlertStyle = alert` and an `app.icns` icon so notification banners show the Arc icon.
- Child process kinds the app expects to exist (from its metrics field names): renderer, GPU, network service, utility processes for audio and storage, extension processes, and an "AI service" process (`ai_service_memory_footprint_mb`, `averageAIServiceCpuPercent`). Crash reporting for children is not done by a Crashpad handler (none is bundled); the app uses Sentry in-process and receives crash keys through `ArcCrashKeysReporter`.

## 5. Browser-process startup as driven by the app

1. `main` (app code) reads its `Info.plist`, creates `NSApplication` with principal class `Arc.BrowserApp` (see "NSApplication requirements" in arccore-interface.md), loads `MainMenu.nib`, and calls `-[NSApplication run]`. A `--use-mock-keychain` switch is handled here for tests.
2. From the app delegate, the ADK layer calls `ADKApplication.initialize(applicationSupportFolderURL:arcCoreCommandLineArgsForTest:arcCoreLoggingConfig:machineID:applicationID:features:)`, which:
   - builds an argv for the engine from the process arguments plus extra switches (logging switches such as `--enable-logging` / `--enable-logging=...` are assembled from `ArcCoreLoggingConfig`; test runs can inject more);
   - creates `ArcBrowserApplicationConfiguration` with `argc`/`argv`, `profilePath` (the Application Support folder, see section 6), `applicationID`, `isProduction`, `sessionRestorationPolicy`, `shouldLoadAllProfilesAtStartup`, `quitRunLoopOnTermination`, `userDefaultsSuiteName`;
   - creates `ArcBrowserApplication` with `init:`, installs the notification center and histogram delegate, calls `initialize:` with its `ArcBrowserApplicationDelegate`, installs crash-key and performance observers, applies feature toggles, checks `isEncryptionAvailable`, requests `getNonDefaultFlags:`, installs the accessibility observer (full order in arccore-interface.md, application area).
3. The ADK later calls `-[ArcBrowserApplication run]` (returns `NSInteger`). The delegate then receives `didInitializeBrowserProcess` and `didConnectToNetworkProcess`. Profiles are loaded (`loadBrowserContext:type:completion:` or all at startup when `shouldLoadAllProfilesAtStartup` is YES), session restore runs (`ArcBrowserContextDelegate didStart/Finish/SkipRestoringSession:`), and browsers are created or restored.
4. Quit: the app's quit path (`Arc/AppDelegate.swift` maps the result onto its own enum and asserts on unknown values) calls `tryToTerminate:`; the engine eventually reports `didQuitRunLoop` (and, with `quitRunLoopOnTermination`, stops the run loop).

Which component owns the main run loop between steps 1 and 3 was the main unresolved boot question. **Observed at runtime 2026-10-24 (see runtime-observations.md §2):** the main thread is named `CrBrowserMain`; `initialize:` runs synchronously on it and returns 0 (success), then `isEncryptionAvailable`, then `-[ArcBrowserApplication run]` is entered on the main thread and does not return (it blocks and owns the loop). The engine does not spin a private run loop: the main thread parks in the host AppKit/CoreFoundation event loop and Chromium's UI-thread task runner pumps through `-[NSApplication nextEventMatchingMask:...]` (the upstream `MessagePumpNSApplication`/`MessagePumpCFRunLoop` pattern), reached via the app's `NSApplication` subclass; the stock `-[NSApplication run]` IMP is never entered. It also cooperates with nested AppKit modal run loops. So a replacement must make Chromium's UI-thread task runner pump from the host-owned `NSApplication` run loop and block in `run` (not return after scheduling). The relative timing of `didInitializeBrowserProcess` / `didConnectToNetworkProcess` versus `run` is still open.

Requirements on the host environment that follow from this design:

- `NSApp` is the app's own class, conforming to `CrAppProtocol` / `CrAppControlProtocol`; the engine must not require or install its own `NSApplication` subclass, and must not replace the app's main menu, dock menu or app delegate (the app has its own `MainMenu.nib`).
- The app's `Info.plist` already carries the keys Chromium needs in the browser process: `LSEnvironment.MallocNanoZone = 0`, `NSSupportsAutomaticTermination = 0`, `NSSupportsSuddenTermination = 0`, `NSSupportsAutomaticGraphicsSwitching = 1`, `GPUEjectPolicy = wait`, the usage descriptions for camera, microphone, Bluetooth and location, `NSAppTransportSecurity.NSAllowsArbitraryLoads = 1`, URL schemes `http`, `https`, `mailto`, `arcBrowser`, and document types PDF/HTML/XHTML. The engine must not depend on keys that are absent (for example Chromium's `KSProductID` / Keystone keys; Arc updates with Sparkle).
- `CFBundleIdentifier` of the host is `company.thebrowser.Browser`. Chromium code that derives the keychain service name, the `NSUserDefaults` domain or the app-shim bundle id from the host bundle id must keep producing the values existing users already have (for example the "Arc Safe Storage" style keychain item that protects cookies and passwords), otherwise `isEncryptionAvailable` and existing cookie decryption break. The exact values are an open question. **Observed at runtime 2026-10-24:** when encryption is unavailable (`isEncryptionAvailable` -> NO), the app does not merely log a warning; it puts up a fatal modal alert "Arc needs to close" ("couldn't load some saved profile data ... Quit Arc, then open it again") on the main thread before the normal event loop, and offers only to quit. `--use-mock-keychain` makes `isEncryptionAvailable` return YES and lets startup proceed, so it is the switch to use for any test build that is not signed with the vendor's keychain entitlements.

## 6. User data directory

- On disk (this machine): the app's own state lives in `~/Library/Application Support/Arc/` (`StorableSidebar.json`, `StorableArchive*.json`, caches), and the Chromium user-data-dir is `~/Library/Application Support/Arc/User Data/` with the standard Chromium layout (`Local State`, `Default/`, `Profile 1/`, `Profile 2/`, `First Run`, `Last Version`, `RunningChromeVersion`, component folders, `GrShaderCache`, `GraphiteDawnCache`, ...).
- The app passes the Application Support folder as `profilePath`, and ArcCore contains the strings `User Data` and `Application Support/Arc/User Data`. So the replacement must place the user-data-dir at `<profilePath>/User Data`, and should honour `--user-data-dir` (the app binary also contains this switch string, used for tests).
- Profiles are addressed by directory basename (`Default`, `Profile N`), which is what `ArcBrowserContextID.directoryBasename` and `ArcBrowserContextAttributes.directoryBasename` carry. Profile names and colours shown in the app come from `availableBrowserContextAttributes` (stored by Chromium in `Local State`).
- Compatibility: existing user data was written by Chromium 156.0.8078.48. A replacement on an older Chromium would hit profile downgrade handling; it should be on 156 or newer.

## 7. Other process-wide behavior the app depends on

- Web notifications go through the app (`ArcNotificationCenter`), not through Chromium's own notification helper path; the Alerts helpers exist for Chromium's native alert notifications and may still be used by the engine.
- AppleScript: the app is scriptable itself (`Arc.sdef`). JavaScript-from-Apple-Events permission is queried and toggled on `ArcBrowser` (`isJavaScriptFromAppleEventsAllowed`, `toggleJavaScriptFromAppleEventsAllowed`).
- Tracing writes to an app-chosen path (`ArcTracingConfiguration.filePath`, for example `trace_log.perfetto-trace.gz`); the app's own `--trace-output` / `--trace-max-duration` switches feed it.
- Remote debugging: `devToolsWebSocketDebugURL` and `didRequestDevToolsDebugging:` imply the engine may run a DevTools HTTP/WebSocket server when asked (Chromium `--remote-debugging-port` behavior).
