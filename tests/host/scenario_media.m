// Media session and Picture-in-Picture (spec: Media session,
// picture-in-picture, capture indicators; runtime-observations.md 7.7, 10.8):
// the per-renderer state snapshot and no emission on navigations within the
// same renderer, state 0 while playing and 2 after pause:, Media Session
// actions, next track, volume, content types, and PiP through the engine's
// overlay window (pipControllerCreated: with a videoView, show, close). The
// pages in tests/host/pages are served by a local python3 http.server; the
// run needs --autoplay-policy=no-user-gesture-required.

#import "host.h"

typedef void (^MediaStep)(dispatch_block_t next);

static void MediaRunSteps(NSArray<MediaStep>* steps, NSUInteger index,
                          dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    HostAfter(0.2, ^{
      MediaRunSteps(steps, index + 1, done);
    });
  });
}

@interface MediaProbe : NSObject <ArcWebContentsMediaSessionDelegate>
@property(nonatomic, strong) NSMutableArray<NSString*>* events;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* states;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* cameraStates;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* microphoneStates;
@property(nonatomic, strong) NSIndexSet* actions;
@property(nonatomic, strong) ArcMediaPosition* position;
@property(nonatomic, strong) NSNumber* volume;
@property(nonatomic, strong) ArcWebContentsMediaSessionPiPController* pip;
@property(nonatomic) BOOL offMainThread;
@property(nonatomic) BOOL finished;
@end

@implementation MediaProbe

- (void)record:(NSString*)event {
  if (self.finished) {
    return;
  }
  self.offMainThread = self.offMainThread || !NSThread.isMainThread;
  [self.events addObject:event];
}

- (NSUInteger)count:(NSString*)event {
  NSUInteger count = 0;
  for (NSString* seen in self.events) {
    count += [seen isEqualToString:event];
  }
  return count;
}

- (void)webContentsRenderViewReady:(ArcWebContents*)webContents {
  [self record:@"renderViewReady"];
}

- (void)webContents:(ArcWebContents*)webContents
    didChangeMediaSessionState:(NSUInteger)mediaSessionState {
  HostLog(@"<- didChangeMediaSessionState: %lu", (unsigned long)mediaSessionState);
  [self record:@"state"];
  [self.states addObject:@(mediaSessionState)];
}

- (void)webContents:(ArcWebContents*)webContents
    didChangeCameraState:(NSUInteger)cameraState {
  [self record:@"camera"];
  [self.cameraStates addObject:@(cameraState)];
}

- (void)webContents:(ArcWebContents*)webContents
    didChangeMicrophoneState:(NSUInteger)microphoneState {
  [self record:@"microphone"];
  [self.microphoneStates addObject:@(microphoneState)];
}

- (void)webContents:(ArcWebContents*)webContents
    didChangeAvailableMediaActions:(NSIndexSet*)availableMediaActions {
  HostLog(@"<- didChangeAvailableMediaActions: %@", availableMediaActions);
  [self record:@"actions"];
  self.actions = availableMediaActions;
}

- (void)webContents:(ArcWebContents*)webContents
    didChangeMediaPosition:(ArcMediaPosition*)mediaPosition {
  [self record:@"position"];
  self.position = mediaPosition;
}

- (void)webContents:(ArcWebContents*)webContents didChangeVolume:(double)volume {
  [self record:@"volume"];
  self.volume = @(volume);
}

- (void)webContents:(ArcWebContents*)webContents
    pipControllerCreated:(ArcWebContentsMediaSessionPiPController*)controller {
  HostLog(@"<- pipControllerCreated: videoView %@", controller.videoView);
  [self record:@"pipCreated"];
  self.pip = controller;
}

- (void)webContentsShowPiP:(ArcWebContents*)webContentsShowPiP {
  [self record:@"pipShow"];
}

- (void)webContentsHidePiP:(ArcWebContents*)webContentsHidePiP {
  [self record:@"pipHide"];
}

- (void)webContentsClosePiP:(ArcWebContents*)webContentsClosePiP {
  [self record:@"pipClose"];
}

- (void)webContents:(ArcWebContents*)webContents
    pipVideoResolutionChanged:(CGSize)size {
  HostLog(@"<- pipVideoResolutionChanged: %@", NSStringFromSize(size));
  [self record:@"pipResolution"];
}

- (void)webContents:(ArcWebContents*)webContents
    pipPlaybackStateChanged:(NSUInteger)state {
  [self record:@"pipPlayback"];
}

- (void)webContents:(ArcWebContents*)webContents
    pipFeatureStateChanged:(NSUInteger)feature
                  turnedOn:(BOOL)turnedOn {
  [self record:@"pipFeature"];
}

- (void)webContents:(ArcWebContents*)webContents
    pipMediaPositionChanged:(ArcMediaPosition*)position {
  [self record:@"pipPosition"];
}

- (void)webContents:(ArcWebContents*)webContents
    pipSourceTitleChanged:(NSString*)title {
  [self record:@"pipTitle"];
}

- (void)webContents:(ArcWebContents*)webContents
    pipFaviconImagesChanged:(NSArray*)images {
  [self record:@"pipFavicons"];
}

- (void)webContentsDidClickPipBackToTabButton:(ArcWebContents*)webContents {
  [self record:@"pipBackToTab"];
}

- (void)webContentsDidClickPipCloseButton:(ArcWebContents*)webContents {
  [self record:@"pipCloseButton"];
}

- (void)webContentsDidClickPipSettingsButton:(ArcWebContents*)webContents {
  [self record:@"pipSettings"];
}

- (void)webContentsPiPControllerDestroyed:(ArcWebContents*)webContents {
  [self record:@"pipDestroyed"];
}

@end

static NSTask* StartMediaServer(NSString* root, int port) {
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

static BOOL AllBelow(NSArray<NSNumber*>* values, NSUInteger limit) {
  for (NSNumber* value in values) {
    if (value.unsignedIntegerValue > limit) {
      return NO;
    }
  }
  return YES;
}

static NSButton* FindButton(NSView* view, NSString* toolTip) {
  if ([view isKindOfClass:[NSButton class]] &&
      [((NSButton*)view).toolTip isEqualToString:toolTip]) {
    return (NSButton*)view;
  }
  for (NSView* subview in view.subviews) {
    NSButton* found = FindButton(subview, toolTip);
    if (found) {
      return found;
    }
  }
  return nil;
}

// Fraction of pixels brighter than near-black in a window capture, or -1 when
// the capture failed.
static double CaptureBrightFraction(NSWindow* window, NSString* path) {
  NSTask* task = [NSTask
      launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"]
                          arguments:@[
                            @"-x", @"-o",
                            [NSString stringWithFormat:@"-l%ld", (long)window.windowNumber],
                            path
                          ]
                              error:nil
                 terminationHandler:nil];
  [task waitUntilExit];
  NSData* data = [NSData dataWithContentsOfFile:path];
  NSBitmapImageRep* rep = data ? [NSBitmapImageRep imageRepWithData:data] : nil;
  if (!rep || rep.pixelsWide < 8 || rep.pixelsHigh < 8) {
    return -1;
  }
  NSInteger bright = 0;
  NSInteger total = 0;
  for (NSInteger y = 0; y < rep.pixelsHigh; y += 4) {
    for (NSInteger x = 0; x < rep.pixelsWide; x += 4) {
      NSColor* color = [[rep colorAtX:x y:y]
          colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
      total++;
      bright += (color.redComponent + color.greenComponent + color.blueComponent) > 0.3;
    }
  }
  return total ? (double)bright / total : -1;
}

static void Script(ArcWebContents* contents, NSString* script,
                   void (^done)(NSString* result)) {
  [contents executeJavascript:script
                       reason:@"arc-alive media test"
                   completion:^(NSString* result, BOOL ok) {
                     done(ok ? result : nil);
                   }];
}

HOST_SCENARIO(media) {
  int port = 19000 + (int)(NSProcessInfo.processInfo.processIdentifier % 1000);
  NSString* root = [[@(__FILE__) stringByDeletingLastPathComponent]
      stringByAppendingPathComponent:@"pages"];
  NSTask* server = StartMediaServer(root, port);
  NSString* base = [NSString stringWithFormat:@"http://127.0.0.1:%d/", port];
  NSURL* (^page)(NSString*) = ^(NSString* name) {
    return [NSURL URLWithString:[base stringByAppendingString:name]];
  };

  MediaProbe* probe = [[MediaProbe alloc] init];
  probe.events = [NSMutableArray array];
  probe.states = [NSMutableArray array];
  probe.cameraStates = [NSMutableArray array];
  probe.microphoneStates = [NSMutableArray array];
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  [browser setWindow:host.window];
  ArcWebContents* contents =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  ArcWebContentsMediaSession* session = contents.mediaSession;
  HostExpect(session != nil && session.owner == contents,
             @"mediaSession exists with the web contents as owner");
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [session setDelegate:probe];
  NSError* error = nil;
  HostExpect(![session playNextTrack:&error] && error != nil,
             @"playNextTrack: before any media session fails with an error");

  NSView* view = contents.nativeView;
  view.frame = host.window.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  host.webContents.nativeView.hidden = YES;
  [host.window.contentView addSubview:view];

  __block NSUInteger statesAfterFirstLoad = 0;
  __block NSWindow* pipWindow = nil;
  void (^load)(NSString*, void (^)(BOOL)) = ^(NSString* name, void (^loaded)(BOOL)) {
    [contents.navigationController load:page(name)
                        initiatorOrigin:nil
                             transition:1
                         fromAddressBar:YES
                    typedWithHttpScheme:NO];
    HostWaitUntil(10, ^BOOL {
      return [contents.url isEqual:page(name)] && !contents.isLoading;
    }, loaded);
  };

  NSArray<MediaStep>* steps = @[
    ^(dispatch_block_t next) {
      HostWaitUntil(10, ^BOOL {
        return [NSData dataWithContentsOfURL:page(@"media_plain.html")] != nil;
      }, ^(BOOL up) {
        HostExpect(up, @"local test server answers");
        next();
      });
    },
    ^(dispatch_block_t next) {
      load(@"media_plain.html", ^(BOOL loaded) {
        HostExpect(loaded, @"plain page loads");
        NSUInteger state = [probe.events indexOfObject:@"state"];
        NSUInteger ready = [probe.events indexOfObject:@"renderViewReady"];
        HostExpect([probe count:@"state"] == 1 && [probe count:@"camera"] == 1 &&
                       [probe count:@"microphone"] == 1 &&
                       [probe count:@"actions"] == 1,
                   @"one state, camera, microphone and actions callback for the "
                   @"new renderer (%@)", probe.events);
        HostExpect(probe.states.firstObject.integerValue == 3 &&
                       probe.cameraStates.firstObject.integerValue == 0 &&
                       probe.microphoneStates.firstObject.integerValue == 0 &&
                       probe.actions.count == 0,
                   @"plain page: state 3, camera 0, microphone 0, no actions");
        HostExpect(state != NSNotFound && (ready == NSNotFound || state < ready),
                   @"media state arrives before webContentsRenderViewReady:");
        HostExpect([[session getMediaContentTypes:NULL] isKindOfClass:[NSIndexSet class]] &&
                       [[session getMediaContentTypes:NULL] count] == 0,
                   @"getMediaContentTypes: empty NSIndexSet on a plain page");
        statesAfterFirstLoad = [probe count:@"state"];
        next();
      });
    },
    ^(dispatch_block_t next) {
      load(@"media_plain2.html", ^(BOOL loaded) {
        HostExpect(loaded && [probe count:@"state"] == statesAfterFirstLoad &&
                       [probe count:@"camera"] == 1,
                   @"no media callbacks for a navigation in the same renderer "
                   @"(%@)", probe.events);
        next();
      });
    },
    ^(dispatch_block_t next) {
      load(@"media_session.html", ^(BOOL loaded) {
        HostExpect(loaded, @"media page loads");
        Script(contents,
               @"document.getElementById('v').play().then(() => 'playing', "
               @"e => String(e))",
               ^(NSString* result) {
                 HostLog(@"play() -> %@", result);
               });
        HostWaitUntil(10, ^BOOL {
          return probe.states.lastObject.integerValue == 0;
        }, ^(BOOL playing) {
          HostExpect(playing, @"didChangeMediaSessionState: 0 once playing (%@)",
                     probe.states);
          next();
        });
      });
    },
    ^(dispatch_block_t next) {
      HostWaitUntil(5, ^BOOL {
        return [probe.actions containsIndex:2] && [probe.actions containsIndex:3];
      }, ^(BOOL actions) {
        HostExpect(actions,
                   @"available actions include 2 previous track and 3 next track "
                   @"(%@)", probe.actions);
        HostExpect(AllBelow(probe.states, 3) && AllBelow(probe.cameraStates, 2) &&
                       AllBelow(probe.microphoneStates, 2),
                   @"state, camera and microphone values in range");
        NSIndexSet* types = [session getMediaContentTypes:NULL];
        HostExpect([types containsIndex:0],
                   @"getMediaContentTypes: holds 0 (persistent) while playing (%@)",
                   types);
        HostWaitUntil(3, ^BOOL {
          return probe.position != nil;
        }, ^(BOOL hasPosition) {
          ArcMediaPosition* position = probe.position;
          HostExpect(!hasPosition || (position.duration > 29 && position.duration < 31 &&
                                      position.currentTime >= 0 &&
                                      position.playbackRate >= 0),
                     @"didChangeMediaPosition: values in range (%d: %.2f of %.2f "
                     @"at %.1f)",
                     hasPosition, position.currentTime, position.duration,
                     position.playbackRate);
          next();
        });
      });
    },
    ^(dispatch_block_t next) {
      NSError* pauseError = nil;
      HostExpect([session pause:&pauseError] && !pauseError, @"pause: returns YES");
      HostWaitUntil(5, ^BOOL {
        return probe.states.lastObject.integerValue == 2;
      }, ^(BOOL suspended) {
        HostExpect(suspended, @"didChangeMediaSessionState: 2 after pause: (%@)",
                   probe.states);
        HostExpect([session play:NULL], @"play: returns YES");
        HostWaitUntil(5, ^BOOL {
          return probe.states.lastObject.integerValue == 0;
        }, ^(BOOL resumed) {
          HostExpect(resumed, @"didChangeMediaSessionState: 0 after play:");
          next();
        });
      });
    },
    ^(dispatch_block_t next) {
      HostExpect([session playNextTrack:NULL] && [session playPreviousTrack:NULL],
                 @"playNextTrack: and playPreviousTrack: return YES");
      __block NSString* counts = nil;
      HostWaitUntil(5, ^BOOL {
        Script(contents, @"window.nextCount + ',' + window.previousCount",
               ^(NSString* result) {
                 counts = result;
               });
        return [counts isEqualToString:@"\"1,1\""];
      }, ^(BOOL handled) {
        HostExpect(handled, @"the page's nexttrack and previoustrack handlers ran");
        next();
      });
    },
    ^(dispatch_block_t next) {
      HostExpect([session setVolume:0.5 error:NULL], @"setVolume: returns YES");
      HostWaitUntil(5, ^BOOL {
        return probe.volume != nil;
      }, ^(BOOL reported) {
        HostExpect(reported && probe.volume.doubleValue == 0.5,
                   @"didChangeVolume: 0.5 (%@)", probe.volume);
        Script(contents, @"document.getElementById('v').volume",
               ^(NSString* result) {
                 HostExpect([result isEqualToString:@"0.5"],
                            @"the video's volume is 0.5 (%@)", result);
                 next();
               });
      });
    },
    ^(dispatch_block_t next) {
      NSError* pipError = nil;
      HostExpect([session requestPictureInPicture:&pipError] && !pipError,
                 @"requestPictureInPicture: returns YES");
      HostWaitUntil(10, ^BOOL {
        return [probe count:@"pipShow"] > 0;
      }, ^(BOOL shown) {
        HostExpect([probe count:@"pipCreated"] == 1 &&
                       [probe.pip.videoView isKindOfClass:[NSView class]] &&
                       session.pipController == probe.pip,
                   @"pipControllerCreated: with an NSView videoView");
        HostExpect(shown && [probe.events indexOfObject:@"pipCreated"] <
                                [probe.events indexOfObject:@"pipShow"],
                   @"webContentsShowPiP: after pipControllerCreated: (%@)",
                   probe.events);
        HostExpect([probe count:@"pipResolution"] > 0 &&
                       [probe count:@"pipTitle"] > 0,
                   @"pipVideoResolutionChanged: and pipSourceTitleChanged: "
                   @"delivered");
        CGRect source = probe.pip.sourceElementBounds;
        HostExpect(source.size.width > 0 && source.size.height > 0,
                   @"sourceElementBounds is the video element's (%@)",
                   NSStringFromRect(source));
        pipWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(40, 40, 320, 240)
                                                styleMask:NSWindowStyleMaskBorderless
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
        pipWindow.releasedWhenClosed = NO;
        NSView* videoView = probe.pip.videoView;
        videoView.frame = pipWindow.contentView.bounds;
        videoView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [pipWindow.contentView addSubview:videoView];
        [pipWindow orderFront:nil];
        NSButton* backToTab = FindButton(videoView, @"Back to tab");
        [backToTab sendAction:backToTab.action to:backToTab.target];
        Script(contents, @"document.pictureInPictureElement ? 'in' : 'out'",
               ^(NSString* result) {
                 HostExpect([result isEqualToString:@"\"in\""],
                            @"the page sees its video in Picture-in-Picture (%@)",
                            result);
                 next();
               });
      });
    },
    ^(dispatch_block_t next) {
      HostAfter(1.5, ^{
        NSString* path = [[[@(__FILE__) stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:@"../../out/host"]
            stringByAppendingPathComponent:@"media-pip.png"];
        double bright = CaptureBrightFraction(pipWindow, path);
        HostLog(@"PiP window capture -> %@ (bright fraction %.3f)", path, bright);
        HostExpect(bright > 0.2,
                   @"the PiP videoView shows video frames, not black (%.3f)", bright);
        NSError* exitError = nil;
        HostExpect([session exitPictureInPicture:NO error:&exitError] && !exitError,
                   @"exitPictureInPicture:error: returns YES");
        HostWaitUntil(5, ^BOOL {
          return [probe count:@"pipClose"] > 0;
        }, ^(BOOL closed) {
          HostExpect([probe count:@"pipBackToTab"] == 1,
                     @"the videoView's back-to-tab button sends "
                     @"webContentsDidClickPipBackToTabButton:");
          HostExpect(closed, @"webContentsClosePiP: after exitPictureInPicture:");
          HostExpect(session.pipController == nil,
                     @"pipController is cleared after close");
          [pipWindow close];
          Script(contents, @"document.pictureInPictureElement ? 'in' : 'out'",
                 ^(NSString* result) {
                   HostExpect([result isEqualToString:@"\"out\""],
                              @"the page left Picture-in-Picture (%@)", result);
                   NSError* again = nil;
                   HostExpect(![session exitPictureInPicture:NO error:&again] && again,
                              @"exitPictureInPicture:error: fails when not in PiP");
                   next();
                 });
        });
      });
    },
  ];

  MediaRunSteps(steps, 0, ^{
    HostExpect(!probe.offMainThread, @"media callbacks arrive on the main thread");
    probe.finished = YES;
    [view removeFromSuperview];
    host.webContents.nativeView.hidden = NO;
    [contents close];
    [server terminate];
    done();
  });
}
