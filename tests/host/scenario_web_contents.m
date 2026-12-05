// Web contents checks: the 26 KVO key paths of runtime-observations.md 7.4,
// navigation callback order (7.7), back/forward list, find, zoom, scripting,
// a JavaScript confirm, window.open with Arc's dispositions (10.5), a
// geolocation permission request (10.6), a context menu the delegate declines
// (10.9) and the close callback order (7.6). Pages are served from a
// temporary directory by a local python3 http.server, so no network is used.

#import <CoreLocation/CoreLocation.h>

#import "host.h"

// Sent by the app although the static spec lists zoomFactor as readonly
// (integration report 001, finding 3).
@interface ArcWebContents (ZoomSetter)
- (void)setZoomFactor:(float)zoomFactor;
@end

static NSArray<NSString*>* KeyPaths(void) {
  return @[
    @"title", @"url", @"isLoading", @"loadProgress", @"canGoBack",
    @"canGoForward", @"favicon", @"backForwardList", @"undoableFieldActive",
    @"freeformTextFieldActive", @"passwordTextFieldActive", @"tabTraits",
    @"state", @"zoomLevel", @"themeColor", @"selectedText", @"isReadyToDisplay",
    @"pendingRenderFrameViewportSize", @"navigationID", @"hadFormOrUserEdits",
    @"hasDirtyTextField", @"rootBackgroundColor", @"inputEvent",
    @"blockedResourceCount", @"visibility", @"hasFocus"
  ];
}

typedef void (^Step)(dispatch_block_t next);

static void RunSteps(NSArray<Step>* steps, NSUInteger index,
                     dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    HostAfter(0.2, ^{
      RunSteps(steps, index + 1, done);
    });
  });
}

// Implements only the delegate methods it checks; the engine tests
// respondsToSelector: before each callback.
@interface WCProbe : NSObject
@property(nonatomic, strong) NSMutableArray<NSString*>* events;
@property(nonatomic, strong) NSMutableDictionary<NSString*, NSNumber*>* kvoCounts;
@property(nonatomic, strong) NSMutableSet<NSValue*>* backForwardLists;
@property(nonatomic, strong) NSMutableArray<ArcNavigationAction*>* actions;
@property(nonatomic, strong) ArcWebContents* popup;
@property(nonatomic) NSInteger popupDisposition;
@property(nonatomic, copy) NSString* confirmTitle;
@property(nonatomic, strong) NSArray<ArcPermissionRequest*>* permissionRequests;
@property(nonatomic, strong) ArcContextMenuElementInfo* menuElement;
@property(nonatomic, strong) ArcMenuModel* menuModel;
@property(nonatomic, strong) ArcNavigation* startedNavigation;
@property(nonatomic, strong) NSImage* thumbnail;
@property(nonatomic) BOOL nativeMenuTracked;
@property(nonatomic) BOOL menuAnswer;
@property(nonatomic, copy) NSString* permissionName;
@property(nonatomic, strong) NSImage* capturedImage;
@property(nonatomic) BOOL holdPermission;
@property(nonatomic, copy) void (^heldCompletion)(NSUInteger);
@property(nonatomic) NSInteger permissionAsks;
@property(nonatomic) NSInteger permissionCloses;
@property(nonatomic, copy) NSURL* popupTarget;
@property(nonatomic) NSInteger menuQueries;
@property(nonatomic, copy) NSString* sourceLanguage;
@property(nonatomic) NSInteger groupIdQueries;
@end

@implementation WCProbe

- (instancetype)init {
  if ((self = [super init])) {
    _events = [NSMutableArray array];
    _kvoCounts = [NSMutableDictionary dictionary];
    _backForwardLists = [NSMutableSet set];
    _actions = [NSMutableArray array];
  }
  return self;
}

- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  if (![NSThread isMainThread]) {
    HostExpect(NO, @"KVO %@ on the main thread", keyPath);
  }
  self.kvoCounts[keyPath] = @(self.kvoCounts[keyPath].integerValue + 1);
  id value = change[NSKeyValueChangeNewKey];
  if ([keyPath isEqualToString:@"backForwardList"] &&
      [value isKindOfClass:[ArcBackForwardList class]]) {
    [self.backForwardLists addObject:[NSValue valueWithNonretainedObject:value]];
  }
}

- (BOOL)seen:(NSString*)event {
  return [self.events containsObject:event];
}

- (NSUInteger)indexOf:(NSString*)event {
  return [self.events indexOfObject:event];
}

// ArcWebContentsNavigationDelegate

// Answers like the app without other rules: the action's own disposition,
// and a new foreground tab (2) for a popup (runtime-observations.md 10.5, 11.2).
- (NSInteger)webContents:(ArcWebContents*)webContents
    decidePolicyForNavigationAction:(ArcNavigationAction*)navigationAction {
  [self.actions addObject:navigationAction];
  [self.events addObject:@"decidePolicy"];
  return navigationAction.navigationDisposition == 6
             ? 2
             : navigationAction.navigationDisposition;
}

- (BOOL)actionsInRange {
  for (ArcNavigationAction* action in self.actions) {
    if (action.navigationDisposition < 0 || action.navigationDisposition > 11 ||
        action.navigationType > 4) {
      return NO;
    }
  }
  return YES;
}

// ArcWebContentsNavigationObserver

- (void)webContents:(ArcWebContents*)webContents
    didStartProvisionalNavigation:(ArcNavigation*)provisionalNavigation {
  [self.events addObject:@"start"];
  self.startedNavigation = provisionalNavigation;
}

- (void)webContents:(ArcWebContents*)webContents
     thumbnailReady:(NSImage*)thumbnailReady {
  self.thumbnail = thumbnailReady;
}

- (void)webContents:(ArcWebContents*)webContents
    didCaptureImage:(NSImage*)captureImage {
  self.capturedImage = captureImage;
}

- (void)webContents:(ArcWebContents*)webContents
    didDetermineSourceLanguage:(NSString*)determineSourceLanguage
            isTranslateEnabled:(BOOL)translateEnabled
                targetLanguage:(NSString*)targetLanguage
          isTranslationPending:(BOOL)translationPending {
  self.sourceLanguage = determineSourceLanguage;
}

- (NSInteger)browser:(ArcBrowser*)browser
    extensionGroupIdForTabWithSessionId:(NSInteger)tabWithSessionId {
  self.groupIdQueries++;
  return -1;
}

- (void)webContents:(ArcWebContents*)webContents
    didCommitNavigation:(ArcNavigation*)commitNavigation {
  [self.events addObject:@"commit"];
}

- (void)webContents:(ArcWebContents*)webContents
    didFinishNavigation:(ArcNavigation*)navigation {
  [self.events addObject:@"finish"];
}

- (void)webContents:(ArcWebContents*)webContents
    didReceiveServerRedirectForProvisionalNavigation:
        (ArcNavigation*)provisionalNavigation {
}

- (void)webContents:(ArcWebContents*)webContents
    didFailNavigation:(ArcNavigation*)navigation {
  [self.events addObject:@"fail"];
}

- (void)webContents:(ArcWebContents*)webContents
    didFailProvisionalNavigation:(ArcNavigation*)provisionalNavigation
                       withError:(NSError*)error {
  [self.events addObject:@"failProvisional"];
}

- (void)webContents:(ArcWebContents*)webContents
    didStartInPageNavigation:(ArcNavigation*)pageNavigation {
}

- (void)webContents:(ArcWebContents*)webContents
    didFinishInPageNavigation:(ArcNavigation*)pageNavigation {
}

// ArcWebContentsUIDelegate (the subset this scenario looks at; the engine
// checks respondsToSelector: before every call)

- (void)webContents:(ArcWebContents*)webContents
    didChangeStatusText:(NSString*)statusText {
  if (!statusText.length) {
    [self.events addObject:@"statusText"];
  }
}

- (void)webContentsRenderViewReady:(ArcWebContents*)webContentsRenderViewReady {
  [self.events addObject:@"renderViewReady"];
}

- (void)webContents:(ArcWebContents*)webContents
    didChangeVisibleSecurityState:(ArcSecureContext*)visibleSecurityState {
  [self.events addObject:@"security"];
}

- (void)webContents:(ArcWebContents*)webContents
    didCreateNewWebContent:(ArcWebContents*)createNewWebContent
                 targetURL:(NSURL*)targetURL
               disposition:(NSInteger)disposition {
  [self.events addObject:@"newWebContent"];
  self.popup = createNewWebContent;
  self.popupDisposition = disposition;
  self.popupTarget = targetURL;
  [createNewWebContent setUIDelegate:(id<ArcWebContentsUIDelegate>)self];
  [createNewWebContent
      setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)self];
}

- (void)webContents:(ArcWebContents*)webContents
    willRunJavaScriptConfirmPanel:(NSString*)runJavaScriptConfirmPanel
                      withMessage:(NSString*)message
                       completion:(void (^)(BOOL))completion {
  [self.events addObject:@"confirm"];
  self.confirmTitle = runJavaScriptConfirmPanel;
  HostAfter(0.3, ^{
    completion(YES);
  });
}

- (void)webContentsWillCloseJavaScriptPanel:
    (ArcWebContents*)webContentsWillCloseJavaScriptPanel {
  [self.events addObject:@"panelClosed"];
}

- (void)webContents:(ArcWebContents*)webContents
    willAskForPermission:(ArcDisplayNameOrOrigin*)permission
            withRequests:(NSArray*)requests
       withQuietUIReason:(NSUInteger)quietUIReason
              completion:(void (^)(NSUInteger))completion {
  [self.events addObject:@"permission"];
  self.permissionRequests = requests;
  self.permissionName = permission.nameOrOrigin;
  self.permissionAsks++;
  if (self.holdPermission) {
    self.heldCompletion = completion;
    return;
  }
  HostAfter(0.3, ^{
    completion(1);
  });
}

- (void)webContentsClosePermission:(ArcWebContents*)webContents {
  self.permissionCloses++;
}

- (BOOL)webContents:(ArcWebContents*)webContents
    willShowContextMenu:(ArcMenuModel*)showContextMenu
            withElement:(ArcContextMenuElementInfo*)element {
  [self.events addObject:@"contextMenu"];
  self.menuModel = showContextMenu;
  self.menuElement = element;
  self.menuQueries++;
  if (self.menuAnswer) {
    [showContextMenu menuWillShow];
    ArcMenuModel* model = showContextMenu;
    HostAfter(0.2, ^{
      [model menuWillClose];
    });
  }
  return self.menuAnswer;
}

- (void)webContentsClosingImminent:(ArcWebContents*)webContentsClosingImminent
                     withSessionID:(ArcSessionID*)sessionID {
  [self.events addObject:sessionID.identifier == -1 ? @"closingImminent(-1)"
                                                    : @"closingImminent"];
}

- (void)webContents:(ArcWebContents*)webContents
    didCloseWithSessionID:(ArcSessionID*)sessionID {
  [self.events addObject:sessionID.identifier == -1 ? @"didClose(-1)"
                                                    : @"didClose"];
}

// ArcWebContentsMediaSessionDelegate

- (void)webContentsPiPControllerDestroyed:
    (ArcWebContents*)webContentsPiPControllerDestroyed {
  [self.events addObject:@"pipDestroyed"];
}

@end

static NSTask* StartServer(NSString* root, int port) {
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", port], @"--bind",
    @"127.0.0.1", @"--directory", root
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  return task;
}

static void WritePage(NSString* root, NSString* name, NSString* html) {
  [html writeToFile:[root stringByAppendingPathComponent:name]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

static void Click(NSWindow* window, NSView* view, NSEventType down,
                  NSEventType up) {
  [NSApp activateIgnoringOtherApps:YES];
  [window makeKeyAndOrderFront:nil];
  NSPoint point = [view convertPoint:NSMakePoint(NSMidX(view.bounds), 60)
                              toView:nil];
  NSEventType types[2] = {down, up};
  for (int i = 0; i < 2; ++i) {
    NSEvent* event = [NSEvent mouseEventWithType:types[i]
                                        location:point
                                   modifierFlags:0
                                       timestamp:NSProcessInfo.processInfo
                                                     .systemUptime
                                    windowNumber:window.windowNumber
                                         context:nil
                                     eventNumber:0
                                      clickCount:1
                                        pressure:i == 0 ? 1.0 : 0.0];
    [window sendEvent:event];
  }
}

HOST_SCENARIO(web_contents) {
  int port = 18000 + (int)(NSProcessInfo.processInfo.processIdentifier % 1000);
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:@"arc-alive-wc-%d",
                                                                port]];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  WritePage(root, @"index.html",
            @"<html><head><title>WC Test</title></head><body "
            @"style='margin:0'><button id=b style='width:100%;height:120px' "
            @"onclick=\"window.clicks=(window.clicks||0)+1;"
            @"window.opened=!!window.open('popup.html')\">open</button><p>alpha beta "
            @"alpha</p><button id=f onclick=\"window.open('popup.html', '', "
            @"'width=300,height=200')\">featured</button>"
            @"<a id=t target=_blank href='popup.html'>blank</a></body></html>");
  WritePage(root, @"onload_popup.html",
            @"<html><head><title>Onload Popup</title></head><body "
            @"onload=\"window.opened=!!window.open('popup.html', '', "
            @"'width=300,height=200')\">onload</body></html>");
  WritePage(root, @"themed.html",
            @"<html><head><title>Themed</title><meta name=theme-color "
            @"content='#336699'></head><body>themed</body></html>");
  WritePage(root, @"image.html",
            @"<html><head><title>Image</title></head><body style='margin:0'>"
            @"<canvas id=c width=800 height=600></canvas><script>"
            @"const c = document.getElementById('c'), g = c.getContext('2d');"
            @"g.fillStyle = '#c03'; g.fillRect(0, 0, 800, 600);"
            @"const i = new Image(); i.id = 'img'; i.src = c.toDataURL();"
            @"i.style = 'display:block;width:100vw;height:100vh';"
            @"document.body.replaceChildren(i);</script></body></html>");
  WritePage(root, @"page2.html",
            @"<html><head><title>Page Two</title></head><body>two</body></html>");
  WritePage(root, @"popup.html",
            @"<html><head><title>Popup</title></head><body>popup</body></html>");
  NSTask* server = StartServer(root, port);
  NSString* base = [NSString stringWithFormat:@"http://127.0.0.1:%d/", port];

  WCProbe* probe = [[WCProbe alloc] init];
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  [browser setDelegate:(id<ArcBrowserDelegate>)probe];
  [browser setWindow:host.window];
  ArcWebContents* contents =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  ArcWebContents* second =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  HostExpect([contents.diagnosticId isKindOfClass:[NSNumber class]] &&
                 second.diagnosticId.integerValue >
                     contents.diagnosticId.integerValue,
             @"diagnosticId is an increasing NSNumber (%@, %@)",
             contents.diagnosticId, second.diagnosticId);
  [second close];
  HostExpect(contents.mediaSession.owner == contents,
             @"mediaSession exists with its owner from creation");
  ArcFreezingVoteToken* vote = [contents emitFreezingVote:1];
  HostExpect([vote isKindOfClass:[ArcFreezingVoteToken class]],
             @"emitFreezingVote: returns a token");
  [vote clearVote];
  HostExpect(contents.isScaleFactorOne, @"isScaleFactorOne YES at default");
  HostExpect(contents != nil, @"createWebContents:");
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [contents setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)probe];
  [contents.mediaSession
      setDelegate:(id<ArcWebContentsMediaSessionDelegate>)probe];
  [contents.navigationController
      addObserver:(id<ArcWebContentsNavigationObserver>)probe];
  [contents.thumbnailsGenerator
      addObserver:(id<ArcWebContentsThumbnailsGeneratorObserver>)probe];
  NSKeyValueObservingOptions options =
      NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial;
  for (NSString* keyPath in KeyPaths()) {
    [contents addObserver:probe forKeyPath:keyPath options:options context:nil];
  }
  NSUInteger initialCount = 0;
  for (NSString* keyPath in KeyPaths()) {
    initialCount += probe.kvoCounts[keyPath].integerValue >= 1;
  }
  HostExpect(initialCount == 26, @"all 26 key paths deliver an initial value (%lu)",
             (unsigned long)initialCount);
  HostExpect(contents.title == nil && contents.url == nil &&
                 contents.favicon == nil && contents.selectedText == nil,
             @"title, url, favicon, selectedText start nil");

  NSView* view = contents.nativeView;
  NSView* oldView = host.webContents.nativeView;
  view.frame = host.window.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  oldView.hidden = YES;
  [host.window.contentView addSubview:view];

  __block NSUInteger listsBefore = 0;
  NSArray<Step>* steps = @[
    ^(dispatch_block_t next) {
      NSURL* probeURL = [NSURL URLWithString:[base stringByAppendingString:@"page2.html"]];
      HostWaitUntil(10, ^BOOL {
        return [NSData dataWithContentsOfURL:probeURL] != nil;
      },
                    ^(BOOL up) {
                      HostExpect(up, @"local test server answers");
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      ArcNavigation* returned = [contents.navigationController
                         load:[NSURL URLWithString:[base stringByAppendingString:
                                                              @"index.html"]]
              initiatorOrigin:nil
                   transition:1
               fromAddressBar:YES
          typedWithHttpScheme:NO];
      HostExpect(returned != nil && ![probe seen:@"start"] &&
                     ![probe seen:@"statusText"],
                 @"load: returns an ArcNavigation before any navigation "
                 @"callback");
      HostWaitUntil(5, ^BOOL {
        return probe.startedNavigation != nil;
      },
                    ^(BOOL started) {
                      HostExpect(started && [probe.startedNavigation isEqual:returned] &&
                                     probe.startedNavigation.hash == returned.hash,
                                 @"didStartProvisionalNavigation: carries an "
                                 @"ArcNavigation equal to the returned one");
                    });
      HostWaitUntil(15, ^BOOL {
        return [probe seen:@"finish"] && !contents.isLoading;
      },
                    ^(BOOL ok) {
                      HostExpect(ok, @"index.html loads");
                      HostExpect([contents.title isEqualToString:@"WC Test"],
                                 @"title KVO value (%@)", contents.title);
                      HostExpect(![probe seen:@"decidePolicy"],
                                 @"no decidePolicyForNavigationAction: for the "
                                 @"app's own load:");
                      HostExpect([probe indexOf:@"statusText"] < [probe indexOf:@"start"] &&
                                     [probe indexOf:@"start"] < [probe indexOf:@"commit"] &&
                                     [probe indexOf:@"commit"] < [probe indexOf:@"finish"],
                                 @"statusText, start, commit, finish order (%@)",
                                 [probe.events componentsJoinedByString:@","]);
                      HostExpect([probe seen:@"renderViewReady"] &&
                                     [probe seen:@"security"],
                                 @"renderViewReady and security state "
                                 @"delivered");
                      HostExpect(probe.groupIdQueries > 0,
                                 @"browser:extensionGroupIdForTabWithSessionId: "
                                 @"asked");
                      HostExpect(contents.navigationID == 1, @"navigationID 1 (%d)",
                                 contents.navigationID);
                      HostExpect(contents.loadProgress == 1.0, @"loadProgress 1.0");
                      HostExpect(contents.visibility == 2,
                                 @"visibility 2 in a visible window (%ld)",
                                 (long)contents.visibility);
                      HostExpect([contents.backForwardList.currentItem.url.absoluteString
                                     hasSuffix:@"index.html"],
                                 @"backForwardList currentItem");
                      HostExpect(fabsf(contents.zoomLevel - 1.0f) < 0.001,
                                 @"zoomLevel 1.0");
                      listsBefore = probe.backForwardLists.count;
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      NSUInteger canGoBackBefore = probe.kvoCounts[@"canGoBack"].integerValue;
      [contents.navigationController
                     load:[NSURL URLWithString:[base stringByAppendingString:
                                                          @"page2.html"]]
          initiatorOrigin:nil];
      HostWaitUntil(10, ^BOOL {
        return [contents.title isEqualToString:@"Page Two"] && !contents.isLoading;
      },
                    ^(BOOL ok) {
                      HostExpect(ok && contents.canGoBack && !contents.canGoForward,
                                 @"second page: canGoBack YES, canGoForward NO");
                      HostExpect(contents.backForwardList.backList.count == 1 &&
                                     [contents.backForwardList.backList.firstObject
                                         isKindOfClass:[ArcBackForwardListItem class]],
                                 @"backList has the first page");
                      HostExpect(probe.kvoCounts[@"canGoBack"].integerValue >
                                     canGoBackBefore,
                                 @"canGoBack notified on navigation");
                      HostExpect(probe.backForwardLists.count > listsBefore,
                                 @"backForwardList is a new object per change");
                      ArcNavigation* back = [contents.navigationController goBack];
                      HostExpect([back isKindOfClass:[ArcNavigation class]],
                                 @"goBack returns an ArcNavigation");
                      HostExpect([contents.backForwardList.backItem.url
                                     isKindOfClass:[NSURL class]] &&
                                     contents.backForwardList.forwardItem == nil,
                                 @"backItem url is an NSURL, no forwardItem yet");
                      HostWaitUntil(10, ^BOOL {
                        return [contents.title isEqualToString:@"WC Test"] &&
                               contents.canGoForward;
                      },
                                    ^(BOOL back) {
                                      HostExpect(back, @"goBack returns to the "
                                                       @"first page");
                                      HostExpect(contents.backForwardList.forwardList
                                                         .count == 1 &&
                                                     contents.backForwardList
                                                         .forwardItem != nil,
                                                 @"forwardList and forwardItem "
                                                 @"after goBack");
                                      HostExpect([[contents.navigationController
                                                     reload]
                                                     isKindOfClass:[ArcNavigation class]],
                                                 @"reload returns an ArcNavigation");
                                      next();
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      HostWaitUntil(10, ^BOOL {
        return probe.thumbnail != nil && !contents.isLoading;
      },
                    ^(BOOL ok) {
                      HostExpect(probe.thumbnail != nil,
                                 @"webContents:thumbnailReady: with an NSImage");
                      HostExpect(![probe.sourceLanguage isEqualToString:@"und"],
                                 @"no didDetermineSourceLanguage: with und for "
                                 @"a page without a determined language (%@)",
                                 probe.sourceLanguage);
                      HostExpect(contents.supportedTranslateLanguages.count > 0,
                                 @"supportedTranslateLanguages (%lu)",
                                 (unsigned long)contents
                                     .supportedTranslateLanguages.count);
                      [contents setZoomFactor:1.1f];
                      HostWaitUntil(5, ^BOOL {
                        return fabsf(contents.zoomLevel - 1.1f) < 0.01f;
                      },
                                    ^(BOOL zoomed) {
                                      HostExpect(zoomed && contents.isScaleFactorOne,
                                                 @"setZoomFactor: 1.1 updates "
                                                 @"zoomLevel (%f), page scale "
                                                 @"stays one",
                                                 contents.zoomLevel);
                                      [contents resetZoomAndScaleFactors];
                                      HostWaitUntil(5, ^BOOL {
                                        return fabsf(contents.zoomLevel - 1.0f) < 0.001f &&
                                               contents.isScaleFactorOne;
                                      },
                                                    ^(BOOL reset) {
                                                      HostExpect(reset,
                                                                 @"resetZoomAndScaleFactors");
                                                      next();
                                                    });
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      [contents find:@"alpha"
             forward:YES
           matchCase:NO
           findMatch:YES
          completion:^(ArcFindResult* result) {
            HostExpect([NSThread isMainThread], @"find completion on main");
            HostExpect(result.numMatches == 2 && result.activeMatchOrdinal == 1,
                       @"find alpha: 2 matches, active 1 (%ld, %ld)",
                       (long)result.numMatches, (long)result.activeMatchOrdinal);
            [contents find:@""
                   forward:YES
                 matchCase:NO
                 findMatch:YES
                completion:^(ArcFindResult* empty) {
                  HostExpect(empty.numMatches == 0 && empty.activeMatchOrdinal == -1,
                             @"empty find: 0 matches, ordinal -1");
                  [contents stopFind];
                  next();
                }];
          }];
    },
    ^(dispatch_block_t next) {
      __block BOOL returned = NO;
      [contents executeJavascript:@"1 + 1"
                           reason:@"test"
                       completion:^(NSString* result, BOOL success) {
                         HostExpect(returned, @"executeJavascript completes "
                                              @"asynchronously");
                         HostExpect([result isEqualToString:@"2"] && success,
                                    @"executeJavascript 1 + 1 -> 2 (%@)", result);
                         [contents executeJavascript:@"undefined"
                                              reason:@"test"
                                          completion:^(NSString* r, BOOL s) {
                                            HostExpect([r isEqualToString:@"null"] && s,
                                                       @"undefined -> null, YES");
                                            next();
                                          }];
                       }];
      returned = YES;
    },
    ^(dispatch_block_t next) {
      [contents executeJavascript:@"confirm('Continue?')"
                           reason:@"test"
                       completion:^(NSString* result, BOOL success) {
                         HostExpect([result isEqualToString:@"true"],
                                    @"confirm answered YES returns true (%@)", result);
                         HostExpect([probe.confirmTitle
                                        isEqualToString:[NSString
                                                            stringWithFormat:
                                                                @"127.0.0.1:%d says",
                                                                port]],
                                    @"confirm title (%@)", probe.confirmTitle);
                         HostExpect([probe indexOf:@"confirm"] <
                                        [probe indexOf:@"panelClosed"],
                                    @"webContentsWillCloseJavaScriptPanel: after "
                                    @"the completion");
                         HostExpect(contents.javascriptPopupsDisplayedCount == 1,
                                    @"javascriptPopupsDisplayedCount 1");
                         contents.isBlockingJavascriptPopups = YES;
                         [contents
                             executeJavascript:@"confirm('Again?')"
                                        reason:@"test"
                                    completion:^(NSString* blocked, BOOL ok) {
                                      HostExpect([blocked isEqualToString:@"false"] &&
                                                     contents
                                                             .javascriptPopupsDisplayedCount ==
                                                         1,
                                                 @"blocked confirm returns false "
                                                 @"without a panel (%@)",
                                                 blocked);
                                      contents.isBlockingJavascriptPopups = NO;
                                      next();
                                    }];
                       }];
    },
    ^(dispatch_block_t next) {
      // No --disable-popup-blocking (integration report 003, finding 3): a
      // script click without a user gesture still reaches the app's policy.
      HostExpect(probe.actions.count == 0,
                 @"no policy callback for load:, goBack or reload (%lu)",
                 (unsigned long)probe.actions.count);
      [probe.actions removeAllObjects];
      [contents executeJavascript:@"document.getElementById('b').click()"
                           reason:@"test"
                       completion:^(NSString* r, BOOL s) {
                       }];
      HostWaitUntil(10, ^BOOL {
        return probe.popup != nil;
      },
                    ^(BOOL ok) {
                      if (!ok) {
                        [contents executeJavascript:
                                      @"JSON.stringify({clicks: window.clicks || 0, "
                                      @"opened: !!window.opened})"
                                             reason:@"test"
                                         completion:^(NSString* state, BOOL s) {
                                           HostLog(@"window.open page state %@", state);
                                         }];
                      }
                      HostExpect(ok, @"window.open reaches "
                                     @"didCreateNewWebContent:targetURL:disposition:");
                      HostExpect(probe.actions.firstObject.navigationType == 4 &&
                                     probe.actions.firstObject.navigationDisposition == 2,
                                 @"featureless window.open action has type 4, disposition 2 "
                                 @"(%lu, %ld)",
                                 (unsigned long)probe.actions.firstObject.navigationType,
                                 (long)probe.actions.firstObject.navigationDisposition);
                      HostExpect(probe.popupDisposition == 2,
                                 @"new contents announced with the returned "
                                 @"disposition 2 (%ld)",
                                 (long)probe.popupDisposition);
                      HostExpect([probe actionsInRange],
                                 @"every policy action has disposition 0-11 and "
                                 @"type 0-4");
                      HostExpect(probe.popup != contents &&
                                     probe.popup.isInitialized,
                                 @"popup is a new live ArcWebContents");
                      HostWaitUntil(10, ^BOOL {
                        return [probe.popup.title isEqualToString:@"Popup"];
                      },
                                    ^(BOOL loaded) {
                                      HostExpect(loaded, @"popup loads its page");
                                      [probe.popup close];
                                      next();
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      [probe.actions removeAllObjects];
      probe.popup = nil;
      [contents executeJavascript:@"document.getElementById('f').click()"
                           reason:@"test"
                       completion:^(NSString* r, BOOL s) {
                       }];
      HostWaitUntil(10, ^BOOL {
        return probe.popup != nil;
      },
                    ^(BOOL ok) {
                      HostExpect(ok && probe.actions.firstObject.navigationDisposition == 6,
                                 @"window.open with features asks with disposition 6 "
                                 @"(%ld)",
                                 (long)probe.actions.firstObject.navigationDisposition);
                      [probe.popup close];
                      [probe.actions removeAllObjects];
                      probe.popup = nil;
                      [contents executeJavascript:@"document.getElementById('t').click()"
                                           reason:@"test"
                                       completion:^(NSString* r, BOOL s) {
                                       }];
                      HostWaitUntil(10, ^BOOL {
                        return probe.popup != nil;
                      },
                                    ^(BOOL opened) {
                                      HostExpect(
                                          opened &&
                                              probe.actions.firstObject
                                                      .navigationDisposition == 2 &&
                                              probe.popupDisposition == 2,
                                          @"target=_blank link asks with disposition 2 "
                                          @"and is announced with 2 (%ld, %ld)",
                                          (long)probe.actions.firstObject
                                              .navigationDisposition,
                                          (long)probe.popupDisposition);
                                      [probe.popup close];
                                      next();
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      [probe.actions removeAllObjects];
      probe.popup = nil;
      [contents executeJavascript:@"location.href = 'onload_popup.html'; 0"
                           reason:@"test"
                       completion:^(NSString* r, BOOL s) {
                       }];
      HostWaitUntil(10, ^BOOL {
        return probe.popup != nil;
      },
                    ^(BOOL ok) {
                      ArcNavigationAction* popupAction = nil;
                      for (ArcNavigationAction* action in probe.actions) {
                        if (action.navigationType == 4) {
                          popupAction = action;
                        }
                      }
                      HostExpect(ok && popupAction.navigationDisposition == 6 &&
                                     probe.popupDisposition == 2,
                                 @"window.open from a load handler without a "
                                 @"gesture asks with type 4, disposition 6 and "
                                 @"opens with the returned 2 (%ld, %ld)",
                                 (long)popupAction.navigationDisposition,
                                 (long)probe.popupDisposition);
                      [contents
                          executeJavascript:@"String(window.opened)"
                                     reason:@"test"
                                 completion:^(NSString* opened, BOOL s) {
                                   HostExpect([opened isEqualToString:@"\"true\""],
                                              @"the page gets its window object "
                                              @"(%@)", opened);
                                   [probe.popup close];
                                   [contents executeJavascript:
                                                 @"location.href = 'index.html'; 0"
                                                        reason:@"test"
                                                    completion:^(NSString* r,
                                                                 BOOL s2) {
                                                    }];
                                   HostWaitUntil(10, ^BOOL {
                                     return [contents.title
                                         isEqualToString:@"WC Test"];
                                   },
                                                 ^(BOOL back) {
                                                   next();
                                                 });
                                 }];
                    });
    },
    ^(dispatch_block_t next) {
      [contents executeJavascript:
                    @"navigator.geolocation.getCurrentPosition(function(){}, "
                    @"function(e){document.title='geo ' + e.code;}); 0"
                           reason:@"test"
                       completion:^(NSString* result, BOOL success){
                       }];
      HostWaitUntil(10, ^BOOL {
        return [contents.title hasPrefix:@"geo "];
      },
                    ^(BOOL ok) {
                      ArcPermissionRequest* request =
                          probe.permissionRequests.firstObject;
                      CLAuthorizationStatus system =
                          [[CLLocationManager alloc] init].authorizationStatus;
                      if (!ok && ![probe seen:@"permission"] &&
                          system == kCLAuthorizationStatusNotDetermined) {
                        HostLog(@"SKIP geolocation: Chromium waits for the "
                                @"system Location Services answer for the host "
                                @"app before asking the page's permission");
                        next();
                        return;
                      }
                      HostExpect([probe.permissionName hasPrefix:@"http://127.0.0.1:"],
                                 @"the permission prompt names the http origin "
                                 @"with its scheme, as stock (%@)",
                                 probe.permissionName);
                      HostExpect([probe seen:@"permission"] && request.type == 9,
                                 @"geolocation asks the UI delegate with type 9 "
                                 @"(%ld)", (long)request.type);
                      HostExpect(ok && [contents.title isEqualToString:@"geo 1"],
                                 @"denied response reaches the page (%@)",
                                 contents.title);
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      [probe.actions removeAllObjects];
      [contents executeJavascript:@"location.href = 'page2.html'; 0"
                           reason:@"test"
                       completion:^(NSString* r, BOOL s){
                       }];
      HostWaitUntil(10, ^BOOL {
        return [contents.title isEqualToString:@"Page Two"] && !contents.isLoading;
      },
                    ^(BOOL ok) {
                      ArcNavigationAction* action = probe.actions.firstObject;
                      HostExpect(ok && action.navigationDisposition == 1 &&
                                     action.navigationType == 0,
                                 @"script location.href asks the policy with "
                                 @"disposition 1, type 0 (%ld, %lu)",
                                 (long)action.navigationDisposition,
                                 (unsigned long)action.navigationType);
                      HostExpect([action.referrer.absoluteString
                                     hasSuffix:@"index.html"],
                                 @"its referrer is the referring page (%@)",
                                 action.referrer);
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      __block NSInteger nativeMenus = 0;
      __block NSString* firstTitle = nil;
      __block NSString* pageItemStates = nil;
      id tracking = [NSNotificationCenter.defaultCenter
          addObserverForName:NSMenuDidBeginTrackingNotification
                      object:nil
                       queue:nil
                  usingBlock:^(NSNotification* note) {
                    NSMenu* menu = note.object;
                    if (menu.supermenu) {
                      return;
                    }
                    nativeMenus++;
                    probe.nativeMenuTracked = YES;
                    if (!firstTitle && menu.numberOfItems) {
                      firstTitle = [menu itemAtIndex:0].title;
                      NSMutableArray* states = [NSMutableArray array];
                      for (NSMenuItem* item in menu.itemArray) {
                        if ([item.title hasPrefix:@"Reload"] ||
                            [item.title hasPrefix:@"Print"]) {
                          BOOL enabled = item.enabled;
                          if (menu.autoenablesItems &&
                              [item.target respondsToSelector:@selector
                                           (validateUserInterfaceItem:)]) {
                            enabled = [(id<NSUserInterfaceValidations>)item.target
                                validateUserInterfaceItem:item];
                          }
                          [states addObject:[NSString stringWithFormat:@"%@=%d",
                                                                       item.title,
                                                                       enabled]];
                        }
                      }
                      pageItemStates = [states componentsJoinedByString:@","];
                    }
                    [menu performSelector:@selector(cancelTracking)
                               withObject:nil
                               afterDelay:0.2
                                  inModes:@[ NSRunLoopCommonModes ]];
                  }];
      probe.menuAnswer = NO;
      Click(host.window, view, NSEventTypeRightMouseDown, NSEventTypeRightMouseUp);
      HostWaitUntil(5, ^BOOL {
        return probe.menuElement != nil && nativeMenus > 0;
      },
                    ^(BOOL ok) {
                      HostExpect(probe.menuElement != nil &&
                                     probe.menuModel.items.count > 0,
                                 @"context menu reaches the UI delegate with a "
                                 @"model");
                      BOOL typesOk = YES;
                      for (ArcMenuItemModel* item in probe.menuModel.items) {
                        typesOk &= item.type == 0 || item.type == 3;
                      }
                      HostExpect(typesOk, @"menu item types are command 0 or "
                                          @"separator 3");
                      HostExpect(ok, @"NO from willShowContextMenu: shows "
                                     @"Chromium's native menu (first item %@)",
                                 firstTitle);
                      HostExpect([pageItemStates containsString:@"Reload=1"] &&
                                     [pageItemStates containsString:@"=1"] &&
                                     ![pageItemStates containsString:@"=0"],
                                 @"the page menu's Reload and Print are enabled "
                                 @"as on stock (%@)",
                                 pageItemStates);
                      NSInteger queries = probe.menuQueries;
                      HostAfter(0.8, ^{
                        Click(host.window, view, NSEventTypeRightMouseDown,
                              NSEventTypeRightMouseUp);
                        HostWaitUntil(5, ^BOOL {
                          return probe.menuQueries > queries && nativeMenus > 1;
                        },
                                      ^(BOOL again) {
                                        HostExpect(again,
                                                   @"after the native menu "
                                                   @"closes, the next right click "
                                                   @"asks again and shows it again");
                                        probe.menuAnswer = YES;
                                        NSInteger shown = nativeMenus;
                                        NSInteger asked = probe.menuQueries;
                                        HostAfter(0.8, ^{
                                          Click(host.window, view,
                                                NSEventTypeRightMouseDown,
                                                NSEventTypeRightMouseUp);
                                          HostAfter(1.5, ^{
                                            HostExpect(
                                                probe.menuQueries > asked &&
                                                    nativeMenus == shown,
                                                @"YES from willShowContextMenu: "
                                                @"shows no native menu");
                                            probe.menuAnswer = NO;
                                            [NSNotificationCenter.defaultCenter
                                                removeObserver:tracking];
                                            next();
                                          });
                                        });
                                      });
                      });
                    });
    },
    ^(dispatch_block_t next) {
      [contents executeJavascript:@"document.body.innerHTML = '<a id=\"l\" "
                                  @"href=\"/target\" style=\"display:block;"
                                  @"height:100vh\">link</a>'; 0"
                           reason:@"test"
                       completion:^(NSString* result, BOOL success){
                       }];
      __block void (^pick)(NSArray*, NSUInteger);
      void (^pickBlock)(NSArray*, NSUInteger) = ^(NSArray* items, NSUInteger i) {
        if (i >= items.count) {
          dispatch_block_t done = next;
          dispatch_async(dispatch_get_main_queue(), ^{
            pick = nil;
            done();
          });
          return;
        }
        NSString* item = items[i][0];
        NSInteger expected = [items[i][1] integerValue];
        __block NSArray<NSString*>* titles = nil;
        id tracking = [NSNotificationCenter.defaultCenter
            addObserverForName:NSMenuDidBeginTrackingNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification* note) {
                      NSMenu* menu = note.object;
                      if (menu.supermenu || titles) {
                        return;
                      }
                      NSMutableArray<NSString*>* all = [NSMutableArray array];
                      NSInteger chosen = -1;
                      for (NSInteger k = 0; k < menu.numberOfItems; ++k) {
                        NSString* title = [menu itemAtIndex:k].title;
                        [all addObject:title];
                        if (chosen < 0 && [title isEqualToString:item]) {
                          chosen = k;
                        }
                      }
                      titles = all;
                      HostAfter(0.2, ^{
                        if (chosen >= 0) {
                          [menu performActionForItemAtIndex:chosen];
                        }
                        [menu cancelTracking];
                      });
                    }];
        probe.menuAnswer = NO;
        probe.popup = nil;
        [probe.actions removeAllObjects];
        HostLog(@"link menu pick %@ on %@", item, contents.url);
        [contents executeJavascript:@"if (!document.getElementById('l')) "
                                    @"document.body.innerHTML = '<a id=\"l\" "
                                    @"href=\"/target\" style=\"display:block;"
                                    @"height:100vh\">link</a>'; 0"
                             reason:@"test"
                         completion:^(NSString* result, BOOL success){
                         }];
        HostAfter(1.0, ^{
          Click(host.window, view, NSEventTypeRightMouseDown,
                NSEventTypeRightMouseUp);
          HostWaitUntil(8, ^BOOL {
            return titles != nil && probe.popup != nil;
          },
                        ^(BOOL opened) {
                          NSArray* order = @[
                            @"Open Link in New Tab", @"Open Link in New Window",
                            @"Open Link in Split View", @"Open Link in Little Arc",
                            @"Open Link in Incognito Window"
                          ];
                          NSUInteger at = 0;
                          BOOL clean = titles.count > 0;
                          for (NSString* title in titles) {
                            if (at < order.count && [title isEqualToString:order[at]]) {
                              at++;
                            }
                            for (NSString* banned in @[ @"lens", @"qr code",
                                                        @"send to", @"reading mode" ]) {
                              clean &= [title rangeOfString:banned
                                                    options:NSCaseInsensitiveSearch]
                                           .location == NSNotFound;
                            }
                          }
                          HostExpect(clean && at == order.count,
                                     @"the native link menu has stock's opening "
                                     @"items in order and no Lens, QR, "
                                     @"send-to-devices or reading-mode item (%@)",
                                     [titles componentsJoinedByString:@" | "]);
                          HostExpect(opened && probe.popupDisposition == expected &&
                                         [probe actionsInRange],
                                     @"%@ from the native menu arrives with "
                                     @"disposition %ld, every disposition in "
                                     @"0...11 (%ld)",
                                     item, (long)expected,
                                     (long)probe.popupDisposition);
                          [NSNotificationCenter.defaultCenter removeObserver:tracking];
                          [probe.popup close];
                          probe.popup = nil;
                          pick(items, i + 1);
                        });
        });
      };
      pick = pickBlock;
      pick(@[ @[ @"Open Link in Split View", @9 ],
              @[ @"Open Link in Little Arc", @10 ] ],
           0);
    },
    ^(dispatch_block_t next) {
      // runtime-observations.md 16.2: hiding the tab closes its prompt and
      // keeps the request; the app's following 3 is not a decision, and the
      // tab asks again when shown.
      probe.holdPermission = YES;
      NSInteger asks = probe.permissionAsks;
      NSInteger closes = probe.permissionCloses;
      [contents executeJavascript:@"Notification.requestPermission().then(p => "
                                  @"{ document.title = 'notif=' + p; }); 0"
                           reason:@"test"
                       completion:^(NSString* result, BOOL success){
                       }];
      HostWaitUntil(10, ^BOOL {
        return probe.permissionAsks > asks && probe.heldCompletion != nil;
      },
                    ^(BOOL asked) {
        void (^first)(NSUInteger) = probe.heldCompletion;
        probe.heldCompletion = nil;
        NSView* superview = view.superview;
        [view removeFromSuperview];
        HostWaitUntil(10, ^BOOL {
          return probe.permissionCloses > closes;
        },
                      ^(BOOL closed) {
          HostExpect(asked && closed,
                     @"hiding the tab closes its open permission prompt "
                     @"(webContentsClosePermission:)");
          if (first) {
            first(3);
          }
          HostAfter(1.0, ^{
            HostExpect(![contents.title hasPrefix:@"notif="],
                       @"the app's 3 after that close is not a decision "
                       @"(title %@)",
                       contents.title);
            [superview addSubview:view];
            HostWaitUntil(10, ^BOOL {
              return probe.permissionAsks > asks + 1 && probe.heldCompletion;
            },
                          ^(BOOL again) {
              HostExpect(again, @"showing the tab again asks again");
              probe.holdPermission = NO;
              void (^second)(NSUInteger) = probe.heldCompletion;
              probe.heldCompletion = nil;
              if (second) {
                second(3);
              }
              HostWaitUntil(5, ^BOOL {
                return [contents.title hasPrefix:@"notif="];
              },
                            ^(BOOL resolved) {
                HostExpect([contents.title isEqualToString:@"notif=default"],
                           @"3 while the prompt is open resolves default (%@)",
                           contents.title);
                next();
              });
            });
          });
        });
      });
    },
    ^(dispatch_block_t next) {
      // runtime-observations.md 15.4: one themeColor change per change of the
      // page's theme color, never one per load.
      void (^loadPage)(NSString*, dispatch_block_t) = ^(NSString* name,
                                                        dispatch_block_t then) {
        [contents.navigationController
                       load:[NSURL URLWithString:[base stringByAppendingString:name]]
            initiatorOrigin:nil];
        HostWaitUntil(10, ^BOOL {
          return [contents.url.lastPathComponent isEqualToString:name] &&
                 !contents.isLoading;
        },
                      ^(BOOL ok) {
                        HostAfter(0.5, then);
                      });
      };
      loadPage(@"page2.html", ^{
        NSInteger before = probe.kvoCounts[@"themeColor"].integerValue;
        loadPage(@"themed.html", ^{
          NSInteger themed = probe.kvoCounts[@"themeColor"].integerValue;
          ArcColor* color = contents.themeColor;
          loadPage(@"page2.html", ^{
            NSInteger cleared = probe.kvoCounts[@"themeColor"].integerValue;
            [contents.navigationController reload];
            HostWaitUntil(10, ^BOOL {
              return !contents.isLoading;
            },
                          ^(BOOL reloaded) {
                            HostAfter(0.5, ^{
                              NSInteger after =
                                  probe.kvoCounts[@"themeColor"].integerValue;
                              HostExpect(themed == before + 1 && color != nil &&
                                             cleared == themed + 1 &&
                                             contents.themeColor == nil &&
                                             after == cleared,
                                         @"themeColor is set once per change "
                                         @"(themed +%ld, cleared +%ld, reload "
                                         @"+%ld)",
                                         (long)(themed - before),
                                         (long)(cleared - themed),
                                         (long)(after - cleared));
                              next();
                            });
                          });
          });
        });
      });
    },
    ^(dispatch_block_t next) {
      // runtime-observations.md 15.1, 15.2: the image menu has Search ... for
      // Image (new foreground tab, 2) and Capture Image... (didCaptureImage:).
      [contents.navigationController
                     load:[NSURL URLWithString:[base stringByAppendingString:@"image.html"]]
          initiatorOrigin:nil];
      HostWaitUntil(10, ^BOOL {
        return [contents.title isEqualToString:@"Image"] && !contents.isLoading;
      },
                    ^(BOOL loaded) {
        __block void (^pick)(NSArray<NSString*>*, NSUInteger);
        void (^pickBlock)(NSArray<NSString*>*, NSUInteger) =
            ^(NSArray<NSString*>* prefixes, NSUInteger i) {
          if (i >= prefixes.count) {
            dispatch_block_t done = next;
            dispatch_async(dispatch_get_main_queue(), ^{
              pick = nil;
              done();
            });
            return;
          }
          NSString* prefix = prefixes[i];
          __block NSArray<NSString*>* titles = nil;
          id tracking = [NSNotificationCenter.defaultCenter
              addObserverForName:NSMenuDidBeginTrackingNotification
                          object:nil
                           queue:nil
                      usingBlock:^(NSNotification* note) {
                        NSMenu* menu = note.object;
                        if (menu.supermenu || titles) {
                          return;
                        }
                        NSMutableArray* all = [NSMutableArray array];
                        NSInteger chosen = -1;
                        for (NSInteger k = 0; k < menu.numberOfItems; ++k) {
                          NSString* title = [menu itemAtIndex:k].title;
                          [all addObject:title];
                          if (chosen < 0 && [title hasPrefix:prefix]) {
                            chosen = k;
                          }
                        }
                        titles = all;
                        HostAfter(0.2, ^{
                          if (chosen >= 0) {
                            [menu performActionForItemAtIndex:chosen];
                          }
                          [menu cancelTracking];
                        });
                      }];
          probe.menuAnswer = NO;
          probe.popup = nil;
          probe.capturedImage = nil;
          HostAfter(1.0, ^{
            Click(host.window, view, NSEventTypeRightMouseDown,
                  NSEventTypeRightMouseUp);
            HostWaitUntil(10, ^BOOL {
              return titles != nil &&
                     (probe.capturedImage != nil || probe.popup != nil);
            },
                          ^(BOOL done) {
                            NSUInteger copyAddress = [titles indexOfObject:@"Copy Image Address"];
                            NSUInteger at = NSNotFound;
                            for (NSUInteger k = 0; k < titles.count; ++k) {
                              if ([titles[k] hasPrefix:prefix]) {
                                at = k;
                              }
                            }
                            HostExpect(at != NSNotFound && copyAddress != NSNotFound &&
                                           at > copyAddress,
                                       @"the image menu has %@ after Copy Image "
                                       @"Address (%@)",
                                       prefix, [titles componentsJoinedByString:@" | "]);
                            if ([prefix hasPrefix:@"Capture"]) {
                              HostExpect(probe.capturedImage.size.width == 800 &&
                                             probe.capturedImage.size.height == 600,
                                         @"Capture Image... delivers the full-size "
                                         @"image through didCaptureImage: (%@)",
                                         NSStringFromSize(probe.capturedImage.size));
                            } else {
                              HostExpect(probe.popup != nil &&
                                             probe.popupDisposition == 2,
                                         @"Search ... for Image opens a new "
                                         @"foreground tab, disposition 2 (%ld, %@)",
                                         (long)probe.popupDisposition,
                                         probe.popupTarget.host);
                              [probe.popup close];
                              probe.popup = nil;
                            }
                            [NSNotificationCenter.defaultCenter removeObserver:tracking];
                            pick(prefixes, i + 1);
                          });
          });
        };
        pick = pickBlock;
        pick(@[ @"Capture Image", @"Search " ], 0);
      });
    },
    ^(dispatch_block_t next) {
      [probe.events removeAllObjects];
      for (NSString* keyPath in KeyPaths()) {
        [contents removeObserver:probe forKeyPath:keyPath];
      }
      [contents close];
      NSString* order = [probe.events componentsJoinedByString:@","];
      HostExpect([order isEqualToString:
                            @"closingImminent,didClose,pipDestroyed"],
                 @"close order (%@)", order);
      HostExpect(contents.navigationController != nil &&
                     contents.thumbnailsGenerator != nil && !contents.isInitialized,
                 @"closed wrapper stays messageable");
      [contents.navigationController
          removeObserver:(id<ArcWebContentsNavigationObserver>)probe];
      [contents.thumbnailsGenerator
          removeObserver:(id<ArcWebContentsThumbnailsGeneratorObserver>)probe];
      [view removeFromSuperview];
      oldView.hidden = NO;
      next();
    },
  ];
  RunSteps(steps, 0, ^{
    [browser tryToCloseSkipBeforeUnloadHandlers:NO
                                       callback:^(NSInteger result){
                                       }];
    [server terminate];
    (void)probe;
    done();
  });
}
