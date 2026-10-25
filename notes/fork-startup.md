# Fork report: startup (agent C)

Materials: `spec/` (handoff v3), `integration-reports/001.md`, upstream Chromium 156.0.8078.48 at /Volumes/T9/chromium/src, the milestone 2 test host binary (`out/host/ArcAliveTestHost.app`, run only through `tests/stock_profile/run.sh` with profiles and logs under `out/stock-profile/`). Nothing under /Users/adam/.t3/projects/arc, no Arc/Dia binaries, no VM.

Commits: 490ef66, then "Add stock_profile host scenario and feature-state checks", "Implement application-level URL loading, accessibility, CPU info and helpers", "Implement browser data import on Chromium's importer", "Add import scenario and application helper checks to lifecycle" (all compile-checked, nothing built).

## 1. Q8: Chromium-facing feature settings (engine/core/arc_engine.mm)

`ApplyFeatureState()` replaces the old `ApplyFeatureDefaults()`. When `InitializeEngine` builds the engine argv (before Chromium's FeatureList exists) it reads the configured defaults domain (nil suite = standard domain) and turns everything into `--force-fieldtrials`, `--enable-features=F<Trial[.Group:params]` and `--disable-features=F<Trial`. Chromium creates the `--force-fieldtrials` trials in `MetricsStateManager::InstantiateFieldTrialList()` before `InitFromCommandLine()` binds the `F<Trial` associations, so no patch is needed. The trials show up in `chrome://version` and `ChromeFeatureState`.
- `chromiumEnabledFeatures` / `chromiumDisabledFeatures` (comma-separated NSString or an array of strings; names limited to `[A-Za-z0-9_-]`, invalid ones are logged and skipped). Each becomes trial `ArcFeatureOverrideStudy_<Feature>` with group `Enable` / `Disable`. A disable wins over an enable of the same feature (Chromium's own rule). User-defaults entries override stock's fixed defaults.
- `BackForwardCache` is disabled through `ArcFeatureOverrideStudy_BackForwardCache/Disable` unless `backForwardCacheEnabled` is YES. `disableBackForwardCache` YES always disables it.
- `disableSkiaGraphite` YES: `SkiaGraphite` off. `enableCertificateTransparency` (only when the key exists) maps to `CertificateTransparencyAskBeforeEnabling`, the feature that gates CT enforcement in unbranded builds (`SystemNetworkContextManager::IsCertificateTransparencyEnabled`). `autoPictureInPictureOnWindowOccluded` (only when the key exists) maps to media's `AutoPictureInPictureOnWindowOccluded`. All of these use the same `ArcFeatureOverrideStudy_` scheme.
- The other keys have no Chromium feature with the same meaning and are not applied (TODO Q66).
- Entries the app already passes in its own `--enable-features` / `--disable-features` win. Values set through the ArcFeature setters after `initialize:` are only stored, as before.

## 2. Q9: stock feature state, no seed, keyword database

- The fixed stock overrides of 10.2 are applied: 20 disabled features plus `BackForwardCache` (by the rule above), `AnnotatedPageContentExtraction` and `LocationProviderManager` enabled. Each is attached to a trial named after its declaring file (`autofill_features`, `content_features`, `media_switches`, `page_info_features`, ...) with group `ArcDefault`. `UkmSamplingRate` is enabled with `UkmSamplingRate<UkmSamplingRate.Sampled_NoSeed_Stable:_default_sampling/1000000`, which is the trial Chromium's own stable-channel fallback would create; `CreateFallbackUkmSamplingTrialIfNeeded` skips its own trial once ours exists. `ArcDisableBluetoothForTests` is left out (it has no Chromium counterpart). `CATransactionV2` comes only from the user's defaults, as observed.
- Field-trial testing config: `build/args.gn` already sets `disable_fieldtrial_testing_config = true` (so `FIELDTRIAL_TESTING_ENABLED` is off and `ShouldUseFieldTrialTestingConfig` is not even compiled). The engine also appends `--disable-field-trial-config`, so the same semantics hold for a build that includes the testing config. `build/args.gn` is unchanged.
- No variations seed: in an unbranded build `VariationsService` fetches only with `--variations-server-url` (`variations_service.cc`, `!GOOGLE_CHROME_BRANDING` branch), and stock Local State holds an empty seed, so `CreateTrialsFromSeed` finds nothing to apply.
- Keyword DB, checked against Chromium 156 source: `WebDatabase::kCurrentVersionNumber` and `kCompatibleVersionNumber` are both 158. Starter pack `kCurrentDataVersion` is 13. Upstream prepopulated `kCurrentDataVersion` is 215. `kPrepopulatedEnginesMigration` and `kPrepopulatedEnginesShadowVariants` are both disabled by default. In `Resolver::ComputeDatabaseUpdateRequirements`, migration state 0 means no rollback DUMP, and data version 100033 > 215 returns `nullopt` (no update) before the country check runs. Keyword `url_hash` verification is Windows-only. Verified at runtime with the m2 host: rows and meta unchanged, no DUMP.
- Chromium refreshes a prepopulated default engine from its built-in data at load (`UpdateTemplateURLDataIfPrepopulated`). That writes `logo_url` and `is_active` 0 into the DSE pref and its row, so the fixture writes that state. This is how stock-written data looks too, since stock runs the same Chromium code.

## 3. Stock profile tool and test

- `tools/make_stock_profile.py create|snapshot|verify`:
  - Builds `User Data` with: `First Run` (0 bytes), `Last Version`, and `Local State` (three-profile `info_cache`, `exited_cleanly` true, empty seed, `browser.enabled_labs_experiments` = `canvas-draw-element@1`; that pref lives in Local State in Chromium, not in Preferences).
  - Builds three profiles, each with `Preferences` (`exit_type` Normal) and `Secure Preferences`. Default uses DuckDuckGo (92), Profile 1 uses Google and holds an unpacked extension (location 4) plus `extensions.ui.developer_mode` true, and Profile 2 uses Ecosia.
  - Builds a `Web Data` per profile with the 10.2 meta and rows (ids 1, 3, 92, 101, 109, 117, plus @bookmarks and @history), using Chromium 156's `keywords` schema.
  - Tracked-preference protection matches Chromium 156 on macOS bit for bit:
    - Seed: empty (unbranded `CreateProfilePrefStoreManager`).
    - Device id: IOPlatformUUID (`device_id_mac.cc`).
    - Legacy MAC: HMAC-SHA256(seed, device_id + path + value). Values are serialized like `base::WriteJson`, with `<` escaping, sorted keys, empty dicts and lists pruned, int32 versus double handling, and "" for absent values.
    - `_encrypted_hash`: base64 of "v10" + AES-128-CBC(PBKDF2-SHA1(password, "saltysalt", 1003, 16), IV = 16 spaces) over SHA-256(seed + path + value).
    - Split `extensions.settings`, `protection.super_mac`, and `protection.super_encrypted_hash` over the `_encrypted_hash` subtree.
  - `verify` checks every authenticator in a Secure Preferences file.
- `tests/stock_profile/run.sh [scenarios]`:
  - Creates the profile and a snapshot, and sets the host's defaults (`net.arc-alive.TestHost`) to `chromiumDisabledFeatures = CATransactionV2`. This is restored afterwards.
  - Runs the host with a 120 s watchdog, then calls `check_profile.py`.
  - `check_profile.py` checks: no FATAL/Check failed/DUMP/crash, no reset in the log, `prefs.preference_reset_time` absent, every tracked value unchanged, the extension kept and enabled, every Secure Preferences authenticator valid for the run's key, keyword meta and rows unchanged, `exited_cleanly` true, `exit_type` Normal, and the feature state in `ChromeFeatureState`.
  - Keychain: `KEYCHAIN=create` (default) uses a per-run item `arc-alive Stock Profile Test <t>`, which the engine creates with the profile's password (new engine switch below). `KEYCHAIN=mock` uses `--use-mock-keychain` with password `mock_password`.
- Result against the existing milestone 2 host (`KEYCHAIN=mock SCENARIOS= tests/stock_profile/run.sh`, no scenario):
  - The Default profile loads with no reset or DUMP.
  - Chromium rewrote Default's `Secure Preferences` (account_values and other tracked prefs added). Every legacy MAC and encrypted hash it wrote verifies with the Python implementation, which confirms the hashing and encryption are exact. All tracked values, keyword meta and rows are unchanged, `exited_cleanly` is true, and `exit_type` is Normal.
  - Only the feature-state checks fail, because that host predates the item 1 and 2 changes.
  - Profiles 1 and 2 are only loaded by the new `stock_profile` scenario.
  - Before the DSE fixture fix, Chromium refreshed the DSE row as described in item 2; this is now reflected in the fixture.
- A Safe Storage item added with `security add-generic-password -A` still blocks the ad-hoc signed host in `isEncryptionAvailable` (a Keychain prompt; the run hung and was killed). Hence the engine switch: with `--arc-alive-keychain-service=<test item>` and `--arc-alive-keychain-create-password=<pw>`, `ReadOrCreateSafeStorageKey` (arc_browser_application.mm) creates a missing test item with that password instead of random bytes. It is ignored without the test-service switch, so the real `Arc Safe Storage` item is never affected.
- Integrator, after the full build: `tests/stock_profile/run.sh` (default `KEYCHAIN=create`, scenario `stock_profile`). Also `tests/host/run.sh https://example.com lifecycle,import`.

## 4. Application-level stubs (engine/core/arc_app_misc.{h,mm})

- `getNonDefaultFlags:` returns an empty array asynchronously (TODO Q67).
- `loadUrl:withDelegate:` / `cancelUrlLoad:` on `ArcBrowserApplication` (system network context) and `ArcBrowserContext` (profile's default storage partition) run on `network::SimpleURLLoader`:
  - Delegate callbacks: `didReceiveHeaders:withFinalURL:withCode:withHeaders:`, then `didReceiveData:withData:` (streamed per chunk or once buffered), `didProgress:withProgress:` (percent, only with a content length), then `didFinish:` or `didFail:withError:` with the net error.
  - Request options: `followRedirects` NO reports the redirect response and finishes. `blockLocalRequest` refuses localhost, loopback and private IP literals with `ERR_ACCESS_DENIED`. Timeout, headers, data/string/file payloads with content type are supported, and HTTP errors are delivered as results.
  - The delegate is held until the load ends. `cancelUrlLoad:` sends nothing afterwards and accepts nil.
  - The method and cachePolicy numbering is provisional (TODO Q68).
- Accessibility: `ensureBasicAccessibilityEnabled` and `enableAccessibilityForScreenReader` hold process-wide `ScopedAccessibilityMode`s (`kAXModeBasic` and `kAXModeComplete`). `disableAccessibility` drops both. Each call reports `accessibilityModeChanged:` with `AXMode::ToString()`. `setAccessibilityObserver:` now forwards to `arc::SetAccessibilityObserver`.
- `setExcludedDomains:` is stored only (TODO Q69).
- `getHistogramsJSON` returns `StatisticsRecorder::ToJSON(FULL)`.
- `getGPULogMessages` returns an empty array: the GPU log lives in content-internal `GpuDataManagerImpl`, which has no public accessor.
- `ArcCpuInfo` (hand-written `init`):
  - vendor: `base::CPU` vendor, or "unknown".
  - architecture: "arm" on Apple silicon (as stock), "x86" otherwise.
  - brand: `machdep.cpu.brand_string`.
  - `isHypervisorActive`: `kern.hv_vmm_present`.
  - x86 feature bits and type/family/model/stepping come from `base::CPU`; `hasMTE`/`hasBTI` from `base::CPU`.
  - `armPartNumber`/`armImplementer` are 0: macOS does not expose MIDR.
- `ArcURLUtilities`: `effectiveTopLevelDomainFromHost:includePrivateRegistries:` returns eTLD+1 (`GetDomainAndRegistry`), or the host itself when there is none (TODO Q70). `formatHostForDisplay:` uses `url_formatter::IDNToUnicode`.
- `ArcImage`/`ArcImageRep` `decodeFromData:scale:completion:` decode with ImageIO off the main thread and complete on the main thread. `isNull`, `pixelWidth`/`pixelHeight` and `toNSImage` (size in points = pixels / scale) are implemented.
- `+[ArcPerformanceController setArcPerformanceObserver:]` stores the observer and observes `BatterySaverModeManager` (started at browser start via `arc::StartAppMiscObservers()` from `arc_browserProcessDidStart`), sending `onBatterySaverModeChanged:` on `OnBatterySaverActiveChanged`.
- `+[ArcCrashKeysReporter setArcCrashKeysObserver:]` stores the observer only. Chromium writes crash keys straight into Crashpad annotations with no observer hook, so nothing is emitted without a Chromium patch.
- `ArcColor`/`ArcColor4f` `initWithR:g:b:a:` are already implemented by the generated value classes (`engine/gen/arc_stub_classes.mm`). `tools/stub_coverage.py` still lists them because it counts generated-class methods.
- Not implemented, waiting for answers: `getBase64EncodedEncryptionKey` (still the generated stub, TODO in this report as Q71: it would expose the Safe Storage key and the spec gives no behavior) and `-[ArcLocalState getBrowserPolicy:error:]` (still the generated stub, Q72).

## 5. Import (engine/core/arc_import.{h,mm})

- `ArcImportSource` and `ArcImportSourceProfile` are hand-written. `availableImportSources:`, `availableImportSourceProfiles:` and `loadImportSourceProfiles:completion:` run Chromium's `ImporterList` detection; on macOS that finds Safari and Firefox. Chromium has no Chrome-family importer on mac.
- `availableExtensions:` returns an empty array. `beginImportSequence`/`endImportSequence` are no-ops.
- `-[ArcBrowserContext import:...]`:
  - Starts a headless `ExternalProcessImporterHost` with an `ArcProfileWriter`.
  - Delegate callbacks: `didImportInitialize:`, `didImportStart:`, per-item `didImportCategoryStart:`/`didImportCategoryEnd:...withError:nil`, and `didImportEnd:withError:nil`.
  - Returns NO with an `ArcErrorDomain` error when there is no source profile, no profile, or no supported category.
  - The writer also keeps a standalone copy of the imported bookmarks, which `getImportedBookmarksTree:` delivers through `arc::BookmarkTreeNodeFromNode` (profile-data agent's `arc_bookmarks.h`; the copy is a non-model tree, so the wrapper copies it).
- `importPasswords:` is a no-op (Q73).
- Raw values: source ids and types use Chromium's `importer::ImporterType`, categories use Chromium's `ImportItem` bits, and load access is 0. All are provisional (Q73).

## Spec-question resolutions (for spec-questions.md)

- Q8: Answered (v3, 10.1): the engine reads `chromiumEnabledFeatures`/`chromiumDisabledFeatures` (string, array tolerated) and the BOOL keys from the defaults domain while building the FeatureList. Each listed feature becomes forced trial `ArcFeatureOverrideStudy_<Feature>` with group Enable/Disable. `BackForwardCache` is disabled unless `backForwardCacheEnabled` is YES (`disableBackForwardCache` YES forces it off). `disableSkiaGraphite`, `enableCertificateTransparency` and `autoPictureInPictureOnWindowOccluded` map to SkiaGraphite, CertificateTransparencyAskBeforeEnabling and AutoPictureInPictureOnWindowOccluded. ArcFeature setter values after `initialize:` are only stored. Implemented in arc_engine.mm; the remaining keys are Q66.
- Q9: Answered (v3, 10.2): stock's fixed overrides (plus `UkmSamplingRate` Sampled_NoSeed_Stable, `_default_sampling` 1000000) are applied at startup, with no variations seed and no field-trial testing config (`disable_fieldtrial_testing_config` plus `--disable-field-trial-config`). A stock keyword table (version 158, Builtin Keyword Version 100033, country 21843, starter pack 13, migration state 0) loads in Chromium 156 without DUMP and without rewriting rows. Verified with `tests/stock_profile/run.sh`.
- (Q23, other range) Answered (v3, 10.12): the TODO on `restoreBrowser:...` is removed; it is never called and Chromium session restore stays off.

## New questions

- **Q66. Remaining Chromium-facing defaults keys.** 10.1 lists `disableCompositorRecycling`, `useMetalByDefault`, `useChromiumAutoPiP`, `useChromiumAutoPiPForGMeetOnly`, `macCoalescedResizing`, `enablePageContentExtraction`, `enableTopBandColorSampling`, `enableDetailedUserActivityEvents` and `homeSurfaceExtensionEnabled` as keys shared by app and engine. Upstream Chromium 156 has no feature or switch with these meanings: compositor recycling and coalesced resizing are not Chromium features, and Metal is ANGLE's default on mac. What does the stock engine change for each when it is YES or NO? In particular, does `enablePageContentExtraction` NO turn off `AnnotatedPageContentExtraction`, which stock enables by default? Current behavior: not applied.
- **Q67. `getNonDefaultFlags:` contents.** Stock delivered an empty array in s5. Is it always empty, or does it list the profile's `chrome://flags` entries (`browser.enabled_labs_experiments`, for example `canvas-draw-element@1`)? If it lists them, in which format (flag name, `name@index`, or something else) and with which element class? Current behavior: always an empty array.
- **Q68. `ArcURLLoadConfiguration` enums.** What are the raw values of `method` and `cachePolicy`, and what does `didProgress:withProgress:` report (percent, bytes, or something else)? Also: which error code does stock send for a `blockLocalRequest` refusal, and does it send any callback after `cancelUrlLoad:`? Current behavior: method 0 GET, 1 POST, 2 PUT, 3 DELETE, 4 HEAD, 5 PATCH. cachePolicy 0 normal, 1 bypass cache, 2 skip validation, 3 cache only. Progress is a percent when the content length is known. Local refusals get `ERR_ACCESS_DENIED` (-10). Nothing is sent after cancel.
- **Q69. `setExcludedDomains:`.** What are the domains excluded from (ad blocker, Boosts, history, something else), what is the element type, and when does the app pass a non-empty list? Current behavior: stored, no effect.
- **Q70. `effectiveTopLevelDomainFromHost:includePrivateRegistries:`.** Does it return the registrable domain (eTLD+1, `example.co.uk` for `a.b.example.co.uk`) or the public suffix itself (`co.uk`)? What does it return for IP addresses, single-label hosts and hosts that are a registry (empty string or the host)? Current behavior: eTLD+1; the host unchanged when there is none.
- **Q71. `getBase64EncodedEncryptionKey`.** When does the app call it, and what does it expect? Options: base64 of the Safe Storage password, of the derived AES key, or of something else entirely. Is nil acceptable? This exposes the key that protects cookies, passwords and tracked preferences, so arc-alive will not guess. Current behavior: the generated stub (logs, returns nil).
- **Q72. `-[ArcLocalState getBrowserPolicy:error:]`.** What are the raw values of the `browserPolicy` argument (which enterprise policies), what object class is returned, and what does stock return when the policy is not set (nil with an error, nil without one, or NSNull)? Current behavior: the generated stub (nil with an `ArcErrorDomain` error).
- **Q73. Import enums and semantics.** Raw values of `ArcImportType`, `ArcImportSourceID`, `ArcImportCategoryType` bits and `ArcImportSourceProfileLoadAccess`. Which sources stock offers on macOS (Chrome, Edge, Brave, Safari, Firefox, ...). We ask because Chromium's mac importer reads only Safari and Firefox, so Chrome-family sources would need an engine-own importer. Also:
  - the argument and effect of `importPasswords:`;
  - how `withAllowedExtensions:` and `withBookmarkImportTargets:` are used, and whether bookmarks are written into the profile's BookmarkModel or only returned through `getImportedBookmarksTree:`;
  - what `skipExistingCookies` does;
  - when `didImportLockDialogShow:withDialogBody:completion:` and `didImportSessionWindows:` are sent.

  Current behavior: Chromium importer numbering, imports written to the profile and also kept for `getImportedBookmarksTree:`, headless (no lock dialog), `importPasswords:` a no-op.
- **Q74. Tracked-preference seed of the stock engine.** Unbranded Chromium uses an empty seed for the legacy MACs and encrypted hashes in `Secure Preferences` (`CreateProfilePrefStoreManager`). Does stock use the empty seed? If it is Google-branded or has its own `pref_hash_seed.bin`, every protected preference of an existing profile fails validation in arc-alive even with the right Safe Storage key. A check: the stock `Secure Preferences` `protection.super_mac` of a profile equals HMAC-SHA256 with key "" over IOPlatformUUID + "" + the JSON of `protection.macs`; `tools/make_stock_profile.py verify` checks exactly that.

## BUILD.gn changes (engine/BUILD.gn, arc_core)

- sources: add `"core/arc_app_misc.h"`, `"core/arc_app_misc.mm"`, `"core/arc_import.h"`, `"core/arc_import.mm"`.
- inputs: add `"gen/stubs/ArcCpuInfo.inc"`, `"gen/stubs/ArcCrashKeysReporter.inc"`, `"gen/stubs/ArcImage.inc"`, `"gen/stubs/ArcImageRep.inc"`, `"gen/stubs/ArcImportSource.inc"`, `"gen/stubs/ArcImportSourceProfile.inc"`, `"gen/stubs/ArcPerformanceController.inc"`, `"gen/stubs/ArcURLLoadCancellationToken.inc"`, `"gen/stubs/ArcURLUtilities.inc"`.
- deps: add `"//chrome/browser/importer"`, `"//components/bookmarks/browser"`, `"//components/user_data_importer/common"`, `"//services/network/public/cpp"`, `"//ui/accessibility:ax_base"`. `//components/url_formatter`, `//net` and `//chrome/browser` are already there.
- frameworks: add `"ImageIO.framework"`.
- `arc_import.mm` needs the profile-data agent's `arc_bookmarks.{h,mm}` in the same target.
- Run `python3 tools/gen_api.py` after merging. I left the shared generated files uncommitted (`engine/api/ArcCore.h`, `engine/gen/arc_stub_classes.mm`, other agents' .inc files); only my classes' new .inc files are committed.

## run.sh / main.m / hooks

- No changes needed to `tests/host/run.sh` or `main.m`; `build.sh` globs `scenario_*.m`. Suggested runs: `tests/host/run.sh https://example.com lifecycle,import` and `tests/stock_profile/run.sh`.
- No hook lines into other agents' files.
- `tests/host/check_run.py` now also checks `ChromeFeatureState` for the stock feature state (BackForwardCache override trial, UkmSamplingRate Sampled_NoSeed_Stable, no testing-config studies).

## Chromium patches

None. `build/args.gn` is unchanged.

## Scenarios

- `scenario_stock_profile.m` (`stock_profile`): three Local State profiles. Default's DSE is duckduckgo.com. Loads Profile 1 and Profile 2: Profile 1 has DSE google.com and the unpacked "Stock Profile Fixture" listed and enabled, Profile 2 has DSE ecosia.org. Then waits 5 s for the deferred encrypted-hash revalidation. Uses `getDefaultSearchEngine` and `listExtensions` from other areas.
- `scenario_lifecycle.m` additions:
  - `ArcCpuInfo` reports "unknown"/"arm" on arm64.
  - `ArcURLUtilities`: eTLD+1 and IDN decoding.
  - `getHistogramsJSON` is non-empty and `getGPULogMessages` returns an array.
  - `getNonDefaultFlags:` completes asynchronously with an array.
  - `loadUrl:withDelegate:` on the host URL returns a token and ends with headers or a net error; `cancelUrlLoad:nil` is harmless.
- `scenario_import.m` (`import`):
  - every import completion is asynchronous and delivers arrays of `ArcImportSource`/`ArcImportSourceProfile`;
  - `availableExtensions:` delivers an array;
  - an unknown source gives an empty list;
  - `getImportedBookmarksTree:` is nil before any import;
  - `import:` without a source fails with an error.

## Not finished

- Real-keychain run of the stock profile test (needs the rebuilt framework for `--arc-alive-keychain-create-password`); only the mock-key run was possible. Profiles 1 and 2 at runtime and the new feature state need the rebuilt host as well.
- `getBase64EncodedEncryptionKey`, `getBrowserPolicy:error:` (Q71, Q72). Also `getGPULogMessages` contents, crash key emission, `simulateLowBatteryStateForDuration:`, the import lock dialog and Chrome-family import sources (Q73).
- The `arcCategoryEnabledFlag`/`SetLogMessageHandler` stubs in `arc_c_functions.mm` (tracing area) are unchanged.

## Round 2

- The integrator's run of `tests/stock_profile/run.sh` (KEYCHAIN=create, rebuilt framework) failed three checks: Profile 1 keyword rows, Profile 2 keyword rows, and Profile 2 `default_search_provider_data.template_url_data`. The column diff showed these were fixture inaccuracies, not engine behavior:
  - Profile 1 (Google is the fallback default engine): Chromium refreshed the Google row from its built-in data. The fixture had a wrong `suggest_url` (it lacked `{google:suggestPath}`) and empty `alternate_urls`, `image_url` and `image_url_post_params`.
  - Profile 2 (Ecosia): the stored `url` loses the `&addon=opensearch` regulatory parameter. Chromium adds regulatory search parameters at runtime and does not store them in the row or the DSE pref.
  - Stock runs the same Chromium 156 code, so stock-written data already carries the built-in values. A real stock profile would not be rewritten.
- Fix (`tools/make_stock_profile.py`):
  - The Google row now has the built-in `suggest_url`, `alternate_urls`, `image_url` and `image_url_post_params`.
  - The Bing row now has its built-in `image_url` and `image_url_post_params`.
  - The regulatory parameters are dropped from the Bing, Ecosia, Brave and Perplexity URLs.
  - DSE prefs take `alternate_urls` and image fields from the row.
- `check_profile.py` now prints the exact column diff for every changed keyword row and the changed keys of a changed tracked dictionary.
- No engine files were changed in this round, so no build cycle was needed. I reran under `/tmp/arc-alive-build.lock`:
  - `tests/stock_profile/run.sh` (KEYCHAIN=create, scenario `stock_profile`) passes every check: 53 ok, 0 FAIL, 7/7 host checks.
  - All three profiles load, their Secure Preferences are rewritten by Chromium, and every authenticator stays valid for the run's key.
  - There is no reset, every keyword row and DSE is unchanged, and the feature state is as stock.
  - Log: `out/logs/stock-profile-check.txt`.
- Groups `lifecycle` and `import` passed 27/27 in the integrator's run.

## Round 3

- `periodicHistogramSamplesAvailable:` (report 001 "Cosmetic and telemetry", report 002 "Other differences"), in `arc_app_misc.mm`:
  - `ArcHistogramSamples` and `ArcHistogramSample` are now hand-written.
  - Each sample fills `browserMemoryFootprintMb`, `gpuMemoryFootprintMb`, `networkServiceMemoryFootprintMb`, `extensionMemoryFootprintMb` and `utilityMemoryFootprintMb`. Each field is an `ArcHistogramSample` whose `value` is an `NSNumber` in MB of private footprint, plus `browserIsVisible`; all other fields stay nil.
  - The data comes from `MemoryInstrumentation::RequestPrivateMemoryFootprint`. Extension renderers are recognised through `extensions::ProcessMap`, and the network service by its service name.
  - Timing: a 60 s repeating timer started at browser start, plus one sample 10 s after a delegate is registered. The spec gives no period.
  - A sample is taken only while a delegate is registered. `setHistogramSamplesDelegate:` now forwards to `arc::SetHistogramSamplesDelegate`.
- `ArcCpuInfo`: the hand-written `-init` is the only initializer, and it is what the app calls (`[[ArcCpuInfo alloc] init]`, report 002).
- Audit for callbacks fired in response to the app's own calls:
  - Found and fixed one loop risk: `accessibilityModeChanged:` used to be posted after every accessibility toggle, so an observer that toggled again from its callback could loop. It is now sent only when the `AXMode` string actually changes.
  - Nothing else in my files fires a callback from an app getter. Completions asked for by the app (`getNonDefaultFlags:`, URL loads, import) are delivered once each.
- Lifecycle checks added:
  - no sample arrives synchronously from app calls;
  - a sample arrives with the five footprints set and `totalMemoryFootprintMb` nil.
- BUILD.gn inputs for the integrator: add `"gen/stubs/ArcHistogramSample.inc"` and `"gen/stubs/ArcHistogramSamples.inc"`. The build passed without them.
- Cycle (`scripts/locked_cycle.sh lifecycle,import`): PASS, 29 host checks, 0 failed (sample: browser 42 MB, gpu 83 MB, network 23 MB).
