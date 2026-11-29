// Integration report 023: loads to a site must commit, or fail visibly, while
// hidden tabs of that site hold paused media downloads on the shared HTTP/2 or
// HTTP/3 connection, and a load ended by a connection teardown must show
// Chromium's error page. Uses flow_server (tests/host/flow_server), started
// with the certificate run.sh generated.

#import "host.h"

static const int kFlowH2Port = 19443;
static const int kFlowH3Port = 19444;
static const int kFlowStatsPort = 19445;
static const int kFlowTabs = 3;
static const NSTimeInterval kFlowLoadLimit = 10;
static const NSTimeInterval kFlowHiddenLoadLimit = 20;
static const NSTimeInterval kFlowLoadWait = 40;

@interface FlowTabRecorder : NSObject
@property(nonatomic) NSInteger closedId;
@end

@implementation FlowTabRecorder
- (void)webContents:(ArcWebContents*)webContents
    didCloseWithSessionID:(ArcSessionID*)sessionID {
  _closedId = sessionID.identifier;
}
@end

@interface FlowBrowserDelegate : NSObject
@property(nonatomic, strong) ArcWebContents* restored;
@end

@implementation FlowBrowserDelegate
- (void)browser:(ArcBrowser*)browser
    didRestoreWebContents:(ArcWebContents*)restoreWebContents
            withSessionId:(ArcSessionID*)sessionId {
  _restored = restoreWebContents;
}
- (void)browser:(ArcBrowser*)browser
    didCreateNewWebContents:(ArcWebContents*)createNewWebContents
                   isActive:(BOOL)active {
}
- (void)sidePanelWillUnhide:(ArcBrowserSidePanel*)sidePanel {
}
@end

typedef void (^FlowStep)(dispatch_block_t next);

static void FlowRunSteps(NSArray<FlowStep>* steps, NSUInteger index,
                         dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    FlowRunSteps(steps, index + 1, done);
  });
}

static NSString* FlowStats(void) {
  NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:
                                        @"http://127.0.0.1:%d/stats", kFlowStatsPort]];
  NSString* stats = [NSString stringWithContentsOfURL:url
                                             encoding:NSUTF8StringEncoding
                                                error:nil];
  return [stats stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
             ?: @"?";
}

// Without a freezing vote, Chromium's own release of hidden paused media
// (pause when hidden, suspend after the idle timeout) bounds the wait.
static void FlowExpectLoad(ArcWebContents* tab, NSString* title, NSString* what,
                           NSTimeInterval limit, dispatch_block_t next) {
  NSDate* start = [NSDate date];
  HostWaitUntil(
      kFlowLoadWait,
      ^BOOL {
        return [tab.title isEqualToString:title] && !tab.isLoading;
      },
      ^(BOOL loaded) {
        NSTimeInterval elapsed = -start.timeIntervalSinceNow;
        HostExpect(loaded && elapsed <= limit,
                   @"shared_connection %@ commits within %.0f s (%@ after %.1f s, "
                   @"loading %d, progress %.2f, ready %d, server %@)",
                   what, limit, loaded ? @"loaded" : @"not loaded", elapsed,
                   tab.isLoading, tab.loadProgress, tab.isReadyToDisplay, FlowStats());
        next();
      });
}

static void FlowRunMode(HostDelegate* host, NSString* mode, dispatch_block_t done) {
  BOOL h3 = [mode hasPrefix:@"h3"];
  BOOL freeze = [mode hasSuffix:@"frozen"];
  NSString* tabPage = [mode containsString:@"slow"] ? @"slowtab" : @"tab";
  NSTimeInterval limit = freeze ? kFlowLoadLimit : kFlowHiddenLoadLimit;
  NSString* origin =
      h3 ? [NSString stringWithFormat:@"https://flow3.test:%d", kFlowH3Port]
         : [NSString stringWithFormat:@"https://flow.test:%d", kFlowH2Port];
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  [browser setWindow:host.window];
  FlowBrowserDelegate* delegate = [[FlowBrowserDelegate alloc] init];
  [browser setDelegate:(id<ArcBrowserDelegate>)delegate];
  NSView* content = host.window.contentView;
  NSMutableArray<ArcWebContents*>* tabs = [NSMutableArray array];
  NSMutableArray<ArcFreezingVoteToken*>* votes = [NSMutableArray array];
  FlowTabRecorder* recorder = [[FlowTabRecorder alloc] init];
  static int docNumber = 0;
  int doc = ++docNumber;
  NSString* docTitle = [NSString stringWithFormat:@"flow doc %d", doc];
  NSURL* docURL =
      [NSURL URLWithString:[NSString stringWithFormat:@"%@/doc%d.html", origin, doc]];
  __block ArcWebContents* docTab = nil;
  NSString* (^name)(NSString*) = ^NSString*(NSString* what) {
    return [NSString stringWithFormat:@"%@: %@", mode, what];
  };

  NSArray<FlowStep>* steps = @[
    ^(dispatch_block_t next) {
      CGFloat width = NSWidth(content.bounds) / kFlowTabs;
      for (int n = 1; n <= kFlowTabs; n++) {
        ArcWebContents* tab =
            [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
        tab.nativeView.frame =
            NSMakeRect((n - 1) * width, 0, width, NSHeight(content.bounds));
        [content addSubview:tab.nativeView];
        [tab.navigationController
                       load:[NSURL URLWithString:[NSString stringWithFormat:
                                                      @"%@/%@%d.html", origin,
                                                      tabPage, n]]
            initiatorOrigin:nil];
        [tabs addObject:tab];
      }
      HostWaitUntil(
          20,
          ^BOOL {
            for (ArcWebContents* tab in tabs) {
              if (![tab.title hasPrefix:@"flow tab"] || tab.isLoading) {
                return NO;
              }
            }
            return YES;
          },
          ^(BOOL loaded) {
            HostExpect(loaded, @"shared_connection %@ video tabs load", mode);
            next();
          });
    },
    ^(dispatch_block_t next) {
      NSString* playing =
          @"[...document.querySelectorAll('video')].every(v => !v.paused && "
          @"v.readyState >= 3) ? 'yes' : 'no'";
      __block NSUInteger waiting = tabs.count;
      __block BOOL allPlaying = YES;
      for (ArcWebContents* tab in tabs) {
        HostWaitForScript(tab, playing, @"yes", 20, ^(NSString* last) {
          allPlaying &= [last isEqualToString:@"yes"];
          if (--waiting == 0) {
            HostExpect(allPlaying, @"shared_connection %@ videos play while visible",
                       mode);
            HostAfter(4, next);
          }
        });
      }
    },
    ^(dispatch_block_t next) {
      HostLog(@"shared_connection %@: before hiding, server %@", mode, FlowStats());
      for (ArcWebContents* tab in tabs) {
        [tab.nativeView removeFromSuperview];
        if (freeze) {
          [votes addObject:[tab emitFreezingVote:0]];
        }
      }
      HostAfter(3, ^{
        HostLog(@"shared_connection %@: tabs hidden 3 s, server %@", mode, FlowStats());
        next();
      });
    },
    ^(dispatch_block_t next) {
      docTab = [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
      [docTab setUIDelegate:(id<ArcWebContentsUIDelegate>)recorder];
      docTab.nativeView.frame = content.bounds;
      [content addSubview:docTab.nativeView];
      [docTab.navigationController load:docURL initiatorOrigin:nil];
      FlowExpectLoad(docTab, docTitle, name(@"new tab load"), limit, next);
    },
    ^(dispatch_block_t next) {
      [docTab close];
      HostWaitUntil(
          5,
          ^BOOL {
            return recorder.closedId > 0;
          },
          ^(BOOL closed) {
            HostExpect(closed, @"shared_connection %@ document tab closes", mode);
            if (!closed) {
              next();
              return;
            }
            [browser restoreWebContentsWithSessionId:
                         [[ArcSessionID alloc] initWithID:recorder.closedId]];
            HostWaitUntil(
                5,
                ^BOOL {
                  return delegate.restored != nil;
                },
                ^(BOOL restored) {
                  HostExpect(restored, @"shared_connection %@ document tab restores",
                             mode);
                  if (!restored) {
                    next();
                    return;
                  }
                  docTab = delegate.restored;
                  docTab.nativeView.frame = content.bounds;
                  [content addSubview:docTab.nativeView];
                  FlowExpectLoad(docTab, docTitle, name(@"restored tab load"), limit,
                                 next);
                });
          });
    },
    ^(dispatch_block_t next) {
      [docTab.nativeView removeFromSuperview];
      for (ArcFreezingVoteToken* vote in votes) {
        [vote clearVote];
      }
      ArcWebContents* shown = tabs.firstObject;
      shown.nativeView.frame = content.bounds;
      [content addSubview:shown.nativeView];
      NSString* times = @"JSON.stringify([...document.querySelectorAll('video')]"
                        @".map(v => v.currentTime))";
      HostAfter(1, ^{
        HostEval(shown, @"document.querySelectorAll('video').forEach(v => v.play()); 'ok'",
                 ^(NSString* played) {
        HostEval(shown, times, ^(NSString* before) {
          HostAfter(4, ^{
            HostEval(shown, times, ^(NSString* after) {
              NSArray* a = [NSJSONSerialization
                  JSONObjectWithData:[before dataUsingEncoding:NSUTF8StringEncoding] ?: NSData.data
                             options:0
                               error:nil];
              NSArray* b = [NSJSONSerialization
                  JSONObjectWithData:[after dataUsingEncoding:NSUTF8StringEncoding] ?: NSData.data
                             options:0
                               error:nil];
              BOOL advanced = a.count > 0 && a.count == b.count;
              for (NSUInteger i = 0; advanced && i < a.count; i++) {
                advanced = [b[i] doubleValue] > [a[i] doubleValue];
              }
              HostExpect(advanced,
                         @"shared_connection %@: videos of a tab shown again play on "
                         @"(%@ -> %@)",
                         mode, before, after);
              [shown.nativeView removeFromSuperview];
              next();
            });
          });
        });
        });
      });
    },
    ^(dispatch_block_t next) {
      [docTab close];
      for (ArcWebContents* tab in tabs) {
        [tab close];
      }
      [browser tryToCloseSkipBeforeUnloadHandlers:YES
                                         callback:^(NSInteger result) {
                                         }];
      HostAfter(3, next);
    },
  ];
  FlowRunSteps(steps, 0, done);
}

static void FlowRunTeardown(HostDelegate* host, dispatch_block_t done) {
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  [browser setWindow:host.window];
  NSView* content = host.window.contentView;
  ArcWebContents* tab =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  ArcWebContents* internals =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  tab.nativeView.frame = content.bounds;
  [content addSubview:tab.nativeView];
  NSString* hang = [NSString stringWithFormat:@"https://flow.test:%d/hang.html", kFlowH2Port];
  __block int flushes = 0;

  NSArray<FlowStep>* steps = @[
    ^(dispatch_block_t next) {
      [tab.navigationController load:[NSURL URLWithString:hang] initiatorOrigin:nil];
      [internals.navigationController
                     load:[NSURL URLWithString:@"chrome://net-internals/#sockets"]
          initiatorOrigin:nil];
      HostWaitUntil(
          10,
          ^BOOL {
            return !internals.isLoading && internals.url != nil;
          },
          ^(BOOL loaded) {
            HostAfter(1.5, ^{
              HostExpect(tab.isLoading && !tab.isReadyToDisplay,
                         @"shared_connection teardown: the unanswered load is "
                         @"pending (loading %d)",
                         tab.isLoading);
              next();
            });
          });
    },
    ^(dispatch_block_t next) {
      __block void (^flush)(void);
      __block __weak void (^weakFlush)(void);
      flush = ^{
        flushes++;
        HostEval(internals,
                 @"document.getElementById('sockets-view-flush-button').click(); 'ok'",
                 ^(NSString* result) {
                   HostLog(@"shared_connection teardown: flush %d -> %@", flushes,
                           result);
                   HostWaitUntil(
                       4,
                       ^BOOL {
                         return !tab.isLoading;
                       },
                       ^(BOOL ended) {
                         void (^again)(void) = weakFlush;
                         if (!ended && flushes < 3 && again) {
                           again();
                           return;
                         }
                         flush = nil;
                         HostExpect(ended,
                                    @"shared_connection teardown: Flush socket pools "
                                    @"ends the load (after %d flush(es))",
                                    flushes);
                         next();
                       });
                 });
      };
      weakFlush = flush;
      flush();
    },
    ^(dispatch_block_t next) {
      HostAfter(1, ^{
        HostEval(tab,
                 @"document.getElementById('main-frame-error') ? 'error page' : "
                 @"('no error page: ' + document.title)",
                 ^(NSString* result) {
                   HostExpect([result isEqualToString:@"error page"],
                              @"shared_connection teardown: the ended load shows "
                              @"Chromium's error page (%@, url %@, ready %d)",
                              result, tab.url, tab.isReadyToDisplay);
                   next();
                 });
      });
    },
    ^(dispatch_block_t next) {
      [tab.nativeView removeFromSuperview];
      [tab close];
      [internals close];
      [browser tryToCloseSkipBeforeUnloadHandlers:YES
                                         callback:^(NSInteger result) {
                                         }];
      HostAfter(2, next);
    },
  ];
  FlowRunSteps(steps, 0, done);
}

static NSTask* g_flowServer;

HOST_SCENARIO(shared_connection) {
  NSString* dir = HostOption(@"host-flow-dir", nil);
  NSString* flow = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"flow"];
  HostExpect(dir.length > 0, @"shared_connection runs with --host-flow-dir");
  [NSFileManager.defaultManager removeItemAtPath:[dir stringByAppendingPathComponent:@"ready"]
                                           error:nil];
  NSTask* server = [[NSTask alloc] init];
  server.executableURL =
      [NSURL fileURLWithPath:[flow stringByAppendingPathComponent:@"flow_server"]];
  server.arguments = @[
    @"-dir", dir, @"-video", [flow stringByAppendingPathComponent:@"flow_video.webm"],
    @"-h2port", [NSString stringWithFormat:@"%d", kFlowH2Port], @"-h3port",
    [NSString stringWithFormat:@"%d", kFlowH3Port], @"-statsport",
    [NSString stringWithFormat:@"%d", kFlowStatsPort], @"-quic",
    [flow stringByAppendingPathComponent:@"quic_server"], @"-tabs",
    [NSString stringWithFormat:@"%d", kFlowTabs]
  ];
  server.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  server.standardError = [NSFileHandle fileHandleWithNullDevice];
  NSError* launchError = nil;
  HostExpect([server launchAndReturnError:&launchError], @"flow_server starts (%@)",
             launchError);
  g_flowServer = server;
  host.webContents.nativeView.hidden = YES;
  host.window.level = NSFloatingWindowLevel;
  [host.window orderFrontRegardless];

  // No h3-hidden by default: quic_server answers without Range support, and
  // Chromium keeps a non-resumable media download deferred while hidden.
  NSArray<NSString*>* modes = [HostOption(@"host-flow-modes",
                                          @"h2-frozen,h2-slow-frozen,h3-frozen,h2-hidden,teardown")
      componentsSeparatedByString:@","];
  NSMutableArray<FlowStep>* steps = [NSMutableArray array];
  [steps addObject:^(dispatch_block_t next) {
    HostWaitUntil(
        10,
        ^BOOL {
          return [NSFileManager.defaultManager
              fileExistsAtPath:[dir stringByAppendingPathComponent:@"ready"]];
        },
        ^(BOOL ready) {
          HostExpect(ready, @"flow_server is ready");
          HostAfter(1, next);
        });
  }];
  for (NSString* mode in modes) {
    [steps addObject:^(dispatch_block_t next) {
      HostLog(@"shared_connection mode %@", mode);
      if ([mode isEqualToString:@"teardown"]) {
        FlowRunTeardown(host, next);
      } else {
        FlowRunMode(host, mode, next);
      }
    }];
  }
  FlowRunSteps(steps, 0, ^{
    [g_flowServer terminate];
    [g_flowServer waitUntilExit];
    g_flowServer = nil;
    host.webContents.nativeView.hidden = NO;
    host.window.level = NSNormalWindowLevel;
    done();
  });
}
