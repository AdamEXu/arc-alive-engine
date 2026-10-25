// Background tabs (integration report 003, soak): a tab whose view the app
// takes out of the window, hides, or leaves in a window that is ordered out
// must be hidden to the page (document.visibilityState "hidden", no
// requestAnimationFrame, throttled timers) and its renderer must go quiet; a
// freezing vote 0 on a hidden tab stops its timers. The target page draws a
// canvas from requestAnimationFrame and a 16 ms interval and runs in its own
// renderer (localhost) next to a static control tab (127.0.0.1). The covered
// case (an opaque view over the tab) is logged only: Chromium cannot see it.

#import "host.h"
#import "host_metrics.h"

NSTask* HostStartPageServer(NSString* root, int port);

static NSString* const kAnimPage =
    @"<html><head><title>Anim</title></head><body style='margin:0'>"
    @"<canvas id=c width=600 height=400></canvas><script>"
    @"window.frames_ = 0; window.ticks_ = []; window.states_ = [];"
    @"const c = document.getElementById('c').getContext('2d');"
    @"function draw(t) {"
    @"  c.fillStyle = 'hsl(' + (t / 10 % 360) + ',80%,50%)';"
    @"  c.fillRect(0, 0, 600, 400);"
    @"  for (let i = 0; i < 200; i++) {"
    @"    c.fillStyle = 'rgba(0,0,0,0.1)';"
    @"    c.beginPath(); c.arc((t / 3 + i * 37) % 600, (i * 53) % 400, 20, 0, 7);"
    @"    c.fill();"
    @"  }"
    @"}"
    @"function frame(t) { window.frames_++; draw(t); requestAnimationFrame(frame); }"
    @"requestAnimationFrame(frame);"
    @"setInterval(() => { window.ticks_.push(Date.now());"
    @"  if (window.ticks_.length > 5000) window.ticks_.splice(0, 1000); }, 16);"
    @"document.addEventListener('visibilitychange', () =>"
    @"  window.states_.push(document.visibilityState));"
    @"</script></body></html>";

static NSString* const kStaticPage =
    @"<html><head><title>Static</title></head><body>static control</body></html>";

typedef void (^BGStep)(dispatch_block_t next);

@interface BackgroundProbe : NSObject
@property(nonatomic, weak) HostDelegate* host;
@property(nonatomic, strong) ArcWebContents* target;
@property(nonatomic, strong) ArcWebContents* control;
@property(nonatomic, strong) NSWindow* parking;
@property(nonatomic) pid_t targetPid;
@property(nonatomic) double visibleCpu;
@end

@implementation BackgroundProbe

- (void)run:(NSString*)script done:(void (^)(NSDictionary*))done {
  [_target executeJavascript:script
                      reason:@"test"
                  completion:^(NSString* result, BOOL success) {
                    id value = nil;
                    if (success && result) {
                      value = [NSJSONSerialization
                          JSONObjectWithData:[result dataUsingEncoding:
                                                         NSUTF8StringEncoding]
                                     options:NSJSONReadingFragmentsAllowed
                                       error:nil];
                      if ([value isKindOfClass:NSString.class]) {
                        value = [NSJSONSerialization
                            JSONObjectWithData:[value dataUsingEncoding:
                                                          NSUTF8StringEncoding]
                                       options:0
                                         error:nil];
                      }
                    }
                    done([value isKindOfClass:NSDictionary.class] ? value : nil);
                  }];
}

- (void)pageState:(void (^)(NSDictionary*))done {
  [self run:@"JSON.stringify({v: document.visibilityState, f: window.frames_,"
            @" n: window.ticks_.length, t: Date.now()})"
       done:done];
}

// Measures `seconds` of the target: renderer CPU %, rAF frames and interval
// ticks counted by the page, and its visibility state at the end.
- (void)measure:(double)seconds
           done:(void (^)(double cpu, NSInteger frames, NSInteger ticks,
                          NSString* state))done {
  [self pageState:^(NSDictionary* before) {
    NSDictionary* cpuBefore = HostRendererCPU();
    double start = NSProcessInfo.processInfo.systemUptime;
    HostAfter(seconds, ^{
      NSDictionary* cpuAfter = HostRendererCPU();
      double elapsed = NSProcessInfo.processInfo.systemUptime - start;
      double cpu = 100.0 *
                   ([cpuAfter[@(self.targetPid)] doubleValue] -
                    [cpuBefore[@(self.targetPid)] doubleValue]) /
                   elapsed;
      [self pageState:^(NSDictionary* after) {
        done(cpu, [after[@"f"] integerValue] - [before[@"f"] integerValue],
             [after[@"n"] integerValue] - [before[@"n"] integerValue],
             after[@"v"] ?: @"(no answer)");
      }];
    });
  }];
}

- (void)findTargetRenderer:(dispatch_block_t)next {
  NSDictionary* before = HostRendererCPU();
  HostAfter(3.0, ^{
    NSDictionary* after = HostRendererCPU();
    double best = -1;
    for (NSNumber* pid in after) {
      double used = [after[pid] doubleValue] - [before[pid] doubleValue];
      if (used > best) {
        best = used;
        self.targetPid = pid.intValue;
      }
    }
    self.visibleCpu = 100.0 * best / 3.0;
    HostLog(@"background: target renderer pid %d, %.1f%% CPU while visible "
            @"(%lu renderers)",
            self.targetPid, self.visibleCpu, (unsigned long)after.count);
    next();
  });
}

- (void)checkHidden:(NSString*)name
              apply:(dispatch_block_t)apply
            restore:(dispatch_block_t)restore
             settle:(double)settle
             strict:(BOOL)strict
               next:(dispatch_block_t)next {
  apply();
  HostAfter(settle, ^{
    NSInteger engineVisibility = self.target.visibility;
    [self measure:4.0
             done:^(double cpu, NSInteger frames, NSInteger ticks,
                    NSString* state) {
               HostLog(@"background %@: renderer %.2f%% CPU, %ld frames, %ld "
                       @"interval ticks in 4 s, page %@, engine visibility %ld",
                       name, cpu, (long)frames, (long)ticks, state,
                       (long)engineVisibility);
               if (strict) {
                 HostExpect([state isEqualToString:@"hidden"],
                            @"background %@: document.visibilityState hidden "
                            @"(%@)",
                            name, state);
                 HostExpect(frames <= 1,
                            @"background %@: no requestAnimationFrame callbacks "
                            @"(%ld)",
                            name, (long)frames);
                 HostExpect(ticks <= 8,
                            @"background %@: 16 ms interval throttled to about "
                            @"1 Hz (%ld ticks in 4 s)",
                            name, (long)ticks);
                 HostExpect(cpu < 1.0,
                            @"background %@: renderer under 1%% CPU (%.2f%%, "
                            @"%.1f%% visible)",
                            name, cpu, self.visibleCpu);
                 HostExpect(engineVisibility != 2,
                            @"background %@: ArcWebContents.visibility not "
                            @"visible (%ld)",
                            name, (long)engineVisibility);
               }
               restore();
               HostAfter(2.0, ^{
                 [self measure:2.0
                          done:^(double cpu2, NSInteger frames2, NSInteger t2,
                                 NSString* state2) {
                            HostExpect([state2 isEqualToString:@"visible"] &&
                                           frames2 > 10,
                                       @"background %@: visible and animating "
                                       @"again after restoring (%@, %ld frames)",
                                       name, state2, (long)frames2);
                            next();
                          }];
               });
             }];
  });
}

- (void)checkFreezing:(dispatch_block_t)next {
  NSView* view = _target.nativeView;
  NSView* parent = view.superview;
  [view removeFromSuperview];
  HostAfter(2.0, ^{
    ArcFreezingVoteToken* vote = [self.target emitFreezingVote:0];
    double frozenFrom = [NSDate date].timeIntervalSince1970 * 1000 + 500;
    HostAfter(5.0, ^{
      double frozenTo = [NSDate date].timeIntervalSince1970 * 1000;
      [vote clearVote];
      [self run:[NSString stringWithFormat:
                              @"JSON.stringify({n: window.ticks_.filter(t => t "
                              @">= %.0f && t <= %.0f).length})",
                              frozenFrom, frozenTo]
           done:^(NSDictionary* result) {
             NSInteger ticks = [result[@"n"] integerValue];
             HostLog(@"background freezing vote 0 while hidden: %ld interval "
                     @"ticks in 4.5 s",
                     (long)ticks);
             HostExpect(result && ticks == 0,
                        @"background: a hidden tab with freezing vote 0 runs no "
                        @"timers (%ld ticks)",
                        (long)ticks);
             [parent addSubview:view];
             HostAfter(2.0, next);
           }];
    });
  });
}

@end

static BackgroundProbe* g_background;

HOST_SCENARIO(background) {
  int port = 8793;
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-background-pages"];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [kAnimPage writeToFile:[root stringByAppendingPathComponent:@"anim.html"]
              atomically:YES
                encoding:NSUTF8StringEncoding
                   error:nil];
  [kStaticPage writeToFile:[root stringByAppendingPathComponent:@"static.html"]
                atomically:YES
                  encoding:NSUTF8StringEncoding
                     error:nil];
  NSTask* server = HostStartPageServer(root, port);
  BackgroundProbe* probe = [[BackgroundProbe alloc] init];
  g_background = probe;
  probe.host = host;

  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  [browser setWindow:host.window];
  probe.control = [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  probe.target = [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  NSView* content = host.window.contentView;
  host.webContents.nativeView.hidden = YES;
  NSRect left, right;
  NSDivideRect(content.bounds, &left, &right, NSWidth(content.bounds) / 2,
               NSMinXEdge);
  probe.control.nativeView.frame = left;
  probe.target.nativeView.frame = right;
  [content addSubview:probe.control.nativeView];
  [content addSubview:probe.target.nativeView];
  id activity = [NSProcessInfo.processInfo
      beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                        reason:@"background measurement"];
  host.window.level = NSFloatingWindowLevel;
  [host.window orderFrontRegardless];

  NSString* base = [NSString stringWithFormat:@"http://127.0.0.1:%d/", port];
  NSString* targetURL =
      [NSString stringWithFormat:@"http://localhost:%d/anim.html", port];
  HostWaitUntil(
      10,
      ^BOOL {
        return [NSData dataWithContentsOfURL:
                           [NSURL URLWithString:[base stringByAppendingString:
                                                          @"static.html"]]] != nil;
      },
      ^(BOOL up) {
        HostExpect(up, @"background: local page server answers");
        [probe.control.navigationController
                       load:[NSURL URLWithString:[base stringByAppendingString:
                                                          @"static.html"]]
            initiatorOrigin:nil];
        [probe.target.navigationController load:[NSURL URLWithString:targetURL]
                                initiatorOrigin:nil];
        HostWaitUntil(
            15,
            ^BOOL {
              return [probe.target.title isEqualToString:@"Anim"] &&
                     !probe.target.isLoading &&
                     [probe.control.title isEqualToString:@"Static"] &&
                     !probe.control.isLoading;
            },
            ^(BOOL loaded) {
              HostExpect(loaded, @"background: both tabs loaded");
              HostLog(@"background: window occlusion visible %d",
                      (host.window.occlusionState &
                       NSWindowOcclusionStateVisible) != 0);
              NSView* view = probe.target.nativeView;
              NSArray<BGStep>* steps = @[
                ^(dispatch_block_t next) {
                  HostAfter(2.0, ^{
                    [probe findTargetRenderer:next];
                  });
                },
                ^(dispatch_block_t next) {
                  [probe measure:3.0
                            done:^(double cpu, NSInteger frames, NSInteger ticks,
                                   NSString* state) {
                              HostLog(@"background visible: renderer %.2f%% CPU, "
                                      @"%ld frames, %ld ticks in 3 s, page %@",
                                      cpu, (long)frames, (long)ticks, state);
                              HostExpect(frames > 30,
                                         @"background: the target animates "
                                         @"while visible (%ld frames)",
                                         (long)frames);
                              next();
                            }];
                },
                ^(dispatch_block_t next) {
                  [probe checkHidden:@"detached"
                               apply:^{
                                 [view removeFromSuperview];
                               }
                             restore:^{
                               [content addSubview:view];
                             }
                              settle:2.0
                              strict:YES
                                next:next];
                },
                ^(dispatch_block_t next) {
                  [probe checkHidden:@"hidden view"
                               apply:^{
                                 view.hidden = YES;
                               }
                             restore:^{
                               view.hidden = NO;
                             }
                              settle:2.0
                              strict:YES
                                next:next];
                },
                ^(dispatch_block_t next) {
                  NSWindow* parking = [[NSWindow alloc]
                      initWithContentRect:NSMakeRect(0, 0, 600, 400)
                                styleMask:NSWindowStyleMaskBorderless
                                  backing:NSBackingStoreBuffered
                                    defer:NO];
                  parking.releasedWhenClosed = NO;
                  probe.parking = parking;
                  [probe checkHidden:@"window ordered out"
                               apply:^{
                                 [view removeFromSuperview];
                                 [parking.contentView addSubview:view];
                                 [parking orderFront:nil];
                                 [parking orderOut:nil];
                               }
                             restore:^{
                               [view removeFromSuperview];
                               [content addSubview:view];
                             }
                              settle:3.0
                              strict:YES
                                next:next];
                },
                ^(dispatch_block_t next) {
                  NSView* cover = [[NSView alloc] initWithFrame:view.frame];
                  cover.wantsLayer = YES;
                  cover.layer.backgroundColor = NSColor.blackColor.CGColor;
                  [probe checkHidden:@"covered by an opaque view (log only)"
                               apply:^{
                                 [content addSubview:cover
                                          positioned:NSWindowAbove
                                          relativeTo:view];
                               }
                             restore:^{
                               [cover removeFromSuperview];
                             }
                              settle:2.0
                              strict:NO
                                next:next];
                },
                ^(dispatch_block_t next) {
                  [probe checkFreezing:next];
                },
              ];
              __block NSUInteger index = 0;
              __block void (^step)(void);
              void (^stepBlock)(void) = ^{
                if (index >= steps.count) {
                  step = nil;
                  [probe.target.nativeView removeFromSuperview];
                  [probe.control.nativeView removeFromSuperview];
                  [probe.target close];
                  [probe.control close];
                  [probe.parking close];
                  [server terminate];
                  host.window.level = NSNormalWindowLevel;
                  host.webContents.nativeView.hidden = NO;
                  [NSProcessInfo.processInfo endActivity:activity];
                  done();
                  return;
                }
                steps[index++](step);
              };
              step = stepBlock;
              stepBlock();
            });
      });
}
