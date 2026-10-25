# Fork m6 metrics: Q118, Q119

Materials: spec/ (v6, runtime-observations.md 13.2), upstream Chromium 156.0.8078.48, this repo. Compile-checked only (`scripts/compile_one.sh engine/core/arc_app_misc.mm`, `clang -fsyntax-only` for `tests/host/scenario_app_services.m`). Nothing built or run. Nothing committed.

## Changed

- `engine/core/arc_app_misc.mm`
  - Q118: `DeliverMemorySamples` batches per-process footprints in dump order into deliveries holding at most one value per field (a repeated field starts a new delivery). All batches but the last go out at once; the last batch plus the totals (`totalMemoryFootprintMb`, `totalRendererMemoryFootprintMb`, `totalSharedMemoryFootprintMb`, `totalResidentSetMb`, and `totalGpuMappedMemoryMb` / `totalTileMemoryMb` when present) go out 5 s later (`kMemoryTotalsDelay`). With a single batch the totals come alone 5 s later. The audio service process is no longer reported (stock leaves `audioServiceMemoryFootprintMb` nil); AI service, swap and the pressure-window samples stay nil. Its footprint still counts in the totals.
  - Q119: crash keys are observed at the set call through a new Crashpad hook (Chromium change below) instead of polling Crashpad's annotation list. `OnAnnotationSet` runs on the setting thread, keeps the last value per key under a lock, and posts only changes to the main thread, so empty values arrive as `@""` and a change from non-empty to empty is a change. Clears never reach `Annotation::SetSize`, so they are not sent. The last-value map is kept from startup whether or not an observer is registered, so nothing is replayed at registration. A thread-local guard stops reentry. Polling (`ScanCrashKeys`, `EmitChangedCrashKeys`) is gone.
- `engine/core/arc_app_misc.h`: `EmitChangedCrashKeys` removed (no other callers); comment on `NoteMainFrameNavigationCommitted` updated.
- `tests/host/scenario_app_services.m`: memory checks now require per-process deliveries before a totals delivery, none with CPU, audio service, AI service or swap, the totals at least 3.5 s after the first per-process delivery, and a per-process renderer value no larger than the renderer total. Logs the crash keys seen with an empty value. The waiting condition is now "a CPU delivery and a totals delivery".

## Edits for the parent

1. New Chromium patch, required for the engine to link (the engine declares and calls `crashpad::SetAnnotationSetObserver`). Suggested name `chromium-patches/0078-crashpad-annotation-set-observer.patch` (the name is referenced in a comment in arc_app_misc.mm). Only `annotation.cc` changes, so the rebuild stays small; `annotation.h` is untouched.

```diff
--- a/third_party/crashpad/crashpad/client/annotation.cc
+++ b/third_party/crashpad/crashpad/client/annotation.cc
@@ -14,6 +14,7 @@
 
 #include "client/annotation.h"
 
+#include <atomic>
 #include <type_traits>
 
 #include "base/check_op.h"
@@ -28,11 +29,27 @@ static_assert(std::is_standard_layout<Annotation>::value,
 constexpr size_t Annotation::kNameMaxLength;
 constexpr size_t Annotation::kValueMaxSize;
 
+namespace {
+
+// arc-alive: lets the embedding engine see every value set, empty ones
+// included; Clear() does not pass through SetSize().
+std::atomic<void (*)(const Annotation*)> g_set_observer{nullptr};
+
+}  // namespace
+
+void SetAnnotationSetObserver(void (*observer)(const Annotation*)) {
+  g_set_observer.store(observer, std::memory_order_release);
+}
+
 void Annotation::SetSize(ValueSizeType size) {
   DCHECK_LT(size, kValueMaxSize);
   size_ = size;
   // Use Register() instead of Get() in case the calling module has not
   // explicitly initialized the annotation list, to avoid crashing.
   AnnotationList::Register()->Add(this);
+  if (auto* observer = g_set_observer.load(std::memory_order_acquire)) {
+    observer(this);
+  }
 }
```

   (Line numbers approximate; the hunk sits around `Annotation::SetSize` in `third_party/crashpad/crashpad/client/annotation.cc`, which is tracked in Chromium's own repo. The function has no declaration in a header on purpose; arc_app_misc.mm declares it.)

2. No BUILD.gn change (crashpad client is already linked; `//third_party/crashpad/crashpad/client:common` is a dep).

## Host groups

`app_services` (needs the run.sh interval switches already in place: `--arc-alive-histogram-interval=5 --arc-alive-memory-sample-delay=8`). `lifecycle` keeps only CPU deliveries and logs crash keys; unaffected. Idle groups: one fewer timer task per CPU tick (no annotation scan).

## Risks

- The hook runs on whichever thread sets a key; it takes a lock and posts a task per changed value. Keys set in tight loops with changing values (for example `ext_event_name`) cost one main-thread task each; unchanged repeats cost a lock and a string compare.
- Keys set before `StartAppMiscObservers` are recorded only once the hook is installed there; they were never sent before registration anyway.
- Reading `annotation->name()` / `value()` inside `SetSize` is safe: the value bytes are written before `SetSize` in `StringAnnotation::Set`.

## Proposed spec questions

- Memory batching order: stock's first delivery held utility, browser, GPU, network and the first renderer or extension. arc-alive batches in Chromium's dump order, which may put a second utility process (storage service) into a new delivery before the renderers. Does stock report one `utilityMemoryFootprintMb` per dump (which utility?) or one per utility process?
