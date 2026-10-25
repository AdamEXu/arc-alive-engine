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
        next();
      });
}

HOST_SCENARIO(devtools) {
  ArcWebContentsDevTools* devTools = host.webContents.devTools;
  HostExpect(devTools == host.webContents.devTools,
             @"devTools is one object per tab");
  g_devToolsDelegate = [[DevToolsScenarioDelegate alloc] init];
  [devTools setDelegate:g_devToolsDelegate];
  [devTools open];
  HostExpect(g_devToolsDelegate.displayStyle == 3,
             @"open reports displayAs: 3 (docked)");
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
        CheckProtocol(host, ^{
          [view removeFromSuperview];
          [devTools close];
          HostExpect(g_devToolsDelegate.closed,
                     @"close sends webContentsDevToolsDidClose:");
          HostExpect(devTools.webContents == nil,
                     @"no front end after close");
          done();
        });
      });
}
