// Integration report 006, finding 1: closing one of two used Little Arc
// (type 1) browsers crashed with a freed object. An extension window focus
// event bound the closing browser's window controller and was dispatched once
// the extension's service worker had started, after the controller was gone.

#import "host.h"

static NSString* WriteFocusExtension(void) {
  NSString* dir = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-focus-extension"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  NSDictionary* manifest = @{
    @"manifest_version" : @3,
    @"name" : @"Focus probe",
    @"version" : @"1.0",
    @"permissions" : @[ @"tabs" ],
    @"background" : @{@"service_worker" : @"background.js"},
  };
  [[NSJSONSerialization dataWithJSONObject:manifest options:0 error:nil]
      writeToFile:[dir stringByAppendingPathComponent:@"manifest.json"]
       atomically:YES];
  [@"chrome.windows.onFocusChanged.addListener(id => {});\n"
   @"chrome.windows.onRemoved.addListener(id => {});\n"
   @"chrome.tabs.onRemoved.addListener((id, info) => {});\n"
   @"chrome.tabs.onCreated.addListener(t => {});\n"
      writeToFile:[dir stringByAppendingPathComponent:@"background.js"]
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
  return dir;
}

typedef void (^LittleArcStep)(dispatch_block_t next);

static void LittleArcRun(NSArray<LittleArcStep>* steps, NSUInteger i,
                         dispatch_block_t done) {
  if (i >= steps.count) {
    done();
    return;
  }
  steps[i](^{
    LittleArcRun(steps, i + 1, done);
  });
}

HOST_SCENARIO(little_arc_close) {
  ArcBrowserContextExtensions* extensions = host.context.extensions;
  __block BOOL installed = NO;
  [extensions installExtensionFromUnpackedPath:WriteFocusExtension()
                                    completion:^(NSString* extensionId,
                                                 NSUInteger result) {
                                      installed = result == 0;
                                    }];
  NSMutableArray<ArcBrowser*>* browsers = [NSMutableArray array];
  NSMutableArray<NSWindow*>* windows = [NSMutableArray array];
  NSMutableArray<ArcWebContents*>* tabs = [NSMutableArray array];
  NSArray<NSString*>* urls = @[
    @"https://example.com/?a", @"https://example.com/?b",
    @"https://example.com/?c"
  ];
  LittleArcStep open = ^(dispatch_block_t next) {
    for (int b = 0; b < 2; ++b) {
      ArcBrowser* browser = [host.application createPopupBrowser:host.context
                                                    withDelegate:nil];
      NSWindow* window =
          [[NSWindow alloc] initWithContentRect:NSMakeRect(100 + 40 * b, 100, 480, 360)
                                      styleMask:NSWindowStyleMaskTitled |
                                                NSWindowStyleMaskClosable
                                        backing:NSBackingStoreBuffered
                                          defer:NO];
      window.releasedWhenClosed = NO;
      [browser setWindow:window];
      [window orderFront:nil];
      [browsers addObject:browser];
      [windows addObject:window];
      for (NSString* url in urls) {
        ArcWebContents* tab = [browser
            createWebContents:[[ArcWebContentsConfiguration alloc] init]];
        [tabs addObject:tab];
        NSView* view = tab.nativeView;
        view.frame = window.contentView.bounds;
        [window.contentView addSubview:view];
        [tab.navigationController load:[NSURL URLWithString:url]
                       initiatorOrigin:nil];
        [tab find:@"Example" forward:YES matchCase:NO findMatch:YES
            completion:^(ArcFindResult* result){
            }];
      }
    }
    HostWaitUntil(
        20,
        ^BOOL {
          if (!installed) {
            return NO;
          }
          for (ArcWebContents* tab in tabs) {
            if (tab.isLoading || !tab.url) {
              return NO;
            }
          }
          return YES;
        },
        ^(BOOL ready) {
          HostExpect(ready, @"two Little Arc browsers with three loaded tabs "
                            @"each and the focus extension installed");
          // Pages that handle beforeunload make the close wait for it.
          for (ArcWebContents* tab in tabs) {
            [tab executeJavascript:@"addEventListener('beforeunload', () => {});"
                                   @" addEventListener('pagehide', () => {}); 0"
                            reason:@"test"
                        completion:^(NSString* result, BOOL success){
                        }];
          }
          HostAfter(1.0, next);
        });
  };
  // A stopped service worker queues the focus event until it starts again.
  LittleArcStep idle = ^(dispatch_block_t next) {
    HostLog(@"waiting for the extension service worker to stop");
    HostAfter(35, next);
  };
  LittleArcStep closeFocused = ^(dispatch_block_t next) {
    for (int round = 0; round < 3; ++round) {
      for (NSWindow* window in windows) {
        [NSNotificationCenter.defaultCenter
            postNotificationName:NSWindowDidBecomeKeyNotification
                          object:window];
        [NSNotificationCenter.defaultCenter
            postNotificationName:NSWindowDidResignKeyNotification
                          object:window];
      }
    }
    [NSNotificationCenter.defaultCenter
        postNotificationName:NSWindowDidBecomeKeyNotification
                      object:windows.firstObject];
    ArcBrowser* first = browsers.firstObject;
    __block BOOL closed = NO;
    [first tryToCloseSkipBeforeUnloadHandlers:NO
                                     callback:^(NSInteger result) {
                                       closed = YES;
                                     }];
    [windows.firstObject orderOut:nil];
    HostWaitUntil(10, ^BOOL {
      return closed;
    },
                  ^(BOOL ok) {
                    HostAfter(8, ^{
                      HostExpect(ok, @"closing a used Little Arc browser whose "
                                     @"pages handle beforeunload, while its "
                                     @"focus event is pending, does not crash");
                      next();
                    });
                  });
  };
  LittleArcStep closeSecond = ^(dispatch_block_t next) {
    [NSNotificationCenter.defaultCenter
        postNotificationName:NSWindowDidBecomeKeyNotification
                      object:windows.lastObject];
    __block BOOL closed = NO;
    [browsers.lastObject tryToCloseSkipBeforeUnloadHandlers:NO
                                                   callback:^(NSInteger result) {
                                                     closed = YES;
                                                   }];
    [windows.lastObject orderOut:nil];
    HostWaitUntil(10, ^BOOL {
      return closed;
    },
                  ^(BOOL ok) {
                    HostAfter(5, ^{
                      HostExpect(ok, @"the second Little Arc browser closes "
                                     @"too");
                      next();
                    });
                  });
  };
  LittleArcRun(@[ open, idle, closeFocused, closeSecond ], 0, done);
}
