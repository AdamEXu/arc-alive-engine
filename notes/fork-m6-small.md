# Fork m6-small: Q121, Q127

Materials: spec/ (v6, runtime-observations.md 13.3, 13.6), upstream Chromium 156, this repo. Compile-checked only (`scripts/compile_one.sh` for arc_import.mm, arc_import_reader.mm, arc_wc_media.mm; `clang -fsyntax-only` for scenario_import.m, scenario_media.m). Nothing built or run, nothing committed.

## Q121 (import extensions, suggested behavior)

- `arc_import_reader.{h,mm}`: `SourceExtension.disabled`, set when the source entry has a non-empty `disable_reasons` (list or non-zero int) or the legacy `state` 0.
- `arc_import.mm` `InstallExtensions`: unpacked source extensions are never installed (also when listed in `allowedExtensions`); Web Store ones install through `installExtensionFromWebstore:unattended:YES`, and a source-disabled one is disabled after a successful install with `ExtensionRegistrar::DisableExtension(id, {DISABLE_USER_ACTION})`. `availableExtensions:` is unchanged (still lists unpacked ones, which the app only scans for ad blockers).
- Test (`lifecycle,import`): the fixture's store extension now carries `disable_reasons: [1]` (parsing coverage; it is still filtered out by the allow list, so no Web Store access is needed). The Chrome import still passes only the unpacked id in `allowedExtensions`; the check now expects neither extension installed ("skips the unpacked source extension even when allowed"). Category order and the absence of errors are unchanged (nothing wanted, so 0x80 ends without an error).
- Not covered by a host test: the disable-after-install path (needs the Web Store).

## Q127 (trait 13)

- `arc_wc_media.mm`: `EngineMediaSessionObserver` is now a `content::PeerConnectionTrackerHostObserver` instead of a performance manager `PageNodeObserver` (registers itself in the base constructor, UI thread). It keeps a set of (frame id, lid) for its own tab's frames whose last `onconnectionstatechange` was `connected`; `close` updates, `OnPeerConnectionRemoved` and `RenderFrameDeleted` (document teardown) remove entries. Trait 13 is set while the set is non-empty. The performance manager includes and the temporary WebRTC VLOG are gone.
- Test (`media`): the trait-13 step no longer reloads; after closing the data channels and both connections it expects 13 cleared within 10 s ("tabTraits drops 13 after close() of the last peer connection").
- Risk: trait 13 now needs the loopback pair to reach `connected` (ICE plus DTLS on 127.0.0.1); if the set check fails, look there first.

## Edits for the parent

None. No BUILD.gn change (`content/public/browser` and `//extensions/browser` already resolve; `//components/performance_manager` stays a dep for other files).

## Spec questions

None new; Q121 and Q127 can be marked answered (suggested behavior implemented).
