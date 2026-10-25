// Integration report 002, finding 1: the app answers every
// browser:didUpdateExtensionToolbarActions: by listing extensions and reading
// every property; that must not lead to another update. Stock sends the
// update once at startup and then only on real changes, and
// didUpdateExtensionToolbarAction: about once per page load per action. Runs
// with the --load-extension test extension (group "extensions,toolbar_idle")
// and without any (group "toolbar_idle").

#import "host.h"

@interface ToolbarIdleRecorder : NSObject
@property(nonatomic, weak) ArcBrowserContext* context;
@property(nonatomic) NSUInteger listUpdates;
@property(nonatomic) NSUInteger actionUpdates;
@property(nonatomic) NSUInteger actionCount;
@end

@implementation ToolbarIdleRecorder

// Reads what the app reads (report 002): every extension and toolbar action
// property, including icons, and the search engines' URLs.
- (void)readEverything:(NSArray*)actions {
  NSUInteger touched = 0;
  ArcBrowserContextExtensions* extensions = _context.extensions;
  for (ArcExtensionInfo* info in [extensions listExtensions]) {
    touched += info.name.length + info.id.length + info.description.length +
               info.url.absoluteString.length + info.permissions.count +
               (info.icon != nil) + (NSUInteger)info.rating + info.numRatings +
               info.enabled + info.hasAction + info.version.length +
               info.omniboxKeyword.length + info.fromWebstore;
  }
  for (ArcExtensionToolbarAction* action in actions) {
    touched += action.id.length + action.accessibleName.length +
               action.tooltipText.length + (action.icon.size.width > 0) +
               action.enabled + action.pinnedPosition.integerValue;
  }
  for (ArcSearchEngine* engine in [_context.preferences getSearchEngines]) {
    touched += engine.url.length;
  }
  (void)touched;
}

- (void)browser:(ArcBrowser*)browser
    didUpdateExtensionToolbarActions:(NSArray*)extensionToolbarActions {
  _listUpdates++;
  _actionCount = extensionToolbarActions.count;
  [self readEverything:extensionToolbarActions];
}

- (void)browser:(ArcBrowser*)browser
    didUpdateExtensionToolbarAction:(ArcExtensionToolbarAction*)action {
  _actionUpdates++;
  [self readEverything:@[ action ]];
}

@end

static ToolbarIdleRecorder* g_toolbarRecorder;
static ArcBrowser* g_toolbarBrowser;
static ArcWebContents* g_toolbarTab;

static void LoadAndWait(NSString* url, void (^next)(BOOL)) {
  [g_toolbarTab.navigationController load:[NSURL URLWithString:url]
                          initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return [g_toolbarTab.url.absoluteString isEqualToString:url] &&
               !g_toolbarTab.isLoading;
      },
      next);
}

HOST_SCENARIO(toolbar_idle) {
  BOOL withExtension = HostOption(@"load-extension", nil) != nil;
  g_toolbarRecorder = [[ToolbarIdleRecorder alloc] init];
  g_toolbarRecorder.context = host.context;
  g_toolbarBrowser = [host.application createBrowser:host.context
                                         withDelegate:nil
                                            forWindow:NSUUID.UUID.UUIDString];
  [g_toolbarBrowser
      setDelegate:(id<ArcBrowserDelegate>)g_toolbarRecorder];
  g_toolbarTab = [g_toolbarBrowser
      createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [host.context.extensions listExtensions];
  LoadAndWait(@"https://example.com/?toolbar-idle-1", ^(BOOL loaded) {
    HostExpect(loaded, @"toolbar_idle: first page loaded");
    // Settle the startup announcement and the first load.
    HostAfter(2.0, ^{
      NSUInteger listBefore = g_toolbarRecorder.listUpdates;
      NSUInteger actionsBefore = g_toolbarRecorder.actionUpdates;
      HostLog(@"toolbar_idle (%@ extension): %lu list update(s), %lu action "
              @"update(s), %lu action(s) before idling",
              withExtension ? @"with" : @"no",
              (unsigned long)listBefore, (unsigned long)actionsBefore,
              (unsigned long)g_toolbarRecorder.actionCount);
      HostExpect(listBefore >= 1 && listBefore <= 3,
                 @"toolbar_idle: the toolbar is announced once, not in a loop "
                 @"(%lu)",
                 (unsigned long)listBefore);
      HostExpect(!withExtension || g_toolbarRecorder.actionCount > 0,
                 @"toolbar_idle: the test extension's action is listed");
      HostAfter(5.0, ^{
        NSUInteger idleList = g_toolbarRecorder.listUpdates - listBefore;
        NSUInteger idleActions = g_toolbarRecorder.actionUpdates - actionsBefore;
        HostExpect(idleList == 0 && idleActions == 0,
                   @"toolbar_idle: no updates in 5 s idle while the delegate "
                   @"lists and reads everything (%lu list, %lu action)",
                   (unsigned long)idleList, (unsigned long)idleActions);
        NSUInteger listBeforeLoad = g_toolbarRecorder.listUpdates;
        NSUInteger actionsBeforeLoad = g_toolbarRecorder.actionUpdates;
        LoadAndWait(@"https://example.com/?toolbar-idle-2", ^(BOOL second) {
          HostAfter(2.0, ^{
            NSUInteger loadList = g_toolbarRecorder.listUpdates - listBeforeLoad;
            NSUInteger loadActions =
                g_toolbarRecorder.actionUpdates - actionsBeforeLoad;
            NSUInteger actions = MAX(g_toolbarRecorder.actionCount, 1u);
            HostLog(@"toolbar_idle: page load gave %lu list and %lu action "
                    @"update(s) for %lu action(s)",
                    (unsigned long)loadList, (unsigned long)loadActions,
                    (unsigned long)g_toolbarRecorder.actionCount);
            HostExpect(second && loadList <= 1 && loadActions <= 2 * actions,
                       @"toolbar_idle: a page load sends at most one list "
                       @"update and about one action update per action");
            [g_toolbarBrowser tryToCloseSkipBeforeUnloadHandlers:NO
                                                        callback:^(NSInteger r) {
                                                          g_toolbarBrowser = nil;
                                                          g_toolbarTab = nil;
                                                          done();
                                                        }];
          });
        });
      });
    });
  });
}
