#import "arc/core/arc_wc_media.h"

#include <algorithm>
#include <memory>
#include <optional>
#include <vector>

#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#import "arc/core/arc_web_contents_internal.h"
#include "base/memory/scoped_refptr.h"
#include "base/functional/callback_helpers.h"
#include "base/strings/stringprintf.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/time/time.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/browser/media/webrtc/media_stream_capture_indicator.h"
#include "chrome/browser/picture_in_picture/auto_picture_in_picture_tab_helper.h"
#include "chrome/browser/picture_in_picture/picture_in_picture_window_manager.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "content/public/browser/media_session.h"
#include "content/public/browser/picture_in_picture_window_controller.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/video_picture_in_picture_window_controller.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "content/public/browser/web_contents_observer.h"
#include "mojo/public/cpp/bindings/receiver.h"
#include "services/media_session/public/cpp/media_image.h"
#include "services/media_session/public/cpp/media_position.h"
#include "services/media_session/public/mojom/media_session.mojom.h"

using media_session::mojom::MediaSessionAction;
using media_session::mojom::MediaSessionInfoPtr;
using SuspendType = media_session::mojom::MediaSession::SuspendType;

namespace {

// runtime-observations.md 10.8: mojom MediaSessionInfo::SessionState,
// CameraState and MicrophoneState numbers.
constexpr NSUInteger kSessionStateInactive = 3;
constexpr NSUInteger kCameraUnknown = 0;
constexpr NSUInteger kCameraTurnedOn = 1;
constexpr NSUInteger kMicrophoneUnknown = 0;
constexpr NSUInteger kMicrophoneUnmuted = 2;

// media::MediaContentType.
constexpr NSUInteger kContentTypePersistent = 0;
constexpr NSUInteger kContentTypeTransient = 1;

NSError* MediaError(NSString* message) {
  return [NSError errorWithDomain:ArcErrorDomain
                             code:-1
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}

struct MediaSnapshot {
  NSUInteger state = kSessionStateInactive;
  NSUInteger camera = kCameraUnknown;
  NSUInteger microphone = kMicrophoneUnknown;
  std::vector<MediaSessionAction> actions;
};

NSMutableIndexSet* IndexSetForActions(
    const std::vector<MediaSessionAction>& actions) {
  NSMutableIndexSet* set = [NSMutableIndexSet indexSet];
  for (MediaSessionAction action : actions) {
    [set addIndex:static_cast<NSUInteger>(action)];
  }
  return set;
}

}  // namespace

@interface ArcWebContentsMediaSession ()
- (void)arc_sendSnapshot:(const MediaSnapshot&)snapshot;
- (void)arc_sendChangesFrom:(const MediaSnapshot&)previous
                         to:(const MediaSnapshot&)current;
- (void)arc_sendPosition:(ArcMediaPosition*)position;
@end

namespace arc {

class EngineMediaSessionObserver
    : public content::WebContentsObserver,
      public media_session::mojom::MediaSessionObserver,
      public MediaStreamCaptureIndicator::Observer {
 public:
  EngineMediaSessionObserver(content::WebContents* web_contents,
                             ArcWebContentsMediaSession* owner)
      : content::WebContentsObserver(web_contents), owner_(owner) {
    indicator_ = MediaCaptureDevicesDispatcher::GetInstance()
                     ->GetMediaStreamCaptureIndicator();
    if (indicator_) {
      indicator_->AddObserver(this);
    }
    content::MediaSession::Get(web_contents)
        ->AddObserver(receiver_.BindNewPipeAndPassRemote());
  }
  EngineMediaSessionObserver(const EngineMediaSessionObserver&) = delete;
  EngineMediaSessionObserver& operator=(const EngineMediaSessionObserver&) =
      delete;
  ~EngineMediaSessionObserver() override {
    if (indicator_) {
      indicator_->RemoveObserver(this);
    }
  }

  const MediaSessionInfoPtr& info() const { return info_; }

  // runtime-observations.md 7.7 and 10.8: the full state goes out once per
  // new renderer, before webContentsRenderViewReady: (RenderViewReady is
  // posted after the main frame's RenderFrameCreated), then only changes.
  void RenderFrameCreated(content::RenderFrameHost* rfh) override {
    if (rfh->GetParentOrOuterDocument() ||
        rfh->IsInLifecycleState(
            content::RenderFrameHost::LifecycleState::kPrerendering)) {
      return;
    }
    int process_id = rfh->GetProcess()->GetDeprecatedID();
    if (process_id == snapshot_process_id_) {
      return;
    }
    snapshot_process_id_ = process_id;
    content::MediaSession* session =
        content::MediaSession::Get(web_contents());
    info_ = session->GetMediaSessionInfoSync();
    actions_ = session->GetMediaSessionActionsSync();
    sent_ = Current();
    has_sent_ = true;
    [owner_ arc_sendSnapshot:sent_];
  }

  void WebContentsDestroyed() override {
    receiver_.reset();
    if (indicator_) {
      indicator_->RemoveObserver(this);
      indicator_ = nullptr;
    }
  }

  void MediaSessionInfoChanged(MediaSessionInfoPtr info) override {
    info_ = std::move(info);
    SendChanges();
  }
  void MediaSessionMetadataChanged(
      const std::optional<media_session::MediaMetadata>& metadata) override {}
  void MediaSessionActionsChanged(
      const std::vector<MediaSessionAction>& actions) override {
    actions_ = actions;
    SendChanges();
  }
  void MediaSessionImagesChanged(
      const base::flat_map<media_session::mojom::MediaSessionImageType,
                           std::vector<media_session::MediaImage>>& images)
      override {}
  void MediaSessionPositionChanged(
      const std::optional<media_session::MediaPosition>& position) override {
    if (!position || position == position_) {
      return;
    }
    position_ = position;
    [owner_ arc_sendPosition:[[ArcMediaPosition alloc]
                                 initArcWithPosition:*position]];
  }

  void OnIsCapturingVideoChanged(content::WebContents* contents,
                                 bool capturing) override {
    if (contents == web_contents()) {
      SendChanges();
    }
  }
  void OnIsCapturingAudioChanged(content::WebContents* contents,
                                 bool capturing) override {
    if (contents == web_contents()) {
      SendChanges();
    }
  }

 private:
  // A page that captures without reporting its camera or microphone state
  // through the Media Session API still shows as capturing.
  // TODO(arc-alive): spec-questions.md Q51 (whether stock falls back to the
  // capture indicators when the page reports no state).
  MediaSnapshot Current() const {
    MediaSnapshot snapshot;
    if (info_) {
      snapshot.state = std::min<NSUInteger>(
          static_cast<NSUInteger>(info_->state), kSessionStateInactive);
      snapshot.camera = static_cast<NSUInteger>(info_->camera_state);
      snapshot.microphone = static_cast<NSUInteger>(info_->microphone_state);
    }
    content::WebContents* contents = web_contents();
    if (indicator_ && contents) {
      if (snapshot.camera == kCameraUnknown &&
          indicator_->IsCapturingVideo(contents)) {
        snapshot.camera = kCameraTurnedOn;
      }
      if (snapshot.microphone == kMicrophoneUnknown &&
          indicator_->IsCapturingAudio(contents)) {
        snapshot.microphone = kMicrophoneUnmuted;
      }
    }
    snapshot.actions = actions_;
    std::sort(snapshot.actions.begin(), snapshot.actions.end());
    return snapshot;
  }

  void SendChanges() {
    if (!has_sent_) {
      return;
    }
    MediaSnapshot current = Current();
    MediaSnapshot previous = sent_;
    sent_ = current;
    [owner_ arc_sendChangesFrom:previous to:current];
  }

  __weak ArcWebContentsMediaSession* owner_;
  scoped_refptr<MediaStreamCaptureIndicator> indicator_;
  mojo::Receiver<media_session::mojom::MediaSessionObserver> receiver_{this};
  MediaSessionInfoPtr info_;
  std::vector<MediaSessionAction> actions_;
  std::optional<media_session::MediaPosition> position_;
  MediaSnapshot sent_;
  bool has_sent_ = false;
  int snapshot_process_id_ = -1;
};

content::PictureInPictureResult MediaEnterPictureInPicture(
    content::WebContents* web_contents) {
  return PictureInPictureWindowManager::GetInstance()
      ->EnterVideoPictureInPicture(web_contents);
}

void MediaExitPictureInPicture(content::WebContents* web_contents) {
  PictureInPictureWindowManager::GetInstance()->ExitPictureInPicture();
}

}  // namespace arc

@implementation ArcMediaPosition {
  std::optional<media_session::MediaPosition> _mediaPosition;
}

- (instancetype)initArcWithPosition:
    (const media_session::MediaPosition&)position {
  if ((self = [super init])) {
    _mediaPosition = position;
  }
  return self;
}

- (double)playbackRate {
  return _mediaPosition ? _mediaPosition->playback_rate() : 0;
}

- (double)duration {
  return _mediaPosition ? _mediaPosition->duration().InSecondsF() : 0;
}

// The position at the time of the call, advanced by the playback rate since
// the page last reported it.
- (double)currentTime {
  return _mediaPosition ? _mediaPosition->GetPosition().InSecondsF() : 0;
}

- (BOOL)endOfMedia {
  return _mediaPosition && _mediaPosition->end_of_media();
}

#include "arc/gen/stubs/ArcMediaPosition.inc"

@end

@implementation ArcMediaImage {
  std::vector<CGSize> _sizes;
}

@synthesize src = _src;
@synthesize type = _type;

- (instancetype)initArcWithImage:(const media_session::MediaImage&)image {
  if ((self = [super init])) {
    _src = base::SysUTF8ToNSString(image.src.spec());
    _type = base::SysUTF16ToNSString(image.type);
    for (const gfx::Size& size : image.sizes) {
      _sizes.push_back(CGSizeMake(size.width(), size.height()));
    }
  }
  return self;
}

// The spec types this as a bare CGSize pointer with no count; it points at
// the image's sizes (valid while the object lives), NULL when there are none.
- (CGSize*)sizes {
  return _sizes.empty() ? nullptr : _sizes.data();
}

#include "arc/gen/stubs/ArcMediaImage.inc"

@end

@implementation ArcWebContentsMediaSession {
  __weak id<ArcWebContentsMediaSessionDelegate> _delegate;
  __weak ArcWebContents* _owner;
  std::unique_ptr<arc::EngineMediaSessionObserver> _observer;
  BOOL _ignoreDisablePiPAttribute;
  BOOL _skipUserActivationForPiP;
}

@synthesize position = _position;
@synthesize pipController = _pipController;

- (ArcWebContents*)owner {
  return _owner;
}

- (void)setOwner:(ArcWebContents*)owner {
  if (_owner == owner) {
    return;
  }
  _owner = owner;
  _observer.reset();
  [self arc_startObservingIfNeeded];
}

- (void)setDelegate:(id<ArcWebContentsMediaSessionDelegate>)delegate {
  _delegate = delegate;
  [self arc_startObservingIfNeeded];
}

- (id<ArcWebContentsMediaSessionDelegate>)arc_delegate {
  return _delegate;
}

- (void)arc_startObservingIfNeeded {
  if (_observer) {
    return;
  }
  content::WebContents* contents = _owner.arc_webContents;
  if (!contents) {
    return;
  }
  arc::InstallVideoOverlayWindowFactory();
  _observer = std::make_unique<arc::EngineMediaSessionObserver>(contents, self);
}

- (BOOL)arc_ignoreDisablePiPAttribute {
  return _ignoreDisablePiPAttribute;
}

- (BOOL)arc_skipUserActivationForPiP {
  return _skipUserActivationForPiP;
}

- (void)arc_setIgnoreDisablePiPAttribute:(BOOL)ignore {
  _ignoreDisablePiPAttribute = ignore;
}

- (void)arc_setSkipUserActivationForPiP:(BOOL)skip {
  _skipUserActivationForPiP = skip;
}

- (void)arc_emitToDelegate:
    (void (^)(ArcWebContents* owner,
              id<ArcWebContentsMediaSessionDelegate> delegate))callback {
  ArcWebContents* owner = _owner;
  if (!owner || owner.arc_isClosed) {
    return;
  }
  __weak ArcWebContentsMediaSession* weakSelf = self;
  [owner arc_emit:^{
    ArcWebContentsMediaSession* strongSelf = weakSelf;
    if (!strongSelf) {
      return;
    }
    id<ArcWebContentsMediaSessionDelegate> delegate = strongSelf->_delegate;
    ArcWebContents* strongOwner = strongSelf->_owner;
    if (delegate && strongOwner) {
      callback(strongOwner, delegate);
    }
  }];
}

- (void)arc_sendSnapshot:(const MediaSnapshot&)snapshot {
  NSUInteger state = snapshot.state;
  NSUInteger camera = snapshot.camera;
  NSUInteger microphone = snapshot.microphone;
  NSMutableIndexSet* actions = IndexSetForActions(snapshot.actions);
  [self arc_emitToDelegate:^(ArcWebContents* owner,
                             id<ArcWebContentsMediaSessionDelegate> delegate) {
    if ([delegate respondsToSelector:@selector(webContents:
                                         didChangeMediaSessionState:)]) {
      [delegate webContents:owner didChangeMediaSessionState:state];
    }
    if ([delegate respondsToSelector:@selector(webContents:
                                         didChangeCameraState:)]) {
      [delegate webContents:owner didChangeCameraState:camera];
    }
    if ([delegate respondsToSelector:@selector(webContents:
                                         didChangeMicrophoneState:)]) {
      [delegate webContents:owner didChangeMicrophoneState:microphone];
    }
    if ([delegate respondsToSelector:@selector(webContents:
                                         didChangeAvailableMediaActions:)]) {
      [delegate webContents:owner didChangeAvailableMediaActions:actions];
    }
  }];
}

- (void)arc_sendChangesFrom:(const MediaSnapshot&)previous
                         to:(const MediaSnapshot&)current {
  if (current.state != previous.state) {
    NSUInteger state = current.state;
    [self arc_emitToDelegate:^(ArcWebContents* owner,
                               id<ArcWebContentsMediaSessionDelegate> delegate) {
      if ([delegate respondsToSelector:@selector(webContents:
                                           didChangeMediaSessionState:)]) {
        [delegate webContents:owner didChangeMediaSessionState:state];
      }
    }];
  }
  if (current.camera != previous.camera) {
    NSUInteger camera = current.camera;
    [self arc_emitToDelegate:^(ArcWebContents* owner,
                               id<ArcWebContentsMediaSessionDelegate> delegate) {
      if ([delegate respondsToSelector:@selector(webContents:
                                           didChangeCameraState:)]) {
        [delegate webContents:owner didChangeCameraState:camera];
      }
    }];
  }
  if (current.microphone != previous.microphone) {
    NSUInteger microphone = current.microphone;
    [self arc_emitToDelegate:^(ArcWebContents* owner,
                               id<ArcWebContentsMediaSessionDelegate> delegate) {
      if ([delegate respondsToSelector:@selector(webContents:
                                           didChangeMicrophoneState:)]) {
        [delegate webContents:owner didChangeMicrophoneState:microphone];
      }
    }];
  }
  if (current.actions != previous.actions) {
    NSMutableIndexSet* actions = IndexSetForActions(current.actions);
    [self arc_emitToDelegate:^(ArcWebContents* owner,
                               id<ArcWebContentsMediaSessionDelegate> delegate) {
      if ([delegate respondsToSelector:@selector(webContents:
                                           didChangeAvailableMediaActions:)]) {
        [delegate webContents:owner didChangeAvailableMediaActions:actions];
      }
    }];
  }
}

- (void)arc_sendPosition:(ArcMediaPosition*)position {
  _position = position;
  [self arc_emitToDelegate:^(ArcWebContents* owner,
                             id<ArcWebContentsMediaSessionDelegate> delegate) {
    if ([delegate respondsToSelector:@selector(webContents:
                                         didChangeMediaPosition:)]) {
      [delegate webContents:owner didChangeMediaPosition:position];
    }
  }];
}

- (void)arc_pipControllerCreated:
    (ArcWebContentsMediaSessionPiPController*)controller {
  _pipController = controller;
  [self arc_emitToDelegate:^(ArcWebContents* owner,
                             id<ArcWebContentsMediaSessionDelegate> delegate) {
    if ([delegate respondsToSelector:@selector(webContents:
                                         pipControllerCreated:)]) {
      [delegate webContents:owner pipControllerCreated:controller];
    }
  }];
}

- (void)arc_pipControllerGone:
    (ArcWebContentsMediaSessionPiPController*)controller {
  if (_pipController == controller) {
    _pipController = nil;
  }
}

// Returns the session to send a control to, or nil with `error` set.
// content::MediaSession exists for every observed web contents, so "no
// session" means it is inactive and the page registered no action handlers.
- (content::MediaSession*)arc_sessionForControl:(NSError**)error {
  content::WebContents* contents = _owner.arc_webContents;
  content::MediaSession* session =
      contents ? content::MediaSession::GetIfExists(contents) : nullptr;
  if (session) {
    MediaSessionInfoPtr info = session->GetMediaSessionInfoSync();
    if (info &&
        info->state ==
            media_session::mojom::MediaSessionInfo::SessionState::kInactive &&
        session->GetMediaSessionActionsSync().empty()) {
      session = nullptr;
    }
  }
  if (!session && error) {
    *error = MediaError(contents ? @"The page has no media session"
                                 : @"The web contents is closed");
  }
  return session;
}

- (BOOL)play:(NSError**)play {
  content::MediaSession* session = [self arc_sessionForControl:play];
  if (session) {
    session->Resume(SuspendType::kUI);
  }
  return session != nullptr;
}

- (BOOL)pause:(NSError**)pause {
  content::MediaSession* session = [self arc_sessionForControl:pause];
  if (session) {
    session->Suspend(SuspendType::kUI);
  }
  return session != nullptr;
}

- (BOOL)playNextTrack:(NSError**)playNextTrack {
  content::MediaSession* session = [self arc_sessionForControl:playNextTrack];
  if (session) {
    session->NextTrack();
  }
  return session != nullptr;
}

- (BOOL)playPreviousTrack:(NSError**)playPreviousTrack {
  content::MediaSession* session =
      [self arc_sessionForControl:playPreviousTrack];
  if (session) {
    session->PreviousTrack();
  }
  return session != nullptr;
}

// TODO(arc-alive): spec-questions.md Q53 (unit of seekTo: and scrubTo:;
// seconds assumed, matching ArcMediaPosition).
- (BOOL)seekTo:(NSInteger)seekTo error:(NSError**)error {
  content::MediaSession* session = [self arc_sessionForControl:error];
  if (session) {
    session->SeekTo(base::Seconds(std::max<NSInteger>(seekTo, 0)));
  }
  return session != nullptr;
}

- (BOOL)scrubTo:(NSInteger)scrubTo error:(NSError**)error {
  content::MediaSession* session = [self arc_sessionForControl:error];
  if (session) {
    session->ScrubTo(base::Seconds(std::max<NSInteger>(scrubTo, 0)));
  }
  return session != nullptr;
}

// Chromium's media session has no volume control; the volume goes to every
// media element of the page.
// TODO(arc-alive): spec-questions.md Q52 (range of the volume and what else
// sends didChangeVolume:; 0.0 to 1.0 assumed, reported back after a set).
- (BOOL)setVolume:(double)volume error:(NSError**)error {
  content::WebContents* contents = _owner.arc_webContents;
  if (!contents) {
    if (error) {
      *error = MediaError(@"The web contents is closed");
    }
    return NO;
  }
  double clamped = std::clamp(volume, 0.0, 1.0);
  std::u16string script = base::UTF8ToUTF16(base::StringPrintf(
      "document.querySelectorAll('audio,video').forEach("
      "e => { e.volume = %.4f; });",
      clamped));
  contents->ForEachRenderFrameHost([&script](content::RenderFrameHost* rfh) {
    if (rfh->IsRenderFrameLive()) {
      rfh->ExecuteJavaScriptInIsolatedWorld(script, base::NullCallback(),
                                            ISOLATED_WORLD_ID_CHROME_INTERNAL);
    }
  });
  [self arc_emitToDelegate:^(ArcWebContents* owner,
                             id<ArcWebContentsMediaSessionDelegate> delegate) {
    if ([delegate respondsToSelector:@selector(webContents:didChangeVolume:)]) {
      [delegate webContents:owner didChangeVolume:clamped];
    }
  }];
  return YES;
}

- (BOOL)setMute:(BOOL)mute error:(NSError**)error {
  content::MediaSession* session = [self arc_sessionForControl:error];
  if (session) {
    session->SetMute(mute);
  }
  return session != nullptr;
}

- (BOOL)toggleCamera:(NSError**)toggleCamera {
  content::MediaSession* session = [self arc_sessionForControl:toggleCamera];
  if (session) {
    session->ToggleCamera();
  }
  return session != nullptr;
}

- (BOOL)toggleMicrophone:(NSError**)toggleMicrophone {
  content::MediaSession* session =
      [self arc_sessionForControl:toggleMicrophone];
  if (session) {
    session->ToggleMicrophone();
  }
  return session != nullptr;
}

- (BOOL)hangUp:(NSError**)hangUp {
  content::MediaSession* session = [self arc_sessionForControl:hangUp];
  if (session) {
    session->HangUp();
  }
  return session != nullptr;
}

- (BOOL)raise:(NSError**)raise {
  content::MediaSession* session = [self arc_sessionForControl:raise];
  if (session) {
    session->Raise();
  }
  return session != nullptr;
}

- (BOOL)skipAd:(NSError**)skipAd {
  content::MediaSession* session = [self arc_sessionForControl:skipAd];
  if (session) {
    session->SkipAd();
  }
  return session != nullptr;
}

// runtime-observations.md 7.5: an empty NSIndexSet on a plain page.
// TODO(arc-alive): spec-questions.md Q50 (what the index set holds;
// media::MediaContentType values of the session assumed: 0 persistent when
// the session is controllable, 1 transient when it plays but is not).
- (id)getMediaContentTypes:(NSError**)mediaContentTypes {
  NSMutableIndexSet* types = [NSMutableIndexSet indexSet];
  const MediaSessionInfoPtr* info = _observer ? &_observer->info() : nullptr;
  if (info && *info &&
      (*info)->state !=
          media_session::mojom::MediaSessionInfo::SessionState::kInactive) {
    [types addIndex:(*info)->is_controllable ? kContentTypePersistent
                                             : kContentTypeTransient];
  }
  return types;
}

- (BOOL)requestPictureInPicture:(NSError**)picture {
  content::MediaSession* session = [self arc_sessionForControl:picture];
  if (session) {
    session->EnterPictureInPicture();
  }
  return session != nullptr;
}

// TODO(arc-alive): spec-questions.md Q54 (meaning of the BOOL argument;
// taken as "pause the video", like Chromium's Close(should_pause_video)).
- (BOOL)exitPictureInPicture:(BOOL)picture error:(NSError**)error {
  content::WebContents* contents = _owner.arc_webContents;
  if (!contents || !contents->HasPictureInPictureVideo()) {
    if (error) {
      *error = MediaError(contents ? @"The page is not in Picture-in-Picture"
                                   : @"The web contents is closed");
    }
    return NO;
  }
  content::PictureInPictureWindowController::
      GetOrCreateVideoPictureInPictureController(contents)
          ->Close(picture);
  return YES;
}

// TODO(arc-alive): spec-questions.md Q55 (stock's own auto-PiP rules and the
// useChromiumAutoPiP defaults keys; Chromium's tab helper decides here).
- (BOOL)notifyAutoPipTabActivationChanged:(BOOL)notifyAutoPipTabActivationChanged
                                    error:(NSError**)error {
  content::WebContents* contents = _owner.arc_webContents;
  auto* helper = contents
                     ? AutoPictureInPictureTabHelper::FromWebContents(contents)
                     : nullptr;
  if (!helper) {
    if (error) {
      *error = MediaError(contents ? @"Automatic Picture-in-Picture is off"
                                   : @"The web contents is closed");
    }
    return NO;
  }
  helper->OnTabActivatedChanged(notifyAutoPipTabActivationChanged);
  return YES;
}

#include "arc/gen/stubs/ArcWebContentsMediaSession.inc"

@end

// TODO(arc-alive): spec-questions.md Q55 (ignoring disablePictureInPicture
// and entering without user activation need a Blink change; the flags are
// kept but have no effect yet).
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcWebContents (EngineMediaPiP)

- (void)ignoreDisablePiPAttribute:(BOOL)ignoreDisablePiPAttribute {
  [self.mediaSession arc_setIgnoreDisablePiPAttribute:ignoreDisablePiPAttribute];
}

- (void)skipUserActivationForPiP:(BOOL)piP {
  [self.mediaSession arc_setSkipUserActivationForPiP:piP];
}

@end
#pragma clang diagnostic pop
