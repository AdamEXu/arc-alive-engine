#import "arc/api/ArcCore.h"

#import "arc/core/arc_autocomplete.h"
#import "arc/core/arc_br_browser.h"
#import "arc/core/arc_br_cookies.h"
#import "arc/core/arc_engine.h"
#import "arc/core/arc_ext_windows.h"
#import "arc/core/arc_extensions.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_wc_media.h"
#import "arc/core/arc_stub_support.h"
#include "chrome/browser/media/router/media_router_feature.h"
#include "components/web_modal/web_contents_modal_dialog_manager.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "components/sessions/core/session_id.h"
#include <algorithm>
#include <memory>
#include <vector>

#include "components/sessions/content/content_serialized_navigation_builder.h"
#include "components/sessions/core/serialized_navigation_entry.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/restore_type.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "components/sessions/content/session_tab_helper.h"

@interface EngineBRClosedTab : NSObject
@property(nonatomic, weak) ArcBrowserContext* context;
@property(nonatomic) int selectedIndex;
- (void)addEntry:(const sessions::SerializedNavigationEntry&)entry;
- (BOOL)isEmpty;
- (std::vector<std::unique_ptr<content::NavigationEntry>>)navigationEntriesFor:
    (content::BrowserContext*)browserContext;
@end

@implementation EngineBRClosedTab {
  std::vector<sessions::SerializedNavigationEntry> _entries;
}

@synthesize context = _context;
@synthesize selectedIndex = _selectedIndex;

- (void)addEntry:(const sessions::SerializedNavigationEntry&)entry {
  _entries.push_back(entry);
}

- (BOOL)isEmpty {
  return _entries.empty();
}

- (std::vector<std::unique_ptr<content::NavigationEntry>>)navigationEntriesFor:
    (content::BrowserContext*)browserContext {
  return sessions::ContentSerializedNavigationBuilder::ToNavigationEntries(
      _entries, browserContext);
}

@end

namespace {

constexpr NSUInteger kMaxClosedTabs = 25;

NSMutableDictionary<NSNumber*, EngineBRClosedTab*>* ClosedTabs() {
  static NSMutableDictionary<NSNumber*, EngineBRClosedTab*>* tabs =
      [NSMutableDictionary dictionary];
  return tabs;
}

NSMutableArray<NSNumber*>* ClosedTabOrder() {
  static NSMutableArray<NSNumber*>* order = [NSMutableArray array];
  return order;
}

NSNumber* ClosedTabKey(NSInteger restoreId) {
  NSNumber* key = @(restoreId);
  return restoreId > 0 && ClosedTabs()[key] ? key : nil;
}

void ForgetClosedTab(NSNumber* key) {
  [ClosedTabs() removeObjectForKey:key];
  [ClosedTabOrder() removeObject:key];
}

void StoreClosedTab(NSInteger restoreId, EngineBRClosedTab* tab) {
  NSNumber* key = @(restoreId);
  [ClosedTabOrder() addObject:key];
  ClosedTabs()[key] = tab;
  while (ClosedTabOrder().count > kMaxClosedTabs) {
    ForgetClosedTab(ClosedTabOrder().firstObject);
  }
}

EngineBRClosedTab* SnapshotTab(content::WebContents* contents,
                               ArcBrowserContext* context) {
  content::NavigationController& controller = contents->GetController();
  EngineBRClosedTab* tab = [[EngineBRClosedTab alloc] init];
  tab.context = context;
  for (int i = 0; i < controller.GetEntryCount(); ++i) {
    content::NavigationEntry* entry = controller.GetEntryAtIndex(i);
    if (entry->IsInitialEntry()) {
      continue;
    }
    [tab addEntry:sessions::ContentSerializedNavigationBuilder::
                      FromNavigationEntry(i, entry)];
  }
  tab.selectedIndex = controller.GetLastCommittedEntryIndex();
  return tab;
}

// The app only checks for 0; any other value means the page stayed open
// (runtime-observations.md 10.8).
constexpr NSInteger kCloseDone = 0;
constexpr NSInteger kCloseCancelled = 1;

}  // namespace

@implementation ArcBrowserCreateParams

- (instancetype)initArcWithInitialBounds:(CGRect)initialBounds
                  initialOriginSpecified:(BOOL)initialOriginSpecified
                                 pipSize:(CGSize)pipSize
                               userTitle:(NSString*)userTitle {
  if ((self = [super init])) {
    _initialBounds = initialBounds;
    _initialOriginSpecified = initialOriginSpecified;
    _pipSize = pipSize;
    _userTitle = [userTitle copy];
    _canResize = YES;
    _canMaximize = YES;
    _canFullscreen = YES;
  }
  return self;
}

#include "arc/gen/stubs/ArcBrowserCreateParams.inc"

@end

@implementation ArcBrowserSidePanel {
  __weak id<ArcBrowserSidePanelDelegate> _delegate;
}

- (void)setDelegate:(id<ArcBrowserSidePanelDelegate>)delegate {
  _delegate = delegate;
}

// No engine-side panel is shown (Chrome side panels need a Browser), so there
// is nothing to finish or close.
- (void)didFinishClosing {
}

- (void)requestClose {
}

- (id)getEntryInfoForTabWithSessionId:(NSInteger)tabWithSessionId {
  return nil;
}

#include "arc/gen/stubs/ArcBrowserSidePanel.inc"

@end

@implementation ArcBrowser {
  __weak id<ArcBrowserDelegate> _delegate;
  __weak NSWindow* _window;
  // Web contents created through this browser; closed with it.
  NSMutableArray<ArcWebContents*>* _webContents;
  NSMutableArray<void (^)(NSInteger)>* _pendingCloseCallbacks;
  NSMutableSet<ArcWebContents*>* _awaitingBeforeUnload;
  NSMutableArray<ArcWebContents*>* _unannouncedRestores;
  BOOL _closed;
}

@synthesize sidePanel = _sidePanel;

- (instancetype)initArcWithContext:(ArcBrowserContext*)context
                               type:(NSInteger)type
                   windowIdentifier:(NSString*)windowIdentifier {
  if ((self = [super init])) {
    _context = context;
    _type = type;
    _windowIdentifier = [windowIdentifier copy];
    _sessionId = [[ArcSessionID alloc] initArcWithSessionID:SessionID::NewUnique()];
    _webContents = [NSMutableArray array];
    _pendingCloseCallbacks = [NSMutableArray array];
    _awaitingBeforeUnload = [NSMutableSet set];
    _unannouncedRestores = [NSMutableArray array];
    _sidePanel = [[ArcBrowserSidePanel alloc] init];
    arc::ExtensionWindowsBrowserOpened(self);
  }
  return self;
}

- (void)arc_setBrowserCreateParams:(ArcBrowserCreateParams*)params {
  _browserCreateParams = params;
}

- (ArcBrowserSidePanel*)sidePanel {
  return _sidePanel;
}

- (BOOL)isInitialized {
  return !_closed;
}

- (void)setDelegate:(id<ArcBrowserDelegate>)delegate {
  _delegate = delegate;
  if (!_unannouncedRestores.count) {
    return;
  }
  NSArray<ArcWebContents*>* restored = [_unannouncedRestores copy];
  [_unannouncedRestores removeAllObjects];
  __weak ArcBrowser* weakSelf = self;
  ArcPostToMain(^{
    ArcBrowser* strongSelf = weakSelf;
    for (ArcWebContents* contents in restored) {
      [strongSelf arc_announceRestoredWebContents:contents];
    }
  });
}

// A restored contents that no delegate can take yet is kept and announced when
// one is set, instead of leaving the app's reopened tab without a contents.
- (void)arc_announceRestoredWebContents:(ArcWebContents*)restored {
  if (arc::IsShuttingDown()) {
    return;
  }
  NSInteger restoreId = restored.sessionId.identifier;
  if (restored.arc_isClosed || _closed) {
    LOG(WARNING) << "ArcCore: restored web contents " << restoreId
                 << " closed before it was announced";
    return;
  }
  id<ArcBrowserDelegate> delegate = _delegate;
  if (![delegate respondsToSelector:@selector
                 (browser:didRestoreWebContents:withSessionId:)]) {
    LOG(WARNING) << "ArcCore: restored web contents " << restoreId
                 << " waits for a browser delegate";
    [_unannouncedRestores addObject:restored];
    return;
  }
  [delegate browser:self
      didRestoreWebContents:restored
              withSessionId:restored.sessionId];
}

- (void)setWindow:(NSWindow*)window {
  if (_window) {
    [NSNotificationCenter.defaultCenter removeObserver:self
                                                  name:NSWindowDidEnterFullScreenNotification
                                                object:_window];
    [NSNotificationCenter.defaultCenter removeObserver:self
                                                  name:NSWindowDidExitFullScreenNotification
                                                object:_window];
  }
  _window = window;
  if (window) {
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(arc_windowDidEnterFullScreen)
                                               name:NSWindowDidEnterFullScreenNotification
                                             object:window];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(arc_windowDidExitFullScreen)
                                               name:NSWindowDidExitFullScreenNotification
                                             object:window];
  }
}

- (BOOL)arc_anyWebContentsFullscreen {
  for (ArcWebContents* contents in _webContents) {
    if (contents.isFullscreen) {
      return YES;
    }
  }
  return NO;
}

- (void)arc_windowDidEnterFullScreen {
  if (![self arc_anyWebContentsFullscreen] &&
      [_delegate respondsToSelector:@selector(browser:didChangeFullscreenState:initiatedBy:)]) {
    [_delegate browser:self didChangeFullscreenState:YES initiatedBy:1];
  }
}

- (void)arc_windowDidExitFullScreen {
  if (![self arc_anyWebContentsFullscreen] &&
      [_delegate respondsToSelector:@selector(browser:didChangeFullscreenState:initiatedBy:)]) {
    [_delegate browser:self didChangeFullscreenState:NO initiatedBy:0];
  }
}

- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (id<ArcBrowserDelegate>)arc_delegate {
  return _delegate;
}

- (NSWindow*)arc_window {
  return _window;
}

- (NSArray<ArcWebContents*>*)arc_webContentsList {
  return [_webContents copy];
}

- (ArcWebContents*)createWebContents:(ArcWebContentsConfiguration*)webContents {
  if (_closed) {
    return nil;
  }
  ArcWebContents* contents = [_context arc_createWebContents:webContents
                                                     browser:self];
  if (contents) {
    [_webContents addObject:contents];
    arc::SetExtensionWindowForTab(contents.arc_webContents, self);
  }
  return contents;
}

- (void)takeOwnershipOfWebContents:(ArcWebContents*)webContents {
  if (!webContents || _closed || [_webContents containsObject:webContents]) {
    return;
  }
  for (ArcBrowser* browser in
       [ArcBrowserApplication arc_current].arc_openBrowsers) {
    if (browser != self) {
      [browser arc_webContentsDidClose:webContents];
    }
  }
  [_webContents addObject:webContents];
  arc::SetExtensionWindowForTab(webContents.arc_webContents, self);
  SEL setBrowser = NSSelectorFromString(@"arc_setBrowser:");
  if ([webContents respondsToSelector:setBrowser]) {
    ((void (*)(id, SEL, ArcBrowser*))[webContents methodForSelector:setBrowser])(
        webContents, setBrowser, self);
  }
}

- (void)arc_webContentsDidClose:(ArcWebContents*)webContents {
  if ([_webContents containsObject:webContents]) {
    [_webContents removeObject:webContents];
    arc::ExtensionWindowsTabRemoved(self, webContents);
  }
  [_awaitingBeforeUnload removeObject:webContents];
}

// Runs the tabs' beforeunload handlers unless told to skip them, then closes
// in the order of runtime-observations.md 7.9: didCloseBrowser:..., each tab's
// close callbacks, then `callback` with 0.
- (void)tryToCloseSkipBeforeUnloadHandlers:(BOOL)closeSkipBeforeUnloadHandlers
                                  callback:(void (^)(NSInteger))callback {
  void (^completion)(NSInteger) = [callback copy];
  if (_closed) {
    ArcPostCompletion(completion, ^{
      completion(kCloseDone);
    });
    return;
  }
  if (completion) {
    [_pendingCloseCallbacks addObject:completion];
  }
  if (_awaitingBeforeUnload.count) {
    return;
  }
  if (!closeSkipBeforeUnloadHandlers) {
    for (ArcWebContents* contents in _webContents) {
      content::WebContents* web_contents = contents.arc_webContents;
      if (web_contents && web_contents->NeedToFireBeforeUnloadOrUnloadEvents()) {
        [_awaitingBeforeUnload addObject:contents];
      }
    }
    if (_awaitingBeforeUnload.count) {
      for (ArcWebContents* contents in [_awaitingBeforeUnload copy]) {
        contents.arc_webContents->DispatchBeforeUnload(/*auto_cancel=*/false);
      }
      return;
    }
  }
  [self arc_closeNow];
}

- (void)arc_closeNow {
  [self arc_closeNowNotifyingApplication:YES];
}

- (void)arc_closeNowNotifyingApplication:(BOOL)notifyApplication {
  if (!_closed) {
    _closed = YES;
    [_awaitingBeforeUnload removeAllObjects];
    [_unannouncedRestores removeAllObjects];
    for (ArcWebContents* contents in [_webContents copy]) {
      arc::CloseDocumentPictureInPictureForOpener(contents);
      [contents.mediaSession arc_closePiPForBrowserClose];
    }
    [[ArcBrowserApplication arc_current] arc_didCloseBrowser:self
                                          notifyingApplication:notifyApplication];
    for (ArcWebContents* contents in [_webContents copy]) {
      [contents arc_closeNotifyingDelegate];
    }
    [_webContents removeAllObjects];
    arc::ExtensionWindowsBrowserClosed(self);
  }
  [self arc_finishPendingCloses:kCloseDone];
}

- (void)arc_finishPendingCloses:(NSInteger)result {
  NSArray<void (^)(NSInteger)>* callbacks = [_pendingCloseCallbacks copy];
  [_pendingCloseCallbacks removeAllObjects];
  for (void (^callback)(NSInteger) in callbacks) {
    ArcPostToMain(^{
      callback(result);
    });
  }
}

- (void)arc_beforeUnloadFired:(ArcWebContents*)contents proceed:(BOOL)proceed {
  if (![_awaitingBeforeUnload containsObject:contents]) {
    return;
  }
  if (!proceed) {
    [_awaitingBeforeUnload removeAllObjects];
    [self arc_finishPendingCloses:kCloseCancelled];
    return;
  }
  [_awaitingBeforeUnload removeObject:contents];
  if (!_awaitingBeforeUnload.count) {
    [self arc_closeNow];
  }
}

- (void)getAllCookies:(void (^)(NSArray*))allCookies {
  arc::GetCookies(_context.arc_profile, nil, allCookies);
}

- (void)getAllCookies:(id)allCookies completion:(void (^)(NSArray*))completion {
  arc::GetCookies(_context.arc_profile, allCookies, completion);
}

- (void)setCookie:(id)cookie withCookie:(ArcCookie*)cookie_ {
  arc::SetCookie(_context.arc_profile, cookie, cookie_);
}

- (void)removeCookie:(id)cookie withName:(id)name {
  arc::RemoveCookie(_context.arc_profile, cookie, name);
}

// The network service persists cookies itself.
- (void)saveCookiesToDisk {
}

- (BOOL)isJavaScriptFromAppleEventsAllowed {
  Profile* profile = _context.arc_profile;
  return profile &&
         profile->GetPrefs()->GetBoolean(prefs::kAllowJavascriptAppleEvents);
}

- (void)toggleJavaScriptFromAppleEventsAllowed {
  if (Profile* profile = _context.arc_profile) {
    PrefService* prefs = profile->GetPrefs();
    prefs->SetBoolean(prefs::kAllowJavascriptAppleEvents,
                      !prefs->GetBoolean(prefs::kAllowJavascriptAppleEvents));
  }
}

// runtime-observations.md 15.3: NO until the browser holds a live contents,
// then Chromium's Cast command rule (Media Router enabled, no web-modal
// dialog showing).
- (BOOL)isCastEnabled {
  Profile* profile = _context.arc_profile;
  if (_closed || !profile || !media_router::MediaRouterEnabled(profile)) {
    return NO;
  }
  for (ArcWebContents* tab in _webContents) {
    content::WebContents* contents = tab.arc_webContents;
    if (!contents || tab.arc_isClosed) {
      continue;
    }
    auto* modal =
        web_modal::WebContentsModalDialogManager::FromWebContents(contents);
    return !modal || !modal->IsDialogActive();
  }
  return NO;
}

// Closed tabs keep their navigation history for "Restore Last Closed Tab", up
// to Chromium's tab-restore cap of 25, under a fresh id from the session id
// space that the app hands back exactly (runtime-observations.md 12.1). Ids are
// per launch; Chromium's own session restore stays off (ArcFeature 6 and 7 NO,
// 7.11, 9.2, 10.12).
- (NSInteger)arc_webContentsWillClose:(ArcWebContents*)webContents {
  content::WebContents* contents = webContents.arc_webContents;
  if (!contents || !webContents.sessionId || webContents.arc_isUntracked) {
    return -1;
  }
  EngineBRClosedTab* tab = SnapshotTab(contents, _context);
  if ([tab isEmpty]) {
    return -1;
  }
  NSInteger restoreId = SessionID::NewUnique().id();
  StoreClosedTab(restoreId, tab);
  return restoreId;
}

- (BOOL)canRestoreWebContentsWithSessionId:(ArcSessionID*)sessionId {
  BOOL can = ClosedTabKey(sessionId ? sessionId.identifier : -1) != nil;
  LOG(INFO) << "ArcCore: canRestoreWebContentsWithSessionId "
            << (sessionId ? sessionId.identifier : -1) << " -> " << can;
  return can;
}

- (void)restoreWebContentsWithSessionId:(ArcSessionID*)sessionId {
  NSNumber* key = ClosedTabKey(sessionId ? sessionId.identifier : -1);
  LOG(INFO) << "ArcCore: restoreWebContentsWithSessionId "
            << (sessionId ? sessionId.identifier : -1) << " -> "
            << (key ? key.integerValue : -1);
  EngineBRClosedTab* tab = key ? ClosedTabs()[key] : nil;
  if (!tab) {
    return;
  }
  if (_closed) {
    LOG(WARNING) << "ArcCore: restoreWebContentsWithSessionId "
                 << key.integerValue << " ignored: browser is closed";
    return;
  }
  ForgetClosedTab(key);
  ArcWebContentsConfiguration* config =
      [[ArcWebContentsConfiguration alloc] init];
  config.initiallyHidden = YES;
  ArcWebContents* restored = [self createWebContents:config];
  content::WebContents* contents = restored.arc_webContents;
  if (!contents) {
    return;
  }
  ArcSessionID* restoredId = [[ArcSessionID alloc] initWithID:key.integerValue];
  [restored arc_setSessionId:restoredId];
  std::vector<std::unique_ptr<content::NavigationEntry>> entries =
      [tab navigationEntriesFor:contents->GetBrowserContext()];
  int selected = std::clamp(tab.selectedIndex, 0,
                            static_cast<int>(entries.size()) - 1);
  contents->GetController().Restore(selected, content::RestoreType::kRestored,
                                    &entries);
  contents->GetController().LoadIfNecessary();
  [restored arc_seedFromPendingEntry];
  __weak ArcBrowser* weakSelf = self;
  ArcPostToMain(^{
    [weakSelf arc_announceRestoredWebContents:restored];
  });
}

// The app asserts it never receives didRestoreForeignTab: (10.12).
- (id)restoreForeignTab:(id)foreignTab {
  return nil;
}

- (BOOL)autocomplete:(id)autocomplete
               cursorPosition:(int)cursorPosition
    preventInlineAutocomplete:(BOOL)preventInlineAutocomplete
                   startFresh:(BOOL)fresh
                      keyword:(id)keyword
                        error:(NSError**)error
                   completion:(void (^)(ArcAutocompleteResult*, BOOL))completion {
  return arc::BrowserAutocomplete(self, autocomplete, cursorPosition,
                                  preventInlineAutocomplete, fresh, keyword,
                                  error, completion);
}

- (void)deleteAutocompleteMatch:(ArcAutocompleteMatch*)autocompleteMatch {
  arc::BrowserDeleteAutocompleteMatch(self, autocompleteMatch);
}

- (void)executeExtensionAction:(id)extensionAction {
  arc::BrowserExecuteExtensionAction(self, extensionAction);
}

- (void)pinExtension:(id)pinExtension {
  arc::BrowserPinExtension(self, pinExtension, YES);
}

- (void)unpinExtension:(id)unpinExtension {
  arc::BrowserPinExtension(self, unpinExtension, NO);
}

- (void)moveExtension:(id)moveExtension targetIndex:(NSUInteger)targetIndex {
  arc::BrowserMoveExtension(self, moveExtension, targetIndex);
}

- (void)showExtensionContextMenu:(id)extensionContextMenu {
  arc::BrowserShowExtensionContextMenu(self, extensionContextMenu);
}

- (void)triggerExtensionOmniboxInput:(id)triggerExtensionOmniboxInput
                           inputText:(id)inputText
                         disposition:(NSInteger)disposition {
  arc::BrowserTriggerExtensionOmniboxInput(self, triggerExtensionOmniboxInput,
                                           inputText, disposition);
}

#include "arc/gen/stubs/ArcBrowser.inc"

@end

namespace arc {

void BrowserBeforeUnloadFired(content::WebContents* contents, bool proceed) {
  ArcWebContents* wrapper = [ArcWebContents arc_wrapperForWebContents:contents];
  if (!wrapper) {
    return;
  }
  // Integration report 006, finding 1: Chromium keeps using the contents
  // after this returns (it fires unload through ClosePage), so a close that
  // destroys it must not run inside the callback.
  ArcPostToMain(^{
    for (ArcBrowser* browser in
         [ArcBrowserApplication arc_current].arc_openBrowsers) {
      [browser arc_beforeUnloadFired:wrapper proceed:proceed];
    }
  });
}

}  // namespace arc
