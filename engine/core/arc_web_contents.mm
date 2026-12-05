#import "arc/api/ArcCore.h"

#import <objc/message.h>

#include <algorithm>
#include <cmath>
#include <memory>
#include <string>

#import "arc/core/arc_app_misc.h"
#import "arc/core/arc_embedder_tab.h"
#import "arc/core/arc_engine.h"
#import "arc/core/arc_br_browser.h"
#import "arc/core/arc_ext_windows.h"
#import "arc/core/arc_extensions.h"
#import "arc/core/arc_internal.h"
#include "arc/core/arc_navigation_values.h"
#include "arc/core/arc_wc_context_menu.h"
#import "arc/core/arc_wc_page_events.h"
#import "arc/core/arc_stub_support.h"
#import "arc/core/arc_web_contents_dialogs.h"
#import "arc/core/arc_web_contents_internal.h"
#import "arc/core/arc_wc_media.h"
#include "arc/core/arc_url_alias.h"
#import "arc/core/arc_effects.h"
#import "arc/core/arc_wc_keys.h"
#import "arc/core/arc_wc_misc.h"
#import "arc/core/arc_wc_translate.h"
#include "base/json/json_writer.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/raw_ref.h"
#include "base/memory/weak_ptr.h"
#include "base/process/kill.h"
#include "base/scoped_observation.h"
#include "base/time/time.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "components/favicon/content/content_favicon_driver.h"
#include "components/favicon/core/favicon_driver_observer.h"
#include "components/find_in_page/find_result_observer.h"
#include "components/find_in_page/find_tab_helper.h"
#include "components/find_in_page/find_types.h"
#include "components/download/content/public/all_download_item_notifier.h"
#include "components/download/public/common/download_item.h"
#include "components/security_state/content/content_utils.h"
#include "components/security_state/core/security_state.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/file_select_helper.h"
#include "content/public/browser/file_select_listener.h"
#include "chrome/browser/translate/chrome_translate_client.h"
#include "components/translate/core/browser/language_state.h"
#include "components/translate/core/browser/translate_download_manager.h"
#include "components/translate/core/browser/translate_driver.h"
#include "components/translate/core/browser/translate_manager.h"
#include "components/translate/core/browser/translate_prefs.h"
#include "components/language_detection/core/constants.h"
#include "components/translate/core/common/language_detection_details.h"
#include "components/zoom/zoom_controller.h"
#include "ui/base/l10n/l10n_util.h"
#include "ui/base/models/menu_model.h"
#include "components/zoom/zoom_observer.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/download_item_utils.h"
#include "content/public/browser/download_manager.h"
#include "content/public/browser/focused_node_details.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/navigation_throttle.h"
#include "content/public/browser/navigation_throttle_registry.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/render_widget_host_observer.h"
#include "base/scoped_multi_source_observation.h"
#include "third_party/blink/public/common/input/web_keyboard_event.h"
#include "third_party/blink/public/common/input/web_mouse_event.h"
#include "third_party/blink/public/mojom/input/input_event_result.mojom-shared.h"
#include "third_party/blink/public/mojom/input/pointer_lock_result.mojom-shared.h"
#include "ui/events/keycodes/dom/dom_key.h"
#include "ui/events/keycodes/dom/keycode_converter.h"
#include "ui/events/keycodes/keyboard_codes.h"
#include "base/values.h"
#include "content/public/common/isolated_world_ids.h"
#include "third_party/blink/public/common/context_menu_data/edit_flags.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "third_party/blink/public/mojom/loader/referrer.mojom.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "third_party/blink/public/common/web_preferences/web_preferences.h"
#include "third_party/blink/public/mojom/autoplay/autoplay.mojom.h"
#include "third_party/blink/public/mojom/frame/fullscreen.mojom.h"
#include "third_party/blink/public/mojom/window_features/window_features.mojom.h"
#include "ui/base/window_open_disposition.h"
#include "ui/gfx/image/image.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/history/history_tab_helper.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/prefs/prefs_tab_helper.h"
#include "components/sessions/content/session_tab_helper.h"
#include "components/sessions/core/session_id.h"
#include "content/public/browser/keyboard_event_processing_result.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_handle.h"
#include "components/viz/common/frame_sinks/copy_output_result.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/reload_type.h"
#include "content/public/browser/visibility.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/common/url_constants.h"
#include "net/base/apple/url_conversions.h"
#include "net/base/net_errors.h"
#include "net/http/http_response_headers.h"
#include "skia/ext/skia_utils_mac.h"
#include "third_party/skia/include/core/SkColor.h"
#include "components/pdf/browser/pdf_document_helper.h"
#include "ui/accessibility/ax_tree_id.h"
#include "ui/base/page_transition_types.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/geometry/size.h"
#include "ui/gfx/native_ui_types.h"
#include "url/gurl.h"
#include "url/origin.h"

@class ArcWebContents;

// Container returned by -[ArcWebContents nativeView]; the content view fills
// it so the host can move or resize it freely. Content's own view derives the
// page visibility from its window and hidden state.
@interface ArcWebContents ()
- (void)arc_focusPage;
@end

@interface WebContentsHostView : NSView
@property(nonatomic, weak) ArcWebContents* owner;
@end

@implementation WebContentsHostView

@synthesize owner = _owner;

- (BOOL)isFlipped {
  return YES;
}

- (void)setFrameSize:(NSSize)newSize {
  [super setFrameSize:newSize];
  _owner.pendingRenderFrameViewportSize = newSize;
}

// The app makes the tab's view first responder; the page's own view takes it.
- (BOOL)acceptsFirstResponder {
  return _owner != nil;
}

- (BOOL)becomeFirstResponder {
  __weak WebContentsHostView* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    WebContentsHostView* strongSelf = weakSelf;
    if (strongSelf && strongSelf.window.firstResponder == strongSelf) {
      [strongSelf.owner arc_focusPage];
    }
  });
  return YES;
}

// Content treats a view in an ordered-out window as visible: in Chrome the
// views host hides the web contents view when its widget is hidden, and the
// occlusion checker skips invisible windows. AppKit posts the occlusion
// notification when a window is ordered in or out (also for app hide), so the
// page view is hidden while its window is off screen. Miniaturized windows
// are left to content, which reports them occluded. Content's occlusion
// checker also posts its private ordering notification synchronously from
// -orderWindow:relativeTo:, which catches orderOut: without waiting for AppKit.
- (void)viewWillMoveToWindow:(NSWindow*)newWindow {
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  NSArray<NSNotificationName>* names = @[
    NSWindowDidChangeOcclusionStateNotification,
    @"ChromeWindowDidChangePositionInWindowList"
  ];
  for (NSNotificationName name in names) {
    if (self.window) {
      [center removeObserver:self name:name object:self.window];
    }
    if (newWindow) {
      [center addObserver:self
                 selector:@selector(arc_windowOcclusionChanged:)
                     name:name
                   object:newWindow];
    }
  }
  [super viewWillMoveToWindow:newWindow];
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  [self arc_updateForWindowVisibility];
}

- (void)didAddSubview:(NSView*)subview {
  [super didAddSubview:subview];
  [self arc_updateForWindowVisibility];
}

- (void)arc_windowOcclusionChanged:(NSNotification*)notification {
  [self arc_updateForWindowVisibility];
}

- (void)arc_updateForWindowVisibility {
  NSWindow* window = self.window;
  BOOL offScreen = window && !window.isVisible && !window.isMiniaturized;
  for (NSView* subview in self.subviews) {
    if (subview.hidden != offScreen) {
      subview.hidden = offScreen;
    }
  }
}

- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

@end

namespace {

NSMapTable<NSValue*, ArcWebContents*>* WrapperRegistry() {
  static NSMapTable<NSValue*, ArcWebContents*>* registry =
      [NSMapTable strongToWeakObjectsMapTable];
  return registry;
}

GURL GURLFromURLArgument(id url) {
  if ([url isKindOfClass:[NSURL class]]) {
    return arc::AliasURLToChrome(net::GURLWithNSURL(url));
  }
  if ([url isKindOfClass:[NSString class]]) {
    return arc::AliasURLToChrome(GURL(base::SysNSStringToUTF8(url)));
  }
  return GURL();
}

ArcColor* ArcColorFromSkColor(std::optional<SkColor> color) {
  if (!color) {
    return nil;
  }
  return [[ArcColor alloc] initWithR:SkColorGetR(*color)
                                   g:SkColorGetG(*color)
                                   b:SkColorGetB(*color)
                                   a:SkColorGetA(*color)];
}

ArcColor4f* ArcColor4fFromSkColor(std::optional<SkColor> color) {
  if (!color) {
    return nil;
  }
  return [[ArcColor4f alloc] initWithR:SkColorGetR(*color) / 255.0f
                                     g:SkColorGetG(*color) / 255.0f
                                     b:SkColorGetB(*color) / 255.0f
                                     a:SkColorGetA(*color) / 255.0f];
}

NSUInteger ArcSecureContextState(
    const security_state::VisibleSecurityState& state) {
  switch (security_state::GetSecurityLevel(state)) {
    case security_state::SECURE:
      return 1;
    case security_state::DANGEROUS:
    case security_state::WARNING:
      return 2;
    case security_state::NONE:
    case security_state::SECURITY_LEVEL_COUNT:
      return 0;
  }
  return 0;
}

}  // namespace

@interface ArcWebContents ()
- (void)arc_didStartLoading;
- (void)arc_didStopLoading;
- (void)arc_loadProgressChanged:(double)progress;
- (void)arc_titleChanged;
- (void)arc_didStartNavigation:(content::NavigationHandle*)handle;
- (void)arc_didFinishNavigation:(content::NavigationHandle*)handle;
- (void)arc_visibilityChanged:(content::Visibility)visibility;
- (void)arc_themeColorChanged;
- (void)arc_backgroundColorChanged;
- (void)arc_focusChanged:(BOOL)focused;
- (void)arc_firstVisuallyNonEmptyPaint;
- (void)arc_webContentsDestroyed;
- (void)arc_renderViewReady;
- (void)arc_renderProcessGone:(base::TerminationStatus)status;
- (void)arc_securityStateChanged;
- (void)arc_audibleChanged:(BOOL)audible;
- (void)arc_mutedChanged:(BOOL)muted;
- (void)arc_selectionChanged:(NSString*)selection;
- (void)arc_focusedNodeChanged:(BOOL)editable;
- (void)arc_userInteraction:(const blink::WebInputEvent&)event;
- (void)arc_backForwardListChanged;
- (void)arc_faviconChanged:(NSImage*)favicon;
- (void)arc_zoomChanged:(double)zoomLevel;
- (void)arc_findResultAvailable;
- (void)arc_statusTextChanged:(NSString*)text;
- (NSInteger)arc_decidePolicy:(ArcNavigationAction*)action;
- (content::WebContents*)arc_openURL:(const content::OpenURLParams&)params
                              source:(content::WebContents*)source;
- (content::WebContents*)arc_openURL:(const content::OpenURLParams&)params
                              source:(content::WebContents*)source
                      arcDisposition:(NSInteger)requested;
- (content::WebContents*)arc_addNewContents:
                             (std::unique_ptr<content::WebContents>)contents
                                  targetURL:(const GURL&)targetURL
                                disposition:(WindowOpenDisposition)disposition
                                   features:(const blink::mojom::WindowFeatures&)
                                                features;
- (void)arc_redirectNavigation:(const content::OpenURLParams&)params
                arcDisposition:(NSInteger)disposition;
- (void)arc_activate;
- (void)arc_requestClose;
- (void)arc_watchDownloadOnlyClose;
- (BOOL)arc_handleContextMenu:(const content::ContextMenuParams&)params
                        frame:(content::RenderFrameHost&)frame;
- (void)arc_enterFullscreen:(int64_t)displayId origin:(NSString*)origin;
- (void)arc_exitFullscreen;
@property(nonatomic, readonly) BOOL arc_isFullscreen;
- (void)arc_pointerLockChanged:(BOOL)locked;
- (void)arc_beginNavigationCall;
- (ArcNavigation*)arc_endNavigationCall;
- (void)arc_languageDetermined:(const translate::LanguageDetectionDetails&)details;
- (void)arc_rendererUnresponsive:(content::RenderWidgetHost*)host
                       restarter:(base::RepeatingClosure)restarter;
- (void)arc_rendererResponsive;
- (void)arc_applyAutoplayOverride;
- (void)arc_keyConsumed:(const blink::WebKeyboardEvent&)event;
- (void)arc_requestFocusAfterCommit;
- (void)arc_focusPage;
- (void)arc_watchPDFRendering;
@property(nonatomic, readonly) BOOL arc_contextMenusDisallowed;
@property(nonatomic, readonly) BOOL arc_downloadsDisallowed;
@end

// Adopts engine web contents as browser tabs (chromium-patches/0006).
class ArcTabHelpersAdoption {
 public:
  static std::unique_ptr<arc::EmbedderTab> Adopt(
      content::WebContents* contents) {
    std::unique_ptr<arc::EmbedderTab> tab = arc::EmbedderTab::Create(contents);
    arc::AttachWebContentsFeatures(contents);
    arc::AttachEffects(contents);
    // Chrome records history only for tabs of a Browser
    // (chromium-patches/0007).
    if (HistoryTabHelper* history = HistoryTabHelper::FromWebContents(contents)) {
      history->SetIsEmbedderTab(true);
    }
    return tab;
  }
};

namespace arc {

// Lets the app decide each main-frame navigation before its request starts
// (ArcWebContentsNavigationDelegate). Throttles normally come from the
// ContentBrowserClient; this one is added per navigation from the observer.
class PolicyThrottleRegistry : public content::NavigationThrottleRegistry {
 public:
  explicit PolicyThrottleRegistry(content::NavigationHandle& handle)
      : handle_(handle) {}
  content::NavigationHandle& GetNavigationHandle() override { return *handle_; }
  void AddThrottle(
      std::unique_ptr<content::NavigationThrottle> throttle) override {
    handle_->RegisterThrottleForTesting(std::move(throttle));
  }
  bool HasThrottle(const std::string& name) override { return false; }
  bool EraseThrottleForTesting(const std::string& name) override {
    return false;
  }

 private:
  raw_ref<content::NavigationHandle> handle_;
};

class PolicyThrottleRegistryHolder {
 protected:
  explicit PolicyThrottleRegistryHolder(content::NavigationHandle& handle)
      : policy_registry_(handle) {}
  PolicyThrottleRegistry policy_registry_;
};

class PolicyThrottle : private PolicyThrottleRegistryHolder,
                       public content::NavigationThrottle {
 public:
  PolicyThrottle(content::NavigationHandle& handle, ArcWebContents* owner)
      : PolicyThrottleRegistryHolder(handle),
        content::NavigationThrottle(policy_registry_),
        owner_(owner) {}

  ThrottleCheckResult WillStartRequest() override {
    ArcWebContents* owner = arc::IsShuttingDown() ? nil : owner_;
    if (!owner) {
      return PROCEED;
    }
    content::NavigationHandle* handle = navigation_handle();
    // The referring page itself, as stock reports it (integration report 002),
    // rather than the policy-trimmed Referer header.
    GURL referrer = handle->GetWebContents()->GetLastCommittedURL();
    if (!referrer.is_valid() || referrer.is_empty()) {
      referrer = handle->GetReferrer().url;
    }
    NSUInteger type = ArcNavigationTypeFromTransition(
        handle->GetPageTransition(), handle->IsFormSubmission());
    NSURL* action_url =
        net::NSURLWithGURL(arc::ChromeURLToAlias(handle->GetURL()));
    ArcNavigationAction* action = [[ArcNavigationAction alloc]
        initArcWithURL:action_url
              referrer:referrer.is_valid() ? net::NSURLWithGURL(referrer) : nil
        navigationType:type
           disposition:kArcDispositionCurrentTab];
    NSInteger decision = [owner arc_decidePolicy:action];
    if (decision == kArcDispositionIgnore) {
      return CANCEL_AND_IGNORE;
    }
    // History and reload navigations cannot move to another tab.
    if (decision == kArcDispositionCurrentTab ||
        type == kArcNavigationTypeBackForward ||
        type == kArcNavigationTypeReload) {
      return PROCEED;
    }
    [owner arc_redirectNavigation:content::OpenURLParams::FromNavigationHandle(
                                      handle)
                   arcDisposition:decision];
    return CANCEL_AND_IGNORE;
  }

  const char* GetNameForLogging() override { return "ArcPolicyThrottle"; }

 private:
  __weak ArcWebContents* owner_;
};

class UnavailableBuiltinPageThrottle : private PolicyThrottleRegistryHolder,
                                       public content::NavigationThrottle {
 public:
  explicit UnavailableBuiltinPageThrottle(content::NavigationHandle& handle)
      : PolicyThrottleRegistryHolder(handle),
        content::NavigationThrottle(policy_registry_) {}

  ThrottleCheckResult WillStartRequest() override {
    return CANCEL;
  }
  const char* GetNameForLogging() override {
    return "ArcUnavailableBuiltinPageThrottle";
  }
};

// Only navigations the page starts (links, forms, scripts, a popup's first
// load) are offered to the app. Stock sends none for reload (integration
// report 002, finding 4) and none for the engine's own loads and history
// navigations.
bool NeedsPolicyDecision(content::NavigationHandle* handle) {
  if (handle->IsSameDocument() || handle->IsPageActivation() ||
      !handle->IsRendererInitiated()) {
    return false;
  }
  ui::PageTransition transition = handle->GetPageTransition();
  return !(transition & ui::PAGE_TRANSITION_FORWARD_BACK) &&
         !ui::PageTransitionCoreTypeIs(transition, ui::PAGE_TRANSITION_RELOAD);
}

// Reports keys the page consumed to didConsumeKey: (runtime-observations.md 12.4).
class PageInputObserver : public content::RenderWidgetHost::InputEventObserver,
                          public content::RenderWidgetHostObserver {
 public:
  explicit PageInputObserver(ArcWebContents* owner) : owner_(owner) {}

  void Observe(content::RenderWidgetHost* host) {
    if (!host || input_observations_.IsObservingSource(host)) {
      return;
    }
    input_observations_.AddObservation(host);
    host_observations_.AddObservation(host);
  }

  // content::RenderWidgetHost::InputEventObserver:
  void OnInputEventAck(const content::RenderWidgetHost& host,
                       blink::mojom::InputEventResultSource source,
                       blink::mojom::InputEventResultState state,
                       const blink::WebInputEvent& event) override {
    if (arc::IsShuttingDown() ||
        state != blink::mojom::InputEventResultState::kConsumed ||
        !blink::WebInputEvent::IsKeyboardEventType(event.GetType())) {
      return;
    }
    [owner_ arc_keyConsumed:static_cast<const blink::WebKeyboardEvent&>(event)];
  }

  // content::RenderWidgetHostObserver:
  void RenderWidgetHostDestroyed(content::RenderWidgetHost* host) override {
    input_observations_.RemoveObservation(host);
    host_observations_.RemoveObservation(host);
  }

 private:
  __weak ArcWebContents* owner_;
  base::ScopedMultiSourceObservation<content::RenderWidgetHost,
                                     content::RenderWidgetHost::InputEventObserver>
      input_observations_{this};
  base::ScopedMultiSourceObservation<content::RenderWidgetHost,
                                     content::RenderWidgetHostObserver>
      host_observations_{this};
};

// Closes a contents opened only for a download after the download target is
// known, matching DownloadUIController's timing. Closing it as soon as the
// navigation fails leaves DownloadFilePicker without the WebContents it needs.
class DownloadPopupCloseObserver
    : public download::AllDownloadItemNotifier::Observer {
 public:
  DownloadPopupCloseObserver(content::DownloadManager* manager,
                             content::WebContents* contents,
                             ArcWebContents* owner)
      : owner_(owner), contents_(contents), notifier_(manager, this) {
    content::DownloadManager::DownloadVector downloads;
    manager->GetAllDownloads(&downloads);
    for (download::DownloadItem* item : downloads) {
      Check(item);
    }
  }
  DownloadPopupCloseObserver(const DownloadPopupCloseObserver&) = delete;
  DownloadPopupCloseObserver& operator=(const DownloadPopupCloseObserver&) =
      delete;

  void OnManagerInitialized(content::DownloadManager* manager) override {}
  void OnDownloadCreated(content::DownloadManager* manager,
                         download::DownloadItem* item) override {
    Check(item);
  }
  void OnDownloadUpdated(content::DownloadManager* manager,
                         download::DownloadItem* item) override {
    Check(item);
  }
  void OnDownloadRemoved(content::DownloadManager* manager,
                         download::DownloadItem* item) override {}

  bool saw_download() const { return saw_download_; }

 private:
  void Check(download::DownloadItem* item) {
    if (!item || content::DownloadItemUtils::GetWebContents(item) != contents_) {
      return;
    }
    saw_download_ = true;
    if (!item->GetTargetFilePath().empty() ||
        item->GetState() == download::DownloadItem::CANCELLED) {
      [owner_ arc_requestClose];
    }
  }

  __weak ArcWebContents* owner_;
  raw_ptr<content::WebContents> contents_;
  bool saw_download_ = false;
  download::AllDownloadItemNotifier notifier_;
};

class WebContentsBridge : public content::WebContentsObserver,
                          public content::WebContentsDelegate,
                          public favicon::FaviconDriverObserver,
                          public zoom::ZoomObserver,
                          public find_in_page::FindResultObserver,
                          public translate::TranslateDriver::LanguageDetectionObserver {
 public:
  WebContentsBridge(content::WebContents* web_contents, ArcWebContents* owner)
      : content::WebContentsObserver(web_contents),
        owner_(owner),
        input_observer_(owner) {
    web_contents->SetDelegate(this);
    ObserveHelpers();
    arc::AttachPageEventReporter(web_contents, owner);
    web_contents->ForEachRenderFrameHost([this](content::RenderFrameHost* rfh) {
      if (!rfh->GetParent() && rfh->IsRenderFrameLive()) {
        input_observer_.Observe(rfh->GetRenderWidgetHost());
      }
    });
  }

  using content::WebContentsObserver::BeforeUnloadFired;
  void BeforeUnloadFired(content::WebContents* tab,
                         bool proceed,
                         bool* proceed_to_fire_unload) override {
    *proceed_to_fire_unload = proceed;
    arc::BrowserBeforeUnloadFired(tab, proceed);
  }
  WebContentsBridge(const WebContentsBridge&) = delete;
  WebContentsBridge& operator=(const WebContentsBridge&) = delete;
  ~WebContentsBridge() override {
    favicon_observation_.Reset();
    zoom_observation_.Reset();
    find_observation_.Reset();
    translate_observation_.Reset();
    if (web_contents()) {
      JavaScriptDialogManager::GetInstance()->WebContentsDestroyed(
          web_contents());
      web_contents()->SetDelegate(nullptr);
    }
  }

  // Tab helpers are attached after the bridge for engine-owned contents.
  void ObserveHelpers() {
    content::WebContents* contents = web_contents();
    if (!favicon_observation_.IsObserving()) {
      if (auto* driver =
              favicon::ContentFaviconDriver::FromWebContents(contents)) {
        favicon_observation_.Observe(driver);
      }
    }
    if (!zoom_observation_.IsObserving()) {
      if (auto* zoom = zoom::ZoomController::FromWebContents(contents)) {
        zoom_observation_.Observe(zoom);
      }
    }
    if (!translate_observation_.IsObserving()) {
      if (auto* client = ChromeTranslateClient::FromWebContents(contents)) {
        translate_observation_.Observe(client->GetTranslateDriver());
      }
    }
    if (!find_observation_.IsObserving()) {
      if (auto* find = find_in_page::FindTabHelper::FromWebContents(contents)) {
        find_observation_.Observe(find);
      }
    }
  }

  // content::WebContentsObserver:
  void DidStartLoading() override { [Owner() arc_didStartLoading]; }
  void OnPageScaleFactorChanged(float page_scale_factor) override {
    page_scale_factor_ = page_scale_factor;
  }
  void PrimaryPageChanged(content::Page& page) override {
    page_scale_factor_ = 1.f;
  }
  float page_scale_factor() const { return page_scale_factor_; }
  void DidStopLoading() override { [Owner() arc_didStopLoading]; }
  void LoadProgressChanged(double progress) override {
    [Owner() arc_loadProgressChanged:progress];
  }
  void TitleWasSet(content::NavigationEntry* entry) override {
    [Owner() arc_titleChanged];
    [Owner() arc_backForwardListChanged];
  }
  void DidStartNavigation(content::NavigationHandle* handle) override {
    if (!handle->IsInPrimaryMainFrame()) {
      return;
    }
    ArcWebContents* owner = Owner();
    if (owner && NeedsPolicyDecision(handle)) {
      handle->RegisterThrottleForTesting(
          std::make_unique<PolicyThrottle>(*handle, owner));
    }
    if (arc::IsUnavailableBuiltinPage(handle->GetURL())) {
      handle->RegisterThrottleForTesting(
          std::make_unique<UnavailableBuiltinPageThrottle>(*handle));
    }
    [owner arc_didStartNavigation:handle];
  }
  void ReadyToCommitNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame()) {
      [Owner() arc_applyAutoplayOverride];
    }
  }
  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame()) {
      [Owner() arc_didFinishNavigation:handle];
      if (handle->HasCommitted()) {
        arc::NoteMainFrameNavigationCommitted();
      }
    }
  }
  void NavigationListPruned(
      const content::PrunedDetails& pruned_details) override {
    [Owner() arc_backForwardListChanged];
  }
  void NavigationEntryChanged(
      const content::EntryChangedDetails& change_details) override {
    [Owner() arc_backForwardListChanged];
  }
  void OnVisibilityChanged(content::Visibility visibility) override {
    [Owner() arc_visibilityChanged:visibility];
  }
  void DidChangeThemeColor() override { [Owner() arc_themeColorChanged]; }
  void OnBackgroundColorChanged() override {
    [Owner() arc_backgroundColorChanged];
  }
  void OnWebContentsFocused(content::RenderWidgetHost* host) override {
    [Owner() arc_focusChanged:YES];
  }
  void OnWebContentsLostFocus(content::RenderWidgetHost* host) override {
    [Owner() arc_focusChanged:NO];
  }
  void DidFirstVisuallyNonEmptyPaint() override {
    [Owner() arc_firstVisuallyNonEmptyPaint];
  }
  void RenderViewReady() override { [Owner() arc_renderViewReady]; }
  void PrimaryMainFrameRenderProcessGone(
      base::TerminationStatus status) override {
    [Owner() arc_renderProcessGone:status];
  }
  void DidChangeVisibleSecurityState() override {
    [Owner() arc_securityStateChanged];
  }
  void OnAudioStateChanged(bool audible) override {
    [Owner() arc_audibleChanged:audible];
  }
  void DidUpdateAudioMutingState(bool muted) override {
    [Owner() arc_mutedChanged:muted];
  }
  void OnTextSelectionChanged(content::RenderFrameHost* render_frame_host,
                              std::u16string_view selected_text) override {
    [Owner() arc_selectionChanged:base::SysUTF16ToNSString(selected_text)];
  }
  void OnFocusChangedInPage(
      const content::FocusedNodeDetails& details) override {
    [Owner() arc_focusedNodeChanged:details.editable_level !=
                                    content::EditableLevel::kNotEditable];
  }
  void RenderFrameCreated(content::RenderFrameHost* rfh) override {
    if (!rfh->GetParent()) {
      input_observer_.Observe(rfh->GetRenderWidgetHost());
    }
  }
  void DidGetUserInteraction(const blink::WebInputEvent& event) override {
    arc::NoteUserInteraction();
    [Owner() arc_userInteraction:event];
  }
  void WebContentsDestroyed() override { [owner_ arc_webContentsDestroyed]; }

  // content::WebContentsDelegate:
  content::PictureInPictureResult EnterPictureInPicture(
      content::WebContents* web_contents) override {
    return arc::MediaEnterPictureInPicture(web_contents);
  }
  void ExitPictureInPicture() override {
    arc::MediaExitPictureInPicture(web_contents());
  }
  void ResizeDueToAutoResize(content::WebContents* source,
                             const gfx::Size& new_size) override {
    arc::ExtensionPopupDidAutoResize(source, new_size);
  }
  content::WebContents* OpenURLFromTab(
      content::WebContents* source,
      const content::OpenURLParams& params,
      base::OnceCallback<void(content::NavigationHandle&)>
          navigation_handle_callback) override {
    ArcWebContents* owner = Owner();
    if (!owner) {
      return nullptr;
    }
    if (params.disposition == WindowOpenDisposition::kCurrentTab) {
      base::WeakPtr<content::NavigationHandle> handle =
          source->GetController().LoadURLWithParams(
              content::NavigationController::LoadURLParams(params));
      if (handle && navigation_handle_callback) {
        std::move(navigation_handle_callback).Run(*handle);
      }
      return source;
    }
    return [owner arc_openURL:params source:source];
  }
  content::WebContents* AddNewContents(
      content::WebContents* source,
      std::unique_ptr<content::WebContents> new_contents,
      const GURL& target_url,
      WindowOpenDisposition disposition,
      const blink::mojom::WindowFeatures& window_features,
      bool user_gesture,
      bool* was_blocked) override {
    ArcWebContents* owner = Owner();
    if (!owner) {
      return nullptr;
    }
    return [owner arc_addNewContents:std::move(new_contents)
                           targetURL:target_url
                         disposition:disposition
                            features:window_features];
  }
  void RendererUnresponsive(
      content::WebContents* source,
      content::RenderWidgetHost* render_widget_host,
      base::RepeatingClosure hang_monitor_restarter) override {
    [Owner() arc_rendererUnresponsive:render_widget_host
                            restarter:std::move(hang_monitor_restarter)];
  }
  void RendererResponsive(
      content::WebContents* source,
      content::RenderWidgetHost* render_widget_host) override {
    [Owner() arc_rendererResponsive];
  }
  void CanDownload(const GURL& url,
                   const std::string& request_method,
                   base::OnceCallback<void(bool)> callback) override {
    std::move(callback).Run(!owner_.arc_downloadsDisallowed);
  }
  void ActivateContents(content::WebContents* contents) override {
    [Owner() arc_activate];
  }
  void CloseContents(content::WebContents* source) override {
    [Owner() arc_requestClose];
  }
  void UpdateTargetURL(content::WebContents* source, const GURL& url) override {
    [Owner() arc_statusTextChanged:base::SysUTF8ToNSString(
                                       url.is_valid() ? url.spec() : "")];
  }
  void RunFileChooser(content::RenderFrameHost* render_frame_host,
                      scoped_refptr<content::FileSelectListener> listener,
                      const blink::mojom::FileChooserParams& params) override {
    FileSelectHelper::RunFileChooser(render_frame_host, std::move(listener),
                                     params);
  }
  void EnumerateDirectory(content::WebContents* web_contents,
                          scoped_refptr<content::FileSelectListener> listener,
                          const base::FilePath& path) override {
    FileSelectHelper::EnumerateDirectory(web_contents, std::move(listener),
                                         path);
  }
  content::KeyboardEventProcessingResult PreHandleKeyboardEvent(
      content::WebContents* source,
      const input::NativeWebKeyboardEvent& event) override {
    if (event.GetType() != blink::WebInputEvent::Type::kRawKeyDown ||
        event.windows_key_code != ui::VKEY_ESCAPE) {
      return content::KeyboardEventProcessingResult::NOT_HANDLED;
    }
    bool handled = false;
    if (pointer_locked_) {
      UnlockPointer();
      last_user_escape_time_ = base::TimeTicks::Now();
      handled = true;
    }
    if (owner_.arc_isFullscreen) {
      [Owner() exitFullscreen];
      handled = true;
    }
    return handled ? content::KeyboardEventProcessingResult::HANDLED
                   : content::KeyboardEventProcessingResult::NOT_HANDLED;
  }
  bool HandleKeyboardEvent(
      content::WebContents* source,
      const input::NativeWebKeyboardEvent& event) override {
    return arc::ExtensionPopupHandleKeyboardEvent(source, event) ||
           arc::ForwardUnhandledKeyToMainMenu(event);
  }
  bool HandleContextMenu(content::RenderFrameHost& render_frame_host,
                         const content::ContextMenuParams& params) override {
    ArcWebContents* owner = Owner();
    return owner ? [owner arc_handleContextMenu:params frame:render_frame_host]
                 : true;
  }
  content::JavaScriptDialogManager* GetJavaScriptDialogManager(
      content::WebContents* source) override {
    return JavaScriptDialogManager::GetInstance();
  }
  void EnterFullscreenModeForTab(
      content::RenderFrameHost* requesting_frame,
      const blink::mojom::FullscreenOptions& options) override {
    url::Origin origin = requesting_frame->GetLastCommittedOrigin();
    [Owner() arc_enterFullscreen:options.display_id
                          origin:base::SysUTF8ToNSString(origin.Serialize())];
  }
  void ExitFullscreenModeForTab(content::WebContents* contents) override {
    [Owner() arc_exitFullscreen];
  }
  bool IsFullscreenForTabOrPending(
      const content::WebContents* contents) override {
    return owner_.arc_isFullscreen;
  }
  // Chrome's PointerLockController: a lock needs a user gesture and is
  // refused for a short time after the user escaped one, unless the page
  // itself released the previous lock.
  void RequestPointerLock(content::WebContents* contents,
                          bool user_gesture,
                          bool last_unlocked_by_target) override {
    if (!last_unlocked_by_target) {
      if (!user_gesture) {
        contents->GotResponseToPointerLockRequest(
            blink::mojom::PointerLockResult::kRequiresUserGesture);
        return;
      }
      if (base::TimeTicks::Now() <
          last_user_escape_time_ + kPointerLockEscapeCooldown) {
        contents->GotResponseToPointerLockRequest(
            blink::mojom::PointerLockResult::kUserEscapeCooldown);
        return;
      }
    }
    contents->Focus();
    if (!contents->GotResponseToPointerLockRequest(
            blink::mojom::PointerLockResult::kSuccess)) {
      return;
    }
    pointer_locked_ = true;
    pointer_lock_contents_ = contents->GetWeakPtr();
    [Owner() arc_pointerLockChanged:YES];
  }
  void LostPointerLock() override {
    if (!pointer_locked_) {
      return;
    }
    pointer_locked_ = false;
    pointer_lock_contents_.reset();
    [Owner() arc_pointerLockChanged:NO];
  }
  void DidReceiveFindReply(int request_id,
                           int number_of_matches,
                           const gfx::Rect& selection_rect,
                           int active_match_ordinal,
                           bool final_update) override {
    if (final_update) {
      arc::FetchPageEvents(web_contents());
    }
  }
  void RequestMediaAccessPermission(
      content::WebContents* contents,
      const content::MediaStreamRequest& request,
      content::MediaResponseCallback callback) override {
    MediaCaptureDevicesDispatcher::GetInstance()->ProcessMediaAccessRequest(
        contents, request, std::move(callback), nullptr);
  }
  bool CheckMediaAccessPermission(content::RenderFrameHost* render_frame_host,
                                  const url::Origin& security_origin,
                                  blink::mojom::MediaStreamType type) override {
    return MediaCaptureDevicesDispatcher::GetInstance()
        ->CheckMediaAccessPermission(render_frame_host, security_origin, type);
  }

  // favicon::FaviconDriverObserver:
  void OnFaviconUpdated(favicon::FaviconDriver* favicon_driver,
                        NotificationIconType notification_icon_type,
                        const GURL& icon_url,
                        bool icon_url_changed,
                        const gfx::Image& image) override {
    if (notification_icon_type != NON_TOUCH_16_DIP) {
      return;
    }
    if (arc::UsesProductFavicon(web_contents()->GetLastCommittedURL())) {
      [Owner() arc_faviconChanged:NSApp.applicationIconImage];
      return;
    }
    [Owner() arc_faviconChanged:image.IsEmpty() ? nil : image.ToNSImage()];
  }

  // zoom::ZoomObserver:
  void OnZoomChanged(
      const zoom::ZoomController::ZoomChangedEventData& data) override {
    [Owner() arc_zoomChanged:data.new_zoom_level];
  }

  void OnZoomControllerDestroyed(
      zoom::ZoomController* zoom_controller) override {
    zoom_observation_.Reset();
  }

  // find_in_page::FindResultObserver:
  void OnFindResultAvailable(content::WebContents* contents) override {
    [Owner() arc_findResultAvailable];
  }
  void OnFindTabHelperDestroyed(find_in_page::FindTabHelper* helper) override {
    find_observation_.Reset();
  }

  // translate::TranslateDriver::LanguageDetectionObserver:
  void OnLanguageDetermined(
      const translate::LanguageDetectionDetails& details) override {
    [Owner() arc_languageDetermined:details];
  }
  void OnTranslateDriverDestroyed(translate::TranslateDriver* driver) override {
    translate_observation_.Reset();
  }

 private:
  // Nothing reaches the app once termination has started
  // (runtime-observations.md 9.7).
  ArcWebContents* Owner() const {
    return arc::IsShuttingDown() ? nil : owner_;
  }

  void UnlockPointer() {
    content::WebContents* contents = pointer_lock_contents_.get();
    if (content::RenderWidgetHostView* view =
            contents ? contents->GetRenderWidgetHostView() : nullptr) {
      view->UnlockPointer();
    }
  }

  static constexpr base::TimeDelta kPointerLockEscapeCooldown =
      base::Milliseconds(1250);

  __weak ArcWebContents* owner_;
  float page_scale_factor_ = 1.f;
  bool pointer_locked_ = false;
  base::WeakPtr<content::WebContents> pointer_lock_contents_;
  base::TimeTicks last_user_escape_time_;
  base::ScopedObservation<favicon::FaviconDriver,
                          favicon::FaviconDriverObserver>
      favicon_observation_{this};
  base::ScopedObservation<zoom::ZoomController, zoom::ZoomObserver>
      zoom_observation_{this};
  base::ScopedObservation<find_in_page::FindTabHelper,
                          find_in_page::FindResultObserver>
      find_observation_{this};
  base::ScopedObservation<translate::TranslateDriver,
                          translate::TranslateDriver::LanguageDetectionObserver>
      translate_observation_{this};
  PageInputObserver input_observer_;
};

}  // namespace arc

@implementation ArcSessionID

- (id)initWithID:(NSInteger)iD {
  if ((self = [super init])) {
    _identifier = iD;
  }
  return self;
}

- (instancetype)initArcWithSessionID:(const SessionID&)sessionID {
  return [self initWithID:sessionID.is_valid() ? sessionID.id() : -1];
}

- (NSUInteger)hash {
  return static_cast<NSUInteger>(_identifier);
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  return [other isKindOfClass:[ArcSessionID class]] &&
         ((ArcSessionID*)other).identifier == _identifier;
}

#include "arc/gen/stubs/ArcSessionID.inc"

@end

@implementation ArcNavigation {
  int64_t _navigationId;
}

@synthesize responseHeaders = _responseHeaders;

- (instancetype)initArcWithNavigationId:(int64_t)navigationId
                                     url:(NSString*)url {
  if ((self = [super init])) {
    _navigationId = navigationId;
    _url = [url copy];
    _responseHeaders = @{};
  }
  return self;
}

- (instancetype)initArcWithNavigationHandle:
    (content::NavigationHandle*)handle {
  self = [self
      initArcWithNavigationId:handle->GetNavigationId()
                           url:base::SysUTF8ToNSString(
                                   arc::ChromeURLToAlias(handle->GetURL())
                                       .spec())];
  if (self) {
    if (const net::HttpResponseHeaders* headers =
            handle->GetResponseHeaders()) {
      _responseStatusCode = headers->response_code();
      NSMutableDictionary<NSString*, NSString*>* dict =
          [NSMutableDictionary dictionary];
      size_t iter = 0;
      std::string name;
      std::string value;
      while (headers->EnumerateHeaderLines(&iter, &name, &value)) {
        NSString* key = base::SysUTF8ToNSString(name);
        NSString* existing = dict[key];
        NSString* line = base::SysUTF8ToNSString(value);
        dict[key] =
            existing ? [NSString stringWithFormat:@"%@, %@", existing, line]
                     : line;
      }
      _responseHeaders = dict;
    }
  }
  return self;
}

- (NSDictionary*)responseHeaders {
  return _responseHeaders ?: @{};
}

- (NSUInteger)hash {
  return static_cast<NSUInteger>(_navigationId);
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  if (![other isKindOfClass:[ArcNavigation class]]) {
    return NO;
  }
  ArcNavigation* navigation = other;
  return navigation->_navigationId == _navigationId;
}

#include "arc/gen/stubs/ArcNavigation.inc"

@end

@implementation ArcWebContentsNavigationController {
  NSHashTable* _observers;
}

- (instancetype)initArcWithOwner:(ArcWebContents*)owner {
  if ((self = [super init])) {
    _owner = owner;
    _observers = [NSHashTable weakObjectsHashTable];
  }
  return self;
}

- (NSArray*)arc_observers {
  return _observers.allObjects;
}

- (void)addObserver:(id<ArcWebContentsNavigationObserver>)observer {
  if (observer) {
    [_observers addObject:observer];
  }
}

- (void)removeObserver:(id<ArcWebContentsNavigationObserver>)observer {
  if (observer) {
    [_observers removeObject:observer];
  }
}

- (content::NavigationController*)arc_controller {
  content::WebContents* contents = _owner.arc_webContents;
  return contents ? &contents->GetController() : nullptr;
}

- (ArcNavigation*)arc_navigationFrom:
    (base::WeakPtr<content::NavigationHandle>)handle {
  return handle ? [[ArcNavigation alloc] initArcWithNavigationHandle:handle.get()]
                : nil;
}

// Navigation callbacks never arrive inside the call that started the
// navigation; the call returns its ArcNavigation first (integration report
// 001, finding 6).
- (ArcNavigation*)arc_runNavigation:(void (^)(content::NavigationController*))
                                        start {
  content::NavigationController* controller = [self arc_controller];
  ArcWebContents* owner = _owner;
  if (!controller || !owner) {
    return nil;
  }
  [owner arc_beginNavigationCall];
  start(controller);
  ArcNavigation* navigation = [owner arc_endNavigationCall];
  if (!navigation) {
    content::NavigationEntry* entry = controller->GetPendingEntry();
    if (!entry) {
      entry = controller->GetLastCommittedEntry();
    }
    navigation = [[ArcNavigation alloc]
        initArcWithNavigationId:-1
                            url:entry ? base::SysUTF8ToNSString(
                                            arc::ChromeURLToAlias(
                                                entry->GetURL())
                                                .spec())
                                      : nil];
  }
  return navigation;
}

// Stock forwards every two-argument load as a typed address-bar navigation
// (runtime-observations.md 12.3).
- (id)load:(id)load initiatorOrigin:(id)initiatorOrigin {
  return [self load:load
          initiatorOrigin:initiatorOrigin
               transition:ui::PAGE_TRANSITION_TYPED
           fromAddressBar:YES
      typedWithHttpScheme:NO];
}

// `transition` carries a ui::PageTransition core value (1 = TYPED for
// address-bar loads, runtime-observations.md 7.13).
- (id)load:(id)load
        initiatorOrigin:(id)initiatorOrigin
             transition:(NSInteger)transition
         fromAddressBar:(BOOL)addressBar
    typedWithHttpScheme:(BOOL)httpScheme {
  content::NavigationController* controller = [self arc_controller];
  GURL url = GURLFromURLArgument(load);
  if (!controller || !url.is_valid()) {
    return nil;
  }
  int page_transition = static_cast<int>(transition) & ui::PAGE_TRANSITION_CORE_MASK;
  if (page_transition > ui::PAGE_TRANSITION_LAST_CORE) {
    page_transition = ui::PAGE_TRANSITION_LINK;
  }
  if (addressBar) {
    page_transition |= ui::PAGE_TRANSITION_FROM_ADDRESS_BAR;
  }
  GURL initiator = GURLFromURLArgument(initiatorOrigin);
  [_owner arc_requestFocusAfterCommit];
  __block base::WeakPtr<content::NavigationHandle> handle;
  ArcNavigation* started =
      [self arc_runNavigation:^(content::NavigationController* c) {
        content::NavigationController::LoadURLParams params(url);
        params.transition_type = ui::PageTransitionFromInt(page_transition);
        params.force_no_https_upgrade = httpScheme;
        if (initiator.is_valid()) {
          params.initiator_origin = url::Origin::Create(initiator);
        }
        handle = c->LoadURLWithParams(params);
      }];
  return [self arc_navigationFrom:handle] ?: started;
}

- (id)goBack {
  content::NavigationController* controller = [self arc_controller];
  if (!controller || !controller->CanGoBack()) {
    return nil;
  }
  return [self arc_runNavigation:^(content::NavigationController* c) {
    c->GoBack();
  }];
}

- (id)goForward {
  content::NavigationController* controller = [self arc_controller];
  if (!controller || !controller->CanGoForward()) {
    return nil;
  }
  return [self arc_runNavigation:^(content::NavigationController* c) {
    c->GoForward();
  }];
}

- (id)goToBackForwardListItem:(ArcBackForwardListItem*)backForwardListItem {
  content::NavigationController* controller = [self arc_controller];
  if (!controller || !backForwardListItem) {
    return nil;
  }
  int index = -1;
  for (int i = 0; i < controller->GetEntryCount(); ++i) {
    if (controller->GetEntryAtIndex(i)->GetUniqueID() ==
        backForwardListItem.arc_uniqueID) {
      index = i;
    }
  }
  if (index < 0 || index == controller->GetLastCommittedEntryIndex()) {
    return nil;
  }
  return [self arc_runNavigation:^(content::NavigationController* c) {
    c->GoToIndex(index);
  }];
}

- (NSUInteger)hash {
  return reinterpret_cast<NSUInteger>((__bridge void*)_owner);
}

- (BOOL)isEqual:(id)other {
  return [other isKindOfClass:[ArcWebContentsNavigationController class]] &&
         ((ArcWebContentsNavigationController*)other).owner == _owner;
}

- (id)reload {
  return [self arc_runNavigation:^(content::NavigationController* c) {
    c->Reload(content::ReloadType::NORMAL, /*check_for_repost=*/true);
  }];
}

- (id)reloadWithoutCache {
  return [self arc_runNavigation:^(content::NavigationController* c) {
    c->Reload(content::ReloadType::BYPASSING_CACHE, /*check_for_repost=*/true);
  }];
}

#include "arc/gen/stubs/ArcWebContentsNavigationController.inc"

@end

// Category files (arc_wc_*.mm) define some of the declared selectors, which
// tools/gen_api.py then leaves out of the stubs.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation ArcWebContents {
  std::unique_ptr<content::WebContents> _ownedWebContents;
  std::unique_ptr<arc::EmbedderTab> _embedderTab;
  raw_ptr<content::WebContents> _contents;
  std::unique_ptr<arc::WebContentsBridge> _bridge;
  __weak ArcBrowser* _browser;
  __weak id<ArcWebContentsUIDelegate> _uiDelegate;
  __weak id<ArcWebContentsNavigationDelegate> _navigationDelegate;
  __weak id<ArcWebContentsTopBandColorDelegate> _topBandColorDelegate;
  WebContentsHostView* _hostView;
  ArcNavigation* _pendingNavigation;
  GURL _builtinPageVirtualURL;
  BOOL _closed;
  BOOL _fullscreen;
  BOOL _contextMenusDisallowed;
  ArcMenuModel* _pendingMenuModel;
  BOOL _closeRequestedByPage;
  BOOL _untracked;
  NSInteger _pdfWatchedDocument;
  BOOL _focusAfterCommit;
  int _pdfRetries;
  std::optional<blink::mojom::AutoplayPolicy> _autoplayOverride;
  BOOL _canGoBackWasSet;
  NSMutableArray<void (^)(ArcFindResult*)>* _findCompletions;
  NSHashTable<ArcFreezingVoteToken*>* _freezingVotes;
  NSInteger _navigationCallDepth;
  ArcNavigation* _startedNavigation;
  NSMutableArray<dispatch_block_t>* _queuedCallbacks;
  BOOL _queueFlushScheduled;
  NSInteger _extensionGroupId;
  NSNumber* _diagnosticId;
  int _javascriptPopupsDisplayedCount;
  BOOL _frozen;
  CGSize _forcedViewSize;
  NSInteger _focusQuery;
  NSInteger _dirtyQuery;
  BOOL _dirtyCheckScheduled;
  ArcHungRendererDialog* _hungRendererDialog;
  BOOL _claimedForBrowserUse;
  BOOL _downloadOnlyCloseFallbackPending;
  std::unique_ptr<arc::DownloadPopupCloseObserver> _downloadCloseObserver;
}

@synthesize arc_context = _arc_context;
@synthesize navigationController = _navigationController;
@synthesize devTools = _devTools;
@synthesize mediaSession = _mediaSession;
@synthesize thumbnailsGenerator = _thumbnailsGenerator;
@synthesize boostIDE = _boostIDE;
@synthesize aiAgent = _aiAgent;
@synthesize sessionId = _sessionId;
@synthesize supportedTranslateLanguages = _supportedTranslateLanguages;
@synthesize errorStatus = _errorStatus;

+ (NSArray<ArcWebContents*>*)arc_allWebContents {
  return WrapperRegistry().objectEnumerator.allObjects;
}

+ (ArcWebContents*)arc_wrapperForWebContents:
    (content::WebContents*)webContents {
  return [WrapperRegistry() objectForKey:[NSValue valueWithPointer:webContents]];
}

// Integration report 024: an extension popup is not a tab. Like Chrome's
// ExtensionViewHost it gets no tab helpers, so it has no tab id, and its
// sessionId is -1 as on stock.
- (instancetype)initArcNonTabWithWebContents:
                    (std::unique_ptr<content::WebContents>)webContents
                                     context:(ArcBrowserContext*)context
                                     browser:(ArcBrowser*)browser {
  content::WebContents* contents = webContents.get();
  if ((self = [self initArcWithContents:contents context:context browser:browser])) {
    _ownedWebContents = std::move(webContents);
    _sessionId = [[ArcSessionID alloc] initArcWithSessionID:SessionID::InvalidValue()];
    PrefsTabHelper::CreateForWebContents(contents);
    arc::AttachWebContentsFeatures(contents);
    arc::AttachEffects(contents);
    arc::InstallPermissionPrompt(contents);
    _bridge->ObserveHelpers();
  }
  return self;
}

- (instancetype)initArcWithWebContents:
                    (std::unique_ptr<content::WebContents>)webContents
                                context:(ArcBrowserContext*)context
                                browser:(ArcBrowser*)browser {
  content::WebContents* contents = webContents.get();
  if ((self = [self initArcWithContents:contents context:context browser:browser])) {
    _ownedWebContents = std::move(webContents);
    // Integration report 003, finding 3: stock opens script popups without a
    // gesture and leaves the decision to the app's navigation policy, so
    // Chrome's popup blocker (consulted only when it exists) is not created.
    _embedderTab = ArcTabHelpersAdoption::Adopt(contents);
    [self arc_adoptTabIdAsSessionId];
    arc::InstallPermissionPrompt(contents);
    _bridge->ObserveHelpers();
    if (auto* zoom = zoom::ZoomController::FromWebContents(contents)) {
      _zoomLevel = blink::ZoomLevelToZoomFactor(zoom->GetZoomLevel());
    }
  }
  return self;
}

- (void)arc_applyConfiguration:(ArcWebContentsConfiguration*)configuration {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || !configuration) {
    return;
  }
  _disallowDownloads = configuration.disallowDownloads;
  _contextMenusDisallowed = configuration.disallowContextMenus;
  if (configuration.initiallyMuted) {
    contents->SetAudioMuted(true);
  }
  if (configuration.transparentBackground) {
    contents->SetPageBaseBackgroundColor(SK_ColorTRANSPARENT);
  }
  CGSize forced = configuration.forcedViewSize;
  _forcedViewSize = forced.width > 0 && forced.height > 0 ? forced : CGSizeZero;
  [self arc_layoutContentView];
  _untracked = configuration.untracked;
  if (_untracked) {
    if (HistoryTabHelper* history = HistoryTabHelper::FromWebContents(contents)) {
      history->SetIsEmbedderTab(false);
    }
  }
  if (configuration.disallowAutoplay) {
    _autoplayOverride = blink::mojom::AutoplayPolicy::kDocumentUserActivationRequired;
  } else if (configuration.forceAllowAutoplay) {
    _autoplayOverride = blink::mojom::AutoplayPolicy::kNoUserGestureRequired;
  }
  [self arc_applyAutoplayOverride];
}

- (BOOL)arc_isUntracked {
  return _untracked;
}

// runtime-observations.md 11.2: the autoplay flags hold for every document of
// the contents, so they are reasserted before each main-frame commit in case
// Chromium recomputed the preferences.
- (void)arc_applyAutoplayOverride {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || !_autoplayOverride) {
    return;
  }
  blink::web_pref::WebPreferences prefs = contents->GetOrCreateWebPreferences();
  if (prefs.autoplay_policy != *_autoplayOverride) {
    prefs.autoplay_policy = *_autoplayOverride;
    contents->SetWebPreferences(prefs);
  }
}

- (BOOL)arc_downloadsDisallowed {
  return self.disallowDownloads;
}

// runtime-observations.md 10.8: {0,0} means not forced; otherwise the page
// keeps the forced size whatever the host view's size.
- (void)arc_layoutContentView {
  content::WebContents* contents = self.arc_webContents;
  NSView* contentView =
      contents ? contents->GetNativeView().GetNativeNSView() : nil;
  NSView* host = contentView.superview;
  if (!host) {
    return;
  }
  if (_forcedViewSize.width > 0) {
    contentView.autoresizingMask = NSViewNotSizable;
    contentView.frame = NSMakeRect(0, 0, _forcedViewSize.width,
                                   _forcedViewSize.height);
  } else {
    contentView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    contentView.frame = host.bounds;
  }
}

+ (ArcWebContents*)arc_wrapperForUnownedWebContents:
    (content::WebContents*)webContents {
  if (!webContents) {
    return nil;
  }
  if (ArcWebContents* existing = [self arc_wrapperForWebContents:webContents]) {
    return existing;
  }
  Profile* profile =
      Profile::FromBrowserContext(webContents->GetBrowserContext());
  return [[ArcWebContents alloc]
      initArcWithContents:webContents
                  context:[ArcBrowserContext arc_contextForProfile:profile]
                  browser:nil];
}

- (instancetype)initArcWithContents:(content::WebContents*)contents
                            context:(ArcBrowserContext*)context
                            browser:(ArcBrowser*)browser {
  if ((self = [super init])) {
    _arc_context = context;
    _browser = browser;
    _contents = contents;
    _sessionId = [[ArcSessionID alloc] initArcWithSessionID:SessionID::NewUnique()];
    _navigationController =
        [[ArcWebContentsNavigationController alloc] initArcWithOwner:self];
    static NSInteger nextDiagnosticId = 0;
    _diagnosticId = @(++nextDiagnosticId);
    _extensionGroupId = -1;
    _tabTraits = [NSMutableIndexSet indexSet];
    _zoomLevel = 1.0f;
    _visibility = static_cast<NSInteger>(_contents->GetVisibility());
    // Agent code starts observing the media session when `owner` is set.
    _mediaSession = [[ArcWebContentsMediaSession alloc] init];
    _mediaSession.owner = self;
    _bridge = std::make_unique<arc::WebContentsBridge>(_contents.get(), self);
    _backForwardList =
        [[ArcBackForwardList alloc] initArcWithWebContents:_contents.get()];
    [WrapperRegistry() setObject:self
                          forKey:[NSValue valueWithPointer:_contents.get()]];
  }
  return self;
}

- (void)dealloc {
  [self arc_destroyWebContents];
}

- (content::WebContents*)arc_webContents {
  return _closed ? nullptr : _contents.get();
}

- (BOOL)arc_isClosed {
  return _closed;
}

- (BOOL)isInitialized {
  return !_closed && _contents != nullptr;
}

- (ArcWebContentsDevTools*)devTools {
  if (!_devTools) {
    _devTools = [[ArcWebContentsDevTools alloc] initArcWithOwner:self];
  }
  return _devTools;
}

- (ArcWebContentsMediaSession*)mediaSession {
  if (!_mediaSession) {
    _mediaSession = [[ArcWebContentsMediaSession alloc] init];
    _mediaSession.owner = self;
  }
  return _mediaSession;
}

- (ArcWebContentsThumbnailsGenerator*)thumbnailsGenerator {
  if (!_thumbnailsGenerator) {
    _thumbnailsGenerator = [[ArcWebContentsThumbnailsGenerator alloc] init];
    _thumbnailsGenerator.owner = self;
  }
  return _thumbnailsGenerator;
}

- (ArcWebContentsBoostIDE*)boostIDE {
  if (!_boostIDE) {
    _boostIDE = [[ArcWebContentsBoostIDE alloc] initArcWithOwner:self];
  }
  return _boostIDE;
}

- (ArcWebContentsAIAgent*)aiAgent {
  if (!_aiAgent) {
    _aiAgent = [[ArcWebContentsAIAgent alloc] init];
  }
  return _aiAgent;
}

- (ArcWebContentsPDFController*)pdfController {
  if (!_pdfController) {
    _pdfController =
        [[ArcWebContentsPDFController alloc] initArcWithOwner:self];
  }
  return _pdfController;
}

- (NSArray*)supportedTranslateLanguages {
  if (!_supportedTranslateLanguages.count) {
    _supportedTranslateLanguages = [self arc_supportedTranslateLanguages];
  }
  return _supportedTranslateLanguages ?: @[];
}

- (float)deviceScaleFactor {
  content::WebContents* contents = self.arc_webContents;
  NSWindow* window =
      contents ? contents->GetNativeView().GetNativeNSView().window : nil;
  return window ? window.backingScaleFactor
                : NSScreen.mainScreen.backingScaleFactor;
}

- (NSView*)nativeView {
  if (!_hostView) {
    _hostView = [[WebContentsHostView alloc] initWithFrame:NSZeroRect];
    _hostView.owner = self;
    // Chromium's compositor output is a CALayer tree; it only appears on
    // screen inside a layer-backed view hierarchy.
    _hostView.wantsLayer = YES;
    _hostView.autoresizesSubviews = YES;
    if (content::WebContents* contents = self.arc_webContents) {
      NSView* contentView = contents->GetNativeView().GetNativeNSView();
      // Content hides the view of initially hidden contents until a views
      // host shows it; here the host view's own placement decides.
      contentView.hidden = NO;
      [_hostView addSubview:contentView];
      [self arc_layoutContentView];
    }
  }
  return _hostView;
}

// Pane host views (split view, peek, Little Arc) take the page's view while
// attached; detaching returns it to nativeView.
- (NSView*)createPaneHostView {
  WebContentsHostView* pane = [[WebContentsHostView alloc] initWithFrame:NSZeroRect];
  pane.owner = self;
  pane.wantsLayer = YES;
  pane.autoresizesSubviews = YES;
  return pane;
}

- (void)arc_moveContentViewTo:(NSView*)host {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || !host) {
    return;
  }
  NSView* contentView = contents->GetNativeView().GetNativeNSView();
  if (contentView.superview == host) {
    return;
  }
  [contentView removeFromSuperview];
  contentView.hidden = NO;
  [host addSubview:contentView];
  [self arc_layoutContentView];
}

- (void)attachToPaneHostView:(id)paneHostView {
  if ([paneHostView isKindOfClass:[NSView class]]) {
    [self arc_moveContentViewTo:paneHostView];
  }
}

- (void)detachFromPaneHostView:(id)paneHostView {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || ![paneHostView isKindOfClass:[NSView class]] ||
      contents->GetNativeView().GetNativeNSView().superview != paneHostView) {
    return;
  }
  [self arc_moveContentViewTo:self.nativeView];
}

// A new tab with this one's history, in the same browser; the app places it.
- (ArcWebContents*)clone {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return nil;
  }
  std::unique_ptr<content::WebContents> copy = contents->Clone();
  content::WebContents* raw = copy.get();
  ArcWebContents* wrapper =
      [[ArcWebContents alloc] initArcWithWebContents:std::move(copy)
                                             context:_arc_context
                                             browser:_browser];
  [_browser takeOwnershipOfWebContents:wrapper];
  [wrapper arc_updateNavigationState];
  raw->GetController().LoadIfNecessary();
  return wrapper;
}

- (void)captureViewport:(void (^)(NSImage*))viewport {
  void (^completion)(NSImage*) = [viewport copy];
  content::WebContents* contents = self.arc_webContents;
  content::RenderWidgetHostView* view =
      contents ? contents->GetRenderWidgetHostView() : nullptr;
  if (!view) {
    ArcPostCompletion(completion, ^{
      completion(nil);
    });
    return;
  }
  view->CopyFromSurface(
      gfx::Rect(), gfx::Size(), base::Seconds(5),
      base::BindOnce(^(const content::CopyFromSurfaceResult& result) {
        NSImage* image =
            result.has_value() ? skia::SkBitmapToNSImage(result->bitmap) : nil;
        ArcPostCompletion(completion, ^{
          completion(image);
        });
      }));
}

- (void)setUIDelegate:(id<ArcWebContentsUIDelegate>)uIDelegate {
  _uiDelegate = uIDelegate;
}

- (void)setNavigationDelegate:
    (id<ArcWebContentsNavigationDelegate>)navigationDelegate {
  _navigationDelegate = navigationDelegate;
}

- (void)setTopBandColorDelegate:
    (id<ArcWebContentsTopBandColorDelegate>)topBandColorDelegate {
  _topBandColorDelegate = topBandColorDelegate;
}

- (void)stop {
  if (content::WebContents* contents = self.arc_webContents) {
    contents->Stop();
  }
}

- (void)close {
  [self arc_closeNotifyingDelegate];
}

- (void)closeWithForegroundCommitTiming:(NSInteger)foregroundCommitTiming {
  [self arc_closeNotifyingDelegate];
}

- (void)arc_seedFromPendingEntry {
  content::WebContents* contents = self.arc_webContents;
  content::NavigationEntry* entry =
      contents ? contents->GetController().GetVisibleEntry() : nullptr;
  if (!entry) {
    return;
  }
  self.url = net::NSURLWithGURL(arc::ChromeURLToAlias(entry->GetURL()));
  NSString* title = base::SysUTF16ToNSString(entry->GetTitleForDisplay());
  if (title.length) {
    self.title = title;
  }
  // Integration report 005: the app reads canGoBack in the restore callback,
  // before the restored entry commits.
  content::NavigationController& controller = contents->GetController();
  int index = controller.GetCurrentEntryIndex();
  self.canGoBack = index > 0;
  self.canGoForward = index >= 0 && index < controller.GetEntryCount() - 1;
  self.backForwardList =
      [[ArcBackForwardList alloc] initArcWithWebContents:contents];
}

// Integration report 024: extension tab ids are the contents' session ids.
- (void)arc_adoptTabIdAsSessionId {
  SessionID tab_id = sessions::SessionTabHelper::IdForTab(_contents.get());
  if (tab_id.is_valid()) {
    _sessionId = [[ArcSessionID alloc] initArcWithSessionID:tab_id];
  }
}

- (void)arc_setSessionId:(ArcSessionID*)sessionId {
  _sessionId = sessionId;
}

- (void)arc_setBrowser:(ArcBrowser*)browser {
  _browser = browser;
  arc::SetExtensionWindowForTab(self.arc_webContents, browser);
}

- (void)arc_closeNotifyingDelegate {
  if (_closed) {
    return;
  }
  id<ArcWebContentsUIDelegate> delegate =
      arc::IsShuttingDown() ? nil : _uiDelegate;
  content::WebContents* contents = self.arc_webContents;
  BOOL pageClosedPopup = _closeRequestedByPage && contents &&
                         contents->HasOpener();
  NSInteger restoreId =
      pageClosedPopup ? -1 : [_browser arc_webContentsWillClose:self];
  if ([delegate respondsToSelector:@selector(webContentsClosingImminent:
                                                         withSessionID:)]) {
    [delegate webContentsClosingImminent:self withSessionID:self.sessionId];
  }
  arc::CloseDocumentPictureInPictureForOpener(self);
  [self arc_destroyWebContents];
  if ([delegate respondsToSelector:@selector(webContents:
                                       didCloseWithSessionID:)]) {
    [delegate webContents:self
        didCloseWithSessionID:[[ArcSessionID alloc] initWithID:restoreId]];
  }
  if (delegate) {
    [_mediaSession arc_sendPiPControllerDestroyedNow];
  }
  [_browser arc_webContentsDidClose:self];
}

- (void)arc_destroyWebContents {
  if (_closed) {
    return;
  }
  _closed = YES;
  _claimedForBrowserUse = NO;
  if (_contents) {
    [WrapperRegistry()
        removeObjectForKey:[NSValue valueWithPointer:_contents.get()]];
    [_contents->GetNativeView().GetNativeNSView() removeFromSuperview];
  }
  [_hostView.subviews makeObjectsPerformSelector:@selector(removeFromSuperview)];
  _downloadCloseObserver.reset();
  _downloadOnlyCloseFallbackPending = NO;
  _embedderTab.reset();
  _bridge.reset();
  _contents = nullptr;
  _ownedWebContents.reset();
}

// Only reached for contents the engine does not own; owned ones are destroyed
// in arc_destroyWebContents after the bridge is gone.
- (void)arc_webContentsDestroyed {
  [self arc_destroyWebContents];
}

- (ArcBrowser*)arc_browser {
  return _browser;
}

- (id<ArcWebContentsUIDelegate>)arc_uiDelegate {
  return _uiDelegate;
}

- (id<ArcWebContentsNavigationDelegate>)arc_navigationDelegate {
  return _navigationDelegate;
}

- (void)arc_beginNavigationCall {
  if (_navigationCallDepth++ == 0) {
    _startedNavigation = nil;
  }
}

- (ArcNavigation*)arc_endNavigationCall {
  ArcNavigation* started = _startedNavigation;
  if (--_navigationCallDepth == 0) {
    _startedNavigation = nil;
    if (_queuedCallbacks.count) {
      [self arc_scheduleQueuedCallbacks];
    }
  }
  return started;
}

- (void)arc_scheduleQueuedCallbacks {
  if (_queueFlushScheduled) {
    return;
  }
  _queueFlushScheduled = YES;
  __weak ArcWebContents* weakSelf = self;
  ArcPostToMain(^{
    [weakSelf arc_flushQueuedCallbacks];
  });
}

- (void)arc_flushQueuedCallbacks {
  _queueFlushScheduled = NO;
  while (_queuedCallbacks.count && !_navigationCallDepth) {
    dispatch_block_t callback = _queuedCallbacks.firstObject;
    [_queuedCallbacks removeObjectAtIndex:0];
    callback();
  }
}

// Runs `callback` now, or after earlier deferred callbacks when a navigation
// call is on the stack or still has callbacks queued.
- (void)arc_emit:(dispatch_block_t)callback {
  if (arc::IsShuttingDown()) {
    return;
  }
  if (!_navigationCallDepth && !_queuedCallbacks.count) {
    callback();
    return;
  }
  if (!_queuedCallbacks) {
    _queuedCallbacks = [NSMutableArray array];
  }
  [_queuedCallbacks addObject:[callback copy]];
  if (!_navigationCallDepth) {
    [self arc_scheduleQueuedCallbacks];
  }
}

- (void)arc_notifyObservers:(SEL)selector navigation:(ArcNavigation*)navigation {
  [self arc_emit:^{
    for (id observer in [self->_navigationController arc_observers]) {
      if ([observer respondsToSelector:selector]) {
        ((void (*)(id, SEL, ArcWebContents*, ArcNavigation*))objc_msgSend)(
            observer, selector, self, navigation);
      }
    }
  }];
}

- (void)arc_updateNavigationState {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return;
  }
  self.url = net::NSURLWithGURL(
      arc::ChromeURLToAlias(contents->GetLastCommittedURL()));
  // A page restored from the back/forward cache sets no new title.
  NSString* title = base::SysUTF16ToNSString(contents->GetTitle());
  if (![title isEqualToString:self.title ?: @""]) {
    self.title = title;
  }
  [self arc_backForwardListChanged];
}

// Every change sends canGoBack/canGoForward and a new list object, also when
// nothing changed (runtime-observations.md 7.4).
- (void)arc_backForwardListChanged {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return;
  }
  self.canGoBack = contents->GetController().CanGoBack();
  self.canGoForward = contents->GetController().CanGoForward();
  self.backForwardList =
      [[ArcBackForwardList alloc] initArcWithWebContents:contents];
}

- (void)arc_didStartLoading {
  self.isLoading = YES;
  self.loadProgress = 0.1;
  [self arc_updateFrozenState];
}

- (void)arc_didStopLoading {
  self.loadProgress = 1.0;
  self.isLoading = NO;
  [self arc_updateFrozenState];
  [self arc_watchPDFRendering];
  if (_pendingNavigation) {
    ArcNavigation* navigation = _pendingNavigation;
    _pendingNavigation = nil;
    [self arc_notifyObservers:@selector(webContents:didFinishNavigation:)
                   navigation:navigation];
    [self arc_emit:^{
      [self->_thumbnailsGenerator arc_deliverThumbnailIfObserved];
    }];
  }
}

// A full-page PDF reports didFinishPDFRendering: once per document, when
// Chromium's PDF viewer has loaded it.
- (void)arc_watchPDFRendering {
  content::WebContents* contents = self.arc_webContents;
  NSInteger document = static_cast<NSInteger>(self.navigationID) + 1;
  if (!contents || _pdfWatchedDocument == document) {
    return;
  }
  pdf::PDFDocumentHelper* helper =
      pdf::PDFDocumentHelper::MaybeGetForFullPagePdf(*contents);
  if (!helper) {
    if (contents->GetContentsMimeType() == "application/pdf" &&
        _pdfRetries++ < 20) {
      __weak ArcWebContents* weakSelf = self;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC),
                     dispatch_get_main_queue(), ^{
                       [weakSelf arc_watchPDFRendering];
                     });
    }
    return;
  }
  _pdfRetries = 0;
  _pdfWatchedDocument = document;
  __weak ArcWebContents* weakSelf = self;
  helper->RegisterForDocumentLoadComplete(base::BindOnce(^{
    ArcWebContents* strongSelf = weakSelf;
    if (!strongSelf || strongSelf.arc_isClosed ||
        static_cast<NSInteger>(strongSelf.navigationID) + 1 != document) {
      return;
    }
    id<ArcWebContentsUIDelegate> ui = strongSelf.arc_uiDelegate;
    if ([ui respondsToSelector:@selector(webContents:didFinishPDFRendering:)]) {
      [strongSelf arc_emit:^{
        [ui webContents:strongSelf didFinishPDFRendering:strongSelf.pdfController];
      }];
    }
  }));
}

- (void)arc_loadProgressChanged:(double)progress {
  self.loadProgress = progress;
}

- (void)arc_titleChanged {
  if (content::WebContents* contents = self.arc_webContents) {
    self.title = base::SysUTF16ToNSString(contents->GetTitle());
  }
}

- (void)arc_didStartNavigation:(content::NavigationHandle*)handle {
  ArcNavigation* navigation =
      [[ArcNavigation alloc] initArcWithNavigationHandle:handle];
  if (_navigationCallDepth && !_startedNavigation) {
    _startedNavigation = navigation;
  }
  if (handle->IsSameDocument()) {
    [self arc_notifyObservers:@selector(webContents:didStartInPageNavigation:)
                   navigation:navigation];
    return;
  }
  if (handle->IsFormSubmission()) {
    [self arc_setHasDirtyTextField:NO];
  }
  _builtinPageVirtualURL = GURL();
  content::WebContents* contents = self.arc_webContents;
  if (!self.isLoading && contents && contents->IsLoading()) {
    [self arc_didStartLoading];
  }
  content::NavigationEntry* pending =
      contents ? contents->GetController().GetPendingEntry() : nullptr;
  if (handle->IsInPrimaryMainFrame() &&
      handle->GetURL().SchemeIs(content::kChromeUIScheme) && pending) {
    _builtinPageVirtualURL = pending->GetVirtualURL();
  }
  [self arc_statusTextChanged:@""];
  [self arc_notifyObservers:@selector(webContents:didStartProvisionalNavigation:)
                 navigation:navigation];
}

- (void)arc_askExtensionGroupId {
  [self arc_emit:^{
    ArcBrowser* browser = self->_browser;
    id<ArcBrowserDelegate> delegate = browser.arc_delegate;
    if (self.sessionId.identifier >= 0 &&
        [delegate respondsToSelector:@selector(browser:
                                         extensionGroupIdForTabWithSessionId:)]) {
      self->_extensionGroupId = [delegate browser:browser
             extensionGroupIdForTabWithSessionId:self.sessionId.identifier];
    }
  }];
}

- (void)arc_didFinishNavigation:(content::NavigationHandle*)handle {
  ArcNavigation* navigation =
      [[ArcNavigation alloc] initArcWithNavigationHandle:handle];
  if (!handle->HasCommitted()) {
    if (handle->IsDownload()) {
      // Integration report 003, finding 5: no failure for a navigation that
      // became a download, and a tab opened only for it goes away.
      content::WebContents* contents = self.arc_webContents;
      content::NavigationEntry* entry =
          contents ? contents->GetController().GetLastCommittedEntry() : nullptr;
      if (handle->IsInPrimaryMainFrame() && (!entry || entry->IsInitialEntry())) {
        [self arc_watchDownloadOnlyClose];
      }
      return;
    }
    if (handle->GetNetErrorCode() != net::OK) {
      [self arc_reportBuiltinPageFailure:handle];
      [self arc_failProvisionalNavigation:navigation
                                    error:handle->GetNetErrorCode()];
    }
    return;
  }
  [self arc_updateNavigationState];
  // runtime-observations.md 18.4: an unknown arc:// host shows the error
  // page but is reported as a provisional failure.
  if (handle->IsErrorPage() && !handle->IsSameDocument() &&
      handle->IsInPrimaryMainFrame() &&
      handle->GetURL().SchemeIs(content::kChromeUIScheme)) {
    self.navigationID = self.navigationID + 1;
    [self arc_resetPerDocumentState];
    [self arc_reportBuiltinPageFailure:handle];
    [self arc_failProvisionalNavigation:navigation
                                  error:handle->GetNetErrorCode()];
    return;
  }
  if (handle->IsSameDocument()) {
    [self arc_notifyObservers:@selector(webContents:didFinishInPageNavigation:)
                   navigation:navigation];
    return;
  }
  self.navigationID = self.navigationID + 1;
  [self arc_resetPerDocumentState];
  if (_focusAfterCommit) {
    _focusAfterCommit = NO;
    [self arc_focusPage];
  }
  self.hadFormOrUserEdits = NO;
  _pdfRetries = 0;
  [self arc_setHasDirtyTextField:NO];
  _dirtyQuery++;
  self.selectedText = nil;
  [self arc_askExtensionGroupId];
  [self arc_notifyObservers:@selector(webContents:didCommitNavigation:)
                 navigation:navigation];
  if (handle->IsErrorPage()) {
    [self arc_notifyObservers:@selector(webContents:didFailNavigation:)
                   navigation:navigation];
    return;
  }
  if (self.isLoading) {
    _pendingNavigation = navigation;
  } else {
    [self arc_notifyObservers:@selector(webContents:didFinishNavigation:)
                   navigation:navigation];
  }
}

- (void)arc_failProvisionalNavigation:(ArcNavigation*)navigation
                                error:(int)netError {
  NSError* error = [NSError
      errorWithDomain:ArcErrorDomain
                 code:netError
             userInfo:@{
               NSURLErrorFailingURLStringErrorKey : navigation.url ?: @""
             }];
  [self arc_emit:^{
    for (id observer in [self->_navigationController arc_observers]) {
      if ([observer respondsToSelector:@selector
                    (webContents:didFailProvisionalNavigation:withError:)]) {
        [observer webContents:self
            didFailProvisionalNavigation:navigation
                               withError:error];
      }
    }
  }];
}

// runtime-observations.md 18.4: after a failed builtin page stock reports the
// typed page as arc://<host>/ and then the loaded chrome:// URL as the title
// (`chrome://new-tab-page/` for arc://newtab).
- (void)arc_reportBuiltinPageFailure:(content::NavigationHandle*)handle {
  GURL virtualURL = _builtinPageVirtualURL;
  _builtinPageVirtualURL = GURL();
  if (!handle->IsInPrimaryMainFrame() || handle->IsRendererInitiated() ||
      !handle->GetURL().SchemeIs(content::kChromeUIScheme)) {
    return;
  }
  if (!virtualURL.is_valid()) {
    virtualURL = handle->GetURL();
  }
  self.url = net::NSURLWithGURL(arc::ChromeURLToAlias(virtualURL));
  self.title = base::SysUTF8ToNSString(handle->GetURL().spec());
}

// Stock's engine sets these through their setters for every committed
// document (integration report 002, finding 8; runtime-observations.md 7.4):
// the favicon driver then delivers the new page's icon.
- (void)arc_resetPerDocumentState {
  content::WebContents* contents = self.arc_webContents;
  self.favicon =
      contents && arc::UsesProductFavicon(contents->GetLastCommittedURL())
          ? NSApp.applicationIconImage
          : nil;
  self.tabTraits = [NSMutableIndexSet indexSet];
  self.hasFocus = self.hasFocus;
  if (self.state != 2) {
    self.state = 0;
  }
}

- (void)arc_visibilityChanged:(content::Visibility)visibility {
  self.visibility = static_cast<NSInteger>(visibility);
  [self arc_updateFrozenState];
  arc::ExtensionWindowsTabVisibilityChanged(_browser, self);
}

- (void)arc_themeColorChanged {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return;
  }
  ArcColor* color = ArcColorFromSkColor(contents->GetThemeColor());
  ArcColor* current = self.themeColor;
  if (!color && !current) {
    return;
  }
  if (color && current && color.r == current.r && color.g == current.g &&
      color.b == current.b && color.a == current.a) {
    return;
  }
  self.themeColor = color;
}

- (void)arc_keyConsumed:(const blink::WebKeyboardEvent&)event {
  NSEventModifierFlags flags = 0;
  int modifiers = event.GetModifiers();
  if (modifiers & blink::WebInputEvent::kShiftKey) {
    flags |= NSEventModifierFlagShift;
  }
  if (modifiers & blink::WebInputEvent::kControlKey) {
    flags |= NSEventModifierFlagControl;
  }
  if (modifiers & blink::WebInputEvent::kAltKey) {
    flags |= NSEventModifierFlagOption;
  }
  if (modifiers & blink::WebInputEvent::kMetaKey) {
    flags |= NSEventModifierFlagCommand;
  }
  if (modifiers & blink::WebInputEvent::kCapsLockOn) {
    flags |= NSEventModifierFlagCapsLock;
  }
  int key = event.native_key_code;
  NSUInteger type = static_cast<NSUInteger>(event.GetType()) -
                    static_cast<NSUInteger>(blink::WebInputEvent::Type::kRawKeyDown);
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if (![ui respondsToSelector:@selector
           (webContents:didConsumeKey:withModifierFlags:underlyingEventType:)]) {
    return;
  }
  [self arc_emit:^{
    [ui webContents:self
            didConsumeKey:key
        withModifierFlags:static_cast<int>(flags)
      underlyingEventType:type];
  }];
}

// Integration report 003 finding 1: like Chrome after an omnibox load, a page
// the app loads takes keyboard focus once its navigation commits, if it is
// shown in a window then.
- (void)arc_requestFocusAfterCommit {
  _focusAfterCommit = YES;
}

- (void)arc_focusPage {
  content::WebContents* contents = self.arc_webContents;
  NSView* contentView =
      contents ? contents->GetNativeView().GetNativeNSView() : nil;
  if (!contentView.window || contentView.isHiddenOrHasHiddenAncestor) {
    return;
  }
  contents->Focus();
}

- (void)arc_backgroundColorChanged {
  if (content::WebContents* contents = self.arc_webContents) {
    self.rootBackgroundColor =
        ArcColor4fFromSkColor(contents->GetBackgroundColor());
  }
}

- (void)arc_focusChanged:(BOOL)focused {
  self.hasFocus = focused;
}

- (void)arc_firstVisuallyNonEmptyPaint {
  self.isReadyToDisplay = YES;
}

- (void)arc_statusTextChanged:(NSString*)text {
  NSString* status = [text copy] ?: @"";
  [self arc_emit:^{
    id<ArcWebContentsUIDelegate> ui = self->_uiDelegate;
    if ([ui respondsToSelector:@selector(webContents:didChangeStatusText:)]) {
      [ui webContents:self didChangeStatusText:status];
    }
  }];
}

- (void)arc_renderViewReady {
  [self arc_emit:^{
    id<ArcWebContentsUIDelegate> ui = self->_uiDelegate;
    if ([ui respondsToSelector:@selector(webContentsRenderViewReady:)]) {
      [ui webContentsRenderViewReady:self];
    }
  }];
}

- (void)arc_renderProcessGone:(base::TerminationStatus)status {
  content::WebContents* contents = self.arc_webContents;
  _errorStatus = [[ArcErrorStatus alloc]
      initArcWithTerminationStatus:static_cast<NSInteger>(status)
                          exitCode:contents ? contents->GetCrashedErrorCode()
                                            : 0];
  self.isLoading = contents && contents->IsLoading();
  self.isReadyToDisplay = NO;
  _frozen = NO;
  [self arc_rendererResponsive];
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if ([ui respondsToSelector:@selector(webContentsProcessGone:)]) {
    [ui webContentsProcessGone:self];
  }
}

- (ArcErrorStatus*)errorStatus {
  content::WebContents* contents = self.arc_webContents;
  if (contents && !contents->IsCrashed()) {
    return nil;
  }
  return _errorStatus;
}

- (void)arc_securityStateChanged {
  content::WebContents* contents = self.arc_webContents;
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if (!contents ||
      ![ui respondsToSelector:@selector(webContents:
                                  didChangeVisibleSecurityState:)]) {
    return;
  }
  std::unique_ptr<security_state::VisibleSecurityState> state =
      security_state::GetVisibleSecurityState(contents);
  ArcSecureContext* context = [[ArcSecureContext alloc]
      initArcWithState:state ? ArcSecureContextState(*state) : 0];
  [self arc_emit:^{
    id<ArcWebContentsUIDelegate> delegate = self->_uiDelegate;
    if ([delegate respondsToSelector:@selector(webContents:
                                          didChangeVisibleSecurityState:)]) {
      [delegate webContents:self didChangeVisibleSecurityState:context];
    }
  }];
}

- (void)arc_audibleChanged:(BOOL)audible {
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if ([ui respondsToSelector:@selector(webContents:didChangeAudibleState:)]) {
    [ui webContents:self didChangeAudibleState:audible];
  }
}

- (void)arc_mutedChanged:(BOOL)muted {
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if ([ui respondsToSelector:@selector(webContents:didChangeMuteState:)]) {
    [ui webContents:self didChangeMuteState:muted];
  }
}

- (BOOL)audible {
  content::WebContents* contents = self.arc_webContents;
  return contents && contents->IsCurrentlyAudible();
}

- (BOOL)muted {
  content::WebContents* contents = self.arc_webContents;
  return contents && contents->IsAudioMuted();
}

- (void)setMuted:(BOOL)muted {
  if (content::WebContents* contents = self.arc_webContents) {
    contents->SetAudioMuted(muted);
  }
}

- (void)arc_selectionChanged:(NSString*)selection {
  self.selectedText = selection.length ? selection : nil;
}

// runtime-observations.md 10.4. The focused element's kind is read from the
// focused frame: 0 none, 1 editable without free text (number, date, ...),
// 2 password field, 3 other free-text field.
- (void)arc_focusedNodeChanged:(BOOL)editable {
  NSInteger query = ++_focusQuery;
  if (!editable) {
    [self arc_setFocusedFieldKind:0];
    return;
  }
  if (!self.undoableFieldActive) {
    self.undoableFieldActive = YES;
  }
  content::WebContents* contents = self.arc_webContents;
  content::RenderFrameHost* frame =
      contents ? contents->GetFocusedFrame() : nullptr;
  if (!frame) {
    return;
  }
  static const char16_t kScript[] =
      u"(() => {"
      u"  let e = document.activeElement;"
      u"  while (e && e.shadowRoot && e.shadowRoot.activeElement)"
      u"    e = e.shadowRoot.activeElement;"
      u"  if (!e) return 0;"
      u"  if (e.tagName === 'TEXTAREA') return 3;"
      u"  if (e.tagName === 'INPUT') {"
      u"    const t = (e.type || 'text').toLowerCase();"
      u"    if (t === 'password') return 2;"
      u"    return ['text', 'search', 'url', 'email', 'tel'].includes(t) ? 3 "
      u"                                                                 : 1;"
      u"  }"
      u"  return e.isContentEditable ? 3 : 1;"
      u"})()";
  __weak ArcWebContents* weakSelf = self;
  frame->ExecuteJavaScriptInIsolatedWorld(
      kScript, base::BindOnce(^(base::Value value) {
        ArcWebContents* strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_focusQuery != query) {
          return;
        }
        [strongSelf arc_setFocusedFieldKind:value.is_int() ? value.GetInt()
                                                           : 1];
      }),
      ISOLATED_WORLD_ID_CHROME_INTERNAL);
}

- (void)arc_setFocusedFieldKind:(int)kind {
  BOOL undoable = kind != 0;
  BOOL password = kind == 2;
  BOOL freeform = kind == 2 || kind == 3;
  if (self.undoableFieldActive != undoable) {
    self.undoableFieldActive = undoable;
  }
  if (self.freeformTextFieldActive != freeform) {
    self.freeformTextFieldActive = freeform;
  }
  if (self.passwordTextFieldActive != password) {
    self.passwordTextFieldActive = password;
  }
}

- (void)arc_setHasDirtyTextField:(BOOL)dirty {
  if (self.hasDirtyTextField != dirty) {
    self.hasDirtyTextField = dirty;
  }
}

- (void)arc_userInteraction:(const blink::WebInputEvent&)event {
  if (!blink::WebInputEvent::IsKeyboardEventType(event.GetType()) ||
      !self.undoableFieldActive) {
    return;
  }
  if (!self.hadFormOrUserEdits) {
    self.hadFormOrUserEdits = YES;
  }
  [self arc_scheduleDirtyTextFieldCheck];
}

// The value only changes after the renderer handled the key, so the check runs
// a little later and once per burst of typing.
- (void)arc_scheduleDirtyTextFieldCheck {
  if (_dirtyCheckScheduled) {
    return;
  }
  _dirtyCheckScheduled = YES;
  __weak ArcWebContents* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC),
                 dispatch_get_main_queue(), ^{
                   ArcWebContents* strongSelf = weakSelf;
                   if (strongSelf) {
                     strongSelf->_dirtyCheckScheduled = NO;
                     [strongSelf arc_checkDirtyTextFields];
                   }
                 });
}

// A text field is dirty when its value is neither empty nor its default value,
// in any frame.
- (void)arc_checkDirtyTextFields {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || arc::IsShuttingDown()) {
    return;
  }
  static const char16_t kScript[] =
      u"(() => {"
      u"  const text = ['text', 'search', 'url', 'email', 'tel', 'password',"
      u"                'number'];"
      u"  for (const e of document.querySelectorAll('input, textarea')) {"
      u"    if (e.tagName === 'INPUT' &&"
      u"        !text.includes((e.type || 'text').toLowerCase())) continue;"
      u"    if (e.value !== '' && e.value !== e.defaultValue) return true;"
      u"  }"
      u"  return false;"
      u"})()";
  NSInteger query = ++_dirtyQuery;
  auto pending = std::make_shared<int>(0);
  auto dirty = std::make_shared<bool>(false);
  std::vector<content::RenderFrameHost*> frames;
  contents->GetPrimaryMainFrame()->ForEachRenderFrameHost(
      [&frames](content::RenderFrameHost* frame) {
        if (frame->IsRenderFrameLive()) {
          frames.push_back(frame);
        }
      });
  if (frames.empty()) {
    return;
  }
  *pending = static_cast<int>(frames.size());
  __weak ArcWebContents* weakSelf = self;
  for (content::RenderFrameHost* frame : frames) {
    frame->ExecuteJavaScriptInIsolatedWorld(
        kScript, base::BindOnce(^(base::Value value) {
          if (value.is_bool() && value.GetBool()) {
            *dirty = true;
          }
          if (--*pending) {
            return;
          }
          ArcWebContents* strongSelf = weakSelf;
          if (strongSelf && strongSelf->_dirtyQuery == query) {
            [strongSelf arc_setHasDirtyTextField:*dirty];
          }
        }),
        ISOLATED_WORLD_ID_CHROME_INTERNAL);
  }
}

- (void)arc_faviconChanged:(NSImage*)favicon {
  self.favicon = favicon;
}

- (void)arc_zoomChanged:(double)zoomLevel {
  self.zoomLevel = blink::ZoomLevelToZoomFactor(zoomLevel);
}

- (zoom::ZoomController*)arc_zoomController {
  content::WebContents* contents = self.arc_webContents;
  return contents ? zoom::ZoomController::FromWebContents(contents) : nullptr;
}

- (float)zoomFactor {
  zoom::ZoomController* zoom = [self arc_zoomController];
  return zoom ? blink::ZoomLevelToZoomFactor(zoom->GetZoomLevel())
              : self.zoomLevel;
}

// Not in the static spec: the app sends it with 1.1 per Zoom In step
// (integration report 001, finding 3). setZoomLevel: only records the KVO
// value the app reports back.
- (void)setZoomFactor:(float)zoomFactor {
  zoom::ZoomController* zoom = [self arc_zoomController];
  if (zoom && zoomFactor > 0) {
    zoom->SetZoomLevel(blink::ZoomFactorToZoomLevel(zoomFactor));
  }
}

// Integration report 041: page scale (pinch), not the zoom factor.
- (BOOL)isScaleFactorOne {
  return !_bridge || std::abs(_bridge->page_scale_factor() - 1.0f) < 0.001f;
}

- (void)resetZoomAndScaleFactors {
  content::WebContents* contents = self.arc_webContents;
  if (auto* zoom =
          contents ? zoom::ZoomController::FromWebContents(contents) : nullptr) {
    zoom->SetZoomLevel(zoom->GetDefaultZoomLevel());
  }
  if (contents && contents->GetPrimaryMainFrame()->IsRenderFrameLive()) {
    contents->SetPageScale(1.f);
  }
}

- (NSString*)contentsMimeType {
  content::WebContents* contents = self.arc_webContents;
  return contents ? base::SysUTF8ToNSString(contents->GetContentsMimeType())
                  : @"";
}

- (NSString*)rootFrameAccessibilityTreeId {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return nil;
  }
  ui::AXTreeID tree = contents->GetPrimaryMainFrame()->GetAXTreeID();
  return tree == ui::AXTreeIDUnknown()
             ? nil
             : base::SysUTF8ToNSString(tree.ToString());
}

- (BOOL)willRunUnloadEvents {
  content::WebContents* contents = self.arc_webContents;
  return contents && contents->NeedToFireBeforeUnloadOrUnloadEvents();
}

- (NSNumber*)diagnosticId {
  return _diagnosticId;
}

- (int)javascriptPopupsDisplayedCount {
  return _javascriptPopupsDisplayedCount;
}

- (void)arc_javascriptPopupShown {
  _javascriptPopupsDisplayedCount++;
}

// Each find: call gets exactly one completion: the final result of its own
// request, or the latest known result when a newer request supersedes it.
- (void)find:(id)find
        forward:(BOOL)forward
      matchCase:(BOOL)matchCase
      findMatch:(BOOL)match
     completion:(void (^)(ArcFindResult*))completion {
  void (^callback)(ArcFindResult*) = [completion copy];
  content::WebContents* contents = self.arc_webContents;
  auto* helper =
      contents ? find_in_page::FindTabHelper::FromWebContents(contents)
               : nullptr;
  NSString* text = [find isKindOfClass:[NSString class]] ? find : @"";
  [self arc_flushFindCompletions];
  if (!helper || !text.length) {
    if (helper) {
      helper->StopFinding(find_in_page::SelectionAction::kKeep);
    }
    ArcFindResult* empty = [[ArcFindResult alloc] initArcWithNumMatches:0
                                                     activeMatchOrdinal:-1];
    ArcPostCompletion(callback, ^{
      callback(empty);
    });
    return;
  }
  if (callback) {
    if (!_findCompletions) {
      _findCompletions = [NSMutableArray array];
    }
    [_findCompletions addObject:callback];
  }
  helper->StartFinding(base::SysNSStringToUTF16(text), forward, matchCase,
                       match);
}

- (ArcFindResult*)arc_currentFindResult {
  content::WebContents* contents = self.arc_webContents;
  auto* helper =
      contents ? find_in_page::FindTabHelper::FromWebContents(contents)
               : nullptr;
  if (!helper) {
    return [[ArcFindResult alloc] initArcWithNumMatches:0 activeMatchOrdinal:-1];
  }
  const find_in_page::FindNotificationDetails& details = helper->find_result();
  return [[ArcFindResult alloc]
      initArcWithNumMatches:std::max(details.number_of_matches(), 0)
         activeMatchOrdinal:details.active_match_ordinal() > 0
                                ? details.active_match_ordinal()
                                : -1];
}

- (void)arc_flushFindCompletions {
  if (!_findCompletions.count) {
    return;
  }
  NSArray<void (^)(ArcFindResult*)>* completions = _findCompletions;
  _findCompletions = nil;
  ArcFindResult* result = [self arc_currentFindResult];
  for (void (^completion)(ArcFindResult*) in completions) {
    ArcPostCompletion(completion, ^{
      completion(result);
    });
  }
}

- (void)arc_findResultAvailable {
  content::WebContents* contents = self.arc_webContents;
  auto* helper =
      contents ? find_in_page::FindTabHelper::FromWebContents(contents)
               : nullptr;
  if (helper && helper->find_result().final_update()) {
    [self arc_flushFindCompletions];
  }
}

- (void)stopFind {
  [self arc_flushFindCompletions];
  content::WebContents* contents = self.arc_webContents;
  if (auto* helper = contents ? find_in_page::FindTabHelper::FromWebContents(
                                    contents)
                              : nullptr) {
    helper->StopFinding(find_in_page::SelectionAction::kKeep);
    // Keeping the active match makes it the page's selection.
    arc::FetchPageEvents(contents);
  }
}

// Runs in the page's main world, where the app's scripts share state
// (runtime-observations.md 10.3; `reason` is diagnostic only). The result is
// the JSON form of the value (undefined and null give @"null"), and the BOOL
// reports success.
- (void)executeJavascript:(id)javascript
                   reason:(id)reason
               completion:(void (^)(NSString*, BOOL))completion {
  void (^callback)(NSString*, BOOL) = [completion copy];
  content::WebContents* contents = self.arc_webContents;
  NSString* script = [javascript isKindOfClass:[NSString class]] ? javascript : nil;
  if (!contents || !script) {
    ArcPostCompletion(callback, ^{
      callback(nil, NO);
    });
    return;
  }
  contents->GetPrimaryMainFrame()->ExecuteJavaScriptForTests(
      base::SysNSStringToUTF16(script),
      base::BindOnce(^(base::Value value) {
        std::optional<std::string> json = base::WriteJson(value);
        NSString* result = json ? base::SysUTF8ToNSString(*json) : @"null";
        ArcPostCompletion(callback, ^{
          callback(result, json.has_value());
        });
      }),
      content::ISOLATED_WORLD_ID_GLOBAL);
}

- (void)executeJavascript:(id)javascript completion:(id)completion {
  void (^callback)(NSString*, BOOL) = completion;
  [self executeJavascript:javascript reason:nil completion:callback];
}

- (ArcFreezingVoteToken*)emitFreezingVote:(NSInteger)emitFreezingVote {
  ArcFreezingVoteToken* token =
      [[ArcFreezingVoteToken alloc] initArcWithOwner:self type:emitFreezingVote];
  if (!_freezingVotes) {
    _freezingVotes = [NSHashTable hashTableWithOptions:NSPointerFunctionsStrongMemory];
  }
  [_freezingVotes addObject:token];
  [self arc_updateFrozenState];
  return token;
}

// runtime-observations.md 10.8: vote 1 keeps the page running, vote 0 asks
// for it to be frozen. A page is frozen only while not visible (hidden or
// occluded, as performance_manager's freezing policy decides), asked for by a
// vote 0 and not held by a vote 1. Content unfreezes a page that is shown.
// A page that is loading, or has not committed a document yet, is not frozen:
// its commit would wait in the frozen renderer until the page is shown, which
// left a restored tab dead in an occluded window (integration report 029).
- (void)arc_updateFrozenState {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return;
  }
  if (contents->GetVisibility() == content::Visibility::VISIBLE) {
    _frozen = NO;
    return;
  }
  content::NavigationEntry* committed =
      contents->GetController().GetLastCommittedEntry();
  BOOL mustRun = contents->IsLoading() ||
                 contents->GetController().NeedsReload() ||
                 contents->GetController().IsInitialNavigation() ||
                 !committed || committed->IsInitialEntry();
  BOOL keepRunning = NO;
  BOOL freeze = NO;
  for (ArcFreezingVoteToken* token in _freezingVotes) {
    keepRunning |= token.arc_type == 1;
    freeze |= token.arc_type == 0;
  }
  BOOL frozen = freeze && !keepRunning && !mustRun;
  if (frozen == _frozen) {
    return;
  }
  _frozen = frozen;
  contents->SetPageFrozen(frozen);
}

// Display names in the browser locale, as stock sends them (@"English").
// With translation not offered for the page, targetLanguage is @"" and
// isTranslateEnabled NO (runtime-observations.md 10.16, integration report
// 001 item 7). TranslateManager has decided by the time observers run.
- (void)arc_languageDetermined:
    (const translate::LanguageDetectionDetails&)details {
  content::WebContents* contents = self.arc_webContents;
  ChromeTranslateClient* client =
      contents ? ChromeTranslateClient::FromWebContents(contents) : nullptr;
  translate::TranslateManager* manager =
      client ? client->GetTranslateManager() : nullptr;
  if (!manager) {
    return;
  }
  // Stock sends nothing when no language was determined
  // (runtime-observations.md 15.5).
  if (details.adopted_language.empty() ||
      details.adopted_language == language_detection::kUnknownLanguageCode) {
    return;
  }
  std::string locale = g_browser_process->GetApplicationLocale();
  NSString* source = base::SysUTF16ToNSString(l10n_util::GetDisplayNameForLocale(
      details.adopted_language, locale, true));
  BOOL enabled = manager->GetLanguageState()->translate_enabled() &&
                 arc::TranslateKeyConfigured();
  NSString* target =
      enabled ? base::SysUTF16ToNSString(l10n_util::GetDisplayNameForLocale(
                    manager->GetTargetLanguageForDisplay(
                        client->GetTranslatePrefs().get(), nullptr),
                    locale, true))
              : @"";
  BOOL pending = manager->GetLanguageState()->translation_pending();
  [self arc_emit:^{
    id<ArcWebContentsUIDelegate> ui = self->_uiDelegate;
    if ([ui respondsToSelector:@selector
            (webContents:
                didDetermineSourceLanguage:isTranslateEnabled:targetLanguage:isTranslationPending:)]) {
      [ui webContents:self
          didDetermineSourceLanguage:source
                  isTranslateEnabled:enabled
                      targetLanguage:target
                isTranslationPending:pending];
    }
  }];
}

- (NSArray*)arc_supportedTranslateLanguages {
  std::vector<std::string> codes;
  translate::TranslateDownloadManager::GetSupportedLanguages(true, &codes);
  std::string locale = g_browser_process->GetApplicationLocale();
  NSMutableArray<NSString*>* names = [NSMutableArray array];
  for (const std::string& code : codes) {
    [names addObject:base::SysUTF16ToNSString(
                         l10n_util::GetDisplayNameForLocale(code, locale, true))];
  }
  return names;
}

- (void)arc_freezingVoteCleared:(ArcFreezingVoteToken*)token {
  [_freezingVotes removeObject:token];
  [self arc_updateFrozenState];
}

- (void)discard {
  if (_closed) {
    return;
  }
  self.state = 2;
  [self arc_closeNotifyingDelegate];
}

- (BOOL)arc_contextMenusDisallowed {
  return _contextMenusDisallowed;
}

- (void)arc_activate {
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if ([ui respondsToSelector:@selector(webContentsActivate:)]) {
    [ui webContentsActivate:self];
  }
}

- (void)arc_requestClose {
  _closeRequestedByPage = YES;
  ArcPostToMain(^{
    [self arc_closeNotifyingDelegate];
  });
}

- (void)arc_watchDownloadOnlyClose {
  content::WebContents* contents = self.arc_webContents;
  Profile* profile = _arc_context.arc_profile;
  content::DownloadManager* manager =
      profile ? profile->GetDownloadManager() : nullptr;
  if (!contents || !manager) {
    [self arc_requestClose];
    return;
  }
  if (!_downloadCloseObserver) {
    _downloadCloseObserver =
        std::make_unique<arc::DownloadPopupCloseObserver>(manager, contents, self);
  }
  if (_downloadCloseObserver->saw_download()) {
    return;
  }
  _downloadOnlyCloseFallbackPending = YES;
  __weak ArcWebContents* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   ArcWebContents* strongSelf = weakSelf;
                   if (!strongSelf ||
                       !strongSelf->_downloadOnlyCloseFallbackPending) {
                     return;
                   }
                   strongSelf->_downloadOnlyCloseFallbackPending = NO;
                   if (!strongSelf->_downloadCloseObserver ||
                       !strongSelf->_downloadCloseObserver->saw_download()) {
                     [strongSelf arc_requestClose];
                   }
                 });
}

- (void)arc_enterFullscreen:(int64_t)displayId origin:(NSString*)origin {
  _fullscreen = YES;
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if ([ui respondsToSelector:@selector
          (webContentsDidRequestEnterFullscreen:withDisplayId:requestingOrigin:)]) {
    [ui webContentsDidRequestEnterFullscreen:self
                               withDisplayId:static_cast<NSInteger>(displayId)
                            requestingOrigin:origin];
  }
  id<ArcBrowserDelegate> browser_delegate = self.arc_browser.arc_delegate;
  if ([browser_delegate respondsToSelector:@selector(browser:didChangeFullscreenState:initiatedBy:)]) {
    [browser_delegate browser:self.arc_browser
      didChangeFullscreenState:YES
                   initiatedBy:2];
  }
}

- (void)arc_exitFullscreen {
  if (!_fullscreen) {
    return;
  }
  _fullscreen = NO;
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if ([ui respondsToSelector:@selector(webContentsDidRequestExitFullscreen:)]) {
    [ui webContentsDidRequestExitFullscreen:self];
  }
  id<ArcBrowserDelegate> browser_delegate = self.arc_browser.arc_delegate;
  if ([browser_delegate respondsToSelector:@selector(browser:didChangeFullscreenState:initiatedBy:)]) {
    [browser_delegate browser:self.arc_browser
      didChangeFullscreenState:NO
                   initiatedBy:0];
  }
}

- (BOOL)arc_isFullscreen {
  return _fullscreen;
}

- (void)arc_pointerLockChanged:(BOOL)locked {
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if (![ui respondsToSelector:@selector(webContents:
                                  didChangePointerLock:requestingOrigin:)]) {
    return;
  }
  content::WebContents* contents = self.arc_webContents;
  std::string origin =
      contents ? url::Origin::Create(contents->GetLastCommittedURL()).Serialize()
               : std::string();
  [ui webContents:self
      didChangePointerLock:locked
          requestingOrigin:base::SysUTF8ToNSString(origin)];
}

- (BOOL)isFullscreen {
  return _fullscreen;
}

- (void)exitFullscreen {
  if (content::WebContents* contents = self.arc_webContents) {
    contents->ExitFullscreen(/*will_cause_resize=*/true);
  }
  [self arc_exitFullscreen];
}

// runtime-observations.md 12.2: NO from the delegate means the app did not
// handle the request and the engine shows Chromium's own menu; YES means the
// app showed its own. Always returns YES to Chromium, whose web contents view
// delegate cannot show menus outside a views widget.
- (BOOL)arc_handleContextMenu:(const content::ContextMenuParams&)params
                        frame:(content::RenderFrameHost&)frame {
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  BOOL responds = [ui respondsToSelector:@selector(webContents:
                                             willShowContextMenu:withElement:)];
  LOG(INFO) << "ArcCore: context menu requested (disallowed "
            << _contextMenusDisallowed << ", delegate " << (ui != nil)
            << ", responds " << responds << ")";
  if (_contextMenusDisallowed) {
    return YES;
  }
  NSString* selection = base::SysUTF16ToNSString(params.selection_text);
  self.selectedText = selection.length ? selection : nil;
  BOOL handled = NO;
  if (responds) {
    ArcContextMenuElementInfo* element =
        [[ArcContextMenuElementInfo alloc] initArcWithParams:params];
    ArcMenuModel* model = [self arc_contextMenuModelFor:params];
    _pendingMenuModel = model;
    handled = [ui webContents:self willShowContextMenu:model withElement:element];
    if (handled) {
      // The renderer sends no further context menu requests until the
      // contents is told this one closed.
      __weak ArcWebContents* weakSelf = self;
      __weak ArcMenuModel* weakModel = model;
      model.arc_onClose = ^{
        ArcWebContents* strongSelf = weakSelf;
        if (content::WebContents* contents = strongSelf.arc_webContents) {
          contents->NotifyContextMenuClosed(GURL());
        }
        if (strongSelf && strongSelf->_pendingMenuModel == weakModel) {
          strongSelf->_pendingMenuModel = nil;
        }
      };
    } else {
      _pendingMenuModel = nil;
    }
  }
  if (!handled) {
    arc::ShowNativeContextMenu(frame, params);
  }
  return YES;
}

// The app reads nothing from the items; types follow ui::MenuModel::ItemType.
- (ArcMenuModel*)arc_contextMenuModelFor:
    (const content::ContextMenuParams&)params {
  NSMutableArray<ArcMenuItemModel*>* items = [NSMutableArray array];
  auto add = ^(NSString* label, BOOL enabled, int command) {
    [items addObject:[[ArcMenuItemModel alloc]
                         initArcWithType:ui::MenuModel::TYPE_COMMAND
                                   label:label
                               isEnabled:enabled
                               commandID:command]];
  };
  auto separator = ^{
    [items addObject:[[ArcMenuItemModel alloc]
                         initArcWithType:ui::MenuModel::TYPE_SEPARATOR
                                   label:@""
                               isEnabled:NO
                               commandID:-1]];
  };
  if (params.link_url.is_valid()) {
    add(@"Open Link in New Tab", YES, 50100);
    add(@"Copy Link Address", YES, 50104);
    separator();
  }
  if (params.has_image_contents) {
    add(@"Copy Image", YES, 50122);
    add(@"Copy Image Address", YES, 50121);
    separator();
  }
  if (params.is_editable) {
    add(@"Cut", (params.edit_flags & blink::ContextMenuDataEditFlags::kCanCut) != 0,
        50151);
    add(@"Copy", (params.edit_flags & blink::ContextMenuDataEditFlags::kCanCopy) != 0,
        50150);
    add(@"Paste",
        (params.edit_flags & blink::ContextMenuDataEditFlags::kCanPaste) != 0,
        50152);
  } else if (!params.selection_text.empty()) {
    add(@"Copy", YES, 50150);
  } else {
    add(@"Back", self.canGoBack, 33000);
    add(@"Forward", self.canGoForward, 33001);
    add(@"Reload", YES, 33002);
  }
  return [[ArcMenuModel alloc] initArcWithItems:items];
}

// The return value is a disposition (runtime-observations.md 10.5): 0 do not
// navigate, otherwise where to open. Without a delegate, and for values the
// app's converter would reject, the action's own disposition stands.
- (NSInteger)arc_decidePolicy:(ArcNavigationAction*)action {
  NSInteger own = action.navigationDisposition;
  id<ArcWebContentsNavigationDelegate> delegate = _navigationDelegate;
  if (![delegate respondsToSelector:@selector(webContents:
                                        decidePolicyForNavigationAction:)]) {
    return own;
  }
  NSInteger decision = [delegate webContents:self
              decidePolicyForNavigationAction:action];
  return decision >= arc::kArcDispositionIgnore &&
                 decision <= arc::kArcDispositionMax
             ? decision
             : own;
}

- (ArcNavigationAction*)arc_actionFor:(const GURL&)url
                             referrer:(const GURL&)referrer
                       navigationType:(NSUInteger)type
                          disposition:(NSInteger)disposition {
  NSURL* action_url =
      url.is_valid() ? net::NSURLWithGURL(arc::ChromeURLToAlias(url)) : nil;
  return [[ArcNavigationAction alloc]
      initArcWithURL:action_url
            referrer:referrer.is_valid() ? net::NSURLWithGURL(referrer) : nil
      navigationType:type
         disposition:disposition];
}

- (ArcWebContents*)arc_announceNewContents:
                       (std::unique_ptr<content::WebContents>)contents
                                 targetURL:(const GURL&)targetURL
                            arcDisposition:(NSInteger)disposition {
  ArcWebContents* wrapper =
      [[ArcWebContents alloc] initArcWithWebContents:std::move(contents)
                                             context:_arc_context
                                             browser:_browser];
  [_browser takeOwnershipOfWebContents:wrapper];
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if ([ui respondsToSelector:@selector
          (webContents:didCreateNewWebContent:targetURL:disposition:)]) {
    [ui webContents:self
        didCreateNewWebContent:wrapper
                     targetURL:targetURL.is_valid()
                                   ? net::NSURLWithGURL(
                                         arc::ChromeURLToAlias(targetURL))
                                   : nil
                   disposition:arc::ClampArcDisposition(disposition)];
  } else {
    [wrapper arc_closeNotifyingDelegate];
    return nil;
  }
  return wrapper;
}

// Integration report 042: the app's popup answer gets a type 1 browser of its
// own, announced before its contents, never a tab with disposition 6. Bounds
// are the page's as content adjusted them (has_x/has_y say what was given).
- (ArcWebContents*)arc_openInPopupBrowser:
                       (std::unique_ptr<content::WebContents>)contents
                                targetURL:(const GURL&)targetURL
                            initialBounds:(CGRect)bounds
                   initialOriginSpecified:(BOOL)originSpecified {
  ArcBrowserApplication* application = [ArcBrowserApplication arc_current];
  if (![application.arc_delegate
          respondsToSelector:@selector(didCreateNewBrowser:)]) {
    return [self arc_announceNewContents:std::move(contents)
                               targetURL:targetURL
                          arcDisposition:arc::kArcDispositionNewForegroundTab];
  }
  ArcBrowser* popup = [[ArcBrowser alloc] initArcWithContext:_arc_context
                                                         type:1
                                             windowIdentifier:nil];
  [popup arc_setBrowserCreateParams:[[ArcBrowserCreateParams alloc]
                                        initArcWithInitialBounds:bounds
                                          initialOriginSpecified:originSpecified
                                                         pipSize:CGSizeZero
                                                       userTitle:nil]];
  [application arc_addEngineCreatedBrowser:popup];
  id<ArcBrowserDelegate> delegate = popup.arc_delegate;
  if (!popup.isInitialized ||
      ![delegate respondsToSelector:@selector(browser:
                                        didCreateNewWebContents:isActive:)]) {
    [popup arc_closeNow];
    return nil;
  }
  ArcWebContents* wrapper =
      [[ArcWebContents alloc] initArcWithWebContents:std::move(contents)
                                             context:_arc_context
                                             browser:popup];
  [popup takeOwnershipOfWebContents:wrapper];
  [delegate browser:popup didCreateNewWebContents:wrapper isActive:YES];
  return wrapper;
}

- (content::WebContents*)arc_addNewContents:
                             (std::unique_ptr<content::WebContents>)contents
                                  targetURL:(const GURL&)targetURL
                                disposition:(WindowOpenDisposition)disposition
                                   features:(const blink::mojom::WindowFeatures&)
                                                features {
  content::WebContents* opener = self.arc_webContents;
  if (!opener) {
    return nullptr;
  }
  if (disposition == WindowOpenDisposition::kNewPictureInPicture) {
    return arc::MediaAddDocumentPictureInPicture(self, std::move(contents));
  }
  NSInteger requested = arc::ArcDispositionFromChromium(disposition);
  GURL referrer = opener->GetLastCommittedURL();
  NSInteger decision =
      [self arc_decidePolicy:[self arc_actionFor:targetURL
                                        referrer:referrer
                                  navigationType:arc::kArcNavigationTypeOther
                                     disposition:requested]];
  if (decision == arc::kArcDispositionIgnore) {
    return nullptr;
  }
  if (decision == arc::kArcDispositionCurrentTab) {
    if (targetURL.is_valid()) {
      content::NavigationController::LoadURLParams load(targetURL);
      load.referrer = content::Referrer(referrer,
                                        network::mojom::ReferrerPolicy::kDefault);
      load.transition_type = ui::PAGE_TRANSITION_LINK;
      load.is_renderer_initiated = true;
      load.initiator_origin = opener->GetPrimaryMainFrame()->GetLastCommittedOrigin();
      opener->GetController().LoadURLWithParams(load);
    }
    return nullptr;
  }
  content::WebContents* raw = contents.get();
  ArcWebContents* wrapper =
      decision == arc::kArcDispositionPopup
          ? [self arc_openInPopupBrowser:std::move(contents)
                               targetURL:targetURL
                           initialBounds:CGRectMake(features.bounds.x(),
                                                    features.bounds.y(),
                                                    features.bounds.width(),
                                                    features.bounds.height())
                  initialOriginSpecified:features.has_x || features.has_y]
          : [self arc_announceNewContents:std::move(contents)
                                targetURL:targetURL
                           arcDisposition:decision];
  return wrapper ? raw : nullptr;
}

// Links opened with a disposition other than the current tab (modifier
// clicks, context menu items, engine-opened URLs).
- (content::WebContents*)arc_openURL:(const content::OpenURLParams&)params
                              source:(content::WebContents*)source {
  return [self arc_openURL:params
                    source:source
            arcDisposition:arc::ArcDispositionFromChromium(params.disposition)];
}

- (content::WebContents*)arc_openURL:(const content::OpenURLParams&)params
                              source:(content::WebContents*)source
                      arcDisposition:(NSInteger)requested {
  NSInteger decision = [self
      arc_decidePolicy:[self arc_actionFor:params.url
                                  referrer:params.referrer.url
                            navigationType:arc::ArcNavigationTypeFromTransition(
                                               params.transition,
                                               params.post_data != nullptr)
                               disposition:requested]];
  if (decision == arc::kArcDispositionIgnore) {
    return nullptr;
  }
  if (decision == arc::kArcDispositionCurrentTab) {
    content::OpenURLParams current(params);
    current.disposition = WindowOpenDisposition::kCurrentTab;
    source->GetController().LoadURLWithParams(
        content::NavigationController::LoadURLParams(current));
    return source;
  }
  return [self arc_openInNewContents:params source:source arcDisposition:decision];
}

- (content::WebContents*)arc_openInNewContents:
                             (const content::OpenURLParams&)params
                                        source:(content::WebContents*)source
                                arcDisposition:(NSInteger)disposition {
  content::WebContents::CreateParams createParams(source->GetBrowserContext());
  createParams.initially_hidden = true;
  std::unique_ptr<content::WebContents> contents =
      content::WebContents::Create(createParams);
  content::WebContents* raw = contents.get();
  ArcWebContents* wrapper =
      disposition == arc::kArcDispositionPopup
          ? [self arc_openInPopupBrowser:std::move(contents)
                               targetURL:params.url
                           initialBounds:CGRectZero
                  initialOriginSpecified:NO]
          : [self arc_announceNewContents:std::move(contents)
                                targetURL:params.url
                           arcDisposition:disposition];
  if (!wrapper) {
    return nullptr;
  }
  content::OpenURLParams load(params);
  load.disposition = arc::ChromiumDispositionFromArc(disposition);
  // Params taken from a navigation in the source still name its frame;
  // NavigationController CHECKs that a new contents' load targets none.
  load.frame_tree_node_id = content::FrameTreeNodeId();
  load.should_replace_current_entry = false;
  load.reload_type = content::ReloadType::NONE;
  raw->GetController().LoadURLWithParams(
      content::NavigationController::LoadURLParams(load));
  return raw;
}

// A same-tab navigation the app moved elsewhere from the policy throttle; the
// throttle has cancelled the original.
- (void)arc_redirectNavigation:(const content::OpenURLParams&)params
                arcDisposition:(NSInteger)disposition {
  auto copy = std::make_shared<content::OpenURLParams>(params);
  __weak ArcWebContents* weakSelf = self;
  ArcPostToMain(^{
    ArcWebContents* strongSelf = weakSelf;
    content::WebContents* source = strongSelf.arc_webContents;
    if (source && !arc::IsShuttingDown()) {
      [strongSelf arc_openInNewContents:*copy
                                 source:source
                         arcDisposition:disposition];
    }
  });
}

- (void)arc_rendererUnresponsive:(content::RenderWidgetHost*)host
                       restarter:(base::RepeatingClosure)restarter {
  LOG(INFO) << "ArcCore: renderer unresponsive";
  if (_hungRendererDialog.arc_isPending || !host) {
    return;
  }
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if (![ui respondsToSelector:@selector(webContents:showHungRendererDialog:)]) {
    return;
  }
  ArcHungRendererDialog* dialog = [[ArcHungRendererDialog alloc]
      initArcWithProcessId:host->GetProcess()->GetDeprecatedID()
                 restarter:std::move(restarter)];
  if ([ui webContents:self showHungRendererDialog:dialog]) {
    _hungRendererDialog = dialog;
  } else {
    [dialog arc_invalidate];
  }
}

- (void)arc_rendererResponsive {
  ArcHungRendererDialog* dialog = _hungRendererDialog;
  if (!dialog) {
    return;
  }
  _hungRendererDialog = nil;
  BOOL shown = dialog.arc_isPending;
  [dialog arc_invalidate];
  id<ArcWebContentsUIDelegate> ui = _uiDelegate;
  if (shown && [ui respondsToSelector:@selector
                   (webContentsHideHungRendererDialog:)]) {
    [ui webContentsHideHungRendererDialog:self];
  }
}

// Minimum contract of the 1.173.1 browser-use claim (spec/arccore-interface.md
// rows 9 and 10): an exclusive per-contents flag. What a claim changes beyond
// that is open question Q142.
- (BOOL)claimForBrowserUse:(NSError**)error {
  NSString* problem = nil;
  if (!self.isInitialized) {
    problem = @"browser use helper is not found";
  } else if (_claimedForBrowserUse) {
    problem = @"already claimed for browser use";
  }
  if (problem) {
    if (error) {
      *error = [NSError errorWithDomain:ArcErrorDomain
                                   code:-1
                               userInfo:@{NSLocalizedDescriptionKey : problem}];
    }
    return NO;
  }
  _claimedForBrowserUse = YES;
  return YES;
}

- (BOOL)releaseFromBrowserUse:(NSError**)error {
  if (!_claimedForBrowserUse) {
    if (error) {
      *error = [NSError
          errorWithDomain:ArcErrorDomain
                     code:-1
                 userInfo:@{NSLocalizedDescriptionKey : @"not claimed for browser use"}];
    }
    return NO;
  }
  _claimedForBrowserUse = NO;
  return YES;
}

#include "arc/gen/stubs/ArcWebContents.inc"

@end
#pragma clang diagnostic pop

namespace arc {

void OpenURLWithArcDisposition(content::WebContents* source,
                               const content::OpenURLParams& params,
                               NSInteger arc_disposition) {
  ArcWebContents* owner = [ArcWebContents arc_wrapperForWebContents:source];
  if (owner) {
    [owner arc_openURL:params source:source arcDisposition:arc_disposition];
  }
}

}  // namespace arc

