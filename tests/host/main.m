// Minimal stand-in for the Arc app's boot path (spec/boot-and-process-model.md
// section 5, runtime-observations.md section 7.3): a host-owned NSApplication
// subclass, ArcBrowserApplication init/initialize/run from the app delegate,
// then a browser window whose web contents loads a URL.
//
// Options: --host-url=<url> (default https://example.com),
//          --host-profile-path=<dir>, --host-screenshot=<png path>,
//          --host-quit-after=<seconds after the first finished load>,
//          --host-scenario=<name>[,<name>...] (scenario_*.m, run in order after
//          the first finished load; the host quits when the last one is done),
//          --host-quit-run-loop (quitRunLoopOnTermination YES).

#import <AppKit/AppKit.h>

#import "host.h"

@protocol CrAppProtocol
- (BOOL)isHandlingSendEvent;
@end

@protocol CrAppControlProtocol <CrAppProtocol>
- (void)setHandlingSendEvent:(BOOL)handlingSendEvent;
@end

void HostLog(NSString* format, ...) {
  va_list args;
  va_start(args, format);
  NSString* message = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  fprintf(stderr, "[host %.3f] %s\n", NSProcessInfo.processInfo.systemUptime,
          message.UTF8String);
}

NSString* HostOption(NSString* name, NSString* fallback) {
  NSString* prefix = [NSString stringWithFormat:@"--%@=", name];
  for (NSString* arg in NSProcessInfo.processInfo.arguments) {
    if ([arg hasPrefix:prefix]) {
      return [arg substringFromIndex:prefix.length];
    }
  }
  return fallback;
}

@interface HostApplication : NSApplication <CrAppControlProtocol>
@end

@implementation HostApplication {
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

- (BOOL)sendAction:(SEL)action to:(id)target from:(id)sender {
  BOOL wasHandling = _handlingSendEvent;
  _handlingSendEvent = YES;
  __block BOOL handled = NO;
  CallWithEHFrame(^{
    handled = [super sendAction:action to:target from:sender];
  });
  _handlingSendEvent = wasHandling;
  return handled;
}

- (NSEvent*)nextEventMatchingMask:(NSEventMask)mask
                        untilDate:(NSDate*)expiration
                           inMode:(NSRunLoopMode)mode
                          dequeue:(BOOL)deqFlag {
  __block NSEvent* event = nil;
  CallWithEHFrame(^{
    event = [super nextEventMatchingMask:mask
                               untilDate:expiration
                                  inMode:mode
                                 dequeue:deqFlag];
  });
  return event;
}

@end

static NSMutableDictionary<NSString*, NSValue*>* Scenarios(void) {
  static NSMutableDictionary<NSString*, NSValue*>* scenarios;
  if (!scenarios) {
    scenarios = [NSMutableDictionary dictionary];
  }
  return scenarios;
}

void HostRegisterScenario(NSString* name, HostScenario scenario) {
  Scenarios()[name] = [NSValue valueWithPointer:(const void*)scenario];
}

static int g_failures;

void HostExpect(BOOL condition, NSString* format, ...) {
  va_list args;
  va_start(args, format);
  NSString* message = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  if (!condition) {
    g_failures++;
  }
  HostLog(@"%@ %@", condition ? @"CHECK ok  " : @"CHECK FAIL", message);
}

NSString* HostTestsDir(void) {
  NSString* root = [[[NSBundle.mainBundle.bundlePath stringByDeletingLastPathComponent]
      stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
  return [root stringByAppendingPathComponent:@"tests/host"];
}

void HostAfter(NSTimeInterval seconds, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), block);
}

void HostWaitUntil(NSTimeInterval timeout, BOOL (^condition)(void),
                   void (^done)(BOOL satisfied)) {
  NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
  __block void (^poll)(void);
  void (^pollBlock)(void) = ^{
    if (condition()) {
      done(YES);
      poll = nil;
    } else if (deadline.timeIntervalSinceNow < 0) {
      done(NO);
      poll = nil;
    } else {
      void (^again)(void) = poll;
      HostAfter(0.1, again);
    }
  };
  poll = pollBlock;
  pollBlock();
}

@implementation HostDelegate {
  BOOL _finishedFirstLoad;
  NSMutableArray<NSString*>* _pendingScenarios;
}

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
  NSString* profilePath = HostOption(
      @"host-profile-path",
      [NSHomeDirectory()
          stringByAppendingPathComponent:
              @"Library/Application Support/ArcAliveTestHost"]);
  [NSFileManager.defaultManager createDirectoryAtPath:profilePath
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  NSArray<NSString*>* argv = NSProcessInfo.processInfo.arguments;
  HostLog(@"application support path: %@", profilePath);

  ArcBrowserApplicationConfiguration* configuration =
      [[ArcBrowserApplicationConfiguration alloc]
                                    init:(int)argv.count
                                    argv:argv
                             profilePath:profilePath
                           applicationID:0
                            isProduction:NO
                sessionRestorationPolicy:0
          shouldLoadAllProfilesAtStartup:NO
                quitRunLoopOnTermination:HostOption(@"host-quit-run-loop", nil) != nil
                   userDefaultsSuiteName:nil];
  _application = [[ArcBrowserApplication alloc] init:self];
  [_application setNotificationCenter:self];
  [_application setHistogramSamplesDelegate:nil];
  NSInteger result = [_application initialize:configuration];
  HostLog(@"initialize: -> %ld", (long)result);
  if (result != 0) {
    [NSApp terminate:nil];
    return;
  }
  BOOL accessibilityAtBoot = HostOption(@"host-ax-at-boot", nil) != nil ||
                             NSWorkspace.sharedWorkspace.isVoiceOverEnabled;
  HostLog(@"accessibility at boot: %d", accessibilityAtBoot);
  if (accessibilityAtBoot) {
    [_application enableAccessibilityForScreenReader];
    HostEarlyAccessibilityReads(_application);
  } else {
    [_application disableAccessibility];
  }
  [_application setFeatureEnabled:0 enabled:NO];
  HostLog(@"isEncryptionAvailable -> %d", _application.isEncryptionAvailable);
  [_application getNonDefaultFlags:^(NSArray* flags) {
    HostLog(@"getNonDefaultFlags: completion with %lu flags",
            (unsigned long)flags.count);
  }];
  [_application setAccessibilityObserver:HostAccessibilityRecorder()];

  // Arc looks up its profile from inside -run, before
  // didInitializeBrowserProcess arrives (runtime-observations.md 7.3).
  dispatch_async(dispatch_get_main_queue(), ^{
    [self lookUpProfile];
  });

  HostLog(@"run: enter, version %@", _application.version);
  NSInteger exitCode = [_application run];
  HostLog(@"run: returned %ld", (long)exitCode);
}

- (void)lookUpProfile {
  NSArray* attributes = [_application availableBrowserContextAttributes];
  HostLog(@"availableBrowserContextAttributes: %lu entries",
          (unsigned long)attributes.count);
  _context = [_application getBrowserContext:@"Default" type:0];
  HostLog(@"getBrowserContext:Default -> %@ (%@, \"%@\")", _context,
          _context.id.directoryBasename, _context.userVisibleName);
}

- (void)openBrowserWindow {
  if (!_context) {
    [self lookUpProfile];
  }
  if (!_context) {
    HostLog(@"no browser context; giving up");
    return;
  }
  NSString* windowIdentifier = NSUUID.UUID.UUIDString;
  _browser = [_application createBrowser:_context
                            withDelegate:nil
                               forWindow:windowIdentifier];
  [_browser setDelegate:(id<ArcBrowserDelegate>)self];

  _window = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(120, 120, 1100, 760)
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                          NSWindowStyleMaskResizable |
                          NSWindowStyleMaskMiniaturizable
                  backing:NSBackingStoreBuffered
                    defer:NO];
  _window.releasedWhenClosed = NO;
  _window.title = @"arc-alive test host";
  [_browser setWindow:_window];
  _browser.windowIdentifier = windowIdentifier;

  ArcWebContentsConfiguration* config =
      [[ArcWebContentsConfiguration alloc] init];
  config.foreground = NO;
  config.untracked = NO;
  config.initiallyHidden = YES;
  config.forcedViewSize = CGSizeZero;
  _webContents = [_browser createWebContents:config];
  HostLog(@"createWebContents: -> %@ session %ld", _webContents,
          (long)_webContents.sessionId.identifier);
  [self observeWebContents];
  [_webContents setNavigationDelegate:self];
  [_webContents.navigationController addObserver:self];

  NSView* view = _webContents.nativeView;
  view.frame = _window.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [_window.contentView addSubview:view];
  [_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];

  NSURL* url = [NSURL URLWithString:HostOption(@"host-url", @"https://example.com")];
  ArcNavigation* navigation =
      [_webContents.navigationController load:url initiatorOrigin:nil];
  HostLog(@"load %@ -> %@", url, navigation.url);
}

- (void)observeWebContents {
  NSKeyValueObservingOptions options =
      NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial;
  for (NSString* keyPath in @[
         @"title", @"url", @"isLoading", @"loadProgress", @"canGoBack",
         @"navigationID", @"visibility", @"isReadyToDisplay"
       ]) {
    [_webContents addObserver:self
                   forKeyPath:keyPath
                      options:options
                      context:nil];
  }
}

- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  id value = change[NSKeyValueChangeNewKey];
  HostLog(@"KVO %@ = %@", keyPath, value);
  if ([keyPath isEqualToString:@"title"] && [value isKindOfClass:NSString.class] &&
      [value length]) {
    _window.title = [NSString stringWithFormat:@"%@ - arc-alive test host", value];
  }
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)sender {
  if (!_application) {
    return NSTerminateNow;
  }
  NSUInteger decision = [_application tryToTerminate:^(NSUInteger later) {
    HostLog(@"tryToTerminate: deferred decision %lu", (unsigned long)later);
    [NSApp replyToApplicationShouldTerminate:later == NSTerminateNow];
  }];
  HostLog(@"tryToTerminate: -> %lu", (unsigned long)decision);
  return (NSApplicationTerminateReply)decision;
}

static void DumpLayers(CALayer* layer, int depth) {
  HostLog(@"%*s%@ frame=%@ hidden=%d contents=%@ opacity=%.2f", depth * 2, "",
          layer.class, NSStringFromRect(NSRectFromCGRect(layer.frame)),
          layer.hidden, layer.contents ? @"yes" : @"no", layer.opacity);
  for (CALayer* sublayer in layer.sublayers) {
    DumpLayers(sublayer, depth + 1);
  }
}

static void DumpViews(NSView* view, int depth) {
  HostLog(@"%*s%@ frame=%@ hidden=%d wantsLayer=%d", depth * 2, "", view.class,
          NSStringFromRect(view.frame), view.hidden, view.wantsLayer);
  for (NSView* subview in view.subviews) {
    DumpViews(subview, depth + 1);
  }
}

- (void)saveScreenshots {
  if (HostOption(@"host-dump-views", nil)) {
    DumpViews(_window.contentView, 0);
    DumpLayers(_window.contentView.layer, 0);
  }
  NSString* path = HostOption(@"host-screenshot", nil);
  if (!path) {
    return;
  }
  CGWindowID windowID = (CGWindowID)_window.windowNumber;
  NSTask* task = [NSTask
      launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"]
                          arguments:@[
                            @"-x", @"-o",
                            [NSString stringWithFormat:@"-l%u", windowID], path
                          ]
                              error:nil
                 terminationHandler:nil];
  [task waitUntilExit];
  HostLog(@"window screenshot (screencapture -l%u) -> %@ status %d", windowID,
          path, task.terminationStatus);

  NSString* viewportPath =
      [[path stringByDeletingPathExtension] stringByAppendingString:@"-viewport.png"];
  [_webContents captureViewport:^(NSImage* image) {
    NSBitmapImageRep* rep =
        image ? [[NSBitmapImageRep alloc]
                    initWithCGImage:[image CGImageForProposedRect:nil
                                                          context:nil
                                                            hints:nil]]
              : nil;
    NSData* png = [rep representationUsingType:NSBitmapImageFileTypePNG
                                    properties:@{}];
    BOOL ok = [png writeToFile:viewportPath atomically:YES];
    HostLog(@"captureViewport: %@ -> %@ (%@)",
            image ? NSStringFromSize(image.size) : @"nil", viewportPath,
            ok ? @"written" : @"failed");
  }];
}

- (void)runNextScenario {
  if (!_pendingScenarios.count) {
    [self logChildProcesses];
    HostLog(@"scenarios finished, %d check(s) failed", g_failures);
    HostAfter(0.5, ^{
      [NSApp terminate:nil];
    });
    return;
  }
  NSString* name = _pendingScenarios.firstObject;
  [_pendingScenarios removeObjectAtIndex:0];
  HostScenario scenario = (HostScenario)Scenarios()[name].pointerValue;
  if (!scenario) {
    HostExpect(NO, @"scenario %@ exists", name);
    [self runNextScenario];
    return;
  }
  HostLog(@"scenario %@: start", name);
  scenario(self, ^{
    HostLog(@"scenario %@: done", name);
    [self runNextScenario];
  });
}

- (void)logChildProcesses {
  NSPipe* pipe = [NSPipe pipe];
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/bin/ps"];
  task.arguments = @[ @"-axo", @"ppid=,command=" ];
  task.standardOutput = pipe;
  [task launchAndReturnError:nil];
  NSData* data = [pipe.fileHandleForReading readDataToEndOfFile];
  [task waitUntilExit];
  NSString* output = [[NSString alloc] initWithData:data
                                           encoding:NSUTF8StringEncoding];
  int pid = NSProcessInfo.processInfo.processIdentifier;
  for (NSString* line in [output componentsSeparatedByString:@"\n"]) {
    NSString* trimmed = [line stringByTrimmingCharactersInSet:
                                  NSCharacterSet.whitespaceCharacterSet];
    if ([trimmed hasPrefix:[NSString stringWithFormat:@"%d ", pid]]) {
      HostLog(@"child: %@", [trimmed substringFromIndex:[NSString
                                stringWithFormat:@"%d ", pid].length]);
    }
  }
}

- (void)recordHostEvent:(NSString*)event {
  if (!_hostEvents) {
    _hostEvents = [NSMutableArray array];
    _hostEventTimes = [NSMutableArray array];
  }
  [_hostEvents addObject:event];
  [_hostEventTimes addObject:@(NSProcessInfo.processInfo.systemUptime)];
}

// ArcWebContentsNavigationDelegate

- (NSInteger)webContents:(ArcWebContents*)webContents
    decidePolicyForNavigationAction:(ArcNavigationAction*)navigationAction {
  if (!_navigationActions) {
    _navigationActions = [NSMutableArray array];
  }
  [_navigationActions addObject:navigationAction];
  return navigationAction.navigationDisposition;
}

// ArcBrowserApplicationDelegate

- (void)didInitializeBrowserProcess {
  HostLog(@"<- didInitializeBrowserProcess");
  [self openBrowserWindow];
}

- (void)didConnectToNetworkProcess {
  HostLog(@"<- didConnectToNetworkProcess");
}

- (void)didReceiveGPUInfoUpdate:(BOOL)gPUInfoUpdate {
  HostLog(@"<- didReceiveGPUInfoUpdate: %d", gPUInfoUpdate);
}

- (void)didQuitRunLoop {
  HostLog(@"<- didQuitRunLoop");
}

- (void)didCreateNewBrowser:(ArcBrowser*)createNewBrowser {
  HostLog(@"<- didCreateNewBrowser: type %ld", (long)createNewBrowser.type);
  if (!_engineBrowsers) {
    _engineBrowsers = [NSMutableArray array];
  }
  [_engineBrowsers addObject:createNewBrowser];
  if (_newBrowserHandler) {
    _newBrowserHandler(createNewBrowser);
  }
}

- (void)didCloseBrowser:(NSString*)closeBrowser
         forBrowserContextID:(ArcBrowserContextID*)browserContextID
                      ofType:(NSInteger)type
    withRestorationSessionID:(ArcSessionID*)restorationSessionID {
  HostLog(@"<- didCloseBrowser: %@", closeBrowser);
  [self recordHostEvent:[NSString stringWithFormat:@"closeBrowser:%ld", (long)type]];
  if (_closeBrowserHandler) {
    _closeBrowserHandler(closeBrowser, type, restorationSessionID);
  }
}

- (void)browser:(ArcBrowser*)browser
    didChangeFullscreenState:(BOOL)fullscreenState
                 initiatedBy:(NSInteger)initiatedBy {
  HostLog(@"<- didChangeFullscreenState: %d by %ld", fullscreenState,
          (long)initiatedBy);
  [self recordHostEvent:[NSString stringWithFormat:@"fullscreen:%d:%ld",
                                  fullscreenState, (long)initiatedBy]];
}

- (void)didReceiveGPUCrashNotification:(int)gPUCrashNotification
                     withFallbackCount:(int)fallbackCount {
}

- (void)didChangeBrowserContextAttributes:
    (ArcBrowserContextAttributes*)browserContextAttributes {
}

- (void)didRequestDevToolsDebugging:
    (ArcDevToolsConnectionDialog*)devToolsDebugging {
}

// ArcNotificationCenter

- (void)display:(ArcNotification*)display {
}

- (void)close:(NSString*)close {
}

// ArcWebContentsNavigationObserver

- (void)webContents:(ArcWebContents*)webContents
    didStartProvisionalNavigation:(ArcNavigation*)provisionalNavigation {
  HostLog(@"<- didStartProvisionalNavigation: %@", provisionalNavigation.url);
}

- (void)webContents:(ArcWebContents*)webContents
    didCommitNavigation:(ArcNavigation*)commitNavigation {
  HostLog(@"<- didCommitNavigation: %@ (%ld)", commitNavigation.url,
          (long)commitNavigation.responseStatusCode);
}

- (void)webContents:(ArcWebContents*)webContents
    didFinishNavigation:(ArcNavigation*)navigation {
  HostLog(@"<- didFinishNavigation: %@", navigation.url);
  if (_finishedFirstLoad) {
    return;
  }
  _finishedFirstLoad = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   [self saveScreenshots];
                 });
  NSString* scenarioList = HostOption(@"host-scenario", nil);
  if (scenarioList.length) {
    _pendingScenarios =
        [[scenarioList componentsSeparatedByString:@","] mutableCopy];
    HostAfter(1.0, ^{
      [self runNextScenario];
    });
    return;
  }
  NSString* quitAfter = HostOption(@"host-quit-after", nil);
  if (quitAfter) {
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)(quitAfter.doubleValue * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
          HostLog(@"quitting");
          [NSApp terminate:nil];
        });
  }
}

- (void)webContents:(ArcWebContents*)webContents
    didReceiveServerRedirectForProvisionalNavigation:
        (ArcNavigation*)provisionalNavigation {
}

- (void)webContents:(ArcWebContents*)webContents
    didFailNavigation:(ArcNavigation*)navigation {
  HostLog(@"<- didFailNavigation: %@", navigation.url);
}

- (void)webContents:(ArcWebContents*)webContents
    didFailProvisionalNavigation:(ArcNavigation*)provisionalNavigation
                       withError:(NSError*)error {
  HostLog(@"<- didFailProvisionalNavigation: %@ %@", provisionalNavigation.url,
          error);
}

- (void)webContents:(ArcWebContents*)webContents
    didStartInPageNavigation:(ArcNavigation*)pageNavigation {
}

- (void)webContents:(ArcWebContents*)webContents
    didFinishInPageNavigation:(ArcNavigation*)pageNavigation {
}

@end

int main(int argc, const char** argv) {
  @autoreleasepool {
    [HostApplication sharedApplication];
    NSMenu* menu = [[NSMenu alloc] init];
    NSMenuItem* appItem = [[NSMenuItem alloc] init];
    NSMenu* appMenu = [[NSMenu alloc] init];
    [appMenu addItemWithTitle:@"Quit arc-alive test host"
                       action:@selector(terminate:)
                keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    [menu addItem:appItem];
    NSApp.mainMenu = menu;
    HostDelegate* delegate = [[HostDelegate alloc] init];
    NSApp.delegate = delegate;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSApp run];
  }
  return 0;
}
