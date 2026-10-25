#import "arc/api/ArcCore.h"

#import <objc/message.h>

#include <memory>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/memory/raw_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/profiles/profile.h"
#include "components/sessions/core/session_id.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_handle.h"
#include "components/viz/common/frame_sinks/copy_output_result.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/reload_type.h"
#include "content/public/browser/visibility.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "content/public/browser/web_contents_observer.h"
#include "net/base/apple/url_conversions.h"
#include "net/http/http_response_headers.h"
#include "skia/ext/skia_utils_mac.h"
#include "third_party/skia/include/core/SkColor.h"
#include "ui/base/page_transition_types.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/geometry/size.h"
#include "ui/gfx/native_ui_types.h"
#include "url/gurl.h"
#include "url/origin.h"

@class ArcWebContents;

// Container returned by -[ArcWebContents nativeView]; the content view fills
// it so the host can move or resize it freely.
@interface WebContentsHostView : NSView
@property(nonatomic, weak) ArcWebContents* owner;
@end

@interface ArcWebContents ()
- (void)arc_hostViewVisibilityMayHaveChanged;
@end

@implementation WebContentsHostView

@synthesize owner = _owner;

- (BOOL)isFlipped {
  return YES;
}

- (void)viewWillMoveToWindow:(NSWindow*)newWindow {
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  if (self.window) {
    [center removeObserver:self
                      name:NSWindowDidChangeOcclusionStateNotification
                    object:self.window];
  }
  if (newWindow) {
    [center addObserver:self
               selector:@selector(windowOcclusionChanged:)
                   name:NSWindowDidChangeOcclusionStateNotification
                 object:newWindow];
  }
}

- (void)viewDidMoveToWindow {
  [_owner arc_hostViewVisibilityMayHaveChanged];
}

- (void)viewDidHide {
  [_owner arc_hostViewVisibilityMayHaveChanged];
}

- (void)viewDidUnhide {
  [_owner arc_hostViewVisibilityMayHaveChanged];
}

- (void)windowOcclusionChanged:(NSNotification*)notification {
  [_owner arc_hostViewVisibilityMayHaveChanged];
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
    return net::GURLWithNSURL(url);
  }
  if ([url isKindOfClass:[NSString class]]) {
    return GURL(base::SysNSStringToUTF8(url));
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
@end

namespace arc {

class WebContentsBridge : public content::WebContentsObserver,
                          public content::WebContentsDelegate {
 public:
  WebContentsBridge(content::WebContents* web_contents, ArcWebContents* owner)
      : content::WebContentsObserver(web_contents), owner_(owner) {
    web_contents->SetDelegate(this);
  }
  WebContentsBridge(const WebContentsBridge&) = delete;
  WebContentsBridge& operator=(const WebContentsBridge&) = delete;
  ~WebContentsBridge() override {
    if (web_contents()) {
      web_contents()->SetDelegate(nullptr);
    }
  }

  // content::WebContentsObserver:
  void DidStartLoading() override { [Owner() arc_didStartLoading]; }
  void DidStopLoading() override { [Owner() arc_didStopLoading]; }
  void LoadProgressChanged(double progress) override {
    [Owner() arc_loadProgressChanged:progress];
  }
  void TitleWasSet(content::NavigationEntry* entry) override {
    [Owner() arc_titleChanged];
  }
  void DidStartNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame()) {
      [Owner() arc_didStartNavigation:handle];
    }
  }
  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame()) {
      [Owner() arc_didFinishNavigation:handle];
    }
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
  void WebContentsDestroyed() override { [Owner() arc_webContentsDestroyed]; }

 private:
  // Nothing reaches the app once termination has started
  // (runtime-observations.md 9.7).
  ArcWebContents* Owner() const {
    return arc::IsShuttingDown() ? nil : owner_;
  }

  __weak ArcWebContents* owner_;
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
                           url:base::SysUTF8ToNSString(handle->GetURL().spec())];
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

- (id)load:(id)load initiatorOrigin:(id)initiatorOrigin {
  return [self load:load
          initiatorOrigin:initiatorOrigin
               transition:ui::PAGE_TRANSITION_LINK
           fromAddressBar:NO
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
  content::NavigationController::LoadURLParams params(url);
  int page_transition = static_cast<int>(transition) & ui::PAGE_TRANSITION_CORE_MASK;
  if (page_transition > ui::PAGE_TRANSITION_LAST_CORE) {
    page_transition = ui::PAGE_TRANSITION_LINK;
  }
  if (addressBar) {
    page_transition |= ui::PAGE_TRANSITION_FROM_ADDRESS_BAR;
  }
  params.transition_type = ui::PageTransitionFromInt(page_transition);
  GURL initiator = GURLFromURLArgument(initiatorOrigin);
  if (initiator.is_valid()) {
    params.initiator_origin = url::Origin::Create(initiator);
  }
  // TODO(arc-alive): navigation area. typedWithHttpScheme is not applied.
  return [self arc_navigationFrom:controller->LoadURLWithParams(params)];
}

- (id)goBack {
  content::NavigationController* controller = [self arc_controller];
  if (!controller || !controller->CanGoBack()) {
    return nil;
  }
  controller->GoBack();
  return nil;
}

- (id)goForward {
  content::NavigationController* controller = [self arc_controller];
  if (!controller || !controller->CanGoForward()) {
    return nil;
  }
  controller->GoForward();
  return nil;
}

- (id)reload {
  if (content::NavigationController* controller = [self arc_controller]) {
    controller->Reload(content::ReloadType::NORMAL, /*check_for_repost=*/true);
  }
  return nil;
}

- (id)reloadWithoutCache {
  if (content::NavigationController* controller = [self arc_controller]) {
    controller->Reload(content::ReloadType::BYPASSING_CACHE,
                       /*check_for_repost=*/true);
  }
  return nil;
}

#include "arc/gen/stubs/ArcWebContentsNavigationController.inc"

@end

@implementation ArcWebContents {
  std::unique_ptr<content::WebContents> _ownedWebContents;
  raw_ptr<content::WebContents> _contents;
  std::unique_ptr<arc::WebContentsBridge> _bridge;
  __weak ArcBrowser* _browser;
  __weak id<ArcWebContentsUIDelegate> _uiDelegate;
  __weak id<ArcWebContentsNavigationDelegate> _navigationDelegate;
  __weak id<ArcWebContentsTopBandColorDelegate> _topBandColorDelegate;
  WebContentsHostView* _hostView;
  ArcNavigation* _pendingNavigation;
  BOOL _closed;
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

+ (NSArray<ArcWebContents*>*)arc_allWebContents {
  return WrapperRegistry().objectEnumerator.allObjects;
}

+ (ArcWebContents*)arc_wrapperForWebContents:
    (content::WebContents*)webContents {
  return [WrapperRegistry() objectForKey:[NSValue valueWithPointer:webContents]];
}

- (instancetype)initArcWithWebContents:
                    (std::unique_ptr<content::WebContents>)webContents
                                context:(ArcBrowserContext*)context
                                browser:(ArcBrowser*)browser {
  content::WebContents* contents = webContents.get();
  if ((self = [self initArcWithContents:contents context:context browser:browser])) {
    _ownedWebContents = std::move(webContents);
  }
  return self;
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
    _tabTraits = [NSMutableIndexSet indexSet];
    _zoomLevel = 1.0f;
    _visibility = static_cast<NSInteger>(_contents->GetVisibility());
    _bridge = std::make_unique<arc::WebContentsBridge>(_contents.get(), self);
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
    _boostIDE = [[ArcWebContentsBoostIDE alloc] init];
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
    _pdfController = [[ArcWebContentsPDFController alloc] init];
  }
  return _pdfController;
}

- (NSArray*)supportedTranslateLanguages {
  return _supportedTranslateLanguages ?: @[];
}

- (float)deviceScaleFactor {
  return _hostView.window ? _hostView.window.backingScaleFactor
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
      contentView.frame = _hostView.bounds;
      contentView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      // Content hides the view of initially hidden contents until a views
      // host shows it; here the host view's own placement decides.
      contentView.hidden = NO;
      [_hostView addSubview:contentView];
    }
  }
  return _hostView;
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

// The host embeds nativeView in its own NSWindow, so the engine derives the
// page visibility from where that view is, the way a Chrome tab strip would.
// TODO(arc-alive): web contents area. Occlusion is reported only through the
// window's occlusion state.
- (void)arc_hostViewVisibilityMayHaveChanged {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return;
  }
  NSWindow* window = _hostView.window;
  content::Visibility visibility = content::Visibility::HIDDEN;
  if (window && window.isVisible && !_hostView.isHiddenOrHasHiddenAncestor) {
    visibility = (window.occlusionState & NSWindowOcclusionStateVisible)
                     ? content::Visibility::VISIBLE
                     : content::Visibility::OCCLUDED;
  }
  contents->UpdateWebContentsVisibility(visibility);
}

- (void)setUIDelegate:(id<ArcWebContentsUIDelegate>)uIDelegate {
  _uiDelegate = uIDelegate;
}

// TODO(arc-alive): navigation area. The delegate is stored but not consulted
// before navigations commit yet (needs a NavigationThrottle).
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

- (void)arc_closeNotifyingDelegate {
  if (_closed) {
    return;
  }
  id<ArcWebContentsUIDelegate> delegate = _uiDelegate;
  if ([delegate respondsToSelector:@selector(webContentsClosingImminent:
                                                         withSessionID:)]) {
    [delegate webContentsClosingImminent:self withSessionID:self.sessionId];
  }
  [self arc_destroyWebContents];
  if ([delegate respondsToSelector:@selector(webContents:
                                       didCloseWithSessionID:)]) {
    [delegate webContents:self
        didCloseWithSessionID:[[ArcSessionID alloc] initWithID:-1]];
  }
  [_browser arc_webContentsDidClose:self];
}

- (void)arc_destroyWebContents {
  if (_closed) {
    return;
  }
  _closed = YES;
  if (_contents) {
    [WrapperRegistry()
        removeObjectForKey:[NSValue valueWithPointer:_contents.get()]];
  }
  [_hostView.subviews makeObjectsPerformSelector:@selector(removeFromSuperview)];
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

- (void)arc_notifyObservers:(SEL)selector navigation:(ArcNavigation*)navigation {
  for (id observer in [_navigationController arc_observers]) {
    if ([observer respondsToSelector:selector]) {
      ((void (*)(id, SEL, ArcWebContents*, ArcNavigation*))objc_msgSend)(
          observer, selector, self, navigation);
    }
  }
}

- (void)arc_updateNavigationState {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return;
  }
  self.url = net::NSURLWithGURL(contents->GetLastCommittedURL());
  self.canGoBack = contents->GetController().CanGoBack();
  self.canGoForward = contents->GetController().CanGoForward();
  // TODO(arc-alive): navigation area. The back/forward list is an empty
  // placeholder object for now.
  self.backForwardList = [[ArcBackForwardList alloc] init];
}

- (void)arc_didStartLoading {
  self.isLoading = YES;
  self.loadProgress = 0.1;
}

- (void)arc_didStopLoading {
  self.loadProgress = 1.0;
  self.isLoading = NO;
  if (_pendingNavigation) {
    ArcNavigation* navigation = _pendingNavigation;
    _pendingNavigation = nil;
    [self arc_notifyObservers:@selector(webContents:didFinishNavigation:)
                   navigation:navigation];
  }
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
  [self arc_notifyObservers:handle->IsSameDocument()
                                ? @selector(webContents:didStartInPageNavigation:)
                                : @selector(webContents:
                                                didStartProvisionalNavigation:)
                 navigation:navigation];
}

- (void)arc_didFinishNavigation:(content::NavigationHandle*)handle {
  ArcNavigation* navigation =
      [[ArcNavigation alloc] initArcWithNavigationHandle:handle];
  if (!handle->HasCommitted()) {
    if (handle->GetNetErrorCode() != net::OK) {
      NSError* error = [NSError
          errorWithDomain:ArcErrorDomain
                     code:handle->GetNetErrorCode()
                 userInfo:@{
                   NSURLErrorFailingURLStringErrorKey : navigation.url ?: @""
                 }];
      for (id observer in [_navigationController arc_observers]) {
        if ([observer respondsToSelector:@selector
                      (webContents:didFailProvisionalNavigation:withError:)]) {
          [observer webContents:self
              didFailProvisionalNavigation:navigation
                                 withError:error];
        }
      }
    }
    return;
  }
  [self arc_updateNavigationState];
  if (handle->IsSameDocument()) {
    [self arc_notifyObservers:@selector(webContents:didFinishInPageNavigation:)
                   navigation:navigation];
    return;
  }
  self.navigationID = self.navigationID + 1;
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

- (void)arc_visibilityChanged:(content::Visibility)visibility {
  self.visibility = static_cast<NSInteger>(visibility);
}

- (void)arc_themeColorChanged {
  if (content::WebContents* contents = self.arc_webContents) {
    self.themeColor = ArcColorFromSkColor(contents->GetThemeColor());
  }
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

#include "arc/gen/stubs/ArcWebContents.inc"

@end
