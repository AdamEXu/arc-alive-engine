// Browser windows, cookies, search engines, content settings and profiles.

#import "host.h"

@interface BrowserScenarioTab : NSObject
@property(nonatomic, strong) NSMutableArray<NSString*>* events;
@property(nonatomic) NSInteger closedId;
@end

@implementation BrowserScenarioTab

- (instancetype)init {
  if ((self = [super init])) {
    _events = [NSMutableArray array];
  }
  return self;
}

- (void)webContentsClosingImminent:(ArcWebContents*)webContents
                     withSessionID:(ArcSessionID*)sessionID {
  [_events addObject:[NSString stringWithFormat:@"closingImminent:%ld",
                                                (long)sessionID.identifier]];
}

- (void)webContents:(ArcWebContents*)webContents
    didCloseWithSessionID:(ArcSessionID*)sessionID {
  _closedId = sessionID.identifier;
  [_events addObject:[NSString stringWithFormat:@"didClose:%ld",
                                                (long)sessionID.identifier]];
}

@end

@interface BrowserScenarioPrefsObserver
    : NSObject <ArcBrowserContextPreferencesObserver>
@property(nonatomic) NSInteger searchEngineUpdates;
@end

@implementation BrowserScenarioPrefsObserver

- (void)browserContextPreferencesDidUpdate:(ArcBrowserContext*)context {
}

- (void)browserContextPreferencesDidUpdateSearchEngines:
    (ArcBrowserContext*)context {
  _searchEngineUpdates++;
}

- (void)browserContextPreferences:(ArcBrowserContext*)context
               didAddSearchEngine:(ArcSearchEngine*)searchEngine
                               by:(NSInteger)by {
}

@end

@interface BrowserScenarioBrowserDelegate : NSObject
@property(nonatomic, strong) ArcWebContents* restored;
@property(nonatomic, strong) ArcSessionID* restoredFrom;
@property(nonatomic, copy) NSString* titleAtRestore;
@property(nonatomic) BOOL restoreReturned;
@property(nonatomic) BOOL announcedBeforeReturn;
@property(nonatomic) BOOL loadingAtRestore;
@property(nonatomic) NSInteger restoreCallbacks;
@property(nonatomic) NSInteger otherAnnouncements;
@property(nonatomic, weak) ArcBrowser* restoreBrowser;
@end

@implementation BrowserScenarioBrowserDelegate

- (void)browser:(ArcBrowser*)browser
    didRestoreWebContents:(ArcWebContents*)restoreWebContents
            withSessionId:(ArcSessionID*)sessionId {
  _restored = restoreWebContents;
  _restoredFrom = sessionId;
  _titleAtRestore = restoreWebContents.title;
  _restoreCallbacks++;
  _announcedBeforeReturn = !_restoreReturned;
  _loadingAtRestore = restoreWebContents.isLoading || restoreWebContents.url != nil;
  _restoreBrowser = browser;
}

- (void)browser:(ArcBrowser*)browser
    didCreateNewWebContents:(ArcWebContents*)createNewWebContents
                   isActive:(BOOL)active {
  _otherAnnouncements++;
}

- (void)sidePanelWillUnhide:(ArcBrowserSidePanel*)sidePanel {
}

@end

typedef void (^CloseTab)(ArcWebContents* tab);

// Integration report 002, finding 5: a closed tab is restorable whichever way
// it was closed. runtime-observations.md 12.1: by exactly the new id that
// webContents:didCloseWithSessionID: carried, which the restored tab takes.
static void CheckRestoreAfter(HostDelegate* host, ArcBrowser* browser,
                              BrowserScenarioBrowserDelegate* delegate,
                              NSArray<NSString*>* names, NSArray<CloseTab>* closers,
                              NSUInteger index, dispatch_block_t next) {
  if (index >= closers.count) {
    [browser tryToCloseSkipBeforeUnloadHandlers:YES
                                       callback:^(NSInteger r) {
                                         next();
                                       }];
    return;
  }
  NSString* name = names[index];
  delegate.restored = nil;
  delegate.restoredFrom = nil;
  ArcWebContents* tab =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  BrowserScenarioTab* recorder = [[BrowserScenarioTab alloc] init];
  [tab setUIDelegate:(id<ArcWebContentsUIDelegate>)recorder];
  NSURL* url = [NSURL URLWithString:HostOption(@"host-url", @"https://example.com")];
  [tab.navigationController load:url initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return tab.url != nil && !tab.isLoading;
      },
      ^(BOOL loaded) {
        ArcSessionID* tabID =
            [[ArcSessionID alloc] initWithID:tab.sessionId.identifier];
        NSString* closedTitle = [tab.title copy];
        if (index == 0) {
          HostExpect(browser.isCastEnabled,
                     @"isCastEnabled is YES once the browser holds a tab");
        }
        HostLog(@"%@: open tab ready %d, visibility %ld", name, tab.isReadyToDisplay,
                (long)tab.visibility);
        closers[index](tab);
        HostWaitUntil(
            5,
            ^BOOL {
              return recorder.closedId != 0;
            },
            ^(BOOL closed) {
              NSInteger restoreId = recorder.closedId;
              ArcSessionID* closedID = [[ArcSessionID alloc] initWithID:restoreId];
              HostExpect(closed && restoreId > 0 && restoreId != tabID.identifier,
                         @"%@: didCloseWithSessionID: carries a new positive "
                         @"restore id (%ld, tab %ld)",
                         name, (long)restoreId, (long)tabID.identifier);
              HostExpect(
                  [browser canRestoreWebContentsWithSessionId:closedID] &&
                      ![browser canRestoreWebContentsWithSessionId:tabID] &&
                      ![browser canRestoreWebContentsWithSessionId:
                                    [[ArcSessionID alloc] initWithID:-1]],
                  @"%@: only that id is restorable (not the tab's id, not -1)",
                  name);
              delegate.restoreReturned = NO;
              delegate.restoreCallbacks = 0;
              delegate.otherAnnouncements = 0;
              [browser restoreWebContentsWithSessionId:closedID];
              delegate.restoreReturned = YES;
              HostWaitUntil(
                  15,
                  ^BOOL {
                    return delegate.restored.url != nil;
                  },
                  ^(BOOL restored) {
                    HostExpect(restored &&
                                   [delegate.restoredFrom isEqual:closedID] &&
                                   [delegate.restored.sessionId isEqual:closedID],
                               @"%@: browser:didRestoreWebContents:withSessionId: "
                               @"with the restore id, which the restored tab's "
                               @"sessionId equals",
                               name);
                    HostExpect([delegate.restored.url.host isEqual:url.host],
                               @"%@: restored tab reloads %@", name,
                               delegate.restored.url);
                    HostExpect(
                        ![browser canRestoreWebContentsWithSessionId:closedID],
                        @"%@: a restored tab is no longer restorable", name);
                    HostExpect(delegate.restoreCallbacks == 1 &&
                                   !delegate.announcedBeforeReturn &&
                                   delegate.restoreBrowser == browser &&
                                   delegate.otherAnnouncements == 0 &&
                                   delegate.loadingAtRestore,
                               @"%@: announced once, only through "
                               @"didRestoreWebContents: on the same browser after "
                               @"restore returned, already loading its entry "
                               @"(callbacks %ld, early %d, other %ld)",
                               name, (long)delegate.restoreCallbacks,
                               delegate.announcedBeforeReturn,
                               (long)delegate.otherAnnouncements);
                    HostExpect(closedTitle.length &&
                                   [delegate.titleAtRestore isEqualToString:closedTitle],
                               @"%@: the restored tab has its title when announced "
                               @"(%@, closed %@)",
                               name, delegate.titleAtRestore, closedTitle);
                    ArcWebContents* restoredTab = delegate.restored;
                    NSView* view = restoredTab.nativeView;
                    view.frame = host.window.contentView.bounds;
                    [host.window.contentView addSubview:view];
                    HostWaitUntil(
                        10,
                        ^BOOL {
                          return restoredTab.isReadyToDisplay &&
                                 !restoredTab.isLoading &&
                                 [restoredTab.title isEqualToString:closedTitle];
                        },
                        ^(BOOL shown) {
                          if (!host.window.isVisible ||
                              !(host.window.occlusionState &
                                NSWindowOcclusionStateVisible)) {
                            HostLog(@"SKIP %@: restored tab painting, the host "
                                    @"window is not on screen (loaded %d, "
                                    @"visibility %ld)",
                                    name, !restoredTab.isLoading,
                                    (long)restoredTab.visibility);
                            shown = !restoredTab.isLoading &&
                                    [restoredTab.title isEqualToString:closedTitle] &&
                                    restoredTab.url != nil;
                          }
                          HostExpect(shown,
                                     @"%@: the restored tab shown in a window loads "
                                     @"and is ready to display (%@, ready %d, "
                                     @"visibility %ld)",
                                     name, restoredTab.title,
                                     restoredTab.isReadyToDisplay,
                                     (long)restoredTab.visibility);
                          [view removeFromSuperview];
                          [restoredTab close];
                          CheckRestoreAfter(host, browser, delegate, names, closers,
                                            index + 1, next);
                        });
                  });
            });
      });
}

static void CheckRestore(HostDelegate* host, dispatch_block_t next) {
  ArcBrowser* browser =
      [host.application createBrowser:host.context
                         withDelegate:nil
                            forWindow:NSUUID.UUID.UUIDString];
  BrowserScenarioBrowserDelegate* delegate =
      [[BrowserScenarioBrowserDelegate alloc] init];
  [browser setDelegate:(id<ArcBrowserDelegate>)delegate];
  [browser.sidePanel setDelegate:(id<ArcBrowserSidePanelDelegate>)delegate];
  HostExpect(!browser.isCastEnabled,
             @"isCastEnabled is NO before the browser's first tab");
  NSArray<NSString*>* names =
      @[ @"close", @"closeWithForegroundCommitTiming:", @"discard",
         @"window.close()" ];
  NSArray<CloseTab>* closers = @[
    ^(ArcWebContents* tab) {
      [tab close];
    },
    ^(ArcWebContents* tab) {
      [tab closeWithForegroundCommitTiming:0];
    },
    ^(ArcWebContents* tab) {
      [tab discard];
    },
    ^(ArcWebContents* tab) {
      [tab executeJavascript:@"window.close(); 0"
                      reason:@"test"
                  completion:^(NSString* result, BOOL success){
                  }];
    },
  ];
  CheckRestoreAfter(host, browser, delegate, names, closers, 0, next);
}

static BOOL CookiesContain(NSArray* cookies, NSString* name) {
  for (ArcCookie* cookie in cookies) {
    if ([cookie isKindOfClass:[ArcCookie class]] &&
        [cookie.name isEqualToString:name]) {
      return YES;
    }
  }
  return NO;
}

static BOOL EnginesContain(NSArray* engines, NSString* keyword) {
  for (ArcSearchEngine* engine in engines) {
    if ([engine.keyword isEqualToString:keyword]) {
      return YES;
    }
  }
  return NO;
}

static void CheckWindows(HostDelegate* host, dispatch_block_t next) {
  ArcBrowser* second = [host.application createBrowser:host.context
                                          withDelegate:nil
                                             forWindow:NSUUID.UUID.UUIDString];
  HostExpect(second.type == 0 && second.isInitialized &&
                 ![second.sessionId isEqual:host.browser.sessionId],
             @"second normal window with its own session id");
  HostExpect(second.sidePanel != nil && second.sidePanel == second.sidePanel,
             @"sidePanel is one object per browser");
  ArcBrowser* popup = [host.application createPopupBrowser:host.context
                                              withDelegate:nil];
  HostExpect(popup.type == 1, @"popup browser has type 1");

  ArcWebContents* tab =
      [second createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  BrowserScenarioTab* recorder = [[BrowserScenarioTab alloc] init];
  [tab setUIDelegate:(id<ArcWebContentsUIDelegate>)recorder];
  [tab.navigationController load:[NSURL URLWithString:@"about:blank"]
                 initiatorOrigin:nil];
  NSInteger sessionID = tab.sessionId.identifier;
  __block BOOL calledBack = NO;
  [second tryToCloseSkipBeforeUnloadHandlers:NO
                                    callback:^(NSInteger result) {
                                      calledBack = YES;
                                      HostExpect(result == 0,
                                                 @"close callback receives 0");
                                      NSArray* expected = @[
                                        [NSString stringWithFormat:
                                                      @"closingImminent:%ld",
                                                      (long)sessionID],
                                        @"didClose:-1"
                                      ];
                                      HostExpect(
                                          [recorder.events isEqual:expected],
                                          @"tab close callbacks before the "
                                          @"browser callback: %@",
                                          recorder.events);
                                      HostExpect(!second.isInitialized,
                                                 @"closed browser reports "
                                                 @"isInitialized NO");
                                      HostExpect(tab.navigationController !=
                                                     nil,
                                                 @"closed tab still answers "
                                                 @"navigationController");
                                      [popup
                                          tryToCloseSkipBeforeUnloadHandlers:YES
                                                                    callback:^(
                                                                        NSInteger
                                                                            r) {
                                                                      next();
                                                                    }];
                                    }];
  HostExpect(!calledBack, @"close callback is asynchronous");
}

static void CheckCookies(HostDelegate* host, dispatch_block_t next) {
  ArcBrowser* browser = host.browser;
  NSURL* url = [NSURL URLWithString:@"https://example.com/"];
  ArcCookie* cookie = [[ArcCookie alloc] init];
  cookie.name = @"arc_alive_test";
  cookie.value = @"1";
  cookie.domain = @"example.com";
  cookie.path = @"/";
  cookie.secure = YES;
  cookie.expirationDate = NSDate.date.timeIntervalSince1970 + 3600;
  [browser setCookie:url withCookie:cookie];
  HostAfter(0.5, ^{
    [browser getAllCookies:url
                completion:^(NSArray* cookies) {
                  HostExpect(CookiesContain(cookies, @"arc_alive_test"),
                             @"setCookie: then getAllCookies:completion: "
                             @"finds it (%lu cookies)",
                             (unsigned long)cookies.count);
                  [browser removeCookie:url withName:@"arc_alive_test"];
                  HostAfter(0.5, ^{
                    [browser getAllCookies:^(NSArray* all) {
                      HostExpect(!CookiesContain(all, @"arc_alive_test"),
                                 @"removeCookie:withName: removes it");
                      next();
                    }];
                  });
                }];
  });
}

static void CheckSearchEngines(HostDelegate* host, dispatch_block_t next) {
  ArcBrowserContextPreferences* prefs = host.context.preferences;
  HostExpect(prefs == host.context.preferences,
             @"preferences is one object per context");
  NSURL* downloads = prefs.downloadFilePath;
  HostExpect(downloads.isFileURL && [downloads.absoluteString hasSuffix:@"/"],
             @"downloadFilePath is a directory file URL: %@", downloads);
  for (ArcBrowserContextAttributes* attributes in
       [host.application availableBrowserContextAttributes]) {
    HostExpect(attributes.userColor != nil, @"%@ has a userColor (%u,%u,%u,%u)",
               attributes.directoryBasename, attributes.userColor.r,
               attributes.userColor.g, attributes.userColor.b,
               attributes.userColor.a);
  }
  BrowserScenarioPrefsObserver* observer =
      [[BrowserScenarioPrefsObserver alloc] init];
  [prefs addObserver:observer];
  HostWaitUntil(
      10,
      ^BOOL {
        return observer.searchEngineUpdates > 0;
      },
      ^(BOOL satisfied) {
        HostExpect(satisfied, @"browserContextPreferencesDidUpdateSearchEngines:");
        NSArray* engines = [prefs getSearchEngines];
        HostExpect(engines.count > 0, @"getSearchEngines lists %lu engines",
                   (unsigned long)engines.count);
        HostExpect([prefs getDefaultSearchEngine].url.length > 0,
                   @"default search engine %@",
                   [prefs getDefaultSearchEngine].name);
        ArcSearchEngine* engine =
            [[ArcSearchEngine alloc] init:@"Arc Alive Test"
                                  keyword:@"arcalive"
                                      url:@"https://example.com/?q=%s"
                               faviconUrl:nil];
        NSError* error = nil;
        HostExpect([prefs addSearchEngine:engine error:&error],
                   @"addSearchEngine:error: (%@)", error);
        HostExpect(EnginesContain([prefs getSearchEngines], @"arcalive"),
                   @"added engine is listed");
        HostExpect([prefs removeSearchEngine:engine error:&error],
                   @"removeSearchEngine:error: (%@)", error);
        HostExpect(!EnginesContain([prefs getSearchEngines], @"arcalive"),
                   @"removed engine is gone");
        BOOL suggest = prefs.searchSuggestEnabled;
        prefs.searchSuggestEnabled = !suggest;
        HostExpect(prefs.searchSuggestEnabled == !suggest,
                   @"searchSuggestEnabled round-trips");
        prefs.searchSuggestEnabled = suggest;
        [prefs removeObserver:observer];
        next();
      });
}

static void CheckContentSettings(HostDelegate* host, dispatch_block_t next) {
  ArcBrowserContext* context = host.context;
  NSURL* origin = [NSURL URLWithString:@"https://example.com"];
  ArcSiteSettingInfo* info = [context getContentSettingForOrigin:origin
                                          withContentSettingType:29];
  HostExpect([info isKindOfClass:[ArcSiteSettingInfo class]] &&
                 info.siteSetting == 0,
             @"untouched origin reports siteSetting 0");
  [context setContentSettingsForOrigin:origin
               withContentSettingTypes:@[ @6 ]
                       withSiteSetting:2];
  ArcSiteSettingInfo* blocked = [context getContentSettingForOrigin:origin
                                             withContentSettingType:6];
  HostExpect(blocked.siteSetting == 2 && blocked.contentSettingsType == 6,
             @"notifications blocked for the origin (%lu)",
             (unsigned long)blocked.siteSetting);
  NSArray* changed = [context getChangedContentSettingsForOrigin:origin];
  HostExpect(changed.count >= 1, @"changed settings list the rule");
  [context setContentSettingsForOrigin:origin
               withContentSettingTypes:@[ @6 ]
                       withSiteSetting:0];
  ArcSiteSettingInfo* reset = [context getContentSettingForOrigin:origin
                                           withContentSettingType:6];
  HostExpect(reset.siteSetting == 0,
             @"resetting returns the origin to default");

  ArcBrowser* browser = host.browser;
  BOOL allowed = browser.isJavaScriptFromAppleEventsAllowed;
  [browser toggleJavaScriptFromAppleEventsAllowed];
  HostExpect(browser.isJavaScriptFromAppleEventsAllowed == !allowed,
             @"toggleJavaScriptFromAppleEventsAllowed flips the pref");
  [browser toggleJavaScriptFromAppleEventsAllowed];

  __block BOOL faviconCalled = NO;
  [context favicon:[NSURL URLWithString:HostOption(@"host-url",
                                                   @"https://example.com")]
        completion:^(NSImage* image) {
          faviconCalled = YES;
          HostLog(@"favicon:completion: -> %@",
                  image ? NSStringFromSize(image.size) : @"nil");
          next();
        }];
  HostExpect(!faviconCalled, @"favicon completion is asynchronous");
}

static void CheckProfiles(HostDelegate* host, dispatch_block_t next) {
  NSError* error = nil;
  BOOL started = [host.application
      createBrowserContext:@"Arc Alive Hidden"
                  isHidden:YES
                      type:0
                completion:^(ArcBrowserContext* context) {
                  NSString* name = context.id.directoryBasename;
                  HostExpect(context != nil && name.length &&
                                 ![name isEqualToString:@"Default"],
                             @"hidden profile created: %@", name);
                  HostExpect([host.application getBrowserContext:name
                                                            type:0] == context,
                             @"getBrowserContext finds the new profile");
                  NSError* deleteError = nil;
                  HostExpect([host.application deleteBrowserContext:name
                                                              error:&deleteError],
                             @"deleteBrowserContext: (%@)", deleteError);
                  HostExpect(![host.application
                                 deleteBrowserContext:@"No Such Profile"
                                                error:&deleteError] &&
                                 deleteError != nil,
                             @"deleting an unknown profile fails with an error");
                  next();
                }
                     error:&error];
  HostExpect(started, @"createBrowserContext: accepted (%@)", error);
  if (!started) {
    next();
  }
  HostExpect([host.application debugProperties].count > 0,
             @"debugProperties lists entries");
}

HOST_SCENARIO(browser) {
  CheckWindows(host, ^{
    CheckCookies(host, ^{
      CheckSearchEngines(host, ^{
        CheckContentSettings(host, ^{
          CheckRestore(host, ^{
            CheckProfiles(host, done);
          });
        });
      });
    });
  });
}
