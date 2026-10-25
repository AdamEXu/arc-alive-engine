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

## Q2. ArcFeature integer values

runtime-observations.md section 3 lists the raw values the app sets at startup
but not what each one controls.

Current behavior: `setFeatureEnabled:enabled:`, `setIntFeatureValue:value:` and
`setStringFeatureValue:value:` store the values; `isFeatureEnabled:` returns the
stored BOOL (NO if never set). No Chromium feature is changed.

## Q3. ArcBrowserApplicationConfiguration fields

What should the engine do with `applicationID`, `isProduction`,
`sessionRestorationPolicy` (values other than 0), `shouldLoadAllProfilesAtStartup`
and `userDefaultsSuiteName` (which suite, and what the engine stores there)?
open-questions.md 17 asks the `userDefaultsSuiteName` part too.

Current behavior: stored on the configuration object, otherwise ignored.

## Q4. `type` argument for browser contexts

`getBrowserContext:type:`, `loadBrowserContext:type:completion:` and
`createBrowserContext:isHidden:type:completion:error:` take an `ArcBrowserType`.
Only 0 was observed for contexts. Do other values select an off-the-record
profile, or something else?

Current behavior: every value returns the regular (on-the-record) profile.

## Q5. Meaning of `didReceiveGPUInfoUpdate:`

The BOOL argument was NO at startup (runtime-observations.md 7.6). What does it
report, and when should the engine send it again?

Current behavior: sent once with NO after `didInitializeBrowserProcess`.

## Q6. Switches ArcCore adds to the engine command line

open-questions.md 16 leaves open which switches ArcCore appends to the app's
argv. The engine must not open Chromium's own startup window or first-run UI.

Current behavior: appends `--user-data-dir=<profilePath>/User Data` (unless
given), `--no-startup-window`, `--no-first-run` and the internal
`--arc-embedded` marker. Chromium's first-run tasks (sentinel file, import
offers) therefore never run.

## Q7. Termination sequence

runtime-observations.md 7.10 shows `tryToTerminate:` returning 2 and the block
receiving 1, after which the app exits while `run` is still on the stack. Is the
engine expected to run beforeunload handlers, close renderers and shut Chromium
down before calling the block? What changes when `quitRunLoopOnTermination` is
YES?

Current behavior: tabs are marked `state` 2, pending Local State and profile
preference writes are flushed, then the block gets 1 asynchronously. No
Chromium shutdown runs; `quitRunLoopOnTermination` is ignored.
