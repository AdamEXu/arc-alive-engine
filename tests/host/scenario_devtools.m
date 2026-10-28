// DevTools for a tab: front end, display style, close, and the in-process
// DevTools protocol client.

#import "host.h"

@interface DevToolsScenarioDelegate : NSObject <ArcWebContentsDevToolsDelegate>
@property(nonatomic) NSInteger displayStyle;
@property(nonatomic) BOOL closed;
@end

@implementation DevToolsScenarioDelegate

- (instancetype)init {
  if ((self = [super init])) {
    _displayStyle = -1;
  }
  return self;
}

- (void)webContentsDevTools:(ArcWebContentsDevTools*)devTools
                  displayAs:(NSUInteger)as {
  HostLog(@"<- webContentsDevTools:displayAs: %lu", (unsigned long)as);
  _displayStyle = (NSInteger)as;
}

- (void)webContentsDevToolsDidClose:(ArcWebContentsDevTools*)devTools {
  HostLog(@"<- webContentsDevToolsDidClose:");
  _closed = YES;
}

- (void)webContentsDevToolsNeedsFocus:(ArcWebContentsDevTools*)devTools {
}

- (void)webContentsDevTools:(ArcWebContentsDevTools*)devTools
          needsConfirmation:(NSString*)needsConfirmation
                 completion:(void (^)(BOOL))completion {
  completion(YES);
}

- (void)webContentsDevTools:(ArcWebContentsDevTools*)devTools
       inspectModeDidChange:(NSUInteger)inspectModeDidChange {
}

@end

@interface DevToolsScenarioCommand : NSObject <ArcDevToolsProtocolCommand>
@property(nonatomic, strong) NSString* domain;
@property(nonatomic, strong) NSString* name;
@property(nonatomic, strong) NSString* params;
@end

@implementation DevToolsScenarioCommand
@end

@interface DevToolsScenarioEvent : NSObject <ArcDevToolsProtocolEvent>
@property(nonatomic, strong) NSString* domain;
@property(nonatomic, strong) NSString* name;
@end

@implementation DevToolsScenarioEvent
@end

static DevToolsScenarioDelegate* g_devToolsDelegate;

// runtime-observations.md 10.10: currentPanel:error: delivers the panel id
// (`console`, `network`) through its completion, asynchronously.
static void CheckCurrentPanel(HostDelegate* host, dispatch_block_t next) {
  ArcWebContentsDevTools* devTools = host.webContents.devTools;
  [devTools openConsoleView];
  HostAfter(1.5, ^{
    __block NSString* panel = nil;
    __block BOOL called = NO;
    __block BOOL returned = NO;
    __block BOOL ranBeforeReturn = NO;
    NSError* error = nil;
    BOOL accepted = [devTools
        currentPanel:^(NSString* name, NSError* failure) {
          called = YES;
          ranBeforeReturn = !returned;
          panel = name ?: failure.localizedDescription;
        }
               error:&error];
    returned = YES;
    HostExpect(accepted && !error, @"currentPanel:error: accepted (%@)", error);
    HostWaitUntil(
        10,
        ^BOOL {
          return called;
        },
        ^(BOOL satisfied) {
          HostExpect(satisfied && !ranBeforeReturn,
                     @"currentPanel completion runs asynchronously");
          HostExpect([panel isEqualToString:@"console"],
                     @"currentPanel after openConsoleView is console (%@)",
                     panel);
          [devTools openNetworkView];
          HostAfter(1.5, ^{
            __block NSString* second = nil;
            [devTools currentPanel:^(NSString* name, NSError* failure) {
              second = name ?: failure.localizedDescription;
            }
                             error:nil];
            HostWaitUntil(
                10,
                ^BOOL {
                  return second != nil;
                },
                ^(BOOL ok) {
                  HostExpect([second isEqualToString:@"network"],
                             @"currentPanel after openNetworkView is network "
                             @"(%@)",
                             second);
                  next();
                });
          });
        });
  });
}

static NSDictionary* ParseLayout(NSString* result) {
  NSData* outer = [result dataUsingEncoding:NSUTF8StringEncoding];
  id inner = outer ? [NSJSONSerialization
                         JSONObjectWithData:outer
                                    options:NSJSONReadingFragmentsAllowed
                                      error:nil]
                   : nil;
  if (![inner isKindOfClass:[NSString class]]) {
    return nil;
  }
  id layout = [NSJSONSerialization
      JSONObjectWithData:[inner dataUsingEncoding:NSUTF8StringEncoding]
                 options:0
                   error:nil];
  return [layout isKindOfClass:[NSDictionary class]] ? layout : nil;
}

// The DOM tree is filled asynchronously once the Elements panel is shown.
static void PollLayout(ArcWebContentsDevTools* devTools, NSUInteger attemptsLeft,
                       void (^done)(NSDictionary*)) {
  NSString* script =
      @"(() => { const p = self.UI && self.UI.panels && "
      @"self.UI.panels.elements; if (!p) return 'none';"
      @" const text = []; const walk = (n) => { if (n.shadowRoot) "
      @"walk(n.shadowRoot); for (const c of n.childNodes) { if (c.nodeType === 3) "
      @"text.push(c.textContent); else walk(c); } }; walk(p.element);"
      @" const all = text.join(' ');"
      @" const nodes = (all.match(/\\b(html|head|body)\\b/g) || []).length;"
      @" return JSON.stringify({panel: p.element.offsetWidth, window: "
      @"innerWidth, nodes, visibility: document.visibilityState}); })()";
  [devTools.webContents
      executeJavascript:script
                 reason:@"test"
             completion:^(NSString* result, BOOL success) {
               NSDictionary* layout = ParseLayout(result);
               if ([layout[@"nodes"] integerValue] <= 0 && attemptsLeft > 1 &&
                   [layout[@"visibility"] isEqualToString:@"visible"]) {
                 HostAfter(0.5, ^{
                   PollLayout(devTools, attemptsLeft - 1, done);
                 });
                 return;
               }
               HostLog(@"front end layout: %@", result);
               done(layout);
             }];
}

// Integration report 002, finding 6: the Elements panel fills the front end
// (no placeholder for the inspected page) and its DOM tree has content.
static void CheckLayout(HostDelegate* host, dispatch_block_t next) {
  ArcWebContentsDevTools* devTools = host.webContents.devTools;
  [devTools openInspectView];
  HostAfter(1.0, ^{
    PollLayout(devTools, 20, ^(NSDictionary* layout) {
      double panel = [layout[@"panel"] doubleValue];
      double window = [layout[@"window"] doubleValue];
      HostExpect(window > 0 && panel >= 0.9 * window,
                 @"Elements panel uses the front end's full width (%.0f of "
                 @"%.0f)",
                 panel, window);
      // The tree is drawn on animation frames, which a front end in an
      // occluded host window does not get.
      if ([layout[@"visibility"] isEqualToString:@"visible"]) {
        HostExpect([layout[@"nodes"] integerValue] > 0,
                   @"Elements tree has nodes (%@)", layout[@"nodes"]);
      } else {
        HostLog(@"front end %@: Elements tree content not checked",
                layout[@"visibility"]);
      }
      HostExpect(g_devToolsDelegate.displayStyle == 3,
                 @"still reported docked right (3)");
      next();
    });
  });
}

// Target.* is answered by the browser process, synchronously inside the send;
// the completion must still arrive, and after execute: returns.
static void CheckBrowserSideCommand(HostDelegate* host, dispatch_block_t next) {
  DevToolsScenarioCommand* command = [[DevToolsScenarioCommand alloc] init];
  command.domain = @"Target";
  command.name = @"getTargetInfo";
  command.params = @"{}";
  __block NSString* result = nil;
  __block BOOL returned = NO;
  __block BOOL ranBeforeReturn = NO;
  BOOL sent = [host.webContents.devTools
         execute:command
      completion:^(NSString* json, NSError* failure) {
        ranBeforeReturn = !returned;
        result = json ?: failure.localizedDescription ?: @"";
      }
           error:nil];
  returned = YES;
  HostExpect(sent, @"Target.getTargetInfo sent");
  HostWaitUntil(
      10,
      ^BOOL {
        return result != nil;
      },
      ^(BOOL satisfied) {
        NSData* data = [result dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary* parsed =
            data ? [NSJSONSerialization JSONObjectWithData:data
                                                   options:0
                                                     error:nil]
                 : nil;
        NSDictionary* info = [parsed isKindOfClass:[NSDictionary class]]
                                 ? parsed[@"targetInfo"]
                                 : nil;
        NSString* targetId = info[@"targetId"];
        HostExpect(satisfied && !ranBeforeReturn,
                   @"Target.getTargetInfo answers asynchronously");
        HostExpect([targetId isKindOfClass:[NSString class]] &&
                       targetId.length > 0 &&
                       [info[@"type"] isEqualToString:@"page"] &&
                       [info[@"url"] isEqualToString:
                                         host.webContents.url.absoluteString],
                   @"Target.getTargetInfo gives the page's targetId (%@)",
                   result);
        next();
      });
}

static void CheckProtocol(HostDelegate* host, dispatch_block_t next) {
  ArcWebContentsDevTools* devTools = host.webContents.devTools;
  DevToolsScenarioEvent* event = [[DevToolsScenarioEvent alloc] init];
  event.domain = @"Runtime";
  event.name = @"consoleAPICalled";
  __block NSString* consoleParams = nil;
  id subscription =
      [devTools subscribe:event
               autoEnable:YES
             notification:^(NSNumber* identifier, NSString* params,
                            NSError* error) {
               consoleParams = params;
             }];
  HostExpect(subscription != nil, @"subscribe:autoEnable:notification:");

  DevToolsScenarioCommand* command = [[DevToolsScenarioCommand alloc] init];
  command.domain = @"Runtime";
  command.name = @"evaluate";
  command.params =
      @"{\"expression\":\"console.log('arc-alive'); 6 * 7\",\"returnByValue\":true}";
  __block NSString* result = nil;
  NSError* error = nil;
  BOOL sent = [devTools execute:command
                     completion:^(NSString* json, NSError* failure) {
                       result = json ?: failure.localizedDescription;
                     }
                          error:&error];
  HostExpect(sent, @"execute:completion:error: sent (%@)", error);
  HostWaitUntil(
      10,
      ^BOOL {
        return result != nil && consoleParams != nil;
      },
      ^(BOOL satisfied) {
        HostExpect([result containsString:@"42"],
                   @"Runtime.evaluate result: %@", result);
        HostExpect([consoleParams containsString:@"arc-alive"],
                   @"Runtime.consoleAPICalled notification");
        HostExpect([devTools unsubscribe:subscription], @"unsubscribe:");
        CheckBrowserSideCommand(host, next);
      });
}

// Integration report 003: the Elements panel has a DOM tree for a tab that
// never loaded anything and for an about:blank tab.
static void CheckBlankTab(HostDelegate* host, NSURL* url,
                          dispatch_block_t next) {
  NSString* name = url ? url.absoluteString : @"a never-loaded tab";
  ArcWebContents* tab =
      [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  NSView* page = tab.nativeView;
  page.frame = host.window.contentView.bounds;
  [host.window.contentView addSubview:page];
  if (url) {
    [tab.navigationController load:url initiatorOrigin:nil];
  }
  HostAfter(1.5, ^{
    ArcWebContentsDevTools* devTools = tab.devTools;
    [devTools openInspectView];
    ArcWebContents* frontend = devTools.webContents;
    NSView* view = frontend.nativeView;
    view.frame =
        NSMakeRect(0, 0, host.window.contentView.bounds.size.width, 300);
    [host.window.contentView addSubview:view];
    HostAfter(1.0, ^{
      PollLayout(devTools, 20, ^(NSDictionary* layout) {
        HostExpect([layout[@"nodes"] integerValue] > 0,
                   @"Elements panel has a DOM tree for %@ (%@)", name,
                   layout);
        [view removeFromSuperview];
        [devTools close];
        [page removeFromSuperview];
        [tab close];
        next();
      });
    });
  });
}

// Integration report 009, finding 1: the app's JavaScript Console item toggles
// on the displayed state, so the display must be reported after
// openConsoleView returns, and the pane must stay open.
static void CheckConsoleToggle(HostDelegate* host, dispatch_block_t next) {
  ArcWebContentsDevTools* devTools = host.webContents.devTools;
  g_devToolsDelegate.displayStyle = -1;
  g_devToolsDelegate.closed = NO;
  [devTools openConsoleView];
  HostExpect(g_devToolsDelegate.displayStyle == -1,
             @"displayAs: is not sent from inside openConsoleView");
  NSView* view = ((ArcWebContents*)devTools.webContents).nativeView;
  view.frame = NSMakeRect(0, 0, host.window.contentView.bounds.size.width, 300);
  [host.window.contentView addSubview:view];
  HostWaitUntil(
      5, ^BOOL { return g_devToolsDelegate.displayStyle == 3; },
      ^(BOOL shown) {
        HostExpect(shown, @"openConsoleView reports displayAs: 3 afterwards");
        HostAfter(2.0, ^{
          HostExpect(!g_devToolsDelegate.closed && devTools.webContents != nil,
                     @"the console stays open (no webContentsDevToolsDidClose:)");
          [devTools currentPanel:^(NSString* panel, NSError* error) {
            HostExpect([panel isEqualToString:@"console"],
                       @"currentPanel after the console toggle is console (%@)",
                       panel ?: error);
            [view removeFromSuperview];
            [devTools close];
            HostExpect(g_devToolsDelegate.closed,
                       @"a second toggle closes the console");
            next();
          }
                           error:nil];
        });
      });
}

HOST_SCENARIO(devtools) {
  ArcWebContentsDevTools* devTools = host.webContents.devTools;
  HostExpect(devTools == host.webContents.devTools,
             @"devTools is one object per tab");
  g_devToolsDelegate = [[DevToolsScenarioDelegate alloc] init];
  [devTools setDelegate:g_devToolsDelegate];
  [devTools open];
  HostExpect(g_devToolsDelegate.displayStyle == -1,
             @"displayAs: is not sent from inside open (report 009-1)");
  ArcWebContents* frontend = devTools.webContents;
  HostExpect([frontend isKindOfClass:[ArcWebContents class]] &&
                 frontend != host.webContents,
             @"devTools.webContents is the front end");
  HostExpect(devTools.webContents == frontend,
             @"front end wrapper is stable");
  NSView* view = frontend.nativeView;
  view.frame = NSMakeRect(0, 0, host.window.contentView.bounds.size.width, 300);
  [host.window.contentView addSubview:view];
  HostWaitUntil(
      15,
      ^BOOL {
        return [frontend.url.absoluteString hasPrefix:@"devtools://"] &&
               !frontend.isLoading;
      },
      ^(BOOL loaded) {
        HostExpect(loaded, @"front end loaded %@", frontend.url);
        HostExpect(g_devToolsDelegate.displayStyle == 3,
                   @"open reports displayAs: 3 (docked right)");
        CheckProtocol(host, ^{
          CheckCurrentPanel(host, ^{
           CheckLayout(host, ^{
            [view removeFromSuperview];
            [devTools close];
            HostExpect(g_devToolsDelegate.closed,
                       @"close sends webContentsDevToolsDidClose:");
            HostExpect(devTools.webContents == nil,
                       @"no front end after close");
            CheckConsoleToggle(host, ^{
              CheckBlankTab(host, nil, ^{
                CheckBlankTab(host, [NSURL URLWithString:@"about:blank"], done);
              });
            });
           });
          });
        });
      });
}
