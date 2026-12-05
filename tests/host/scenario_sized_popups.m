// Integration report 042: when the app answers 6 (popup) to a sized
// window.open, the engine opens a type 1 browser through didCreateNewBrowser:
// (with the page's bounds in browserCreateParams) and then hands it the
// contents with browser:didCreateNewWebContents:isActive:YES, never
// didCreateNewWebContent:...disposition:6 on the opener. Closing the popup
// ends with didCloseBrowser:...ofType:1 withRestorationSessionID:nil. An
// answer of 2 keeps the opener's tab path.

#import "host.h"

static const int kSizedPopupPort = 8812;

static NSString* const kSizedPopupOpener =
    @"<html><head><title>Opener</title></head><body style='margin:0'>"
    @"<button id=b style='display:block;width:100vw;height:100vh' "
    @"onclick=\"const n = window.next_; window.opened_ = n ? "
    @"!!window.open(n.url, n.name, n.features) : false;\">open</button>"
    @"</body></html>";

static NSString* const kSizedPopupInfo =
    @"<html><head><title>Info</title></head><body>info</body></html>";

static NSString* const kSizedPopupState =
    @"JSON.stringify({opener: window.opener !== null, name: window.name, "
    @"toolbar: window.toolbar.visible})";

typedef void (^SizedPopupStep)(dispatch_block_t next);

@interface SizedPopupProbe : NSObject
@property(nonatomic, weak) HostDelegate* host;
@property(nonatomic, strong) ArcWebContents* opener;
@property(nonatomic, strong) NSTask* server;
@property(nonatomic) NSInteger popupAnswer;
@property(nonatomic, strong) NSMutableArray<NSString*>* events;
@property(nonatomic, strong) NSMutableArray<ArcBrowser*>* browsers;
@property(nonatomic, strong) NSMutableArray<NSArray*>* closes;
@property(nonatomic, strong) ArcBrowser* popupBrowser;
@property(nonatomic, copy) NSString* popupWindowId;
@property(nonatomic, strong) NSWindow* popupWindow;
@property(nonatomic, strong) ArcWebContents* popup;
@property(nonatomic) BOOL announcedWithIdentifier;
@property(nonatomic) BOOL offMainThread;
@end

@implementation SizedPopupProbe

- (void)reset {
  [_events removeAllObjects];
  [_browsers removeAllObjects];
  [_closes removeAllObjects];
  _popupBrowser = nil;
  _popupWindowId = nil;
  _popup = nil;
  _announcedWithIdentifier = NO;
  _offMainThread = NO;
}

- (NSURL*)url:(NSString*)page {
  return [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/%@",
                                                         kSizedPopupPort, page]];
}

- (NSUInteger)indexOfPrefix:(NSString*)prefix {
  return [_events indexOfObjectPassingTest:^BOOL(NSString* event, NSUInteger i,
                                                 BOOL* stop) {
    return [event hasPrefix:prefix];
  }];
}

- (void)noteThread {
  if (!NSThread.isMainThread) {
    _offMainThread = YES;
  }
}

- (void)attachPopup:(ArcWebContents*)contents {
  _popup = contents;
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)self];
  [contents setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)self];
  if (_popupWindow) {
    NSView* view = contents.nativeView;
    view.frame = _popupWindow.contentView.bounds;
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_popupWindow.contentView addSubview:view];
  }
}

- (void)browserCreated:(ArcBrowser*)browser {
  [self noteThread];
  [_events addObject:[NSString stringWithFormat:@"newBrowser:%ld", (long)browser.type]];
  _announcedWithIdentifier = browser.windowIdentifier != nil;
  [_browsers addObject:browser];
  _popupBrowser = browser;
  _popupWindowId = NSUUID.UUID.UUIDString;
  browser.windowIdentifier = _popupWindowId;
  [browser setDelegate:(id<ArcBrowserDelegate>)self];
  NSWindow* window =
      [[NSWindow alloc] initWithContentRect:NSMakeRect(160, 160, 500, 400)
                                  styleMask:NSWindowStyleMaskTitled |
                                            NSWindowStyleMaskClosable
                                    backing:NSBackingStoreBuffered
                                      defer:NO];
  window.releasedWhenClosed = NO;
  [browser setWindow:window];
  [window orderFront:nil];
  _popupWindow = window;
}

- (void)browserClosed:(NSString*)identifier
                 type:(NSInteger)type
        restorationId:(ArcSessionID*)restorationId {
  [_closes addObject:@[ identifier ?: @"(nil)", @(type), restorationId ?: NSNull.null ]];
}

- (void)dropPopupWindow {
  [_popup.nativeView removeFromSuperview];
  [_popupWindow orderOut:nil];
  _popupWindow = nil;
}

// ArcWebContentsNavigationDelegate

- (NSInteger)webContents:(ArcWebContents*)webContents
    decidePolicyForNavigationAction:(ArcNavigationAction*)action {
  NSInteger disposition = action.navigationDisposition;
  if (webContents == _opener) {
    [_events addObject:[NSString stringWithFormat:@"policy:%ld", (long)disposition]];
    return disposition == 6 ? _popupAnswer : disposition;
  }
  [_events addObject:[NSString stringWithFormat:@"popupPolicy:%lu:%ld",
                                                (unsigned long)action.navigationType,
                                                (long)disposition]];
  return disposition;
}

// ArcWebContentsUIDelegate

- (void)webContents:(ArcWebContents*)webContents
    didCreateNewWebContent:(ArcWebContents*)createNewWebContent
                 targetURL:(NSURL*)targetURL
               disposition:(NSInteger)disposition {
  [self noteThread];
  [_events addObject:[NSString stringWithFormat:@"newWebContent:%ld", (long)disposition]];
  [self attachPopup:createNewWebContent];
}

- (void)webContents:(ArcWebContents*)webContents
    didCloseWithSessionID:(ArcSessionID*)closeWithSessionID {
  if (webContents != _popup) {
    return;
  }
  [_events addObject:@"popupClosed"];
  ArcBrowser* browser = _popupBrowser;
  if (!browser) {
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    [browser tryToCloseSkipBeforeUnloadHandlers:NO
                                       callback:^(NSInteger result){
                                       }];
  });
}

// ArcBrowserDelegate

- (void)browser:(ArcBrowser*)browser
    didCreateNewWebContents:(ArcWebContents*)createNewWebContents
                   isActive:(BOOL)active {
  [self noteThread];
  [_events addObject:[NSString stringWithFormat:@"browserContents:%d:%d", active,
                                                browser == _popupBrowser]];
  [self attachPopup:createNewWebContents];
}

- (void)open:(NSString*)features
        name:(NSString*)name
      answer:(NSInteger)answer
        done:(void (^)(BOOL opened))done {
  [self reset];
  _popupAnswer = answer;
  NSString* script = [NSString
      stringWithFormat:@"window.next_ = {url: '%@', name: '%@', features: '%@'}; 'ok'",
                       [self url:@"info.html"].absoluteString, name, features];
  HostEval(_opener, script, ^(NSString* result) {
    [self.host.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    HostClickView(self.host.window, self.opener.nativeView);
    HostWaitUntil(
        10,
        ^BOOL {
          return [self.popup.title isEqualToString:@"Info"];
        },
        ^(BOOL opened) {
          HostLog(@"sized_popups %@ (answer %ld): %@", features, (long)answer,
                  [self.events componentsJoinedByString:@" "]);
          done(opened);
        });
  });
}

- (void)checkPopupPath:(NSString*)what
                bounds:(CGRect)bounds
       originSpecified:(BOOL)originSpecified {
  ArcBrowser* browser = _browsers.firstObject;
  ArcBrowserCreateParams* params = browser.browserCreateParams;
  HostExpect(_browsers.count == 1 && browser.type == 1,
             @"%@: answer 6 announces one type 1 browser (%lu, type %ld)", what,
             (unsigned long)_browsers.count, (long)browser.type);
  HostExpect(!_announcedWithIdentifier && !_offMainThread,
             @"%@: didCreateNewBrowser: on the main thread with no window "
             @"identifier yet",
             what);
  HostExpect(CGRectEqualToRect(params.initialBounds, bounds) &&
                 params.initialOriginSpecified == originSpecified,
             @"%@: initialBounds %@ origin specified %d (expected %@, %d)", what,
             NSStringFromRect(NSRectFromCGRect(params.initialBounds)),
             params.initialOriginSpecified, NSStringFromRect(NSRectFromCGRect(bounds)),
             originSpecified);
  NSUInteger policy = [_events indexOfObject:@"policy:6"];
  NSUInteger created = [_events indexOfObject:@"newBrowser:1"];
  NSUInteger delivered = [_events indexOfObject:@"browserContents:1:1"];
  HostExpect(policy != NSNotFound && created != NSNotFound && delivered != NSNotFound &&
                 policy < created && created < delivered,
             @"%@: policy 6, then didCreateNewBrowser:, then "
             @"browser:didCreateNewWebContents:isActive:YES to the delegate set "
             @"during it",
             what);
  HostExpect([self indexOfPrefix:@"newWebContent:"] == NSNotFound,
             @"%@: no didCreateNewWebContent:targetURL:disposition: on the opener",
             what);
  NSUInteger popupPolicy = [self indexOfPrefix:@"popupPolicy:"];
  HostExpect(popupPolicy == NSNotFound || popupPolicy > delivered,
             @"%@: the popup's own policy call follows its delivery", what);
}

- (void)waitClose:(NSString*)what done:(dispatch_block_t)done {
  HostWaitUntil(
      10,
      ^BOOL {
        return self.closes.count > 0;
      },
      ^(BOOL closed) {
        NSArray* close = self.closes.firstObject;
        HostExpect(closed && self.closes.count == 1 &&
                       [close[0] isEqual:self.popupWindowId] &&
                       [close[1] integerValue] == 1 && close[2] == NSNull.null,
                   @"%@: didCloseBrowser: with the window identifier, type 1 and "
                   @"nil restoration id (%@)",
                   what, close);
        [self dropPopupWindow];
        done();
      });
}

- (NSArray<SizedPopupStep>*)steps {
  return @[
    ^(dispatch_block_t next) {
      NSString* what = @"popup=1,width=480,height=360,left=200,top=150";
      [self open:what
            name:@"p"
          answer:6
            done:^(BOOL opened) {
              HostExpect(opened, @"%@: the popup loads its page", what);
              [self checkPopupPath:what
                            bounds:CGRectMake(200, 150, 480, 360)
                   originSpecified:YES];
              if (!opened) {
                next();
                return;
              }
              HostEval(self.popup, kSizedPopupState, ^(NSString* state) {
                NSDictionary* s = [NSJSONSerialization
                    JSONObjectWithData:[state ?: @"" dataUsingEncoding:NSUTF8StringEncoding]
                               options:0
                                 error:nil];
                HostExpect([s[@"opener"] isEqual:@YES] && [s[@"name"] isEqual:@"p"] &&
                               [s[@"toolbar"] isEqual:@NO],
                           @"%@: the popup keeps window.opener and its name, "
                           @"toolbar hidden (%@)",
                           what, state);
                HostEval(self.popup, @"window.close(); 'ok'", ^(NSString* r) {
                  [self waitClose:@"window.close() in the popup" done:next];
                });
              });
            }];
    },
    ^(dispatch_block_t next) {
      NSString* what = @"width=500,height=400";
      [self open:what
            name:@"q"
          answer:6
            done:^(BOOL opened) {
              HostExpect(opened, @"%@: the popup loads its page", what);
              ArcBrowserCreateParams* params = self.browsers.firstObject.browserCreateParams;
              [self checkPopupPath:what
                            bounds:CGRectMake(params.initialBounds.origin.x,
                                              params.initialBounds.origin.y, 500, 400)
                   originSpecified:NO];
              [self.popupBrowser tryToCloseSkipBeforeUnloadHandlers:NO
                                                           callback:^(NSInteger result){
                                                           }];
              [self waitClose:@"closing the popup browser" done:next];
            }];
    },
    ^(dispatch_block_t next) {
      NSString* what = @"left=120,top=120";
      [self open:what
            name:@"r"
          answer:6
            done:^(BOOL opened) {
              HostExpect(opened, @"%@: the popup loads its page", what);
              [self checkPopupPath:what
                            bounds:CGRectMake(120, 120, 0, 0)
                   originSpecified:YES];
              [self.popupBrowser tryToCloseSkipBeforeUnloadHandlers:NO
                                                           callback:^(NSInteger result){
                                                           }];
              [self waitClose:what done:next];
            }];
    },
    ^(dispatch_block_t next) {
      NSString* what = @"width=500,height=400 answered 2";
      [self open:@"width=500,height=400"
            name:@"s"
          answer:2
            done:^(BOOL opened) {
              HostExpect(opened && self.browsers.count == 0 &&
                             [self.events containsObject:@"policy:6"] &&
                             [self.events containsObject:@"newWebContent:2"] &&
                             [self indexOfPrefix:@"browserContents:"] == NSNotFound,
                         @"%@: didCreateNewWebContent:...disposition:2 on the "
                         @"opener and no new browser",
                         what);
              [self.popup close];
              next();
            }];
    },
  ];
}

- (void)run:(NSArray<SizedPopupStep>*)steps
      index:(NSUInteger)index
       done:(dispatch_block_t)done {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    HostAfter(0.3, ^{
      [self run:steps index:index + 1 done:done];
    });
  });
}

@end

HOST_SCENARIO(sized_popups) {
  NSString* root =
      [NSTemporaryDirectory() stringByAppendingPathComponent:@"arc-alive-sized-popups"];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [kSizedPopupOpener writeToFile:[root stringByAppendingPathComponent:@"opener.html"]
                      atomically:YES
                        encoding:NSUTF8StringEncoding
                           error:nil];
  [kSizedPopupInfo writeToFile:[root stringByAppendingPathComponent:@"info.html"]
                    atomically:YES
                      encoding:NSUTF8StringEncoding
                         error:nil];
  SizedPopupProbe* probe = [[SizedPopupProbe alloc] init];
  probe.host = host;
  probe.opener = host.webContents;
  probe.events = [NSMutableArray array];
  probe.browsers = [NSMutableArray array];
  probe.closes = [NSMutableArray array];
  probe.server = [[NSTask alloc] init];
  probe.server.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  probe.server.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", kSizedPopupPort], @"--bind",
    @"127.0.0.1", @"--directory", root
  ];
  probe.server.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  probe.server.standardError = [NSFileHandle fileHandleWithNullDevice];
  [probe.server launchAndReturnError:nil];

  __weak SizedPopupProbe* weakProbe = probe;
  host.newBrowserHandler = ^(ArcBrowser* browser) {
    [weakProbe browserCreated:browser];
  };
  host.closeBrowserHandler =
      ^(NSString* identifier, NSInteger type, ArcSessionID* restorationId) {
        [weakProbe browserClosed:identifier type:type restorationId:restorationId];
      };
  [probe.opener setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [probe.opener setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)probe];

  dispatch_block_t finish = ^{
    host.newBrowserHandler = nil;
    host.closeBrowserHandler = nil;
    [probe.opener setUIDelegate:nil];
    [probe.opener setNavigationDelegate:host];
    [probe dropPopupWindow];
    [probe.server terminate];
    [probe.server waitUntilExit];
    done();
  };
  HostAfter(0.5, ^{
    [probe.opener.navigationController load:[probe url:@"opener.html"] initiatorOrigin:nil];
    HostWaitForScript(probe.opener, @"String(!!document.getElementById('b'))", @"true", 15,
                      ^(NSString* last) {
                        HostExpect([last isEqualToString:@"true"],
                                   @"sized_popups: opener page loads (%@)", last);
                        if (![last isEqualToString:@"true"]) {
                          finish();
                          return;
                        }
                        [probe run:[probe steps] index:0 done:finish];
                      });
  });
}
