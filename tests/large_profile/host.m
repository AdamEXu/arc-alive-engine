// Times profile load on a large multi-profile user-data-dir the way Arc
// starts (integration report 002, finding 2): every profile is loaded at
// startup, each context gets its downloads, history and preferences
// delegates right after the lookup, and the app reads the download items, the
// search engines and the site engagement list. Logs "LP <event> <seconds since
// launch>" lines and the longest main-thread stall; tests/large_profile/run.sh
// checks them.
//
// Options: --lp-profile-path=<dir> (application support path),
//          --lp-create=<n> (create profiles until there are n, then quit),
//          --lp-settle=<seconds> (stall measurement after the last callback;
//          Chromium starts expiring old history about a minute after launch).

#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <pthread.h>
#import <stdatomic.h>
#import <sys/sysctl.h>

#import "ArcCore.h"

@protocol CrAppProtocol
- (BOOL)isHandlingSendEvent;
@end

@protocol CrAppControlProtocol <CrAppProtocol>
- (void)setHandlingSendEvent:(BOOL)handlingSendEvent;
@end

static double g_launchTime;

static double Now(void) {
  return [NSDate date].timeIntervalSince1970 - g_launchTime;
}

static void Log(NSString* format, ...) NS_FORMAT_FUNCTION(1, 2);
static void Log(NSString* format, ...) {
  va_list args;
  va_start(args, format);
  NSString* message = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  fprintf(stderr, "LP %s\n", message.UTF8String);
}

static NSString* Option(NSString* name, NSString* fallback) {
  NSString* prefix = [NSString stringWithFormat:@"--%@=", name];
  for (NSString* arg in NSProcessInfo.processInfo.arguments) {
    if ([arg hasPrefix:prefix]) {
      return [arg substringFromIndex:prefix.length];
    }
  }
  return fallback;
}

// Main-thread stall watch: a background thread pings the main queue every
// 10 ms; a ping not answered after 150 ms gets the main thread's stack
// sampled (up to 8 samples, 100 ms apart) and logged as "LP stall-stack"
// with image+offset frames, which run.sh symbolizes with atos.
static double g_maxStall;
static double g_maxStallAt;
static double g_stallResetAt;
static mach_port_t g_mainThread;
static pthread_t g_mainPthread;
static _Atomic double g_pingPostedAt;

static void LogMainStack(double age) {
  uintptr_t pcs[64];
  int n = 0;
  uintptr_t stackTop = (uintptr_t)pthread_get_stackaddr_np(g_mainPthread);
  uintptr_t stackBottom = stackTop - pthread_get_stacksize_np(g_mainPthread);
  if (thread_suspend(g_mainThread) != KERN_SUCCESS) {
    return;
  }
  arm_thread_state64_t state;
  mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
  if (thread_get_state(g_mainThread, ARM_THREAD_STATE64, (thread_state_t)&state,
                       &count) == KERN_SUCCESS) {
    pcs[n++] = (uintptr_t)arm_thread_state64_get_pc(state);
    pcs[n++] = (uintptr_t)arm_thread_state64_get_lr(state);
    uintptr_t fp = (uintptr_t)arm_thread_state64_get_fp(state);
    while (n < 64 && fp >= stackBottom && fp + 16 <= stackTop && !(fp & 7)) {
      uintptr_t* frame = (uintptr_t*)fp;
      uintptr_t next = frame[0];
      uintptr_t ret = frame[1] & 0x0000000fffffffffULL;
      if (!ret) {
        break;
      }
      pcs[n++] = ret;
      if (next <= fp) {
        break;
      }
      fp = next;
    }
  }
  thread_resume(g_mainThread);
  NSMutableString* line = [NSMutableString string];
  for (int i = 0; i < n; i++) {
    Dl_info info;
    if (dladdr((const void*)pcs[i], &info) && info.dli_fname) {
      const char* base = strrchr(info.dli_fname, '/');
      [line appendFormat:@" %s+0x%lx", base ? base + 1 : info.dli_fname,
                         (unsigned long)(pcs[i] - (uintptr_t)info.dli_fbase)];
    } else {
      [line appendFormat:@" ?+0x%lx", (unsigned long)pcs[i]];
    }
  }
  Log(@"stall-stack %.3f age=%.3f%@", Now(), age, line);
}

static void StartStallWatch(void) {
  g_mainPthread = pthread_self();
  g_mainThread = pthread_mach_thread_np(g_mainPthread);
  [NSThread detachNewThreadWithBlock:^{
    int samples = 0;
    double nextSample = 0;
    for (;;) {
      usleep(10000);
      double posted = atomic_load(&g_pingPostedAt);
      double now = Now();
      if (posted == 0) {
        samples = 0;
        nextSample = 0.15;
        atomic_store(&g_pingPostedAt, now);
        dispatch_async(dispatch_get_main_queue(), ^{
          double answered = Now();
          double latency = answered - MAX(now, g_stallResetAt);
          if (latency > g_maxStall) {
            g_maxStall = latency;
            g_maxStallAt = answered;
          }
          if (latency > 1.0) {
            Log(@"stall %.3f ending %.3f", latency, answered);
          }
          atomic_store(&g_pingPostedAt, 0);
        });
      } else if (now - posted >= nextSample && samples < 8) {
        LogMainStack(now - posted);
        samples++;
        nextSample += 0.1;
      }
    }
  }];
}

static double ProcessStartTime(void) {
  struct kinfo_proc info;
  size_t size = sizeof(info);
  int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
  if (sysctl(mib, 4, &info, &size, NULL, 0) != 0) {
    return [NSDate date].timeIntervalSince1970;
  }
  return info.kp_proc.p_starttime.tv_sec + info.kp_proc.p_starttime.tv_usec / 1e6;
}

@interface LPApplication : NSApplication <CrAppControlProtocol>
@end

@implementation LPApplication {
  BOOL _handlingSendEvent;
}

- (BOOL)isHandlingSendEvent {
  return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
  _handlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent*)event {
  BOOL wasHandling = _handlingSendEvent;
  _handlingSendEvent = YES;
  CallWithEHFrame(^{
    [super sendEvent:event];
  });
  _handlingSendEvent = wasHandling;
}

@end

@interface LPContextProbe : NSObject <ArcBrowserContextDownloadsDelegate,
                                      ArcBrowserContextHistoryDelegate,
                                      ArcBrowserContextPreferencesObserver>
@property(nonatomic, strong) ArcBrowserContext* context;
@property(nonatomic, copy) NSString* name;
@property(nonatomic) BOOL downloadsInitialized;
@property(nonatomic, copy) void (^onInitialized)(void);
@end

@implementation LPContextProbe

- (void)browserContext:(ArcBrowserContext*)browserContext
    downloadManagerInitializedWithItems:(NSArray*)items {
  double start = Now();
  NSUInteger complete = 0;
  for (ArcDownloadItem* item in items) {
    (void)item.id;
    (void)item.sourceURL;
    (void)item.targetPath;
    (void)item.startTime;
    (void)item.totalBytes;
    (void)item.completedBytes;
    (void)item.isPaused;
    complete += item.currentState == 2 ? 1 : 0;
  }
  Log(@"downloads-initialized %@ %.3f items=%lu complete=%lu read=%.3f", self.name,
      start, (unsigned long)items.count, (unsigned long)complete, Now() - start);
  self.downloadsInitialized = YES;
  if (self.onInitialized) {
    self.onInitialized();
  }
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadCreated:(ArcDownloadItem*)downloadCreated {
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadUpdated:(ArcDownloadItem*)downloadUpdated {
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadRemoved:(ArcDownloadItem*)downloadRemoved {
}

- (void)browserContext:(ArcBrowserContext*)browserContext
    onDeterminingFilename:(ArcDownloadItem*)determiningFilename
          defaultFilename:(NSString*)defaultFilename
        completionTimeout:(double)completionTimeout
               completion:(void (^)(NSString*))completion {
  completion(nil);
}

- (void)browserContext:(ArcBrowserContext*)browserContext
      didDeleteHistory:(ArcHistoryDeletion*)deleteHistory {
  Log(@"history-deleted %@ %.3f items=%lu expiration=%d", self.name, Now(),
      (unsigned long)deleteHistory.deletedItems.count, deleteHistory.isFromExpiration);
}

- (void)browserContextPreferencesDidUpdate:(ArcBrowserContext*)context {
}

- (void)browserContextPreferencesDidUpdateSearchEngines:(ArcBrowserContext*)context {
  Log(@"search-engines-updated %@ %.3f count=%lu", self.name, Now(),
      (unsigned long)[context.preferences getSearchEngines].count);
}

- (void)browserContextPreferences:(ArcBrowserContext*)browserContextPreferences
               didAddSearchEngine:(ArcSearchEngine*)addSearchEngine
                               by:(NSInteger)by_ {
}

@end

@interface LPDelegate : NSObject <NSApplicationDelegate, ArcBrowserApplicationDelegate>
@end

@implementation LPDelegate {
  ArcBrowserApplication* _application;
  NSMutableArray<LPContextProbe*>* _probes;
  ArcBrowser* _browser;
  ArcWebContents* _firstContents;
  NSWindow* _window;
  BOOL _finishing;
  BOOL _initialized;
}

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
  NSString* profilePath = Option(@"lp-profile-path", nil);
  NSArray<NSString*>* argv = NSProcessInfo.processInfo.arguments;
  BOOL create = Option(@"lp-create", nil) != nil;
  ArcBrowserApplicationConfiguration* configuration =
      [[ArcBrowserApplicationConfiguration alloc]
                                    init:(int)argv.count
                                    argv:argv
                             profilePath:profilePath
                           applicationID:0
                            isProduction:NO
                sessionRestorationPolicy:0
          shouldLoadAllProfilesAtStartup:!create
                quitRunLoopOnTermination:NO
                   userDefaultsSuiteName:nil];
  _application = [[ArcBrowserApplication alloc] init:self];
  [_application setNotificationCenter:nil];
  Log(@"initialize-start %.3f", Now());
  if ([_application initialize:configuration] != 0) {
    Log(@"initialize-failed");
    exit(1);
  }
  Log(@"initialize-done %.3f", Now());
  [_application setFeatureEnabled:0 enabled:NO];
  Log(@"encryption %d", _application.isEncryptionAvailable);
  _probes = [NSMutableArray array];
  StartStallWatch();
  dispatch_async(dispatch_get_main_queue(), ^{
    if (create) {
      [self createProfiles:Option(@"lp-create", @"1").integerValue];
    } else {
      [self lookUpProfiles];
    }
  });
  [_application run];
}

- (void)createProfiles:(NSInteger)count {
  NSArray* existing = [_application availableBrowserContextAttributes];
  ArcBrowserContext* defaultContext = [_application getBrowserContext:@"Default" type:0];
  [defaultContext.history addUrlToHistory:[NSURL URLWithString:@"https://seed.arc-alive.test/"]
                                    title:@"seed"];
  NSInteger missing = count - (NSInteger)MAX(existing.count, 1u);
  if (missing <= 0) {
    [self quitAfter:3];
    return;
  }
  __block NSInteger pending = missing;
  for (NSInteger i = 0; i < missing; ++i) {
    NSString* name = [NSString stringWithFormat:@"Large %ld", (long)i + 1];
    [_application createBrowserContext:name
                              isHidden:NO
                                  type:0
                            completion:^(ArcBrowserContext* context) {
                              Log(@"created %@", context.id.directoryBasename);
                              [context.history
                                  addUrlToHistory:[NSURL URLWithString:@"https://seed.arc-alive.test/"]
                                            title:@"seed"];
                              if (--pending == 0) {
                                [self quitAfter:3];
                              }
                            }
                                 error:nil];
  }
}

- (void)lookUpProfiles {
  for (ArcBrowserContextAttributes* attributes in
       [_application availableBrowserContextAttributes]) {
    double start = Now();
    ArcBrowserContext* context = [_application getBrowserContext:attributes.directoryBasename
                                                            type:0];
    LPContextProbe* probe = [[LPContextProbe alloc] init];
    probe.context = context;
    probe.name = attributes.directoryBasename;
    __weak LPDelegate* weakSelf = self;
    probe.onInitialized = ^{
      [weakSelf maybeFinish];
    };
    [_probes addObject:probe];
    [context.downloads setDelegate:probe];
    [context.history setDelegate:probe];
    [context.preferences addObserver:probe];
    Log(@"context %@ %.3f lookup=%.3f search-engines=%lu", probe.name, Now(), Now() - start,
        (unsigned long)[context.preferences getSearchEngines].count);
  }
  if (_initialized && !_firstContents) {
    [self openFirstContents];
  }
}

- (void)didInitializeBrowserProcess {
  Log(@"did-initialize %.3f", Now());
  _initialized = YES;
  g_maxStall = 0;
  g_stallResetAt = Now();
  if (!Option(@"lp-create", nil) && _probes.count) {
    [self openFirstContents];
  }
}

- (void)openFirstContents {
  double start = Now();
  ArcBrowserContext* context = _probes.firstObject.context;
  _browser = [_application createBrowser:context
                             withDelegate:nil
                                forWindow:NSUUID.UUID.UUIDString];
  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600)
                                        styleMask:NSWindowStyleMaskTitled
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
  _window.releasedWhenClosed = NO;
  [_browser setWindow:_window];
  _firstContents =
      [_browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  _firstContents.nativeView.frame = _window.contentView.bounds;
  [_window.contentView addSubview:_firstContents.nativeView];
  [_window orderFront:nil];
  [_firstContents.navigationController
                 load:[NSURL URLWithString:@"data:text/html,<title>lp-ready</title>ready"]
      initiatorOrigin:nil];
  Log(@"first-contents-created %.3f took=%.3f", Now(), Now() - start);
  [self waitForFirstContents];
}

- (void)waitForFirstContents {
  if ([_firstContents.title isEqualToString:@"lp-ready"] && !_firstContents.isLoading) {
    Log(@"first-contents-ready %.3f", Now());
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC),
                 dispatch_get_main_queue(), ^{
                   [self waitForFirstContents];
                 });
}

- (void)maybeFinish {
  for (LPContextProbe* probe in _probes) {
    if (!probe.downloadsInitialized) {
      return;
    }
  }
  if (_finishing) {
    return;
  }
  _finishing = YES;
  Log(@"all-downloads-initialized %.3f", Now());
  double pendingPing = atomic_load(&g_pingPostedAt);
  double pending = pendingPing > 0 ? Now() - MAX(pendingPing, g_stallResetAt) : 0;
  Log(@"startup-max-stall %.3f at %.3f", MAX(g_maxStall, pending),
      pending > g_maxStall ? Now() : g_maxStallAt);
  for (LPContextProbe* probe in _probes) {
    double start = Now();
    NSUInteger engagement = [probe.context.metrics getAllSiteEngagementDetails].count;
    NSUInteger engines = [probe.context.preferences getSearchEngines].count;
    ArcSearchEngine* defaultEngine = [probe.context.preferences getDefaultSearchEngine];
    NSUInteger bookmarks = [probe.context getBookmarksTree].liveChildren.count;
    Log(@"reads %@ %.3f engagement=%lu search-engines=%lu default=%@ bookmark-roots=%lu took=%.3f",
        probe.name, start, (unsigned long)engagement, (unsigned long)engines,
        defaultEngine.keyword, (unsigned long)bookmarks, Now() - start);
  }
  g_maxStall = 0;
  g_stallResetAt = Now();
  [self quitAfter:Option(@"lp-settle", @"5").doubleValue];
}

- (void)quitAfter:(double)seconds {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   Log(@"settled-max-stall %.3f at %.3f", g_maxStall, g_maxStallAt);
                   Log(@"quit %.3f", Now());
                   NSUInteger now = [self->_application tryToTerminate:^(NSUInteger decision) {
                     exit(0);
                   }];
                   if (now == 1) {
                     exit(0);
                   }
                 });
}

- (void)didConnectToNetworkProcess {
}

- (void)didReceiveGPUInfoUpdate:(BOOL)gPUInfoUpdate {
}

- (void)didQuitRunLoop {
}

- (void)didCreateNewBrowser:(ArcBrowser*)createNewBrowser {
}

- (void)didCloseBrowser:(NSString*)closeBrowser
         forBrowserContextID:(ArcBrowserContextID*)browserContextID
                      ofType:(NSInteger)type
    withRestorationSessionID:(ArcSessionID*)restorationSessionID {
}

- (void)didReceiveGPUCrashNotification:(int)gPUCrashNotification
                     withFallbackCount:(int)fallbackCount {
}

- (void)didChangeBrowserContextAttributes:
    (ArcBrowserContextAttributes*)browserContextAttributes {
}

- (void)didRequestDevToolsDebugging:(ArcDevToolsConnectionDialog*)devToolsDebugging {
}

@end

int main(int argc, const char** argv) {
  @autoreleasepool {
    g_launchTime = ProcessStartTime();
    [LPApplication sharedApplication];
    LPDelegate* delegate = [[LPDelegate alloc] init];
    NSApp.delegate = delegate;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [NSApp run];
  }
  return 0;
}
