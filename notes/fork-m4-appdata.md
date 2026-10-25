# fork-m4-appdata: translate, URL load, utilities, site settings, bookmarks, notifications, extension menu (milestone 4)

Materials: `spec/` (handoff v4, runtime-observations.md 11.4 to 11.6), upstream Chromium 156.0.8078.48 at /Volumes/T9/chromium/src, Apple documentation. Nothing from Arc, Dia, the VM or the spec team's repository. Not committed.

## Changed paths

Owned:
- `engine/core/arc_wc_translate.h`, `engine/core/arc_wc_translate.mm`
- `engine/core/arc_app_misc.mm`
- `engine/core/arc_br_site_settings.mm`
- `engine/core/arc_bookmarks.mm`
- `engine/core/arc_notifications.mm`
- `engine/core/arc_extensions.mm`
- `engine/core/arc_autofill.mm` (comment only)
- `tests/host/scenario_translate.m`, `scenario_notifications.m`, `scenario_bookmarks.m`, `scenario_profile_data.m`, `scenario_lifecycle.m`

Minimal edits in files I do not own:
- `engine/core/arc_web_contents.mm`: imports `arc_wc_translate.h`; `isTranslateEnabled` in `arc_languageDetermined:` is `translate_enabled() && arc::TranslateKeyConfigured()` (2 lines).
- `engine/core/arc_engine.mm` (`ApplyFeatureState`): copies the defaults key `arcAliveGoogleAPIKey` into `GOOGLE_API_KEY` (setenv, only when the env var is unset) before Chromium starts (4 lines).
- `engine/core/arc_devtools.mm`: `kDisplayUndocked` 0 -> 1, comment for Q86 (owned by fork "stubs").
- `engine/BUILD.gn`: `UserNotifications.framework` added to `frameworks`.
- `README.md`: new "Translation" section documenting the key setting.
- `engine/gen/` regenerated with `tools/gen_api.py` (new `stubs/ArcLocalState.inc`, `ArcLocalState` leaves `arc_stub_classes.mm`, `getBase64EncodedEncryptionKey` leaves `ArcBrowserApplication.inc`).

Possible overlap: `-[ArcBrowserApplication getBase64EncodedEncryptionKey]` and `-[ArcLocalState getBrowserPolicy:error:]` live in `arc_app_misc.mm`; fork "stubs" must not add them in `arc_browser_application.mm` too.

## Behavior and resolution text per question

- **Q56 (translate callbacks).** Answered (v4, 11.4): both of each pair, `show...` first, raw `TranslateErrors`, bubble's first argument is the source display string, in-progress ignored by the app, nothing after revert. Implemented: order was already show-then-on within one main-thread block; the scenario now asserts the order. In-progress is still sent (harmless). TODO removed.
- **Q65 (translate key).** Answered (v4, 11.4): no shipped key. Implemented: `arc::TranslateKeyConfigured()` = `google_apis::HasAPIKeyConfigured()`. Without a key `didDetermineSourceLanguage:` sends `isTranslateEnabled:NO targetLanguage:@""`, the bubble is never sent (BEFORE_TRANSLATE step dropped), and `translateToTargetLanguage:` sends `showTranslateError:2` then `onTranslateError:2` (error 1 only when a key exists and the network is offline). Key: `GOOGLE_API_KEY` env, or `defaults write company.thebrowser.Browser arcAliveGoogleAPIKey <key>` (read from the configured defaults suite), documented in README.
- **Q67.** Matches (empty array, as stock in 7.3); TODO removed.
- **Q68 (URL load enums).** Answered: method 0 GET, 1 HEAD, 2 POST, 3 PUT (others GET); cache 0 normal, 1 `LOAD_BYPASS_CACHE` (others normal). `didProgress:withProgress:` is no longer sent (stock never sent it, app ignores it). `cancelUrlLoad:` for an ended or unknown load was already a silent no-op. Lifecycle checks a HEAD load (headers, no body) and cancelling it after it ended.
- **Q69.** Purpose recorded (native ad-blocker host exclusions, stored only); TODO narrowed to the match rule (still open, the blocker does not exist in arc-alive).
- **Q70 (public suffix).** Answered: returns the public suffix itself in the host's case (`PermissiveGetHostRegistry`, unknown registries excluded), `@""` for IP addresses, single labels and registries. Checked: `a.b.example.co.uk` -> `co.uk`, `www.Example.COM` -> `COM`, `192.168.1.1`/`localhost`/`co.uk` -> `@""`, `user.github.io` -> `github.io` with private registries, `io` without.
- **Q71.** `getBase64EncodedEncryptionKey` returns nil explicitly.
- **Q72.** `ArcLocalState` is now hand-written (other methods stay generated stubs). `getBrowserPolicy:error:` maps 0 to 8 to the nine Dia policy names of 11.4 and returns the app's managed (forced) CFPreferences value when present and of the table's class (arrays must hold strings), else nil; the error is always nil. On an unmanaged Mac every value is nil (checked for 0 to 9).
- **Q76.** Matches; comment updated (NSIndexSet of ArcPermissionRequestType, never called), TODO removed.
- **Q77, Q49, Q89.** Match; Q89 TODO removed (blocklisted sites already get no prompt).
- **Q78/Q79 (bookmarks).** Answered: informal `bookmarkModelChanged` removed; the observer gets Chromium-named callbacks (`bookmarkModelLoaded`, `bookmarkNodeAddedToParent:atIndex:addedByUser:`, `bookmarkNodeMovedFromParent:oldIndex:toParent:newIndex:`, `bookmarkNodeRemovedFromParent:oldIndex:node:noLongerBookmarkedURLs:`, `bookmarkNodeChanged:`, `bookmarkMetaInfoChanged:`, `bookmarkNodeFaviconChanged:`, `bookmarkNodeChildrenReordered:`, `bookmarkAllUserNodesRemoved:`), each only when some observer `respondsToSelector:`; nothing is built when none does. Nodes are `ArcBookmarkTreeNode` (live wrappers; the removed node is a snapshot), indexes `NSInteger`, URL sets `NSArray<NSURL*>`. Delivered asynchronously on the main thread, not after shutdown starts. Both TODOs removed.
- **Q80.** Answered: Arc type 1 maps to `GEOLOCATION` (reads of 1 return the geolocation value, writes alias it) and is never listed by `getChangedContentSettingsForOrigin:` (geolocation is listed once as 0). Checked in profile_data.
- **Q86.** Undocked now reported as 1 (was 0); docked right stays 3. TODO kept (numbering unconfirmed).
- **Q87 (notification fields).** Answered: `type` = `message_center::NotificationType` (a page notification is 0), `priority` = message_center priority + 2 clamped to 0..5, `title` raw, `contextMessage` the page's raw value (the origin fallback is gone). `category`: for notifications with buttons and/or the settings button, the engine registers a `UNNotificationCategory` (identifier `net.arc-alive.notification.category.<SHA-1 of the button set>`, actions `net.arc-alive.notification.button.<i>` with `UNTextInputNotificationAction` for reply buttons, `net.arc-alive.notification.settings` titled with Chromium's `IDS_NOTIFICATION_BUTTON_SETTINGS`, option `CustomDismissAction`), keeps the 64 most recent and sets them on `UNUserNotificationCenter`; `@""` when there is no action. `iconURL`: the page icon is PNG-encoded and written on the thread pool to `$TMPDIR/net.arc-alive.notification-icons/<uuid>.png` before `display:` (no icon: nil, display at once); the file is deleted when the notification closes or is replaced. Chromium's web notifications always carry the settings button, so they always get a category.
- **Q88.** `didReceiveResponse:` takes only `UNNotificationResponse`: dismiss -> `didClose:YES`, settings action -> `didClickSettings`, default action -> body click (index -1), `...button.<i>` -> button i with `UNTextInputNotificationResponse.userText` as the reply; unknown identifiers are ignored. The dictionary form is gone. TODO kept for the body-click index stock uses.
- **Q90.** The menu now also has the extension's `chrome.contextMenus` items for its action (Chrome's `ContextMenuMatcher` with the `MenuItemMatchesAction` filter, separators, submenus, checked state; executed against the active tab) after the name, and "View web permissions" (`chrome://settings/content/siteDetails?site=chrome-extension://<id>/`) after Manage extension. Side panel toggle and Inspect popup are not offered (TODO Q90 kept for them). Not covered by a host check (the menu runs a modal tracking loop).

## New questions

- **Q9x-appdata-1. Notification context id formats.** `browserContextLocalID` is the profile directory basename and `browserContextQualifiedID` that plus `|incognito` off the record; 11.6 says the app keeps but does not parse them and the stock format is unverified. Is there a stock format the app compares against (for example when matching a system notification response back to a profile after relaunch)? Current behavior: as described.
- **Q9x-appdata-2. Notification icon versus favicon.** 11.6 says nil `iconURL` means "no favicon attachment". The engine writes the page-provided `icon` (Chromium's notification icon) there and leaves it nil when the page gave none. Does stock put the site's favicon there instead, or as a fallback? Current behavior: page icon only.

## Test results

One full cycle before the process change (`scripts/locked_cycle.sh`, build of the shared tree at about 05:47 including other forks' work in progress):
- translate: 10/10 (no key: enabled NO, target empty, no bubble, error 2, show before on)
- notifications: 16/17; the failure was my own check expecting an empty category, wrong because web notifications carry the settings button; the check is fixed (not re-run)
- downloads,history,profile_data,bookmarks: 85/85 (new Q80 and bookmark observer checks pass)
- passwords: 6/6
- extensions,toolbar_idle: 39/39
- lifecycle,import: 51/53; both failures are Chrome import checks ("The source browser's Safe Storage key is not available"), fork "import"'s area; my lifecycle checks (public suffix, HEAD load, policy, key) pass

Compile-checked with `scripts/compile_one.sh`: arc_wc_translate, arc_engine, arc_app_misc, arc_br_site_settings, arc_bookmarks, arc_notifications, arc_extensions, arc_devtools, arc_autofill (arc_web_contents.mm failed at the time on a generated-header property owned by fork "wc"; my 3-line edit there compiled in the full build).

READY 05:58: groups to run: notifications (check fixed since the last run), translate, downloads,history,profile_data,bookmarks, passwords, extensions,toolbar_idle, lifecycle,import.

## Round 2: integration report 003 items (not committed)

Changed paths:
- `chromium-patches/0077-extensions-tabs-create-hook-for-embedder-browsers.patch` (new; `chrome/browser/extensions/api/tabs/tabs_api.cc`, applied in the Chromium tree; compiled to /tmp with the target's own command)
- `engine/core/arc_extensions.mm` (tabs.create hook), `engine/core/arc_app_misc.h`, `engine/core/arc_app_misc.mm` (CPU samples, crash keys), `engine/core/arc_browser.mm` (isCastEnabled, 1 line), `engine/core/arc_web_contents.mm` (minimal: import `arc_app_misc.h`, 3 lines in `DidFinishNavigation` calling `arc::EmitChangedCrashKeys()` after a committed primary main-frame navigation), `engine/BUILD.gn` (dep `//third_party/crashpad/crashpad/client:common`, input `gen/stubs/ArcLocalState.inc`)
- `tests/host/scenario_extensions.m`, `scenario_lifecycle.m`, `scenario_browser.m`

Behavior:
- **3b `chrome.tabs.create`.** Patch 0077 adds `arc::SetTabsCreateHook`; `TabsCreateFunction::Run` calls the hook after the opener lookup and before Chrome's browser lookup (the target profile is the original one for extension URLs of non-split extensions, as Chrome does). The engine hook picks the opener's browser, else the profile's normal (type 0) browser whose window is key, then main, then visible; creates a tab with `createWebContents:`, loads the URL, sends `browser:didCreateNewWebContents:isActive:` (`active` defaults to YES) and returns the contents, so the extension gets Chrome's tab object (`CreateTabObject`) when it passed a callback. No browser: error "No current window". `index`, `pinned` and an explicit `windowId` are ignored (TODO Q9x-appdata-4). Host check (extensions): the installed test extension's service worker calls `chrome.tabs.create({url: 'https://example.com/?tabs-create'})` in `runtime.onInstalled`; the scenario points the host browser's delegate at its recorder during install and expects `browser:didCreateNewWebContents:isActive:` YES with that URL loaded.
- **`isCastEnabled`** returns NO (browser check updated).
- **Crash keys.** `onCrashKeyEmitted:value:` is sent for every set string annotation in Crashpad's in-process `AnnotationList` (where Chromium's crash keys live) whose value changed since the last send: when the observer is registered (posted), at browser-process start, and after each committed primary main-frame navigation. Lifecycle checks at least one key arrives. Which keys stock sends is unknown (TODO Q9x-appdata-3).
- **Periodic histogram samples.** Memory footprints are no longer collected (all nil). Every 60 s (first 10 s after registration) the engine reads per-process CPU and idle wakeups with `base::ProcessMetrics` on a background sequence (baseline taken at registration; a process counts from its second reading): `averageTotalCpuPercent` (all processes), `averageBrowserCpuPercent`, `averageGpuProcessCpuPercent`, `averageNetworkProcessCpuPercent`, `averageRendererProcessCpuPercent` (non-extension renderers), `averageExtensionEventProcessCpuPercent` (extension renderers), `idleWakeupsTotal` (per second, all processes), and the `...WhileInBackground` total and wakeups only when no browser window is visible. Values are percent of one core averaged since the previous sample. AI service, persistent extension, fullscreen video, interaction, navigation, idle foreground and battery samples stay nil (TODO Q9x-appdata-6). Lifecycle check updated.
- **Typed URL load values (autocomplete).** Not changed. Our default match for a typed URL already has `matchType` url-what-you-typed and `transition` "typed" (checked in the autocomplete scenario), and the spec marks `transition` as not read by the app. Stock's match differed in `relevance` 1413, `deletable` YES and 4 history `additionalData` entries (report 001 finding 4), which is Chromium's HistoryURLProvider result for a URL already in history; arc-alive's synchronous match for an unvisited URL is 1203 with no history data. Which field makes the app pass (1, YES) cannot be determined from the spec, so I added question Q9x-appdata-5 instead of guessing.

New questions:
- **Q9x-appdata-3. Crash keys stock sends.** Report 003 says stock sends `onCrashKeyEmitted:value:` at startup and on navigations. Which key names (and value formats), and is a key re-sent when its value is unchanged? Current behavior: every set Crashpad string annotation, sent once per change, at startup and after committed main-frame navigations.
- **Q9x-appdata-4. `windowId` for engine browsers.** Which window ids do the `chrome.windows` / `chrome.tabs` APIs report for engine browsers in stock (`ArcBrowser.sessionId`?), and does stock honor an explicit `windowId`, `index` or `pinned` in `chrome.tabs.create`? Current behavior: ignored; the tab goes to the opener's or the key/main/visible normal browser.
- **Q9x-appdata-5. Which match or result fields decide the typed-load arguments.** For a typed URL the app calls `load:initiatorOrigin:transition:fromAddressBar:typedWithHttpScheme:` with (URL, nil, 1, YES, NO) on stock and (URL, nil, 0, NO, NO) on arc-alive, although arc-alive's default match has `matchType` url-what-you-typed, the same `destinationUrlSpec` and `transition` "typed". Which `ArcAutocompleteMatch` / `ArcAutocompleteResult` fields (or app state, for example whether the Return arrived before the first completion) does the app read to choose 1/YES? Current behavior: unchanged.
- **Q9x-appdata-6. CPU sample semantics.** Units and interval of the `average...CpuPercent` samples (percent of one core or of all cores, averaged over what window), how stock splits extension processes into "event" and "persistent", what "idle wakeups" counts, and when the AI service, fullscreen video, interaction, navigation, idle foreground and battery samples are filled. Current behavior: as described above.

Compile checks: `compile_one.sh` for arc_extensions, arc_app_misc, arc_web_contents, arc_browser; patched `tabs_api.cc` compiled to /tmp; host scenarios syntax-checked with the host build flags (`-fsyntax-only`).

READY 07:35: groups to run: extensions,toolbar_idle, lifecycle,import, browser, autocomplete, notifications, translate, downloads,history,profile_data,bookmarks, passwords. Needs a full build first (new Chromium patch 0077 and a BUILD.gn dep).

## Round 3: CPU samples fix

- Cause: no `periodicHistogramSamplesAvailable:` at all in lifecycle (25 s wait). The sampling sequence was `BEST_EFFORT`; Chromium holds every BEST_EFFORT ThreadPool task behind `BrowserMainLoop`'s best-effort fence until `AfterStartupTaskUtils` marks startup complete (`chrome/browser/after_startup_task_utils.cc`: first web contents paint, else a failsafe of 3 minutes), so neither the baseline nor the sample ran. Now `USER_VISIBLE` (`engine/core/arc_app_misc.mm`, `CpuSamplingRunner`). compile_one OK.
- Note for the stability area: if the engine's tabs never satisfy Chrome's startup observer, all BEST_EFFORT work (history expiry, cleanup tasks, my notification icon deletes) waits for the 3-minute failsafe after every launch. Worth checking whether `SetBrowserStartupIsComplete` happens early in engine runs.

READY 07:50: groups to run: lifecycle,import.
