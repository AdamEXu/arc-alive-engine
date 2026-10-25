#import "arc/api/ArcCore.h"

#import "arc/core/arc_autocomplete.h"
#import "arc/core/arc_br_browser.h"
#import "arc/core/arc_br_cookies.h"
#import "arc/core/arc_engine.h"
#import "arc/core/arc_extensions.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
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

// A closed tab is found by the wrapper's ArcSessionID and by Chromium's own
// tab id (SessionTabHelper), whichever the app hands back.
NSMutableDictionary<NSNumber*, NSNumber*>* ClosedTabAliases() {
  static NSMutableDictionary<NSNumber*, NSNumber*>* aliases =
      [NSMutableDictionary dictionary];
  return aliases;
}

NSNumber* ClosedTabKey(NSInteger sessionId) {
  NSNumber* key = @(sessionId);
  if (ClosedTabs()[key]) {
    return key;
  }
  NSNumber* primary = ClosedTabAliases()[key];
  return primary && ClosedTabs()[primary] ? primary : nil;
}

void ForgetClosedTab(NSNumber* key) {
  [ClosedTabs() removeObjectForKey:key];
  [ClosedTabOrder() removeObject:key];
  for (NSNumber* alias in [ClosedTabAliases() allKeysForObject:key]) {
    [ClosedTabAliases() removeObjectForKey:alias];
  }
}

void StoreClosedTab(NSInteger sessionId,
                    NSInteger tabId,
                    EngineBRClosedTab* tab) {
  NSNumber* key = @(sessionId);
  ForgetClosedTab(key);
  [ClosedTabOrder() addObject:key];
  ClosedTabs()[key] = tab;
  if (tabId != sessionId && tabId >= 0) {
    ClosedTabAliases()[@(tabId)] = key;
  }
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

NSInteger ChromiumTabId(content::WebContents* contents) {
  SessionID id = sessions::SessionTabHelper::IdForTab(contents);
  return id.is_valid() ? id.id() : -1;
}

// Keeps each tab's history from its last commit, so the tab is restorable
// however its web contents goes away (integration report 002, finding 5),
// not only through -[ArcWebContents close].
class ClosedTabRecorder : public content::WebContentsObserver {
 public:
  ClosedTabRecorder(content::WebContents* contents,
                    NSInteger session_id,
                    ArcBrowserContext* context)
      : content::WebContentsObserver(contents),
        session_id_(session_id),
        context_(context) {
    Snapshot();
  }

  void NavigationEntryCommitted(
      const content::LoadCommittedDetails& details) override {
    Snapshot();
  }
  void NavigationListPruned(
      const content::PrunedDetails& pruned_details) override {
    Snapshot();
  }
  void NavigationEntriesDeleted() override { Snapshot(); }

  void WebContentsDestroyed() override {
    if (!ClosedTabKey(session_id_) && snapshot_ && ![snapshot_ isEmpty]) {
      StoreClosedTab(session_id_, tab_id_, snapshot_);
    }
    Observe(nullptr);
  }

 private:
  void Snapshot() {
    snapshot_ = SnapshotTab(web_contents(), context_);
    tab_id_ = ChromiumTabId(web_contents());
  }

  NSInteger session_id_;
  NSInteger tab_id_ = -1;
  __weak ArcBrowserContext* context_;
  EngineBRClosedTab* snapshot_;
};

}  // namespace

@interface EngineBRTabRecorderHolder : NSObject {
 @public
  std::unique_ptr<ClosedTabRecorder> recorder;
}
@end

@implementation EngineBRTabRecorderHolder
@end

namespace {

NSMapTable<ArcWebContents*, EngineBRTabRecorderHolder*>* TabRecorders() {
  static NSMapTable<ArcWebContents*, EngineBRTabRecorderHolder*>* recorders =
      [NSMapTable weakToStrongObjectsMapTable];
  return recorders;
}

void TrackTab(ArcWebContents* webContents, ArcBrowserContext* context) {
  content::WebContents* contents = webContents.arc_webContents;
  if (!contents || !webContents.sessionId || webContents.arc_isUntracked ||
      [TabRecorders() objectForKey:webContents]) {
    return;
  }
  EngineBRTabRecorderHolder* holder = [[EngineBRTabRecorderHolder alloc] init];
  holder->recorder = std::make_unique<ClosedTabRecorder>(
      contents, webContents.sessionId.identifier, context);
  [TabRecorders() setObject:holder forKey:webContents];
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
    _sidePanel = [[ArcBrowserSidePanel alloc] init];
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
}

- (void)setWindow:(NSWindow*)window {
  _window = window;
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
    TrackTab(contents, _context);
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
  TrackTab(webContents, _context);
  SEL setBrowser = NSSelectorFromString(@"arc_setBrowser:");
  if ([webContents respondsToSelector:setBrowser]) {
    ((void (*)(id, SEL, ArcBrowser*))[webContents methodForSelector:setBrowser])(
        webContents, setBrowser, self);
  }
}

- (void)arc_webContentsDidClose:(ArcWebContents*)webContents {
  [_webContents removeObject:webContents];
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
  if (!_closed) {
    _closed = YES;
    [_awaitingBeforeUnload removeAllObjects];
    [[ArcBrowserApplication arc_current] arc_didCloseBrowser:self];
    for (ArcWebContents* contents in [_webContents copy]) {
      [contents arc_closeNotifyingDelegate];
    }
    [_webContents removeAllObjects];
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

// Stock answers NO (integration report 003).
- (BOOL)isCastEnabled {
  return NO;
}

// Closed tabs keep their navigation history for "Restore Last Closed Tab", up
// to Chromium's tab-restore cap of 25. ArcSessionID values are fresh per
// launch, so entries are restorable only within this launch; Chromium's own
// session restore stays off (ArcFeature 6 and 7 NO, runtime-observations.md
// 7.11, 9.2, 10.12).
- (void)arc_webContentsWillClose:(ArcWebContents*)webContents {
  content::WebContents* contents = webContents.arc_webContents;
  if (!contents || !webContents.sessionId || webContents.arc_isUntracked) {
    return;
  }
  EngineBRClosedTab* tab = SnapshotTab(contents, _context);
  if (![tab isEmpty]) {
    StoreClosedTab(webContents.sessionId.identifier, ChromiumTabId(contents),
                   tab);
  }
}

// An invalid id (-1, what webContents:didCloseWithSessionID: carries, or nil)
// means the most recently closed tab of this browser's context, as Chromium's
// "reopen closed tab" does.
// TODO(arc-alive): spec-questions.md Q113 (which id the app passes
// after archiving a tab).
- (NSNumber*)arc_closedTabKeyFor:(ArcSessionID*)sessionId {
  if (sessionId && sessionId.identifier > 0) {
    return ClosedTabKey(sessionId.identifier);
  }
  for (NSNumber* key in [ClosedTabOrder() reverseObjectEnumerator]) {
    EngineBRClosedTab* tab = ClosedTabs()[key];
    if (!tab.context || tab.context == _context) {
      return key;
    }
  }
  return nil;
}

- (BOOL)canRestoreWebContentsWithSessionId:(ArcSessionID*)sessionId {
  BOOL can = [self arc_closedTabKeyFor:sessionId] != nil;
  LOG(INFO) << "ArcCore: canRestoreWebContentsWithSessionId "
            << (sessionId ? sessionId.identifier : -1) << " -> " << can;
  return can;
}

- (void)restoreWebContentsWithSessionId:(ArcSessionID*)sessionId {
  NSNumber* key = [self arc_closedTabKeyFor:sessionId];
  LOG(INFO) << "ArcCore: restoreWebContentsWithSessionId "
            << (sessionId ? sessionId.identifier : -1) << " -> "
            << (key ? key.integerValue : -1);
  EngineBRClosedTab* tab = key ? ClosedTabs()[key] : nil;
  if (!tab || _closed) {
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
  std::vector<std::unique_ptr<content::NavigationEntry>> entries =
      [tab navigationEntriesFor:contents->GetBrowserContext()];
  int selected = std::clamp(tab.selectedIndex, 0,
                            static_cast<int>(entries.size()) - 1);
  contents->GetController().Restore(selected, content::RestoreType::kRestored,
                                    &entries);
  contents->GetController().LoadIfNecessary();
  ArcSessionID* restoredFrom =
      [[ArcSessionID alloc] initWithID:sessionId.identifier > 0
                                           ? sessionId.identifier
                                           : key.integerValue];
  __weak ArcBrowser* weakSelf = self;
  ArcPostToMain(^{
    ArcBrowser* strongSelf = weakSelf;
    id<ArcBrowserDelegate> delegate = strongSelf.arc_delegate;
    if (!arc::IsShuttingDown() &&
        [delegate respondsToSelector:@selector
                  (browser:didRestoreWebContents:withSessionId:)]) {
      [delegate browser:strongSelf
          didRestoreWebContents:restored
                  withSessionId:restoredFrom];
    }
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
  for (ArcBrowser* browser in
       [ArcBrowserApplication arc_current].arc_openBrowsers) {
    [browser arc_beforeUnloadFired:wrapper proceed:proceed];
  }
}

}  // namespace arc
