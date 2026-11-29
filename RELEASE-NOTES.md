# arc-alive engine release notes

## 159.0.8154.34 r7, 2026-11-29

Built from Chromium `4deb883708d3d25100c5aac2148aafc95dae95ac` (tag `159.0.8154.34`) plus the arc-alive engine patchset.

### Fixed

- Pages of a site no longer hang behind hidden tabs of the same site that hold paused video downloads (integration report 023). Arc disables the back-forward cache, which makes Blink's "unfreezable" loading task runner freeze with the page, so a page frozen by the app's freezing vote never cancelled the media requests it dropped. Their unread data held the shared HTTP/2 or HTTP/3 connection's receive window and starved every other request to that site. Frozen pages now cancel loads that nothing uses (patch 0092), and media still loading when a page freezes drops its request and restarts it from the same position when the page is shown (0090).
- A load ended by tearing down its connection (Flush socket pools) retries once on a fresh connection or shows Chromium's error page, instead of leaving a white tab with nothing committed (0091).
- `chrome.tabs.query` finds the app's tabs again, so popups such as uBlock Origin Lite's show the current site instead of "not a website" (integration report 024, patch 0094). Tab ids are the contents' session ids; extension popups are no longer tabs (`sessionId` -1, `tabs.getCurrent()` undefined, no `sender.tab`); `tabs.onActivated` and `tabs.onUpdated` fire; opening a popup window no longer sends `windows.onFocusChanged(-1)`.
- An accessibility client asking for word boundaries at an out-of-range text position no longer crashes the app; the position is treated as null (0093).

### Test infrastructure

- New `shared_connection` host group with a local HTTP/2 and HTTP/3 server (`tests/host/flow_server`, Chromium's `quic_server` for HTTP/3): hidden video tabs with and without a freezing vote, a slow server that keeps media loading at freeze, playback after the tab is shown again, and the Flush socket pools error page.
- New `ext_tabs` group (tabs.query filters, tab ids, popup not a tab, onActivated, onUpdated, focus) and `ax_ranges` group (stale and out-of-range text markers and ranges while page text changes).

### Validation

- Official PGO build succeeded.
- `tests/check_framework.py`: 0 failures.
- Full official host run: all 33 groups, 1065 checks, 0 failures.

### Package

- Framework binary SHA-256: `8101ba2d6bb5148135a1bca082ddc133455d4af2edc5c129d3d36e254bf47121`
