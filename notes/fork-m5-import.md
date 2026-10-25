# Fork m5 import: v5 Q99, Q100, Q101, Q102, Q73 amendments

Materials: spec/ (v5, runtime-observations.md 12.6), upstream Chromium 156 source, this repo. Compile-checked only (`scripts/compile_one.sh` for both engine files, `clang -fsyntax-only` for the scenario). Not built, not run.

## What changed

- `engine/core/arc_import_reader.h/.mm`
  - `arc::import::Category` enum with the ArcImportCategoryType bits 0x1 to 0x800, plus `kChromiumImporterItems = 0x7f` (the low seven bits equal Chromium's ImportItem values).
  - Q100: autofill (0x40) now reads only autocomplete entries; payment cards are their own category 0x100 (the Keychain is touched only for 0x4, 0x8 and 0x100). Chromium-family `supportedCategories` = files present: 0x1, 0x2, 0x4, 0x8, 0x40 and 0x100 for Web Data, 0x80 when the profile has importable extensions. That is 0x1CF for a complete profile. Safari stays 0x3. Firefox keeps Chromium's `services_supported`.
  - Q99: Chrome Canary (`Google/Chrome Canary`, Chrome's Keychain item, `Google Chrome Canary.app`) reported as source/type 2, name "Google Chrome Canary".
  - Q100 (stock lists type 11, the local Arc): `DetectFamilyProfiles()` no longer excludes the running engine's own user-data-dir. Inside Arc this lists Arc's own profiles as type 11, as stock does.
  - Q101: `ReadFamilyExtensions(dir)` reads `extensions.settings` from `Secure Preferences` and `Preferences`. Kept: location 1 with `from_webstore` (reinstalled from the Web Store by id) and location 4 (unpacked, reinstalled from its directory if it still exists). Dropped: component, external, policy, default and OEM installs, themes and apps. The manifest comes from `manifest.json`, or from the stored `manifest` if that file is missing.
- `engine/core/arc_import.mm`
  - `availableExtensions:` returns `NSArray<ArcExtensionInfo *>` built with `extensions::Extension::Create` (localized, built on a blocking sequence) through ArcExtensionInfo's existing `initArcWithExtension:profile:` with a nil profile, so `enabled` is NO. Safari and Firefox return `@[]`.
  - Import with 0x80: installs the wanted source extensions through `ArcBrowserContextExtensions installExtensionFromWebstore:unattended:YES completion:` or `installExtensionFromUnpackedPath:completion:`, so the app sees the normal extension callbacks. Already installed ones are skipped. A nil `allowedExtensions` means no filter, otherwise it is an array of id strings or ArcExtensionInfo. The category ends after every install completes, with an error counting the failures.
  - Firefox: the mask passed to Chromium's importer is `items & 0x7f`. ImportObserver now guarantees exactly one start and one end per requested bit: an end without a start is dropped, and at ImportEnded open starts are closed and requested bits Chromium never reported get a start and end pair. The own-importer path already paired them.
  - Lock dialog NO already cancelled that profile's import with an error (12.6 amendment); unchanged. `didImportSessionWindows:` is never sent.
  - Q102: source 12 still not offered (TODO closed).
- `tests/host/import_fixture.py`: the Chrome fixture profile's `Preferences` has an unpacked extension (real directory, id computed as Chromium does from the real path, written to `<root>/unpacked-extension-id`), a Web Store entry with a fake id and manifest under `Extensions/`, a component entry and a default-installed entry, which must both be skipped.
- `tests/host/scenario_import.m` (group `lifecycle,import`):
  - Chrome `supportedCategories == 0x1CF`.
  - `availableExtensions:` gives exactly the two importable entries as ArcExtensionInfo (store one `fromWebstore` YES with id and version 2.0, unpacked one NO).
  - The Chrome import runs with 0x1CF and `allowedExtensions @[unpackedId]`; expected events `init start s1 e1 s2 e2 s4 e4 s8 e8 s64 e64 s128 e128 s256 e256 end`.
  - After the import, `listExtensions` contains "Import Unpacked Extension" and not "Import Store Extension" (no Web Store network access in the test).
  - `import_fixture.py verify` still checks the card (now written by 0x100).

## Edits needed elsewhere

- None required to build. `engine/BUILD.gn` already depends on //extensions (arc_extensions.mm uses the same headers). If the link misses `extension_l10n_util`, it is in `//extensions/common`.
- Optional cleanup: arc_import.mm redeclares `@interface ArcExtensionInfo () - initArcWithExtension:profile:`. Moving that declaration into `arc_extensions.h` would share it:
  ```objc
  namespace extensions { class Extension; }
  class Profile;
  @interface ArcExtensionInfo ()
  - (instancetype)initArcWithExtension:(const extensions::Extension*)extension
                               profile:(Profile*)profile;
  @end
  ```

## Risks to check in the run

- The unpacked install turns on developer mode in the test profile, as `installExtensionFromUnpackedPath:` always does. If the extensions or toolbar_idle groups share that profile, they could see one extra extension. They run as separate groups with their own profiles, so this should not happen.
- If Chromium's unpacked id differs from the fixture's computed id, only the `allowedExtensions` filter is affected (the filter compares source preference keys, which are the fixture's ids), so the install check still holds.

## TODOs left

- `bookmarkImportTargets` not applied (the app passes nil, 12.6).

## Proposed spec questions

1. Which `name` does stock give a Chrome Canary profile (`Google Chrome Canary` or `Google Chrome`), and can Canary and Chrome profiles show up side by side under type 2?
2. When the running Arc's own profiles are listed as type 11 import sources, does stock leave out the profile the import targets (or every loaded profile), and does it read them while they are open?
3. For 0x80, does stock also reinstall unpacked source extensions from their directory, or only Web Store ones? Is a disabled source extension installed, and installed disabled?
