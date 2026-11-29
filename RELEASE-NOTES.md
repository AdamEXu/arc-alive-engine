# arc-alive engine release notes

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
