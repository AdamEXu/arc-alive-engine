// Long-session soak: repeated cycles in a fresh browser of opening many tabs
// on several local sites, navigating, going back, switching the visible tab,
// closing every tab (some are restored and closed again) and closing the
// browser. Every 30 s and after each cycle the browser process's footprint,
// threads, Mach ports, file descriptors and helpers are written to
// tests/host/results/soak.csv (--host-soak-csv). After warm-up the
// closed-state values must stay flat and no ArcWebContents may stay alive.
// Group "soak" runs --host-soak-seconds (default 600) with 30 tabs,
// "soak_short" 60 s with 10 tabs.

#import "host.h"
#import "host_metrics.h"

NSArray<NSString*>* HostObservedKeyPaths(void);
NSTask* HostStartPageServer(NSString* root, int port);
void HostWriteStaticPages(NSString* root, int count);

@interface SoakObserver : NSObject
@property(nonatomic, strong) NSMutableArray<ArcWebContents*>* restored;
@property(nonatomic) NSUInteger kvoChanges;
@property(nonatomic) NSInteger lastClosedId;
@end

@implementation SoakObserver
- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  _kvoChanges++;
}
- (void)browser:(ArcBrowser*)browser
    didRestoreWebContents:(ArcWebContents*)restoreWebContents
            withSessionId:(ArcSessionID*)sessionId {
  [_restored addObject:restoreWebContents];
}
- (void)webContents:(ArcWebContents*)webContents
    didCloseWithSessionID:(ArcSessionID*)sessionID {
  _lastClosedId = sessionID.identifier;
}
- (void)browser:(ArcBrowser*)browser
    didOpenExtensionPopup:(NSString*)openExtensionPopup
              webContents:(ArcWebContents*)webContents {
}
- (void)browser:(ArcBrowser*)browser
    didResizeExtensionPopup:(NSString*)resizeExtensionPopup
                       size:(CGSize)size {
}
- (void)browser:(ArcBrowser*)browser
    didCloseExtensionPopup:(NSString*)closeExtensionPopup {
}
- (void)browser:(ArcBrowser*)browser
    didUpdateExtensionToolbarAction:(ArcExtensionToolbarAction*)action {
}
- (void)browser:(ArcBrowser*)browser
    didUpdateExtensionToolbarActions:(NSArray*)actions {
}
- (void)browser:(ArcBrowser*)browser
    didCreateNewWebContents:(ArcWebContents*)createNewWebContents
                   isActive:(BOOL)active {
  [createNewWebContents close];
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
  completion(NO);
}
- (void)browser:(ArcBrowser*)browser
    createTabGroupWithSessionIds:(NSArray*)sessionIds
                      properties:(ArcTabGroupProperties*)properties
                      completion:(void (^)(ArcTabGroupResult*))completion {
  completion(nil);
}
- (void)browser:(ArcBrowser*)browser
    addTabsToGroupWithId:(NSString*)groupWithId
              sessionIds:(NSArray*)sessionIds
              completion:(void (^)(ArcTabGroupResult*))completion {
  completion(nil);
}
- (void)browser:(ArcBrowser*)browser
    removeTabsFromGroupWithSessionIds:(NSArray*)groupWithSessionIds
                           completion:(void (^)(ArcTabGroupResult*))completion {
  completion(nil);
}
- (void)browser:(ArcBrowser*)browser
    updateTabGroupWithId:(NSString*)id_
              properties:(ArcTabGroupProperties*)properties
              completion:(void (^)(ArcTabGroupResult*))completion {
  completion(nil);
}
- (void)browser:(ArcBrowser*)browser
    moveTabGroupWithId:(NSString*)id_
            toNewIndex:(NSInteger)newIndex
            completion:(void (^)(ArcTabGroupResult*))completion {
  completion(nil);
}
@end

typedef void (^SoakStep)(dispatch_block_t next);

// sessions::TabRestoreServiceHelper::kMaxEntries: closing more tabs than this
// evicts the earliest-closed entries.
static const NSUInteger kTabRestoreEntries = 25;

@interface Soak : NSObject
@property(nonatomic, weak) HostDelegate* host;
@property(nonatomic, copy) NSString* name;
@property(nonatomic) double duration;
@property(nonatomic) NSUInteger tabCount;
@property(nonatomic, copy) NSString* base;
@property(nonatomic) double startTime;
@property(nonatomic) NSUInteger cycle;
@property(nonatomic) NSUInteger operations;
@property(nonatomic) NSUInteger loadFailures;
@property(nonatomic) NSUInteger restoreFailures;
@property(nonatomic) NSUInteger evictionMismatches;
@property(nonatomic) NSUInteger evictedChecked;
@property(nonatomic) NSUInteger leakedWrappers;
@property(nonatomic) double maxStall;
@property(nonatomic) HostProcessSample baseline;
@property(nonatomic) HostProcessSample peak;
@property(nonatomic, strong) NSMutableArray<NSValue*>* closedSamples;
@property(nonatomic, strong) NSMutableString* csv;
@property(nonatomic, strong) HostStallWatch* stalls;
@property(nonatomic, strong) SoakObserver* observer;
@property(nonatomic, strong) ArcBrowser* browser;
@property(nonatomic, strong) NSMutableArray<ArcWebContents*>* tabs;
@property(nonatomic, strong) NSHashTable<ArcWebContents*>* everyTab;
@property(nonatomic, strong) NSHashTable<ArcBrowser*>* everyBrowser;
@property(nonatomic) NSUInteger leakedBrowsers;
@property(nonatomic, strong) NSTask* server;
@property(nonatomic, strong) dispatch_source_t sampler;
@end

@implementation Soak

- (NSURL*)pageForTab:(NSUInteger)tab step:(NSUInteger)step {
  return [NSURL
      URLWithString:[NSString stringWithFormat:_base, (unsigned long)(tab % 6),
                                               (unsigned long)((tab + step) % 8)]];
}

- (void)watch:(ArcWebContents*)tab {
  for (NSString* keyPath in HostObservedKeyPaths()) {
    [tab addObserver:_observer forKeyPath:keyPath options:0 context:nil];
  }
  [_everyTab addObject:tab];
}

- (void)unwatch:(ArcWebContents*)tab {
  for (NSString* keyPath in HostObservedKeyPaths()) {
    [tab removeObserver:_observer forKeyPath:keyPath];
  }
}

- (void)record:(NSString*)phase {
  HostProcessSample s = HostSampleProcesses();
  if (s.footprint > _peak.footprint) {
    _peak = s;
  }
  double stall = _stalls.maxStall;
  _maxStall = MAX(_maxStall, stall);
  [_stalls reset];
  [_csv appendFormat:@"%.1f,%@,%lu,%lu,%lu,%.1f,%.1f,%d,%d,%d,%d,%.1f,%.3f\n",
                     s.time - _startTime, phase, (unsigned long)_cycle,
                     (unsigned long)_tabs.count, (unsigned long)_operations,
                     s.footprint / 1048576.0, s.residentSize / 1048576.0,
                     s.threads, s.ports, s.fds, s.helpers,
                     s.helperFootprint / 1048576.0, stall];
  if ([phase isEqualToString:@"closed"]) {
    [_closedSamples addObject:[NSValue valueWithBytes:&s
                                             objCType:@encode(HostProcessSample)]];
    HostLog(@"%@: cycle %lu closed, %@, %lu ops", _name, (unsigned long)_cycle,
            HostDescribeSample(s), (unsigned long)_operations);
  }
}

- (void)runSteps:(NSArray<SoakStep>*)steps index:(NSUInteger)index
            done:(dispatch_block_t)done {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    [self runSteps:steps index:index + 1 done:done];
  });
}

- (void)waitLoaded:(NSArray<ArcWebContents*>*)tabs
           timeout:(double)timeout
              next:(dispatch_block_t)next {
  HostWaitUntil(
      timeout,
      ^BOOL {
        for (ArcWebContents* tab in tabs) {
          if (tab.isLoading || ![tab.url.path hasSuffix:@".html"]) {
            return NO;
          }
        }
        return YES;
      },
      ^(BOOL loaded) {
        if (!loaded) {
          self.loadFailures++;
          HostLog(@"%@: cycle %lu: loads did not finish in %.0f s", self.name,
                  (unsigned long)self.cycle, timeout);
        }
        next();
      });
}

- (void)show:(ArcWebContents*)tab {
  NSWindow* window = _host.window;
  for (NSView* view in [window.contentView.subviews copy]) {
    if (view != _host.webContents.nativeView) {
      [view removeFromSuperview];
    }
  }
  NSView* view = tab.nativeView;
  view.frame = window.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [window.contentView addSubview:view];
}

- (void)closeTab:(ArcWebContents*)tab {
  [self unwatch:tab];
  [tab.nativeView removeFromSuperview];
  [tab close];
  _operations++;
}

- (void)runCycle {
  _cycle++;
  _observer.restored = [NSMutableArray array];
  _browser = [_host.application createBrowser:_host.context
                                 withDelegate:nil
                                    forWindow:NSUUID.UUID.UUIDString];
  [_browser setDelegate:(id<ArcBrowserDelegate>)_observer];
  [_everyBrowser addObject:_browser];
  [_browser setWindow:_host.window];
  _tabs = [NSMutableArray array];
  __weak Soak* weakSelf = self;
  NSArray<SoakStep>* steps = @[
    ^(dispatch_block_t next) {
      Soak* s = weakSelf;
      for (NSUInteger i = 0; i < s.tabCount; i++) {
        ArcWebContentsConfiguration* config =
            [[ArcWebContentsConfiguration alloc] init];
        config.initiallyHidden = i != 0;
        ArcWebContents* tab = [s.browser createWebContents:config];
        [s watch:tab];
        [s.tabs addObject:tab];
        [tab.navigationController load:[s pageForTab:i step:s.cycle]
                       initiatorOrigin:nil];
        s.operations++;
      }
      [s show:s.tabs[0]];
      [s waitLoaded:s.tabs timeout:60 next:next];
    },
    ^(dispatch_block_t next) {
      Soak* s = weakSelf;
      for (NSUInteger i = 0; i < s.tabs.count; i++) {
        [s.tabs[i].navigationController load:[s pageForTab:i step:s.cycle + 3]
                             initiatorOrigin:nil];
        s.operations++;
      }
      [s waitLoaded:s.tabs timeout:60 next:next];
    },
    ^(dispatch_block_t next) {
      Soak* s = weakSelf;
      for (NSUInteger i = 0; i < s.tabs.count; i += 2) {
        [s.tabs[i].navigationController goBack];
        s.operations++;
      }
      HostAfter(0.5, ^{
        [s waitLoaded:s.tabs timeout:60 next:next];
      });
    },
    ^(dispatch_block_t next) {
      Soak* s = weakSelf;
      __block NSUInteger index = 0;
      __block void (^switchNext)(void);
      void (^switchBlock)(void) = ^{
        if (index >= s.tabs.count) {
          switchNext = nil;
          next();
          return;
        }
        [s show:s.tabs[index++]];
        s.operations++;
        HostAfter(0.2, switchNext);
      };
      switchNext = switchBlock;
      switchBlock();
    },
    ^(dispatch_block_t next) {
      Soak* s = weakSelf;
      __block NSUInteger closed = 0;
      NSMutableArray<ArcSessionID*>* toRestore = [NSMutableArray array];
      NSMutableArray<ArcSessionID*>* evicted = [NSMutableArray array];
      __block void (^closeNext)(void);
      void (^closeBlock)(void) = ^{
        if (!s.tabs.count) {
          closeNext = nil;
          HostAfter(1.0, ^{
            for (ArcSessionID* sid in evicted) {
              s.evictedChecked++;
              if ([s.browser canRestoreWebContentsWithSessionId:sid]) {
                s.evictionMismatches++;
              }
            }
            __block NSUInteger requested = 0;
            for (ArcSessionID* sid in toRestore) {
              if ([s.browser canRestoreWebContentsWithSessionId:sid]) {
                [s.browser restoreWebContentsWithSessionId:sid];
                s.operations++;
                requested++;
              } else {
                s.restoreFailures++;
              }
            }
            HostWaitUntil(
                20,
                ^BOOL {
                  return s.observer.restored.count >= requested;
                },
                ^(BOOL restored) {
                  if (!restored) {
                    s.restoreFailures += requested - s.observer.restored.count;
                  }
                  for (ArcWebContents* tab in s.observer.restored) {
                    [s watch:tab];
                  }
                  [s waitLoaded:s.observer.restored
                        timeout:30
                           next:^{
                             for (ArcWebContents* tab in s.observer.restored) {
                               [s closeTab:tab];
                             }
                             [s.observer.restored removeAllObjects];
                             next();
                           }];
                });
          });
          return;
        }
        ArcWebContents* tab = s.tabs.lastObject;
        [s.tabs removeLastObject];
        NSUInteger index = closed++;
        s.observer.lastClosedId = 0;
        [tab setUIDelegate:(id<ArcWebContentsUIDelegate>)s.observer];
        [s closeTab:tab];
        if (index % 5 == 0) {
          ArcSessionID* sid =
              [[ArcSessionID alloc] initWithID:s.observer.lastClosedId];
          if (s.tabCount - index > kTabRestoreEntries) {
            [evicted addObject:sid];
          } else {
            [toRestore addObject:sid];
          }
        }
        HostAfter(0.05, closeNext);
      };
      closeNext = closeBlock;
      closeBlock();
    },
    ^(dispatch_block_t next) {
      Soak* s = weakSelf;
      [s.browser tryToCloseSkipBeforeUnloadHandlers:YES
                                           callback:^(NSInteger result) {
                                             s.browser = nil;
                                             HostAfter(5.0, next);
                                           }];
    },
  ];
  [self runSteps:steps
           index:0
            done:^{
              Soak* s = weakSelf;
              NSUInteger alive = 0;
              for (ArcWebContents* tab in s.everyTab) {
                if (tab) {
                  alive++;
                }
              }
              if (alive) {
                HostLog(@"%@: cycle %lu: %lu ArcWebContents still alive",
                        s.name, (unsigned long)s.cycle, (unsigned long)alive);
              }
              s.leakedWrappers = MAX(s.leakedWrappers, alive);
              NSUInteger browsers = s.everyBrowser.allObjects.count;
              if (browsers) {
                HostLog(@"%@: cycle %lu: %lu ArcBrowser still alive", s.name,
                        (unsigned long)s.cycle, (unsigned long)browsers);
              }
              s.leakedBrowsers = MAX(s.leakedBrowsers, browsers);
              [s record:@"closed"];
              double elapsed = NSProcessInfo.processInfo.systemUptime - s.startTime;
              if (elapsed < s.duration) {
                [s runCycle];
              } else {
                [s finish];
              }
            }];
}

- (void)finish {
  dispatch_source_cancel(_sampler);
  [_stalls stop];
  [_server terminate];
  NSString* path = HostOption(
      @"host-soak-csv",
      [[[NSString stringWithUTF8String:__FILE__] stringByDeletingLastPathComponent]
          stringByAppendingPathComponent:
              [NSString stringWithFormat:@"results/%@.csv", _name]]);
  [_csv writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
  HostLog(@"%@: wrote %@", _name, path);

  NSUInteger n = _closedSamples.count;
  HostProcessSample first, last;
  [_closedSamples[MIN((NSUInteger)1, n - 1)] getValue:&first];
  [_closedSamples[n - 1] getValue:&last];
  double elapsed = NSProcessInfo.processInfo.systemUptime - _startTime;
  double growth = ((double)last.footprint - (double)first.footprint) / 1048576.0;
  HostLog(@"%@: SOAK %.0f s, %lu cycles of %lu tabs, %lu operations; "
          @"footprint baseline %.1f MB, warm closed %.1f MB, last closed %.1f MB "
          @"(%+.1f MB), peak %.1f MB with %d helpers %.1f MB; threads %d->%d, "
          @"ports %d->%d, fds %d->%d, helpers %d (baseline %d); max main-thread "
          @"stall %.3f s",
          _name, elapsed, (unsigned long)_cycle, (unsigned long)_tabCount,
          (unsigned long)_operations, _baseline.footprint / 1048576.0,
          first.footprint / 1048576.0, last.footprint / 1048576.0, growth,
          _peak.footprint / 1048576.0, _peak.helpers,
          _peak.helperFootprint / 1048576.0, first.threads, last.threads,
          first.ports, last.ports, first.fds, last.fds, last.helpers,
          _baseline.helpers, _maxStall);
  HostExpect(_loadFailures == 0, @"%@: every page load finished (%lu failures)",
             _name, (unsigned long)_loadFailures);
  HostExpect(_evictionMismatches == 0,
             @"%@: closed tabs beyond the %lu most recent are no longer "
             @"restorable (%lu of %lu still restorable)",
             _name, (unsigned long)kTabRestoreEntries,
             (unsigned long)_evictionMismatches, (unsigned long)_evictedChecked);
  HostExpect(_restoreFailures == 0, @"%@: every closed tab chosen for restore "
                                    @"came back (%lu failures)",
             _name, (unsigned long)_restoreFailures);
  HostExpect(_leakedWrappers == 0,
             @"%@: no ArcWebContents alive after its cycle (max %lu)", _name,
             (unsigned long)_leakedWrappers);
  HostExpect(_leakedBrowsers == 0,
             @"%@: no ArcBrowser alive after its cycle (max %lu)", _name,
             (unsigned long)_leakedBrowsers);
  HostExpect(growth < 20.0,
             @"%@: closed-state footprint after warm-up grows under 20 MB "
             @"(%+.1f MB over %lu cycles)",
             _name, growth, (unsigned long)n);
  HostExpect(last.threads <= first.threads + 4,
             @"%@: thread count flat (%d -> %d)", _name, first.threads,
             last.threads);
  HostExpect(last.ports <= first.ports + 60, @"%@: Mach ports flat (%d -> %d)",
             _name, first.ports, last.ports);
  HostExpect(last.fds <= first.fds + 8, @"%@: file descriptors flat (%d -> %d)",
             _name, first.fds, last.fds);
  HostExpect(last.helpers <= _baseline.helpers + 1,
             @"%@: helpers back to baseline after closing (%d, baseline %d)",
             _name, last.helpers, _baseline.helpers);
  HostExpect(_maxStall < 0.5, @"%@: no main-thread stall over 0.5 s (%.3f s)",
             _name, _maxStall);
}

@end

static Soak* g_soak;

static void RunSoak(HostDelegate* host, dispatch_block_t done, NSString* name,
                    double defaultSeconds, NSUInteger defaultTabs) {
  int port = 8791;
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-soak-pages"];
  HostWriteStaticPages(root, 8);
  Soak* soak = [[Soak alloc] init];
  g_soak = soak;
  soak.host = host;
  soak.name = name;
  soak.duration =
      HostOption(@"host-soak-seconds", @(defaultSeconds).stringValue).doubleValue;
  soak.tabCount = (NSUInteger)HostOption(@"host-soak-tabs",
                                         @(defaultTabs).stringValue)
                      .integerValue;
  soak.base = [NSString
      stringWithFormat:@"http://s%%lu.test:%d/p%%lu.html", port];
  soak.server = HostStartPageServer(root, port);
  soak.observer = [[SoakObserver alloc] init];
  soak.everyTab = [NSHashTable weakObjectsHashTable];
  soak.everyBrowser = [NSHashTable weakObjectsHashTable];
  soak.closedSamples = [NSMutableArray array];
  soak.csv = [NSMutableString
      stringWithString:@"seconds,phase,cycle,tabs,operations,footprint_mb,"
                       @"resident_mb,threads,ports,fds,helpers,"
                       @"helper_footprint_mb,max_stall_s\n"];
  soak.stalls = [[HostStallWatch alloc] init];
  HostLog(@"%@: pid %d, %.0f s, %lu tabs", name, getpid(), soak.duration,
          (unsigned long)soak.tabCount);
  NSURL* probe = [soak pageForTab:0 step:0];
  HostWaitUntil(
      10,
      ^BOOL {
        return [NSData
                   dataWithContentsOfURL:
                       [NSURL URLWithString:[NSString stringWithFormat:
                                                          @"http://127.0.0.1:%d%@",
                                                          port, probe.path]]] !=
               nil;
      },
      ^(BOOL up) {
        HostExpect(up, @"%@: local page server answers", name);
        id activity = [NSProcessInfo.processInfo
            beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                              reason:@"soak"];
        host.webContents.nativeView.hidden = YES;
        soak.startTime = NSProcessInfo.processInfo.systemUptime;
        soak.baseline = HostSampleProcesses();
        HostLog(@"%@: baseline %@", name, HostDescribeSample(soak.baseline));
        [soak record:@"start"];
        [soak.stalls startWithInterval:0.1];
        soak.sampler = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                              dispatch_get_main_queue());
        dispatch_source_set_timer(
            soak.sampler, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
            30 * NSEC_PER_SEC, NSEC_PER_SEC);
        __weak Soak* weakSoak = soak;
        dispatch_source_set_event_handler(soak.sampler, ^{
          [weakSoak record:@"periodic"];
        });
        dispatch_resume(soak.sampler);
        __block id keepActivity = activity;
        [soak runCycle];
        HostWaitUntil(
            soak.duration + 600,
            ^BOOL {
              return soak.sampler && dispatch_source_testcancel(soak.sampler);
            },
            ^(BOOL finished) {
              HostExpect(finished, @"%@: finished in time", name);
              [NSProcessInfo.processInfo endActivity:keepActivity];
              keepActivity = nil;
              host.webContents.nativeView.hidden = NO;
              done();
            });
      });
}

HOST_SCENARIO(soak) {
  RunSoak(host, done, @"soak", 600, 30);
}

HOST_SCENARIO(soak_short) {
  RunSoak(host, done, @"soak_short", 60, 10);
}
