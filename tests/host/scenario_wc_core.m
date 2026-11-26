// Web contents checks for runtime-observations.md section 10: the policy
// return as a disposition (10.5: 0 cancels, another disposition reopens the
// navigation there), the notifications permission type (10.6), the secure
// context state (10.7), text-field state (10.4), freezing votes (10.8), the
// native context menu (10.9), pane host views, clone and the hung renderer
// dialog. Pages come from a
// local python3 http.server; the https check only runs when the network
// reaches https://example.com.

#import "host.h"

typedef void (^CoreStep)(dispatch_block_t next);

static void CoreRunSteps(NSArray<CoreStep>* steps, NSUInteger index,
                         dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    HostAfter(0.2, ^{
      CoreRunSteps(steps, index + 1, done);
    });
  });
}

@interface WCCoreProbe : NSObject
@property(nonatomic, strong) NSMutableArray<ArcNavigationAction*>* actions;
@property(nonatomic) NSInteger policyAnswer;
@property(nonatomic, strong) NSMutableArray<ArcWebContents*>* created;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* createdDispositions;
@property(nonatomic, strong) NSArray<ArcPermissionRequest*>* permissionRequests;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* secureStates;
@property(nonatomic) BOOL menuAnswer;
@property(nonatomic) NSInteger menuQueries;
@property(nonatomic) BOOL nativeMenuTracked;
@property(nonatomic, strong) ArcHungRendererDialog* hungDialog;
@property(nonatomic) NSInteger hungShown;
@property(nonatomic) NSInteger hungHidden;
@property(nonatomic) NSInteger processGone;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* canGoBackValues;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* consumedKeys;
@end

@implementation WCCoreProbe

- (instancetype)init {
  if ((self = [super init])) {
    _actions = [NSMutableArray array];
    _created = [NSMutableArray array];
    _createdDispositions = [NSMutableArray array];
    _secureStates = [NSMutableArray array];
    _policyAnswer = -1;
    _canGoBackValues = [NSMutableArray array];
    _consumedKeys = [NSMutableArray array];
  }
  return self;
}

- (void)webContents:(ArcWebContents*)webContents
          didConsumeKey:(int)consumeKey
      withModifierFlags:(int)modifierFlags
    underlyingEventType:(NSUInteger)underlyingEventType {
  HostLog(@"<- didConsumeKey: %d flags %d type %lu", consumeKey, modifierFlags,
          (unsigned long)underlyingEventType);
  [self.consumedKeys addObject:@(consumeKey)];
}

- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  if ([keyPath isEqualToString:@"canGoBack"]) {
    [self.canGoBackValues addObject:change[NSKeyValueChangeNewKey] ?: @NO];
  }
}

// -1 answers with the action's own disposition.
- (NSInteger)webContents:(ArcWebContents*)webContents
    decidePolicyForNavigationAction:(ArcNavigationAction*)navigationAction {
  [self.actions addObject:navigationAction];
  return self.policyAnswer >= 0 ? self.policyAnswer
                                : navigationAction.navigationDisposition;
}

- (void)webContents:(ArcWebContents*)webContents
    didCreateNewWebContent:(ArcWebContents*)createNewWebContent
                 targetURL:(NSURL*)targetURL
               disposition:(NSInteger)disposition {
  [self.created addObject:createNewWebContent];
  [self.createdDispositions addObject:@(disposition)];
}

- (void)webContents:(ArcWebContents*)webContents
    didChangeVisibleSecurityState:(ArcSecureContext*)visibleSecurityState {
  [self.secureStates addObject:@(visibleSecurityState.state)];
}

- (void)webContents:(ArcWebContents*)webContents
    willAskForPermission:(ArcDisplayNameOrOrigin*)permission
            withRequests:(NSArray*)requests
       withQuietUIReason:(NSUInteger)quietUIReason
              completion:(void (^)(NSUInteger))completion {
  self.permissionRequests = requests;
  HostAfter(0.2, ^{
    completion(1);
  });
}

- (BOOL)webContents:(ArcWebContents*)webContents
    willShowContextMenu:(ArcMenuModel*)showContextMenu
            withElement:(ArcContextMenuElementInfo*)element {
  self.menuQueries++;
  return self.menuAnswer;
}

- (BOOL)webContents:(ArcWebContents*)webContents
    showHungRendererDialog:(ArcHungRendererDialog*)hungRendererDialog {
  self.hungShown++;
  self.hungDialog = hungRendererDialog;
  return YES;
}

- (void)webContentsHideHungRendererDialog:(ArcWebContents*)webContents {
  self.hungHidden++;
}

- (void)webContentsProcessGone:(ArcWebContents*)webContents {
  self.processGone++;
}

@end

static NSTask* CoreStartServer(NSString* root, int port) {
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

static void CoreWritePage(NSString* root, NSString* name, NSString* html) {
  [html writeToFile:[root stringByAppendingPathComponent:name]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

static void CoreMouse(NSWindow* window, NSView* view, NSEventType down,
                      NSEventType up) {
  [NSApp activateIgnoringOtherApps:YES];
  [window makeKeyAndOrderFront:nil];
  NSPoint point = [view convertPoint:NSMakePoint(NSMidX(view.bounds), 40)
                              toView:nil];
  NSView* hit = [window.contentView.superview hitTest:point];
  NSMutableArray<NSString*>* chain = [NSMutableArray array];
  for (NSView* v = hit; v; v = v.superview) {
    [chain addObject:NSStringFromClass([v class])];
  }
  HostLog(@"mouse at %@ (key %d, main %d, visible %d): %@",
          NSStringFromPoint(point), window.isKeyWindow, window.isMainWindow,
          window.isVisible, [chain componentsJoinedByString:@" < "]);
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

static void CoreKey(NSWindow* window, NSString* characters,
                    unsigned short keyCode) {
  NSEventType types[2] = {NSEventTypeKeyDown, NSEventTypeKeyUp};
  for (int i = 0; i < 2; ++i) {
    NSEvent* event = [NSEvent keyEventWithType:types[i]
                                      location:NSZeroPoint
                                 modifierFlags:0
                                     timestamp:NSProcessInfo.processInfo
                                                   .systemUptime
                                  windowNumber:window.windowNumber
                                       context:nil
                                    characters:characters
                   charactersIgnoringModifiers:characters
                                     isARepeat:NO
                                       keyCode:keyCode];
    [window sendEvent:event];
  }
}

// Content drops input to a hidden or occluded page, and synthetic clicks do
// nothing in a window that is not key (the host app may be refused
// activation), so input-driven checks run only in a visible key window.
static void CoreWhenVisible(NSWindow* window, ArcWebContents* contents,
                            NSString* what, dispatch_block_t next,
                            dispatch_block_t body) {
  [NSApp activateIgnoringOtherApps:YES];
  [window orderFrontRegardless];
  [window makeKeyAndOrderFront:nil];
  HostWaitUntil(5, ^BOOL {
    return contents.visibility == 2 && window.isKeyWindow;
  },
                ^(BOOL visible) {
                  if (visible) {
                    body();
                  } else {
                    HostLog(@"SKIP %@: window not visible and key (visibility "
                            @"%ld, key %d); the host app could not activate",
                            what, (long)contents.visibility, window.isKeyWindow);
                    next();
                  }
                });
}

static void CoreRun(ArcWebContents* contents, NSString* script,
                    void (^done)(NSString* result)) {
  [contents executeJavascript:script
                       reason:@"test"
                   completion:^(NSString* result, BOOL success) {
                     if (done) {
                       done(result);
                     }
                   }];
}

HOST_SCENARIO(wc_core) {
  int port = 19000 + (int)(NSProcessInfo.processInfo.processIdentifier % 1000);
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString
                                         stringWithFormat:@"arc-alive-wc-core-%d",
                                                          port]];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  CoreWritePage(root, @"fields.html",
                @"<html><head><title>Fields</title></head><body style='margin:0'>"
                @"<input id=tx style='width:100%;height:80px'>"
                @"<input id=pw type=password><input id=num type=number>"
                @"<form id=f action='done.html'><input id=fx name=q></form>"
                @"</body></html>");
  CoreWritePage(root, @"keys.html",
                @"<html><head><title>Keys</title><script>window.k = [];"
                @"function log(e) { if (e.key === 'x') { e.preventDefault(); return; }"
                @" k.push(e.type[3] + ':' + e.code + ':' + e.key + ':' + "
                @"e.keyCode); document.title = 'K ' + k.join(','); }"
                @"['keydown', 'keypress', 'keyup'].forEach(t => "
                @"document.addEventListener(t, log));</script></head><body>"
                @"<button id=b onclick=\"document.title='clicked'\">Press me</button>"
                @"</body></html>");
  CoreWritePage(root, @"done.html",
                @"<html><head><title>Done</title></head><body>done</body></html>");
  CoreWritePage(root, @"target.html",
                @"<html><head><title>Target</title></head><body>t</body></html>");
  CoreWritePage(root, @"freeze.html",
                @"<html><head><title>Freeze</title><script>"
                @"window.freezes = 0; window.resumes = 0;"
                @"document.addEventListener('freeze', () => window.freezes++);"
                @"document.addEventListener('resume', () => window.resumes++);"
                @"</script></head><body>f</body></html>");
  CoreWritePage(root, @"hist_a.html",
                @"<html><head><title>Hist A</title></head><body>a</body></html>");
  CoreWritePage(root, @"hist_b.html",
                @"<html><head><title>Hist B</title></head><body>"
                @"<a id=l href='hist_c.html'>c</a></body></html>");
  CoreWritePage(root, @"hist_c.html",
                @"<html><head><title>Hist C</title></head><body>c</body></html>");
  NSTask* server = CoreStartServer(root, port);
  NSString* base = [NSString stringWithFormat:@"http://127.0.0.1:%d/", port];
  NSURL* (^page)(NSString*) = ^NSURL*(NSString* name) {
    return [NSURL URLWithString:[base stringByAppendingString:name]];
  };

  WCCoreProbe* probe = [[WCCoreProbe alloc] init];
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  [browser setWindow:host.window];
  ArcWebContents* contents =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [contents setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)probe];
  NSView* view = contents.nativeView;
  NSView* oldView = host.webContents.nativeView;
  view.frame = host.window.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  oldView.hidden = YES;
  [host.window.contentView addSubview:view];

  ArcWebContentsConfiguration* hiddenConfig =
      [[ArcWebContentsConfiguration alloc] init];
  hiddenConfig.initiallyHidden = YES;
  ArcWebContents* hidden = [browser createWebContents:hiddenConfig];

  BOOL (^loaded)(ArcWebContents*, NSString*) =
      ^BOOL(ArcWebContents* wc, NSString* title) {
        return [wc.title isEqualToString:title] && !wc.isLoading;
      };
  __block ArcFreezingVoteToken* freezeVote = nil;
  __block id menuObserver = nil;

  NSArray<CoreStep>* steps = @[
    ^(dispatch_block_t next) {
      NSError* error = nil;
      BOOL first = [contents claimForBrowserUse:&error];
      HostExpect(first && error == nil,
                 @"claimForBrowserUse: first claim succeeds (%@)", error);
      error = nil;
      HostExpect(![contents claimForBrowserUse:&error] &&
                     [error.localizedDescription
                         isEqualToString:@"already claimed for browser use"],
                 @"claimForBrowserUse: second claim fails (%@)",
                 error.localizedDescription);
      error = nil;
      HostExpect([contents releaseFromBrowserUse:&error] && error == nil,
                 @"releaseFromBrowserUse: release succeeds (%@)", error);
      error = nil;
      HostExpect(![contents releaseFromBrowserUse:&error] &&
                     [error.localizedDescription
                         isEqualToString:@"not claimed for browser use"],
                 @"releaseFromBrowserUse: double release fails (%@)",
                 error.localizedDescription);
      error = nil;
      HostExpect([contents claimForBrowserUse:&error],
                 @"claimForBrowserUse: claim after release succeeds");
      HostExpect([contents releaseFromBrowserUse:nil],
                 @"releaseFromBrowserUse: a nil error out-parameter is fine");
      next();
    },
    ^(dispatch_block_t next) {
      HostWaitUntil(10, ^BOOL {
        return [NSData dataWithContentsOfURL:page(@"done.html")] != nil;
      },
                    ^(BOOL up) {
                      HostExpect(up, @"local test server answers");
                      [contents.navigationController load:page(@"fields.html")
                                          initiatorOrigin:nil];
                      HostWaitUntil(10, ^BOOL {
                        return loaded(contents, @"Fields");
                      },
                                    ^(BOOL ok) {
                                      HostExpect(ok, @"fields.html loads");
                                      next();
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      HostWaitUntil(5, ^BOOL {
        return probe.secureStates.count > 0;
      },
                    ^(BOOL ok) {
                      HostExpect(ok && probe.secureStates.lastObject.integerValue == 0,
                                 @"secure state 0 for http (%@)",
                                 probe.secureStates.lastObject);
                      BOOL inRange = YES;
                      for (NSNumber* state in probe.secureStates) {
                        inRange &= state.integerValue <= 2;
                      }
                      HostExpect(inRange, @"secure states stay in 0-2");
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      probe.policyAnswer = 0;
      [probe.actions removeAllObjects];
      CoreRun(contents, @"location.href = 'done.html'; 0", nil);
      HostAfter(2, ^{
        HostExpect(probe.actions.count == 1 &&
                       probe.actions.firstObject.navigationDisposition == 1 &&
                       probe.actions.firstObject.navigationType == 0,
                   @"script navigation asks the policy (1, 0)");
        HostExpect([contents.title isEqualToString:@"Fields"] &&
                       probe.created.count == 0,
                   @"policy 0 cancels the navigation (%@)", contents.title);
        next();
      });
    },
    ^(dispatch_block_t next) {
      probe.policyAnswer = 3;
      [probe.actions removeAllObjects];
      CoreRun(contents, @"location.href = 'target.html'; 0", nil);
      HostWaitUntil(10, ^BOOL {
        return probe.created.count == 1 &&
               loaded(probe.created.firstObject, @"Target");
      },
                    ^(BOOL ok) {
                      probe.policyAnswer = -1;
                      HostExpect(ok && probe.createdDispositions.firstObject
                                               .integerValue == 3,
                                 @"returned disposition 3 opens the navigation in "
                                 @"new contents announced with 3 (%@)",
                                 probe.createdDispositions.firstObject);
                      HostExpect([contents.title isEqualToString:@"Fields"],
                                 @"the original tab stays on its page");
                      [probe.created.firstObject close];
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      // The app's call pattern (integration report 002, finding 4): a load
      // with transition 0, then a typed one, then a link in the page.
      WCCoreProbe* hist = [[WCCoreProbe alloc] init];
      ArcWebContents* tab =
          [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
      [tab setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)hist];
      [tab addObserver:hist
            forKeyPath:@"canGoBack"
               options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial
               context:nil];
      void (^finish)(void) = ^{
        [tab removeObserver:hist forKeyPath:@"canGoBack"];
        [tab close];
        next();
      };
      ArcNavigation* first = [tab.navigationController load:page(@"hist_a.html")
                                             initiatorOrigin:nil
                                                  transition:0
                                              fromAddressBar:NO
                                         typedWithHttpScheme:NO];
      HostExpect([first isKindOfClass:[ArcNavigation class]], @"load: (0, NO) returns "
                                                              @"an ArcNavigation");
      HostWaitUntil(10, ^BOOL {
        return loaded(tab, @"Hist A");
      },
                    ^(BOOL a) {
                      HostExpect(a && !tab.canGoBack, @"first page: canGoBack NO");
                      [tab.navigationController load:page(@"hist_b.html")
                                     initiatorOrigin:nil
                                          transition:1
                                      fromAddressBar:YES
                                 typedWithHttpScheme:NO];
                      HostWaitUntil(10, ^BOOL {
                        return loaded(tab, @"Hist B");
                      },
                                    ^(BOOL b) {
                                      ArcBackForwardList* list = tab.backForwardList;
                                      HostExpect(b && tab.canGoBack &&
                                                     [hist.canGoBackValues
                                                         containsObject:@YES],
                                                 @"second load: canGoBack YES through "
                                                 @"KVO (%@)",
                                                 hist.canGoBackValues);
                                      HostExpect(list.backList.count == 1 &&
                                                     [list.backItem.url.absoluteString
                                                         hasSuffix:@"hist_a.html"] &&
                                                     list.forwardItem == nil,
                                                 @"backItem is the first page, "
                                                 @"backList 1, no forwardItem");
                                      HostExpect(hist.actions.count == 0,
                                                 @"no policy callback for load: "
                                                 @"(%lu)",
                                                 (unsigned long)hist.actions.count);
                                      CoreRun(tab, @"document.getElementById('l')"
                                                   @".click(); 0",
                                              nil);
                                      HostWaitUntil(10, ^BOOL {
                                        return loaded(tab, @"Hist C");
                                      },
                                                    ^(BOOL c) {
                                                      ArcNavigationAction* link =
                                                          hist.actions.firstObject;
                                                      HostExpect(
                                                          c && hist.actions.count == 1 &&
                                                              link.navigationType == 0 &&
                                                              link.navigationDisposition ==
                                                                  1 &&
                                                              [link.referrer.absoluteString
                                                                  hasSuffix:@"hist_b.html"],
                                                          @"link: policy 1/0 with the "
                                                          @"referring page (%@)",
                                                          link.referrer);
                                                      HostExpect(
                                                          tab.backForwardList.backList
                                                                  .count >= 1 &&
                                                              tab.canGoBack,
                                                          @"after the link: canGoBack, "
                                                          @"backList %lu",
                                                          (unsigned long)tab.backForwardList
                                                              .backList.count);
                                                      [hist.actions removeAllObjects];
                                                      ArcNavigation* back =
                                                          [tab.navigationController goBack];
                                                      HostWaitUntil(10, ^BOOL {
                                                        return tab.canGoForward &&
                                                               !tab.isLoading;
                                                      },
                                                                    ^(BOOL wentBack) {
                                                                      ArcNavigation* fwd =
                                                                          [tab.navigationController
                                                                                  goForward];
                                                                      HostWaitUntil(
                                                                          10,
                                                                          ^BOOL {
                                                                            return loaded(
                                                                                tab,
                                                                                @"Hist C");
                                                                          },
                                                                          ^(BOOL wentFwd) {
                                                                            ArcNavigation* rl =
                                                                                [tab.navigationController
                                                                                        reload];
                                                                            HostAfter(1.5, ^{
                                                                              HostExpect(
                                                                                  [back isKindOfClass:[ArcNavigation class]] &&
                                                                                      [fwd isKindOfClass:[ArcNavigation class]] &&
                                                                                      [rl isKindOfClass:[ArcNavigation class]] &&
                                                                                      wentBack && wentFwd,
                                                                                  @"goBack, goForward and reload return "
                                                                                  @"ArcNavigation and navigate");
                                                                              HostExpect(
                                                                                  hist.actions.count == 0,
                                                                                  @"no policy callback for goBack, "
                                                                                  @"goForward or reload (%lu)",
                                                                                  (unsigned long)hist.actions.count);
                                                                              finish();
                                                                            });
                                                                          });
                                                                    });
                                                    });
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      probe.permissionRequests = nil;
      CoreRun(contents, @"Notification.requestPermission(); 0", nil);
      HostWaitUntil(10, ^BOOL {
        return probe.permissionRequests != nil;
      },
                    ^(BOOL ok) {
                      ArcPermissionRequest* request =
                          probe.permissionRequests.firstObject;
                      HostExpect(ok && request.type == 16,
                                 @"notifications request has type 16 (%ld)",
                                 (long)request.type);
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      CoreRun(contents, @"document.getElementById('pw').focus(); 0", nil);
      HostWaitUntil(5, ^BOOL {
        return contents.passwordTextFieldActive;
      },
                    ^(BOOL ok) {
                      HostExpect(ok && contents.freeformTextFieldActive &&
                                     contents.undoableFieldActive,
                                 @"password field: password, freeform and "
                                 @"undoable YES");
                      CoreRun(contents, @"document.getElementById('num').focus(); 0",
                              nil);
                      HostWaitUntil(5, ^BOOL {
                        return !contents.passwordTextFieldActive &&
                               !contents.freeformTextFieldActive;
                      },
                                    ^(BOOL num) {
                                      HostExpect(num && contents.undoableFieldActive,
                                                 @"number field: undoable only");
                                      CoreRun(contents,
                                              @"document.activeElement.blur(); 0",
                                              nil);
                                      HostWaitUntil(5, ^BOOL {
                                        return !contents.undoableFieldActive;
                                      },
                                                    ^(BOOL blurred) {
                                                      HostExpect(blurred,
                                                                 @"no focused field: "
                                                                 @"all NO");
                                                      next();
                                                    });
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      CoreWhenVisible(host.window, contents, @"typed text-field checks", next, ^{
      CoreMouse(host.window, view, NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp);
      HostWaitUntil(5, ^BOOL {
        return contents.freeformTextFieldActive;
      },
                    ^(BOOL focused) {
                      HostExpect(focused, @"click focuses the text field");
                      CoreKey(host.window, @"a", 0);
                      HostWaitUntil(5, ^BOOL {
                        return contents.hasDirtyTextField;
                      },
                                    ^(BOOL dirty) {
                                      HostExpect(dirty && contents.hadFormOrUserEdits,
                                                 @"typing makes hasDirtyTextField "
                                                 @"and hadFormOrUserEdits YES");
                                      CoreKey(host.window, @"\x7f", 51);
                                      HostWaitUntil(5, ^BOOL {
                                        return !contents.hasDirtyTextField;
                                      },
                                                    ^(BOOL clean) {
                                                      HostExpect(
                                                          clean &&
                                                              contents.hadFormOrUserEdits,
                                                          @"emptying the field: "
                                                          @"hasDirtyTextField NO, "
                                                          @"hadFormOrUserEdits "
                                                          @"stays YES");
                                                      next();
                                                    });
                                    });
                    });
      });
    },
    ^(dispatch_block_t next) {
      CoreWhenVisible(host.window, contents, @"form submission checks", next, ^{
      CoreRun(contents,
              @"document.getElementById('fx').focus();"
              @"document.getElementById('fx').value = 'x'; 0",
              ^(NSString* r) {
                CoreKey(host.window, @"b", 11);
                HostWaitUntil(5, ^BOOL {
                  return contents.hasDirtyTextField;
                },
                              ^(BOOL dirty) {
                                HostExpect(dirty, @"form field dirty before submit");
                                CoreRun(contents,
                                        @"document.getElementById('f').submit(); 0",
                                        nil);
                                HostWaitUntil(10, ^BOOL {
                                  return loaded(contents, @"Done");
                                },
                                              ^(BOOL submitted) {
                                                HostExpect(
                                                    submitted &&
                                                        !contents.hasDirtyTextField &&
                                                        !contents.hadFormOrUserEdits,
                                                    @"form submission clears the "
                                                    @"text-field state");
                                                next();
                                              });
                              });
              });
      });
    },
    ^(dispatch_block_t next) {
      CoreWhenVisible(host.window, contents, @"native context menu check", next, ^{
      probe.menuAnswer = NO;
      menuObserver = [NSNotificationCenter.defaultCenter
          addObserverForName:NSMenuDidBeginTrackingNotification
                      object:nil
                       queue:nil
                  usingBlock:^(NSNotification* note) {
                    probe.nativeMenuTracked = YES;
                    [note.object performSelector:@selector(cancelTracking)
                                      withObject:nil
                                      afterDelay:0.2
                                         inModes:@[ NSRunLoopCommonModes ]];
                  }];
      CoreMouse(host.window, view, NSEventTypeRightMouseDown,
                NSEventTypeRightMouseUp);
      HostWaitUntil(5, ^BOOL {
        return probe.nativeMenuTracked;
      },
                    ^(BOOL shown) {
                      HostExpect(probe.menuQueries > 0 && shown,
                                 @"NO from willShowContextMenu: shows a native "
                                 @"menu");
                      [NSNotificationCenter.defaultCenter removeObserver:menuObserver];
                      probe.nativeMenuTracked = NO;
                      next();
                    });
      });
    },
    ^(dispatch_block_t next) {
      NSView* pane = [contents createPaneHostView];
      pane.frame = view.frame;
      [host.window.contentView addSubview:pane];
      [contents attachToPaneHostView:pane];
      HostExpect(pane.subviews.count == 1 && view.subviews.count == 0,
                 @"attachToPaneHostView: moves the page view into the pane");
      [contents detachFromPaneHostView:pane];
      HostExpect(pane.subviews.count == 0 && view.subviews.count == 1,
                 @"detachFromPaneHostView: returns it to nativeView");
      [pane removeFromSuperview];
      ArcWebContents* copy = [contents clone];
      HostWaitUntil(10, ^BOOL {
        return loaded(copy, contents.title) &&
               copy.canGoBack == contents.canGoBack &&
               copy.backForwardList.backList.count ==
                   contents.backForwardList.backList.count;
      },
                    ^(BOOL ok) {
                      HostExpect(ok && copy != contents,
                                 @"clone loads the same page with its history "
                                 @"(%@)",
                                 copy.title);
                      [copy close];
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      [hidden.navigationController load:page(@"freeze.html") initiatorOrigin:nil];
      HostWaitUntil(10, ^BOOL {
        return loaded(hidden, @"Freeze");
      },
                    ^(BOOL ok) {
                      HostExpect(ok && hidden.visibility == 0,
                                 @"hidden contents loads (visibility %ld)",
                                 (long)hidden.visibility);
                      freezeVote = [hidden emitFreezingVote:0];
                      HostAfter(1.0, ^{
                        ArcFreezingVoteToken* keep = [hidden emitFreezingVote:1];
                        CoreRun(hidden, @"window.freezes + ',' + window.resumes",
                                ^(NSString* counts) {
                                  [keep clearVote];
                                  HostExpect([counts isEqualToString:@"\"1,1\""],
                                             @"vote 0 froze the hidden page and "
                                             @"vote 1 resumed it for the script "
                                             @"(%@)",
                                             counts);
                                  next();
                                });
                      });
                    });
    },
    ^(dispatch_block_t next) {
      HostAfter(1.0, ^{
        [freezeVote clearVote];
        ArcFreezingVoteToken* keep = [hidden emitFreezingVote:1];
        CoreRun(hidden, @"window.freezes + ',' + window.resumes",
                ^(NSString* counts) {
                  [keep clearVote];
                  HostExpect([counts isEqualToString:@"\"2,2\""],
                             @"clearing vote 1 refroze the page while vote 0 "
                             @"stood (%@)",
                             counts);
                  HostAfter(0.5, ^{
                    CoreRun(hidden, @"window.freezes + ',' + window.resumes",
                            ^(NSString* after) {
                              HostExpect([after isEqualToString:@"\"2,2\""],
                                         @"without votes the page runs (%@)",
                                         after);
                              [hidden close];
                              next();
                            });
                  });
                });
      });
    },
    ^(dispatch_block_t next) {
      CoreWhenVisible(host.window, contents, @"hung renderer checks", next, ^{
      // Chromium reports hangs only for visible contents; an occluded window
      // (no display or a covered session) turns the page occluded mid-step.
      if (!(host.window.occlusionState & NSWindowOcclusionStateVisible)) {
        HostLog(@"SKIP hung renderer checks: the host window is occluded");
        next();
        return;
      }
      // The hang monitor fires 15 s after input the renderer does not answer.
      CoreRun(contents,
              @"setTimeout(() => { const end = Date.now() + 24000;"
              @"while (Date.now() < end) {} }, 200); 0",
              nil);
      [host.window makeFirstResponder:contents.nativeView];
      HostAfter(0.6, ^{
        CoreMouse(host.window, view, NSEventTypeLeftMouseDown,
                  NSEventTypeLeftMouseUp);
        CoreKey(host.window, @"c", 8);
        HostWaitUntil(22, ^BOOL {
          return probe.hungShown > 0;
        },
                      ^(BOOL shown) {
                        HostExpect(shown && [probe.hungDialog
                                               isKindOfClass:[ArcHungRendererDialog
                                                                  class]],
                                   @"webContents:showHungRendererDialog: for a busy "
                                   @"renderer");
                        HostWaitUntil(20, ^BOOL {
                          return probe.hungHidden > 0;
                        },
                                      ^(BOOL hidden) {
                                        HostExpect(hidden,
                                                   @"webContentsHideHungRenderer"
                                                   @"Dialog: once it answers again");
                                        next();
                                      });
                      });
      });
      });
    },
    ^(dispatch_block_t next) {
      if (!probe.hungShown) {
        next();
        return;
      }
      NSInteger shownBefore = probe.hungShown;
      CoreRun(contents, @"setTimeout(() => { while (true) {} }, 200); 0", nil);
      HostAfter(0.6, ^{
        CoreMouse(host.window, view, NSEventTypeLeftMouseDown,
                  NSEventTypeLeftMouseUp);
        HostWaitUntil(22, ^BOOL {
          return probe.hungShown > shownBefore;
        },
                      ^(BOOL shown) {
                        HostExpect(shown, @"second hang reaches the delegate");
                        [probe.hungDialog crashProcess];
                        HostWaitUntil(10, ^BOOL {
                          return probe.processGone > 0;
                        },
                                      ^(BOOL gone) {
                                        HostExpect(gone && contents.errorStatus != nil,
                                                   @"crashProcess ends the renderer: "
                                                   @"webContentsProcessGone:");
                                        next();
                                      });
                      });
      });
    },
    ^(dispatch_block_t next) {
      [contents.navigationController load:page(@"keys.html") initiatorOrigin:nil];
      HostWaitUntil(10, ^BOOL {
        return loaded(contents, @"Keys") && contents.rootFrameAccessibilityTreeId.length;
      },
                    ^(BOOL ok) {
                      NSString* tree = contents.rootFrameAccessibilityTreeId;
                      HostExpect(ok, @"keys.html loads with a root frame "
                                     @"accessibility tree id (%@)", tree);
                      ArcKeyEventData* (^key)(NSUInteger, NSString*, NSString*, int) =
                          ^ArcKeyEventData*(NSUInteger type, NSString* code, NSString* k,
                                            int vk) {
                            return [[ArcKeyEventData alloc] initWithEventType:type
                                                                      domCode:code
                                                                          key:k
                                                        windowsVirtualKeyCode:vk];
                          };
                      BOOL sent = [contents sendKeyEvent:key(0, @"KeyA", @"a", 0x41)
                                                  treeId:tree];
                      sent &= [contents sendKeyEvent:key(3, @"KeyA", @"a", 0x41)
                                              treeId:tree];
                      sent &= [contents sendKeyEvent:key(2, @"KeyA", @"a", 0x41)
                                              treeId:tree];
                      sent &= [contents sendKeyEvent:key(0, @"Enter", @"Enter", 0x0D)
                                              treeId:nil];
                      HostExpect(sent, @"sendKeyEvent:treeId: dispatches to the "
                                       @"root frame and to a nil tree id");
                      HostExpect(![contents sendKeyEvent:key(0, @"KeyA", @"a", 0x41)
                                                  treeId:@"not-a-tree"],
                                 @"an unknown tree id is refused");
                      HostWaitUntil(10, ^BOOL {
                        return [contents.title hasSuffix:@"d:Enter:Enter:13"];
                      },
                                    ^(BOOL typed) {
                                      NSString* t = contents.title;
                                      HostExpect(typed &&
                                                     [t hasPrefix:@"K d:KeyA:a:65,p:KeyA:a:"] &&
                                                     [t containsString:@",u:KeyA:a:65,"],
                                                 @"page sees keydown, keypress and keyup "
                                                 @"with DOM code, key and key code (%@)",
                                                 t);
                                      next();
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      NSView* native = contents.nativeView;
      NSResponder* responder = host.window.firstResponder;
      BOOL inPage = [responder isKindOfClass:[NSView class]] &&
                    responder != native && [(NSView*)responder isDescendantOf:native];
      HostExpect(inPage, @"a page loaded with load: takes the window's first "
                         @"responder after commit (%@)", responder.className);
      if (host.window.isKeyWindow) {
        HostExpect(contents.hasFocus, @"hasFocus is YES after the load");
      } else {
        HostLog(@"SKIP hasFocus after load: host window is not key");
      }
      [host.window makeFirstResponder:nil];
      BOOL accepted = [host.window makeFirstResponder:native];
      HostAfter(0.5, ^{
        NSResponder* again = host.window.firstResponder;
        HostExpect(accepted && again != native && [again isKindOfClass:[NSView class]] &&
                       [(NSView*)again isDescendantOf:native],
                   @"making nativeView first responder hands it to the page (%@)",
                   again.className);
        next();
      });
    },
    ^(dispatch_block_t next) {
      [probe.consumedKeys removeAllObjects];
      NSString* before = contents.inputEvent;
      [contents sendKeyEvent:[[ArcKeyEventData alloc] initWithEventType:0
                                                                domCode:@"KeyX"
                                                                    key:@"x"
                                                  windowsVirtualKeyCode:0x58]
                      treeId:nil];
      HostWaitUntil(5, ^BOOL {
        return probe.consumedKeys.count > 0 &&
               ![contents.inputEvent isEqualToString:before ?: @""];
      },
                    ^(BOOL ok) {
                      NSData* data = [contents.inputEvent dataUsingEncoding:NSUTF8StringEncoding];
                      NSDictionary* json =
                          data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
                               : nil;
                      NSDictionary* input = [json isKindOfClass:[NSDictionary class]]
                                                ? json[@"input"]
                                                : nil;
                      HostExpect([input[@"value"] isEqual:@"x"] &&
                                     [input[@"id"] isKindOfClass:[NSNumber class]],
                                 @"inputEvent reports the key press as "
                                 @"{\"input\":{\"id\":n,\"value\":\"x\"}} (%@)",
                                 contents.inputEvent);
                      HostExpect(ok && probe.consumedKeys.firstObject.intValue == 7,
                                 @"a key the page consumed reaches didConsumeKey: with "
                                 @"its key code (%@)", probe.consumedKeys.firstObject);
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      NSString* tree = contents.rootFrameAccessibilityTreeId;
      __block ArcAccessibilityTreeNode* root = nil;
      HostWaitUntil(10, ^BOOL {
        root = [contents accessibilityTreeForTreeId:tree].firstObject;
        return root.children.count > 0;
      },
                    ^(BOOL ok) {
                      NSMutableArray<ArcAccessibilityTreeNode*>* queue =
                          root ? [NSMutableArray arrayWithObject:root] : [NSMutableArray array];
                      ArcAccessibilityTreeNode* button = nil;
                      while (queue.count && !button) {
                        ArcAccessibilityTreeNode* node = queue.firstObject;
                        [queue removeObjectAtIndex:0];
                        if ([node.name isEqualToString:@"Press me"] &&
                            [node.role isEqualToString:@"button"]) {
                          button = node;
                        }
                        [queue addObjectsFromArray:node.children];
                      }
                      HostExpect(ok && button != nil,
                                 @"accessibilityTreeForTreeId: returns the page tree "
                                 @"with its button (root %@)", root.role);
                      BOOL done = button &&
                                  [contents performAccessibilityAction:@7
                                                                treeId:tree
                                                                nodeId:button.nodeId];
                      HostWaitUntil(10, ^BOOL {
                        return [contents.title isEqualToString:@"clicked"];
                      },
                                    ^(BOOL clicked) {
                                      HostExpect(done && clicked,
                                                 @"performAccessibilityAction: do "
                                                 @"default clicks the button");
                                      next();
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      [probe.secureStates removeAllObjects];
      NSURL* plain = [NSURL
          URLWithString:[NSString stringWithFormat:@"http://arcalive.test:%d/done.html",
                                                   port]];
      [contents.navigationController load:plain initiatorOrigin:nil];
      HostWaitUntil(15, ^BOOL {
        return loaded(contents, @"Done") && probe.secureStates.count > 0 &&
               probe.secureStates.lastObject.integerValue == 2;
      },
                    ^(BOOL ok) {
                      HostExpect(ok, @"secure state 2 for http on a host that is not "
                                     @"potentially trustworthy (%@)",
                                 probe.secureStates.lastObject);
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      NSURL* https = [NSURL URLWithString:@"https://example.com/"];
      if (![NSData dataWithContentsOfURL:https]) {
        HostLog(@"https://example.com unreachable, secure state 1 not checked");
        next();
        return;
      }
      [probe.secureStates removeAllObjects];
      [contents.navigationController load:https initiatorOrigin:nil];
      HostWaitUntil(15, ^BOOL {
        return !contents.isLoading && probe.secureStates.count > 0 &&
               probe.secureStates.lastObject.integerValue == 1;
      },
                    ^(BOOL ok) {
                      HostExpect(ok, @"secure state 1 for https (%@)",
                                 probe.secureStates.lastObject);
                      next();
                    });
    },
  ];
  CoreRunSteps(steps, 0, ^{
    [contents close];
    [view removeFromSuperview];
    oldView.hidden = NO;
    [browser tryToCloseSkipBeforeUnloadHandlers:NO
                                       callback:^(NSInteger result){
                                       }];
    [server terminate];
    (void)probe;
    done();
  });
}
