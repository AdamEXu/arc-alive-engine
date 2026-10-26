// Idle cost: a window with one visible and three hidden tabs on static local
// pages, every delegate and observer the app installs answered by a counting
// proxy, then no activity for --host-idle-seconds (default 60). The browser
// process must stay under 1% CPU and the engine must not call back. Group
// "idle" runs without extensions, "idle_ext" with the --load-extension test
// extension.

#import "host.h"
#import "host_metrics.h"

@interface IdleKVOCounter : NSObject
@property(nonatomic) NSUInteger changes;
@property(nonatomic, strong) NSMutableDictionary<NSString*, NSNumber*>* byKey;
@end

@implementation IdleKVOCounter
- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  _changes++;
  if (!_byKey) {
    _byKey = [NSMutableDictionary dictionary];
  }
  _byKey[keyPath] = @(_byKey[keyPath].unsignedIntegerValue + 1);
}
@end

NSArray<NSString*>* HostObservedKeyPaths(void) {
  return @[
    @"title", @"url", @"isLoading", @"loadProgress", @"isReadyToDisplay",
    @"navigationID", @"canGoBack", @"canGoForward", @"favicon",
    @"hasFocus", @"visibility", @"state", @"tabTraits", @"themeColor",
    @"rootBackgroundColor", @"zoomLevel", @"blockedResourceCount",
    @"hasDirtyTextField", @"inputEvent", @"selectedText"
  ];
}

NSArray<Protocol*>* HostCounterProtocols(void) {
  return @[
    @protocol(ArcBrowserDelegate), @protocol(ArcWebContentsUIDelegate),
    @protocol(ArcWebContentsNavigationObserver),
    @protocol(ArcWebContentsMediaSessionDelegate),
    @protocol(ArcWebContentsTopBandColorDelegate),
    @protocol(ArcBrowserContextDelegate),
    @protocol(ArcBrowserContextPreferencesObserver),
    @protocol(ArcBrowserContextHistoryDelegate),
    @protocol(ArcBrowserContextDownloadsDelegate),
    @protocol(ArcBrowserContextExtensionsDelegate),
    @protocol(ArcHistogramSamplesDelegate),
    @protocol(ArcAccessibilityObserver)
  ];
}

NSTask* HostStartPageServer(NSString* root, int port) {
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", port], @"--bind",
    @"127.0.0.1", @"--directory", root
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  return task;
}

void HostWriteStaticPages(NSString* root, int count) {
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  for (int i = 0; i < count; i++) {
    NSMutableString* body = [NSMutableString string];
    for (int p = 0; p < 20; p++) {
      [body appendFormat:@"<p>Page %d paragraph %d. <a href='p%d.html'>next</a> "
                         @"<input value='field %d'></p>",
                         i, p, (i + 1) % count, p];
    }
    NSString* html = [NSString
        stringWithFormat:@"<html><head><title>Page %d</title><style>"
                         @"body{font:14px sans-serif;background:#%06x}"
                         @"</style></head><body>%@</body></html>",
                         i, 0xf0f0f0 - i * 0x010101, body];
    [html writeToFile:[root stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"p%d.html", i]]
           atomically:YES
             encoding:NSUTF8StringEncoding
                error:nil];
  }
}

static NSTask* g_idleServer;
static ArcBrowser* g_idleBrowser;
static NSMutableArray<ArcWebContents*>* g_idleTabs;
static HostCallbackCounter* g_idleCounter;
static IdleKVOCounter* g_idleKVO;
static HostStallWatch* g_idleStalls;

static void IdleCleanup(void) {
  for (ArcWebContents* tab in g_idleTabs) {
    for (NSString* keyPath in HostObservedKeyPaths()) {
      [tab removeObserver:g_idleKVO forKeyPath:keyPath];
    }
    [tab.nativeView removeFromSuperview];
    [tab close];
  }
  [g_idleTabs removeAllObjects];
  [g_idleServer terminate];
  g_idleServer = nil;
}

static void RunIdle(HostDelegate* host, dispatch_block_t done, NSString* name) {
  BOOL withExtension = HostOption(@"load-extension", nil) != nil;
  double idleSeconds = HostOption(@"host-idle-seconds", @"60").doubleValue;
  double settleSeconds = HostOption(@"host-idle-settle", @"10").doubleValue;
  int port = 8790;
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-idle-pages"];
  HostWriteStaticPages(root, 4);
  g_idleServer = HostStartPageServer(root, port);
  HostLog(@"%@: pid %d (%@ extension)", name, getpid(),
          withExtension ? @"with" : @"no");

  g_idleCounter = [[HostCallbackCounter alloc]
      initWithProtocols:HostCounterProtocols()];
  g_idleKVO = [[IdleKVOCounter alloc] init];
  g_idleStalls = [[HostStallWatch alloc] init];
  id counter = g_idleCounter;
  [host.application setHistogramSamplesDelegate:counter];
  [host.application setAccessibilityObserver:counter];
  [host.context setDelegate:counter];
  [host.context.preferences addObserver:counter];
  [host.context.history setDelegate:counter];
  [host.context.downloads setDelegate:counter];
  [host.context.extensions setDelegate:counter];
  [host.context.extensions listExtensions];

  g_idleBrowser = [host.application createBrowser:host.context
                                     withDelegate:nil
                                        forWindow:NSUUID.UUID.UUIDString];
  [g_idleBrowser setDelegate:counter];
  [g_idleBrowser setWindow:host.window];
  g_idleTabs = [NSMutableArray array];
  for (int i = 0; i < 4; i++) {
    ArcWebContentsConfiguration* config =
        [[ArcWebContentsConfiguration alloc] init];
    config.initiallyHidden = i != 0;
    ArcWebContents* tab = [g_idleBrowser createWebContents:config];
    [tab setUIDelegate:counter];
    [tab setTopBandColorDelegate:counter];
    [tab.mediaSession setDelegate:counter];
    [tab.navigationController addObserver:counter];
    for (NSString* keyPath in HostObservedKeyPaths()) {
      [tab addObserver:g_idleKVO forKeyPath:keyPath options:0 context:nil];
    }
    [g_idleTabs addObject:tab];
  }
  NSView* view = g_idleTabs[0].nativeView;
  view.frame = host.window.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  host.webContents.nativeView.hidden = YES;
  [host.window.contentView addSubview:view];

  NSString* base = [NSString stringWithFormat:@"http://127.0.0.1:%d/", port];
  HostWaitUntil(
      10,
      ^BOOL {
        return [NSData dataWithContentsOfURL:
                           [NSURL URLWithString:[base stringByAppendingString:
                                                          @"p0.html"]]] != nil;
      },
      ^(BOOL up) {
        HostExpect(up, @"%@: local page server answers", name);
        [g_idleStalls startWithInterval:0.05];
        for (NSUInteger i = 0; i < g_idleTabs.count; i++) {
          [g_idleTabs[i].navigationController
                         load:[NSURL URLWithString:[base stringByAppendingFormat:
                                                             @"p%lu.html",
                                                             (unsigned long)i]]
              initiatorOrigin:nil];
        }
        HostWaitUntil(
            20,
            ^BOOL {
              for (ArcWebContents* tab in g_idleTabs) {
                if (tab.isLoading || !tab.title.length ||
                    ![tab.url.path hasSuffix:@".html"]) {
                  return NO;
                }
              }
              return YES;
            },
            ^(BOOL loaded) {
              HostExpect(loaded, @"%@: four tabs loaded", name);
              NSWindowLevel level = host.window.level;
              if (HostOption(@"host-idle-front", nil)) {
                host.window.level = NSFloatingWindowLevel;
                [host.window orderFrontRegardless];
              }
              HostAfter(settleSeconds, ^{
                [g_idleStalls stop];
                double settleStall = g_idleStalls.maxStall;
                NSDictionary* calls = [g_idleCounter snapshot];
                NSUInteger kvo = g_idleKVO.changes;
                NSDictionary* kvoKeys = [g_idleKVO.byKey copy];
                id activity = [NSProcessInfo.processInfo
                    beginActivityWithOptions:
                        NSActivityUserInitiatedAllowingIdleSystemSleep
                                      reason:@"idle measurement without App Nap"];
                HostLog(@"%@: window visible %d, occlusion visible %d", name,
                        host.window.isVisible,
                        (host.window.occlusionState &
                         NSWindowOcclusionStateVisible) != 0);
                HostProcessSample start = HostSampleProcesses();
                HostLog(@"%@: idle start, %@", name, HostDescribeSample(start));
                HostAfter(idleSeconds, ^{
                  HostProcessSample end = HostSampleProcesses();
                  [NSProcessInfo.processInfo endActivity:activity];
                  host.window.level = level;
                  double elapsed = end.time - start.time;
                  double mainPercent =
                      100.0 * (end.cpuSeconds - start.cpuSeconds) / elapsed;
                  double wakeups = (end.wakeups - start.wakeups) / elapsed;
                  double helperPercent =
                      100.0 * (end.helperCpuSeconds - start.helperCpuSeconds) /
                      elapsed;
                  double helperWakeups =
                      (end.helperWakeups - start.helperWakeups) / elapsed;
                  NSMutableDictionary* idleCalls =
                      [[g_idleCounter countsSince:calls] mutableCopy];
                  NSUInteger histograms =
                      [idleCalls[@"periodicHistogramSamplesAvailable:"]
                          unsignedIntegerValue];
                  [idleCalls
                      removeObjectForKey:@"periodicHistogramSamplesAvailable:"];
                  NSMutableDictionary* idleKVO = [NSMutableDictionary dictionary];
                  [g_idleKVO.byKey enumerateKeysAndObjectsUsingBlock:^(
                                       NSString* k, NSNumber* v, BOOL* stop) {
                    NSUInteger d = v.unsignedIntegerValue -
                                   [kvoKeys[k] unsignedIntegerValue];
                    if (d) {
                      idleKVO[k] = @(d);
                    }
                  }];
                  HostLog(@"%@: IDLE %.1f s: main %.2f%% CPU, %.1f wakeups/s; "
                          @"%d helpers %.2f%% CPU, %.1f wakeups/s; %lu periodic "
                          @"histogram sample(s); load and settle stall max %.3f s",
                          name, elapsed, mainPercent, wakeups, end.helpers,
                          helperPercent, helperWakeups,
                          (unsigned long)histograms, settleStall);
                  HostLog(@"%@: idle end, %@", name, HostDescribeSample(end));
                  HostLog(@"%@: idle callbacks %@, KVO %@", name, idleCalls,
                          idleKVO);
                  HostExpect(mainPercent < 1.0,
                             @"%@: browser process under 1%% CPU while idle "
                             @"(%.2f%%)",
                             name, mainPercent);
                  HostExpect(idleCalls.count == 0 &&
                                 g_idleKVO.changes == kvo,
                             @"%@: no delegate callbacks or KVO changes while "
                             @"idle (%lu calls, %lu KVO)",
                             name, (unsigned long)idleCalls.count,
                             (unsigned long)(g_idleKVO.changes - kvo));
                  HostExpect(settleStall < 0.25,
                             @"%@: no main-thread stall over 0.25 s while "
                             @"loading four tabs (%.3f s)",
                             name, settleStall);
                  // runtime-observations.md 16.1: no local network access
                  // (mDNS on UDP 5353) without a WebRTC page.
                  NSTask* lsof = [[NSTask alloc] init];
                  lsof.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/lsof"];
                  lsof.arguments = @[ @"-nP", @"-iUDP:5353" ];
                  NSPipe* pipe = [NSPipe pipe];
                  lsof.standardOutput = pipe;
                  lsof.standardError = [NSFileHandle fileHandleWithNullDevice];
                  [lsof launchAndReturnError:nil];
                  NSData* data = [pipe.fileHandleForReading readDataToEndOfFile];
                  [lsof waitUntilExit];
                  NSString* listing =
                      [[NSString alloc] initWithData:data
                                            encoding:NSUTF8StringEncoding];
                  HostExpect(![listing containsString:@"Browser"] &&
                                 ![listing containsString:@"ArcAlive"],
                             @"%@: no process of the engine listens on mDNS "
                             @"(UDP 5353) after startup and loads",
                             name);
                  IdleCleanup();
                  host.webContents.nativeView.hidden = NO;
                  done();
                });
              });
            });
      });
}

HOST_SCENARIO(idle) {
  RunIdle(host, done, @"idle");
}

HOST_SCENARIO(idle_ext) {
  RunIdle(host, done, @"idle_ext");
}
