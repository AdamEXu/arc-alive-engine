// Integration report 024: chrome.tabs.query finds the app's tabs, tab ids are
// session ids, an extension popup is not a tab, tabs.onActivated and
// tabs.onUpdated fire, and opening a popup keeps the browser window focused.

#import "host.h"

NSTask* HostStartPageServer(NSString* root, int port);

@interface ExtTabsRecorder : NSObject
@property(nonatomic) BOOL ready;
@property(nonatomic, strong) ArcWebContents* popup;
@property(nonatomic, strong) NSPanel* popupWindow;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* groupIdQueries;
@end

@implementation ExtTabsRecorder

- (instancetype)init {
  if ((self = [super init])) {
    _groupIdQueries = [NSMutableArray array];
  }
  return self;
}

- (void)browserContextDidExtensionSystemReady:(ArcBrowserContext*)context {
  _ready = YES;
}

- (void)browser:(ArcBrowser*)browser
    didOpenExtensionPopup:(NSString*)openExtensionPopup
              webContents:(ArcWebContents*)webContents {
  _popup = webContents;
  NSView* view = webContents.nativeView;
  view.frame = _popupWindow.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [_popupWindow.contentView addSubview:view];
  [_popupWindow makeKeyAndOrderFront:nil];
}

- (void)browser:(ArcBrowser*)browser didCloseExtensionPopup:(NSString*)extensionId {
  [_popup.nativeView removeFromSuperview];
  [_popupWindow orderOut:nil];
}

- (NSInteger)browser:(ArcBrowser*)browser
    extensionGroupIdForTabWithSessionId:(NSInteger)sessionId {
  [_groupIdQueries addObject:@(sessionId)];
  return -1;
}

@end

typedef void (^ExtTabsStep)(dispatch_block_t next);

static void ExtTabsRun(NSArray<ExtTabsStep>* steps, NSUInteger index,
                       dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    ExtTabsRun(steps, index + 1, done);
  });
}

static NSString* ExtTabsWriteExtension(void) {
  NSString* dir = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-ext-tabs"];
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  NSDictionary* manifest = @{
    @"manifest_version" : @3,
    @"name" : @"Tabs Probe",
    @"version" : @"1.0",
    @"permissions" : @[ @"tabs" ],
    @"host_permissions" : @[ @"<all_urls>" ],
    @"action" : @{@"default_title" : @"Tabs Probe", @"default_popup" : @"popup.html"},
    @"background" : @{@"service_worker" : @"background.js"},
  };
  [[NSJSONSerialization dataWithJSONObject:manifest options:0 error:nil]
      writeToFile:[dir stringByAppendingPathComponent:@"manifest.json"]
       atomically:YES];
  [@"const events = [];\n"
   @"chrome.tabs.onActivated.addListener(i => events.push({e: 'activated', "
   @"tab: i.tabId, win: i.windowId}));\n"
   @"chrome.tabs.onUpdated.addListener((id, c, t) => events.push({e: 'updated', "
   @"tab: id, change: c, title: t.title}));\n"
   @"chrome.windows.onFocusChanged.addListener(w => events.push({e: 'focus', win: w}));\n"
   @"chrome.runtime.onMessage.addListener((m, sender, reply) => {\n"
   @"  reply({events, senderTab: sender.tab === undefined ? 'none' : sender.tab.id});\n"
   @"});\n"
      writeToFile:[dir stringByAppendingPathComponent:@"background.js"]
       atomically:YES
       encoding:NSUTF8StringEncoding
          error:nil];
  [@"<!doctype html><body style='width:200px;height:100px'>"
   @"<script src='popup.js'></script></body>"
      writeToFile:[dir stringByAppendingPathComponent:@"popup.html"]
       atomically:YES
       encoding:NSUTF8StringEncoding
          error:nil];
  [@"const brief = list => list.map(t => ({id: t.id, win: t.windowId, url: t.url, "
   @"active: t.active, title: t.title}));\n"
   @"window.run = async () => {\n"
   @"  window.result = undefined;\n"
   @"  const r = {};\n"
   @"  r.current = brief(await chrome.tabs.query({active: true, currentWindow: true}));\n"
   @"  r.lastFocused = brief(await chrome.tabs.query({active: true, lastFocusedWindow: true}));\n"
   @"  r.all = brief(await chrome.tabs.query({}));\n"
   @"  const win = await chrome.windows.getCurrent();\n"
   @"  r.windowId = win.id;\n"
   @"  r.inWindow = brief(await chrome.tabs.query({windowId: win.id}));\n"
   @"  r.byTitle = brief(await chrome.tabs.query({url: 'http://127.0.0.1/*', title: 'Page B'}));\n"
   @"  r.normal = brief(await chrome.tabs.query({windowType: 'normal', active: true}));\n"
   @"  const me = await chrome.tabs.getCurrent();\n"
   @"  r.getCurrent = me === undefined ? 'undefined' : me.id;\n"
   @"  const reply = await chrome.runtime.sendMessage({});\n"
   @"  r.senderTab = reply.senderTab;\n"
   @"  r.events = reply.events;\n"
   @"  window.result = JSON.stringify(r);\n"
   @"};\n"
      writeToFile:[dir stringByAppendingPathComponent:@"popup.js"]
       atomically:YES
       encoding:NSUTF8StringEncoding
          error:nil];
  return dir;
}

static void ExtTabsQuery(ArcWebContents* popup, void (^done)(NSDictionary*)) {
  HostEval(popup, @"window.run(); 'started'", ^(NSString* started) {
    NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    __block void (^poll)(void);
    __block __weak void (^weakPoll)(void);
    poll = ^{
      HostEval(popup, @"window.result || ''", ^(NSString* value) {
        if (value.length || deadline.timeIntervalSinceNow < 0) {
          poll = nil;
          NSDictionary* result =
              value.length ? [NSJSONSerialization
                                 JSONObjectWithData:[value dataUsingEncoding:
                                                               NSUTF8StringEncoding]
                                            options:0
                                              error:nil]
                           : nil;
          HostLog(@"ext_tabs popup result: %@", value);
          done(result);
          return;
        }
        void (^again)(void) = weakPoll;
        HostAfter(0.2, again);
      });
    };
    weakPoll = poll;
    poll();
  });
}

static NSArray<NSNumber*>* ExtTabsIds(NSArray* tabs) {
  NSMutableArray<NSNumber*>* ids = [NSMutableArray array];
  for (NSDictionary* tab in tabs) {
    [ids addObject:tab[@"id"]];
  }
  return ids;
}

static NSArray* ExtTabsEvents(NSDictionary* result, NSString* type) {
  NSMutableArray* list = [NSMutableArray array];
  for (NSDictionary* event in result[@"events"]) {
    if ([event[@"e"] isEqualToString:type]) {
      [list addObject:event];
    }
  }
  return list;
}

static ExtTabsRecorder* g_extTabs;

HOST_SCENARIO(ext_tabs) {
  ExtTabsRecorder* recorder = [[ExtTabsRecorder alloc] init];
  g_extTabs = recorder;
  int port = 18731;
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-ext-tabs-pages"];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  for (NSString* name in @[ @"A", @"B", @"C" ]) {
    [[NSString stringWithFormat:@"<!doctype html><title>Page %@</title><p>%@", name, name]
        writeToFile:[root stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"%@.html", name.lowercaseString]]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
  }
  NSTask* server = HostStartPageServer(root, port);
  NSString* (^page)(NSString*) = ^NSString*(NSString* name) {
    return [NSString stringWithFormat:@"http://127.0.0.1:%d/%@.html", port, name];
  };

  ArcBrowserContextExtensions* extensions = host.context.extensions;
  [extensions setDelegate:(id<ArcBrowserContextExtensionsDelegate>)recorder];
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  NSWindow* window =
      [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 80, 900, 600)
                                  styleMask:NSWindowStyleMaskTitled |
                                            NSWindowStyleMaskResizable
                                    backing:NSBackingStoreBuffered
                                      defer:NO];
  window.releasedWhenClosed = NO;
  [browser setWindow:window];
  [browser setDelegate:(id<ArcBrowserDelegate>)recorder];
  recorder.popupWindow =
      [[NSPanel alloc] initWithContentRect:NSMakeRect(200, 200, 320, 200)
                                 styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                   backing:NSBackingStoreBuffered
                                     defer:NO];
  recorder.popupWindow.releasedWhenClosed = NO;
  NSView* content = window.contentView;
  [window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];

  ArcWebContents* tabA =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  ArcWebContents* tabB =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  tabA.nativeView.frame = content.bounds;
  tabB.nativeView.frame = content.bounds;
  [content addSubview:tabA.nativeView];
  [tabA.navigationController load:[NSURL URLWithString:page(@"a")] initiatorOrigin:nil];
  [tabB.navigationController load:[NSURL URLWithString:page(@"b")] initiatorOrigin:nil];
  NSNumber* idA = @(tabA.sessionId.identifier);
  NSNumber* idB = @(tabB.sessionId.identifier);
  NSNumber* windowId = @(browser.sessionId.identifier);
  __block NSString* extensionId = nil;

  NSArray<ExtTabsStep>* steps = @[
    ^(dispatch_block_t next) {
      HostWaitUntil(
          15,
          ^BOOL {
            return extensions.isExtensionSystemReady &&
                   [tabA.title isEqualToString:@"Page A"] && !tabA.isLoading &&
                   [tabB.title isEqualToString:@"Page B"] && !tabB.isLoading;
          },
          ^(BOOL ready) {
            HostExpect(ready, @"ext_tabs: extension system ready, tabs A and B loaded");
            [extensions installExtensionFromUnpackedPath:ExtTabsWriteExtension()
                                              completion:^(NSString* installed,
                                                           NSUInteger result) {
                                                extensionId = installed;
                                              }];
            HostWaitUntil(
                10,
                ^BOOL {
                  return extensionId.length > 0;
                },
                ^(BOOL installed) {
                  HostExpect(installed, @"ext_tabs: probe extension installed (%@)",
                             extensionId);
                  HostAfter(1, next);
                });
          });
    },
    ^(dispatch_block_t next) {
      [recorder.groupIdQueries removeAllObjects];
      [window makeKeyAndOrderFront:nil];
      [window addChildWindow:recorder.popupWindow ordered:NSWindowAbove];
      [browser executeExtensionAction:extensionId];
      HostWaitUntil(
          10,
          ^BOOL {
            return recorder.popup.isReadyToDisplay && !recorder.popup.isLoading;
          },
          ^(BOOL opened) {
            HostExpect(opened, @"ext_tabs: popup opens");
            HostExpect(recorder.popup.sessionId.identifier == -1,
                       @"ext_tabs: popup contents has sessionId -1 (%ld)",
                       (long)recorder.popup.sessionId.identifier);
            HostAfter(1, next);
          });
    },
    ^(dispatch_block_t next) {
      ExtTabsQuery(recorder.popup, ^(NSDictionary* r) {
        NSArray* current = r[@"current"];
        HostExpect(current.count == 1 && [current[0][@"id"] isEqual:idA] &&
                       [current[0][@"url"] isEqualToString:page(@"a")] &&
                       [current[0][@"win"] isEqual:windowId],
                   @"ext_tabs: query {active, currentWindow} from the popup is the "
                   @"visible tab with its url, id = sessionId %@ (%@)",
                   idA, current);
        NSArray* lastFocused = r[@"lastFocused"];
        HostExpect(lastFocused.count == 1 && [lastFocused[0][@"id"] isEqual:idA],
                   @"ext_tabs: query {active, lastFocusedWindow} (%@)", lastFocused);
        NSSet* all = [NSSet setWithArray:ExtTabsIds(r[@"all"])];
        HostExpect([all containsObject:idA] && [all containsObject:idB],
                   @"ext_tabs: query {} lists both tabs (%@)", ExtTabsIds(r[@"all"]));
        HostExpect([r[@"windowId"] isEqual:windowId] &&
                       [ExtTabsIds(r[@"inWindow"])
                           isEqualToArray:(@[ idA, idB ])],
                   @"ext_tabs: query {windowId} lists the window's tabs in order (%@)",
                   ExtTabsIds(r[@"inWindow"]));
        HostExpect([ExtTabsIds(r[@"byTitle"]) isEqualToArray:@[ idB ]],
                   @"ext_tabs: query {url, title} filters (%@)",
                   ExtTabsIds(r[@"byTitle"]));
        HostExpect([ExtTabsIds(r[@"normal"]) containsObject:idA],
                   @"ext_tabs: query {windowType normal, active} (%@)",
                   ExtTabsIds(r[@"normal"]));
        HostExpect([r[@"getCurrent"] isEqual:@"undefined"] &&
                       [r[@"senderTab"] isEqual:@"none"],
                   @"ext_tabs: the popup is not a tab (getCurrent %@, sender.tab %@)",
                   r[@"getCurrent"], r[@"senderTab"]);
        BOOL onlyTabs = YES;
        for (NSNumber* asked in recorder.groupIdQueries) {
          onlyTabs &= [asked isEqual:idA] || [asked isEqual:idB];
        }
        HostExpect(onlyTabs, @"ext_tabs: no group id asked for the popup (%@)",
                   recorder.groupIdQueries);
        NSUInteger losses = 0;
        for (NSDictionary* event in ExtTabsEvents(r, @"focus")) {
          losses += [event[@"win"] integerValue] == -1;
        }
        HostExpect(losses == 0,
                   @"ext_tabs: opening the popup window sends no "
                   @"windows.onFocusChanged(-1) (%@)",
                   ExtTabsEvents(r, @"focus"));
        next();
      });
    },
    ^(dispatch_block_t next) {
      [tabA.nativeView removeFromSuperview];
      [content addSubview:tabB.nativeView];
      HostAfter(1, ^{
        [tabB.navigationController load:[NSURL URLWithString:page(@"c")]
                        initiatorOrigin:nil];
        HostWaitUntil(
            10,
            ^BOOL {
              return [tabB.title isEqualToString:@"Page C"] && !tabB.isLoading;
            },
            ^(BOOL loaded) {
              HostAfter(1, next);
            });
      });
    },
    ^(dispatch_block_t next) {
      ExtTabsQuery(recorder.popup, ^(NSDictionary* r) {
        BOOL activated = NO;
        for (NSDictionary* event in ExtTabsEvents(r, @"activated")) {
          activated |= [event[@"tab"] isEqual:idB] && [event[@"win"] isEqual:windowId];
        }
        HostExpect(activated,
                   @"ext_tabs: tabs.onActivated fires for the tab made visible (%@)",
                   ExtTabsEvents(r, @"activated"));
        BOOL url = NO, title = NO, complete = NO;
        for (NSDictionary* event in ExtTabsEvents(r, @"updated")) {
          if (![event[@"tab"] isEqual:idB]) {
            continue;
          }
          NSDictionary* change = event[@"change"];
          url |= [change[@"url"] isEqualToString:page(@"c")];
          title |= [change[@"title"] isEqualToString:@"Page C"];
          complete |= [change[@"status"] isEqualToString:@"complete"];
        }
        HostExpect(url && title && complete,
                   @"ext_tabs: tabs.onUpdated reports url, title and status "
                   @"complete (%@)",
                   ExtTabsEvents(r, @"updated"));
        NSArray* current = r[@"current"];
        HostExpect(current.count == 1 && [current[0][@"id"] isEqual:idB],
                   @"ext_tabs: the active tab follows the visible tab (%@)", current);
        next();
      });
    },
    ^(dispatch_block_t next) {
      [browser executeExtensionAction:extensionId];
      [window removeChildWindow:recorder.popupWindow];
      [recorder.popupWindow orderOut:nil];
      [tabA close];
      [tabB.nativeView removeFromSuperview];
      [tabB close];
      [extensions uninstallExtension:extensionId];
      [browser tryToCloseSkipBeforeUnloadHandlers:YES
                                         callback:^(NSInteger result) {
                                         }];
      HostAfter(2, next);
    },
  ];
  ExtTabsRun(steps, 0, ^{
    [server terminate];
    [server waitUntilExit];
    [window orderOut:nil];
    done();
  });
}
