// Value classes, HTTP auth, tracing, context DevTools, PDF text, page info
// dialogs and the remaining application services.

#import "host.h"

@interface AppServicesProbe : NSObject <ArcTracingControllerDelegate,
                                        ArcPerformanceObserver>
@property(nonatomic, strong) NSMutableArray<NSString*>* events;
@property(nonatomic, strong) ArcWebLoginDialog* loginDialog;
@property(nonatomic) BOOL cancelsLoginWhileShowing;
@property(nonatomic, strong) ArcBrowserContextDevTools* contextDevTools;
@property(nonatomic, copy) NSString* tracePath;
@property(nonatomic) BOOL startedOffMain;
@property(nonatomic) NSInteger contextMenus;
@end

@implementation AppServicesProbe

- (instancetype)init {
  if ((self = [super init])) {
    _events = [NSMutableArray array];
  }
  return self;
}

- (void)record:(NSString*)event {
  HostLog(@"<- %@", event);
  [_events addObject:event];
}

- (BOOL)has:(NSString*)event {
  return [_events containsObject:event];
}

- (void)webContents:(ArcWebContents*)webContents
    showWebLoginDialog:(ArcWebLoginDialog*)dialog {
  _loginDialog = dialog;
  [self record:@"showWebLoginDialog"];
  if (_cancelsLoginWhileShowing) {
    [dialog cancel];
  }
}

- (void)webContents:(ArcWebContents*)webContents
    didAutoFillWebLoginDialog:(ArcLoginCredentials*)credentials {
  [self record:@"didAutoFillWebLoginDialog"];
}

- (BOOL)webContents:(ArcWebContents*)webContents
    willShowContextMenu:(ArcMenuModel*)model
            withElement:(ArcContextMenuElementInfo*)element {
  ++_contextMenus;
  [self record:@"willShowContextMenu"];
  return YES;
}

- (void)webContentsDidCloseWebLoginDialog:(ArcWebContents*)webContents {
  [self record:@"didCloseWebLoginDialog"];
}

- (void)browserContext:(ArcBrowserContext*)context
          showDevTools:(ArcBrowserContextDevTools*)devTools
                   for:(NSString*)identifier {
  _contextDevTools = devTools;
  [self record:[@"showDevTools:" stringByAppendingString:identifier ?: @"nil"]];
}

- (void)browserContext:(ArcBrowserContext*)context
      didCloseDevTools:(NSString*)identifier {
  [self record:[@"didCloseDevTools:" stringByAppendingString:identifier ?: @"nil"]];
}

- (void)tracingControllerDidStartTracing:(ArcTracingController*)controller {
  HostExpect([NSThread isMainThread], @"tracing start callback on main");
  [self record:@"traceStarted"];
}

- (void)tracingController:(ArcTracingController*)controller
       didCompleteTracing:(NSString*)path {
  _tracePath = path;
  [self record:@"traceCompleted"];
}

- (void)tracingControllerDidAbortTracing:(ArcTracingController*)controller {
  [self record:@"traceAborted"];
}

- (void)onBatterySaverModeChanged:(BOOL)active {
  [self record:active ? @"batterySaverOn" : @"batterySaverOff"];
}

@end

@interface AppServicesMetricsProbe
    : NSObject <ArcCrashKeysObserver, ArcHistogramSamplesDelegate>
@property(nonatomic, strong) NSMutableDictionary<NSString*, NSString*>* keys;
@property(nonatomic) NSInteger crashKeyCalls;
@property(nonatomic) NSInteger repeatedCrashKeys;
@property(nonatomic, strong) NSMutableArray<ArcHistogramSamples*>* cpu;
@property(nonatomic, strong) NSMutableArray<ArcHistogramSamples*>* memory;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* memoryTimes;
@property(nonatomic, strong) NSMutableSet<NSString*>* emptyKeys;
@end

@implementation AppServicesMetricsProbe

- (instancetype)init {
  if ((self = [super init])) {
    _keys = [NSMutableDictionary dictionary];
    _cpu = [NSMutableArray array];
    _memory = [NSMutableArray array];
    _memoryTimes = [NSMutableArray array];
    _emptyKeys = [NSMutableSet set];
  }
  return self;
}

- (void)onCrashKeyEmitted:(NSString*)key value:(NSString*)value {
  ++_crashKeyCalls;
  if ([_keys[key] isEqualToString:value]) {
    ++_repeatedCrashKeys;
  }
  _keys[key] = value;
  if (!value.length) {
    [_emptyKeys addObject:key];
  }
}

- (void)periodicHistogramSamplesAvailable:(ArcHistogramSamples*)samples {
  if (samples.averageTotalCpuPercent) {
    [_cpu addObject:samples];
  } else {
    [_memory addObject:samples];
    [_memoryTimes addObject:@(NSProcessInfo.processInfo.systemUptime)];
  }
}

- (void)adhocHistogramSamplesAvailable:(ArcAdhocHistogramSamples*)samples {
}

@end

typedef void (^Step)(dispatch_block_t next);

static void RunSteps(NSArray<Step>* steps, NSUInteger index,
                     dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    RunSteps(steps, index + 1, done);
  });
}

static void WaitFor(NSTimeInterval timeout, BOOL (^condition)(void),
                    NSString* what, dispatch_block_t next) {
  HostWaitUntil(timeout, condition, ^(BOOL satisfied) {
    HostExpect(satisfied, @"%@", what);
    next();
  });
}

static NSTask* StartAuthServer(int port) {
  NSString* path = HostTestsDir();
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    [path stringByAppendingPathComponent:@"auth_server.py"],
    [NSString stringWithFormat:@"%d", port]
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  return task;
}

static NSArray<NSWindow*>* VisibleWindows(void) {
  NSMutableArray* windows = [NSMutableArray array];
  for (NSWindow* window in [NSApp windows]) {
    if (window.isVisible) {
      [windows addObject:window];
    }
  }
  return windows;
}

static NSArray<NSWindow*>* NewWindows(NSArray<NSWindow*>* before) {
  NSMutableArray* added = [NSMutableArray array];
  for (NSWindow* window in VisibleWindows()) {
    if (![before containsObject:window]) {
      [added addObject:window];
    }
  }
  return added;
}

static void CheckValueClasses(void) {
  ArcColor* color = [[ArcColor alloc] initWithR:1 g:2 b:3 a:255];
  HostExpect(color.r == 1 && color.g == 2 && color.b == 3 && color.a == 255,
             @"ArcColor keeps its components");
  HostExpect([color isEqual:[[ArcColor alloc] initWithR:1 g:2 b:3 a:255]],
             @"equal ArcColors compare equal");
  ArcColor4f* color4f = [[ArcColor4f alloc] initWithR:0.25f g:0.5f b:0.75f a:1];
  HostExpect(color4f.r == 0.25f && color4f.b == 0.75f && color4f.a == 1,
             @"ArcColor4f keeps its components");
  float values[20];
  for (int i = 0; i < 20; ++i) {
    values[i] = i * 0.5f;
  }
  ArcHSLAMatrix* matrix = [[ArcHSLAMatrix alloc] initWithMatrix:values];
  HostExpect(matrix.m0 == 0 && matrix.m7 == 3.5f && matrix.m19 == 9.5f,
             @"ArcHSLAMatrix copies all 20 values");
  values[7] = 100;
  HostExpect(matrix.m7 == 3.5f, @"ArcHSLAMatrix owns a copy");
}

static void CheckApplicationServices(HostDelegate* host) {
  NSScreen* screen = [NSScreen mainScreen];
  NSInteger displayId =
      [screen.deviceDescription[@"NSScreenNumber"] integerValue];
  NSError* error = nil;
  id frame = [host.application frameForDisplayId:displayId error:&error];
  HostExpect([frame isKindOfClass:[NSValue class]] &&
                 NSEqualRects([frame rectValue], screen.frame),
             @"frameForDisplayId: is the screen frame (%@)", frame);
  error = nil;
  id missing = [host.application frameForDisplayId:-12345 error:&error];
  HostExpect(missing == nil && error != nil,
             @"frameForDisplayId: unknown display gives nil and an error");
  HostExpect([host.application getEnterpriseDeviceID] == nil,
             @"getEnterpriseDeviceID is nil on an unmanaged Mac");
  [host.application setBlockLists:@[ @"list" ]];
  [host.application setArtifactAllowedScriptSources:@[ @"https://a.test" ]];
  HostExpect(YES, @"setBlockLists: and setArtifactAllowedScriptSources: "
                  @"accept values");
}

static void CheckAdBlockInfo(HostDelegate* host, dispatch_block_t next) {
  __block NSString* info = nil;
  __block BOOL returned = NO;
  __block BOOL sync = NO;
  [host.context getAdBlockDebugInfo:nil
                         completion:^(NSString* text) {
                           sync = !returned;
                           info = text;
                         }];
  returned = YES;
  WaitFor(
      5,
      ^BOOL {
        return info != nil;
      },
      @"getAdBlockDebugInfo:completion: answers", ^{
        HostExpect(!sync && [info isEqualToString:@""],
                   @"ad block info is an empty string, asynchronously");
        next();
      });
}

static void CheckCompactBertStub(dispatch_block_t next) {
  ArcAIService* service = [[ArcAIService alloc] init];
  __block NSInteger loadStatus = -100;
  __block NSInteger loadedStatus = -100;
  __block NSInteger classificationStatus = -100;
  __block BOOL loaded = YES;
  __block BOOL emptyClassification = NO;
  __block NSInteger answers = 0;
  __block BOOL onStack = YES;
  void (^answer)(void) = ^{
    ++answers;
    HostExpect([NSThread isMainThread],
               @"compact-Bert callback on the main thread");
    HostExpect(!onStack, @"compact-Bert callbacks are asynchronous");
  };
  [service loadCompactBertClassifier:@"/tmp/no-model"
                      configFilePath:@"/tmp/no-config"
                   maximumTokenCount:16
                          completion:^(NSInteger status) {
                            loadStatus = status;
                            answer();
                          }];
  [service isCompactBertClassifierLoaded:^(BOOL isLoaded, NSInteger status) {
    loaded = isLoaded;
    loadedStatus = status;
    answer();
  }];
  [service getCompactBertClassificationFor:@"text"
                                completion:^(NSArray* classification,
                                             NSInteger status) {
                                  emptyClassification =
                                      [classification isKindOfClass:[NSArray class]] &&
                                      classification.count == 0;
                                  classificationStatus = status;
                                  answer();
                                }];
  onStack = NO;
  WaitFor(
      5,
      ^BOOL {
        return answers == 3;
      },
      @"compact-Bert methods answer", ^{
        HostExpect(loadStatus != -100 && loadStatus != -1,
                   @"loadCompactBertClassifier fails without the ML service "
                   @"(status %ld)",
                   (long)loadStatus);
        HostExpect(!loaded,
                   @"isCompactBertClassifierLoaded answers NO (%ld)",
                   (long)loadedStatus);
        HostExpect(emptyClassification && classificationStatus != -100 &&
                           classificationStatus != -1,
                   @"getCompactBertClassificationFor fails empty without the "
                   @"ML service (status %ld)",
                   (long)classificationStatus);
        next();
      });
}

static NSUInteger CountEvents(AppServicesProbe* probe, NSString* name) {
  NSUInteger count = 0;
  for (NSString* event in probe.events) {
    count += [event isEqualToString:name];
  }
  return count;
}

static ArcWebContents* OpenLoginTab(HostDelegate* host, AppServicesProbe* probe,
                                    int port) {
  ArcWebContents* tab =
      [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [tab setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  tab.nativeView.frame = host.window.contentView.bounds;
  [host.window.contentView addSubview:tab.nativeView];
  NSURL* url = [NSURL
      URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/secret",
                                               port]];
  [tab.navigationController load:url initiatorOrigin:nil];
  return tab;
}

static void CloseLoginTab(ArcWebContents* tab) {
  [tab.nativeView removeFromSuperview];
  [tab close];
}

// Must run before any step signs in: cached credentials suppress the prompt.
static void CheckHTTPAuthTeardown(HostDelegate* host, int port,
                                  dispatch_block_t next) {
  static AppServicesProbe* closing;
  static AppServicesProbe* cancelling;
  closing = [[AppServicesProbe alloc] init];
  cancelling = [[AppServicesProbe alloc] init];
  cancelling.cancelsLoginWhileShowing = YES;
  ArcWebContents* closingTab = OpenLoginTab(host, closing, port);
  WaitFor(
      15,
      ^BOOL {
        return closing.loginDialog != nil;
      },
      @"login prompt shows in the tab that will close", ^{
        ArcWebLoginDialog* dialog = closing.loginDialog;
        CloseLoginTab(closingTab);
        HostAfter(1.0, ^{
          [dialog accept:@"user" with:@"pass"];
          [dialog cancel];
          HostExpect(CountEvents(closing, @"didCloseWebLoginDialog") <= 1,
                     @"closing the tab closes its login prompt at most once "
                     @"(%lu)",
                     (unsigned long)CountEvents(closing,
                                                @"didCloseWebLoginDialog"));
          ArcWebContents* cancelTab = OpenLoginTab(host, cancelling, port);
          WaitFor(
              15,
              ^BOOL {
                return [cancelTab.title isEqualToString:@"denied"];
              },
              @"cancel while the prompt is being shown loads the 401 page", ^{
                HostExpect(
                    CountEvents(cancelling, @"showWebLoginDialog") == 1 &&
                        CountEvents(cancelling, @"didCloseWebLoginDialog") == 1,
                    @"synchronous cancel shows and closes one prompt");
                CloseLoginTab(cancelTab);
                next();
              });
        });
      });
}

static void CheckHTTPAuth(HostDelegate* host, AppServicesProbe* probe,
                          ArcWebContents* tab, int port,
                          dispatch_block_t next) {
  NSURL* url = [NSURL
      URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/secret",
                                               port]];
  [tab.navigationController load:url initiatorOrigin:nil];
  WaitFor(
      15,
      ^BOOL {
        return probe.loginDialog != nil;
      },
      @"401 page sends showWebLoginDialog:", ^{
        ArcWebLoginDialog* first = probe.loginDialog;
        HostExpect([first.authority containsString:@"127.0.0.1"],
                   @"login dialog authority names the server (%@)",
                   first.authority);
        HostExpect(first.isURLPotentiallyTrustworthy && !first.isProxyLogin,
                   @"loopback login is potentially trustworthy, not proxy");
        probe.loginDialog = nil;
        [first cancel];
        WaitFor(
            5,
            ^BOOL {
              return [probe has:@"didCloseWebLoginDialog"];
            },
            @"cancel closes the login dialog", ^{
              [tab.navigationController load:url initiatorOrigin:nil];
              WaitFor(
                  15,
                  ^BOOL {
                    return probe.loginDialog != nil;
                  },
                  @"reload asks again", ^{
                    [probe.loginDialog accept:@"user" with:@"pass"];
                    [first accept:@"late" with:@"answer"];
                    WaitFor(
                        15,
                        ^BOOL {
                          return [tab.title isEqualToString:@"authorized"];
                        },
                        @"accept:with: signs in (title authorized)", ^{
                          NSUInteger closes = 0;
                          for (NSString* event in probe.events) {
                            closes += [event
                                isEqualToString:@"didCloseWebLoginDialog"];
                          }
                          HostExpect(closes == 2,
                                     @"each login dialog closed once (%lu)",
                                     (unsigned long)closes);
                          next();
                        });
                  });
            });
      });
}

static void CheckPDF(ArcWebContents* tab, int port, dispatch_block_t next) {
  NSURL* url = [NSURL
      URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/doc.pdf",
                                               port]];
  [tab.navigationController load:url initiatorOrigin:nil];
  __block int pages = -1;
  __block NSString* text = nil;
  __block int attempts = 0;
  __block BOOL accepted = NO;
  HostWaitUntil(
      20,
      ^BOOL {
        if (!accepted && ++attempts % 5 == 0) {
          accepted = [tab.pdfController
              availablePages:^(int count) {
                pages = count;
              }
                       error:nil];
        }
        return pages >= 0;
      },
      ^(BOOL satisfied) {
        HostExpect(satisfied && pages == 1, @"PDF reports 1 page (%d)", pages);
        NSError* error = nil;
        BOOL ok = [tab.pdfController getAvailableTextOn:0
                                               callback:^(NSString* pageText) {
                                                 text = pageText;
                                               }
                                                  error:&error];
        HostExpect(ok, @"getAvailableTextOn:0 accepted (%@)", error);
        WaitFor(
            10,
            ^BOOL {
              return text != nil;
            },
            @"PDF page text arrives", ^{
              HostExpect([text containsString:@"Hello arc-alive PDF"],
                         @"PDF page text (%@)", text);
              next();
            });
      });
}

static void CheckNotPDF(HostDelegate* host) {
  NSError* error = nil;
  BOOL ok = [host.webContents.pdfController availablePages:^(int count) {
  }
                                                     error:&error];
  HostExpect(!ok && error != nil, @"availablePages on an HTML page fails");
}

static void CheckTracing(HostDelegate* host, AppServicesProbe* probe,
                         dispatch_block_t next) {
  ArcTracingController* tracing = host.application.tracingController;
  NSString* path = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-host.perfetto-trace.gz"];
  [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    ArcTracingController* offMain = host.application.tracingController;
    [offMain setDelegate:probe];
    dispatch_async(dispatch_get_main_queue(), ^{
      HostExpect(offMain == tracing,
                 @"tracingController is the same object off the main thread");
      ArcTracingConfiguration* config = [[ArcTracingConfiguration alloc] init];
      config.filePath = path;
      config.tracingDuration = 0;
      config.privacyFilteringEnabled = YES;
      HostExpect([tracing start:config] && tracing.isTracing,
                 @"start: begins tracing");
      HostExpect(![tracing start:config], @"second start: is refused");
      WaitFor(
          15,
          ^BOOL {
            return [probe has:@"traceStarted"];
          },
          @"tracingControllerDidStartTracing:", ^{
            HostAfter(1.0, ^{
              HostExpect([tracing stop], @"stop accepted");
              WaitFor(
                  30,
                  ^BOOL {
                    return [probe has:@"traceCompleted"];
                  },
                  @"tracingController:didCompleteTracing:", ^{
                    NSData* data = [NSData dataWithContentsOfFile:path];
                    const unsigned char* bytes = data.bytes;
                    HostExpect([probe.tracePath isEqualToString:path] &&
                                   data.length > 1000 && bytes[0] == 0x1f &&
                                   bytes[1] == 0x8b,
                               @"trace written gzip-compressed to the path "
                               @"(%lu bytes)",
                               (unsigned long)data.length);
                    HostExpect(!tracing.isTracing, @"not tracing after stop");
                    config.tracingDuration = 1.0;
                    HostExpect([tracing start:config], @"second trace starts");
                    HostAfter(0.3, ^{
                      HostExpect([tracing abort], @"abort accepted");
                      WaitFor(
                          30,
                          ^BOOL {
                            return [probe has:@"traceAborted"];
                          },
                          @"tracingControllerDidAbortTracing:", ^{
                            HostExpect(!tracing.isTracing &&
                                           ![tracing stop] && ![tracing abort],
                                       @"idle after abort");
                            next();
                          });
                    });
                  });
            });
          });
    });
  });
}

@interface AppServicesCommand : NSObject <ArcDevToolsProtocolCommand>
@property(nonatomic, strong) NSString* domain;
@property(nonatomic, strong) NSString* name;
@property(nonatomic, strong) NSString* params;
@end

@implementation AppServicesCommand
@end

// The target id of `page` from its own DevTools session (Target.getTargetInfo),
// with a timeout.
static void DevToolsTargetLookup(ArcWebContents* page,
                                 void (^done)(NSString*)) {
  AppServicesCommand* command = [[AppServicesCommand alloc] init];
  command.domain = @"Target";
  command.name = @"getTargetInfo";
  command.params = @"{}";
  __block BOOL answered = NO;
  void (^finish)(NSString*) = ^(NSString* targetId) {
    if (!answered) {
      answered = YES;
      done(targetId);
    }
  };
  BOOL sent = [page.devTools
         execute:command
      completion:^(NSString* result, NSError* failure) {
        HostLog(@"Target.getTargetInfo -> %@ %@", result, failure);
        NSData* data = [result dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary* parsed =
            data ? [NSJSONSerialization JSONObjectWithData:data
                                                   options:0
                                                     error:nil]
                 : nil;
        id targetId = [parsed isKindOfClass:[NSDictionary class]]
                          ? parsed[@"targetInfo"][@"targetId"]
                          : nil;
        finish([targetId isKindOfClass:[NSString class]] ? targetId : nil);
      }
           error:nil];
  if (!sent) {
    finish(nil);
    return;
  }
  HostAfter(10, ^{
    finish(nil);
  });
}

static void CheckContextDevTools(HostDelegate* host, AppServicesProbe* probe,
                                 dispatch_block_t next) {
  ArcWebContents* page =
      [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [page.navigationController load:[NSURL URLWithString:@"chrome://inspect/#pages"]
                  initiatorOrigin:nil];
  WaitFor(
      15,
      ^BOOL {
        return [page.url.absoluteString hasPrefix:@"arc://inspect"] &&
               !page.isLoading;
      },
      @"chrome://inspect loaded (reported as arc://inspect)", ^{
        DevToolsTargetLookup(page, ^(NSString* targetId) {
          HostExpect(targetId.length > 0, @"inspected page target id (%@)",
                     targetId);
          if (!targetId.length) {
            [page close];
            next();
            return;
          }
          NSString* send = [NSString
              stringWithFormat:@"chrome.send('inspect', ['local', '%@']); 1",
                               targetId];
          [page executeJavascript:send
                           reason:@"test"
                       completion:^(NSString* result, BOOL success) {
                         HostLog(@"chrome.send inspect -> %@ %d", result, success);
                       }];
          NSString* shown = [@"showDevTools:" stringByAppendingString:targetId];
          WaitFor(
              15,
              ^BOOL {
                return [probe has:shown];
              },
              @"inspect of a tab without UI delegate sends "
              @"showDevTools:for:", ^{
                ArcBrowserContextDevTools* devTools = probe.contextDevTools;
                ArcWebContents* frontend = devTools.webContents;
                HostExpect([frontend isKindOfClass:[ArcWebContents class]],
                           @"context DevTools webContents is the front end");
                WaitFor(
                    15,
                    ^BOOL {
                      return [frontend.url.absoluteString
                                 hasPrefix:@"devtools://"];
                    },
                    @"context front end loads devtools://", ^{
                      [devTools close];
                      HostExpect(
                          [probe has:[@"didCloseDevTools:"
                                         stringByAppendingString:targetId]],
                          @"close sends didCloseDevTools: with the same id");
                      HostExpect(devTools.webContents == nil,
                                 @"no front end after close");
                      [page close];
                      next();
                    });
              });
        });
      });
}

// Integration report 003, finding 2: a right click on a freshly loaded page
// whose view is not first responder (focus sits in another control, as after a
// command-bar load), delivered through the application's event queue the way
// a real click arrives, reaches willShowContextMenu:.
static void CheckRealRightClick(HostDelegate* host, AppServicesProbe* probe,
                                ArcWebContents* tab, int port,
                                dispatch_block_t next) {
  NSURL* url = [NSURL
      URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/page",
                                               port]];
  [tab.navigationController load:url initiatorOrigin:nil];
  WaitFor(
      15,
      ^BOOL {
        return [tab.title isEqualToString:@"plain"] && !tab.isLoading;
      },
      @"plain page loads for the right click", ^{
        NSTextField* field =
            [NSTextField textFieldWithString:@"command bar stand-in"];
        field.frame = NSMakeRect(0, 0, 200, 22);
        [host.window.contentView addSubview:field];
        [NSApp activateIgnoringOtherApps:YES];
        [host.window makeKeyAndOrderFront:nil];
        [host.window makeFirstResponder:field];
        NSInteger before = probe.contextMenus;
        HostAfter(0.5, ^{
          if (!host.window.isKeyWindow) {
            HostLog(@"SKIP real right click: host window is not key");
            [field removeFromSuperview];
            next();
            return;
          }
          NSView* view = tab.nativeView;
          NSPoint point =
              [view convertPoint:NSMakePoint(NSMidX(view.bounds),
                                             NSMidY(view.bounds))
                          toView:nil];
          NSEventType types[2] = {NSEventTypeRightMouseDown,
                                  NSEventTypeRightMouseUp};
          for (int i = 0; i < 2; ++i) {
            NSEvent* event = [NSEvent
                mouseEventWithType:types[i]
                          location:point
                     modifierFlags:0
                         timestamp:NSProcessInfo.processInfo.systemUptime
                      windowNumber:host.window.windowNumber
                           context:nil
                       eventNumber:0
                        clickCount:1
                          pressure:i == 0 ? 1.0 : 0.0];
            [NSApp postEvent:event atStart:NO];
          }
          WaitFor(
              5,
              ^BOOL {
                return probe.contextMenus > before;
              },
              @"real right click on an unfocused page sends "
              @"willShowContextMenu:withElement:", ^{
                [field removeFromSuperview];
                next();
              });
        });
      });
}

static void CheckWindowedDialog(NSString* what, dispatch_block_t show,
                                dispatch_block_t next) {
  NSArray<NSWindow*>* before = VisibleWindows();
  show();
  WaitFor(
      10,
      ^BOOL {
        return NewWindows(before).count > 0;
      },
      [what stringByAppendingString:@" shows a window"], ^{
        for (NSWindow* window in NewWindows(before)) {
          HostLog(@"%@ window: %@", what, window.title);
          if (window.sheetParent) {
            [window.sheetParent endSheet:window];
          } else {
            [window close];
          }
        }
        HostAfter(0.5, next);
      });
}

static void CheckBatterySimulation(AppServicesProbe* probe,
                                   dispatch_block_t next) {
  [ArcPerformanceController setArcPerformanceObserver:probe];
  [ArcPerformanceController simulateLowBatteryStateForDuration:2];
  WaitFor(
      5,
      ^BOOL {
        return [probe has:@"batterySaverOn"];
      },
      @"simulateLowBatteryStateForDuration: turns battery saver on", ^{
        WaitFor(
            8,
            ^BOOL {
              return [probe has:@"batterySaverOff"];
            },
            @"battery saver ends after the duration", next);
      });
}

static BOOL HostHasSwitch(NSString* name) {
  for (NSString* argument in NSProcessInfo.processInfo.arguments) {
    if ([argument hasPrefix:[NSString stringWithFormat:@"--%@=", name]]) {
      return YES;
    }
  }
  return NO;
}

static BOOL IsWholeNumber(ArcHistogramSample* sample) {
  NSNumber* value = sample.value;
  return value && value.doubleValue == floor(value.doubleValue);
}

// runtime-observations.md 12.7 (Q109): no crash keys are replayed when the
// observer registers.
static void StartMetricsProbe(HostDelegate* host, AppServicesMetricsProbe* metrics,
                              dispatch_block_t next) {
  [ArcCrashKeysReporter setArcCrashKeysObserver:metrics];
  [host.application setHistogramSamplesDelegate:metrics];
  HostAfter(0.5, ^{
    HostExpect(metrics.crashKeyCalls == 0,
               @"no crash keys replayed at observer registration (%ld)",
               (long)metrics.crashKeyCalls);
    next();
  });
}

// Q112: CPU deliveries carry integer percent x 100, 0 for idle process kinds
// and no memory; memory deliveries come apart, per process then totals.
static void CheckMetricsProbe(HostDelegate* host, AppServicesMetricsProbe* metrics,
                              dispatch_block_t next) {
  HostExpect(metrics.repeatedCrashKeys == 0,
             @"crash keys are sent only when their value changes (%ld calls, "
             @"%lu keys)",
             (long)metrics.crashKeyCalls, (unsigned long)metrics.keys.count);
  if (!HostHasSwitch(@"arc-alive-histogram-interval") ||
      !HostHasSwitch(@"arc-alive-memory-sample-delay")) {
    HostLog(@"SKIP histogram sample checks: interval switches not set");
    [ArcCrashKeysReporter setArcCrashKeysObserver:nil];
    [host.application setHistogramSamplesDelegate:nil];
    next();
    return;
  }
  HostWaitUntil(
      30,
      ^BOOL {
        BOOL totals = NO;
        for (ArcHistogramSamples* m in metrics.memory) {
          totals |= m.totalMemoryFootprintMb != nil;
        }
        return metrics.cpu.count > 0 && totals;
      },
      ^(BOOL delivered) {
        ArcHistogramSamples* cpu = metrics.cpu.firstObject;
        BOOL cpuOk =
            delivered && IsWholeNumber(cpu.averageTotalCpuPercent) &&
            IsWholeNumber(cpu.averageBrowserCpuPercent) &&
            IsWholeNumber(cpu.averageGpuProcessCpuPercent) &&
            IsWholeNumber(cpu.averageNetworkProcessCpuPercent) &&
            IsWholeNumber(cpu.averageRendererProcessCpuPercent) &&
            IsWholeNumber(cpu.averageExtensionEventProcessCpuPercent) &&
            IsWholeNumber(cpu.averageExtensionPersistentProcessCpuPercent) &&
            IsWholeNumber(cpu.averageAIServiceCpuPercent) &&
            IsWholeNumber(cpu.idleWakeupsTotal) &&
            cpu.idleWakeupsTotal.value.integerValue >= 0 &&
            cpu.averageTotalCpuPercent.value.integerValue >=
                cpu.averageBrowserCpuPercent.value.integerValue &&
            !cpu.browserMemoryFootprintMb && !cpu.totalMemoryFootprintMb;
        HostExpect(cpuOk,
                   @"CPU samples: integers (percent x 100), every process kind "
                   @"set, no memory (total %@, browser %@, renderer %@, "
                   @"wakeups %@, %lu deliveries)",
                   cpu.averageTotalCpuPercent.value,
                   cpu.averageBrowserCpuPercent.value,
                   cpu.averageRendererProcessCpuPercent.value,
                   cpu.idleWakeupsTotal.value,
                   (unsigned long)metrics.cpu.count);
        NSUInteger scenarios = 0;
        for (ArcHistogramSamples* s in metrics.cpu) {
          NSUInteger filled =
              (s.averageTotalCpuWithNavigationPercent != nil) +
              (s.averageTotalCpuWithInteractionPercent != nil) +
              (s.averageTotalCpuWhenIdleForegroundPercent != nil) +
              (s.averageTotalCpuDuringFullscreenVideoPercent != nil) +
              (s.averageTotalCpuWhileInBackgroundPercent != nil);
          scenarios = MAX(scenarios, filled);
        }
        HostExpect(scenarios <= 1,
                   @"at most one usage-scenario total per CPU delivery");
        BOOL memoryOk = delivered, oneValuePerField = YES;
        NSInteger perProcess = -1, totalsAt = -1;
        for (NSUInteger i = 0; i < metrics.memory.count; ++i) {
          ArcHistogramSamples* m = metrics.memory[i];
          memoryOk &= !m.averageTotalCpuPercent && !m.idleWakeupsTotal &&
                      !m.audioServiceMemoryFootprintMb &&
                      !m.aiServiceMemoryFootprintMb &&
                      !m.totalPrivateSwapFootprintMb;
          if (m.browserMemoryFootprintMb && !m.totalMemoryFootprintMb &&
              perProcess < 0) {
            perProcess = (NSInteger)i;
          }
          if (m.totalMemoryFootprintMb && totalsAt < 0) {
            totalsAt = (NSInteger)i;
            if (m.rendererMemoryFootprintMb &&
                m.rendererMemoryFootprintMb.value.integerValue >
                    m.totalRendererMemoryFootprintMb.value.integerValue) {
              oneValuePerField = NO;
            }
          }
        }
        double gap = perProcess >= 0 && totalsAt > perProcess
                         ? metrics.memoryTimes[totalsAt].doubleValue -
                               metrics.memoryTimes[perProcess].doubleValue
                         : 0;
        HostExpect(memoryOk && perProcess >= 0 && totalsAt > perProcess,
                   @"memory samples: per-process deliveries, then the totals, "
                   @"no CPU, audio, AI service or swap (%lu deliveries, total "
                   @"%@ MB)",
                   (unsigned long)metrics.memory.count,
                   metrics.memory[MAX(totalsAt, 0)].totalMemoryFootprintMb.value);
        HostExpect(gap > 3.5 && oneValuePerField,
                   @"memory totals follow the first per-process delivery after "
                   @"about 5 s, renderer values per process (%.1f s)",
                   gap);
        HostLog(@"crash keys set to an empty value: %@",
                [metrics.emptyKeys.allObjects componentsJoinedByString:@","]);
        [ArcCrashKeysReporter setArcCrashKeysObserver:nil];
        [host.application setHistogramSamplesDelegate:nil];
        next();
      });
}

static NSTask* g_authServer;
static AppServicesProbe* g_appServicesProbe;

HOST_SCENARIO(app_services) {
  AppServicesProbe* probe = [[AppServicesProbe alloc] init];
  g_appServicesProbe = probe;
  int port = 8790 + (int)(getpid() % 100);
  g_authServer = StartAuthServer(port);
  [host.context setDelegate:(id<ArcBrowserContextDelegate>)probe];
  ArcWebContents* tab =
      [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [tab setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  NSView* view = tab.nativeView;
  view.frame = host.window.contentView.bounds;
  [host.window.contentView addSubview:view];
  CheckValueClasses();
  CheckApplicationServices(host);
  CheckNotPDF(host);
  AppServicesMetricsProbe* metrics = [[AppServicesMetricsProbe alloc] init];
  NSArray<Step>* steps = @[
    ^(dispatch_block_t next) {
      StartMetricsProbe(host, metrics, next);
    },
    ^(dispatch_block_t next) {
      CheckAdBlockInfo(host, next);
    },
    ^(dispatch_block_t next) {
      CheckCompactBertStub(next);
    },
    ^(dispatch_block_t next) {
      HostAfter(1.0, ^{
        CheckHTTPAuthTeardown(host, port, next);
      });
    },
    ^(dispatch_block_t next) {
      HostAfter(1.0, ^{
        CheckHTTPAuth(host, probe, tab, port, next);
      });
    },
    ^(dispatch_block_t next) {
      CheckRealRightClick(host, probe, tab, port, next);
    },
    ^(dispatch_block_t next) {
      CheckPDF(tab, port, next);
    },
    ^(dispatch_block_t next) {
      CheckTracing(host, probe, next);
    },
    ^(dispatch_block_t next) {
      CheckContextDevTools(host, probe, next);
    },
    ^(dispatch_block_t next) {
      CheckWindowedDialog(@"showTaskManager", ^{
        [host.application showTaskManager];
      }, next);
    },
    ^(dispatch_block_t next) {
      CheckWindowedDialog(@"showCookiesDialog", ^{
        [host.webContents showCookiesDialog];
      }, next);
    },
    ^(dispatch_block_t next) {
      CheckWindowedDialog(@"showCertificateDialog", ^{
        [host.webContents showCertificateDialog];
      }, next);
    },
    ^(dispatch_block_t next) {
      CheckBatterySimulation(probe, next);
    },
    ^(dispatch_block_t next) {
      CheckMetricsProbe(host, metrics, next);
    },
  ];
  RunSteps(steps, 0, ^{
    [view removeFromSuperview];
    [tab close];
    [g_authServer terminate];
    done();
  });
}
