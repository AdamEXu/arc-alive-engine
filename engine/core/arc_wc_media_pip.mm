#import "arc/core/arc_wc_media.h"

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <array>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#import "arc/core/arc_internal.h"
#import "arc/core/arc_web_contents_internal.h"
#include "arc/core/arc_navigation_values.h"
#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "cc/layers/deadline_policy.h"
#include "chrome/browser/picture_in_picture/picture_in_picture_window_manager.h"
#import "arc/core/arc_br_browser.h"
#import "arc/core/arc_engine.h"
#include "components/viz/common/surfaces/surface_id.h"
#include "content/public/browser/context_factory.h"
#include "content/public/browser/overlay_window.h"
#include "content/public/browser/video_picture_in_picture_window_controller.h"
#include "content/public/browser/web_contents.h"
#include "third_party/blink/public/mojom/picture_in_picture_window_options/picture_in_picture_window_options.mojom.h"
#include "services/media_session/public/cpp/media_image.h"
#include "services/media_session/public/cpp/media_position.h"
#include "services/media_session/public/mojom/media_session.mojom.h"
#include "ui/accelerated_widget_mac/accelerated_widget_mac.h"
#include "ui/accelerated_widget_mac/display_ca_layer_tree.h"
#include "ui/compositor/compositor.h"
#include "ui/compositor/layer.h"
#include "ui/compositor/layer_surface.h"
#include "ui/compositor/recyclable_compositor_mac.h"
#include "ui/display/display.h"
#include "ui/display/screen.h"
#include "ui/gfx/ca_layer_params.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/geometry/size.h"
#include "ui/gfx/geometry/size_conversions.h"
#include "ui/gfx/geometry/size_f.h"
#include "ui/gfx/mac/coordinate_conversion.h"
#include "ui/gfx/native_ui_types.h"


// Defined in chromium-patches/0060 (video_overlay_window_views.cc).
void SetEmbedderVideoOverlayWindowFactory(
    std::unique_ptr<content::VideoOverlayWindow> (*factory)(
        content::VideoPictureInPictureWindowController*));

namespace {

constexpr CGFloat kDefaultPiPExtent = 400;

// runtime-observations.md 11.3: Arc's own PiP feature enum.
enum PiPFeature : NSUInteger {
  kFeatureCameraOn = 0,
  kFeatureHangUp = 1,
  kFeatureMicrophoneMuted = 2,
  kFeatureNextTrack = 3,
  kFeaturePlayPause = 4,
  kFeaturePreviousTrack = 5,
  kFeatureSkipAd = 6,
  kFeatureToggleCamera = 7,
  kFeatureToggleMicrophone = 8,
  kFeatureNextSlide = 9,
  kFeaturePreviousSlide = 10,
  kFeatureCount = 11,
};

constexpr NSInteger kBrowserTypePictureInPicture = 3;

}  // namespace

@interface EnginePiPVideoView : NSView
- (instancetype)initEngineWithWindow:(arc::EngineVideoOverlayWindow*)window;
@property(nonatomic, readonly) CALayer* engine_compositorLayer;
- (void)engine_detach;
@end

namespace arc {

// The overlay window Chromium's PiP controller drives, one per contents and
// reused for every PiP session (runtime-observations.md 11.3). Arc hosts the
// PiP window and draws every control itself, so this only owns the bare video
// surface (EnginePiPVideoView, handed to the app as
// -[ArcWebContentsMediaSessionPiPController videoView]) and turns the
// controller's calls into ArcWebContentsMediaSessionDelegate callbacks.
class EngineVideoOverlayWindow : public content::VideoOverlayWindow,
                                 public ui::AcceleratedWidgetMacNSView {
 public:
  explicit EngineVideoOverlayWindow(
      content::VideoPictureInPictureWindowController* controller)
      : controller_(controller) {
    ArcWebContents* owner =
        [ArcWebContents arc_wrapperForWebContents:controller->GetWebContents()];
    session_ = owner.mediaSession;
    view_ = [[EnginePiPVideoView alloc] initEngineWithWindow:this];
    display_tree_ =
        std::make_unique<ui::DisplayCALayerTree>(view_.engine_compositorLayer);
    compositor_ =
        std::make_unique<ui::RecyclableCompositorMac>(content::GetContextFactory());
    compositor_->widget()->SetNSView(this);
    compositor_->compositor()->SetBackgroundColor(SK_ColorBLACK);
    layer_ = ui::Layer::Create(ui::LAYER_SURFACE);
    layer_->AsSurface()->SetFallbackBackgroundColor(SkColors::kBlack);
    compositor_->compositor()->SetRootLayer(layer_.get());
    pip_controller_ =
        [[ArcWebContentsMediaSessionPiPController alloc] initArcWithWindow:this];
    [session_ arc_pipControllerCreated:pip_controller_];
  }

  EngineVideoOverlayWindow(const EngineVideoOverlayWindow&) = delete;
  EngineVideoOverlayWindow& operator=(const EngineVideoOverlayWindow&) = delete;

  ~EngineVideoOverlayWindow() override {
    [pip_controller_ arc_windowDestroyed];
    [session_ arc_pipControllerGone:pip_controller_];
    [view_ engine_detach];
    if (frame_sink_id_) {
      compositor_->compositor()->RemoveChildFrameSink(*frame_sink_id_);
    }
    compositor_->widget()->ResetNSView();
    compositor_->compositor()->SetRootLayer(nullptr);
    compositor_.reset();
    layer_.reset();
  }

  content::VideoPictureInPictureWindowController* controller() const {
    return controller_;
  }
  NSView* view() const { return view_; }

  // content::VideoOverlayWindow:
  bool IsActive() const override { return view_.window.isKeyWindow; }

  // Only reached when the contents is destroyed, after the owner is closed.
  void Close() override {
    bool was_visible = visible_;
    visible_ = false;
    UpdateCompositor();
    if (IsShuttingDown()) {
      return;
    }
    if (!close_sent_) {
      close_sent_ = true;
      [session_ arc_sendClosePiPNow];
    }
    if (was_visible) {
      [session_ arc_sendHidePiPNow];
    }
  }

  void ShowInactive() override {
    visible_ = true;
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContentsShowPiP:)]) {
        [d webContentsShowPiP:owner];
      }
    });
    UpdateCompositor();
  }

  void Hide() override {
    if (!visible_) {
      return;
    }
    visible_ = false;
    UpdateCompositor();
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContentsHidePiP:)]) {
        [d webContentsHidePiP:owner];
      }
    });
  }

  bool IsVisible() const override { return visible_; }

  gfx::Rect GetBounds() override {
    gfx::Rect window = WindowRect();
    if (!window.IsEmpty()) {
      return window;
    }
    return gfx::Rect(DefaultSize());
  }

  void UpdateNaturalSize(const gfx::Size& natural_size) override {
    natural_size_ = natural_size;
    CGSize size = CGSizeMake(natural_size.width(), natural_size.height());
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContents:
                                    pipVideoResolutionChanged:)]) {
        [d webContents:owner pipVideoResolutionChanged:size];
      }
    });
  }

  // VideoOverlayWindow::PlaybackState: 0 playing, 1 paused, 2 end of video.
  void SetPlaybackState(PlaybackState playback_state) override {
    if (playback_state_ == playback_state) {
      return;
    }
    playback_state_ = playback_state;
    NSUInteger state = static_cast<NSUInteger>(playback_state);
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContents:
                                    pipPlaybackStateChanged:)]) {
        [d webContents:owner pipPlaybackStateChanged:state];
      }
    });
  }

  void SetPlayPauseButtonVisibility(bool is_visible) override {
    SendFeature(kFeaturePlayPause, is_visible);
  }
  void SetSkipAdButtonVisibility(bool is_visible) override {
    SendFeature(kFeatureSkipAd, is_visible);
  }
  void SetNextTrackButtonVisibility(bool is_visible) override {
    SendFeature(kFeatureNextTrack, is_visible);
  }
  void SetPreviousTrackButtonVisibility(bool is_visible) override {
    SendFeature(kFeaturePreviousTrack, is_visible);
  }
  void SetHidePictureInPictureButtonVisibility(bool is_visible) override {}
  void SetToggleMicrophoneButtonVisibility(bool is_visible) override {
    SendFeature(kFeatureToggleMicrophone, is_visible);
  }
  void SetToggleCameraButtonVisibility(bool is_visible) override {
    SendFeature(kFeatureToggleCamera, is_visible);
  }
  void SetHangUpButtonVisibility(bool is_visible) override {
    SendFeature(kFeatureHangUp, is_visible);
  }
  void SetNextSlideButtonVisibility(bool is_visible) override {
    SendFeature(kFeatureNextSlide, is_visible);
  }
  void SetPreviousSlideButtonVisibility(bool is_visible) override {
    SendFeature(kFeaturePreviousSlide, is_visible);
  }
  void SetMicrophoneMuted(bool muted) override {
    SendFeature(kFeatureMicrophoneMuted, muted);
  }
  void SetCameraState(bool turned_on) override {
    SendFeature(kFeatureCameraOn, turned_on);
  }
  void SetMediaMuted(bool muted) override {}

  void SetMediaPosition(const media_session::MediaPosition& position) override {
    ArcMediaPosition* value =
        [[ArcMediaPosition alloc] initArcWithPosition:position];
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContents:
                                    pipMediaPositionChanged:)]) {
        [d webContents:owner pipMediaPositionChanged:value];
      }
    });
  }

  void SetSourceTitle(const std::u16string& source_title) override {
    NSString* title = base::SysUTF16ToNSString(source_title);
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContents:pipSourceTitleChanged:)]) {
        [d webContents:owner pipSourceTitleChanged:title];
      }
    });
  }

  void SetFaviconImages(
      const std::vector<media_session::MediaImage>& images) override {
    NSMutableArray<ArcMediaImage*>* list = [NSMutableArray array];
    for (const media_session::MediaImage& image : images) {
      [list addObject:[[ArcMediaImage alloc] initArcWithImage:image]];
    }
    NSArray* favicons = [list copy];
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContents:
                                    pipFaviconImagesChanged:)]) {
        [d webContents:owner pipFaviconImagesChanged:favicons];
      }
    });
  }

  void SetSurfaceId(const viz::SurfaceId& surface_id) override {
    if (frame_sink_id_) {
      compositor_->compositor()->RemoveChildFrameSink(*frame_sink_id_);
    }
    frame_sink_id_ = surface_id.frame_sink_id();
    compositor_->compositor()->AddChildFrameSink(*frame_sink_id_);
    layer_->AsSurface()->SetShowSurface(
        surface_id, ViewSize(), cc::DeadlinePolicy::UseDefaultDeadline(),
        /*stretch_content_to_fill_bounds=*/true);
  }

  void SetPlaybackControlsVisibility(bool is_visible) override {}
  void SetImmersiveVideoOptions(
      const content::ImmersiveOptions& options) override {}

  // ui::AcceleratedWidgetMacNSView:
  void AcceleratedWidgetCALayerParamsUpdated(
      gfx::CALayerParams ca_layer_params) override {
    display_tree_->UpdateCALayerTree(std::move(ca_layer_params));
  }

  // From EnginePiPVideoView.
  void ViewGeometryChanged() {
    UpdateCompositor();
  }

  void ViewAttachedToWindow() {
    UpdateCompositor();
    if (view_.window) {
      controller_->UpdateLayerBounds();
    }
  }

 private:
  using Callback = void (^)(ArcWebContents*,
                            id<ArcWebContentsMediaSessionDelegate>);

  void Send(Callback callback) { [session_ arc_emitToDelegate:callback]; }

  void SendFeature(PiPFeature feature, bool on_value) {
    auto& known = features_.at(feature);
    if (known.has_value() && *known == on_value) {
      return;
    }
    known = on_value;
    BOOL on = on_value;
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContents:
                                    pipFeatureStateChanged:turnedOn:)]) {
        [d webContents:owner pipFeatureStateChanged:feature turnedOn:on];
      }
    });
  }

  gfx::Size DefaultSize() const {
    if (natural_size_.IsEmpty()) {
      return gfx::Size(kDefaultPiPExtent, kDefaultPiPExtent * 9 / 16);
    }
    double scale = std::min(kDefaultPiPExtent / natural_size_.width(),
                            kDefaultPiPExtent / natural_size_.height());
    return gfx::ToRoundedSize(gfx::ScaleSize(gfx::SizeF(natural_size_), scale));
  }

  gfx::Rect WindowRect() const {
    NSWindow* window = view_.window;
    if (!window) {
      return gfx::Rect();
    }
    return gfx::ScreenRectFromNSRect(
        [window convertRectToScreen:window.contentLayoutRect]);
  }

  gfx::Size ViewSize() const {
    NSSize size = view_.bounds.size;
    if (size.width < 1 || size.height < 1) {
      return DefaultSize();
    }
    return gfx::Size(size.width, size.height);
  }

  void UpdateCompositor() {
    if (!compositor_) {
      return;
    }
    gfx::Size dip_size = ViewSize();
    layer_->SetBounds(gfx::Rect(dip_size));
    layer_->AsSurface()->SetSurfaceSize(dip_size);
    display::Display display =
        display::Screen::Get()->GetDisplayNearestView(gfx::NativeView(view_));
    float scale = view_.window ? view_.window.backingScaleFactor
                               : display.device_scale_factor();
    compositor_->UpdateSurface(
        gfx::ToRoundedSize(gfx::ScaleSize(gfx::SizeF(dip_size), scale)), scale,
        display.GetColorSpaces(), display.id(), display.display_frequency());
    bool shown = visible_ && view_.window;
    compositor_->compositor()->SetVisible(shown);
    if (shown) {
      compositor_->Unsuspend();
    } else {
      compositor_->Suspend();
    }
  }

  raw_ptr<content::VideoPictureInPictureWindowController> controller_;
  __weak ArcWebContentsMediaSession* session_;
  ArcWebContentsMediaSessionPiPController* __strong pip_controller_;
  EnginePiPVideoView* __strong view_;
  std::unique_ptr<ui::DisplayCALayerTree> display_tree_;
  std::unique_ptr<ui::RecyclableCompositorMac> compositor_;
  std::unique_ptr<ui::Layer> layer_;
  std::optional<viz::FrameSinkId> frame_sink_id_;
  gfx::Size natural_size_;
  std::optional<PlaybackState> playback_state_;
  std::array<std::optional<bool>, kFeatureCount> features_;
  bool visible_ = false;
  bool close_sent_ = false;
};

void InstallVideoOverlayWindowFactory() {
  static bool installed = false;
  if (installed) {
    return;
  }
  installed = true;
  SetEmbedderVideoOverlayWindowFactory(
      [](content::VideoPictureInPictureWindowController* controller)
          -> std::unique_ptr<content::VideoOverlayWindow> {
        return std::make_unique<EngineVideoOverlayWindow>(controller);
      });
}


void CloseDocumentPictureInPictureForOpener(ArcWebContents* opener) {
  content::WebContents* opener_contents = opener.arc_webContents;
  PictureInPictureWindowManager* manager =
      PictureInPictureWindowManager::GetInstance();
  if (!opener_contents || manager->GetWebContents() != opener_contents) {
    return;
  }
  content::WebContents* child = manager->GetChildWebContents();
  ArcWebContents* child_wrapper =
      child ? [ArcWebContents arc_wrapperForWebContents:child] : nil;
  ArcBrowser* browser = child_wrapper.arc_browser;
  if (browser) {
    [browser arc_closeNowNotifyingApplication:NO];
  }
}

content::WebContents* MediaAddDocumentPictureInPicture(
    ArcWebContents* opener,
    std::unique_ptr<content::WebContents> child) {
  content::WebContents* opener_contents = opener.arc_webContents;
  if (!opener_contents || !child ||
      opener.arc_browser.type == kBrowserTypePictureInPicture ||
      !PictureInPictureWindowManager::IsSupportedForDocumentPictureInPicture(
          opener_contents->GetLastCommittedURL())) {
    return nullptr;
  }
  id<ArcWebContentsUIDelegate> ui = opener.arc_uiDelegate;
  if (![ui respondsToSelector:@selector
          (webContents:didCreateNewWebContent:targetURL:disposition:)]) {
    return nullptr;
  }
  id<ArcWebContentsNavigationDelegate> navigation =
      opener.arc_navigationDelegate;
  if ([navigation respondsToSelector:@selector(webContents:
                                        decidePolicyForNavigationAction:)]) {
    NSURL* blank = [NSURL URLWithString:@"about:blank"];
    NSURL* referrer = opener.url;
    ArcNavigationAction* action = [[ArcNavigationAction alloc]
        initArcWithURL:blank
              referrer:referrer
        navigationType:arc::kArcNavigationTypeOther
           disposition:arc::kArcDispositionPictureInPicture];
    if ([navigation webContents:opener decidePolicyForNavigationAction:action] !=
        arc::kArcDispositionPictureInPicture) {
      return nullptr;
    }
  }
  const std::optional<blink::mojom::PictureInPictureWindowOptions>& options =
      child->GetPictureInPictureOptions();
  CGSize pip_size =
      options ? CGSizeMake(options->width, options->height) : CGSizeZero;
  ArcBrowserContext* context = opener.arc_context;
  ArcBrowser* browser =
      [[ArcBrowser alloc] initArcWithContext:context
                                        type:kBrowserTypePictureInPicture
                            windowIdentifier:NSUUID.UUID.UUIDString];
  [browser arc_setBrowserCreateParams:[[ArcBrowserCreateParams alloc]
                                          initArcWithInitialBounds:CGRectZero
                                            initialOriginSpecified:NO
                                                           pipSize:pip_size
                                                         userTitle:nil]];
  content::WebContents* raw = child.get();
  ArcWebContents* wrapper =
      [[ArcWebContents alloc] initArcWithWebContents:std::move(child)
                                             context:context
                                             browser:browser];
  [browser takeOwnershipOfWebContents:wrapper];
  PictureInPictureWindowManager::GetInstance()->EnterDocumentPictureInPicture(
      opener_contents, raw);
  if (PictureInPictureWindowManager::GetInstance()->GetChildWebContents() !=
      raw) {
    [wrapper arc_closeNotifyingDelegate];
    return nullptr;
  }
  [[ArcBrowserApplication arc_current] arc_addEngineCreatedBrowser:browser];
  [ui webContents:opener
      didCreateNewWebContent:wrapper
                   targetURL:[NSURL URLWithString:@"about:blank"]
                 disposition:arc::kArcDispositionPictureInPicture];
  return raw;
}

}  // namespace arc

@implementation EnginePiPVideoView {
  raw_ptr<arc::EngineVideoOverlayWindow> _window;
  CALayer* _compositorLayer;
  NSView* _compositorView;
}

- (instancetype)initEngineWithWindow:(arc::EngineVideoOverlayWindow*)window {
  if ((self = [super initWithFrame:NSZeroRect])) {
    _window = window;
    self.wantsLayer = YES;
    self.layer.backgroundColor = NSColor.blackColor.CGColor;
    _compositorView = [[NSView alloc] initWithFrame:self.bounds];
    _compositorView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _compositorLayer = [CALayer layer];
    _compositorView.layer = _compositorLayer;
    _compositorView.wantsLayer = YES;
    [self addSubview:_compositorView];
  }
  return self;
}

- (CALayer*)engine_compositorLayer {
  return _compositorLayer;
}

- (void)engine_detach {
  _window = nullptr;
}

- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  if (_window) {
    _window->ViewGeometryChanged();
  }
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (_window) {
    _window->ViewAttachedToWindow();
  }
}

- (void)viewDidChangeBackingProperties {
  [super viewDidChangeBackingProperties];
  if (_window) {
    _window->ViewGeometryChanged();
  }
}

@end

@implementation ArcWebContentsMediaSessionPiPController {
  raw_ptr<arc::EngineVideoOverlayWindow> _window;
  NSView* _videoView;
}

- (instancetype)initArcWithWindow:(arc::EngineVideoOverlayWindow*)window {
  if ((self = [super init])) {
    _window = window;
    _videoView = window->view();
  }
  return self;
}

- (void)arc_windowDestroyed {
  _window = nullptr;
}

- (void)arc_closeNow {
  if (_window) {
    _window->Close();
  }
}

// In the web contents' coordinates (DIP, top-left origin), as Chromium
// reports the video element's bounds when PiP starts.
- (CGRect)sourceElementBounds {
  if (!_window) {
    return CGRectZero;
  }
  const gfx::Rect& bounds = _window->controller()->GetSourceBounds();
  return CGRectMake(bounds.x(), bounds.y(), bounds.width(), bounds.height());
}

- (id)videoView {
  return _videoView;
}

#include "arc/gen/stubs/ArcWebContentsMediaSessionPiPController.inc"

@end
