# Work log

Chronological record of what was done, by which party, and with access to which materials. Times are US Pacific.

Parties:
- **Owner**: runs the project.
- **Coordinator**: Claude Opus 5.5 in Claude Code. Spec side; delivers spec handoffs and launches implementation agents. Never writes implementation code.
- **Implementation agents**: fresh Claude Opus 5.5 subagents with no prior context. They receive only `spec/`, upstream Chromium and public documentation.

## 2026-10-24

- **~21:30** Repository created. Spec handoff v1: `spec/` copied verbatim from the spec team's repository at commit `048debd` (`arccore-interface.md`, `boot-and-process-model.md`, `open-questions.md`, `runtime-observations.md`); hashes in `spec/HANDOFF.sha256`. Upstream Chromium checked out at tag `156.0.8078.48` (shallow, unmodified) for building.

## 2026-10-24 (Implementation agent, milestone 1)

Materials used: `spec/` (handoff v1), the upstream Chromium checkout at `/Volumes/T9/chromium/src` (tag 156.0.8078.48), Apple and Chromium public documentation. Nothing from Arc, Dia or the spec team's working repository.

- **~22:00** Read `README.md`, `LOG.md` and all of `spec/`. Bootstrapped depot_tools, installed Xcode's Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`, needed by ANGLE), configured `out/Release` with `build/args.gn` (release, `symbol_level=0`, non-component, arm64) and started a baseline build of `chrome:chrome_framework` in the background.
- **~22:30** Design: ArcCore is the Chrome layer built as an embedded browser process. `-[ArcBrowserApplication initialize:]` runs Chrome's startup up to the point before the browser main loop; `run` runs `BrowserMain`, whose UI message pump (`MessagePumpNSApplication`) sees the host's `NSApp` already running and pumps through `nextEventMatchingMask:`, matching runtime-observations.md section 2. The host keeps its own `NSApp` class, delegate and main menu.
- **~22:45** Chromium patches (`chromium-patches/`): (1) split `content::RunContentProcess` into initialize and run halves; (2) `ChromeMainEmbeddedInitialize`/`ChromeMainEmbeddedRun` next to `ChromeMain`, and `--arc-embedded` skips `BrowserCrApplication`, `AppController`, the main menu, the services-menu swizzle and disk-image install; (3) framework layout and names: `ArcCore.framework/Versions/A/ArcCore`, install name `@executable_path/../Frameworks/ArcCore.framework/Versions/A/ArcCore`, compatibility version 8078.0.48 (Chromium's own dylib version), helpers `Browser Helper*.app` with bundle ids under `company.thebrowser.browser`, `CFBundleName` "Arc Helper (...)", `CFBundleDisplayName` Arc, exports for `_OBJC_CLASS_$_Arc*`, `_OBJC_METACLASS_$_Arc*` and the four C symbols.
- **~23:00** `tools/gen_api.py` parses every Objective-C declaration in `spec/arccore-interface.md` (146 classes, 702 properties, 511 methods, 26 protocols, counts match the spec summary) into `engine/api/ArcCore.h` and stub implementations (`engine/gen/`): log once, return nil/NO/0/empty containers, set `error:` out-parameters, call completion blocks once asynchronously on the main thread.
- **~23:30** Hand-written boot path (`engine/core/`): `ArcBrowserApplication` (init/initialize/run, encryption check, profile lookup and loading, browser creation, termination decision, feature value storage, delegate callbacks `didInitializeBrowserProcess`, `didReceiveGPUInfoUpdate:`, `didConnectToNetworkProcess`, `didQuitRunLoop`), `ArcBrowserContext`/`ID`/`Attributes` over Chrome profiles, `ArcBrowser`, `ArcWebContents` over `content::WebContents` with the KVO properties updated through their setters, `ArcWebContentsNavigationController`, `ArcNavigation`, `ArcSessionID`, `captureViewport:`, and the C symbols. Questions the spec does not answer are in `spec-questions.md` (Q1 to Q7).
- **~23:40** Test host `tests/host/` (NSApplication subclass with `CrAppProtocol`/`CrAppControlProtocol` and `CallWithEHFrame` around event dispatch, boot order from runtime-observations.md 7.3). Sources syntax-checked against the Chromium headers generated so far; full build pending.
