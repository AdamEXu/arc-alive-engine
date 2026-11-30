// Integration report 029: a contents restored with
// restoreWebContentsWithSessionId: loads its entry at once, whatever its
// visibility and freezing votes, without a later visibility change.

#import "host.h"

@interface RestoreLoadTab : NSObject
@property(nonatomic) NSInteger closedId;
@end

@implementation RestoreLoadTab
- (void)webContents:(ArcWebContents*)webContents
    didCloseWithSessionID:(ArcSessionID*)sessionID {
  _closedId = sessionID.identifier;
}
@end

typedef void (^RestoreHook)(ArcWebContents* restored);

@interface RestoreLoadDelegate : NSObject
@property(nonatomic, strong) ArcWebContents* restored;
@property(nonatomic, copy) RestoreHook hook;
@property(nonatomic) BOOL sawLoading;
@end

@implementation RestoreLoadDelegate
- (void)browser:(ArcBrowser*)browser
    didRestoreWebContents:(ArcWebContents*)restoreWebContents
            withSessionId:(ArcSessionID*)sessionId {
  _restored = restoreWebContents;
  _sawLoading = restoreWebContents.isLoading;
  if (_hook) {
    _hook(restoreWebContents);
  }
}
- (void)browser:(ArcBrowser*)browser
    didCreateNewWebContents:(ArcWebContents*)createNewWebContents
                   isActive:(BOOL)active {
}
@end

typedef struct {
  __unsafe_unretained NSString* name;
  BOOL visibilityBeforeAttach;
  BOOL freezeVote;
  BOOL attach;
} RestoreCase;

static NSMutableArray* g_restoreVotes;

static void RunRestoreCase(HostDelegate* host, ArcBrowser* browser,
                           RestoreLoadDelegate* delegate, RestoreCase c,
                           dispatch_block_t next) {
  NSString* name = c.name;
  ArcWebContents* tab =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  RestoreLoadTab* recorder = [[RestoreLoadTab alloc] init];
  [tab setUIDelegate:(id<ArcWebContentsUIDelegate>)recorder];
  NSURL* url = [NSURL URLWithString:HostOption(@"host-url", @"https://example.com")];
  [tab.navigationController load:url initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return tab.url != nil && !tab.isLoading && tab.title.length > 0;
      },
      ^(BOOL loaded) {
        NSString* closedTitle = [tab.title copy];
        [tab close];
        HostWaitUntil(
            5,
            ^BOOL {
              return recorder.closedId != 0;
            },
            ^(BOOL closed) {
              HostExpect(loaded && closed, @"%@: a loaded tab closes with a restore id",
                         name);
              delegate.restored = nil;
              delegate.hook = ^(ArcWebContents* restored) {
                if (c.freezeVote) {
                  [g_restoreVotes addObject:[restored emitFreezingVote:0]];
                }
                if (c.visibilityBeforeAttach) {
                  restored.visibility = 2;
                }
                if (c.attach) {
                  NSView* view = restored.nativeView;
                  view.frame = host.window.contentView.bounds;
                  [host.window.contentView addSubview:view];
                }
              };
              [browser restoreWebContentsWithSessionId:
                           [[ArcSessionID alloc] initWithID:recorder.closedId]];
              __block BOOL sawLoading = NO;
              HostWaitUntil(
                  20,
                  ^BOOL {
                    ArcWebContents* restored = delegate.restored;
                    sawLoading |= restored.isLoading || delegate.sawLoading;
                    return restored && !restored.isLoading &&
                           [restored.title isEqualToString:closedTitle] &&
                           (!c.attach || restored.isReadyToDisplay);
                  },
                  ^(BOOL done) {
                    ArcWebContents* restored = delegate.restored;
                    HostExpect(restored != nil && sawLoading,
                               @"%@: the restored contents starts loading (isLoading 1)",
                               name);
                    HostExpect(done,
                               @"%@: the restored contents commits its entry%@ with no "
                               @"further calls (title %@, loading %d, ready %d, "
                               @"visibility %ld)",
                               name, c.attach ? @" and is ready to display" : @"",
                               restored.title, restored.isLoading,
                               restored.isReadyToDisplay, (long)restored.visibility);
                    if (c.attach) {
                      HostEval(restored, @"String(document.readyState)",
                               ^(NSString* state) {
                                 HostExpect([state isEqualToString:@"complete"],
                                            @"%@: the restored page runs script (%@)",
                                            name, state);
                                 [restored.nativeView removeFromSuperview];
                                 [g_restoreVotes removeAllObjects];
                                 [restored close];
                                 next();
                               });
                      return;
                    }
                    [g_restoreVotes removeAllObjects];
                    [restored close];
                    next();
                  });
            });
      });
}

static void RunRestoreCases(HostDelegate* host, ArcBrowser* browser,
                            RestoreLoadDelegate* delegate,
                            NSArray<NSValue*>* cases, NSUInteger index,
                            dispatch_block_t done) {
  if (index >= cases.count) {
    done();
    return;
  }
  RestoreCase c;
  [cases[index] getValue:&c];
  RunRestoreCase(host, browser, delegate, c, ^{
    RunRestoreCases(host, browser, delegate, cases, index + 1, done);
  });
}

HOST_SCENARIO(restore_load) {
  g_restoreVotes = [NSMutableArray array];
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  RestoreLoadDelegate* delegate = [[RestoreLoadDelegate alloc] init];
  [browser setDelegate:(id<ArcBrowserDelegate>)delegate];
  HostLog(@"restore_load: window visible %d, occlusion visible %d", host.window.isVisible,
          (host.window.occlusionState & NSWindowOcclusionStateVisible) != 0);
  RestoreCase cases[] = {
      {@"visibility 2 then attach", YES, NO, YES},
      {@"attach, no visibility change", NO, NO, YES},
      {@"freezing vote 0, visibility 2, attach", YES, YES, YES},
      {@"freezing vote 0, attach", NO, YES, YES},
      {@"freezing vote 0, not attached", NO, YES, NO},
      {@"not attached", NO, NO, NO},
  };
  NSMutableArray<NSValue*>* list = [NSMutableArray array];
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
    [list addObject:[NSValue valueWithBytes:&cases[i] objCType:@encode(RestoreCase)]];
  }
  RunRestoreCases(host, browser, delegate, list, 0, ^{
    [browser tryToCloseSkipBeforeUnloadHandlers:YES
                                       callback:^(NSInteger r) {
                                         done();
                                       }];
  });
}
