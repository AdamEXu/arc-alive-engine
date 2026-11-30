# arc-alive

Keeps the Arc browser for macOS usable after The Browser Company shuts it down on 2026-12-22, by replacing its Chromium engine framework (`ArcCore.framework`) with an open, clean-room reimplementation built on upstream Chromium.

Not affiliated with or endorsed by The Browser Company. arc-alive-engine ships no Arc code or assets; it works only with a copy of Arc (1.170.0 to 1.174.3) that you already have. The installer that puts it into Arc lives in [arc-alive](https://github.com/AdamEXu/arc-alive).

Only Apple Silicon (arm64) is supported; `ArcCore.framework` has no x86_64 slice. To move to a newer Chromium, see [docs/updating.md](docs/updating.md).

## Clean-room process

- `spec/` is the only description of ArcCore available to the implementation. It is written by a separate spec team that analyzes Arc; it is handed over as a whole, and each handoff is recorded in `LOG.md` with its source commit and hashes (`spec/HANDOFF.sha256`).
- Everyone writing code in this repo works only from `spec/`, upstream Chromium and public documentation. They never see Arc's or Dia's binaries, disassembly, class-dumps or the spec team's notes.

## Layout

- `engine/`: the ArcCore sources, seen by Chromium as `//arc` (symlink). `engine/api/ArcCore.h` and `engine/gen/` are generated from `spec/arccore-interface.md` by `tools/gen_api.py`; hand-written classes live in `engine/core/`.
- `chromium-patches/`: every change to upstream Chromium, applied by `scripts/setup_chromium.sh` and reverted by `scripts/reset_chromium.sh`.
- `scripts/build.sh` builds `ArcCore.framework` (`build/args.gn`, a fast development configuration), `scripts/package.sh` strips local symbols, signs a copy into `out/dist/` and ships the project and Chromium license files both next to the framework and in its `Resources/licenses/`. Release packages use the official configuration: fetch Chromium's public PGO profile as described in `build/args.official.gn`, then `ARC_ARGS=build/args.official.gn OUT_DIR=out/OfficialPGO scripts/build.sh` and `OUT_DIR=out/OfficialPGO scripts/package.sh` (about 2.5 hours from scratch on a 14-core, 36 GB Mac; a one-file change relinks in about 2 minutes).
- `bundled-extensions/`: extensions shipped inside the framework, pinned by version and SHA-256 (see below).
- `tests/host/`: a small app that links the framework and drives the boot path the way the spec says Arc does (`build.sh`, then `run.sh`). Windowed tests (`tests/host`, `tests/large_profile`, `tests/stock_profile`) run only inside a test VM: `scripts/remote_test.sh <command>` copies the built host and `out/dist/` to the VM, runs there and copies the results back; the scripts refuse to start outside a VM.
- `spec-questions.md`: questions for the spec team, referenced from TODOs in the code.

## Test-only file-dialog control

The `save_page` host scenario runs the engine with `--arc-alive-test-select-file=<control file>`. The control file is read each time Chromium opens a file dialog: `real` shows the native panel, `cancel` cancels the dialog, and an absolute path accepts a save dialog with that target. Without the switch the engine always uses the native dialog path; the switch is for the test host and must not be passed by production launches.

## Bundled uBlock Origin

The engine ships full uBlock Origin (Manifest V2, not Lite) inside `ArcCore.framework/Resources/bundled-extensions/`. The release is pinned in `bundled-extensions/ublock-origin.json` (version, download URL, SHA-256 of the official `uBlock0_<version>.chromium.zip`); `scripts/fetch_bundled_extensions.py` downloads and verifies it and `scripts/package.sh` ships it unmodified. Patch 0096 keeps Manifest V2 extensions loadable.

- **First run of a profile:** once the extension system is ready, the engine installs it as an ordinary extension (id `lgcmfmbjfpdmlpamhngpdpbdakjgmibd`) and pins its toolbar button. Arc shows it like any installed extension: toolbar button and popup, its dashboard and settings, per-site switches.
- **Updates:** only with engine releases. When the framework carries a newer version than the profile has, the engine updates it in place under the same id, so its settings, trusted sites and filter-list choices stay. The installed copy gets a `data:` update URL, so Chromium's extension updater never checks the Web Store or anywhere else for it.
- **Off or removed:** the user can disable or remove it like any extension. A disabled copy stays disabled through engine updates (it is still updated in place). A removal is recorded in `<profile>/ArcAlive Bundled Extensions.json`, and no later engine installs it again.
- **Chrome Web Store copy:** a profile that has uBlock Origin from the Chrome Web Store (`cjpalhdlnbpafiamejdnhcphjbkeiagm`), which can never update again, is moved to the bundled copy once. Enabled, disabled by the user or disabled by an earlier engine's Manifest V2 block, its `chrome.storage.local` and `chrome.storage.sync` data (where uBO keeps its settings, filter list selection, My filters, My rules, trusted sites, per-site switches, advanced settings and cached lists; its IndexedDB and Cache API stores only mirror that cache) is copied to the bundled id through Chromium's extension storage backend and checked before the bundled copy first starts, so uBO starts as after an in-place update. The bundled copy is then installed, disabled only if the user had turned the old copy off, pinned where the old one was (not pinned if it was not), and only then is the Web Store copy uninstalled. A Web Store copy installed by policy is left alone. If copying or installing fails, the Web Store copy is left as it was, whatever was copied is cleared, and the profile is treated as below. The outcome is recorded as `migration` in `<profile>/ArcAlive Bundled Extensions.json`, and the migration never runs twice; a removed bundled copy is never brought back by it.
- **Other existing copies:** if the profile already has full uBlock Origin from anywhere else, that copy keeps running (Manifest V2 is enabled again) and the bundled one is not added, now or by any later engine, even if that copy is removed later; the reason is recorded in `<profile>/ArcAlive Bundled Extensions.json`. A copy is recognized by its store id (uBO's GitHub CRX `fkgkibajhfbepljeaefdnfnegdcjomkh`, Edge Add-ons `odfafepnkmbhccpbejgmiehpchacaeak`), enabled or disabled, or, for unpacked, sideloaded and `--load-extension` copies, by its manifest: the name "uBlock Origin", author Raymond Hill and the toolbar title "uBlock Origin". A sideloaded copy counts only while it is enabled; next to a disabled one the bundled copy is added and the disabled copy is left as it is. Such a copy next to a Web Store copy also stops the migration. uBlock Origin Lite and other extensions with similar names do not count.
- **uBlock Origin Lite:** when the bundled copy is present in a profile that has uBlock Origin Lite (`ddkjiahejlhfcafbddmgiahcphecmpfh`) enabled, Lite is disabled (not removed) once. This is recorded, so turning Lite back on sticks and later engines never touch it again.
- **Safety Check:** `arc://extensions` would flag the bundled copy as off-store ("can't verify where this extension comes from"), as it flags every extension that does not update from the Chrome Web Store. The engine records that warning as reviewed for the bundled id only, as Safety Check's Keep button does; more severe findings (malware, policy violations, unwanted software) would still show, and other extensions are flagged as before.
- **Filter lists:** uBlock Origin keeps its default behavior. It starts from the lists packaged in the release and then updates them itself from its usual hosts (jsDelivr, GitHub and uBO's own mirrors), on its own schedule. The engine neither proxies nor blocks these requests; users can turn auto-update off in uBO's settings. This is separate from the extension's code, which changes only with the engine.

uBlock Origin is GPLv3; its license, its bundled components' license files and its source location are in `Resources/licenses/uBlock-Origin/`, in `uBlock-Origin/` next to the framework, and in `NOTICE`.

## Translation

arc-alive ships no Google API key, so page translation is off by default (the engine reports translation as unavailable and the app shows no translate UI). To enable it with your own key, either set `GOOGLE_API_KEY` in the environment Arc is launched with, or store it in Arc's defaults domain before launch: `defaults write company.thebrowser.Browser arcAliveGoogleAPIKey <key>`. An environment variable wins over the defaults key.

## License

MIT, see [LICENSE](LICENSE). `chromium-patches/` modify Chromium and keep Chromium's BSD 3-Clause license for the Chromium code they contain; see [NOTICE](NOTICE).
