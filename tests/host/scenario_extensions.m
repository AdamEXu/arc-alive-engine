// Extensions: unpacked install, listing, enable/disable, toolbar actions and
// pinning, popups, the context menu, uninstall (runtime-observations.md 7.3,
// 7.5, 7.6, 10.19).

#import "host.h"

@interface ExtensionsRecorder : NSObject <ArcBrowserContextExtensionsDelegate,
                                          ArcBrowserDelegate>
@property(nonatomic, strong) NSMutableArray<NSString*>* events;
@property(nonatomic, strong) NSArray* lastActions;
@property(nonatomic, strong) ArcExtensionToolbarAction* lastAction;
@property(nonatomic) BOOL ready;
// "open", "resize WxH", "close" in arrival order.
@property(nonatomic, strong) NSMutableArray<NSString*>* popupEvents;
@property(nonatomic, strong) ArcWebContents* popupContents;
@property(nonatomic, strong) NSView* hostView;
// When set, the next popup is hosted in its own key window, as the app does.
@property(nonatomic, strong) NSWindow* popupWindow;
@property(nonatomic, strong) NSMutableArray<ArcWebContents*>* createdTabs;
@property(nonatomic) BOOL createdActive;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* createdActiveFlags;
@property(nonatomic, strong) NSMutableArray<ArcBrowser*>* createdBrowsers;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* createdGroupAsked;
@property(nonatomic, strong) NSMutableSet<NSNumber*>* groupAskedIds;
@end

@implementation ExtensionsRecorder

- (instancetype)init {
  if ((self = [super init])) {
    _events = [NSMutableArray array];
    _popupEvents = [NSMutableArray array];
    _createdTabs = [NSMutableArray array];
    _createdActiveFlags = [NSMutableArray array];
    _createdBrowsers = [NSMutableArray array];
    _createdGroupAsked = [NSMutableArray array];
    _groupAskedIds = [NSMutableSet set];
  }
  return self;
}

- (BOOL)has:(NSString*)event {
  return [_events containsObject:event];
}

- (void)browserContext:(ArcBrowserContext*)browserContext
    didEnableExtension:(NSString*)enableExtension {
  [_events addObject:[@"enable:" stringByAppendingString:enableExtension]];
}
- (void)browserContext:(ArcBrowserContext*)browserContext
    didDisableExtension:(NSString*)disableExtension {
  [_events addObject:[@"disable:" stringByAppendingString:disableExtension]];
}
- (void)browserContext:(ArcBrowserContext*)browserContext
    didInstallExtension:(NSString*)installExtension {
  [_events addObject:[@"install:" stringByAppendingString:installExtension]];
}
- (void)browserContext:(ArcBrowserContext*)browserContext
    didUninstallExtension:(NSString*)uninstallExtension {
  [_events addObject:[@"uninstall:" stringByAppendingString:uninstallExtension]];
}
- (void)browserContext:(ArcBrowserContext*)browserContext
    didFailLoadUnpacked:(NSString*)loadUnpacked
      withManifestError:(NSString*)manifestError {
  HostLog(@"<- didFailLoadUnpacked: %@ %@", loadUnpacked, manifestError);
  [_events addObject:@"failUnpacked"];
}
- (void)browserContext:(ArcBrowserContext*)browserContext
               didFail:(NSString*)fail
      withRuntimeError:(ArcExtensionRuntimeError*)runtimeError {
  HostLog(@"<- runtime error %@: %@", fail, runtimeError.message);
}
- (void)browserContext:(ArcBrowserContext*)browserContext
               didFail:(NSString*)fail
     withManifestError:(NSString*)manifestError {
  HostLog(@"<- manifest error %@: %@", fail, manifestError);
}
- (void)browserContext:(ArcBrowserContext*)browserContext
               didFail:(NSString*)fail
     withInternalError:(NSString*)internalError {
  HostLog(@"<- internal error %@: %@", fail, internalError);
}
- (void)browserContextDidExtensionSystemReady:(ArcBrowserContext*)context {
  _ready = YES;
}

- (void)browser:(ArcBrowser*)browser
    didUpdateExtensionToolbarActions:(NSArray*)extensionToolbarActions {
  _lastActions = extensionToolbarActions;
}
- (void)browser:(ArcBrowser*)browser
    didUpdateExtensionToolbarAction:(ArcExtensionToolbarAction*)action {
  _lastAction = action;
}
- (void)browser:(ArcBrowser*)browser
    didOpenExtensionPopup:(NSString*)openExtensionPopup
              webContents:(ArcWebContents*)webContents {
  HostLog(@"<- didOpenExtensionPopup: %@", openExtensionPopup);
  [_popupEvents addObject:@"open"];
  _popupContents = webContents;
  NSView* view = webContents.nativeView;
  view.frame = NSMakeRect(0, 0, 100, 100);
  if (_popupWindow) {
    view.frame = _popupWindow.contentView.bounds;
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_popupWindow.contentView addSubview:view];
    [_popupWindow makeKeyAndOrderFront:nil];
    return;
  }
  [_hostView addSubview:view];
}
// The app's Archive Tab item closes a key popup window instead
// (runtime-observations.md 18.2).
- (void)closeCurrentItem:(id)sender {
  HostLog(@"closeCurrentItem: (key window is the popup: %d)",
          NSApp.keyWindow == _popupWindow);
  if (_popupWindow && NSApp.keyWindow == _popupWindow) {
    [_popupWindow close];
  }
}
- (void)browser:(ArcBrowser*)browser
    didResizeExtensionPopup:(NSString*)resizeExtensionPopup
                       size:(CGSize)size {
  HostLog(@"<- didResizeExtensionPopup: %@ %.0fx%.0f", resizeExtensionPopup,
          size.width, size.height);
  [_popupEvents
      addObject:[NSString stringWithFormat:@"resize %.0fx%.0f", size.width,
                                           size.height]];
  NSView* view = _popupContents.nativeView;
  [view setFrameSize:NSSizeFromCGSize(size)];
}
- (void)browser:(ArcBrowser*)browser
    didCloseExtensionPopup:(NSString*)closeExtensionPopup {
  HostLog(@"<- didCloseExtensionPopup: %@", closeExtensionPopup);
  [_popupEvents addObject:@"close"];
  [_popupContents.nativeView removeFromSuperview];
  _popupContents = nil;
}
- (void)browser:(ArcBrowser*)browser
    didCreateNewWebContents:(ArcWebContents*)createNewWebContents
                   isActive:(BOOL)active {
  HostLog(@"<- browser:didCreateNewWebContents:isActive: %d", active);
  [_createdTabs addObject:createNewWebContents];
  [_createdActiveFlags addObject:@(active)];
  [_createdBrowsers addObject:browser];
  [_createdGroupAsked
      addObject:@([_groupAskedIds containsObject:@(createNewWebContents.sessionId
                                                        .identifier)])];
  if (_createdTabs.count == 1) {
    _createdActive = active;
  }
}
- (void)browser:(ArcBrowser*)browser
    didRestoreWebContents:(ArcWebContents*)restoreWebContents
            withSessionId:(ArcSessionID*)sessionId {
}
- (void)browser:(ArcBrowser*)browser
    didChangeFullscreenState:(BOOL)fullscreenState
                 initiatedBy:(NSInteger)initiatedBy {
}
- (void)browser:(ArcBrowser*)browser didAskAbout:(NSString*)askAbout {
}
- (void)browser:(ArcBrowser*)browser didAskAboutImage:(NSURL*)askAboutImage {
}
- (void)browser:(ArcBrowser*)browser
    didRequestExtensionPermissions:(ArcExtensionInfo*)extensionPermissions
                        completion:(void (^)(BOOL))completion {
  completion(YES);
}
- (void)browser:(ArcBrowser*)browser
    createTabGroupWithSessionIds:(NSArray*)sessionIds
                      properties:(ArcTabGroupProperties*)properties
                      completion:(void (^)(ArcTabGroupResult*))completion {
}
- (void)browser:(ArcBrowser*)browser
    addTabsToGroupWithId:(NSString*)groupWithId
              sessionIds:(NSArray*)sessionIds
              completion:(void (^)(ArcTabGroupResult*))completion {
}
- (void)browser:(ArcBrowser*)browser
    removeTabsFromGroupWithSessionIds:(NSArray*)groupWithSessionIds
                           completion:(void (^)(ArcTabGroupResult*))completion {
}
- (void)browser:(ArcBrowser*)browser
    updateTabGroupWithId:(NSString*)id_
              properties:(ArcTabGroupProperties*)properties
              completion:(void (^)(ArcTabGroupResult*))completion {
}
- (void)browser:(ArcBrowser*)browser
    moveTabGroupWithId:(NSString*)id_
            toNewIndex:(NSInteger)newIndex
            completion:(void (^)(ArcTabGroupResult*))completion {
}
- (void)browser:(ArcBrowser*)browser
    getTabGroupWithId:(NSString*)id_
           completion:(void (^)(ArcTabGroupInfo*))completion {
}
- (void)browser:(ArcBrowser*)browser
    getAllTabGroupsWithCompletion:(void (^)(NSArray*))completion {
}
- (NSInteger)browser:(ArcBrowser*)browser
    extensionGroupIdForTabWithSessionId:(NSInteger)tabWithSessionId {
  [_groupAskedIds addObject:@(tabWithSessionId)];
  return -1;
}

@end

static ExtensionsRecorder* g_recorder;
static ArcBrowser* g_browser;
static ArcBrowser* g_hostBrowser;
static __weak id<ArcBrowserDelegate> g_hostBrowserDelegate;

static NSString* WriteTestExtension(void) {
  NSString* dir = HostOption(@"host-testext-dir", nil);
  if (!dir) {
    NSString* exe = NSProcessInfo.processInfo.arguments.firstObject;
    // out/host/ArcAliveTestHost.app/Contents/MacOS/ArcAliveTestHost
    dir = [[[[[exe stringByDeletingLastPathComponent]
        stringByDeletingLastPathComponent] stringByDeletingLastPathComponent]
        stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"testext"];
  }
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  NSDictionary* manifest = @{
    @"manifest_version" : @3,
    @"name" : @"Probe",
    @"version" : @"1.0",
    @"description" : @"arc-alive test extension",
    @"permissions" : @[ @"storage" ],
    @"host_permissions" : @[ @"<all_urls>" ],
    @"action" : @{@"default_title" : @"Probe", @"default_popup" : @"popup.html"},
    @"background" : @{@"service_worker" : @"background.js"},
  };
  NSData* json = [NSJSONSerialization dataWithJSONObject:manifest
                                                 options:NSJSONWritingPrettyPrinted
                                                   error:nil];
  [json writeToFile:[dir stringByAppendingPathComponent:@"manifest.json"]
         atomically:YES];
  [@"chrome.action.onClicked.addListener(() => {});\n"
   @"const createdIn = [];\n"
   @"chrome.tabs.onCreated.addListener(t => createdIn.push(t.windowId));\n"
   @"const report = (t, data) => chrome.tabs.create({url:\n"
   @"    'https://example.com/?windows=' + encodeURIComponent(JSON.stringify(data)),\n"
   @"    windowId: t.windowId, active: false});\n"
   @"const summary = w => ({id: w.id, type: w.type, tabs: (w.tabs || []).length});\n"
   @"chrome.runtime.onInstalled.addListener(() => {\n"
   @"  chrome.tabs.create({url: 'https://example.com/?tabs-create'}).then(t =>\n"
   @"    chrome.tabs.create({url: 'https://example.com/?tabs-window=' +\n"
   @"        t.windowId, windowId: t.windowId, active: false}).then(() =>\n"
   @"      Promise.all([chrome.windows.get(t.windowId, {populate: true}),\n"
   @"                   chrome.windows.getAll({populate: true})])\n"
   @"        .then(([w, all]) => report(t, {get: summary(w),\n"
   @"            all: all.map(summary), createdIn}))\n"
   @"        .catch(e => report(t, {error: String(e), createdIn}))));\n"
   @"});\n"
      writeToFile:[dir stringByAppendingPathComponent:@"background.js"]
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
  // The popup grows once after it is shown, so it is resized twice.
  [@"<!doctype html><html><body style=\"margin:0\">"
   @"<div id=\"box\" style=\"width:320px;height:180px\"></div>"
   @"<input id=\"f\" value=\"popup\" "
   @"style=\"position:absolute;left:0;top:0;width:100px\">"
   @"<script src=\"popup.js\"></script></body></html>\n"
      writeToFile:[dir stringByAppendingPathComponent:@"popup.html"]
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
  [@"setTimeout(() => { const box = document.getElementById('box');"
   @" box.style.width = '400px'; box.style.height = '250px'; }, 1000);\n"
      writeToFile:[dir stringByAppendingPathComponent:@"popup.js"]
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
  return dir;
}

static ArcExtensionInfo* FindInfo(NSArray* list, NSString* extensionId) {
  for (ArcExtensionInfo* info in list) {
    if ([info.id isEqualToString:extensionId]) {
      return info;
    }
  }
  return nil;
}

static ArcExtensionToolbarAction* FindAction(NSArray* actions,
                                             NSString* extensionId) {
  for (ArcExtensionToolbarAction* action in actions) {
    if ([action.id isEqualToString:extensionId]) {
      return action;
    }
  }
  return nil;
}

static NSInteger CreatedTabIndex(NSString* marker) {
  for (NSUInteger i = 0; i < g_recorder.createdTabs.count; ++i) {
    if ([g_recorder.createdTabs[i].url.absoluteString containsString:marker]) {
      return (NSInteger)i;
    }
  }
  return -1;
}

// runtime-observations.md 12.5 (Q110): the group id is asked before the
// announcement, an explicit windowId (the browser's session id, as reported
// in tabs.Tab.windowId) picks that browser, and active:false is isActive NO.
static void CheckExplicitWindow(dispatch_block_t next) {
  HostWaitUntil(
      10,
      ^BOOL {
        return CreatedTabIndex(@"?tabs-window=") >= 0;
      },
      ^(BOOL created) {
        NSInteger first = CreatedTabIndex(@"?tabs-create");
        NSInteger second = CreatedTabIndex(@"?tabs-window=");
        HostExpect(first >= 0 && [g_recorder.createdGroupAsked[first] boolValue],
                   @"tabs.create: extensionGroupIdForTabWithSessionId: before "
                   @"didCreateNewWebContents:isActive:");
        if (!created || first < 0) {
          HostExpect(NO, @"tabs.create with an explicit windowId opens a tab");
          next();
          return;
        }
        ArcBrowser* firstBrowser = g_recorder.createdBrowsers[first];
        NSString* reported = [g_recorder.createdTabs[second].url.query
            stringByReplacingOccurrencesOfString:@"tabs-window="
                                      withString:@""];
        HostExpect(reported.longLongValue ==
                       (long long)firstBrowser.sessionId.identifier,
                   @"tabs.Tab.windowId is the browser's session id (%@ vs %ld)",
                   reported, (long)firstBrowser.sessionId.identifier);
        HostExpect(g_recorder.createdBrowsers[second] == firstBrowser &&
                       ![g_recorder.createdActiveFlags[second] boolValue],
                   @"tabs.create({windowId, active:false}) announces on that "
                   @"browser with isActive NO");
        next();
      });
}

// runtime-observations.md 13.4 (Q115): each ArcBrowser is an extension
// window with its session id, type and tab list, and tabs it owns fire
// tabs.onCreated.
static void CheckExtensionWindows(dispatch_block_t next) {
  HostWaitUntil(
      10,
      ^BOOL {
        return CreatedTabIndex(@"?windows=") >= 0;
      },
      ^(BOOL reported) {
        NSInteger index = CreatedTabIndex(@"?windows=");
        NSInteger first = CreatedTabIndex(@"?tabs-create");
        if (!reported || first < 0) {
          HostExpect(NO, @"chrome.windows results are reported");
          next();
          return;
        }
        NSString* query = [g_recorder.createdTabs[index].url.query
            stringByReplacingOccurrencesOfString:@"windows="
                                      withString:@""];
        NSData* data =
            [query.stringByRemovingPercentEncoding dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary* result =
            data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
                 : nil;
        ArcBrowser* browser = g_recorder.createdBrowsers[first];
        long long windowId = (long long)browser.sessionId.identifier;
        NSString* type = browser.type == 0 ? @"normal" : @"popup";
        NSDictionary* got = result[@"get"];
        HostExpect([got[@"id"] longLongValue] == windowId &&
                       [got[@"type"] isEqual:type] && [got[@"tabs"] intValue] >= 2,
                   @"chrome.windows.get(windowId) returns the ArcBrowser with its "
                   @"type and tabs (%@)",
                   result);
        BOOL listed = NO;
        for (NSDictionary* window in result[@"all"]) {
          listed |= [window[@"id"] longLongValue] == windowId;
        }
        HostExpect(listed, @"chrome.windows.getAll lists the ArcBrowser (%@)",
                   result[@"all"]);
        BOOL createdHere = NO;
        for (NSNumber* created in result[@"createdIn"]) {
          createdHere |= created.longLongValue == windowId;
        }
        HostExpect(createdHere,
                   @"tabs.onCreated fires for tabs the ArcBrowser owns, with its "
                   @"window id (%@)",
                   result[@"createdIn"]);
        next();
      });
}

static void Finish(dispatch_block_t done) {
  HostWaitUntil(
      10,
      ^BOOL {
        for (ArcWebContents* tab in g_recorder.createdTabs) {
          if ([tab.url.absoluteString hasSuffix:@"?tabs-create"]) {
            return YES;
          }
        }
        return NO;
      },
      ^(BOOL created) {
        HostExpect(created && g_recorder.createdActive,
                   @"chrome.tabs.create from the service worker: "
                   @"browser:didCreateNewWebContents:isActive: YES and the tab "
                   @"loads its URL (%lu tabs)",
                   (unsigned long)g_recorder.createdTabs.count);
        CheckExplicitWindow(^{
         CheckExtensionWindows(^{
          if (g_hostBrowser) {
            [g_hostBrowser setDelegate:g_hostBrowserDelegate];
          }
          [g_browser tryToCloseSkipBeforeUnloadHandlers:NO
                                               callback:^(NSInteger result) {
                                                 g_browser = nil;
                                                 done();
                                               }];
         });
        });
      });
}

static void Uninstall(ArcBrowserContextExtensions* extensions,
                      NSString* extensionId, dispatch_block_t done) {
  [extensions uninstallExtension:extensionId];
  HostWaitUntil(
      5,
      ^BOOL {
        return [g_recorder has:[@"uninstall:" stringByAppendingString:extensionId]];
      },
      ^(BOOL satisfied) {
        HostExpect(satisfied, @"didUninstallExtension:");
        HostExpect(FindInfo([extensions listExtensions], extensionId) == nil,
                   @"uninstalled extension is no longer listed");
        Finish(done);
      });
}

static void CheckFailure(ArcBrowserContextExtensions* extensions,
                         NSString* extensionId, dispatch_block_t done) {
  __block BOOL called = NO;
  __block NSUInteger failResult = 0;
  [extensions
      installExtensionFromUnpackedPath:@"/nonexistent/arc-alive-extension"
                            completion:^(NSString* failedId, NSUInteger result) {
                              called = YES;
                              failResult = result;
                            }];
  HostWaitUntil(
      5,
      ^BOOL {
        return called && [g_recorder has:@"failUnpacked"];
      },
      ^(BOOL satisfied) {
        HostExpect(satisfied && failResult != 0,
                   @"bad unpacked path: nonzero result %lu and "
                   @"didFailLoadUnpacked:",
                   (unsigned long)failResult);
        __block BOOL webstoreCalled = NO;
        __block NSUInteger webstoreResult = 0;
        __block BOOL detailsZero = NO;
        [extensions installExtensionFromWebstoreWithDetails:@""
                                                 unattended:YES
                                                 completion:^(NSString* webstoreId,
                                                              NSUInteger result,
                                                              NSInteger detail1,
                                                              NSInteger detail2,
                                                              NSInteger detail3,
                                                              NSInteger detail4) {
                                                   webstoreCalled = YES;
                                                   webstoreResult = result;
                                                   detailsZero = detail1 == 0 &&
                                                                 detail2 == 0 &&
                                                                 detail3 == 0 &&
                                                                 detail4 == 0;
                                                 }];
        HostWaitUntil(
            5,
            ^BOOL {
              return webstoreCalled;
            },
            ^(BOOL webstoreDone) {
              HostExpect(webstoreDone && webstoreResult != 0 && detailsZero,
                         @"installExtensionFromWebstoreWithDetails: invalid id "
                         @"fails asynchronously with zero details (%lu)",
                         (unsigned long)webstoreResult);
              Uninstall(extensions, extensionId, done);
            });
      });
}

static void CheckEnableDisable(ArcBrowserContextExtensions* extensions,
                               NSString* extensionId, dispatch_block_t done) {
  [extensions disableExtension:extensionId];
  HostWaitUntil(
      5,
      ^BOOL {
        return [g_recorder has:[@"disable:" stringByAppendingString:extensionId]] &&
               FindAction(g_recorder.lastActions, extensionId) == nil;
      },
      ^(BOOL disabled) {
        HostExpect(disabled, @"didDisableExtension:");
        HostExpect(![extensions getExtensionInfo:extensionId].enabled,
                   @"info.enabled NO after disable");
        HostExpect(FindAction(g_recorder.lastActions, extensionId) == nil,
                   @"disabled extension leaves the toolbar");
        [extensions enableExtension:extensionId];
        HostWaitUntil(
            5,
            ^BOOL {
              return [g_recorder
                  has:[@"enable:" stringByAppendingString:extensionId]];
            },
            ^(BOOL enabled) {
              HostExpect(enabled, @"didEnableExtension:");
              HostExpect([extensions getExtensionInfo:extensionId].enabled,
                         @"info.enabled YES after enable");
              CheckFailure(extensions, extensionId, done);
            });
      });
}

// runtime-observations.md 18.2 (Q139): keys in a key popup window go to the
// main menu when the popup does not consume them; Cmd-C copies the popup's
// field and Cmd-W (Archive Tab) closes the popup window, after which the
// engine sends didCloseExtensionPopup:.
static void CheckPopupKeys(NSString* extensionId, dispatch_block_t next) {
  NSWindow* window = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(200, 200, 400, 300)
                styleMask:NSWindowStyleMaskTitled
                  backing:NSBackingStoreBuffered
                    defer:NO];
  window.releasedWhenClosed = NO;
  g_recorder.popupWindow = window;
  NSMutableArray<NSMenuItem*>* items =
      [NSMutableArray arrayWithArray:HostEditMenuItems()];
  [items addObject:HostKeyMenuItem(@"w", @selector(closeCurrentItem:),
                                   g_recorder)];
  NSMenu* oldMenu = HostInstallKeyMenu(items);
  dispatch_block_t finish = ^{
    NSApp.mainMenu = oldMenu;
    g_recorder.popupWindow = nil;
    [window orderOut:nil];
    next();
  };
  [g_recorder.popupEvents removeAllObjects];
  [g_browser executeExtensionAction:extensionId];
  HostWaitUntil(
      10,
      ^BOOL {
        return [g_recorder.popupEvents containsObject:@"resize 400x250"] &&
               window.isKeyWindow;
      },
      ^(BOOL shown) {
        ArcWebContents* popup = g_recorder.popupContents;
        if (!shown || !popup) {
          HostExpect(NO, @"popup keys: popup shown in a key window (key %d)",
                     window.isKeyWindow);
          finish();
          return;
        }
        HostClickView(window, popup.nativeView);
        HostEval(popup,
                 @"document.getElementById('f').focus();"
                 @"String(document.activeElement.id)",
                 ^(NSString* focused) {
          [NSPasteboard.generalPasteboard clearContents];
          HostPostKey(window, @"a", 0, NSEventModifierFlagCommand);
          HostPostKey(window, @"c", 8, NSEventModifierFlagCommand);
          HostWaitUntil(
              5,
              ^BOOL {
                return [[NSPasteboard.generalPasteboard
                    stringForType:NSPasteboardTypeString]
                    isEqualToString:@"popup"];
              },
              ^(BOOL copied) {
                HostExpect(copied, @"popup keys: Cmd-A, Cmd-C copy the popup's "
                                   @"field (focus %@)",
                           focused);
                NSUInteger before = g_recorder.popupEvents.count;
                HostPostKey(window, @"w", 13, NSEventModifierFlagCommand);
                HostWaitUntil(
                    5,
                    ^BOOL {
                      return [g_recorder.popupEvents.lastObject
                          isEqualToString:@"close"];
                    },
                    ^(BOOL closed) {
                      HostExpect(closed && !window.isVisible,
                                 @"popup keys: Cmd-W closes the popup window, "
                                 @"then didCloseExtensionPopup: (events %@)",
                                 [g_recorder.popupEvents
                                     subarrayWithRange:NSMakeRange(
                                                           before,
                                                           g_recorder.popupEvents
                                                                   .count -
                                                               before)]);
                      finish();
                    });
              });
        });
      });
}

// runtime-observations.md 10.19: didOpenExtensionPopup:, then
// didResizeExtensionPopup:size: with the auto-sized content size in points
// (again when it changes), then didCloseExtensionPopup:.
static void CheckPopup(NSString* extensionId, dispatch_block_t next) {
  [g_recorder.popupEvents removeAllObjects];
  [g_browser executeExtensionAction:extensionId];
  HostWaitUntil(
      10,
      ^BOOL {
        return [g_recorder.popupEvents containsObject:@"resize 400x250"];
      },
      ^(BOOL grown) {
        NSArray<NSString*>* events = [g_recorder.popupEvents copy];
        HostLog(@"popup events: %@", [events componentsJoinedByString:@", "]);
        HostExpect(events.count >= 2 && [events[0] isEqualToString:@"open"] &&
                       [events[1] hasPrefix:@"resize "],
                   @"popup: didOpenExtensionPopup: then "
                   @"didResizeExtensionPopup:size:");
        HostExpect([events containsObject:@"resize 320x180"],
                   @"popup: first resize is the content size 320x180");
        HostExpect(grown, @"popup: resized again to 400x250 when the content "
                          @"grew");
        ArcWebContents* popup = g_recorder.popupContents;
        HostExpect([popup.url.scheme isEqualToString:@"chrome-extension"],
                   @"popup web contents shows popup.html (%@)", popup.url);
        [g_browser executeExtensionAction:extensionId];
        HostWaitUntil(
            5,
            ^BOOL {
              return [g_recorder.popupEvents.lastObject isEqualToString:@"close"];
            },
            ^(BOOL closed) {
              NSUInteger closes = 0;
              for (NSString* event in g_recorder.popupEvents) {
                closes += [event isEqualToString:@"close"];
              }
              HostExpect(closed && closes == 1,
                         @"popup: executing the action again closes it with "
                         @"one didCloseExtensionPopup:");
              // Integration report 005, finding 2: Esc closes the popup.
              [g_recorder.popupEvents removeAllObjects];
              [g_browser executeExtensionAction:extensionId];
              HostWaitUntil(
                  10,
                  ^BOOL {
                    return g_recorder.popupContents.isReadyToDisplay ||
                           [g_recorder.popupEvents containsObject:@"resize 400x250"];
                  },
                  ^(BOOL opened) {
                    ArcWebContents* again = g_recorder.popupContents;
                    [again sendKeyEvent:[[ArcKeyEventData alloc]
                                            initWithEventType:0
                                                      domCode:@"Escape"
                                                          key:@"Escape"
                                        windowsVirtualKeyCode:0x1B]
                                 treeId:nil];
                    HostWaitUntil(
                        5,
                        ^BOOL {
                          return [g_recorder.popupEvents.lastObject
                              isEqualToString:@"close"];
                        },
                        ^(BOOL escClosed) {
                          HostExpect(opened && escClosed,
                                     @"popup: Esc in the popup closes it with "
                                     @"didCloseExtensionPopup:");
                          CheckPopupKeys(extensionId, next);
                        });
                  });
            });
      });
}

// runtime-observations.md 10.19: the engine shows a native menu itself and
// returns nothing.
static void CheckContextMenu(NSString* extensionId, dispatch_block_t next) {
  __block NSArray<NSString*>* titles = nil;
  id observer = [NSNotificationCenter.defaultCenter
      addObserverForName:NSMenuDidBeginTrackingNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification* note) {
                NSMenu* menu = note.object;
                if (titles || menu == NSApp.mainMenu) {
                  return;
                }
                NSMutableArray<NSString*>* list = [NSMutableArray array];
                for (NSMenuItem* item in menu.itemArray) {
                  [list addObject:item.isSeparatorItem ? @"-" : item.title];
                }
                titles = list;
                [menu performSelector:@selector(cancelTracking)
                           withObject:nil
                           afterDelay:0.3
                              inModes:@[
                                NSEventTrackingRunLoopMode,
                                NSDefaultRunLoopMode, NSModalPanelRunLoopMode
                              ]];
              }];
  [g_browser showExtensionContextMenu:extensionId];
  [NSNotificationCenter.defaultCenter removeObserver:observer];
  HostLog(@"extension context menu: %@", [titles componentsJoinedByString:@" | "]);
  HostExpect([titles.firstObject isEqualToString:@"Probe"],
             @"context menu: first item is the extension name");
  HostExpect([titles containsObject:@"Pin"] &&
                 [titles containsObject:@"Manage Extension"],
             @"context menu: Pin and Manage Extension items");
  next();
}

static void CheckToolbar(ArcBrowserContextExtensions* extensions,
                         NSString* extensionId, dispatch_block_t done) {
  HostWaitUntil(
      5,
      ^BOOL {
        return FindAction(g_recorder.lastActions, extensionId) != nil;
      },
      ^(BOOL satisfied) {
        HostExpect(satisfied, @"browser:didUpdateExtensionToolbarActions: "
                              @"lists the new action");
        ArcExtensionToolbarAction* action =
            FindAction(g_recorder.lastActions, extensionId);
        HostLog(@"toolbar action: \"%@\" tooltip \"%@\" enabled %d pinned %@",
                action.accessibleName, action.tooltipText, action.enabled,
                action.pinnedPosition);
        HostExpect([action.accessibleName hasPrefix:@"Probe"] &&
                       [action.tooltipText hasPrefix:@"Probe"],
                   @"action name and tooltip start with the title");
        HostExpect(action.icon != nil, @"action icon");
        HostExpect(action.pinnedPosition == nil, @"new action is not pinned");
        [g_browser pinExtension:extensionId];
        HostWaitUntil(
            5,
            ^BOOL {
              return [[extensions getPinnedExtensionOrder]
                         containsObject:extensionId] &&
                     FindAction(g_recorder.lastActions, extensionId)
                         .pinnedPosition != nil;
            },
            ^(BOOL pinned) {
              HostExpect(pinned, @"pinExtension: pins (order and "
                                 @"pinnedPosition)");
              [g_browser moveExtension:extensionId targetIndex:0];
              [g_browser unpinExtension:extensionId];
              HostExpect(![[extensions getPinnedExtensionOrder]
                             containsObject:extensionId],
                         @"unpinExtension: unpins");
              CheckPopup(extensionId, ^{
                CheckContextMenu(extensionId, ^{
                  CheckEnableDisable(extensions, extensionId, done);
                });
              });
            });
      });
}

static void CheckInstalled(ArcBrowserContextExtensions* extensions,
                           NSString* extensionId, dispatch_block_t done) {
  HostExpect([g_recorder has:[@"install:" stringByAppendingString:extensionId]],
             @"didInstallExtension:");
  ArcExtensionInfo* info = FindInfo([extensions listExtensions], extensionId);
  HostExpect(info != nil, @"listExtensions contains the new extension");
  NSString* url = [NSString stringWithFormat:@"chrome-extension://%@/", extensionId];
  HostExpect([info.name isEqualToString:@"Probe"] &&
                 [info.version isEqualToString:@"1.0"] &&
                 [info.description isEqualToString:@"arc-alive test extension"],
             @"info name/version/description");
  HostExpect([info.url.absoluteString isEqualToString:url], @"info url %@",
             info.url);
  HostExpect(info.enabled && info.hasAction && !info.fromWebstore,
             @"info enabled, hasAction, not from webstore");
  HostExpect(info.icon != nil, @"info icon");
  HostExpect([info.permissions containsObject:@"storage"],
             @"info permissions %@", info.permissions);
  HostExpect([[extensions getExtensionInfo:extensionId].id
                 isEqualToString:extensionId],
             @"getExtensionInfo:");
  CheckToolbar(extensions, extensionId, done);
}

// Integration report 001, finding 10: --load-extension=tests/host/loadext.
static void CheckCommandLineExtension(HostDelegate* host,
                                      ArcBrowserContextExtensions* extensions) {
  ArcExtensionInfo* loaded = nil;
  for (ArcExtensionInfo* info in [extensions listExtensions]) {
    if ([info.name isEqualToString:@"Probe Extension"]) {
      loaded = info;
    }
  }
  HostExpect(loaded != nil && loaded.id.length == 32 && loaded.enabled &&
                 loaded.hasAction && !loaded.fromWebstore &&
                 [loaded.version isEqualToString:@"1.0"] && loaded.icon != nil &&
                 loaded.permissions.count > 0 &&
                 [loaded.url.absoluteString
                     isEqualToString:[NSString stringWithFormat:
                                                   @"chrome-extension://%@/",
                                                   loaded.id]],
             @"--load-extension: listExtensions has \"Probe Extension\" (%@)",
             loaded.id);
  HostExpect([host.webContents.title isEqualToString:@"probe content script ran"],
             @"--load-extension: content script ran on the first page (title "
             @"\"%@\")",
             host.webContents.title);
}

HOST_SCENARIO(extensions) {
  g_recorder = [[ExtensionsRecorder alloc] init];
  g_recorder.hostView = host.window.contentView;
  g_browser = [host.application createBrowser:host.context
                                 withDelegate:nil
                                    forWindow:NSUUID.UUID.UUIDString];
  [g_browser setDelegate:g_recorder];
  ArcWebContents* tab =
      [g_browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [tab.navigationController load:[NSURL URLWithString:@"https://example.com"]
                 initiatorOrigin:nil];
  ArcBrowserContextExtensions* extensions = host.context.extensions;
  [extensions setDelegate:g_recorder];
  [extensions listExtensions];
  if (HostOption(@"load-extension", nil)) {
    HostWaitUntil(
        5,
        ^BOOL {
          return g_recorder.lastActions.count > 0 && g_recorder.lastAction != nil;
        },
        ^(BOOL announced) {
          ArcExtensionToolbarAction* action = g_recorder.lastAction;
          HostExpect(announced && action.id.length == 32 && action.icon != nil &&
                         [action.accessibleName hasPrefix:@"Probe Extension"] &&
                         action.pinnedPosition == nil,
                     @"--load-extension: didUpdateExtensionToolbarAction(s): "
                     @"after listExtensions (\"%@\")",
                     action.tooltipText);
        });
  }
  HostWaitUntil(
      10,
      ^BOOL {
        return extensions.isExtensionSystemReady && g_recorder.ready;
      },
      ^(BOOL ready) {
        HostExpect(ready, @"isExtensionSystemReady and "
                          @"browserContextDidExtensionSystemReady:");
        if (HostOption(@"load-extension", nil)) {
          CheckCommandLineExtension(host, extensions);
        }
        NSString* dir = WriteTestExtension();
        g_hostBrowser = host.browser;
        g_hostBrowserDelegate = (id<ArcBrowserDelegate>)host;
        [g_hostBrowser setDelegate:g_recorder];
        __block NSString* installedId = nil;
        __block NSUInteger installResult = NSUIntegerMax;
        __block BOOL returned = NO;
        __block BOOL async = YES;
        [extensions installExtensionFromUnpackedPath:dir
                                          completion:^(NSString* extensionId,
                                                       NSUInteger result) {
                                            async = returned;
                                            installedId = extensionId;
                                            installResult = result;
                                          }];
        returned = YES;
        HostWaitUntil(
            10,
            ^BOOL {
              return installedId != nil;
            },
            ^(BOOL installed) {
              HostExpect(installed && async && installResult == 0 &&
                             installedId.length == 32,
                         @"installExtensionFromUnpackedPath: -> %@ result %lu",
                         installedId, (unsigned long)installResult);
              if (!installedId.length) {
                Finish(done);
                return;
              }
              CheckInstalled(extensions, installedId, done);
            });
      });
}
