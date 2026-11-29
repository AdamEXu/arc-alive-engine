# Updating Chromium

`scripts/update_chromium.sh` moves the checkout named by `CHROMIUM_SRC` to a new Chromium tag and produces a checked release package. Set `CHROMIUM_SRC` and `DEPOT_TOOLS` in the environment or in the untracked `scripts/env.local.sh`. Only Apple Silicon (arm64) is built.

## Update

```sh
scripts/update_chromium.sh --dry-run          # current tag, target, plan; changes nothing
scripts/update_chromium.sh                    # current Chrome stable for Mac, fast build
scripts/update_chromium.sh --official         # the same, official build for the installed package
scripts/update_chromium.sh 157.0.8103.26      # a specific tag
scripts/update_chromium.sh --newest           # the newest tag on origin (canary or dev)
```

arc-alive tracks Chrome stable for Mac. The default target is the version from `https://chromiumdash.appspot.com/fetch_releases?channel=Stable&platform=Mac&num=1`; that version is also the Chromium tag. A tag on the command line overrides it.

## Build configurations

- Fast (default): `build/args.gn` into `out/Release`. Not official, no PGO or LTO, `symbol_level = 0`, incremental. Used for development and for the VM test cycles.
- Official (`--official`): `build/args.official.gn` into `out/OfficialPGO`, ThinLTO with Chromium's mac-arm PGO profile. Used only for the final package that gets installed, after the fast build has passed the VM tests.

Neither build directory is ever cleaned, so moving to a point release within the same milestone (for example 157.0.8103.26 to .27) rebuilds only what changed. Each step is recorded per configuration (`build_fast`, `check_official`, ...), so a fast and an official run of the same target do not skip each other's steps.

Steps, each recorded in `out/update/state` and skipped when already done for the same target:

1. revert `chromium-patches/` (refuses if the tree differs from them: run `scripts/export_patches.sh` first)
2. `gclient sync --nohooks --no-history -D --revision src@refs/tags/<tag>`, then `gclient runhooks`
3. set `CHROMIUM_TAG` in `scripts/env.sh`
4. apply every patch, falling back to `git apply --3way`
5. with `--official`, refresh the mac-arm PGO profile (`build/args.official.gn`)
6. fast build into `out/Release` or official build into `out/OfficialPGO` (`JOBS`, default 6), and `scripts/package.sh` into `DIST_DIR` (default `out/dist/`)
7. `tests/check_framework.py` (expects the bundle version from `CHROMIUM_TAG`)
8. VM tests with `--vm`
9. `out/dist/RELEASE-NOTES.md`

Logs go to `out/logs/update-<tag>-<time>.log`. `--status` prints the state file. The script holds `/tmp/arc-alive-build.lock` like `scripts/locked_cycle.sh`. If the target is already checked out, patched and packaged it says "already current"; `--force` reruns every step.

To keep the tested package in `out/dist` until the new one passes the VM tests, package elsewhere and promote afterwards:

```sh
DIST_DIR=$PWD/out/candidate scripts/update_chromium.sh --vm
rm -rf out/dist && ditto out/candidate out/dist
```

## Manifest V2 and the bundled uBlock Origin

Patch 0096 is the only thing that keeps Manifest V2 extensions (and so uBlock Origin) working. Upstream keeps removing MV2 code, so on every update check:

1. `extensions/browser/manifest_v2_handler.cc`: `ShouldDisableLegacyExtensions()` must still be the gate for `DisableAffectedExtensions()`, `ShouldBlockExtensionInstallation()` and `ShouldBlockExtensionEnable()`. `git grep -n "IsExtensionAffected\|ShouldBlockExtension\|DISABLE_UNSUPPORTED_MANIFEST_VERSION" chrome extensions` lists every caller; a new caller that disables or refuses an extension needs the same treatment.
2. `extensions/common/extension.cc`: `IsManifestSupported()` still accepts manifest version 2 (`kMinimumSupportedManifestVersion`), and no new MV2 warning is added there.
3. `extensions/common/api/_permission_features.json`: `webRequestBlocking` still has an entry with `"max_manifest_version": 2`, and `webRequest`'s blocking listeners still exist in `extensions/browser/api/web_request/`.
4. MV2 background pages still load: `background.page` and `background.scripts` with `persistent` in `extensions/common/manifest_handlers/background_info.cc`, and `browser_action` in `extensions/common/api/extension_action/action_info.cc`.
5. Run the `mv2` and `bundled_ubo` host groups. On a build without patch 0096, `mv2` fails at install.

To move the bundled uBlock Origin to a newer release: `scripts/fetch_bundled_extensions.py --pin <version>` (it checks the download against the SHA-256 GitHub publishes and rewrites `bundled-extensions/ublock-origin.json`), check that the release is still Manifest V2 and its `minimum_chrome_version` is met, compare its `permissions` with the previous release's (a new permission leaves the extension disabled until the user accepts it, as for any update), package, run `tests/check_framework.py` and the `bundled_ubo` group, and commit the pin. Never change the public key in `engine/core/arc_bundled_extensions.mm`: it fixes the extension id that users' settings are stored under.

## Resume after a patch conflict

The script stops with exit code 3 and lists each failing patch, its conflicted files and the conflict marker lines. Patches that applied cleanly stay applied.

1. Resolve the markers in the Chromium tree (and port by hand any patch reported as "did not apply at all"). Leave nothing staged.
2. `scripts/export_patches.sh` rewrites every patch from the tree. If upstream moved code to another file, edit that patch's file list first (see the script header).
3. Rerun the same `scripts/update_chromium.sh <tag>`; it continues from the patch step.

A failed build, package or framework check (exit 4) resumes the same way: fix, rerun.

## Roll back

```sh
scripts/update_chromium.sh --rollback
```

Reverts the patches, syncs src back to the sha recorded before the update, restores `CHROMIUM_TAG`, refreshes the PGO profile and reapplies the patches. If the patches were re-exported for the new version, restore the old ones first (`git checkout <from_repo_sha> -- chromium-patches engine`, the sha is in the state file). A rebuild is needed afterwards.

## VM tests

`scripts/update_chromium.sh --vm` additionally builds the test host and, if `alive-lab` answers over ssh, runs in the VM: all `tests/host/run_all.sh` groups, the 600 s `soak`, `tests/stock_profile/run.sh` (with the real key and `WRONG_KEY=1`) and `tests/large_profile/run.sh`. When the VM is not running this is recorded as "VM tests skipped (VM not running)". Start the VM and rerun with `--vm` to add the results; finished steps are not repeated.

## Release notes

`out/dist/RELEASE-NOTES.md`: Chromium version and src sha, build date, the version it was updated from, the Chrome Releases post for that version (or the blog search URL when no post names it), the `check_framework.py` result, the VM test summary and the patch list.
