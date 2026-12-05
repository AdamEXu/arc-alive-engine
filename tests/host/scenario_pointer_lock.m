// Integration report 038: element.requestPointerLock() must lock the pointer
// as in Chrome. A click on the page's canvas locks it (pointerLockElement,
// pointerlockchange, the promise resolves, the app hears
// didChangePointerLock:), synthesized motion arrives as movementX/Y beyond
// the window edge, and Esc, a tab switch, the window losing key, the page's
// exitPointerLock() and a navigation release it. Requests without a user
// gesture, from a hidden tab and right after the user escaped are refused
// with pointerlockerror.

#import "host.h"

static const int kPointerLockPort = 8811;

static NSString* const kPointerLockPage =
    @"<html><head><title>Pointer lock</title></head><body style='margin:0'>"
    @"<canvas id=c style='display:block;width:100vw;height:100vh'></canvas>"
    @"<script>"
    @"const c = document.getElementById('c');"
    @"c.width = 800; c.height = 600;"
    @"c.getContext('2d').fillStyle = '#48a'; c.getContext('2d').fillRect(0, 0, 800, 600);"
    @"window.log_ = {changes: 0, errors: 0, promise: 'none', moves: [], keys: []};"
    @"window.armed_ = false; window.opts_ = undefined;"
    @"document.addEventListener('pointerlockchange', () => log_.changes++);"
    @"document.addEventListener('pointerlockerror', () => log_.errors++);"
    @"document.addEventListener('mousemove', e => {"
    @"  if (document.pointerLockElement) log_.moves.push([e.movementX, e.movementY]);"
    @"});"
    @"document.addEventListener('keydown', e => log_.keys.push(e.key));"
    @"window.request = () => {"
    @"  log_.promise = 'pending';"
    @"  let p;"
    @"  try { p = c.requestPointerLock(window.opts_); }"
    @"  catch (e) { log_.promise = 'threw ' + e.name; return; }"
    @"  if (p && p.then) p.then(() => log_.promise = 'resolved',"
    @"                         e => log_.promise = 'rejected ' + e.name);"
    @"  else log_.promise = 'no promise';"
    @"};"
    @"c.addEventListener('mousedown', () => {"
    @"  if (!window.armed_) return;"
    @"  window.armed_ = false; window.request();"
    @"});"
    @"</script></body></html>";

static NSString* const kPointerLockState =
    @"JSON.stringify({el: document.pointerLockElement ? "
    @"document.pointerLockElement.id : null, changes: log_.changes, "
    @"errors: log_.errors, promise: log_.promise, moves: log_.moves, "
    @"keys: log_.keys, active: navigator.userActivation.isActive, "
    @"vis: document.visibilityState})";

typedef void (^PLStep)(dispatch_block_t next);

@interface PointerLockProbe : NSObject
@property(nonatomic, weak) HostDelegate* host;
@property(nonatomic, strong) ArcWebContents* contents;
@property(nonatomic, strong) ArcWebContents* other;
@property(nonatomic, strong) NSWindow* blurWindow;
@property(nonatomic, strong) NSTask* server;
@property(nonatomic, strong) NSMutableArray<NSString*>* notices;
@property(nonatomic, strong) NSDictionary* state;
@property(nonatomic) NSTimeInterval escapeTime;
@end

@implementation PointerLockProbe

- (void)webContents:(ArcWebContents*)webContents
    didChangePointerLock:(BOOL)pointerLock
        requestingOrigin:(NSString*)requestingOrigin {
  [_notices addObject:pointerLock ? [@"lock " stringByAppendingString:requestingOrigin ?: @"(nil)"]
                                  : @"unlock"];
}

- (NSString*)origin {
  return [NSString stringWithFormat:@"http://127.0.0.1:%d", kPointerLockPort];
}

- (NSURL*)pageURL:(NSString*)query {
  return [NSURL URLWithString:[NSString stringWithFormat:@"%@/pl.html%@", [self origin],
                                                          query ?: @""]];
}

- (void)readState:(void (^)(NSDictionary*))done {
  HostEval(_contents, kPointerLockState, ^(NSString* result) {
    id value = result ? [NSJSONSerialization
                            JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding]
                                       options:0
                                         error:nil]
                      : nil;
    self.state = [value isKindOfClass:NSDictionary.class] ? value : @{};
    done(self.state);
  });
}

- (void)waitFor:(BOOL (^)(NSDictionary*))condition
        timeout:(NSTimeInterval)timeout
           done:(void (^)(NSDictionary*))done {
  NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
  __block void (^poll)(void);
  poll = ^{
    [self readState:^(NSDictionary* state) {
      if (condition(state) || deadline.timeIntervalSinceNow < 0) {
        done(state);
        poll = nil;
        return;
      }
      HostAfter(0.1, poll);
    }];
  };
  poll();
}

- (void)eval:(NSString*)script mark:(void (^)(NSInteger mark))done {
  NSString* marked =
      [script stringByAppendingString:@"; String(log_.changes + log_.errors)"];
  HostEval(_contents, marked, ^(NSString* result) {
    done(result.integerValue);
  });
}

- (void)request:(void (^)(NSInteger mark))done {
  [self eval:@"window.request()" mark:done];
}

- (void)clickArmed:(NSString*)opts done:(void (^)(NSInteger mark))done {
  NSString* script = [NSString
      stringWithFormat:@"window.opts_ = %@; window.armed_ = true; log_.promise = 'pending'",
                       opts ?: @"undefined"];
  [self eval:script
        mark:^(NSInteger mark) {
          HostClickView(self.host.window, self.contents.nativeView);
          done(mark);
        }];
}

- (void)waitEventsAfter:(NSInteger)mark done:(void (^)(NSDictionary*))done {
  [self waitFor:^BOOL(NSDictionary* s) {
    return ![s[@"promise"] isEqual:@"pending"] &&
           [s[@"changes"] integerValue] + [s[@"errors"] integerValue] > mark;
  }
       timeout:5
          done:done];
}

- (void)waitUnlock:(dispatch_block_t)trigger done:(void (^)(NSDictionary*))done {
  [self readState:^(NSDictionary* before) {
    NSInteger mark = [before[@"changes"] integerValue];
    trigger();
    [self waitFor:^BOOL(NSDictionary* s) {
      return s[@"el"] == NSNull.null && [s[@"changes"] integerValue] > mark;
    }
         timeout:5
            done:done];
  }];
}

- (NSInteger)changes {
  return [_state[@"changes"] integerValue];
}

- (NSInteger)errors {
  return [_state[@"errors"] integerValue];
}

- (NSString*)lastNotice {
  return _notices.lastObject ?: @"(none)";
}

- (void)showTab:(ArcWebContents*)shown hide:(ArcWebContents*)hidden {
  NSView* pane = _host.window.contentView;
  [hidden.nativeView removeFromSuperview];
  hidden.visibility = 0;
  NSView* view = shown.nativeView;
  view.frame = pane.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [pane addSubview:view];
  shown.visibility = 2;
}

- (NSEvent*)lockedMoveIn:(NSView*)view dx:(int64_t)dx dy:(int64_t)dy {
  NSPoint center = [view convertPoint:NSMakePoint(NSMidX(view.bounds), NSMidY(view.bounds))
                               toView:nil];
  NSEvent* base = [NSEvent mouseEventWithType:NSEventTypeMouseMoved
                                     location:center
                                modifierFlags:0
                                    timestamp:NSProcessInfo.processInfo.systemUptime
                                 windowNumber:view.window.windowNumber
                                      context:nil
                                  eventNumber:0
                                   clickCount:0
                                     pressure:0];
  CGEventRef cg = CGEventCreateCopy(base.CGEvent);
  CGEventSetIntegerValueField(cg, kCGMouseEventDeltaX, dx);
  CGEventSetIntegerValueField(cg, kCGMouseEventDeltaY, dy);
  NSEvent* event = [NSEvent eventWithCGEvent:cg];
  CFRelease(cg);
  return event;
}

- (void)checkLocked:(NSDictionary*)s changes:(NSInteger)changes what:(NSString*)what {
  HostExpect([s[@"el"] isEqual:@"c"] && [s[@"promise"] isEqual:@"resolved"] &&
                 self.changes == changes,
             @"pointer_lock: %@ locks the pointer (pointerLockElement %@, promise %@, "
             @"changes %ld)",
             what, s[@"el"], s[@"promise"], (long)self.changes);
}

- (void)checkUnlocked:(NSDictionary*)s changes:(NSInteger)changes what:(NSString*)what {
  HostLog(@"pointer_lock: %@: %@ notices %@", what, s, _notices);
  HostExpect(s[@"el"] == NSNull.null && self.changes == changes,
             @"pointer_lock: %@ releases the lock (pointerLockElement %@, changes %ld)", what,
             s[@"el"], (long)self.changes);
  HostExpect([self.lastNotice isEqualToString:@"unlock"],
             @"pointer_lock: app hears didChangePointerLock:NO on %@ (%@)", what, _notices);
}

- (void)checkRefused:(NSDictionary*)s errors:(NSInteger)errors what:(NSString*)what {
  HostLog(@"pointer_lock: %@: %@", what, s);
  HostExpect([s[@"promise"] hasPrefix:@"rejected"] && s[@"el"] == NSNull.null &&
                 self.errors == errors,
             @"pointer_lock: %@ is refused with pointerlockerror (%@, errors %ld)", what,
             s[@"promise"], (long)self.errors);
}

- (NSArray<PLStep>*)steps {
  __weak PointerLockProbe* weakSelf = self;
  return @[
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      HostClickView(p.host.window, p.contents.nativeView);
      HostAfter(5.5, ^{
        [p request:^(NSInteger mark) {
          [p waitEventsAfter:mark
                        done:^(NSDictionary* s) {
                          HostExpect(![s[@"active"] boolValue],
                                     @"pointer_lock: page has no transient activation for "
                                     @"the no-gesture request");
                          [p checkRefused:s errors:1 what:@"a request without a gesture"];
                          HostExpect(p.changes == 0 && p.notices.count == 0,
                                     @"pointer_lock: no pointerlockchange or lock notice for "
                                     @"a refused request (changes %ld, %@)",
                                     (long)p.changes, p.notices);
                          next();
                        }];
        }];
      });
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      [p clickArmed:nil
               done:^(NSInteger mark) {
                 [p waitEventsAfter:mark
                               done:^(NSDictionary* s) {
                                 HostLog(@"pointer_lock: click: %@ notices %@", s, p.notices);
                                 [p checkLocked:s changes:1 what:@"a click on the canvas"];
                                 HostExpect(p.errors == 1,
                                            @"pointer_lock: no pointerlockerror for the "
                                            @"click (%ld)",
                                            (long)p.errors);
                                 NSString* expected =
                                     [@"lock " stringByAppendingString:[p origin]];
                                 HostExpect(p.notices.count == 1 &&
                                                [p.lastNotice isEqualToString:expected],
                                            @"pointer_lock: app hears "
                                            @"didChangePointerLock:YES once, with the page "
                                            @"origin (%@)",
                                            p.notices);
                                 next();
                               }];
               }];
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      NSResponder* responder = p.host.window.firstResponder;
      HostLog(@"pointer_lock: first responder %@", responder.class);
      NSView* view = [responder isKindOfClass:NSView.class] ? (NSView*)responder
                                                             : p.contents.nativeView;
      for (int i = 0; i < 6; i++) {
        NSEvent* move = [p lockedMoveIn:view dx:400 dy:30];
        if (i == 0) {
          HostLog(@"pointer_lock: synthesized move delta %.0f,%.0f at %@", move.deltaX,
                  move.deltaY, NSStringFromPoint(move.locationInWindow));
        }
        [view mouseMoved:move];
      }
      HostAfter(1.0, ^{
        [p readState:^(NSDictionary* s) {
          NSArray* moves = s[@"moves"];
          double sumX = 0, sumY = 0;
          BOOL allNonZero = moves.count > 0;
          for (NSArray* m in moves) {
            sumX += [m[0] doubleValue];
            sumY += [m[1] doubleValue];
            if ([m[0] doubleValue] == 0 || [m[1] doubleValue] == 0) {
              allNonZero = NO;
            }
          }
          HostLog(@"pointer_lock: moves %@", moves);
          HostExpect(moves.count > 0, @"pointer_lock: locked mouse moves reach the page (%lu "
                                      @"mousemove events for 6 coalescable moves)",
                     (unsigned long)moves.count);
          HostExpect(allNonZero, @"pointer_lock: every locked move has non-zero movementX "
                                 @"and movementY");
          HostExpect(sumX > NSWidth(p.host.window.frame) && sumY > 0,
                     @"pointer_lock: movementX adds up past the window edge (%.0f, %.0f, "
                     @"window %.0f wide)",
                     sumX, sumY, NSWidth(p.host.window.frame));
          next();
        }];
      });
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      [p waitUnlock:^{
        HostPostKey(p.host.window, @"\x1b", 53, 0);
        p.escapeTime = NSProcessInfo.processInfo.systemUptime;
      }
          done:^(NSDictionary* s) {
            [p checkUnlocked:s changes:2 what:@"Esc"];
            HostExpect(![s[@"keys"] containsObject:@"Escape"],
                       @"pointer_lock: the Esc that exits the lock is not sent to the page "
                       @"(%@)",
                       s[@"keys"]);
            next();
          }];
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      [p clickArmed:nil
               done:^(NSInteger mark) {
                 NSTimeInterval sinceEscape =
                     NSProcessInfo.processInfo.systemUptime - p.escapeTime;
                 [p waitEventsAfter:mark
                               done:^(NSDictionary* s) {
                                 HostExpect(sinceEscape < 1.25,
                                            @"pointer_lock: the click came within 1.25 s of "
                                            @"Esc (%.2f s)",
                                            sinceEscape);
                                 [p checkRefused:s
                                          errors:2
                                            what:@"a click right after Esc"];
                                 next();
                               }];
               }];
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      HostAfter(1.5, ^{
        [p clickArmed:nil
                 done:^(NSInteger mark) {
                   [p waitEventsAfter:mark
                                 done:^(NSDictionary* s) {
                                   [p checkLocked:s
                                          changes:3
                                             what:@"a click after the Esc cooldown"];
                                   next();
                                 }];
                 }];
      });
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      [p waitUnlock:^{
        [p showTab:p.other hide:p.contents];
      }
          done:^(NSDictionary* s) {
            [p checkUnlocked:s changes:4 what:@"a tab switch"];
            next();
          }];
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      [p request:^(NSInteger mark) {
        [p waitEventsAfter:mark
                      done:^(NSDictionary* s) {
                        HostExpect([s[@"vis"] isEqual:@"hidden"],
                                   @"pointer_lock: the switched-away tab is hidden (%@)",
                                   s[@"vis"]);
                        [p checkRefused:s errors:3 what:@"a request from a hidden tab"];
                        next();
                      }];
      }];
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      [p showTab:p.contents hide:p.other];
      [p.host.window makeKeyAndOrderFront:nil];
      HostAfter(0.5, ^{
        [p clickArmed:nil
                 done:^(NSInteger mark) {
                   [p waitEventsAfter:mark
                                 done:^(NSDictionary* s) {
                                   [p checkLocked:s
                                          changes:5
                                             what:@"a click back on the tab"];
                                   next();
                                 }];
                 }];
      });
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      [p waitUnlock:^{
        p.blurWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(60, 60, 300, 200)
                                                   styleMask:NSWindowStyleMaskTitled
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
        p.blurWindow.releasedWhenClosed = NO;
        [p.blurWindow makeKeyAndOrderFront:nil];
      }
          done:^(NSDictionary* s) {
            [p checkUnlocked:s changes:6 what:@"the window losing key"];
            [p.blurWindow orderOut:nil];
            p.blurWindow = nil;
            [p.host.window makeKeyAndOrderFront:nil];
            HostAfter(0.5, next);
          }];
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      [p clickArmed:nil
               done:^(NSInteger mark) {
                 [p waitEventsAfter:mark
                               done:^(NSDictionary* s) {
                                 [p checkLocked:s changes:7 what:@"a click after the blur"];
                                 [p waitUnlock:^{
                                   HostEval(p.contents, @"document.exitPointerLock()",
                                            ^(NSString* r){
                                            });
                                 }
                                     done:^(NSDictionary* s2) {
                                       [p checkUnlocked:s2
                                                changes:8
                                                   what:@"exitPointerLock()"];
                                       next();
                                     }];
                               }];
               }];
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      HostAfter(5.5, ^{
        [p request:^(NSInteger mark) {
          [p waitEventsAfter:mark
                        done:^(NSDictionary* s) {
                          HostLog(@"pointer_lock: relock after page exit: %@", s);
                          HostExpect(![s[@"active"] boolValue],
                                     @"pointer_lock: page has no transient activation for "
                                     @"the relock");
                          [p checkLocked:s
                                 changes:9
                                    what:@"a request without a gesture after the page's own "
                                         @"exitPointerLock()"];
                          next();
                        }];
        }];
      });
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      NSUInteger noticesBefore = p.notices.count;
      [p.contents.navigationController load:[p pageURL:@"?nav=1"] initiatorOrigin:nil];
      HostWaitForScript(
          p.contents, @"String(location.search === '?nav=1' && !!window.log_)", @"true",
          10, ^(NSString* last) {
            [p readState:^(NSDictionary* s) {
              HostLog(@"pointer_lock: after navigation: %@ notices %@", s, p.notices);
              HostExpect(p.notices.count > noticesBefore &&
                             [p.lastNotice isEqualToString:@"unlock"],
                         @"pointer_lock: app hears didChangePointerLock:NO on navigation "
                         @"(%@)",
                         p.notices);
              HostExpect(s[@"el"] == NSNull.null,
                         @"pointer_lock: the new page is not locked (%@)", s[@"el"]);
              next();
            }];
          });
    },
    ^(dispatch_block_t next) {
      PointerLockProbe* p = weakSelf;
      HostAfter(1.0, ^{
      [p clickArmed:@"{unadjustedMovement: true}"
               done:^(NSInteger mark) {
                 [p waitEventsAfter:mark
                               done:^(NSDictionary* s) {
                                 HostLog(@"pointer_lock: unadjustedMovement: %@", s);
                                 NSString* promise = s[@"promise"];
                                 BOOL locked = [s[@"el"] isEqual:@"c"];
                                 HostExpect(
                                     ([promise isEqualToString:@"resolved"] && locked) ||
                                         ([promise isEqualToString:
                                                       @"rejected NotSupportedError"] &&
                                          !locked),
                                     @"pointer_lock: unadjustedMovement is granted or "
                                     @"refused with NotSupportedError, never left pending "
                                     @"(%@)",
                                     promise);
                                 if (!locked) {
                                   next();
                                   return;
                                 }
                                 [p waitUnlock:^{
                                   HostEval(p.contents, @"document.exitPointerLock()",
                                            ^(NSString* r){
                                            });
                                 }
                                     done:^(NSDictionary* s2) {
                                       next();
                                     }];
                               }];
               }];
      });
    },
  ];
}

- (void)run:(NSArray<PLStep>*)steps index:(NSUInteger)index done:(dispatch_block_t)done {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    [self run:steps index:index + 1 done:done];
  });
}

@end

HOST_SCENARIO(pointer_lock) {
  NSString* root =
      [NSTemporaryDirectory() stringByAppendingPathComponent:@"arc-alive-pointer-lock"];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [kPointerLockPage writeToFile:[root stringByAppendingPathComponent:@"pl.html"]
                     atomically:YES
                       encoding:NSUTF8StringEncoding
                          error:nil];
  PointerLockProbe* probe = [[PointerLockProbe alloc] init];
  probe.host = host;
  probe.contents = host.webContents;
  probe.notices = [NSMutableArray array];
  probe.server = [[NSTask alloc] init];
  probe.server.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  probe.server.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", kPointerLockPort], @"--bind",
    @"127.0.0.1", @"--directory", root
  ];
  probe.server.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  probe.server.standardError = [NSFileHandle fileHandleWithNullDevice];
  [probe.server launchAndReturnError:nil];

  ArcWebContentsConfiguration* config = [[ArcWebContentsConfiguration alloc] init];
  config.initiallyHidden = YES;
  probe.other = [host.browser createWebContents:config];
  [probe.other.navigationController load:[NSURL URLWithString:@"about:blank"]
                         initiatorOrigin:nil];
  [probe.contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [host.window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];

  dispatch_block_t finish = ^{
    [probe.contents setUIDelegate:nil];
    [probe.other.nativeView removeFromSuperview];
    [probe.other close];
    [probe.server terminate];
    [probe.server waitUntilExit];
    done();
  };
  HostAfter(0.5, ^{
    [probe.contents.navigationController load:[probe pageURL:nil] initiatorOrigin:nil];
    HostWaitForScript(probe.contents, @"String(!!window.log_)", @"true", 15,
                      ^(NSString* last) {
                        HostExpect([last isEqualToString:@"true"],
                                   @"pointer_lock: test page loads (%@)", last);
                        if (![last isEqualToString:@"true"]) {
                          finish();
                          return;
                        }
                        [probe run:[probe steps] index:0 done:finish];
                      });
  });
}
