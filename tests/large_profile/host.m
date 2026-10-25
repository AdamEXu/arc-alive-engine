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
  double _lastTick;
  double _maxStall;
  double _maxStallAt;
  BOOL _finishing;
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
  if ([_application initialize:configuration] != 0) {
    Log(@"initialize-failed");
    exit(1);
  }
  [_application setFeatureEnabled:0 enabled:NO];
  Log(@"encryption %d", _application.isEncryptionAvailable);
  _probes = [NSMutableArray array];
  _lastTick = Now();
  [NSTimer scheduledTimerWithTimeInterval:0.02
                                  repeats:YES
                                    block:^(NSTimer* timer) {
                                      [self tick];
                                    }];
  dispatch_async(dispatch_get_main_queue(), ^{
    if (create) {
      [self createProfiles:Option(@"lp-create", @"1").integerValue];
    } else {
      [self lookUpProfiles];
    }
  });
  [_application run];
}

- (void)tick {
  double now = Now();
  double stall = now - _lastTick;
  if (stall > _maxStall) {
    _maxStall = stall;
    _maxStallAt = now;
  }
  if (stall > 1.0) {
    Log(@"stall %.3f ending %.3f", stall, now);
  }
  _lastTick = now;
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
}

- (void)didInitializeBrowserProcess {
  Log(@"did-initialize %.3f", Now());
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
  _maxStall = 0;
  _lastTick = Now();
  [self quitAfter:Option(@"lp-settle", @"5").doubleValue];
}

- (void)quitAfter:(double)seconds {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   Log(@"settled-max-stall %.3f at %.3f", self->_maxStall, self->_maxStallAt);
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
