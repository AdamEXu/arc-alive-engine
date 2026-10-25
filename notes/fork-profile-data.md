# Fork report: profile-data (milestone 3)

Materials: `spec/` (v3), `integration-reports/001.md`, upstream Chromium 156.0.8078.48 at /Volumes/T9/chromium/src, public docs. Nothing from Arc, Dia or the spec team's repository.

Commits: `6ed7c0b`, `80418fe`, `f3ea846`, `12879a3` (all compile-checked with `scripts/compile_one.sh`; host files syntax-checked; no full build, no host run).

## What was implemented

1. **Content settings (Q24, 10.13)**, `engine/core/arc_br_site_settings.mm`
   - Explicit table `kArcContentSettingsTypes` (37 entries, `static_assert`) maps Arc's 0-36 to Chromium 156 types (0 GEOLOCATION, 1 GEOLOCATION_WITH_OPTIONS, 2 MEDIASTREAM_CAMERA, ... 29 AUTO_PICTURE_IN_PICTURE, ... 36 LOOPBACK_NETWORK). Reads index the table; `getChangedContentSettingsForOrigin:` iterates Arc types 0-36, so no type outside 0-36 is ever returned and unmapped Chromium types are not exposed.
   - `getContentSettingForOrigin:withContentSettingType:` with a type >= 37 returns nil; types whose Chromium type is not in `ContentSettingsRegistry` report siteSetting 0.
   - `ArcSiteSetting`: 0 = no user rule of the origin's own, otherwise Chromium `ContentSetting` 1 allow, 2 block, 3 ask. Settings outside 1-3 (session only etc.) report 0; input > 3 is ignored; 0 resets the rule. `permissionType` = the Arc content settings type.
   - Accepts NSArray, NSSet, NSOrderedSet, NSIndexSet or a single NSNumber for the type collections.
   - New `setPermissionsForOrigin:withPermissionTypes:withSiteSetting:` (forwarder in `arc_browser_context.mm`, implementation `arc::SetPermissions`): elements read as `ArcPermissionRequestType` (10.6) and mapped like Chromium's `permissions::RequestTypeToContentSettingsType` (geolocation through `GeolocationContentSettingsType()`), plus 15 multiple downloads -> AUTOMATIC_DOWNLOADS and 7 file system access -> FILE_SYSTEM_WRITE_GUARD; 6 disk quota, 11 identity provider, 19 protocol handler and 27 ambient login have no content setting and are ignored.
2. **Cookies (Q22, 10.11)**, `arc_br_cookies.mm`: `sameSite` = `net::CookieSameSite` + 1 both ways (explicit switches); out-of-range input -> unspecified. `expirationDate` already seconds since 1970, 0 for session cookies.
3. **Search engines (Q26, 10.15)**, `arc_preferences.mm`: `%s` stored as `{searchTerms}` (unchanged); returned `url` is `TemplateURLRef::ReplaceSearchTerms` with the literal search terms `{searchTerms}` and the service's `SearchTermsData`, so other tokens are expanded and the placeholder comes back as `%7BsearchTerms%7D` (fallback for invalid refs: raw template with `{searchTerms}` replaced). `status` = `TemplateURLData::ActiveStatus` (0/1/2); `addSearchEngine:` stores `is_active = kTrue`, so app-added engines report 1, prepopulated keep their real status.
4. **History and downloads (Q30-Q34, 10.17)**: `expireHistory:` takes an NSSet<NSURL*> (NSArray also accepted); nil or empty set expires all history; a non-empty set expires all visits to those URLs; a non-empty set with no valid URL expires nothing (status 0) instead of everything. Status 0 success, 1 no history service. Removed the `ArcHistoryQueryOptions` / `NSDate` argument forms. Closed the Q30, Q31, Q33, Q34 TODOs (behavior unchanged). Q25 (favicons) behavior unchanged, TODO now Q77 with Chromium 156's non-mask IconType noted.
5. **Bookmarks**, new `engine/core/arc_bookmarks.{h,mm}`
   - `@implementation ArcBrowserContext (Bookmarks)`: `getBookmarksTree` (root node, nil until the model is loaded), `addBookmark:withUrl:withParent:withIndexInParent:withUuid:`, `addBookmarkFolder:withParent:withIndexInParent:withUuid:`, `editBookmark:withNewURL:`, `renameBookmark:withTitle:`, `moveBookmark:newParent:atIndex:`, `removeBookmark:withParent:`, `clearBookmarks` (`RemoveAllUserBookmarks`), `isBookmarked:`, `add/removeBookmarkModelObserver:` on Chromium's `BookmarkModel` (`BookmarkModelFactory`).
   - Argument classes (all `id` in the spec): titles NSString; URLs NSURL or NSString; nodes and parents an `ArcBookmarkTreeNode`, a UUID (NSUUID or string, maps to `BookmarkNode::uuid`) or a node id (NSNumber or decimal string); nil parent = bookmarks bar; index < 0 or past the end appends. Add fails (NO) on an unknown parent, a non-folder or managed parent, an invalid URL or a UUID already in use (Chromium CHECKs on duplicates); an invalid/absent UUID gets a random one. Permanent and managed nodes cannot be renamed, edited, moved or removed; a folder cannot move into its own subtree; `removeBookmark:withParent:` fails when `parent` names a node other than the bookmark's parent.
   - `ArcBookmarkTreeNode` (hand-written): `nodeType` = `BookmarkNode::Type` (0 URL, 1 folder, 2 bookmark bar, 3 other, 4 mobile), `nodeID` / `parentNodeID` = decimal node ids, `uuid` lowercase, `index` in parent (-1 for the root), `url`, `title`, `faviconUrl` (if loaded), `dateAdded`, `dateFolderModified`. Live wrappers (nodes of a loaded profile's model) re-read the node on each property access (looked up by UUID, O(1)), `liveChildren` builds wrappers of the current children, and `isValid` becomes NO once the node is removed (the last values stay readable). Nodes of other models are snapshots (whole subtree copied, `isValid` YES). `isEqual:` compares uuid and node id.
   - `ArcBookmarkImportTargets`: `initWithBookmarkBarBookmarksTargetNode:withOtherBookmarksTargetNode:` stores the two `ArcBookmarkTreeNode`s (other classes ignored).
   - Observer: weak `NSHashTable` per context (7.12); informal selectors `bookmarkModelLoaded` and `bookmarkModelChanged` (no arguments) sent when the observer responds; changes are coalesced into one `bookmarkModelChanged` per main-loop turn and suppressed during Chromium's extensive changes (import), with one notification at the end. See Q78.
   - **For agent "startup" (import)**, declared in `arc/core/arc_bookmarks.h`:
     - `ArcBookmarkTreeNode* arc::BookmarkTreeNodeFromNode(const bookmarks::BookmarkNode* node)`: nil for null; live wrapper if the node's root is the root of a loaded profile's `BookmarkModel`, else a deep snapshot. Use it for `getImportedBookmarksTree:` (still a stub; it belongs with import).
     - `const bookmarks::BookmarkNode* arc::BookmarkNodeFromTreeNode(ArcBookmarkTreeNode*, bookmarks::BookmarkModel*)`: the model's node for a wrapper (null if removed or from another model); use it to resolve `ArcBookmarkImportTargets.targetNodeFor*` to import destinations.
6. **localStorage**, new `engine/core/arc_local_storage.mm` (`@implementation ArcBrowserContext (LocalStorage)`; no header was needed): first argument NSURL or NSString (origin taken from the URL; opaque origins fail); key/value NSString (NSNumber stringified). Binds `blink::mojom::StorageArea` through `StoragePartition::GetLocalStorageControl()->BindStorageArea(StorageKey::CreateFirstParty(origin))`, `GetAll` to read (no single-key Get in the mojom), `Put` / `Delete` with a null source (browser-initiated, so open pages get `KeyChanged`). Keys and values use Blink's localStorage byte format (format byte 1 + Latin-1, or 0 + UTF-16). Completions on the main thread: get -> value or nil (missing key, bad arguments, pipe error); set -> YES/NO; a nil value deletes the key. A self-deleting request object owns the remote and answers with the fallback if the storage service drops the pipe.
7. Other stubs in my classes: none left that the spec marks used, except `getAdBlockDebugInfo:` (ad blocking, skipped), `getImportedBookmarksTree:`, `import:...`, `importPasswords:`, `loadUrl:` / `cancelUrlLoad:` (startup's area). Unused (`[-]`) preference stubs (`setIsActiveSearchEngine:...`, auto-open files, `classifyPasteAndGoInput:`) left as stubs.

`tools/gen_api.py` was run; I committed only my parts of the generated output (`gen/stubs/ArcBrowserContext.inc`, new `gen/stubs/ArcBookmarkTreeNode.inc`, `gen/stubs/ArcBookmarkImportTargets.inc`, and the two hunks of `gen/arc_stub_classes.mm` removing those classes). The working tree also had another agent's uncommitted media-session changes to the generated files; I left those alone, so the integrator should rerun `python3 tools/gen_api.py` after merging.

`arc_browser_context.mm` wraps its `@implementation` in `#pragma clang diagnostic ignored "-Wincomplete-implementation"`, because selectors that categories implement are declared on the class in the generated header. The category files (`arc_bookmarks.mm`, `arc_local_storage.mm`) ignore `-Wobjc-protocol-method-implementation` for the same reason. Startup's ArcBrowserContext category needs the same category-side pragma; the class-side one is already in place.

## Spec-question resolutions (lines for spec-questions.md)

- Q22: **Answered (v3, 10.11):** `sameSite` is `net::CookieSameSite` + 1 (0 unspecified, 1 none, 2 lax, 3 strict) both ways, out-of-range input from the app is unspecified; `expirationDate` is seconds since 1970, 0 for session cookies.
- Q24: **Answered (v3, 10.13):** `ArcContentSettingsType` is Arc's own 0-36 table, mapped explicitly to Chromium 156 types in both directions (unmapped Chromium types are never exposed, 37+ gives nil); `ArcSiteSetting` 0 = no rule, otherwise Chromium `ContentSetting` 1 allow, 2 block, 3 ask; `permissionType` carries the Arc type. `setPermissionsForOrigin:` reads `ArcPermissionRequestType` values (new Q76).
- Q25: **Unsettled (v3, 10.14):** behavior kept (bit mask over IconType order, 0 = all); refined as Q77.
- Q26: **Answered (v3, 10.15):** `%s` stored as `{searchTerms}`; returned URLs are expanded through `ReplaceSearchTerms` with the literal `{searchTerms}`, giving `%7BsearchTerms%7D`; `status` is `TemplateURLData::ActiveStatus`, app-added engines are stored active (1), prepopulated report their real status.
- Q30: **Answered (v3, 10.17):** `currentState` is Chromium `DownloadState` + 1; implemented as before.
- Q31: **Answered (v3, 10.17):** `deleteUrlsFromHistory:` status is ignored by the app; `expireHistory:` 0 success, 1 when there is no history service.
- Q32: **Answered (v3, 10.17):** `NSSet<NSURL *>`; empty set or nil expires all history, a non-empty set expires all visits to those URLs (a set with no valid URL expires nothing).
- Q33: **Answered (v3, 10.17):** `startDownload:error:` takes an `NSURL` (URL strings still accepted).
- Q34: **Answered (v3, 10.17):** the app sends 0/0, Chromium's default policy and algorithm; implemented as before.

## New questions

- **Q76. Element type of `setPermissionsForOrigin:withPermissionTypes:withSiteSetting:`.** The collection's class and the numbering of its elements were never observed (open-questions.md 2 lists `withPermissionTypes:` as open). Are they `ArcPermissionRequestType` (0-27, 10.6) or `ArcContentSettingsType` (0-36) values, in an NSArray or NSSet, and is `siteSetting` the same `ArcSiteSetting` as for content settings? Current behavior: NSArray/NSSet/NSIndexSet/NSNumber of `ArcPermissionRequestType`, mapped as Chromium's `RequestTypeToContentSettingsType` (plus multiple downloads -> automatic downloads, file system access -> file system write guard); 0 resets, 1-3 allow/block/ask.
- **Q77. Favicon `iconTypes` / `iconType` values (refines Q25).** Chromium 156's `favicon_base::IconType` is a plain enum (0 invalid, 1 favicon, 2 touch icon, 3 touch precomposed, 4 web manifest), not a mask. Which integers does the app pass to `favicon:iconTypes:sizeInPixels:fallbackToHost:completion:`, `faviconTempFileForPage:...` and `setFaviconData:...:iconType:` (log the integer at a call site or read the constant loaded before the call), and is it a single type, a mask of `1 << type`, or Arc's own numbering? Current behavior: a mask over IconType order (1 favicon, 2 touch, 4 precomposed, 8 manifest), 0 = all, so single values 1 and 2 coincide with the plain enum but 3 and 4 are misread.
- **Q78. Bookmark model observer methods.** `addBookmarkModelObserver:`'s object has no protocol metadata (arccore-interface.md, open-questions.md 10). Which selectors does ArcCore send to it (names and argument classes: the context, `ArcBookmarkTreeNode`, ids?), and does the app rely on per-node callbacks or a single "changed" notification, and on a "loaded" one? Current behavior: `bookmarkModelLoaded` and `bookmarkModelChanged` with no arguments, sent only if the observer responds, changes coalesced per main-loop turn and held back during extensive changes (import).
- **Q79. Argument classes of the bookmark methods.** All are `id`. For `addBookmark:withUrl:withParent:withIndexInParent:withUuid:` and the other bookmark methods: is the first argument a title `NSString`, is `withParent:` / the node argument an `ArcBookmarkTreeNode`, a UUID string, an `NSUUID` or a `nodeID`; is the URL an `NSURL`; what does a nil parent mean; what index means "append"; and what does `withParent:` of `removeBookmark:withParent:` add? Current behavior: title NSString; URL NSURL or NSString; nodes as `ArcBookmarkTreeNode`, UUID (NSUUID/string) or node id (NSNumber/decimal string); nil parent = bookmarks bar; negative or too large index appends; `removeBookmark:` fails if `parent` names another node than the bookmark's parent.
- **Q80. `ArcContentSettingsType` 1 (second geolocation entry).** Chromium 156 keeps `GEOLOCATION_WITH_OPTIONS` in the permission settings registry, not as a content setting, so `HostContentSettingsMap::GetContentSetting` cannot read it. Does the app read or write type 1 (and expect a value), or should 1 alias plain geolocation? Current behavior: type 1 maps to `GEOLOCATION_WITH_OPTIONS`, reports siteSetting 0, writes are ignored.

## BUILD.gn changes (engine/BUILD.gn, target arc_core)

sources, add:
```
    "core/arc_bookmarks.h",
    "core/arc_bookmarks.mm",
    "core/arc_local_storage.mm",
```
inputs, add:
```
    "gen/stubs/ArcBookmarkImportTargets.inc",
    "gen/stubs/ArcBookmarkTreeNode.inc",
```
deps, add:
```
    "//chrome/browser/bookmarks",
    "//components/bookmarks/browser",
    "//components/bookmarks/common",
    "//components/services/storage/public/mojom",
    "//mojo/public/cpp/bindings",
    "//third_party/blink/public/mojom:mojom_platform",
```
(`BookmarkModelFactory` lives in `//chrome/browser/bookmarks` (header) / `:impl`; `//chrome/browser` already pulls in the impl. `storage_area.mojom.h` is in `mojom_platform`; both mojom headers already exist in out/Release/gen.)

## run.sh / main.m / hooks

- No main.m or run.sh changes needed. New scenarios: `profile_data`, `bookmarks` (`tests/host/build.sh` globs `*.m`). Suggested run: `tests/host/run.sh https://example.com history,downloads,profile_data,bookmarks` (localStorage needs a real, non-opaque page origin, so not `about:blank`).
- No cross-file hook lines: `setPermissionsForOrigin:` is in my `arc_browser_context.mm`; bookmarks and localStorage are categories.

## Chromium patches

None.

## Scenarios

- `scenario_profile_data.m` (`profile_data`):
  - content settings: types 0-36 each report their own type and siteSetting 0 on a fresh origin, 37 gives nil; setting 6, 9, 29 to block gives 2 for each, 7 and 8 untouched; `getChangedContentSettingsForOrigin:` lists exactly {6, 9, 29}, all within 0-36 and 1-3; popups allow gives 1; 0 removes all rules; siteSetting 7 is ignored; `setPermissionsForOrigin:` with request type 16 sets content type 6, then 0 resets it.
  - cookies via `-[ArcBrowser setCookie:withCookie:]` and `getAllCookies:completion:`: sameSite 0/1/2/3 round trip, 9 comes back 0; `expirationDate` within 1 s of the seconds-since-1970 value set; a cookie with expiry 0 is a session cookie with 0.
  - search engines: add `https://search.arc-alive.test/find?q=%s&src=arc`, read back status 1, not prepopulated, url exactly `...?q=%7BsearchTerms%7D&src=arc`; prepopulated statuses within 0-2; default engine url contains `%7BsearchTerms%7D` and no `{`; remove.
  - localStorage on the loaded page's origin: API set (Latin-1 plus euro sign, so the UTF-16 path) seen by `localStorage.getItem` in the page; a page `setItem` read back through `getLocalStorage:` (string origin form); missing key gives nil; nil value removes the key.
- `scenario_bookmarks.m` (`bookmarks`): tree root with permanent folders and the bookmark bar (nodeType 2); add a folder under the bar by node, a duplicate UUID is rejected, add two bookmarks into it by folder UUID (append and index 0, NSURL and string URL), check order and properties; `isBookmarked:`; rename (live wrapper follows), edit URL by UUID, renaming a permanent folder fails; move to the bar at 0, moving a folder into itself fails; remove invalidates the wrapper and a second remove fails; observer got `bookmarkModelChanged`; `clearBookmarks` empties the bar and invalidates the folder wrapper.
- `scenario_history.m`: the tail now adds two URLs, `expireHistory:` with a one-URL NSSet (status 0, only the other URL remains), then an empty NSSet (status 0, nothing left).

## Not finished / caveats

- None of this has been built or run. Most likely to need work in the host run: the localStorage round trip timing (0.5 s wait after the page's `setItem`), and whether `TemplateURLRef::ReplaceSearchTerms` for the prepopulated Google entry yields exactly the stock `https://www.google.com/search?q=%7BsearchTerms%7D&sourceid=chrome&ie=UTF-8` (the scenario only checks for `%7BsearchTerms%7D` and no `{`, and logs the URL).
- `ArcSearchEngine isEqual:` still compares keyword and url, so an app-built engine (`%s`) is not equal to the engine read back (`%7BsearchTerms%7D`). Lookups go by keyword, so the engine itself is unaffected.
- `getImportedBookmarksTree:` stays a stub for the import owner.

## Round 3 (integration report 002, finding 2 and profile C)

Commit `2a8f280`. Built and run through `scripts/locked_cycle.sh downloads,history,profile_data,bookmarks`: PASS, 82 host checks, 0 failed. `tests/large_profile/run.sh` (takes the build lock itself): all checks ok.

### Large-profile timing test (new, `tests/large_profile/`)

- `host.m` is a small standalone host (its own app bundle, `out/large_profile/LargeProfileHost.app`, built by `build.sh` against `out/dist`). It boots like Arc with `shouldLoadAllProfilesAtStartup` YES. In `-run` it looks up every profile and sets the downloads, history and preferences delegates. It reads every `ArcDownloadItem` property the app reads at init, and once all profiles are initialized it reads site engagement, search engines, the default engine and the bookmark tree. It logs `LP <event> <seconds since process start>` and measures main-thread stalls with a 20 ms timer.
- `run.sh` creates the fixture once with the engine (`--lp-create=3`: Default plus two profiles, with History DBs in Chromium 156's schema, version 70) and fills it with `populate.py` (sqlite3 bulk insert). Each run copies the fixture fresh, runs for 75 s (Chromium's first history expiry starts at 30 s) and checks:
  - three profiles loaded
  - `downloadManagerInitializedWithItems:` for each profile with at least 90% of the inserted downloads, all by `LP_MAX_INIT` (10 s)
  - `getSearchEngines` non-empty at the lookup and after the load
  - longest stall after startup at most `LP_MAX_STALL` (1 s)

  Sizes come from `LP_DOWNLOADS`, `LP_URLS` and `LP_VISITS` (default 3000 / 20000 / 50000 per profile; use `--rebuild-fixture` after changing them). `populate.py` puts a tenth of the visits past the 90-day threshold, adds 270 site-engagement entries per profile, and gives 5% of the downloads cancelled or interrupted states.
- Result with 20000 downloads, 60000 URLs and 300000 visits per profile, three profiles: lookups at 0.29 s, `downloadManagerInitializedWithItems:` at 0.52 / 0.72 / 0.92 s (about 19 100 items each; reading every item's properties took 35 ms per profile), site engagement 270 per profile in about 1 ms. `didDeleteHistory:` with `isFromExpiration` arrived for all three profiles at 30.3 s. The longest main-thread stall after startup was 0.04 s. With 3000 downloads all callbacks arrived by 0.4 s.
- Conclusion: download item wrapping, history delegate setup and expiry, site engagement, search engines and bookmarks scale linearly, and none of them comes close to the 100 s stall at these sizes. The per-profile cost is Chromium's own item creation, about 10 µs per download. Things in profile C this fixture lacks: 11 extensions that the VM's key mismatch uninstalls at startup, preference resets in every profile, and Favicons, Cookies and Login Data contents. The extension uninstalls and the toolbar-callback loop before any window exists are the likely causes. They are outside my files.

### Search engines

- `getSearchEngines` returns an immutable `NSArray` (stock).
- Contexts start `TemplateURLService::Load()` when they are created (`arc_browser_context.mm`), so a profile looked up through `getBrowserContext:type:` begins reading its keyword data right away.
- `getSearchEngines` on a service that is not loaded yet installs the preferences bridge, so observers receive `browserContextPreferencesDidUpdateSearchEngines:` when the load ends (before that only the prefs-backed default is listed). It does not block: Chromium's keyword load is asynchronous on the web-data sequence. A call made right after the first lookup of a cold profile can still miss engines; the app then re-reads them on the notification, which report 002 shows it does. Making that first call complete would need a nested run loop on the UI thread, which I did not add.
