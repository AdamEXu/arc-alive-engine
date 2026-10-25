// Web notifications reach the app's ArcNotificationCenter as ArcNotification
// objects and the app's responses reach the page (spec: "Web notifications").
// The page asks for permission through the UI delegate (type 16); the probe
// grants it.

#import "host.h"

@interface NotificationsProbe : NSObject <ArcNotificationCenter>
@property(nonatomic, strong) NSMutableArray<ArcNotification*>* displayed;
@property(nonatomic, strong) NSMutableArray<NSString*>* closed;
@property(nonatomic) NSInteger permissionType;
@end

@implementation NotificationsProbe

- (instancetype)init {
  if ((self = [super init])) {
    _displayed = [NSMutableArray array];
    _closed = [NSMutableArray array];
    _permissionType = -1;
  }
  return self;
}

- (void)display:(ArcNotification*)display {
  HostLog(@"<- display: %@ \"%@\" \"%@\" type %ld", display.id, display.title,
          display.message, (long)display.type);
  [_displayed addObject:display];
}

- (void)close:(NSString*)close {
  HostLog(@"<- close: %@", close);
  [_closed addObject:close];
}

// ArcWebContentsUIDelegate (only what this scenario needs).
- (void)webContents:(ArcWebContents*)webContents
    willAskForPermission:(ArcDisplayNameOrOrigin*)permission
            withRequests:(NSArray*)requests
       withQuietUIReason:(NSUInteger)quietUIReason
              completion:(void (^)(NSUInteger))completion {
  ArcPermissionRequest* request = requests.firstObject;
  HostLog(@"<- willAskForPermission: type %ld", (long)request.type);
  _permissionType = request.type;
  // 0 accepts in the engine's current ArcPermissionResponseType mapping.
  completion(0);
}

@end

@interface NotificationsCommand : NSObject <ArcDevToolsProtocolCommand>
@property(nonatomic, strong) NSString* domain;
@property(nonatomic, strong) NSString* name;
@property(nonatomic, strong) NSString* params;
@end

@implementation NotificationsCommand
@end

static NotificationsProbe* g_notificationsProbe;
static ArcWebContents* g_notificationsTab;

// Runtime.evaluate with a user gesture, as a click on the page would give.
static void EvaluateWithGesture(ArcWebContents* tab, NSString* expression) {
  NotificationsCommand* command = [[NotificationsCommand alloc] init];
  command.domain = @"Runtime";
  command.name = @"evaluate";
  NSDictionary* params = @{
    @"expression" : expression,
    @"userGesture" : @YES,
    @"awaitPromise" : @NO
  };
  command.params = [[NSString alloc]
      initWithData:[NSJSONSerialization dataWithJSONObject:params
                                                   options:0
                                                     error:nil]
          encoding:NSUTF8StringEncoding];
  [tab.devTools execute:command
             completion:^(NSString* json, NSError* error) {
             }
                  error:nil];
}

static void WaitForTitle(NSString* title, void (^next)(BOOL)) {
  HostWaitUntil(
      10,
      ^BOOL {
        return [g_notificationsTab.title isEqualToString:title];
      },
      next);
}

static void Finish(HostDelegate* host, dispatch_block_t done) {
  [host.application setNotificationCenter:host];
  [g_notificationsTab.nativeView removeFromSuperview];
  [g_notificationsTab close];
  g_notificationsTab = nil;
  done();
}

static void CheckAppClose(HostDelegate* host, dispatch_block_t done) {
  NSUInteger before = g_notificationsProbe.displayed.count;
  EvaluateWithGesture(
      g_notificationsTab,
      @"(() => { const c = document.createElement('canvas'); c.width = c.height = 8;"
      @"c.getContext('2d').fillRect(0, 0, 8, 8);"
      @"window.second = new Notification('ef second', {body: 'two', "
      @"icon: c.toDataURL()}); })();"
      @"window.second.onclose = () => { document.title = 'second closed'; };"
      @"0");
  HostWaitUntil(
      10,
      ^BOOL {
        return g_notificationsProbe.displayed.count > before;
      },
      ^(BOOL shown) {
        HostExpect(shown, @"second notification displayed");
        ArcNotification* second = g_notificationsProbe.displayed.lastObject;
        HostExpect(second.iconURL.isFileURL &&
                       [NSFileManager.defaultManager
                           fileExistsAtPath:second.iconURL.path],
                   @"page icon written to iconURL before display: (%@)",
                   second.iconURL);
        [second didClose:YES];
        WaitForTitle(@"second closed", ^(BOOL closed) {
          HostExpect(closed, @"didClose: YES fires the page's onclose (%@)",
                     g_notificationsTab.title);
          Finish(host, done);
        });
      });
}

static void CheckClickAndPageClose(HostDelegate* host, dispatch_block_t done) {
  ArcNotification* notification = g_notificationsProbe.displayed.firstObject;
  [notification didClick:-1 input:nil];
  WaitForTitle(@"clicked", ^(BOOL clicked) {
    HostExpect(clicked, @"didClick:-1 input:nil fires the page's onclick (%@)",
               g_notificationsTab.title);
    EvaluateWithGesture(g_notificationsTab, @"window.first.close(); 0");
    HostWaitUntil(
        10,
        ^BOOL {
          return [g_notificationsProbe.closed containsObject:notification.id];
        },
        ^(BOOL closed) {
          HostExpect(closed, @"Notification.close() sends close: with the id");
          CheckAppClose(host, done);
        });
  });
}

static void CheckDisplay(HostDelegate* host, dispatch_block_t done) {
  EvaluateWithGesture(
      g_notificationsTab,
      @"window.first = new Notification('ef title', {body: 'ef body', "
      @"tag: 'ef', requireInteraction: true});"
      @"window.first.onclick = () => { document.title = 'clicked'; };"
      @"0");
  HostWaitUntil(
      10,
      ^BOOL {
        return g_notificationsProbe.displayed.count > 0;
      },
      ^(BOOL shown) {
        HostExpect(shown, @"new Notification() reaches display:");
        if (!shown) {
          Finish(host, done);
          return;
        }
        ArcNotification* notification =
            g_notificationsProbe.displayed.firstObject;
        HostLog(@"notification: id %@ origin %@ document %@ context \"%@\" "
                @"local %@ qualified %@ permanent %d",
                notification.id, notification.origin, notification.documentURL,
                notification.contextMessage,
                notification.browserContextLocalID,
                notification.browserContextQualifiedID, notification.permanent);
        HostExpect([notification.title isEqualToString:@"ef title"] &&
                       [notification.message isEqualToString:@"ef body"],
                   @"title and message");
        HostExpect([notification.origin.absoluteString
                       hasPrefix:@"https://example.com"],
                   @"origin %@", notification.origin);
        HostExpect(notification.type == 0,
                   @"message_center type 0 (simple, %ld)",
                   (long)notification.type);
        HostExpect(notification.priority == 2,
                   @"priority is message_center default + 2 (%ld)",
                   (long)notification.priority);
        HostExpect([notification.contextMessage isEqualToString:@""],
                   @"context message is the page's raw value (\"%@\")",
                   notification.contextMessage);
        HostExpect(notification.buttons.count == 0 &&
                       (notification.showSettingsButton
                            ? [notification.category
                                  hasPrefix:@"net.arc-alive.notification.category."]
                            : [notification.category isEqualToString:@""]),
                   @"category registered only for the settings action "
                   @"(settings %d, %@)",
                   notification.showSettingsButton, notification.category);
        HostExpect(notification.iconURL == nil, @"no icon: no iconURL (%@)",
                   notification.iconURL);
        HostExpect(notification.permanent,
                   @"requireInteraction makes it permanent");
        HostExpect(notification.browserContext == host.context,
                   @"browserContext is the tab's context");
        HostExpect(notification.id.length > 0 &&
                       notification.browserContextLocalID.length > 0,
                   @"id and browserContextLocalID");
        CheckClickAndPageClose(host, done);
      });
}

HOST_SCENARIO(notifications) {
  g_notificationsProbe = [[NotificationsProbe alloc] init];
  [host.application setNotificationCenter:g_notificationsProbe];
  ArcWebContentsConfiguration* config =
      [[ArcWebContentsConfiguration alloc] init];
  g_notificationsTab = [host.browser createWebContents:config];
  [g_notificationsTab
      setUIDelegate:(id<ArcWebContentsUIDelegate>)g_notificationsProbe];
  NSView* view = g_notificationsTab.nativeView;
  view.frame = NSMakeRect(0, 0, 400, 300);
  [host.window.contentView addSubview:view];
  [g_notificationsTab.navigationController
                 load:[NSURL URLWithString:@"https://example.com/?ef-notifications"]
      initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return !g_notificationsTab.isLoading &&
               [g_notificationsTab.title isEqualToString:@"Example Domain"];
      },
      ^(BOOL loaded) {
        HostExpect(loaded, @"notifications tab loaded");
        EvaluateWithGesture(
            g_notificationsTab,
            @"Notification.requestPermission().then(p => { document.title = "
            @"'permission ' + p; }); 0");
        WaitForTitle(@"permission granted", ^(BOOL granted) {
          // A profile that granted it in an earlier run is not asked again.
          NSInteger type = g_notificationsProbe.permissionType;
          HostExpect(granted && (type == 16 || type == -1),
                     @"permission granted, a prompt (if any) has type 16 "
                     @"(%@, type %ld)",
                     g_notificationsTab.title,
                     (long)g_notificationsProbe.permissionType);
          if (!granted) {
            Finish(host, done);
            return;
          }
          CheckDisplay(host, done);
        });
      });
}
