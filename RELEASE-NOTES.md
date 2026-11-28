# arc-alive engine release notes

## 159.0.8154.34 r6, 2026-11-28 01:25 PST

Built from Chromium `4deb883708d3d25100c5aac2148aafc95dae95ac` (tag `159.0.8154.34`) plus the arc-alive engine patchset.

### Fixed

- File > Save Page As now works for direct media and image documents. `ArcWebContents save` no longer gates Chromium's save path on `WebContents::IsSavable()`, so these documents use Chromium's SaveFrame download implementation.
- Save-as downloads remain private while Chromium is waiting for the user to choose a target. The engine now withholds targetless prompt downloads from `onDownloadCreated:` and progress callbacks, emits the created callback once the target is chosen, and suppresses cancelled prompts entirely, matching the stock client behavior described in integration report 022.

### Test infrastructure

- New `save_page` host scenario covers real save-panel presentation, media and image completion, cancellation, HTML save format controls, byte identity, callback ordering, and a fresh non-Range GET for cache-disabled media.
- Added a test-only `--arc-alive-test-select-file=<path>` switch. When explicitly passed, Chromium file dialogs read `real`, `cancel`, or an absolute destination path from that control file. Without the switch the engine uses the normal native dialog path unchanged.

### Validation

- Official PGO build succeeded.
- `tests/check_framework.py`: 0 failures.
- Full official host run: all 30 groups, 1006 checks, 0 failures.
- `save_page`: 55 checks, 0 failures.
- External-symlink engine run: 83 checks, 0 failures, plus renderer, GPU, network and utility helper checks.
- Stock profile with matching Safe Storage key: 7 host checks, 0 failures; stock bytes and preferences preserved.
- Stock profile with wrong Safe Storage key: 6 host checks, 0 failures; all 3 profiles reset protected preferences as required.
- Large profile: initialize 1.74 s, first load 1.96 s, longest startup stall 0.116 s, longest post-startup stall 0.012 s.

### Package

- Framework binary SHA-256: `7c00e189573e3ce9b3c06df27d934ac550238964491c41e5795a3c34e0607786`
- Package size: 365 MiB
- Prior package preserved as `out/dist-159.0.8154.34-r6`; new package promoted to `out/dist`.
