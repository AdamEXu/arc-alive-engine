# arc-alive engine release notes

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
