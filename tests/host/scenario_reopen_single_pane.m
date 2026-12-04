// Integration report 035: a tab closed in a single-pane window and reopened
// with restoreWebContentsWithSessionId: must load and draw in that pane, and
// reload, a typed load and DevTools must act on it. The window holds several
// tabs; only the selected one's nativeView is in the pane and hidden tabs
// carry a freezing vote 0, as the app's policy does. The restored contents is
// attached at different moments relative to browser:didRestoreWebContents:,
// and the same reopen into a Split View pane host is the control.

#import "host.h"

typedef NS_ENUM(NSInteger, ReopenAttach) {
  ReopenAttachInCallback,
  ReopenAttachNextTurn,
  ReopenAttachLater,
  ReopenAttachAfterVote,
  ReopenAttachSplitPane,
};

@interface ReopenTab : NSObject
@property(nonatomic, strong) ArcWebContents* contents;
@property(nonatomic, strong) ArcFreezingVoteToken* vote;
@property(nonatomic) NSInteger closedId;
@property(nonatomic) NSInteger loadingStarts;
@property(nonatomic) NSInteger commits;
@property(nonatomic) NSInteger devToolsShown;
@property(nonatomic) NSInteger processGone;
@end

@implementation ReopenTab

- (void)attach:(ArcWebContents*)contents {
  _contents = contents;
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)self];
  [contents.navigationController
      addObserver:(id<ArcWebContentsNavigationObserver>)self];
  [contents.devTools setDelegate:(id<ArcWebContentsDevToolsDelegate>)self];
  [contents addObserver:self
             forKeyPath:@"isLoading"
                options:NSKeyValueObservingOptionNew
                context:nil];
}

- (void)detach {
  [_contents removeObserver:self forKeyPath:@"isLoading"];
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

- (void)webContents:(ArcWebContents*)webContents
    didCommitNavigation:(ArcNavigation*)navigation {
  _commits++;
}

- (void)webContentsProcessGone:(ArcWebContents*)webContents {
  _processGone++;
}

- (void)webContentsDevTools:(ArcWebContentsDevTools*)webContentsDevTools
                  displayAs:(NSUInteger)as {
  _devToolsShown++;
}

- (void)webContentsDevToolsDidClose:(ArcWebContentsDevTools*)devTools {
}

- (void)webContentsDevToolsNeedsFocus:(ArcWebContentsDevTools*)devTools {
}

- (void)webContentsDevTools:(ArcWebContentsDevTools*)webContentsDevTools
          needsConfirmation:(NSString*)needsConfirmation
                 completion:(void (^)(BOOL))completion {
  completion(YES);
}

@end

@interface ReopenWindow : NSObject
@property(nonatomic, strong) ArcBrowser* browser;
@property(nonatomic, strong) NSWindow* window;
@property(nonatomic, strong) NSMutableArray<ReopenTab*>* tabs;
@property(nonatomic, strong) ReopenTab* selected;
@property(nonatomic, strong) NSView* splitPane;
@property(nonatomic, strong) NSMutableArray<ArcWebContents*>* restored;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* restoredIds;
@property(nonatomic, copy) void (^onRestore)(ArcWebContents* contents);
@end

@implementation ReopenWindow

- (void)browser:(ArcBrowser*)browser
    didRestoreWebContents:(ArcWebContents*)restoreWebContents
            withSessionId:(ArcSessionID*)sessionId {
  [_restored addObject:restoreWebContents];
  [_restoredIds addObject:@(sessionId.identifier)];
  if (_onRestore) {
    _onRestore(restoreWebContents);
  }
}

- (void)browser:(ArcBrowser*)browser
    didCreateNewWebContents:(ArcWebContents*)createNewWebContents
                   isActive:(BOOL)active {
}

- (NSView*)paneView {
  return _window.contentView;
}

- (void)hide:(ReopenTab*)tab {
  if (!tab) {
    return;
  }
  [tab.contents.nativeView removeFromSuperview];
  if (_splitPane) {
    [tab.contents detachFromPaneHostView:_splitPane];
  }
  tab.contents.visibility = 0;
  if (!tab.vote) {
    tab.vote = [tab.contents emitFreezingVote:0];
  }
}

- (void)select:(ReopenTab*)tab split:(BOOL)split {
  if (_selected != tab) {
    [self hide:_selected];
  }
  _selected = tab;
  [tab.vote clearVote];
  tab.vote = nil;
  NSView* pane = [self paneView];
  if (split) {
    if (!_splitPane) {
      _splitPane = [tab.contents createPaneHostView];
      _splitPane.frame = NSMakeRect(0, 0, NSWidth(pane.bounds) / 2,
                                    NSHeight(pane.bounds));
      [pane addSubview:_splitPane];
    }
    [tab.contents attachToPaneHostView:_splitPane];
  } else {
    NSView* view = tab.contents.nativeView;
    view.frame = pane.bounds;
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [pane addSubview:view];
  }
  tab.contents.visibility = 2;
}

@end

static NSTask* g_reopenServer;

static NSTask* ReopenStartServer(NSString* root, int port) {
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

static NSArray<NSURL*>* ReopenWritePages(int port) {
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-reopen-pages"];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  NSArray<NSString*>* colors = @[ @"#c0392b", @"#27ae60", @"#2c3e50", @"#8e44ad" ];
  NSMutableArray<NSURL*>* urls = [NSMutableArray array];
  for (NSUInteger i = 0; i < colors.count; ++i) {
    NSString* name = [NSString stringWithFormat:@"reopen_%lu.html", (unsigned long)i];
    NSString* html = [NSString
        stringWithFormat:@"<html><head><title>Reopen %lu</title></head>"
                         @"<body style='margin:0;background:%@'>"
                         @"<a href='reopen_0.html'>page %lu</a></body></html>",
                         (unsigned long)i, colors[i], (unsigned long)i];
    [html writeToFile:[root stringByAppendingPathComponent:name]
           atomically:YES
             encoding:NSUTF8StringEncoding
                error:nil];
    [urls addObject:[NSURL URLWithString:[NSString
                                             stringWithFormat:@"http://127.0.0.1:%d/%@",
                                                              port, name]]];
  }
  g_reopenServer = ReopenStartServer(root, port);
  return urls;
}

static BOOL ReopenImageIsDrawn(NSImage* image) {
  CGImageRef cg = [image CGImageForProposedRect:nil context:nil hints:nil];
  if (!cg) {
    return NO;
  }
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithCGImage:cg];
  NSColor* first = [rep colorAtX:0 y:0];
  NSInteger differing = 0;
  NSInteger colored = 0;
  for (NSInteger y = 0; y < rep.pixelsHigh; y += 7) {
    for (NSInteger x = 0; x < rep.pixelsWide; x += 7) {
      NSColor* c = [[rep colorAtX:x y:y]
          colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
      if (![c isEqual:first]) {
        differing++;
      }
      if (c.alphaComponent > 0.5 &&
          (c.redComponent < 0.9 || c.greenComponent < 0.9 || c.blueComponent < 0.9)) {
        colored++;
      }
    }
  }
  return differing > 0 && colored > 0;
}

static BOOL ReopenShowsContents(ReopenWindow* w, ArcWebContents* contents,
                                BOOL split) {
  NSView* host = split ? w.splitPane : contents.nativeView;
  return host.window == w.window && host.subviews.count > 0 &&
         !host.subviews.firstObject.hidden;
}

static void ReopenOpenTab(ReopenWindow* w, NSURL* url, void (^done)(ReopenTab*)) {
  ArcWebContentsConfiguration* config = [[ArcWebContentsConfiguration alloc] init];
  config.initiallyHidden = YES;
  ReopenTab* tab = [[ReopenTab alloc] init];
  [tab attach:[w.browser createWebContents:config]];
  [w.tabs addObject:tab];
  [tab.contents.navigationController load:url initiatorOrigin:nil];
  HostWaitUntil(
      20,
      ^BOOL {
        return !tab.contents.isLoading && tab.commits > 0;
      },
      ^(BOOL loaded) {
        HostExpect(loaded, @"reopen: tab %@ loads", url.lastPathComponent);
        done(tab);
      });
}

static void ReopenCheckCommands(NSString* name, ReopenWindow* w, ReopenTab* tab,
                                NSURL* next, BOOL split, dispatch_block_t done) {
  ArcWebContents* contents = tab.contents;
  NSInteger starts = tab.loadingStarts;
  NSInteger navigationID = contents.navigationID;
  [contents.navigationController reload];
  HostWaitUntil(
      15,
      ^BOOL {
        return tab.loadingStarts > starts && !contents.isLoading &&
               contents.navigationID > navigationID;
      },
      ^(BOOL reloaded) {
        HostExpect(reloaded,
                   @"%@: reload on the reopened tab loads again (starts %ld -> %ld, "
                   @"navigationID %ld -> %ld)",
                   name, (long)starts, (long)tab.loadingStarts, (long)navigationID,
                   (long)contents.navigationID);
        NSInteger typedStarts = tab.loadingStarts;
        [contents.navigationController load:next initiatorOrigin:nil];
        HostWaitUntil(
            15,
            ^BOOL {
              return tab.loadingStarts > typedStarts && !contents.isLoading &&
                     [contents.url isEqual:next];
            },
            ^(BOOL typed) {
              HostExpect(typed, @"%@: a typed load on the reopened tab commits %@ (url %@)",
                         name, next.lastPathComponent, contents.url);
              NSInteger shown = tab.devToolsShown;
              [contents.devTools open];
              HostWaitUntil(
                  10,
                  ^BOOL {
                    return tab.devToolsShown > shown;
                  },
                  ^(BOOL opened) {
                    HostExpect(opened, @"%@: DevTools opens for the reopened tab", name);
                    [contents.devTools close];
                    HostAfter(0.5, ^{
                      [contents captureViewport:^(NSImage* image) {
                        HostExpect(ReopenImageIsDrawn(image) &&
                                       ReopenShowsContents(w, contents, split),
                                   @"%@: the reopened tab draws its page in the "
                                   @"window (image %@)",
                                   name,
                                   image ? NSStringFromSize(image.size) : @"nil");
                        done();
                      }];
                    });
                  });
            });
      });
}

static NSInteger ReopenCloseSelected(NSString* name, ReopenWindow* w, BOOL split,
                                     NSUInteger* closedIndex) {
  ReopenTab* closing = w.selected;
  NSUInteger index = [w.tabs indexOfObject:closing];
  ReopenTab* neighbor = w.tabs[index + 1 < w.tabs.count ? index + 1 : index - 1];
  [closing.contents.nativeView removeFromSuperview];
  [closing.contents detachFromPaneHostView:w.splitPane];
  [closing detach];
  [closing.contents close];
  [w.tabs removeObject:closing];
  w.selected = nil;
  [w select:neighbor split:split];
  NSInteger restoreId = closing.closedId;
  HostExpect(restoreId > 0, @"%@: closing the selected tab gives a restore id", name);
  HostExpect([w.browser canRestoreWebContentsWithSessionId:
                            [[ArcSessionID alloc] initWithID:restoreId]],
             @"%@: canRestoreWebContentsWithSessionId: YES", name);
  *closedIndex = index;
  return restoreId;
}

static void ReopenCycle(ReopenWindow* w, NSArray<NSURL*>* urls, NSString* name,
                        ReopenAttach attach, dispatch_block_t done) {
  BOOL split = attach == ReopenAttachSplitPane;
  NSURL* closedURL = w.selected.contents.url;
  NSUInteger index = 0;
  NSInteger restoreId = ReopenCloseSelected(name, w, split, &index);

  ReopenTab* reopened = [[ReopenTab alloc] init];
  __block BOOL attached = NO;
  __block BOOL loadingAtAnnounce = NO;
  __block NSURL* urlAtAnnounce = nil;
  __block NSURL* listURLAtAnnounce = nil;
  void (^show)(void) = ^{
    attached = YES;
    [w.tabs insertObject:reopened atIndex:index];
    [w select:reopened split:split];
  };
  NSUInteger announcedBefore = w.restored.count;
  w.onRestore = ^(ArcWebContents* contents) {
    [reopened attach:contents];
    loadingAtAnnounce = contents.isLoading;
    urlAtAnnounce = contents.url;
    listURLAtAnnounce = contents.backForwardList.currentItem.url;
    switch (attach) {
      case ReopenAttachInCallback:
      case ReopenAttachSplitPane:
        show();
        break;
      case ReopenAttachNextTurn:
        dispatch_async(dispatch_get_main_queue(), show);
        break;
      case ReopenAttachLater:
        HostAfter(0.4, show);
        break;
      case ReopenAttachAfterVote:
        reopened.vote = [contents emitFreezingVote:0];
        HostAfter(0.4, show);
        break;
    }
  };
  [w.browser restoreWebContentsWithSessionId:[[ArcSessionID alloc] initWithID:restoreId]];
  HostExpect(w.restored.count == announcedBefore,
             @"%@: the restored contents is announced after the restore call returns",
             name);
  HostWaitUntil(
      20,
      ^BOOL {
        ArcWebContents* contents = reopened.contents;
        return attached && contents && !contents.isLoading &&
               [contents.url isEqual:closedURL] && contents.isReadyToDisplay;
      },
      ^(BOOL shown) {
        w.onRestore = nil;
        ArcWebContents* contents = reopened.contents;
        HostExpect(w.restored.count == announcedBefore + 1 &&
                       [w.restoredIds.lastObject integerValue] == restoreId &&
                       contents.sessionId.identifier == restoreId,
                   @"%@: browser:didRestoreWebContents:withSessionId: once with id %ld",
                   name, (long)restoreId);
        HostExpect(contents.isInitialized && (loadingAtAnnounce || reopened.loadingStarts > 0),
                   @"%@: the restored contents is live and loading when announced "
                   @"(initialized %d, loading %d)",
                   name, contents.isInitialized, loadingAtAnnounce);
        HostExpect([urlAtAnnounce isEqual:closedURL] &&
                       [listURLAtAnnounce isEqual:closedURL],
                   @"%@: url and backForwardList.currentItem show the restored entry "
                   @"when announced (url %@, current item %@)",
                   name, urlAtAnnounce, listURLAtAnnounce);
        HostExpect(shown,
                   @"%@: the reopened tab commits %@ and draws in the pane with no "
                   @"further calls (url %@, loading %d, ready %d, visibility %ld)",
                   name, closedURL.lastPathComponent, contents.url, contents.isLoading,
                   contents.isReadyToDisplay, (long)contents.visibility);
        HostExpect(ReopenShowsContents(w, contents, split),
                   @"%@: the contents the app was given is the one attached to the window",
                   name);
        HostWaitForScript(contents, @"document.readyState", @"complete", 10,
                          ^(NSString* state) {
                            HostExpect([state isEqualToString:@"complete"],
                                       @"%@: the reopened page runs script (%@)", name,
                                       state);
                            NSURL* next = urls[(index + 2) % urls.count];
                            ReopenCheckCommands(name, w, reopened, next, split, done);
                          });
      });
}

static void ReopenLateDelegate(ReopenWindow* w, dispatch_block_t done) {
  NSString* name = @"delegate set after the restore";
  NSURL* closedURL = w.selected.contents.url;
  NSUInteger index = 0;
  NSInteger restoreId = ReopenCloseSelected(name, w, NO, &index);
  NSUInteger announcedBefore = w.restored.count;
  ReopenTab* reopened = [[ReopenTab alloc] init];
  [w.browser setDelegate:nil];
  [w.browser restoreWebContentsWithSessionId:[[ArcSessionID alloc] initWithID:restoreId]];
  HostAfter(0.5, ^{
    __weak ReopenWindow* weakW = w;
    w.onRestore = ^(ArcWebContents* contents) {
      [reopened attach:contents];
      [weakW.tabs insertObject:reopened atIndex:index];
      [weakW select:reopened split:NO];
    };
    [w.browser setDelegate:(id<ArcBrowserDelegate>)w];
    HostWaitUntil(
        10,
        ^BOOL {
          ArcWebContents* contents = reopened.contents;
          return contents && !contents.isLoading && [contents.url isEqual:closedURL];
        },
        ^(BOOL shown) {
          w.onRestore = nil;
          HostExpect(shown && w.restored.count == announcedBefore + 1 &&
                         [w.restoredIds.lastObject integerValue] == restoreId,
                     @"%@: a restore made while the browser has no delegate is announced "
                     @"once one is set, and loads %@ (announcements %lu)",
                     name, closedURL.lastPathComponent,
                     (unsigned long)(w.restored.count - announcedBefore));
          done();
        });
  });
}

static NSTask* ReopenStartHeldServer(int port, NSString* releaseFlag) {
  NSString* script =
      @"import os, socket, sys, threading, time\n"
      @"port, flag = int(sys.argv[1]), sys.argv[2]\n"
      @"body = b\"<html><head><title>Held</title></head>"
      @"<body style='margin:0;background:#16a085'>held</body></html>\"\n"
      @"def serve(c):\n"
      @"    c.recv(65536)\n"
      @"    while not os.path.exists(flag):\n"
      @"        time.sleep(0.05)\n"
      @"    c.sendall(b'HTTP/1.1 200 OK\\r\\nContent-Type: text/html\\r\\n"
      @"Connection: close\\r\\nContent-Length: %d\\r\\n\\r\\n' % len(body) + body)\n"
      @"    c.close()\n"
      @"s = socket.create_server(('', port), family=socket.AF_INET6, "
      @"dualstack_ipv6=True)\n"
      @"while True:\n"
      @"    c, _ = s.accept()\n"
      @"    threading.Thread(target=serve, args=(c,), daemon=True).start()\n";
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[ @"-c", script, [NSString stringWithFormat:@"%d", port], releaseFlag ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  return task;
}

static void ReopenRendererExit(ReopenWindow* w, dispatch_block_t done) {
  NSString* name = @"renderer exit during a load";
  ReopenTab* tab = w.selected;
  ArcWebContents* contents = tab.contents;
  NSString* flag = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-reopen-release"];
  [NSFileManager.defaultManager removeItemAtPath:flag error:nil];
  int port = 8799;
  NSTask* held = ReopenStartHeldServer(port, flag);
  NSURL* heldURL = [NSURL
      URLWithString:[NSString stringWithFormat:@"http://localhost:%d/held.html", port]];
  NSInteger commits = tab.commits;
  HostAfter(0.5, ^{
    [contents.navigationController load:heldURL initiatorOrigin:nil];
    HostAfter(1.0, ^{
      HostExpect(contents.isLoading, @"%@: the held cross-site load is in flight", name);
      [contents.navigationController load:[NSURL URLWithString:@"chrome://kill"]
                          initiatorOrigin:nil];
      HostWaitUntil(
          10,
          ^BOOL {
            return tab.processGone > 0;
          },
          ^(BOOL gone) {
            HostExpect(gone, @"%@: chrome://kill ends the page's renderer", name);
            BOOL loadingAfterExit = contents.isLoading;
            [@"" writeToFile:flag atomically:YES encoding:NSUTF8StringEncoding error:nil];
            HostWaitUntil(
                15,
                ^BOOL {
                  return tab.commits > commits && [contents.url isEqual:heldURL] &&
                         !contents.isLoading;
                },
                ^(BOOL committed) {
                  HostExpect(committed,
                             @"%@: the held load commits after the renderer exit (url %@)",
                             name, contents.url);
                  HostExpect(!committed || loadingAfterExit,
                             @"%@: isLoading stays YES after the renderer exits while "
                             @"that load is in flight",
                             name);
                  [held terminate];
                  [NSFileManager.defaultManager removeItemAtPath:flag error:nil];
                  done();
                });
          });
    });
  });
}

static void ReopenRun(ReopenWindow* w, NSArray<NSURL*>* urls, NSArray* plan,
                      NSUInteger step, dispatch_block_t done) {
  if (step >= plan.count) {
    done();
    return;
  }
  NSArray* item = plan[step];
  NSString* name = [NSString stringWithFormat:@"%@ #%lu", item[0], (unsigned long)step];
  ReopenAttach attach = (ReopenAttach)[item[1] integerValue];
  void (^cycle)(void) = ^{
    ReopenCycle(w, urls, name, attach, ^{
      ReopenRun(w, urls, plan, step + 1, done);
    });
  };
  if (attach == ReopenAttachSplitPane || w.splitPane) {
    ReopenTab* selected = w.selected;
    for (ReopenTab* tab in w.tabs) {
      [tab.contents detachFromPaneHostView:w.splitPane];
    }
    [w.splitPane removeFromSuperview];
    w.splitPane = nil;
    w.selected = nil;
    [w select:selected split:attach == ReopenAttachSplitPane];
  }
  if (w.tabs.count < 3) {
    ReopenOpenTab(w, urls[step % urls.count], ^(ReopenTab* tab) {
      [w hide:tab];
      cycle();
    });
    return;
  }
  cycle();
}

HOST_SCENARIO(reopen_single_pane) {
  int port = 8797;
  NSArray<NSURL*>* urls = ReopenWritePages(port);
  NSString* custom = HostOption(@"reopen-urls", @"");
  if (custom.length) {
    NSMutableArray<NSURL*>* list = [NSMutableArray array];
    for (NSString* spec in [custom componentsSeparatedByString:@","]) {
      [list addObject:[NSURL URLWithString:spec]];
    }
    urls = list;
  }
  ReopenWindow* w = [[ReopenWindow alloc] init];
  w.tabs = [NSMutableArray array];
  w.restored = [NSMutableArray array];
  w.restoredIds = [NSMutableArray array];
  w.browser = [host.application createBrowser:host.context
                                 withDelegate:nil
                                    forWindow:NSUUID.UUID.UUIDString];
  [w.browser setDelegate:(id<ArcBrowserDelegate>)w];
  w.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(160, 140, 1000, 700)
                                         styleMask:NSWindowStyleMaskTitled |
                                                   NSWindowStyleMaskResizable
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
  w.window.releasedWhenClosed = NO;
  [w.browser setWindow:w.window];
  [w.window makeKeyAndOrderFront:nil];

  NSArray* plan = @[
    @[ @"attach in the restore callback", @(ReopenAttachInCallback) ],
    @[ @"attach on the next turn", @(ReopenAttachNextTurn) ],
    @[ @"attach 0.4 s later", @(ReopenAttachLater) ],
    @[ @"freezing vote 0, then attach", @(ReopenAttachAfterVote) ],
    @[ @"split view pane (control)", @(ReopenAttachSplitPane) ],
    @[ @"attach in the restore callback", @(ReopenAttachInCallback) ],
    @[ @"attach on the next turn", @(ReopenAttachNextTurn) ],
    @[ @"freezing vote 0, then attach", @(ReopenAttachAfterVote) ],
    @[ @"attach in the restore callback", @(ReopenAttachInCallback) ],
  ];
  ReopenOpenTab(w, urls[0], ^(ReopenTab* first) {
    [w hide:first];
    ReopenOpenTab(w, urls[1], ^(ReopenTab* second) {
      ReopenOpenTab(w, urls[2], ^(ReopenTab* third) {
        [w hide:third];
        [w select:second split:NO];
        ReopenRun(w, urls, plan, 0, ^{
          ReopenLateDelegate(w, ^{
            ReopenRendererExit(w, ^{
              for (ReopenTab* tab in w.tabs) {
                [tab detach];
              }
              [w.browser tryToCloseSkipBeforeUnloadHandlers:YES
                                                   callback:^(NSInteger result) {
                                                     [w.window orderOut:nil];
                                                     [g_reopenServer terminate];
                                                     g_reopenServer = nil;
                                                     done();
                                                   }];
            });
          });
        });
      });
    });
  });
}
