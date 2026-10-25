# fork-media: media session and Picture-in-Picture (milestone 3)

Commits: `2fd04fe` (engine, patch 0060, generated .inc files for my classes), `edeab1d` (host scenario and pages). Everything is compile-checked (`scripts/compile_one.sh` for both .mm files; the patched Chromium file compiled with its own ninja command into /tmp; symbol names checked with nm). Nothing was built or run.

## What was implemented

Files: `engine/core/arc_wc_media.h`, `engine/core/arc_wc_media.mm`, `engine/core/arc_wc_media_pip.mm`.

- **The cut**: the `ArcWebContentsMediaSession` @implementation was moved out of `arc_web_contents_values.mm` (wc-core already committed that file without it in `c1842ea`). `getMediaContentTypes:` moved with it. The `arc_delegate` declaration stays in `arc_web_contents_internal.h` (wc-core's) and still works; my class implements the getter.
- **Observation (item 1, Q19)**: `ArcWebContentsMediaSession` starts observing in `setOwner:` (or on `setDelegate:` if the owner had no `arc_webContents` yet). The C++ `arc::EngineMediaSessionObserver` is a `content::WebContentsObserver`, a `media_session::mojom::MediaSessionObserver` added through `content::MediaSession::Get(contents)->AddObserver`, and a `MediaStreamCaptureIndicator::Observer`.
  - **Snapshot**: on `RenderFrameCreated` for an outermost, non-prerendering main frame in a renderer process not seen before, it sends one snapshot in the stock order: `didChangeMediaSessionState:`, `didChangeCameraState:`, `didChangeMicrophoneState:`, `didChangeAvailableMediaActions:` (an `NSMutableIndexSet`). `RenderFrameCreated` runs synchronously in `CreateRenderView`, and `RenderViewReady` is posted after it, so the snapshot comes before `webContentsRenderViewReady:` (7.7). It goes through `-[ArcWebContents arc_emit:]`, so inside `load:` it is queued after `didStartProvisionalNavigation:`.
  - **Changes**: after the first snapshot, mojo observer updates send only the values that changed. Nothing is sent per provisional navigation, and nothing for a navigation that stays in the same renderer.
  - **Values**: state is the mojom `SessionState` clamped to 0..3. Camera and microphone are the mojom `CameraState` (1 turned on) and `MicrophoneState` (2 unmuted). Actions are the `MediaSessionAction` values (2 previous track, 3 next track, 13 toggle microphone, 14 toggle camera, checked against the mojom).
  - `didChangeMediaPosition:` sends an `ArcMediaPosition` on each non-null position change and also stores it in the `position` property.
  - `didChangeVolume:` is sent after `setVolume:error:`.
- **Hand-written classes**: `ArcMediaPosition` (playbackRate; duration and currentTime in seconds, currentTime advanced to the moment of the call; endOfMedia) and `ArcMediaImage` (src, type, `sizes` as a pointer to the image's own CGSize array, NULL if empty).
- **Controls (item 2)**: `play:` / `pause:` are `Resume` / `Suspend(kUI)`. `playNextTrack:`, `playPreviousTrack:`, `seekTo:error:`, `scrubTo:error:` (seconds), `setMute:error:`, `toggleCamera:`, `toggleMicrophone:`, `hangUp:`, `raise:` and `skipAd:` call the `content::MediaSession` methods of the same names.
  - If there is no session (`MediaSession::GetIfExists` is null) or the contents is closed, they return NO and set an `ArcErrorDomain` error.
  - `setVolume:error:` clamps to 0..1 and sets `volume` on every `audio`/`video` element in every live frame, using script in `ISOLATED_WORLD_ID_CHROME_INTERNAL` (Chromium has no per-session volume).
  - `getMediaContentTypes:` returns an index set of `media::MediaContentType`: empty when inactive, 0 when the session is controllable, 1 otherwise (Q50).
- **Picture-in-Picture (item 3)**:
  - `requestPictureInPicture:` calls `MediaSession::EnterPictureInPicture()`. Chromium routes it to the page's `enterpictureinpicture` handler if there is one, otherwise to the single normal player.
  - The delegate hook (below) sends `EnterPictureInPicture` to Chrome's `PictureInPictureWindowManager::EnterVideoPictureInPicture`, as `BrowserWebContentsDelegate` does, and `ExitPictureInPicture` to the manager's `ExitPictureInPicture()`.
  - `chromium-patches/0060` makes Chrome's `CreateVideoOverlayWindow` call an embedder factory. The engine installs it on first media session (`arc::InstallVideoOverlayWindowFactory`).
  - `arc::EngineVideoOverlayWindow` (a `content::VideoOverlayWindow`) owns a `ui::RecyclableCompositorMac` whose root is a `LAYER_SURFACE` showing the video's `viz::SurfaceId`. Its `AcceleratedWidgetMacNSView` side feeds `CALayerParams` into a `ui::DisplayCALayerTree` on a layer-hosting subview of `EnginePiPVideoView`, the same structure as views' in-process `NativeWidgetNSWindowBridge`.
  - The compositor is sized from the view's bounds and backing scale and is visible only while PiP is shown and the view is in a window. Resizes call `controller->UpdateLayerBounds()`.
  - The video view has three buttons that show on hover (SF Symbols): back to tab, settings (only shown in auto-PiP) and close. They send `webContentsDidClickPipBackToTabButton:`, `...SettingsButton:` and `...CloseButton:` only; the app decides what happens next.
  - **Callbacks**:
    - Window created: `pipControllerCreated:` with an `ArcWebContentsMediaSessionPiPController` (`videoView` is the NSView; `sourceElementBounds` is the controller's source bounds in DIP, top-left origin). It is also stored as `pipController`.
    - `ShowInactive`: `webContentsShowPiP:`.
    - `Hide` (Chromium calls it only when the session ends): `webContentsHidePiP:`, then the window destroys itself in a posted task (`OnWindowDestroyed(false)`, after `Close(should_pause_video)` has finished the session), which sends `webContentsClosePiP:` and clears `pipController`. So each PiP session gets `pipControllerCreated:` ... `webContentsClosePiP:`.
    - `Close()` (WebContents destroyed): `webContentsClosePiP:` once.
    - `UpdateNaturalSize`: `pipVideoResolutionChanged:`.
    - `SetPlaybackState`: `pipPlaybackStateChanged:` (0 playing, 1 paused, 2 end).
    - `Set*ButtonVisibility`: `pipFeatureStateChanged:turnedOn:` (MediaSessionAction of the control, turnedOn = available; sent on change).
    - `SetMediaPosition`: `pipMediaPositionChanged:`.
    - `SetSourceTitle`: `pipSourceTitleChanged:`.
    - `SetFaviconImages`: `pipFaviconImagesChanged:` (NSArray of `ArcMediaImage`).
  - `exitPictureInPicture:error:` calls `VideoPictureInPictureWindowController::Close(<BOOL>)` and fails with an error when the contents is not in PiP.
  - `notifyAutoPipTabActivationChanged:error:` calls `AutoPictureInPictureTabHelper::OnTabActivatedChanged`, and fails if the helper is not attached.
  - `-[ArcWebContents ignoreDisablePiPAttribute:]` and `skipUserActivationForPiP:` (category `EngineMediaPiP` in `arc_wc_media.mm`) store the flags on the media session; they have no effect yet (Q55).
  - Document Picture-in-Picture: untouched (Chrome's own path; not reported to the app).
- All delegate callbacks go through `-[ArcWebContentsMediaSession arc_emitToDelegate:]`, i.e. the owner's `arc_emit:`, on the main thread, and never after the owner is closed.

## Spec-question resolutions (for spec-questions.md)

- Q19: Answered (v3, 10.8): media session values are Chromium's mojom numbers (state 0..3, camera 1 on, microphone 2 unmuted, actions as an index set of `MediaSessionAction`). They are sent once when a new renderer's main frame is created (before `webContentsRenderViewReady:`) and then on each change, no longer with every provisional navigation. Implemented in `engine/core/arc_wc_media.mm`.

## New questions

- **Q50. `getMediaContentTypes:` contents.** Stock returns an `NSIndexSet` (empty on a plain page, 7.5). What does it hold while media plays? arc-alive returns `media::MediaContentType` values: 0 (persistent) while the session is controllable, 1 (transient) while it is active but not controllable, empty when inactive. Is it `MediaContentType`, `MediaAudioVideoState` (1 audio only, 2 audio and video), or something else, and for which players?
- **Q51. Camera and microphone without page-reported state.** The mojom camera/microphone states are only set by pages that call `navigator.mediaSession.setCameraActive` / `setMicrophoneActive`. arc-alive also reports camera 1 / microphone 2 when the state is unknown (0) but Chrome's capture indicator shows the tab capturing video / audio (plain `getUserMedia`). Does stock do this, or report 0 until the page sets a state? Is screen sharing reported anywhere?
- **Q52. Volume.** What range does `setVolume:error:` take (arc-alive assumes 0.0 to 1.0, clamped), what does it change (arc-alive sets `volume` on every media element of the page), and when does stock send `didChangeVolume:` (arc-alive: only after `setVolume:error:`, with the clamped value)?
- **Q53. Seek units.** What unit do `seekTo:error:` and `scrubTo:error:` take (`NSInteger`)? arc-alive assumes seconds, matching `ArcMediaPosition` (which reports seconds as doubles). Are `ArcMediaPosition.duration` / `currentTime` in seconds?
- **Q54. PiP window semantics.**
  - (a) When does stock send `webContentsHidePiP:` as opposed to `webContentsClosePiP:`? arc-alive sends hide then close when a PiP session ends, and creates a new PiP controller (`pipControllerCreated:`) per session.
  - (b) The meaning of the BOOL of `exitPictureInPicture:error:` (arc-alive: pause the video).
  - (c) The numbering of `pipFeatureStateChanged:turnedOn:` (arc-alive: the `MediaSessionAction` of the PiP control whose availability changed, turnedOn = available).
  - (d) Which controls the engine draws inside `videoView` and what its buttons do besides the callbacks (arc-alive: back to tab, close, and settings during auto-PiP; they only notify).
- **Q55. Auto-PiP and PiP flags.**
  - `notifyAutoPipTabActivationChanged:error:` now feeds Chromium's `AutoPictureInPictureTabHelper`. What are stock's own auto-PiP rules, and how do the defaults keys `useChromiumAutoPiP`, `useChromiumAutoPiPForGMeetOnly` and `autoPictureInPictureOnWindowOccluded` (10.1) change them?
  - Do `ignoreDisablePiPAttribute:` and `skipUserActivationForPiP:` apply to page-initiated `requestPictureInPicture()` (which needs a Blink change) or only to engine-initiated entry?
  - Is Document Picture-in-Picture reported to the app at all?

## BUILD.gn changes (engine/BUILD.gn, `arc_core`)

sources (add):
```
    "core/arc_wc_media.h",
    "core/arc_wc_media.mm",
    "core/arc_wc_media_pip.mm",
```
inputs (add):
```
    "gen/stubs/ArcMediaImage.inc",
    "gen/stubs/ArcMediaPosition.inc",
    "gen/stubs/ArcWebContentsMediaSession.inc",
    "gen/stubs/ArcWebContentsMediaSessionPiPController.inc",
```
deps (add):
```
    "//cc",
    "//mojo/public/cpp/bindings",
    "//services/media_session/public/cpp",
    "//services/media_session/public/mojom",
    "//ui/accelerated_widget_mac",
    "//ui/compositor",
    "//ui/display",
```
frameworks (add): `"QuartzCore.framework"`.

`//chrome/browser` (already a dep) provides `chrome/browser/picture_in_picture/*` and `chrome/browser/media/webrtc/*`. If gn complains about header checking for those, `//chrome/browser/picture_in_picture` may be needed too.

## run.sh

Add next to the other per-scenario arguments:
```
  [[ ",$scenarios," == *,media,* ]] && args+=(--autoplay-policy=no-user-gesture-required)
```
No main.m changes.

## Hook lines for other files

- `engine/core/arc_web_contents.mm` (wc-core), class `arc::WebContentsBridge` (the `content::WebContentsDelegate`): add `#import "arc/core/arc_wc_media.h"` and
  ```
  content::PictureInPictureResult EnterPictureInPicture(
      content::WebContents* web_contents) override {
    return arc::MediaEnterPictureInPicture(web_contents);
  }
  void ExitPictureInPicture() override {
    arc::MediaExitPictureInPicture(web_contents());
  }
  ```
  Without the first, the default delegate returns `kNotSupported` and PiP never starts.
- wc-core must keep `- (void)arc_emit:(dispatch_block_t)callback` defined in `arc_web_contents.mm`; `arc_wc_media.h` declares it in a category (`EngineMediaEmit`).
- wc-core's planned removals stay necessary: `arc_emitMediaCaptureState` on every provisional navigation, the empty `didChangeAvailableMediaActions:` at render-view-ready, and the Q19 TODO. `-[ArcWebContents mediaSession]` should create the session eagerly and set `owner` (it already sets `owner` on lazy creation, which also works: observation then starts at the first `mediaSession` access).
- Generated files: I ran `python3 tools/gen_api.py`. I committed only my own `.inc` files. `engine/gen/arc_stub_classes.mm` (drops the stub `ArcMediaPosition`, `ArcMediaImage` and `ArcWebContentsMediaSessionPiPController`) and `engine/gen/stubs/ArcWebContents.inc` (drops `ignoreDisablePiPAttribute:` / `skipUserActivationForPiP:` among other agents' selectors) are shared and left for the integrator to regenerate and commit.

## Chromium patches

- `chromium-patches/0060-embedder-video-overlay-window-factory.patch`: `chrome/browser/ui/views/overlay/video_overlay_window_views.cc` only (no header). It adds `SetEmbedderVideoOverlayWindowFactory(factory)`, declared in the .cc itself and in `arc_wc_media_pip.mm`, and makes `CreateVideoOverlayWindow` use the factory when set, otherwise `VideoOverlayWindowViews::Create`. Already applied in /Volumes/T9/chromium/src.

## Scenario `media` (tests/host/scenario_media.m, pages in tests/host/pages/media_*)

It serves `tests/host/pages` (located through `__FILE__`) with python3 http.server on 127.0.0.1 and runs in its own browser and web contents. `media_clip.webm` is a 30 s 160x120 VP8 test pattern with a silent Opus track (ffmpeg, 195 KB); the silent audio track is what makes it a normal media session player. Checks:

- `mediaSession` exists with owner. `playNextTrack:` before a session fails with an error.
- Plain page: exactly one state, camera, microphone and actions callback, with values 3/0/0/empty. The state arrives before `webContentsRenderViewReady:`. `getMediaContentTypes:` is an empty NSIndexSet.
- Second plain page on the same origin: no further media callbacks.
- Media page with metadata and `nexttrack`/`previoustrack` handlers, `play()` from script:
  - state 0;
  - actions contain 2 and 3;
  - state, camera and microphone values in range;
  - content types contain 0;
  - position (if delivered) has duration of about 30 s.
- `pause:`: state 2. Then `play:`: state 0.
- `playNextTrack:` / `playPreviousTrack:`: the page's handlers ran once each.
- `setVolume:0.5`: `didChangeVolume:` 0.5 and the video's volume is 0.5.
- `requestPictureInPicture:`:
  - `pipControllerCreated:` with an NSView `videoView`, and `pipController` set;
  - then `webContentsShowPiP:`, `pipVideoResolutionChanged:` and `pipSourceTitleChanged:`;
  - `sourceElementBounds` non-empty;
  - the page sees `document.pictureInPictureElement`.
  - The videoView is put in a small window, and its back-to-tab button sends `webContentsDidClickPipBackToTabButton:`.
- `exitPictureInPicture:NO`: `webContentsClosePiP:`, `pipController` cleared, the page left PiP, and a second exit fails with an error.
- All callbacks arrived on the main thread.

## Not finished / risks

- Not run. The overlay compositor path (`RecyclableCompositorMac` + `DisplayCALayerTree` in an app-owned view) follows views' in-process code but is untested. If the video view stays black, check that `SetCALayerParams` frames arrive and that the frame's pixel size matches the view.
- `ignoreDisablePiPAttribute:` and `skipUserActivationForPiP:` are stored but do nothing (Q55; a Blink patch would be needed).
- If the run shows `didChangeMediaPosition:` never arriving (Chromium only reports player positions for some players), the scenario check is soft and only logs.

## Round 2

- **Fix: "playNextTrack: before any media session fails with an error".** The engine's observer calls `content::MediaSession::Get`, so a session object exists for every web contents and `GetIfExists` never returned null. Controls now count as "no session", and return NO with an error, when the session is inactive and the page registered no action handlers (`GetMediaSessionActionsSync()` empty). A paused (suspended) session, or a page with handlers, still accepts controls. (`engine/core/arc_wc_media.mm`, `arc_sessionForControl:`)
- **PiP rendering verified.** The scenario now puts `videoView` in a borderless 320x240 window and captures it with `screencapture -l`. The image is saved to `out/host/media-pip.png`. A new check requires more than 20% non-dark pixels: the run measured 0.885, and the image shows the ffmpeg test pattern (colour bars, frame counter). So the `RecyclableCompositorMac` + `DisplayCALayerTree` path draws the video surface in an app-owned view.
- The integrator's `RenderFrameCreated` fix (`IsInLifecycleState(kPrerendering)` instead of `GetLifecycleState()`, 2aede10) is kept as is.
- **Result:** `scripts/locked_cycle.sh media` gives `PASS media: 38 host checks, 0 failed` (1 cycle). Log: `tests/host/results/media-run.log`.
- **Still open:** Q50 to Q55 as above. `ignoreDisablePiPAttribute:` and `skipUserActivationForPiP:` are still stored only.
