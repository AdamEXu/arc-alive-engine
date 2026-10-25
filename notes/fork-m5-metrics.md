# Fork m5 metrics: Q109, Q112, Q104, Q103, Q105 (Q106, Q107 for the parent)

All files compile-checked (`scripts/compile_one.sh` for arc_app_misc.mm, arc_context_devtools.mm, arc_tracing.mm; `xcrun clang -fsyntax-only` for scenario_app_services.m). Nothing built or run.

## Changed

- `engine/core/arc_app_misc.mm`, `arc_app_misc.h`
  - Q109 crash keys: one scan function keeps the last seen value of every set Crashpad string annotation, also while no observer is registered. `+[ArcCrashKeysReporter setArcCrashKeysObserver:]` takes a silent baseline scan and then registers (synchronously on main, posted otherwise), so nothing is replayed. Later scans (startup, committed main-frame navigations, each CPU sample tick) send only keys whose value changed, once. Clears are not sent; Crashpad cannot tell an empty value from a cleared key (`is_set()` is `size > 0`), so empty values are not sent either.
  - Q112 CPU: one delivery every 120 s (`--arc-alive-histogram-interval=<s>` overrides), the first one interval after startup (no early 10 s sample any more). Values are `lround(percent of one core x 100)`; browser, GPU, network, renderer, extension event, extension persistent (renderer of an extension with a persistent background page), AI service (always 0) and `idleWakeupsTotal` are always set, memory getters nil. CPU is read every tick even without a delegate, so a delegate registered late gets an interval average, not one since startup. Usage scenario per Chromium's `GetLongIntervalScenario` order from end-of-interval state plus counts during the interval: no tabs none; no visible window `WhileInBackground` (+ background wakeups); camera capture none; fullscreen video `DuringFullscreenVideo`; video or audio none; navigations `WithNavigation`; interactions `WithInteraction`; else `WhenIdleForeground`. Exactly one or zero scenario totals per delivery.
  - Q112 memory: separate deliveries from `MemoryInstrumentation::RequestGlobalDump` at Chromium's Poisson memory log delay (mean 30 min; `--arc-alive-memory-sample-delay=<s>` overrides): one delivery per process with its private footprint in MB (`browser`, `gpu`, `renderer`, `extension`, `networkService`, `audioService`, `utility` keys), then one with the totals (`totalMemoryFootprintMb`, `totalRendererMemoryFootprintMb`, `totalSharedMemoryFootprintMb`, `totalResidentSetMb`, and `totalGpuMappedMemoryMb` / `totalTileMemoryMb` when the allocator dumps exist). CPU getters nil.
  - `ArcHistogramSamples` now has `initArcWithValues:browserIsVisible:` keyed by property name (KVC on the ivars).
  - New `arc::SetCrashKeysObserver`, `arc::NoteMainFrameNavigationCommitted()` (counts and sends changed crash keys), `arc::NoteUserInteraction()`.
- `engine/core/arc_context_devtools.mm`: Q104 `disable` = `deny` only (pref untouched, unused includes dropped); Q103 TODO removed (matches).
- `engine/core/arc_tracing.mm`: Q105 TODO closed (matches: absolute path, gzip Perfetto proto, written before `didCompleteTracing:`).
- `tests/host/scenario_app_services.m`: UI probe's `willShowContextMenu:` returns YES (still counted). New first step registers a crash-key observer and histogram delegate and checks no crash key arrives within 0.5 s; new last step checks no repeated (key, value) sends, and, when both interval switches are on the command line, a CPU delivery (integers, all process kinds set, no memory, at most one scenario total) and memory deliveries (no CPU, a per-process browser delivery before the totals). Without the switches it logs SKIP.

## Edits for the parent

1. `engine/BUILD.gn` deps: add
   `"//services/resource_coordinator/public/cpp/memory_instrumentation",`
   (headers `browser_metrics.h`, `global_memory_dump.h`, `memory_instrumentation.h`; the include path already resolves). Chrome's webrtc headers (`chrome/browser/media/webrtc/media_capture_devices_dispatcher.h`, `media_stream_capture_indicator.h`) come from `//chrome/browser`.
2. `engine/core/arc_web_contents.mm`:
   - in `DidFinishNavigation` (around line 591) replace `arc::EmitChangedCrashKeys();` with `arc::NoteMainFrameNavigationCommitted();`
   - in `DidGetUserInteraction` (around line 653) add `arc::NoteUserInteraction();` before `[Owner() arc_userInteraction:event];`
3. `tests/host/run.sh` (when no run is in progress), next to the other per-group switches:
   ```
   [[ ",$scenarios," == *,app_services,* || ",$scenarios," == *,lifecycle,* ]] &&
     args+=(--arc-alive-histogram-interval=5 --arc-alive-memory-sample-delay=8)
   ```
4. `tests/host/scenario_lifecycle.m` (not mine), needed after this change:
   - `LifecycleHistogramDelegate periodicHistogramSamplesAvailable:` should keep only CPU deliveries:
     `if (samples.averageTotalCpuPercent) { self.samples = samples; } self.deliveries++;`
   - its crash-key check `crashKeys.keys.count > 0` relies on replay at registration, which Q109 removes. Replace with a log, or with `HostExpect(YES, ...)` logging the count; real key changes after registration are not guaranteed in that group (the app_services group checks the no-replay and once-per-change rules).
   - with the run.sh line above its 25 s wait still works (first CPU delivery about 5 s after startup).
5. Q106 and Q107 match (runtime-observations.md 12.7); close their TODOs in files I do not own:
   - `engine/core/arc_wc_page_info.mm` ~line 96: replace the TODO comment with
     `// Stock reports cast off and the app shows nothing for NO; the engine offers`
     `// no tab-capture switching, so onShareThisTabStateChanged: is never sent`
     `// (runtime-observations.md 12.7).`
   - `engine/core/arc_browser_application.mm` ~line 555: replace the TODO with
     `// NSValue of the NSScreen frame in Cocoa coordinates for a CGDirectDisplayID`
     `// (runtime-observations.md 12.7).`
6. Mark Q103, Q104, Q105, Q106, Q107, Q109, Q112 answered in spec-questions.md.

## Host groups

`app_services` (crash keys, CPU and memory deliveries, needs run.sh item 3), `lifecycle` (needs items 3 and 4), `idle`/`idle_ext` (should now report 0 periodic histogram deliveries in 63 s: fewer wakeups), `devtools` unaffected.

## TODOs

- `arc_app_misc.mm`: `TODO(arc-alive): spec-questions.md QM1` placeholder in `CurrentScenario`; renumber to the question the parent assigns.

## Proposed spec questions

- QM1 (usage scenarios). Stock filled only `averageTotalCpuWithNavigationPercent` in navigation intervals and nothing in a video interval. Which scenario total does stock fill for an idle visible foreground, typing without navigation, fullscreen video, audio only, camera capture, and all windows hidden (`WhileInBackground` plus `idleWakeupsTotalWhileInBackground`)? arc-alive follows Chromium's `GetLongIntervalScenario` order from the end-of-interval state.
- QM2 (memory deliveries). How many memory deliveries does stock send per dump, is `rendererMemoryFootprintMb` sent once per renderer process (one delivery each) or as one aggregate, and does stock ever fill `totalPrivateSwapFootprintMb`, `aiServiceMemoryFootprintMb` and the `memoryPressureWindowDuration*` samples?
- QM3 (empty crash keys). Report 12.7 says empty strings are sent as set; Crashpad's annotation list cannot tell an empty value from a cleared key. Which keys did stock send with an empty value?
