# arc-alive engine release notes

## 159.0.8154.59 r19, 2026-12-05

Built from Chromium `feb46ee808abee961e9321277b70b55697d3f8ad` (tag `159.0.8154.59`) plus the arc-alive engine patchset.

### Fixed

- The PDF viewer zooms again (integration report 041). Chrome sends `chrome.tabs.onZoomChange` only for tabs in its own tab strip, so Arc's tabs never announced zoom changes and the viewer, which keeps its tab in manual zoom, never followed them. The engine's per-tab observer now sends `tabs.onZoomChange` with the tab id, the old and new factors and the tab's mode and scope, built as Chrome builds it, for `setZoomFactor:`, `resetZoomAndScaleFactors`, an extension's `tabs.setZoom` and per-origin host zoom changes. Manual-mode tabs are still not scaled.
- `isScaleFactorOne` now reflects the pinch scale, as stock does, instead of the zoom factor, and `resetZoomAndScaleFactors` also resets the pinch scale, as Chrome's Cmd+0 does (report 041, optional item).
- A sized `window.open` popup opens in its own popup window instead of a sidebar tab (integration report 042). When the app answers 6, the engine creates a type 1 `ArcBrowser` for the opener's profile with `initialBounds` from the page's window features (as Chromium adjusted them to the screen) and `initialOriginSpecified` YES only when the page gave `left` or `top`, announces it with `didCreateNewBrowser:` on the main thread right after the policy answer, then hands it the contents with `browser:didCreateNewWebContents:isActive:YES`. Disposition 6 is no longer sent to the opener, also for link clicks and redirected navigations. Closing sends `didCloseBrowser:` with the app's identifier and type 1.

### Test infrastructure

- New group `zoom_change` (17 checks): `onZoomChange` for an HTML tab zoomed and reset, for another tab on the same host, PDF and HTML tabs keeping separate zoom, a full-tab PDF zoomed through `setZoomFactor:`, `resetZoomAndScaleFactors` and `tabs.setZoom`, the outer PDF page not scaled, and `zoomLevel` reported. On r18, 8 checks fail.
- New group `sized_popups` (27 checks): the popup browser's type, bounds, origin flag, thread and call order, no opener announcement, `window.opener`, name and hidden toolbar, and `didCloseBrowser:` on close, for three feature strings; answer 2 still gives a tab. On r18, 18 checks fail. The test host gained `newBrowserHandler` and `closeBrowserHandler` hooks.
- `web_contents` now expects `isScaleFactorOne` to stay YES at zoom 1.1, as on stock.

### Validation

- Official PGO build succeeded, no compile fixes needed.
- `tests/check_framework.py`: 0 failures, compatibility version 8154.0.59.
- Full official host run: all 43 groups, 1704 checks, 0 failures, no reruns. `zoom_change`: 17 checks, 0 failures. `sized_popups`: 27 checks, 0 failures.

### Package

- Framework binary SHA-256: `84b5cd6b82db0747164eb6271f80e393f9bc256c5eb087e55c42ac539f5faf5b`

## 159.0.8154.59 r18, 2026-12-04

Built from Chromium `feb46ee808abee961e9321277b70b55697d3f8ad` (tag `159.0.8154.59`) plus the arc-alive engine patchset.

### Fixed

- A reopened tab no longer stays white when the account's `use-session-restoration` and `use-session-restoration-writer` flags are on (integration report 039, cause of reports 029, 031 and 035). With ArcFeature 7 on, the engine now sends `didSkipRestoringSession:` for each browser created on a regular context, on the main thread after the create call returns, as stock does, so the app leaves its session-restoration state and attaches restored contents, new tabs and popups normally. Nothing is sent for off-the-record contexts or with feature 7 off.

### Test infrastructure

- New group `session_restore` (48 checks): the skip's count, argument, thread and timing per browser, popup and second profile; none for off-the-record, with both features off or with 6 alone; a restored tab announced after the skip loads. On r16, 21 checks fail.

### Validation

- Official PGO build succeeded, no compile fixes needed.
- `tests/check_framework.py`: 0 failures, compatibility version 8154.0.59.
- Full official host run: all 41 groups, 1654 checks, 0 failures, no reruns. `session_restore`: 48 checks, 0 failures.

### Package

- Framework binary SHA-256: `9a3e8f82a40fd8f21dd0444b6af62fbf544c6435d68ce74ad352779ff94ea74d`

## 159.0.8154.59 r17, 2026-12-04

Built from Chromium `feb46ee808abee961e9321277b70b55697d3f8ad` (tag `159.0.8154.59`) plus the arc-alive engine patchset.

### Fixed

- Pointer lock works (integration report 038). `element.requestPointerLock()` from a user gesture in the focused tab locks the pointer as in Chrome: the cursor is hidden and relative motion arrives as `movementX`/`movementY`. Requests without a gesture, from a hidden or unfocused tab, or within 1.25 s of the user pressing Esc are refused with `pointerlockerror`, as in Chrome; a page that released its own lock may lock again without a new gesture. Esc releases the lock and is not passed to the page; window blur, tab switch, navigation, `exitPointerLock()` and close release it too. The app now hears `webContents:didChangePointerLock:requestingOrigin:` on lock and release for its exit notice. Previously every request failed with `UnknownError`.

### Test infrastructure

- New group `pointer_lock` (31 checks): lock from a synthesized click, locked motion past the window edge, release on Esc, tab switch, window blur, `exitPointerLock()` and navigation, the Esc cooldown, refusals, the page's own relock and `unadjustedMovement`. On r16, 24 checks fail.

### Validation

- Official PGO build succeeded, no compile fixes needed.
- `tests/check_framework.py`: 0 failures, compatibility version 8154.0.59.
- Full official host run: all 40 groups, 1600 checks, 0 failures, no reruns. `pointer_lock`: 31 checks, 0 failures.

### Package

- Framework binary SHA-256: `e42df95b4cc0ceb6e78a9e5c152f05ecb8e31845033723c94448082ab5683f58`

## 159.0.8154.59 r16, 2026-12-04

Built from Chromium `feb46ee808abee961e9321277b70b55697d3f8ad` (tag `159.0.8154.59`) plus the arc-alive engine patchset.

### Fixed

- A tab reopened in a single-pane window takes navigation commands again (integration report 035). A restored contents is announced with `backForwardList` already showing the restored entry, as `url` and `title` already were. A restore that finishes while the browser has no delegate is kept and announced once a delegate is set, instead of being dropped. `isLoading` follows Chromium after a renderer exit and resyncs on the next primary navigation start, so a load in flight keeps its stop state. The freeze guard also keeps a restored tab running before its first commit.

### Test infrastructure

- New group `reopen_single_pane` (127 checks): closes and reopens the selected tab of a multi-tab single-pane window, attaching the restored contents at different moments around the restore callback, after a freezing vote 0, and in a Split View pane as control; checks it loads, draws, runs script and takes reload, a typed load and DevTools, plus `backForwardList` at announcement, a restore announced after a late delegate, and `isLoading` after a renderer exit with a cross-site load in flight. On r14, 11 checks fail.

### Validation

- Official PGO build succeeded, no compile fixes needed.
- `tests/check_framework.py`: 0 failures, compatibility version 8154.0.59.
- Full official host run: all 39 groups, 1563 checks, 0 failures, no reruns. `reopen_single_pane`: 127 checks, 0 failures.

### Package

- Framework binary SHA-256: `a5fe2e1fac46378919564773bf96558157080134875c47c96fca3af6464eb367`

## 159.0.8154.59 r15, 2026-12-04

Built from Chromium `feb46ee808abee961e9321277b70b55697d3f8ad` (tag `159.0.8154.59`) plus the arc-alive engine patchset.

### Changed

- Chromium updated from 159.0.8154.34 to 159.0.8154.59, the current Chrome stable for Mac, for its security fixes. No engine changes; the 38 patches carry over unchanged in substance, and the Manifest V2 support (patch 0096) needed no update.

### Validation

- Official PGO build succeeded, no compile fixes needed.
- `tests/check_framework.py`: 0 failures, compatibility version 8154.0.59.
- VM tests not run for this candidate.

### Package

- Framework binary SHA-256: `d04297853dd6a353ea15713deff06b84dc3b99682b93b67aecf330f07d331a49`

## 159.0.8154.34 r14, 2026-12-01

Built from Chromium `4deb883708d3d25100c5aac2148aafc95dae95ac` (tag `159.0.8154.34`) plus the arc-alive engine patchset.

### Fixed

- Opening a `.crx` file no longer crashes the app (integration report 033). When the download of a CRX the user opened no longer had a live tab (the tab was closed or had moved on to another page, or the download was started without one), Chromium anchored the extension install prompt to the last active Chromium browser and created one when there was none; the engine refuses Chromium browser windows, so the new browser had no tab and reading its active tab crashed the main thread right after `ArcCore: refused a Chromium browser window (type 0)`. New patch 0097: the install prompt now anchors to the active tab of the profile's frontmost app window, and with no app window a CRX without a Web Store approval stays a plain download. Install errors (`Package is invalid: ...`, or `Apps, extensions, and user scripts cannot be added from this website`) are now shown as Chrome's confirm infobar on that tab (`webContents:willShowConfirmInfobar:`) instead of being dropped. No Chromium browser window is created anywhere in this flow, and nothing is installed unless the install is confirmed. Web Store installs and already installed extensions are unchanged.

### Test infrastructure

- New group `crx_open` (37 checks): a self-signed and a malformed CRX opened by a typed `file://` URL from a tab that closes, navigates away or stays, by a typed local `http://` URL, by an ungestured link (a dangerous download that waits and is cancelled) and by `startDownload:`. Each must leave the engine running, ask for no Chromium browser window, install nothing and show the install error as a confirm infobar on the window's active tab. On r13 the host crashes at the first case right after the refusal line, as in the report. The fixture (`tests/host/crx_fixture.py`) is signed with its own key, so, as in Chrome, every install stops at `CRX_REQUIRED_PROOF_MISSING`; the off-store message path needs a Web Store signed CRX and is not exercised.

### Validation

- Official PGO build succeeded.
- `tests/check_framework.py`: 0 failures.
- Full official host run: all 38 groups, 1435 checks, 0 failures after rerunning four groups. First pass: `devtools` (one panel check), `background` (renderer CPU readings 4.6 to 12.9 %), `little_arc_close` (host timeout) and `downloads` (two interrupted CRX downloads persisted in the VM profile by the r13 crash repro runs, removed from its history) failed; all four passed on rerun.

### Package

- Framework binary SHA-256: `9e625648544d96166671a8587c4304cc9453336dcaae62c1234ce3822a39b549`

## 159.0.8154.34 r13, 2026-11-29

Built from Chromium `4deb883708d3d25100c5aac2148aafc95dae95ac` (tag `159.0.8154.34`) plus the arc-alive engine patchset.

### Changed

- **uBlock Origin from the Chrome Web Store is replaced by the bundled copy.** The Web Store copy (`cjpalhdlnbpafiamejdnhcphjbkeiagm`) can no longer update. Once per profile, its `chrome.storage.local` and `chrome.storage.sync` data (filter list selection, My filters, My rules, trusted sites, settings, per-site switches and cached lists) is copied to the bundled id and read back to check it, then the bundled copy is installed and the Web Store copy is uninstalled. The bundled copy is disabled only if the user had turned the old one off; a copy disabled as Manifest V2 counts as on. It takes the old copy's pin position (not pinned if the old one was not). If copying or installing fails, the Web Store copy is left untouched and the bundled copy is not added. This also applies to profiles where r11 or r12 had skipped the bundled copy because of a Web Store copy. A Web Store copy installed by policy is left alone. uBlock Origin Lite is disabled once, as before.

### Fixed

- A disabled sideloaded (unpacked) full uBlock Origin no longer stops the bundled copy from being added (integration report 028); only an enabled sideloaded copy counts as an existing uBlock Origin. Store-id copies (uBO's GitHub CRX, Edge Add-ons) still count whether enabled or disabled. Profiles already skipped by r11 or r12 for this reason stay as they are.

### Test infrastructure

- `bundled_ubo` grew from 77 to 225 checks. The migration cases run real uBlock Origin 1.77.4 under an id named as the Web Store's (`--arc-alive-test-webstore-ublock-ids`), configured through uBO's own dashboard messaging (a My filters rule, a trusted site, an extra filter list, a My rules rule, a per-site switch, a dashboard setting), and check every one of them in the bundled copy afterwards, plus blocking, the trusted site and the pin order. Cases: enabled (after an r12-style skip, then updated by a newer engine with settings and blocking kept), user-disabled, disabled as Manifest V2, a simulated copy failure (old copy untouched with its settings, no retry), a Web Store copy re-added after the migration (left alone), and a Web Store copy next to a sideloaded one (no migration). The disabled-sideload case now expects the bundled install.
- `HostWaitForScript` resends a poll that gets no answer within 2 s and always ends by its deadline.

### Validation

- Official PGO build succeeded.
- `tests/check_framework.py`: 0 failures.
- Full official host run: all 37 groups, 1371 checks, 0 failures. (An earlier full run had one `bundled_ubo` failure: a script poll sent while a navigation replaced the page never answered, so the host timed out in phase 2 and phase 3 then found the copy enabled. The group passed on rerun; `HostWaitForScript` now resends an unanswered poll.)

### Package

- Framework binary SHA-256: `a77687dbeea9b4f2d83201b3944e8bbed87d50d9ff7fc47f6cf512ae207e1869`

## 159.0.8154.34 r12, 2026-11-29

Built from Chromium `4deb883708d3d25100c5aac2148aafc95dae95ac` (tag `159.0.8154.34`) plus the arc-alive engine patchset.

### Fixed

- A tab reopened with Restore Last Closed Tab no longer stays blank and dead (integration report 029). The restored contents already started loading its entry at once (`LoadIfNecessary`, as Chromium's tab restore does), but a freezing vote 0 that reached it before it was shown froze the page its entry was committing into, so nothing committed (no URL, "Insecure", no DevTools target, reload stuck) until the tab was shown somewhere else. The engine no longer freezes a page that is loading, needs a reload or has not committed a document; the vote takes effect once the page has committed and stopped loading, and a load that starts on a frozen hidden page unfreezes it. Votes on loaded hidden pages work as before.

### Test infrastructure

- New group `restore_load` (22 checks): a closed tab restored and then given `visibility` 2 and attached to a visible, non-occluded window; attached with no visibility change; the same two with a freezing vote 0 sent when it is announced; with a vote 0 and never attached; and never attached without a vote. Each must report `isLoading` 1 and then commit its entry (and be ready to display and run script when attached) with no further calls. On r11 the vote 0, never-attached case fails (the contents stays `isLoading` 1 with nothing committed); in the VM the attached cases pass on r11 too, because the window counts as visible there and content unfreezes a page that is shown.

### Validation

- Official PGO build succeeded.
- `tests/check_framework.py`: 0 failures.
- Full official host run: all 37 groups, 1221 checks, 0 failures.

### Package

- Framework binary SHA-256: `7251e40266c1d0a61ab4378816faf673a52233a7000844a34f2249c4b2612258`

## 159.0.8154.34 r11, 2026-11-29

Built from Chromium `4deb883708d3d25100c5aac2148aafc95dae95ac` (tag `159.0.8154.34`) plus the arc-alive engine patchset.

### Fixed

- The bundled uBlock Origin is no longer added to a profile that already has full uBlock Origin (integration report 027, defect 1). Besides the Chrome Web Store and GitHub CRX ids, the Edge Add-ons id `odfafepnkmbhccpbejgmiehpchacaeak` counts, and so does any unpacked, sideloaded or `--load-extension` copy whose manifest is uBlock Origin's (name "uBlock Origin", author Raymond Hill, toolbar title "uBlock Origin"), enabled or disabled. uBlock Origin Lite and unrelated extensions with similar names do not count. The skip and its reason are recorded in `ArcAlive Bundled Extensions.json`, and the bundled copy is not added later even if that copy is removed. Profiles where r10 already added it next to another copy keep both.
- `arc://extensions` Safety Check no longer recommends removing the bundled uBlock Origin as "can't verify where this extension comes from" (defect 2). Upstream flags every non-component extension that does not update from the Chrome Web Store as off-store, so no install location keeps a removable extension out of it; the engine records that off-store warning as reviewed for the bundled id only, as the Keep button does. Malware, policy and unwanted-software findings would still show, and other off-store and unpacked extensions are flagged as before.

### Changed

- When the bundled uBlock Origin is present and on in a profile with uBlock Origin Lite turned on, Lite is disabled once (never removed), so the profile runs one blocker. The outcome is recorded, so a user who turns Lite back on keeps it on through later engines. A profile where the bundled copy was skipped keeps Lite as it is. Profiles that got the bundled copy from r10 next to Lite have Lite turned off once on their first r11 launch.

### Test infrastructure

- `bundled_ubo` (77 checks over 16 launches, was 26) adds one fresh profile per case: an extension under a known store id (named to the engine with the test-only `--arc-alive-test-other-ublock-ids`, as the Web Store no longer serves uBO's CRX and its key), a sideloaded uBlock Origin then removed with a newer engine following, a disabled sideloaded one, uBlock Origin Lite under its real id across an engine update, and two similarly named unrelated extensions with the `developerPrivate` Safety Check data `arc://extensions` renders. On r10 the same run has 11 failures.

### Validation

- Official PGO build succeeded.
- `tests/check_framework.py`: 0 failures.
- Full official host run: all 36 groups, 1198 checks, 0 failures apart from one `idle_ext` reading (browser 6.05 % CPU while idle); `idle_ext` then passed twice (0.32 %).

### Package

- Framework binary SHA-256: `4f2103fbc3d55e6648fc3d7cc031a80aa30fc3d992b423eafa41fda2e6fd7738`

## 159.0.8154.34 r10, 2026-11-29

Built from Chromium `4deb883708d3d25100c5aac2148aafc95dae95ac` (tag `159.0.8154.34`) plus the arc-alive engine patchset.

### Added

- Manifest V2 extensions work again (patch 0096, based on ungoogled-chromium's `extensions-manifestv2.patch`): they install, run and keep their blocking `webRequest`, with no deprecation warning or notice. MV2 extensions an earlier engine disabled for their manifest version are re-enabled at startup.
- Full uBlock Origin 1.77.4 is built in (`Resources/bundled-extensions/`, the unmodified official `uBlock0_1.77.4.chromium.zip`, SHA-256 `fe5c6ed9c6edfaf0dce1cff875b2629f647be40b8ac571c1a5f8fece8d22e5c4`). Each profile gets it on first run as an ordinary, pinned extension (id `lgcmfmbjfpdmlpamhngpdpbdakjgmibd`) with its toolbar button, popup, dashboard and per-site switches. It updates only with the engine, in place and with settings kept. Disabling it sticks across engine updates, and once removed it is never reinstalled. A uBlock Origin the profile already has from the Chrome Web Store or uBO's GitHub releases is left as it is, and the bundled one is not added. uBO updates its filter lists itself from its usual hosts, as by default.
- uBlock Origin's GPLv3 license, its components' license files and its source location ship in `Resources/licenses/uBlock-Origin/`, in `uBlock-Origin/` next to the framework and in `NOTICE`.

### Test infrastructure

- New `mv2` group: an unpacked MV2 extension's persistent background page cancels and redirects requests with blocking `webRequest`. On r9 its install is refused.
- New `bundled_ubo` group (`tests/host/run_bundled.sh`): four launches on one fresh profile with newer bundled versions (`--arc-alive-bundled-extensions-dir`): install, pin, an EasyList ad host blocked on a local page, a site trusted from the popup, the dashboard and trusted-sites pane; an update keeping that site trusted; a disabled copy updated and still disabled; a removed copy not reinstalled.

### Validation

- Official PGO build succeeded.
- `tests/check_framework.py`: 0 failures, including the bundled release's SHA-256, its listing and its license files.
- Full official host run: all 36 groups, 1146 checks, 0 failures (`mv2` 8, `bundled_ubo` 26 over four launches).

### Package

- Framework binary SHA-256: `3a551b23f10e7390522573ad065b65ced0a8abed55c5c8311dfefcc19835ff76`

## 159.0.8154.34 r9, 2026-11-29

Built from Chromium `4deb883708d3d25100c5aac2148aafc95dae95ac` (tag `159.0.8154.34`) plus the arc-alive engine patchset.

### Fixed

- Pages of a site no longer hang white behind other tabs of the same site that stop reading their downloads (integration reports 023 and 025). Chromium counted received HTTP/2 and HTTP/3 data against the connection's 15 MB receive window until the page read it. Paused or deferred videos (for example videos a page pauses while they are out of view, in tabs that are hidden but not frozen) and any download a page stops reading kept their data unread, so two or three such tabs used up the window, the server stopped sending on the shared connection, and new tabs, reopened tabs and reloads of the site waited for response headers until those tabs were closed. Stream data now counts as consumed at the connection level when it reaches its stream (up to 128 MB of unread data per connection), while per-stream flow control still bounds what each stream buffers (patch 0095). Frozen pages also cancel loads that nothing uses (0092), and media still loading when a page freezes drops its request and restarts it from the same position when the page is shown (0090).
- Arc no longer crashes at launch when VoiceOver or another assistive client is already running. Arc turns screen-reader accessibility on from its startup code before `run`, when Chromium's accessibility state does not exist yet; the request is now applied as soon as the browser process creates it.
- A load ended by tearing down its connection (Flush socket pools) retries once on a fresh connection or shows Chromium's error page, instead of leaving a white tab with nothing committed (0091).
- `chrome.tabs.query` finds the app's tabs again, so popups such as uBlock Origin Lite's show the current site instead of "not a website" (integration report 024, patch 0094). Tab ids are the contents' session ids; extension popups are no longer tabs (`sessionId` -1, `tabs.getCurrent()` undefined, no `sender.tab`); `tabs.onActivated` and `tabs.onUpdated` fire; opening a popup window no longer sends `windows.onFocusChanged(-1)`.
- No accessibility client can crash the app through text queries any more (0093). Stale or out-of-range text offsets clamp or give a null position in every character, word, line and paragraph walk (`gfx::IsValidCodePointIndex` no longer reads past the string); NSRange parameters are checked without `NSMaxRange()` overflow (a large location aborted `AXStringForRange`); and text markers with an unknown position kind or an invalid tree id give a null position instead of a CHECK failure.

### Test infrastructure

- New `shared_connection` host group with a local HTTP/2 and HTTP/3 server (`tests/host/flow_server`, Chromium's `quic_server` for HTTP/3): hidden video tabs with and without a freezing vote, a slow server that keeps media loading at freeze, playback after the tab is shown again, and the Flush socket pools error page.
- New `ext_tabs` group (tabs.query filters, tab ids, popup not a tab, onActivated, onUpdated, focus) and `ax_ranges`, a seeded fuzz group: random and overflowing NSRanges, stale and forged text markers, and word, line, paragraph and sentence attributes while RTL, preformatted and surrogate-pair text mutates every 25 ms for 10 s (about 120,000 calls per run).
- `shared_connection` also covers tabs that are hidden but not frozen, a page that pauses its off-screen videos by script, and a page that stops reading its downloads, over HTTP/2 and HTTP/3, each with a 10 s limit. New opt-in `real_site` group: hidden tabs of `https://aster.aryan.am`, then alternating new-tab loads and close-and-reopen cycles. New `ax_boot` group: the host turns accessibility on between `initialize:` and `run`, as Arc does, and reads all 26 observed web contents key paths.

### Validation

- Official PGO build succeeded.
- `tests/check_framework.py`: 0 failures.
- Full official host run: all 34 groups, 1111 checks, 0 failures.
- `real_site` against `https://aster.aryan.am`: 24 loads (12 new tabs, 12 reopened) with 3 hidden tabs and 24 more with 6 hidden tabs, every one shown within 0.1 to 0.5 s; on r8 all 12 new tabs stayed white past 70 s.

### Package

- Framework binary SHA-256: `e2b411093132fc3e9381ba2f20ecf4ac9100ef8d8b80757fb4371306e4be38b7`
