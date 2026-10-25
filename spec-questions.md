# Spec questions (implementation side)

Questions the implementation could not settle from `spec/`. Each is referenced
by a `TODO(arc-alive): spec-questions.md Qn` in the code, which implements the
behavior described under "Current behavior" until the spec answers.

## Q1. Keychain item for cookie and password encryption

`isEncryptionAvailable` and Chromium's cookie/password encryption read a
"Safe Storage" keychain item. The spec (boot-and-process-model.md section 5,
open-questions.md 6) says existing users' data depends on the exact item but
does not give its service and account names or access group.

Current behavior: Chromium's defaults for an unbranded build (service
`Chromium Safe Storage`, account `Chromium`); the item is created if missing.
`--use-mock-keychain` makes `isEncryptionAvailable` return YES.

**Answered (spec handoff v2, runtime-observations.md 9.1):** service `Arc Safe Storage`, account `Arc`, login keychain, no access group. Implemented by `chromium-patches/0005` (Chromium's unbranded defaults renamed); an unreadable item makes `isEncryptionAvailable` NO, with no fallback key. `--use-mock-keychain` stays an explicit opt-in and logs a warning.

## Q2. ArcFeature integer values

runtime-observations.md section 3 lists the raw values the app sets at startup
but not what each one controls.

Current behavior: `setFeatureEnabled:enabled:`, `setIntFeatureValue:value:` and
`setStringFeatureValue:value:` store the values; `isFeatureEnabled:` returns the
stored BOOL (NO if never set). No Chromium feature is changed.

**Answered in part (v2, 9.2):** 2 = the app names downloads (consulted by the downloads area), 4/27/28 = Chromium features; the rest are names only. Values arrive after Chromium's FeatureList is fixed, so the Chromium-facing ones are read from the app's user defaults at startup (`chromiumEnabledFeatures`, `chromiumDisabledFeatures`, `disableSkiaGraphite`); see Q8.

## Q3. ArcBrowserApplicationConfiguration fields

What should the engine do with `applicationID`, `isProduction`,
`sessionRestorationPolicy` (values other than 0), `shouldLoadAllProfilesAtStartup`
and `userDefaultsSuiteName` (which suite, and what the engine stores there)?
open-questions.md 17 asks the `userDefaultsSuiteName` part too.

Current behavior: stored on the configuration object, otherwise ignored.

**Answered (v2, 9.3):** `applicationID` becomes `--bcny-app-id=<id>` on the engine command line and is copied to every child (`chromium-patches/0005`); `isProduction` and `sessionRestorationPolicy` have no observable effect and are only stored; `userDefaultsSuiteName` selects the defaults domain the engine reads (nil = standard domain); `shouldLoadAllProfilesAtStartup` loads every profile in Local State before `didInitializeBrowserProcess`.

## Q4. `type` argument for browser contexts

`getBrowserContext:type:`, `loadBrowserContext:type:completion:` and
`createBrowserContext:isHidden:type:completion:error:` take an `ArcBrowserType`.
Only 0 was observed for contexts. Do other values select an off-the-record
profile, or something else?

Current behavior: every value returns the regular (on-the-record) profile.

**Answered (v2, 9.4):** for contexts, 0 is the regular profile and 1 its primary off-the-record profile (`ArcBrowserContextID.isIncognito` YES). Implemented for `getBrowserContext:type:` and `loadBrowserContext:type:completion:`.

## Q5. Meaning of `didReceiveGPUInfoUpdate:`

The BOOL argument was NO at startup (runtime-observations.md 7.6). What does it
report, and when should the engine send it again?

Current behavior: sent once with NO after `didInitializeBrowserProcess`.

**Answered (v2, 9.5):** the app ignores it; sent once with NO as before.

## Q6. Switches ArcCore adds to the engine command line

open-questions.md 16 leaves open which switches ArcCore appends to the app's
argv. The engine must not open Chromium's own startup window or first-run UI.

Current behavior: appends `--user-data-dir=<profilePath>/User Data` (unless
given), `--no-startup-window`, `--no-first-run` and the internal
`--arc-embedded` marker. Chromium's first-run tasks (sentinel file, import
offers) therefore never run.

**Answered (v2, 9.6):** the engine adds `--user-data-dir=<profilePath>/User Data` and `--bcny-app-id=<applicationID>`; browser-only switches are up to the implementation as long as the `First Run` sentinel and the profile are left alone. `--no-startup-window`, `--no-first-run` and the internal `--arc-embedded` stay.

## Q7. Termination sequence

runtime-observations.md 7.10 shows `tryToTerminate:` returning 2 and the block
receiving 1, after which the app exits while `run` is still on the stack. Is the
engine expected to run beforeunload handlers, close renderers and shut Chromium
down before calling the block? What changes when `quitRunLoopOnTermination` is
YES?

Current behavior: tabs are marked `state` 2, pending Local State and profile
preference writes are flushed, then the block gets 1 asynchronously. No
Chromium shutdown runs; `quitRunLoopOnTermination` is ignored.

**Answered in part (v2, 9.7):** `tryToTerminate:` returns 2, starts Chromium's shutdown (unload-free renderers fast-shut down, `profile.exit_type = "Normal"` in every loaded profile, `exited_cleanly = true` in Local State, all committed to disk) and then calls the block with 1. No delegate callback is sent after that, objects stay usable, and `run` returns only when `quitRunLoopOnTermination` is YES (the main loop is then ended after the block). Still open: whether beforeunload handlers run at quit (not run).

## Q8. When do ArcFeature values that configure Chromium take effect?

The app sets every `ArcFeature` after `initialize:` (runtime-observations.md
3, 9.2), when Chromium's `FeatureList` and the GPU process configuration are
already fixed. 4 (`skia-graphite-disabled`), 27/28 (Chromium feature lists) and
29 (`disable-compositor-recycling`) cannot change the running engine. Does the
stock engine persist them for the next launch, read the matching user-defaults
keys (`disableSkiaGraphite`, `chromiumEnabledFeatures`,
`chromiumDisabledFeatures`, `disableCompositorRecycling`) at startup, or apply
them some other way? Is the defaults value of `chromiumEnabledFeatures` a
comma-separated string or an array?

Current behavior: at `initialize:` the engine reads `chromiumEnabledFeatures`
and `chromiumDisabledFeatures` (string, comma-separated, or array of strings)
and `disableSkiaGraphite` (BOOL) from the configured defaults domain and adds
them to `--enable-features` / `--disable-features`. Values set through the
`ArcFeature` setters are stored and answered by `isFeatureEnabled:`; 2 is
read by the downloads area.
