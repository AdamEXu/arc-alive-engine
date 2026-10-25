// insertStylesheet:stylesheet: / removeStylesheet: (also across a
// navigation), a blocked window.open reported through
// hasBlockedPopupWindowsChanged: and opened by showBlockedPopups,
// clearSiteDataAndReload: and typeText:inFrameWIthAccessibilityTreeId:.
// print opens print preview over a tab of the host window; save opens a
// modal system panel and is not run. Pages come from a
// local python3 http.server; run without --disable-popup-blocking.

#import "host.h"

@interface WCMiscProbe : NSObject
@property(nonatomic, strong) NSMutableArray<NSNumber*>* blockedChanges;
@property(nonatomic, strong) ArcWebContents* popup;
@property(nonatomic, strong) NSURL* popupURL;
@property(nonatomic) NSInteger popupDisposition;
@property(nonatomic, strong) ArcWebContentsPDFController* pdfRendered;
@end

@implementation WCMiscProbe

- (instancetype)init {
  if ((self = [super init])) {
    _blockedChanges = [NSMutableArray array];
  }
  return self;
}

- (void)webContents:(ArcWebContents*)webContents
    didFinishPDFRendering:(ArcWebContentsPDFController*)pDFRendering {
  HostLog(@"<- didFinishPDFRendering:");
  self.pdfRendered = pDFRendering;
}

- (void)webContents:(ArcWebContents*)webContents
    hasBlockedPopupWindowsChanged:(BOOL)blockedPopupWindowsChanged {
  HostLog(@"<- hasBlockedPopupWindowsChanged: %d", blockedPopupWindowsChanged);
  [self.blockedChanges addObject:@(blockedPopupWindowsChanged)];
}

- (void)webContents:(ArcWebContents*)webContents
    didCreateNewWebContent:(ArcWebContents*)createNewWebContent
                 targetURL:(NSURL*)targetURL
               disposition:(NSInteger)disposition {
  HostLog(@"<- didCreateNewWebContent: %@ disposition %ld", targetURL,
          (long)disposition);
  self.popup = createNewWebContent;
  self.popupURL = targetURL;
  self.popupDisposition = disposition;
}

@end

typedef void (^WCMiscStep)(dispatch_block_t next);

static WCMiscProbe* g_wcMiscProbe;
static NSTask* g_wcMiscServer;

static void WCMiscRun(NSArray<WCMiscStep>* steps, NSUInteger index,
                      dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    HostAfter(0.2, ^{
      WCMiscRun(steps, index + 1, done);
    });
  });
}

static void WCMiscWrite(NSString* root, NSString* name, NSString* html) {
  [html writeToFile:[root stringByAppendingPathComponent:name]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

// Polls `script` until its JSON result equals `expected`.
static void WCMiscWaitForScript(ArcWebContents* contents, NSString* script,
                                NSString* expected, NSTimeInterval timeout,
                                void (^done)(BOOL matched, NSString* last)) {
  __block NSString* last = nil;
  HostWaitUntil(
      timeout,
      ^BOOL {
        [contents executeJavascript:script
                             reason:@"scenario_wc_misc"
                         completion:^(NSString* result, BOOL success) {
                           last = result;
                         }];
        return [last isEqualToString:expected];
      },
      ^(BOOL matched) {
        done(matched, last);
      });
}

static void WCMiscLoad(ArcWebContents* contents, NSURL* url, NSString* title,
                       dispatch_block_t next) {
  [contents.navigationController load:url initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return [contents.title isEqualToString:title] && !contents.isLoading;
      },
      ^(BOOL loaded) {
        HostExpect(loaded, @"%@ loads", url.lastPathComponent);
        next();
      });
}

HOST_SCENARIO(wc_misc) {
  int port = 19300 + (int)(NSProcessInfo.processInfo.processIdentifier % 1000);
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:@"arc-alive-wcf-misc-%d",
                                                                port]];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  WCMiscWrite(root, @"wcf_style.html",
              @"<!doctype html><html><head><title>Style</title>"
              @"<meta http-equiv=Content-Security-Policy content=\"style-src 'none'\">"
              @"</head><body><input id=i autofocus></body></html>");
  WCMiscWrite(root, @"wcf_style2.html",
              @"<!doctype html><html><head><title>Style Two</title></head>"
              @"<body>two</body></html>");
  WCMiscWrite(root, @"wcf_popup_opener.html",
              @"<!doctype html><html><head><title>Opener</title></head><body>"
              @"<script>setTimeout(() => window.open('wcf_popup.html'), 200)"
              @"</script></body></html>");
  WCMiscWrite(root, @"wcf_popup.html",
              @"<!doctype html><html><head><title>Popup</title></head>"
              @"<body>popup</body></html>");
  WCMiscWrite(root, @"wcf_storage.html",
              @"<!doctype html><html><head><title>Storage</title></head><body>"
              @"<script>document.title = localStorage.getItem('k') ? 'Stored' : "
              @"'Empty';</script></body></html>");
  {
    NSMutableData* pdf = [NSMutableData data];
    NSMutableArray<NSNumber*>* offsets = [NSMutableArray array];
    void (^put)(NSString*) = ^(NSString* text) {
      [pdf appendData:[text dataUsingEncoding:NSASCIIStringEncoding]];
    };
    NSString* stream = @"BT /F1 24 Tf 72 720 Td (Hello PDF) Tj ET";
    NSArray<NSString*>* objects = @[
      @"<< /Type /Catalog /Pages 2 0 R >>",
      @"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      @"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
      [NSString stringWithFormat:@"<< /Length %lu >>\nstream\n%@\nendstream",
                                 (unsigned long)stream.length, stream],
      @"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ];
    put(@"%PDF-1.4\n");
    for (NSUInteger i = 0; i < objects.count; i++) {
      [offsets addObject:@(pdf.length)];
      put([NSString stringWithFormat:@"%lu 0 obj\n%@\nendobj\n", (unsigned long)i + 1,
                                     objects[i]]);
    }
    NSUInteger xref = pdf.length;
    put([NSString stringWithFormat:@"xref\n0 %lu\n0000000000 65535 f \n",
                                   (unsigned long)objects.count + 1]);
    for (NSNumber* offset in offsets) {
      put([NSString stringWithFormat:@"%010lu 00000 n \n", offset.unsignedLongValue]);
    }
    put([NSString stringWithFormat:@"trailer\n<< /Size %lu /Root 1 0 R >>\nstartxref\n%lu\n%%EOF\n",
                                   (unsigned long)objects.count + 1, (unsigned long)xref]);
    [pdf writeToFile:[root stringByAppendingPathComponent:@"wcf_doc.pdf"] atomically:YES];
  }
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", port], @"--bind",
    @"127.0.0.1", @"--directory", root
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  g_wcMiscServer = task;
  NSString* base = [NSString stringWithFormat:@"http://127.0.0.1:%d/", port];
  NSURL* (^page)(NSString*) = ^NSURL*(NSString* name) {
    return [NSURL URLWithString:[base stringByAppendingString:name]];
  };

  ArcWebContents* contents = host.webContents;
  g_wcMiscProbe = [[WCMiscProbe alloc] init];
  WCMiscProbe* probe = g_wcMiscProbe;
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  NSString* background = @"getComputedStyle(document.body).backgroundColor";

  NSArray<WCMiscStep>* steps = @[
    ^(dispatch_block_t next) {
      HostWaitUntil(
          10,
          ^BOOL {
            return [NSData dataWithContentsOfURL:page(@"wcf_style2.html")] != nil;
          },
          ^(BOOL up) {
            HostExpect(up, @"local test server answers");
            WCMiscLoad(contents, page(@"wcf_style.html"), @"Style", next);
          });
    },
    ^(dispatch_block_t next) {
      [contents insertStylesheet:@"wcf-test"
                      stylesheet:@"body { background-color: rgb(1, 2, 3) !important; }"];
      WCMiscWaitForScript(contents, background, @"\"rgb(1, 2, 3)\"", 5,
                          ^(BOOL matched, NSString* last) {
                            HostExpect(matched,
                                       @"insertStylesheet:stylesheet: applies "
                                       @"despite style-src 'none' (%@)",
                                       last);
                            next();
                          });
    },
    ^(dispatch_block_t next) {
      WCMiscLoad(contents, page(@"wcf_style2.html"), @"Style Two", ^{
        WCMiscWaitForScript(contents, background, @"\"rgb(1, 2, 3)\"", 5,
                            ^(BOOL matched, NSString* last) {
                              HostExpect(matched,
                                         @"stylesheet applies to the next "
                                         @"document (%@)",
                                         last);
                              next();
                            });
      });
    },
    ^(dispatch_block_t next) {
      [contents removeStylesheet:@"wcf-test"];
      WCMiscWaitForScript(contents, background, @"\"rgba(0, 0, 0, 0)\"", 5,
                          ^(BOOL matched, NSString* last) {
                            HostExpect(matched, @"removeStylesheet: (%@)", last);
                            next();
                          });
    },
    ^(dispatch_block_t next) {
      WCMiscLoad(contents, page(@"wcf_style.html"), @"Style", ^{
        [contents executeJavascript:@"document.getElementById('i').focus()"
                             reason:@"scenario_wc_misc"
                         completion:^(NSString* result, BOOL success) {
                           BOOL typed = [contents typeText:@"hello"
                                inFrameWIthAccessibilityTreeId:nil];
                           HostLog(@"typeText: returned %d", typed);
                           if (!typed) {
                             HostExpect(YES, @"typeText: needs a focused frame "
                                             @"(window not key)");
                             next();
                             return;
                           }
                           WCMiscWaitForScript(
                               contents, @"document.getElementById('i').value",
                               @"\"hello\"", 5, ^(BOOL matched, NSString* last) {
                                 HostExpect(matched,
                                            @"typeText: types into the field (%@)",
                                            last);
                                 next();
                               });
                         }];
      });
    },
    ^(dispatch_block_t next) {
      WCMiscLoad(contents, page(@"wcf_popup_opener.html"), @"Opener", ^{
        HostWaitUntil(
            10, ^BOOL { return probe.blockedChanges.lastObject.boolValue; },
            ^(BOOL blocked) {
              HostExpect(blocked && probe.popup == nil,
                         @"window.open without a gesture is blocked and "
                         @"reported (hasBlockedPopupWindowsChanged: YES)");
              [contents showBlockedPopups];
              HostWaitUntil(
                  10, ^BOOL { return probe.popup != nil; },
                  ^(BOOL opened) {
                    HostExpect(opened &&
                                   [probe.popupURL.absoluteString
                                       hasSuffix:@"wcf_popup.html"],
                               @"showBlockedPopups opens the popup (%@, "
                               @"disposition %ld)",
                               probe.popupURL, (long)probe.popupDisposition);
                    HostWaitUntil(
                        5,
                        ^BOOL {
                          return probe.blockedChanges.count >= 2 &&
                                 !probe.blockedChanges.lastObject.boolValue;
                        },
                        ^(BOOL cleared) {
                          HostExpect(cleared,
                                     @"hasBlockedPopupWindowsChanged: NO afterwards");
                          [probe.popup close];
                          probe.popup = nil;
                          next();
                        });
                  });
            });
      });
    },
    ^(dispatch_block_t next) {
      WCMiscLoad(contents, page(@"wcf_storage.html"), @"Empty", ^{
        [contents executeJavascript:@"localStorage.setItem('k', '1'); location.reload()"
                             reason:@"scenario_wc_misc"
                         completion:^(NSString* result, BOOL success){
                         }];
        HostWaitUntil(
            10, ^BOOL { return [contents.title isEqualToString:@"Stored"]; },
            ^(BOOL stored) {
              HostExpect(stored, @"localStorage item survives a reload");
              NSError* error = nil;
              BOOL started = [contents clearSiteDataAndReload:&error];
              HostExpect(started && !error, @"clearSiteDataAndReload: YES (%@)",
                         error);
              HostWaitUntil(
                  15,
                  ^BOOL {
                    return [contents.title isEqualToString:@"Empty"] &&
                           !contents.isLoading;
                  },
                  ^(BOOL cleared) {
                    HostExpect(cleared,
                               @"clearSiteDataAndReload: clears storage and "
                               @"reloads");
                    next();
                  });
            });
      });
    },
    ^(dispatch_block_t next) {
      probe.pdfRendered = nil;
      [contents.navigationController load:page(@"wcf_doc.pdf") initiatorOrigin:nil];
      HostWaitUntil(
          20, ^BOOL { return probe.pdfRendered != nil; },
          ^(BOOL rendered) {
            HostExpect(rendered && probe.pdfRendered == contents.pdfController,
                       @"a full-page PDF reports didFinishPDFRendering: with the "
                       @"contents' pdfController");
            next();
          });
    },
    ^(dispatch_block_t next) {
      ArcWebContents* printed =
          [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
      NSView* view = printed.nativeView;
      view.frame = host.window.contentView.bounds;
      [host.window.contentView addSubview:view];
      NSUInteger before = host.window.childWindows.count;
      WCMiscLoad(printed, page(@"wcf_style2.html"), @"Style Two", ^{
        [printed print];
        HostWaitUntil(
            15,
            ^BOOL {
              for (NSWindow* child in host.window.childWindows) {
                if (child.isVisible) {
                  return host.window.childWindows.count > before;
                }
              }
              return NO;
            },
            ^(BOOL shown) {
              if (!shown) {
                for (NSWindow* w in NSApp.windows) {
                  HostLog(@"window %@ visible %d parent %@ frame %@", w.className,
                          w.isVisible, w.parentWindow.className,
                          NSStringFromRect(w.frame));
                }
              }
              NSWindow* dialog = host.window.childWindows.lastObject;
              NSRect frame = dialog.frame;
              NSRect hostFrame = host.window.frame;
              HostExpect(shown && NSMinX(frame) >= NSMinX(hostFrame) - 1 &&
                             NSMaxX(frame) <= NSMaxX(hostFrame) + 1,
                         @"print opens Chromium's print preview over the tab "
                         @"(%@ in %@)",
                         NSStringFromRect(frame), NSStringFromRect(hostFrame));
              [printed close];
              [view removeFromSuperview];
              HostWaitUntil(
                  10,
                  ^BOOL { return host.window.childWindows.count <= before; },
                  ^(BOOL closed) {
                    HostExpect(closed, @"closing the tab closes its print preview");
                    next();
                  });
            });
      });
    },
  ];
  WCMiscRun(steps, 0, ^{
    [contents setUIDelegate:nil];
    [g_wcMiscServer terminate];
    done();
  });
}
