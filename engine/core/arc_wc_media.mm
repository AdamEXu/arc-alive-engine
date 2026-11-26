#import "arc/core/arc_wc_media.h"

#include <algorithm>
#include <cmath>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#import "arc/core/arc_web_contents_internal.h"
#include "base/callback_list.h"
#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"
#include "base/task/sequenced_task_runner.h"
#include "base/functional/callback_helpers.h"
#include "base/strings/stringprintf.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/time/time.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/browser/media/webrtc/media_stream_capture_indicator.h"
#include "chrome/browser/picture_in_picture/auto_picture_in_picture_tab_helper.h"
#include "chrome/browser/picture_in_picture/picture_in_picture_window_manager.h"
#include "chrome/browser/ui/recently_audible_helper.h"
#include "chrome/browser/vr/vr_tab_helper.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "base/barrier_callback.h"
#include "base/values.h"
#include "content/public/browser/media_session.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/peer_connection_tracker_host_observer.h"
#include "content/public/browser/web_contents_capability_type.h"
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
#include "url/gurl.h"
#import "arc/core/arc_engine.h"

namespace content {
// Defined in chromium-patches/0061 (media_session_impl.cc).
void SetEmbedderMediaSessionVolumeMultiplier(WebContents* web_contents,
                                             double multiplier);
}  // namespace content

using media_session::mojom::MediaSessionAction;
using media_session::mojom::MediaSessionInfoPtr;
using SuspendType = media_session::mojom::MediaSession::SuspendType;

namespace {

// runtime-observations.md 10.8: mojom MediaSessionInfo::SessionState,
// CameraState and MicrophoneState numbers.
constexpr NSUInteger kSessionStateInactive = 3;
constexpr NSUInteger kCameraUnknown = 0;
constexpr NSUInteger kMicrophoneUnknown = 0;

// runtime-observations.md 11.3: Arc's tab traits, Chromium's TabAlert list
// shifted by one.
enum TabTrait : NSUInteger {
  kTraitMediaRecording = 1,
  kTraitTabCapturing = 2,
  kTraitAudioPlaying = 3,
  kTraitAudioMuting = 4,
  kTraitBluetoothConnected = 5,
  kTraitBluetoothScanActive = 6,
  kTraitUsbConnected = 7,
  kTraitHidConnected = 8,
  kTraitSerialConnected = 9,
  kTraitPipPlaying = 10,
  kTraitDesktopCapturing = 11,
  kTraitVrPresenting = 12,
  kTraitWebRtcConnected = 13,
};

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
- (void)arc_setTabTraits:(NSMutableIndexSet*)traits;
@end

namespace arc {

class EngineMediaSessionObserver
    : public content::WebContentsObserver,
      public media_session::mojom::MediaSessionObserver,
      public MediaStreamCaptureIndicator::Observer,
      public vr::VrTabHelper::Observer,
      public content::PeerConnectionTrackerHostObserver {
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
    vr_helper_ = vr::VrTabHelper::FromWebContents(web_contents);
    if (vr_helper_) {
      vr_helper_->AddObserver(this);
    }
    UpdateTabTraits();
  }
  EngineMediaSessionObserver(const EngineMediaSessionObserver&) = delete;
  EngineMediaSessionObserver& operator=(const EngineMediaSessionObserver&) =
      delete;
  ~EngineMediaSessionObserver() override { StopObservingHelpers(); }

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
    StopObservingHelpers();
  }

  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame() && handle->HasCommitted() &&
        !handle->IsSameDocument()) {
      base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
          FROM_HERE,
          base::BindOnce(&EngineMediaSessionObserver::UpdateTabTraits,
                         weak_factory_.GetWeakPtr()));
    }
  }
  void OnAudioStateChanged(bool audible) override { UpdateTabTraits(); }
  void DidUpdateAudioMutingState(bool muted) override { UpdateTabTraits(); }
  void MediaPictureInPictureChanged(bool is_picture_in_picture) override {
    UpdateTabTraits();
  }
  void OnCapabilityTypesChanged(content::WebContentsCapabilityType type,
                                bool used) override {
    UpdateTabTraits();
  }
  void OnIsContentDisplayedInHeadsetChanged(bool state) override {
    UpdateTabTraits();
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
    CaptureChanged(contents);
  }
  void OnIsCapturingAudioChanged(content::WebContents* contents,
                                 bool capturing) override {
    CaptureChanged(contents);
  }
  void OnIsBeingMirroredChanged(content::WebContents* contents,
                                bool mirrored) override {
    CaptureChanged(contents);
  }
  void OnIsCapturingTabChanged(content::WebContents* contents,
                               bool capturing) override {
    CaptureChanged(contents);
  }
  void OnIsCapturingWindowChanged(content::WebContents* contents,
                                  bool capturing) override {
    CaptureChanged(contents);
  }
  void OnIsCapturingDisplayChanged(content::WebContents* contents,
                                   bool capturing) override {
    CaptureChanged(contents);
  }

  // runtime-observations.md 13.6 (Q127): 13 while a peer connection of the
  // tab is connected, as content's peer connection tracking reports it.
  void OnPeerConnectionUpdated(content::GlobalRenderFrameHostId frame_id,
                               int lid,
                               const std::string& type,
                               const std::string& value) override {
    if (!IsOwnFrame(frame_id)) {
      return;
    }
    bool connected;
    if (type == "onconnectionstatechange") {
      // Blink sends the state as a JSON string, quotes included.
      connected = value == "\"connected\"" || value == "connected";
    } else if (type == "close") {
      connected = false;
    } else {
      return;
    }
    SetConnected(frame_id, lid, connected);
  }
  void OnPeerConnectionRemoved(content::GlobalRenderFrameHostId frame_id,
                               int lid) override {
    SetConnected(frame_id, lid, false);
  }
  void RenderFrameDeleted(content::RenderFrameHost* rfh) override {
    content::GlobalRenderFrameHostId frame_id = rfh->GetGlobalId();
    size_t before = connected_.size();
    std::erase_if(connected_,
                  [&](const auto& key) { return key.first == frame_id; });
    if (connected_.size() != before) {
      UpdateTabTraits();
    }
  }

  void UpdateTabTraits() {
    content::WebContents* contents = web_contents();
    if (!contents) {
      return;
    }
    NSMutableIndexSet* traits = [NSMutableIndexSet indexSet];
    if (indicator_) {
      if (indicator_->IsCapturingUserMedia(contents)) {
        [traits addIndex:kTraitMediaRecording];
      }
      if (indicator_->IsBeingMirrored(contents)) {
        [traits addIndex:kTraitTabCapturing];
      }
      if (indicator_->IsCapturingWindow(contents) ||
          indicator_->IsCapturingDisplay(contents)) {
        [traits addIndex:kTraitDesktopCapturing];
      }
    }
    // Chrome's tab helpers are attached after this observer is created.
    auto* audible_helper = RecentlyAudibleHelper::FromWebContents(contents);
    if (audible_helper && !audible_subscribed_) {
      audible_subscribed_ = true;
      audible_subscription_ =
          audible_helper->RegisterRecentlyAudibleChangedCallback(
              base::BindRepeating(&EngineMediaSessionObserver::OnRecentlyAudible,
                                  base::Unretained(this)));
    }
    bool audible = audible_helper ? audible_helper->WasRecentlyAudible()
                                  : contents->IsCurrentlyAudible();
    if (audible) {
      [traits addIndex:kTraitAudioPlaying];
      if (contents->IsAudioMuted()) {
        [traits addIndex:kTraitAudioMuting];
      }
    }
    using Capability = content::WebContentsCapabilityType;
    const std::pair<Capability, NSUInteger> capabilities[] = {
        {Capability::kBluetoothConnected, kTraitBluetoothConnected},
        {Capability::kBluetoothScanning, kTraitBluetoothScanActive},
        {Capability::kUSB, kTraitUsbConnected},
        {Capability::kHID, kTraitHidConnected},
        {Capability::kSerial, kTraitSerialConnected},
    };
    for (const auto& [capability, trait] : capabilities) {
      if (contents->IsCapabilityActive(capability)) {
        [traits addIndex:trait];
      }
    }
    if (contents->HasPictureInPictureVideo() ||
        contents->HasPictureInPictureDocument()) {
      [traits addIndex:kTraitPipPlaying];
    }
    if (vr::VrTabHelper::IsContentDisplayedInHeadset(contents)) {
      [traits addIndex:kTraitVrPresenting];
    }
    if (!connected_.empty()) {
      [traits addIndex:kTraitWebRtcConnected];
    }
    [owner_ arc_setTabTraits:traits];
  }

 private:
  void CaptureChanged(content::WebContents* contents) {
    if (contents == web_contents()) {
      UpdateTabTraits();
    }
  }

  void OnRecentlyAudible(bool audible) { UpdateTabTraits(); }

  bool IsOwnFrame(content::GlobalRenderFrameHostId frame_id) const {
    content::RenderFrameHost* rfh = content::RenderFrameHost::FromID(frame_id);
    return rfh && content::WebContents::FromRenderFrameHost(rfh) ==
                      web_contents();
  }

  void SetConnected(content::GlobalRenderFrameHostId frame_id,
                    int lid,
                    bool connected) {
    bool changed = connected ? connected_.insert({frame_id, lid}).second
                             : connected_.erase({frame_id, lid}) > 0;
    if (changed) {
      UpdateTabTraits();
    }
  }

  void StopObservingHelpers() {
    if (indicator_) {
      indicator_->RemoveObserver(this);
      indicator_ = nullptr;
    }
    // The helper belongs to the engine tab (arc_embedder_tab.mm), which is
    // destroyed before the contents.
    if (vr_helper_ &&
        vr_helper_ == vr::VrTabHelper::FromWebContents(web_contents())) {
      vr_helper_->RemoveObserver(this);
    }
    vr_helper_ = nullptr;
    audible_subscription_ = {};
  }

  MediaSnapshot Current() const {
    MediaSnapshot snapshot;
    if (info_) {
      snapshot.state = std::min<NSUInteger>(
          static_cast<NSUInteger>(info_->state), kSessionStateInactive);
      snapshot.camera = static_cast<NSUInteger>(info_->camera_state);
      snapshot.microphone = static_cast<NSUInteger>(info_->microphone_state);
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
  raw_ptr<vr::VrTabHelper> vr_helper_ = nullptr;
  base::CallbackListSubscription audible_subscription_;
  bool audible_subscribed_ = false;
  std::set<std::pair<content::GlobalRenderFrameHostId, int>> connected_;
  mojo::Receiver<media_session::mojom::MediaSessionObserver> receiver_{this};
  MediaSessionInfoPtr info_;
  std::vector<MediaSessionAction> actions_;
  std::optional<media_session::MediaPosition> position_;
  MediaSnapshot sent_;
  bool has_sent_ = false;
  int snapshot_process_id_ = -1;
  base::WeakPtrFactory<EngineMediaSessionObserver> weak_factory_{this};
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
  BOOL _pipDestroyNotified;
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

- (void)arc_setTabTraits:(NSMutableIndexSet*)traits {
  ArcWebContents* owner = _owner;
  if (!owner || owner.arc_isClosed ||
      [owner.tabTraits isEqualToIndexSet:traits]) {
    return;
  }
  owner.tabTraits = traits;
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

- (void)arc_sendClosePiPNow {
  ArcWebContents* owner = _owner;
  id<ArcWebContentsMediaSessionDelegate> delegate = _delegate;
  if (owner && [delegate respondsToSelector:@selector(webContentsClosePiP:)]) {
    [delegate webContentsClosePiP:owner];
  }
}

- (void)arc_sendHidePiPNow {
  ArcWebContents* owner = _owner;
  id<ArcWebContentsMediaSessionDelegate> delegate = _delegate;
  if (owner && [delegate respondsToSelector:@selector(webContentsHidePiP:)]) {
    [delegate webContentsHidePiP:owner];
  }
}

- (void)arc_closePiPForBrowserClose {
  if (!_pipController) {
    return;
  }
  [_pipController arc_closeNow];
  [self arc_sendPiPControllerDestroyedNow];
}

- (void)arc_sendPiPControllerDestroyedNow {
  if (_pipDestroyNotified) {
    return;
  }
  _pipDestroyNotified = YES;
  ArcWebContents* owner = _owner;
  id<ArcWebContentsMediaSessionDelegate> delegate = _delegate;
  if (owner && [delegate respondsToSelector:@selector(webContentsPiPControllerDestroyed:)]) {
    [delegate webContentsPiPControllerDestroyed:owner];
  }
}

- (void)arc_emitClosePiP {
  [self arc_emitToDelegate:^(ArcWebContents* owner,
                             id<ArcWebContentsMediaSessionDelegate> delegate) {
    if ([delegate respondsToSelector:@selector(webContentsClosePiP:)]) {
      [delegate webContentsClosePiP:owner];
    }
  }];
}

- (void)arc_emitHidePiP {
  [self arc_emitToDelegate:^(ArcWebContents* owner,
                             id<ArcWebContentsMediaSessionDelegate> delegate) {
    if ([delegate respondsToSelector:@selector(webContentsHidePiP:)]) {
      [delegate webContentsHidePiP:owner];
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

- (BOOL)setVolume:(double)volume error:(NSError**)error {
  content::WebContents* contents = _owner.arc_webContents;
  if (!contents) {
    if (error) {
      *error = MediaError(@"The web contents is closed");
    }
    return NO;
  }
  double clamped = std::isfinite(volume) ? std::clamp(volume, 0.0, 1.0) : 1.0;
  content::SetEmbedderMediaSessionVolumeMultiplier(contents, clamped);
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

// runtime-observations.md 11.3: the MediaAudioVideoState of each player.
- (id)getMediaContentTypes:(NSError**)mediaContentTypes {
  NSMutableIndexSet* types = [NSMutableIndexSet indexSet];
  const MediaSessionInfoPtr* info = _observer ? &_observer->info() : nullptr;
  if (info && *info && (*info)->audio_video_states) {
    for (auto state : *(*info)->audio_video_states) {
      if (state != media_session::mojom::MediaAudioVideoState::
                       kDeprecatedUnknown) {
        [types addIndex:static_cast<NSUInteger>(state)];
      }
    }
  }
  return [types copy];
}

// A page's own enterpictureinpicture handler decides for itself; otherwise
// the engine enters PiP for the page's player, which Chromium does without
// looking at disablePictureInPicture, so the attribute is checked first.
// Blink exits PiP right after entry for such a video, so
// ignoreDisablePiPAttribute: YES refuses up front as NO does rather than
// flash a window (runtime-observations.md 12.5, Q96). skipUserActivationForPiP:
// is stored without effect: engine-initiated entry needs no activation (Q95).
- (BOOL)requestPictureInPicture:(NSError**)picture {
  content::MediaSession* session = [self arc_sessionForControl:picture];
  if (!session) {
    return NO;
  }
  std::vector<MediaSessionAction> actions =
      session->GetMediaSessionActionsSync();
  bool routed = std::find(actions.begin(), actions.end(),
                          MediaSessionAction::kEnterPictureInPicture) !=
                actions.end();
  content::WebContents* contents = _owner.arc_webContents;
  if (routed || !contents) {
    session->EnterPictureInPicture();
    return YES;
  }
  std::vector<content::RenderFrameHost*> frames;
  contents->ForEachRenderFrameHost([&frames](content::RenderFrameHost* rfh) {
    if (rfh->IsRenderFrameLive() && rfh->IsActive()) {
      frames.push_back(rfh);
    }
  });
  __weak ArcWebContentsMediaSession* weakSelf = self;
  auto barrier = base::BarrierCallback<base::Value>(
      frames.size(), base::BindOnce(^(std::vector<base::Value> results) {
        bool allowed = false;
        bool disabled = false;
        for (const base::Value& result : results) {
          if (result.is_bool()) {
            (result.GetBool() ? disabled : allowed) = true;
          }
        }
        ArcWebContentsMediaSession* strongSelf = weakSelf;
        content::WebContents* current = strongSelf.owner.arc_webContents;
        content::MediaSession* target =
            current ? content::MediaSession::GetIfExists(current) : nullptr;
        if (target && (allowed || !disabled)) {
          target->EnterPictureInPicture();
        }
      }));
  const std::u16string script =
      u"(() => { const v = [...document.querySelectorAll('video')]"
      u".filter(e => e.readyState > 0);"
      u" return v.length ? v.every(e => e.disablePictureInPicture) : null; })()";
  for (content::RenderFrameHost* rfh : frames) {
    rfh->ExecuteJavaScriptInIsolatedWorld(script, barrier,
                                          ISOLATED_WORLD_ID_CHROME_INTERNAL);
  }
  return YES;
}

// runtime-observations.md 11.3: the BOOL pauses the video when leaving.
- (BOOL)exitPictureInPicture:(BOOL)picture error:(NSError**)error {
  content::WebContents* contents = _owner.arc_webContents;
  if (!contents || !contents->HasPictureInPictureVideo()) {
    if (error) {
      *error = MediaError(contents ? @"The page is not in Picture-in-Picture"
                                   : @"The web contents is closed");
    }
    return NO;
  }
  [self arc_emitClosePiP];
  content::PictureInPictureWindowController::
      GetOrCreateVideoPictureInPictureController(contents)
          ->Close(picture);
  [self arc_emitHidePiP];
  return YES;
}

// runtime-observations.md 11.3: the app owns auto-PiP; Chromium's tab helper
// runs only when the app's defaults select it (useChromiumAutoPiP, or
// useChromiumAutoPiPForGMeetOnly for Google Meet).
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
  NSUserDefaults* defaults = arc::AppUserDefaults();
  bool chromium_auto_pip = [defaults boolForKey:@"useChromiumAutoPiP"];
  if (!chromium_auto_pip &&
      [defaults boolForKey:@"useChromiumAutoPiPForGMeetOnly"]) {
    chromium_auto_pip =
        contents->GetLastCommittedURL().host() == "meet.google.com";
  }
  if (!chromium_auto_pip) {
    return YES;
  }
  helper->OnTabActivatedChanged(notifyAutoPipTabActivationChanged);
  return YES;
}

#include "arc/gen/stubs/ArcWebContentsMediaSession.inc"

@end

// runtime-observations.md 11.3: both flags apply to engine-initiated entry
// (requestPictureInPicture:) only, never to page calls.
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
