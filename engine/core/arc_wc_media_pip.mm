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
#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "cc/layers/deadline_policy.h"
#include "chrome/browser/picture_in_picture/auto_picture_in_picture_tab_helper.h"
#include "components/viz/common/surfaces/surface_id.h"
#include "content/public/browser/context_factory.h"
#include "content/public/browser/overlay_window.h"
#include "content/public/browser/video_picture_in_picture_window_controller.h"
#include "content/public/browser/web_contents.h"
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

using media_session::mojom::MediaSessionAction;

// Defined in chromium-patches/0060 (video_overlay_window_views.cc).
void SetEmbedderVideoOverlayWindowFactory(
    std::unique_ptr<content::VideoOverlayWindow> (*factory)(
        content::VideoPictureInPictureWindowController*));

namespace {

constexpr CGFloat kDefaultPiPExtent = 400;

enum class PiPButton { kBackToTab, kClose, kSettings };

}  // namespace

@interface EnginePiPVideoView : NSView
- (instancetype)initEngineWithWindow:(arc::EngineVideoOverlayWindow*)window;
@property(nonatomic, readonly) CALayer* engine_compositorLayer;
- (void)engine_detach;
- (void)engine_setSettingsButtonVisible:(BOOL)visible;
@end

namespace arc {

// The overlay window Chromium's PiP controller drives. Arc hosts the PiP
// window itself, so this only owns the video surface (EnginePiPVideoView,
// handed to the app as -[ArcWebContentsMediaSessionPiPController videoView])
// and turns the controller's calls into ArcWebContentsMediaSessionDelegate
// callbacks.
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
    SendClose();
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

  void Close() override {
    visible_ = false;
    SendClose();
  }

  void ShowInactive() override {
    visible_ = true;
    close_sent_ = false;
    content::WebContents* contents = controller_->GetWebContents();
    auto* auto_pip =
        contents ? AutoPictureInPictureTabHelper::FromWebContents(contents)
                 : nullptr;
    [view_ engine_setSettingsButtonVisible:auto_pip &&
                                           auto_pip->IsInAutoPictureInPicture()];
    UpdateCompositor();
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContentsShowPiP:)]) {
        [d webContentsShowPiP:owner];
      }
    });
  }

  // Chromium hides the window only when the PiP session ends
  // (VideoPictureInPictureWindowController::Close), so the window is then
  // destroyed too and the next session gets a new controller. Destruction is
  // posted: Close() still has to finish the session with its own
  // should_pause_video.
  // TODO(arc-alive): spec-questions.md Q54 (when stock sends
  // webContentsHidePiP: rather than webContentsClosePiP:).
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
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&EngineVideoOverlayWindow::DestroyIfHidden,
                                  weak_factory_.GetWeakPtr()));
  }

  bool IsVisible() const override { return visible_; }

  gfx::Rect GetBounds() override {
    NSWindow* window = view_.window;
    if (window && !NSIsEmptyRect(view_.bounds)) {
      NSRect in_window = [view_ convertRect:view_.bounds toView:nil];
      return gfx::ScreenRectFromNSRect([window convertRectToScreen:in_window]);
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

  // TODO(arc-alive): spec-questions.md Q54 (numbering of
  // pipFeatureStateChanged:; the MediaSessionAction of the control whose
  // availability changed is sent, turnedOn = available).
  void SetPlayPauseButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kPlay, is_visible);
  }
  void SetSkipAdButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kSkipAd, is_visible);
  }
  void SetNextTrackButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kNextTrack, is_visible);
  }
  void SetPreviousTrackButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kPreviousTrack, is_visible);
  }
  void SetHidePictureInPictureButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kExitPictureInPicture, is_visible);
  }
  void SetToggleMicrophoneButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kToggleMicrophone, is_visible);
  }
  void SetToggleCameraButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kToggleCamera, is_visible);
  }
  void SetHangUpButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kHangUp, is_visible);
  }
  void SetNextSlideButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kNextSlide, is_visible);
  }
  void SetPreviousSlideButtonVisibility(bool is_visible) override {
    SendFeature(MediaSessionAction::kPreviousSlide, is_visible);
  }
  void SetMicrophoneMuted(bool muted) override {}
  void SetCameraState(bool turned_on) override {}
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
    controller_->UpdateLayerBounds();
  }

  void ButtonClicked(PiPButton button) {
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      switch (button) {
        case PiPButton::kBackToTab:
          if ([d respondsToSelector:@selector
                 (webContentsDidClickPipBackToTabButton:)]) {
            [d webContentsDidClickPipBackToTabButton:owner];
          }
          break;
        case PiPButton::kClose:
          if ([d respondsToSelector:@selector
                 (webContentsDidClickPipCloseButton:)]) {
            [d webContentsDidClickPipCloseButton:owner];
          }
          break;
        case PiPButton::kSettings:
          if ([d respondsToSelector:@selector
                 (webContentsDidClickPipSettingsButton:)]) {
            [d webContentsDidClickPipSettingsButton:owner];
          }
          break;
      }
    });
  }

 private:
  using Callback = void (^)(ArcWebContents*,
                            id<ArcWebContentsMediaSessionDelegate>);

  void Send(Callback callback) { [session_ arc_emitToDelegate:callback]; }

  void SendFeature(MediaSessionAction action, bool available) {
    auto& known = features_.at(static_cast<size_t>(action));
    if (known.has_value() && *known == available) {
      return;
    }
    known = available;
    NSUInteger feature = static_cast<NSUInteger>(action);
    BOOL on = available;
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContents:
                                    pipFeatureStateChanged:turnedOn:)]) {
        [d webContents:owner pipFeatureStateChanged:feature turnedOn:on];
      }
    });
  }

  void SendClose() {
    if (close_sent_) {
      return;
    }
    close_sent_ = true;
    Send(^(ArcWebContents* owner, id<ArcWebContentsMediaSessionDelegate> d) {
      if ([d respondsToSelector:@selector(webContentsClosePiP:)]) {
        [d webContentsClosePiP:owner];
      }
    });
  }

  // Deletes `this` (the controller owns the window).
  void DestroyIfHidden() {
    if (!visible_) {
      controller_->OnWindowDestroyed(/*should_pause_video=*/false);
    }
  }

  gfx::Size DefaultSize() const {
    if (natural_size_.IsEmpty()) {
      return gfx::Size(kDefaultPiPExtent, kDefaultPiPExtent * 9 / 16);
    }
    double scale = std::min(kDefaultPiPExtent / natural_size_.width(),
                            kDefaultPiPExtent / natural_size_.height());
    return gfx::ToRoundedSize(gfx::ScaleSize(gfx::SizeF(natural_size_), scale));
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
  std::array<std::optional<bool>,
             static_cast<size_t>(MediaSessionAction::kMaxValue) + 1>
      features_;
  bool visible_ = false;
  bool close_sent_ = false;
  base::WeakPtrFactory<EngineVideoOverlayWindow> weak_factory_{this};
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

}  // namespace arc

@implementation EnginePiPVideoView {
  raw_ptr<arc::EngineVideoOverlayWindow> _window;
  CALayer* _compositorLayer;
  NSView* _compositorView;
  NSStackView* _buttons;
  NSButton* _settingsButton;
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

    NSButton* back = [self engine_buttonWithSymbol:@"pip.exit"
                                             label:@"Back to tab"
                                               tag:PiPButton::kBackToTab];
    _settingsButton = [self engine_buttonWithSymbol:@"gearshape"
                                              label:@"Settings"
                                                tag:PiPButton::kSettings];
    _settingsButton.hidden = YES;
    NSButton* close = [self engine_buttonWithSymbol:@"xmark"
                                              label:@"Close"
                                                tag:PiPButton::kClose];
    _buttons = [NSStackView stackViewWithViews:@[ back, _settingsButton, close ]];
    _buttons.spacing = 6;
    _buttons.hidden = YES;
    _buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_buttons];
    [NSLayoutConstraint activateConstraints:@[
      [_buttons.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
      [_buttons.trailingAnchor constraintEqualToAnchor:self.trailingAnchor
                                              constant:-8],
    ]];
    [self addTrackingArea:[[NSTrackingArea alloc]
                              initWithRect:NSZeroRect
                                   options:NSTrackingMouseEnteredAndExited |
                                           NSTrackingActiveAlways |
                                           NSTrackingInVisibleRect
                                     owner:self
                                  userInfo:nil]];
  }
  return self;
}

- (NSButton*)engine_buttonWithSymbol:(NSString*)symbol
                               label:(NSString*)label
                                 tag:(PiPButton)tag {
  NSImage* image = [NSImage imageWithSystemSymbolName:symbol
                             accessibilityDescription:label];
  NSButton* button = [NSButton buttonWithImage:image
                                        target:self
                                        action:@selector(engine_buttonClicked:)];
  button.bezelStyle = NSBezelStyleCircular;
  button.contentTintColor = NSColor.whiteColor;
  button.toolTip = label;
  button.tag = static_cast<NSInteger>(tag);
  return button;
}

- (CALayer*)engine_compositorLayer {
  return _compositorLayer;
}

- (void)engine_detach {
  _window = nullptr;
}

- (void)engine_setSettingsButtonVisible:(BOOL)visible {
  _settingsButton.hidden = !visible;
}

- (void)engine_buttonClicked:(NSButton*)sender {
  if (_window) {
    _window->ButtonClicked(static_cast<PiPButton>(sender.tag));
  }
}

- (void)mouseEntered:(NSEvent*)event {
  _buttons.hidden = NO;
}

- (void)mouseExited:(NSEvent*)event {
  _buttons.hidden = YES;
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
    _window->ViewGeometryChanged();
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
