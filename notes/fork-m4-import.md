# fork-m4-import: browser data import (Q73) and tracked-preference seed test (Q74)

Materials: `spec/` (handoff v4), upstream Chromium 156.0.8078.48 at /Volumes/T9/chromium/src, Apple public documentation. Nothing from Arc, Dia, the VM or the spec team. Synthetic fixtures only; no real browser profile was read (with `--arc-alive-import-root` every source is looked up under the fixture and Firefox detection is skipped).

Nothing committed. Both engine files compile with `scripts/compile_one.sh` (0 errors) and `scenario_import.m` passes `clang -fsyntax-only` with the host's flags. One `locked_cycle.sh lifecycle,import` attempt built the framework; the host build then failed on three ARC retain-cycle warnings in my scenario. I fixed them, then stopped when the process changed. The scenario has **not been run yet**.

READY 05:51: groups to run: `lifecycle,import`; `tests/stock_profile/run.sh` (default) and `WRONG_KEY=1 tests/stock_profile/run.sh`.

## Changed paths

- `engine/core/arc_import.mm` (rewritten), `engine/core/arc_import.h` (new init/accessor declarations)
- `engine/core/arc_import_reader.h`, `engine/core/arc_import_reader.mm` (new: blocking readers)
- `engine/BUILD.gn` (shared): sources `core/arc_import_reader.h/.mm`; deps `//components/password_manager/core/browser/import:csv`, `//sql`; framework `Security.framework`
- `tests/host/scenario_import.m` (extended), `tests/host/import_fixture.py` (new)
- `tests/host/run.sh` (shared, two small hooks): for a scenario list containing `import` it runs `import_fixture.py create out/host/import-fixture` and passes `--arc-alive-import-root` / `--arc-alive-import-keychain-prefix`; after `check_run.py` it runs `import_fixture.py verify <profile>`, which can fail the run
- `tests/stock_profile/check_seed.py` (new), `tests/stock_profile/run.sh` (runs check_seed.py; new `WRONG_KEY=1` mode), `tests/stock_profile/check_profile.py` (new `--expect-reset`)

## Behavior (Q73)

- Source ids are Arc's `ArcImportSourceID`: 2 Chrome, 3 Firefox, 4 Safari, 6 Edge (5 is accepted as Edge in `loadImportSourceProfiles:`), 7 Brave, 8 Vivaldi, 9 Opera, 10 Opera GX, 11 Arc. 12 is never offered. 0, 1 and 13 or more give an empty result. `ArcImportSource.type` and `ArcImportSourceProfile.type` are the source id (ArcImportType is open).
- Detection runs off the main thread (ThreadPool MayBlock), in two parts:
  - Firefox comes from Chromium's `ImporterList`. Chromium's own Safari entry is dropped.
  - Chromium-family browsers are found by their data directory under `~/Library/Application Support` (`Google/Chrome`, `Microsoft Edge`, `BraveSoftware/Brave-Browser`, `Vivaldi`, `com.operasoftware.Opera`, `com.operasoftware.OperaGX`, `Arc/User Data`). There is one profile per `Local State` `profile.info_cache` entry (or `Default`); for Opera the directory itself is the profile. Categories are offered only for files that exist: History, Bookmarks, Network/Cookies or Cookies, Login Data, Web Data. The engine's own user-data-dir is excluded.
  - Safari is always offered on macOS. Its profile has bookmarks if `~/Library/Safari/Bookmarks.plist` is readable and history if `History.db` is readable.
- `loadImportSourceProfiles:` completes with access 0 and the matching profiles. For Safari with neither file readable (no Full Disk Access) it completes with access 1 and an empty array.
- Import, for Chromium-family sources and Safari: the engine's own `OwnImportJob`.
  - Each category is read on a blocking sequence from a private copy of the database (with any -wal/-journal file), then written on the UI thread through `ProfileWriter` and the services.
  - Callback order: `didImportInitialize:` (synchronous), `didImportStart:`, then `didImportCategoryStart:`/`End:` for each requested and supported bit in ImportItem order, then `didImportEnd:withError:`. Every callback carries the same `ArcImportSourceProfile` object, so `sourcePath` is the same throughout.
  - A category whose data cannot be read or decrypted ends with an `NSError`.
  - **History**: rows with visits (`SOURCE_OS_MIGRATION_IMPORTED`, or Safari's own visit source). For Safari: visit count, the latest visit time (CFAbsoluteTime) and the latest non-null title.
  - **Bookmarks**: the Chrome JSON roots `bookmark_bar` (toolbar), `other` and `synced`; Safari's `BookmarksBar` (toolbar), `BookmarksMenu` and other lists. The reading list is skipped. They are written into the profile with Chromium's rules (into the bar if it is empty, otherwise into "Imported From <name>") and kept for `getImportedBookmarksTree:`. The writer waits for the BookmarkModel to load.
  - **Cookies**: Chromium's cookie schema. Columns missing in older schemas get defaults. The value is v10-decrypted, and from DB version 24 the SHA-256(host) prefix is checked and stripped. Partitioned and session cookies are skipped. Cookies are set through the profile's CookieManager. `skipExistingCookies` YES keeps any cookie that already exists with the same name, domain and path.
  - **Passwords**: rows of `logins` that are not blocklisted, with the password decrypted, stored as `kImported` forms.
  - **Autofill**: autocomplete entries from `autofill`, plus local cards from `credit_cards` (number decrypted). A card is added only if its number is not already stored.
- Decryption: the source's Safe Storage password (`<Name> Safe Storage` / account) is read with `SecItemCopyMatching` on the blocking sequence, then AES-128-CBC with a key from PBKDF2-SHA1 ("saltysalt", 1003 rounds), as Chromium does on macOS. In production, reading another browser's item shows the system Keychain access prompt, off the main thread. If it is denied, the cookie, password and card categories end with "Safe Storage key is not available".
- Firefox: Chromium's `ExternalProcessImporterHost` (headless), as before.
- Lock dialog: `didImportLockDialogShow:withDialogBody:completion:` is sent:
  - for Firefox while its profile lock (`FirefoxProfileLock`, checked on a blocking sequence) cannot be acquired;
  - for Safari while `com.apple.Safari` is running.
  YES re-checks and asks again if the browser is still running. NO, or a delegate without the method, ends with `didImportEnd:` and an error, and no `didImportStart:`. Title "Quit <browser> to continue importing", body "<browser> is still running and holds its data. Quit <browser>, then continue."
- `importPasswords:` takes an `NSString` (or `NSURL`) path to a Safari `Passwords.csv` (Title,URL,Username,Password,Notes,OTPAuth). It is parsed with Chromium's `CSVPasswordSequence`. Valid http(s) entries go to the profile password store as imported forms, with the note kept. Other entries (for example otpauth) are skipped.
- Test switches: `--arc-alive-import-root=<dir>` replaces Application Support and `~/Library` with `<dir>` and hides Firefox. The file `<dir>/Safari/arc-alive-safari-running` stands for "Safari is running". `--arc-alive-import-keychain-prefix=<p>` prefixes every source Keychain service.
- Not implemented (TODO): `availableExtensions:` stays `@[]`, `allowedExtensions` and `bookmarkImportTargets` are ignored, `didImportSessionWindows:` is never sent, source 12 is not offered, `initWithSafariExportedData:...` is still a stub.

## Test (scenario `import`, run.sh fixture)

- `import_fixture.py create` builds:
  - a Chrome `Default` profile ("Person 1") with Chrome 156 tables: two bar bookmarks (one in folder Work) and one other bookmark; one history URL; one v10 cookie (DB version 24 with the hash prefix); one login; one autocomplete entry; one card;
  - a Safari library: bar, menu and reading-list bookmarks, two visits of one URL, and the running marker;
  - a `Passwords.csv` with one web entry and one otpauth entry.
- The scenario adds the fixture's Keychain item itself with `SecItemAdd`, so the host reads it without a prompt, and deletes it at the end.
- Checks:
  - source ids exactly {2, 4};
  - the Chrome profile fields and access 0;
  - Chrome import of categories 0x7f: exact callback order `init start s1 e1 s2 e2 s4 e4 s8 e8 s64 e64 end` with no errors and one sourcePath;
  - the imported history visible to `searchHistory:`; the bookmarks in `getImportedBookmarksTree:`; the cookie decrypted (`getAllCookies:`);
  - Safari: access 0, categories 3; lock dialog, then YES after the marker is removed, then `s1 e1 s2 e2 end`;
  - Safari history with the latest title; bar and menu bookmarks, no reading list;
  - declining the lock dialog gives `init lock end` with an error;
  - Safari files set to mode 000 give access 1 and an empty array;
  - `importPasswords:` on the CSV.
- After the run, `import_fixture.py verify` reads the profile's `Login Data` and `Web Data`: the Chrome login (alice) and the CSV login (bob) are stored, carol is not, and the autocomplete entry and the card are stored.
- Results: **not run yet** (see READY).

## Q74

- `tests/stock_profile/check_seed.py` (run by `tests/stock_profile/run.sh`): `build/args.gn` is unbranded, no file in `chromium-patches/`, `engine/` or `build/` mentions `pref_hash_seed`, `IDR_PREF_HASH_SEED_BIN`, `ProfilePrefStoreManager` or `GOOGLE_CHROME_BRANDING`, and the fixture seed is empty. Run here: 3/3 ok.
- The positive case was already covered and is unchanged. The default `tests/stock_profile/run.sh` writes the profiles with the run's key and requires every tracked value to be unchanged, no reset, and every legacy MAC, encrypted hash and super MAC/hash valid.
- New negative case, `WRONG_KEY=1 tests/stock_profile/run.sh`: profiles written with one password, engine run with another. Upstream behavior (`PrefHashStoreImpl::CheckValueInternal`, Chromium 156):
  - with an encryptor available, a stored encrypted hash takes priority; when it fails to validate, the value is `CHANGED_ENCRYPTED` and the legacy MAC is not consulted, even though it would validate on the same Mac;
  - `ENFORCE_ON_LOAD` prefs then reset, and `prefs.preference_reset_time` is written.
  `--expect-reset` therefore requires `preference_reset_time` in every profile and still requires every authenticator in Secure Preferences to be valid for the run's key, since Chromium re-hashes. It prints the changed tracked values and whether the unpacked extension (extensions.settings, `NO_ENFORCEMENT`) was kept, as information. Not run yet.

Resolution text for spec-questions.md:
- **Q73, answered (v4, 11.5):** Arc source ids 2 to 12 (5 accepted as Edge; 12 not offered). The engine's own Chromium-family importer covers history, bookmarks, cookies (skipExistingCookies YES keeps existing), passwords and autofill/cards, decrypting with the source's Safe Storage item. The Safari importer covers bookmarks and history, with load access 1 when Safari's data is unreadable. Firefox uses Chromium's importer. The lock dialog is sent while Firefox holds its profile lock or Safari is running. `importPasswords:` imports a Safari Passwords.csv into the password store. Open parts are in Q9x-import-2 to -4.
- **Q74, answered (v4, 11.1):** the seed stays empty (unbranded upstream; `check_seed.py`); `tests/stock_profile/run.sh` validates every protected preference with the correct key; `WRONG_KEY=1` shows the upstream reset with a wrong key.

## New questions

- **Q9x-import-1. Keychain items and directories of Chromium-family sources.** The engine reads `Chrome Safe Storage`/`Chrome`, `Microsoft Edge Safe Storage`/`Microsoft Edge`, `Brave Safe Storage`/`Brave`, `Vivaldi Safe Storage`/`Vivaldi`, `Opera Safe Storage`/`Opera` (also for Opera GX) and `Arc Safe Storage`/`Arc`, from the data directories listed above. Which items and directories does stock use, especially Opera GX? Does stock read them directly, with the system's Keychain prompt?
- **Q9x-import-2. `ArcImportType` values and `ArcImportCategoryType` bits.** The engine uses the source id as `type` and Chromium's ImportItem bits as categories (1 history, 2 bookmarks, 4 cookies, 8 passwords, 64 autofill and cards). Log the `withCategories:` value of an "everything" import and of a bookmarks-only import, plus `didImportCategoryStart:` values and `type` for each source.
- **Q9x-import-3. Extensions and session windows.** What does `availableExtensions:` deliver (element class), how does the app apply `allowedExtensions` (install from the Web Store by id?), and when is `didImportSessionWindows:` sent with which element class? Currently `@[]`, ignored, and never sent.
- **Q9x-import-4. Source 12 (Safari exported data).** How does the app hand the export to the engine: does it use `initWithSafariExportedData:profileName:name:categories:` with a zip path or a directory, and which categories? Currently not offered, and the initializer is a stub.

## Round 2 (after the parent's cycle: lifecycle,import 53 checks, 2 failed, plus the post-run password check)

- Failure: the Chrome cookie and password categories ended with "Safe Storage key is not available". History, bookmarks and every Safari check passed, and the scenario's `SecItemAdd` of the fixture item returned 0.
- A standalone probe (in /tmp, never the host and never a real browser's item) did the same `SecItemAdd`, then the engine's exact `SecItemCopyMatching` query, PBKDF2 and AES-CBC on an `import_fixture.py` `Login Data`. Result: copy 0, decrypt 0, `alice-secret`. So the crypto and the query shape are correct, and the difference has to be in the service name the engine builds or in the process context.
- Changes:
  - `tests/host/run.sh`: the Keychain prefix is now `arc-alive-import-test-<t>-`, with no spaces and no trailing space, so nothing between run.sh, HostOption and Chromium's CommandLine can alter it. The old value ended in a space.
  - `engine/core/arc_import_reader.mm`: logs `ArcCore import: Keychain item "<service>" / <account> not readable: <OSStatus>`, `decryption failed: <status>`, and the counts of undecryptable cookies and passwords. No secret is logged.
  - compile_one: 0 errors.
- If it still fails, the WARNING line in the run log shows the service the engine asked for and the OSStatus.

READY (round 2): groups to run: `lifecycle,import`; `tests/stock_profile/run.sh`; `WRONG_KEY=1 tests/stock_profile/run.sh`.

## Round 3

- Parent's round 2 results: `lifecycle,import` 53/53 host checks pass and the Chrome import is fixed; `stock_profile` with the correct key passes. `WRONG_KEY=1`: check_profile saw the upstream reset in 3 of 3 profiles, with every authenticator re-signed valid. The run still exited 1 because three checks in `scenario_stock_profile.m` expect the stock values.
- Fix:
  - `tests/stock_profile/run.sh` passes `--host-expect-pref-reset=1` in WRONG_KEY mode.
  - `tests/host/scenario_stock_profile.m` (minimal edit) then expects google.com, the build default, as every profile's search engine, and only logs whether the unpacked extension is enabled. In the run, developer mode was reset in Profile 1, so the unpacked extension is not loaded.
  - Syntax check ok.
- Observed upstream behavior with a wrong key, for Q74: the encrypted hashes fail and the legacy MACs are not consulted, even though they would validate on this Mac. In each profile the `ENFORCE_ON_LOAD` values reset: show_home_button, homepage_is_newtabpage, homepage, restore_on_startup, startup_urls, and also the default search provider and extensions.ui.developer_mode where those were set. `prefs.preference_reset_time` is written, and Secure Preferences is re-signed with the new key.
- "page servers stopped with the host (1 left)": neither `scenario_import.m`, `scenario_lifecycle.m` nor `import_fixture.py` starts an http.server. The pgrep in run.sh matches any matching server on the machine, so the leftover is from another group or another fork's run.

READY (round 3): groups to run: `WRONG_KEY=1 tests/stock_profile/run.sh` (and `tests/stock_profile/run.sh` to confirm the default mode is unchanged).

## Round 4

- The post-run verify crashed because a leftover query on `local_credit_cards` (a table Chromium 156 does not have) was still in it; my round 1 edit had not applied. It now queries only `credit_cards` (`kCreditCardsTable` in payments_autofill_table.cc). Any sqlite error is printed and the query returns no rows, so the check fails cleanly instead of with a traceback.
- `import_fixture.py verify out/host/profile` on the parent's last run (read-only): 5/5 ok (Chrome password, CSV password, non-web entry skipped, autocomplete, payment card); exit 0.

READY (round 4): groups to run: `lifecycle,import`.
