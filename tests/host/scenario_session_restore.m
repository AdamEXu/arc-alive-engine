// Integration report 039: with ArcFeature 7 (use-session-restoration-writer)
// on, the app keeps a regular profile's browsers in a session-restoration
// state until the engine reports restore progress for that profile. Stock
// sends didSkipRestoringSession: once per browser created on a regular
// context, on the main thread after the create call returned, never for an
// off-the-record context and nothing at all with feature 7 off.

#import "host.h"

@interface SessionRestoreEvent : NSObject
@property(nonatomic, copy) NSString* selector;
@property(nonatomic, strong) ArcBrowserContext* context;
@property(nonatomic) BOOL mainThread;
@property(nonatomic) BOOL afterCreateReturned;
@property(nonatomic) BOOL afterDelegateSet;
@end

@implementation SessionRestoreEvent
@end

@interface SessionRestoreRecorder : NSObject
@property(nonatomic, strong) NSMutableArray<SessionRestoreEvent*>* events;
@property(nonatomic, strong) NSMutableArray<NSString*>* sequence;
@property(nonatomic) BOOL createReturned;
@property(nonatomic) BOOL delegateSet;
@end

@implementation SessionRestoreRecorder

- (void)record:(NSString*)selector context:(ArcBrowserContext*)context {
  SessionRestoreEvent* event = [[SessionRestoreEvent alloc] init];
  event.selector = selector;
  event.context = context;
  event.mainThread = NSThread.isMainThread;
  event.afterCreateReturned = _createReturned;
  event.afterDelegateSet = _delegateSet;
  [_events addObject:event];
  [_sequence addObject:selector];
}

- (void)didStartRestoringSession:(ArcBrowserContext*)context {
  [self record:@"didStartRestoringSession:" context:context];
}

- (void)didFinishRestoringSession:(ArcBrowserContext*)context {
  [self record:@"didFinishRestoringSession:" context:context];
}

- (void)didSkipRestoringSession:(ArcBrowserContext*)context {
  [self record:@"didSkipRestoringSession:" context:context];
}

@end

@interface SessionRestoreWindow : NSObject
@property(nonatomic, strong) NSMutableArray<NSString*>* sequence;
@property(nonatomic, strong) ArcWebContents* restored;
@property(nonatomic) NSInteger restoredId;
@property(nonatomic) NSInteger closedId;
@property(nonatomic) BOOL loadingAtAnnounce;
@property(nonatomic) NSInteger loadingStarts;
@property(nonatomic, copy) void (^onRestore)(ArcWebContents* contents);
@end

@implementation SessionRestoreWindow

- (void)browser:(ArcBrowser*)browser
    didRestoreWebContents:(ArcWebContents*)restoreWebContents
            withSessionId:(ArcSessionID*)sessionId {
  [_sequence addObject:@"didRestoreWebContents"];
  _restored = restoreWebContents;
  _restoredId = sessionId.identifier;
  _loadingAtAnnounce = restoreWebContents.isLoading;
  [restoreWebContents addObserver:self
                       forKeyPath:@"isLoading"
                          options:NSKeyValueObservingOptionNew
                          context:nil];
  if (_onRestore) {
    _onRestore(restoreWebContents);
  }
}

- (void)browser:(ArcBrowser*)browser
    didCreateNewWebContents:(ArcWebContents*)createNewWebContents
                   isActive:(BOOL)active {
}

- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  if ([change[NSKeyValueChangeNewKey] boolValue]) {
    _loadingStarts++;
  }
}

- (void)webContents:(ArcWebContents*)webContents
    didCloseWithSessionID:(ArcSessionID*)sessionID {
  _closedId = sessionID.identifier;
}

@end

static SessionRestoreRecorder* g_restoreRecorder;
static SessionRestoreWindow* g_restoreWindowDelegate;
static NSMutableArray<ArcBrowser*>* g_restoreBrowsers;
static NSTask* g_restoreServer;

static void SessionRestoreSetFeatures(HostDelegate* host, BOOL reader, BOOL writer) {
  [host.application setFeatureEnabled:6 enabled:reader];
  [host.application setFeatureEnabled:7 enabled:writer];
}

static void SessionRestoreCreate(HostDelegate* host, ArcBrowserContext* context,
                                 BOOL popup, NSString* name,
                                 void (^done)(NSArray<SessionRestoreEvent*>* events)) {
  SessionRestoreRecorder* recorder = g_restoreRecorder;
  NSUInteger before = recorder.events.count;
  recorder.createReturned = NO;
  recorder.delegateSet = NO;
  ArcBrowser* browser =
      popup ? [host.application createPopupBrowser:context withDelegate:nil]
            : [host.application createBrowser:context
                                 withDelegate:nil
                                    forWindow:NSUUID.UUID.UUIDString];
  recorder.createReturned = YES;
  HostExpect(browser != nil, @"%@: the browser is created", name);
  HostExpect(recorder.events.count == before,
             @"%@: nothing is reported inside the create call", name);
  [browser setDelegate:(id<ArcBrowserDelegate>)g_restoreWindowDelegate];
  recorder.delegateSet = YES;
  if (browser) {
    [g_restoreBrowsers addObject:browser];
  }
  HostAfter(1.0, ^{
    done([recorder.events
        subarrayWithRange:NSMakeRange(before, recorder.events.count - before)]);
  });
}

static void SessionRestoreExpectSkip(NSString* name, NSArray<SessionRestoreEvent*>* events,
                                     ArcBrowserContext* context) {
  NSMutableArray<NSString*>* selectors = [NSMutableArray array];
  for (SessionRestoreEvent* event in events) {
    [selectors addObject:event.selector];
  }
  SessionRestoreEvent* event = events.firstObject;
  HostExpect(events.count == 1 &&
                 [event.selector isEqualToString:@"didSkipRestoringSession:"],
             @"%@: exactly one didSkipRestoringSession: within 1 s and no other "
             @"restore call (%@)",
             name, [selectors componentsJoinedByString:@", "]);
  HostExpect(event != nil && event.context == context,
             @"%@: the argument is the context the browser was created on", name);
  HostExpect(event != nil && event.mainThread,
             @"%@: delivered on the main thread", name);
  HostExpect(event != nil && event.afterCreateReturned && event.afterDelegateSet,
             @"%@: delivered after the create call returned and the browser's "
             @"delegate was set",
             name);
}

static void SessionRestoreExpectNone(NSString* name, NSArray<SessionRestoreEvent*>* events) {
  NSMutableArray<NSString*>* selectors = [NSMutableArray array];
  for (SessionRestoreEvent* event in events) {
    [selectors addObject:event.selector];
  }
  HostExpect(events.count == 0, @"%@: no restore call within 1 s (%@)", name,
             [selectors componentsJoinedByString:@", "]);
}

static void SessionRestoreCloseAll(NSUInteger index, dispatch_block_t done) {
  if (index >= g_restoreBrowsers.count) {
    [g_restoreBrowsers removeAllObjects];
    done();
    return;
  }
  [g_restoreBrowsers[index] tryToCloseSkipBeforeUnloadHandlers:YES
                                                       callback:^(NSInteger result) {
                                                         SessionRestoreCloseAll(index + 1,
                                                                                done);
                                                       }];
}

static NSURL* SessionRestoreStartServer(int port) {
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-session-restore-pages"];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [@"<html><head><title>Session restore</title></head>"
   @"<body style='margin:0;background:#2980b9'>restored</body></html>"
      writeToFile:[root stringByAppendingPathComponent:@"page.html"]
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", port], @"--bind",
    @"127.0.0.1", @"--directory", root
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  g_restoreServer = task;
  return [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/page.html",
                                                         port]];
}

static void SessionRestoreReopen(HostDelegate* host, NSWindow* window,
                                 dispatch_block_t done) {
  NSString* name = @"reopen with features 6 and 7";
  SessionRestoreSetFeatures(host, YES, YES);
  NSURL* url = SessionRestoreStartServer(8794);
  SessionRestoreWindow* w = g_restoreWindowDelegate;
  NSMutableArray<NSString*>* sequence = g_restoreRecorder.sequence;
  [sequence removeAllObjects];
  [sequence addObject:@"createBrowser"];
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  [browser setDelegate:(id<ArcBrowserDelegate>)w];
  [browser setWindow:window];
  [g_restoreBrowsers addObject:browser];
  ArcWebContents* tab =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [tab setUIDelegate:(id<ArcWebContentsUIDelegate>)w];
  NSView* view = tab.nativeView;
  view.frame = window.contentView.bounds;
  [window.contentView addSubview:view];
  tab.visibility = 2;
  [tab.navigationController load:url initiatorOrigin:nil];
  HostWaitUntil(
      20,
      ^BOOL {
        return !tab.isLoading && [tab.url isEqual:url];
      },
      ^(BOOL loaded) {
        HostExpect(loaded, @"%@: the tab loads %@", name, url);
        [tab.nativeView removeFromSuperview];
        [tab close];
        NSInteger restoreId = w.closedId;
        HostExpect(restoreId > 0, @"%@: closing the tab gives a restore id", name);
        w.onRestore = ^(ArcWebContents* contents) {
          NSView* restoredView = contents.nativeView;
          restoredView.frame = window.contentView.bounds;
          [window.contentView addSubview:restoredView];
          contents.visibility = 2;
        };
        [browser restoreWebContentsWithSessionId:[[ArcSessionID alloc]
                                                     initWithID:restoreId]];
        HostWaitUntil(
            20,
            ^BOOL {
              ArcWebContents* contents = w.restored;
              return contents && !contents.isLoading && contents.isReadyToDisplay &&
                     [contents.url isEqual:url];
            },
            ^(BOOL shown) {
              w.onRestore = nil;
              NSUInteger skip = [sequence indexOfObject:@"didSkipRestoringSession:"];
              NSUInteger restore = [sequence indexOfObject:@"didRestoreWebContents"];
              HostExpect(skip != NSNotFound && restore != NSNotFound && skip < restore,
                         @"%@: didSkipRestoringSession: arrives before "
                         @"didRestoreWebContents:withSessionId: (%@)",
                         name, [sequence componentsJoinedByString:@", "]);
              HostExpect(w.restoredId == restoreId,
                         @"%@: the restore is announced with id %ld (got %ld)", name,
                         (long)restoreId, (long)w.restoredId);
              HostExpect(w.loadingAtAnnounce || w.loadingStarts > 0,
                         @"%@: the restored contents starts loading", name);
              HostExpect(shown,
                         @"%@: the restored contents loads and is ready to display "
                         @"(url %@, loading %d, ready %d)",
                         name, w.restored.url, w.restored.isLoading,
                         w.restored.isReadyToDisplay);
              [w.restored removeObserver:w forKeyPath:@"isLoading"];
              [w.restored.nativeView removeFromSuperview];
              [g_restoreServer terminate];
              g_restoreServer = nil;
              done();
            });
      });
}

HOST_SCENARIO(session_restore) {
  ArcBrowserApplication* app = host.application;
  SessionRestoreRecorder* recorder = [[SessionRestoreRecorder alloc] init];
  recorder.events = [NSMutableArray array];
  recorder.sequence = [NSMutableArray array];
  g_restoreRecorder = recorder;
  g_restoreWindowDelegate = [[SessionRestoreWindow alloc] init];
  g_restoreWindowDelegate.sequence = recorder.sequence;
  g_restoreBrowsers = [NSMutableArray array];
  id<ArcBrowserContextDelegate> contextDelegate = (id<ArcBrowserContextDelegate>)recorder;
  ArcBrowserContext* regular = host.context;
  ArcBrowserContext* incognito = [app getBrowserContext:@"Default" type:1];
  [regular setDelegate:contextDelegate];
  [incognito setDelegate:contextDelegate];
  NSWindow* window =
      [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 160, 900, 600)
                                  styleMask:NSWindowStyleMaskTitled
                                    backing:NSBackingStoreBuffered
                                      defer:NO];
  window.releasedWhenClosed = NO;
  [window makeKeyAndOrderFront:nil];

  void (^finish)(ArcBrowserContext*) = ^(ArcBrowserContext* second) {
    SessionRestoreSetFeatures(host, NO, NO);
    SessionRestoreCloseAll(0, ^{
      [regular setDelegate:nil];
      [incognito setDelegate:nil];
      [second setDelegate:nil];
      [window orderOut:nil];
      if (second) {
        NSError* error = nil;
        HostExpect([app deleteBrowserContext:second.id.directoryBasename error:&error],
                   @"session_restore: the second profile is deleted (%@)", error);
      }
      done();
    });
  };

  SessionRestoreSetFeatures(host, YES, YES);
  SessionRestoreCreate(host, regular, NO, @"6+7, first browser", ^(NSArray* first) {
    SessionRestoreExpectSkip(@"6+7, first browser", first, regular);
    SessionRestoreCreate(host, regular, NO, @"6+7, second browser on the same profile", ^(NSArray* again) {
      SessionRestoreExpectSkip(@"6+7, second browser on the same profile", again, regular);
      SessionRestoreCreate(host, regular, YES, @"6+7, popup browser", ^(NSArray* popup) {
        SessionRestoreExpectSkip(@"6+7, popup browser", popup, regular);
        SessionRestoreCreate(host, incognito, NO, @"6+7, off-the-record browser", ^(NSArray* otr) {
          SessionRestoreExpectNone(@"6+7, off-the-record browser", otr);
          SessionRestoreSetFeatures(host, NO, NO);
          SessionRestoreCreate(host, regular, NO, @"6 and 7 off", ^(NSArray* off) {
            SessionRestoreExpectNone(@"6 and 7 off", off);
            SessionRestoreSetFeatures(host, YES, NO);
            SessionRestoreCreate(host, regular, NO, @"6 only", ^(NSArray* reader) {
              SessionRestoreExpectNone(@"6 only", reader);
              SessionRestoreSetFeatures(host, NO, YES);
              SessionRestoreCreate(host, regular, NO, @"7 only", ^(NSArray* writer) {
                SessionRestoreExpectSkip(@"7 only", writer, regular);
                SessionRestoreSetFeatures(host, YES, YES);
                NSError* error = nil;
                BOOL started = [app
                    createBrowserContext:@"Arc Alive Session Restore"
                                isHidden:YES
                                    type:0
                              completion:^(ArcBrowserContext* second) {
                                HostExpect(second != nil && !second.id.isIncognito &&
                                               second != regular,
                                           @"6+7: a second regular profile is created");
                                if (!second) {
                                  finish(nil);
                                  return;
                                }
                                [second setDelegate:contextDelegate];
                                SessionRestoreCreate(
                                    host, second, NO, @"6+7, second profile",
                                    ^(NSArray* other) {
                                      SessionRestoreExpectSkip(@"6+7, second profile",
                                                               other, second);
                                      SessionRestoreReopen(host, window, ^{
                                        finish(second);
                                      });
                                    });
                              }
                                   error:&error];
                HostExpect(started, @"6+7: createBrowserContext: accepted (%@)", error);
                if (!started) {
                  finish(nil);
                }
              });
            });
          });
        });
      });
    });
  });
}
