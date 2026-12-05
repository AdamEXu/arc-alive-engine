// Integration report 041: every tab zoom change reaches extensions as
// chrome.tabs.onZoomChange (setZoomFactor:, resetZoomAndScaleFactors,
// tabs.setZoom and host zoom changes), with the tab's id, the old and new
// factors and the tab's zoom settings. The PDF viewer's manual, per-tab zoom
// is announced without scaling the outer page.

#import "host.h"

NSTask* HostStartPageServer(NSString* root, int port);

@interface ArcWebContents (ZoomChangeSetter)
- (void)setZoomFactor:(float)zoomFactor;
@end

@interface ZoomChangeRecorder : NSObject
@property(nonatomic) NSUInteger zoomLevelChanges;
@end

@implementation ZoomChangeRecorder

- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  if ([keyPath isEqualToString:@"zoomLevel"]) {
    _zoomLevelChanges++;
  }
}

@end

typedef void (^ZoomChangeStep)(dispatch_block_t next);

static void ZoomChangeRun(NSArray<ZoomChangeStep>* steps, NSUInteger index,
                          dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    ZoomChangeRun(steps, index + 1, done);
  });
}

static NSString* ZoomChangeWriteExtension(void) {
  NSString* dir = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-zoom-change-ext"];
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  NSDictionary* manifest = @{
    @"manifest_version" : @3,
    @"name" : @"Zoom Probe",
    @"version" : @"1.0",
    @"permissions" : @[ @"tabs" ],
  };
  [[NSJSONSerialization dataWithJSONObject:manifest options:0 error:nil]
      writeToFile:[dir stringByAppendingPathComponent:@"manifest.json"]
       atomically:YES];
  [@"<!doctype html><title>Zoom Probe</title><script src='probe.js'></script>"
      writeToFile:[dir stringByAppendingPathComponent:@"probe.html"]
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
  [@"window.events = [];\n"
   @"window.settings = {};\n"
   @"window.zooms = {};\n"
   @"chrome.tabs.onZoomChange.addListener(i => window.events.push({tab: i.tabId, "
   @"from: i.oldZoomFactor, to: i.newZoomFactor, mode: i.zoomSettings.mode, "
   @"scope: i.zoomSettings.scope}));\n"
   @"window.poll = id => {\n"
   @"  chrome.tabs.getZoomSettings(id, s => { window.settings[id] = "
   @"chrome.runtime.lastError ? 'error' : s.mode + '/' + s.scope; });\n"
   @"  chrome.tabs.getZoom(id, z => { window.zooms[id] = "
   @"chrome.runtime.lastError ? -1 : z; });\n"
   @"};\n"
   @"window.setZoom = (id, z) => {\n"
   @"  window.setZoomResult = '';\n"
   @"  chrome.tabs.setZoom(id, z, () => { window.setZoomResult = "
   @"chrome.runtime.lastError ? chrome.runtime.lastError.message : 'ok'; });\n"
   @"};\n"
   @"window.ready = true;\n"
      writeToFile:[dir stringByAppendingPathComponent:@"probe.js"]
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
  return dir;
}

static void ZoomChangeWritePDF(NSString* path) {
  CGRect box = CGRectMake(0, 0, 612, 792);
  CGContextRef pdf = CGPDFContextCreateWithURL(
      (__bridge CFURLRef)[NSURL fileURLWithPath:path], &box, NULL);
  for (int page = 0; page < 3; page++) {
    CGPDFContextBeginPage(pdf, NULL);
    CGContextSetRGBFillColor(pdf, 0.2, 0.4, 0.8 - page * 0.2, 1);
    CGContextFillRect(pdf, CGRectMake(72, 72, 468, 648));
    CGPDFContextEndPage(pdf);
  }
  CGPDFContextClose(pdf);
  CGContextRelease(pdf);
}

static BOOL ZoomChangeNear(id value, double expected) {
  return [value isKindOfClass:[NSNumber class]] &&
         fabs([value doubleValue] - expected) < 0.005;
}

static NSArray<NSDictionary*>* ZoomChangeEventsFor(NSArray* events, NSNumber* tab,
                                                    NSUInteger since) {
  NSMutableArray<NSDictionary*>* list = [NSMutableArray array];
  for (NSUInteger i = since; i < events.count; i++) {
    NSDictionary* event = events[i];
    if ([event isKindOfClass:[NSDictionary class]] &&
        [event[@"tab"] isEqual:tab]) {
      [list addObject:event];
    }
  }
  return list;
}

static NSDictionary* ZoomChangeFind(NSArray* events, NSNumber* tab,
                                    NSUInteger since, double to) {
  for (NSDictionary* event in ZoomChangeEventsFor(events, tab, since)) {
    if (ZoomChangeNear(event[@"to"], to)) {
      return event;
    }
  }
  return nil;
}

static void ZoomChangeReadEvents(ArcWebContents* probe,
                                 void (^done)(NSArray* events)) {
  HostEval(probe, @"JSON.stringify(window.events || [])", ^(NSString* value) {
    id parsed =
        value ? [NSJSONSerialization
                    JSONObjectWithData:[value dataUsingEncoding:NSUTF8StringEncoding]
                               options:0
                                 error:nil]
              : nil;
    done([parsed isKindOfClass:[NSArray class]] ? parsed : @[]);
  });
}

static void ZoomChangeWaitForEvents(ArcWebContents* probe, NSTimeInterval timeout,
                                    BOOL (^condition)(NSArray* events),
                                    void (^done)(NSArray* events)) {
  NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
  __block void (^poll)(void);
  __block __weak void (^weakPoll)(void);
  poll = ^{
    ZoomChangeReadEvents(probe, ^(NSArray* events) {
      if (condition(events) || deadline.timeIntervalSinceNow < 0) {
        poll = nil;
        HostLog(@"zoom_change events: %@", events);
        done(events);
        return;
      }
      void (^again)(void) = weakPoll;
      HostAfter(0.1, again);
    });
  };
  weakPoll = poll;
  poll();
}

static NSString* ZoomChangeDescribe(NSDictionary* event) {
  return event ? [NSString stringWithFormat:@"%@ -> %@ %@/%@", event[@"from"],
                                            event[@"to"], event[@"mode"],
                                            event[@"scope"]]
               : @"none";
}

HOST_SCENARIO(zoom_change) {
  int port = 18200 + (int)(NSProcessInfo.processInfo.processIdentifier % 400);
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-zoom-change-pages"];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  for (NSString* name in @[ @"A", @"B" ]) {
    [[NSString stringWithFormat:@"<!doctype html><title>Page %@</title><p>%@", name,
                                name]
        writeToFile:[root stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"%@.html",
                                                         name.lowercaseString]]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
  }
  ZoomChangeWritePDF([root stringByAppendingPathComponent:@"doc.pdf"]);
  NSTask* server = HostStartPageServer(root, port);
  NSURL* (^page)(NSString*) = ^NSURL*(NSString* name) {
    return [NSURL
        URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/%@", port, name]];
  };

  ZoomChangeRecorder* recorder = [[ZoomChangeRecorder alloc] init];
  ArcBrowserContextExtensions* extensions = host.context.extensions;
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  NSWindow* window =
      [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 80, 900, 700)
                                  styleMask:NSWindowStyleMaskTitled |
                                            NSWindowStyleMaskResizable
                                    backing:NSBackingStoreBuffered
                                      defer:NO];
  window.releasedWhenClosed = NO;
  [browser setWindow:window];
  NSView* content = window.contentView;
  [window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];

  ArcWebContents* (^newTab)(void) = ^ArcWebContents* {
    ArcWebContents* tab =
        [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
    tab.nativeView.frame = content.bounds;
    return tab;
  };
  ArcWebContents* tabA = newTab();
  ArcWebContents* tabB = newTab();
  ArcWebContents* probe = newTab();
  ArcWebContents* pdf = newTab();
  [content addSubview:pdf.nativeView];
  [pdf addObserver:recorder forKeyPath:@"zoomLevel" options:0 context:NULL];
  [tabA.navigationController load:page(@"a.html") initiatorOrigin:nil];
  [tabB.navigationController load:page(@"b.html") initiatorOrigin:nil];
  NSNumber* idA = @(tabA.sessionId.identifier);
  NSNumber* idB = @(tabB.sessionId.identifier);
  NSNumber* idP = @(pdf.sessionId.identifier);
  __block NSString* extensionId = nil;
  __block float fit = 1.0f;
  __block NSUInteger mark = 0;
  __block NSString* pixelRatio = nil;

  NSArray<ZoomChangeStep>* steps = @[
    ^(dispatch_block_t next) {
      HostWaitUntil(
          15,
          ^BOOL {
            return extensions.isExtensionSystemReady &&
                   [tabA.title isEqualToString:@"Page A"] && !tabA.isLoading &&
                   [tabB.title isEqualToString:@"Page B"] && !tabB.isLoading;
          },
          ^(BOOL ready) {
            HostExpect(ready, @"zoom_change: extension system ready, pages loaded");
            [tabA resetZoomAndScaleFactors];
            [extensions installExtensionFromUnpackedPath:ZoomChangeWriteExtension()
                                              completion:^(NSString* installed,
                                                           NSUInteger result) {
                                                extensionId = installed;
                                              }];
            HostWaitUntil(
                10,
                ^BOOL {
                  return extensionId.length > 0;
                },
                ^(BOOL installed) {
                  HostExpect(installed, @"zoom_change: probe extension installed");
                  [probe.navigationController
                                 load:[NSURL URLWithString:
                                                 [NSString stringWithFormat:
                                                               @"chrome-extension://"
                                                               @"%@/probe.html",
                                                               extensionId]]
                      initiatorOrigin:nil];
                  HostWaitForScript(
                      probe, @"String(window.ready === true)", @"true", 10,
                      ^(NSString* last) {
                        HostExpect([last isEqualToString:@"true"],
                                   @"zoom_change: probe page listens for "
                                   @"tabs.onZoomChange");
                        next();
                      });
                });
          });
    },
    ^(dispatch_block_t next) {
      [pdf.navigationController load:page(@"doc.pdf") initiatorOrigin:nil];
      HostWaitForScript(
          probe,
          [NSString stringWithFormat:@"window.poll(%@); window.settings[%@] || ''",
                                     idP, idP],
          @"manual/per-tab", 20, ^(NSString* last) {
            HostExpect([last isEqualToString:@"manual/per-tab"],
                       @"zoom_change: the PDF viewer puts its tab in manual, "
                       @"per-tab zoom (%@)",
                       last);
            ZoomChangeWaitForEvents(
                probe, 10,
                ^BOOL(NSArray* events) {
                  return ZoomChangeEventsFor(events, idP, 0).count > 0;
                },
                ^(NSArray* events) {
                  HostAfter(1, ^{
                    fit = pdf.zoomLevel;
                    NSDictionary* fitEvent = ZoomChangeFind(events, idP, 0, fit);
                    HostExpect(fabsf(fit - 1.0f) < 0.005f ||
                                   [fitEvent[@"mode"] isEqual:@"manual"],
                               @"zoom_change: the viewer's own tabs.setZoom (fit "
                               @"to width %.4f) is announced (%@)",
                               fit, ZoomChangeDescribe(fitEvent));
                    next();
                  });
                });
          });
    },
    ^(dispatch_block_t next) {
      ZoomChangeReadEvents(probe, ^(NSArray* before) {
        mark = before.count;
        [tabA setZoomFactor:1.1f];
        ZoomChangeWaitForEvents(
            probe, 5,
            ^BOOL(NSArray* events) {
              return ZoomChangeFind(events, idA, mark, 1.1) &&
                     ZoomChangeFind(events, idB, mark, 1.1);
            },
            ^(NSArray* events) {
              NSDictionary* a = ZoomChangeFind(events, idA, mark, 1.1);
              HostExpect(ZoomChangeNear(a[@"from"], 1.0) &&
                             [a[@"mode"] isEqual:@"automatic"] &&
                             [a[@"scope"] isEqual:@"per-origin"],
                         @"zoom_change: setZoomFactor: 1.1 on an HTML tab sends "
                         @"onZoomChange 1 -> 1.1 automatic/per-origin with its "
                         @"tab id %@ (%@)",
                         idA, ZoomChangeDescribe(a));
              NSDictionary* b = ZoomChangeFind(events, idB, mark, 1.1);
              HostExpect([b[@"mode"] isEqual:@"automatic"] &&
                             [b[@"scope"] isEqual:@"per-origin"],
                         @"zoom_change: the host zoom change is announced for the "
                         @"other tab on the host (%@)",
                         ZoomChangeDescribe(b));
              BOOL pdfUnchanged = fabsf(pdf.zoomLevel - fit) < 0.005f;
              for (NSDictionary* event in ZoomChangeEventsFor(events, idP, mark)) {
                pdfUnchanged &= ZoomChangeNear(event[@"to"], fit) &&
                                [event[@"mode"] isEqual:@"manual"];
              }
              HostExpect(pdfUnchanged,
                         @"zoom_change: the PDF tab's manual zoom stays %.4f (%f)",
                         fit, pdf.zoomLevel);
              mark = events.count;
              [tabA resetZoomAndScaleFactors];
              ZoomChangeWaitForEvents(
                  probe, 5,
                  ^BOOL(NSArray* after) {
                    return ZoomChangeFind(after, idA, mark, 1.0) != nil;
                  },
                  ^(NSArray* after) {
                    NSDictionary* reset = ZoomChangeFind(after, idA, mark, 1.0);
                    HostExpect(ZoomChangeNear(reset[@"from"], 1.1) &&
                                   [reset[@"mode"] isEqual:@"automatic"],
                               @"zoom_change: resetZoomAndScaleFactors sends "
                               @"onZoomChange 1.1 -> 1 (%@)",
                               ZoomChangeDescribe(reset));
                    next();
                  });
            });
      });
    },
    ^(dispatch_block_t next) {
      HostEval(pdf, @"String(window.devicePixelRatio)", ^(NSString* ratio) {
        pixelRatio = ratio;
        ZoomChangeReadEvents(probe, ^(NSArray* before) {
          mark = before.count;
          NSUInteger kvo = recorder.zoomLevelChanges;
          [pdf setZoomFactor:0.67f];
          HostWaitUntil(
              2,
              ^BOOL {
                return recorder.zoomLevelChanges > kvo;
              },
              ^(BOOL observed) {
                HostExpect(observed && fabsf(pdf.zoomLevel - 0.67f) < 0.005f,
                           @"zoom_change: setZoomFactor: 0.67 on the PDF tab "
                           @"updates zoomLevel with KVO (%f)",
                           pdf.zoomLevel);
              });
          ZoomChangeWaitForEvents(
              probe, 5,
              ^BOOL(NSArray* events) {
                return ZoomChangeFind(events, idP, mark, 0.67) != nil;
              },
              ^(NSArray* events) {
                NSDictionary* event = ZoomChangeFind(events, idP, mark, 0.67);
                HostExpect(ZoomChangeNear(event[@"from"], fit) &&
                               [event[@"mode"] isEqual:@"manual"] &&
                               [event[@"scope"] isEqual:@"per-tab"],
                           @"zoom_change: setZoomFactor: 0.67 on the PDF tab sends "
                           @"onZoomChange %.4f -> 0.67 manual/per-tab with the "
                           @"tab id %@ (%@)",
                           fit, idP, ZoomChangeDescribe(event));
                HostExpect(ZoomChangeEventsFor(events, idP, mark).count == 1,
                           @"zoom_change: exactly one event for the call (%lu)",
                           (unsigned long)ZoomChangeEventsFor(events, idP, mark)
                               .count);
                HostExpect(fabsf(tabA.zoomLevel - 1.0f) < 0.005f,
                           @"zoom_change: the HTML tab on the same host keeps "
                           @"zoom 1 (%f)",
                           tabA.zoomLevel);
                HostEval(pdf, @"String(window.devicePixelRatio)",
                         ^(NSString* after) {
                           HostExpect(pixelRatio.length && [after isEqual:pixelRatio],
                                      @"zoom_change: the outer PDF page is not "
                                      @"scaled in manual mode (devicePixelRatio "
                                      @"%@ then %@)",
                                      pixelRatio, after);
                           next();
                         });
              });
        });
      });
    },
    ^(dispatch_block_t next) {
      ZoomChangeReadEvents(probe, ^(NSArray* before) {
        mark = before.count;
        [pdf resetZoomAndScaleFactors];
        ZoomChangeWaitForEvents(
            probe, 5,
            ^BOOL(NSArray* events) {
              return ZoomChangeFind(events, idP, mark, 1.0) != nil;
            },
            ^(NSArray* events) {
              NSDictionary* event = ZoomChangeFind(events, idP, mark, 1.0);
              HostExpect(ZoomChangeNear(event[@"from"], 0.67) &&
                             [event[@"mode"] isEqual:@"manual"] &&
                             fabsf(pdf.zoomLevel - 1.0f) < 0.005f,
                         @"zoom_change: resetZoomAndScaleFactors on the PDF tab "
                         @"sends onZoomChange 0.67 -> 1 manual (%@, zoomLevel %f)",
                         ZoomChangeDescribe(event), pdf.zoomLevel);
              next();
            });
      });
    },
    ^(dispatch_block_t next) {
      ZoomChangeReadEvents(probe, ^(NSArray* before) {
        mark = before.count;
        NSUInteger kvo = recorder.zoomLevelChanges;
        HostEval(probe, [NSString stringWithFormat:@"window.setZoom(%@, 0.8); 'ok'", idP],
                 ^(NSString* started) {
                   ZoomChangeWaitForEvents(
                       probe, 5,
                       ^BOOL(NSArray* events) {
                         return ZoomChangeFind(events, idP, mark, 0.8) != nil;
                       },
                       ^(NSArray* events) {
                         NSDictionary* event = ZoomChangeFind(events, idP, mark, 0.8);
                         HostExpect(ZoomChangeNear(event[@"from"], 1.0) &&
                                        [event[@"mode"] isEqual:@"manual"] &&
                                        [event[@"scope"] isEqual:@"per-tab"],
                                    @"zoom_change: tabs.setZoom(0.8) on the PDF tab "
                                    @"sends onZoomChange 1 -> 0.8 manual/per-tab (%@)",
                                    ZoomChangeDescribe(event));
                         HostExpect(recorder.zoomLevelChanges > kvo &&
                                        fabsf(pdf.zoomLevel - 0.8f) < 0.005f,
                                    @"zoom_change: tabs.setZoom updates zoomLevel "
                                    @"with KVO (%f)",
                                    pdf.zoomLevel);
                         next();
                       });
                 });
      });
    },
    ^(dispatch_block_t next) {
      [pdf removeObserver:recorder forKeyPath:@"zoomLevel"];
      [pdf.nativeView removeFromSuperview];
      for (ArcWebContents* tab in @[ tabA, tabB, probe, pdf ]) {
        [tab close];
      }
      [extensions uninstallExtension:extensionId];
      [browser tryToCloseSkipBeforeUnloadHandlers:YES
                                         callback:^(NSInteger result) {
                                         }];
      HostAfter(2, next);
    },
  ];
  ZoomChangeRun(steps, 0, ^{
    [server terminate];
    [server waitUntilExit];
    [window orderOut:nil];
    done();
  });
}
