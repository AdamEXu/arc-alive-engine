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
- `tests/host/`: a small app that links the framework and drives the boot path the way the spec says Arc does (`build.sh`, then `run.sh`). Windowed tests (`tests/host`, `tests/large_profile`, `tests/stock_profile`) run only inside a test VM: `scripts/remote_test.sh <command>` copies the built host and `out/dist/` to the VM, runs there and copies the results back; the scripts refuse to start outside a VM.
- `spec-questions.md`: questions for the spec team, referenced from TODOs in the code.

## Test-only file-dialog control

The `save_page` host scenario runs the engine with `--arc-alive-test-select-file=<control file>`. The control file is read each time Chromium opens a file dialog: `real` shows the native panel, `cancel` cancels the dialog, and an absolute path accepts a save dialog with that target. Without the switch the engine always uses the native dialog path; the switch is for the test host and must not be passed by production launches.

## Translation

arc-alive ships no Google API key, so page translation is off by default (the engine reports translation as unavailable and the app shows no translate UI). To enable it with your own key, either set `GOOGLE_API_KEY` in the environment Arc is launched with, or store it in Arc's defaults domain before launch: `defaults write company.thebrowser.Browser arcAliveGoogleAPIKey <key>`. An environment variable wins over the defaults key.

## License

MIT, see [LICENSE](LICENSE). `chromium-patches/` modify Chromium and keep Chromium's BSD 3-Clause license for the Chromium code they contain; see [NOTICE](NOTICE).
