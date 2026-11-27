// Media session and Picture-in-Picture (spec: Media session,
// picture-in-picture, capture indicators; runtime-observations.md 7.7, 10.8,
// 11.3): the per-renderer state snapshot and no emission on navigations
// within the same renderer, state 0 while playing and 2 after pause:, Media
// Session actions, next track, volume as a multiplier, MediaAudioVideoState
// content types, tabTraits, one reused PiP controller with a bare videoView
// (show, hide on every exit, close only with the contents), the
// disablePictureInPicture attribute, Arc's PiP feature numbering and Document
// Picture-in-Picture as a type 3 browser. The pages in tests/host/pages are
// served by a local python3 http.server; the run needs
// --autoplay-policy=no-user-gesture-required.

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
@property(nonatomic, strong) NSMutableArray<NSNumber*>* eventTimes;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* states;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* cameraStates;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* microphoneStates;
@property(nonatomic, strong) NSIndexSet* actions;
@property(nonatomic, strong) ArcMediaPosition* position;
@property(nonatomic, strong) NSNumber* volume;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* features;
@property(nonatomic, strong) ArcWebContentsMediaSessionPiPController* pip;
@property(nonatomic, strong) NSWindow* pipWindow;
@property(nonatomic, strong) NSWindow* documentPiPWindow;
@property(nonatomic, strong) NSMutableArray<NSString*>* createdContents;
@property(nonatomic, strong) ArcWebContents* documentPiPContents;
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
  [self.eventTimes addObject:@(NSProcessInfo.processInfo.systemUptime)];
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
  [self.pipWindow orderOut:nil];
  self.pipWindow = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(40, 40, 320, 180)
                styleMask:NSWindowStyleMaskBorderless
                  backing:NSBackingStoreBuffered
                    defer:NO];
  self.pipWindow.releasedWhenClosed = NO;
  NSView* videoView = self.pip.videoView;
  videoView.frame = NSMakeRect(0, 0, 842, 474);
  NSSize content = self.pipWindow.contentLayoutRect.size;
  videoView.layer.anchorPoint = CGPointZero;
  videoView.layer.affineTransform =
      CGAffineTransformMakeScale(content.width / 842.0, content.height / 474.0);
  [self.pipWindow.contentView addSubview:videoView];
  [self.pipWindow orderFront:nil];
}

- (void)webContentsHidePiP:(ArcWebContents*)webContentsHidePiP {
  [self record:@"pipHide"];
  [self.pipWindow orderOut:nil];
  self.pipWindow = nil;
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
  [self.features addObject:@(feature)];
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

- (void)webContentsDidRequestEnterFullscreen:(ArcWebContents*)webContents
                               withDisplayId:(NSInteger)displayId
                            requestingOrigin:(NSString*)requestingOrigin {
  [self record:@"enterFullscreen"];
}

- (void)webContentsDidRequestExitFullscreen:(ArcWebContents*)webContents {
  [self record:@"exitFullscreen"];
}

- (void)webContents:(ArcWebContents*)webContents
    didCreateNewWebContent:(ArcWebContents*)createNewWebContent
                 targetURL:(NSURL*)targetURL
               disposition:(NSInteger)disposition {
  [self record:@"newContents"];
  [self.createdContents addObject:[NSString
      stringWithFormat:@"%@:%ld", targetURL.absoluteString, (long)disposition]];
  if (disposition != 4) {
    return;
  }
  self.documentPiPContents = createNewWebContent;
  CGSize size = CGSizeMake(400, 300);
  self.documentPiPWindow = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(80, 80, size.width, size.height)
                styleMask:NSWindowStyleMaskBorderless
                  backing:NSBackingStoreBuffered
                    defer:NO];
  self.documentPiPWindow.releasedWhenClosed = NO;
  NSView* view = createNewWebContent.nativeView;
  view.frame = self.documentPiPWindow.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [self.documentPiPWindow.contentView addSubview:view];
  [self.documentPiPWindow orderFront:nil];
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

static BOOL HasControl(NSView* view) {
  if ([view isKindOfClass:[NSControl class]]) {
    return YES;
  }
  for (NSView* subview in view.subviews) {
    if (HasControl(subview)) {
      return YES;
    }
  }
  return NO;
}

static void SendKey(ArcWebContents* contents, NSUInteger type, BOOL* sent) {
  ArcKeyEventData* key = [[ArcKeyEventData alloc] initWithEventType:type
                                                            domCode:@"KeyA"
                                                                key:@"a"
                                              windowsVirtualKeyCode:0x41];
  NSString* tree = contents.rootFrameAccessibilityTreeId;
  BOOL ok = tree && [contents sendKeyEvent:key treeId:tree];
  *sent = *sent && ok;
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


static NSUInteger CountEvent(NSArray<NSString*>* events, NSString* wanted) {
  NSUInteger count = 0;
  for (NSString* event in events) {
    count += [event isEqualToString:wanted];
  }
  return count;
}

static double CaptureBrightRightEdge(NSString* path) {
  NSData* data = [NSData dataWithContentsOfFile:path];
  NSBitmapImageRep* rep = data ? [NSBitmapImageRep imageRepWithData:data] : nil;
  if (!rep || rep.pixelsWide < 8 || rep.pixelsHigh < 8) {
    return -1;
  }
  NSInteger right = -1;
  for (NSInteger y = 0; y < rep.pixelsHigh; y += 2) {
    for (NSInteger x = 0; x < rep.pixelsWide; x += 2) {
      NSColor* color = [[rep colorAtX:x y:y]
          colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
      if ((color.redComponent + color.greenComponent + color.blueComponent) > 0.3) {
        right = MAX(right, x);
      }
    }
  }
  return right < 0 ? 0 : (double)(right + 1) / rep.pixelsWide;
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
  NSString* root = [HostTestsDir() stringByAppendingPathComponent:@"pages"];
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
  probe.features = [NSMutableArray array];
  probe.createdContents = [NSMutableArray array];
  probe.eventTimes = [NSMutableArray array];
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  [host.browser setWindow:nil];
  [browser setWindow:host.window];
  [browser setDelegate:(id<ArcBrowserDelegate>)host];
  ArcWebContents* contents =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  ArcWebContentsMediaSession* session = contents.mediaSession;
  HostExpect(session != nil && session.owner == contents,
             @"mediaSession exists with the web contents as owner");
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [contents setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)host];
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
        HostExpect(![types isKindOfClass:[NSMutableIndexSet class]],
                   @"getMediaContentTypes: hands out an immutable NSIndexSet");
        HostExpect(types.count == 1 && [types containsIndex:2],
                   @"getMediaContentTypes: holds 2 (audio and video) for the "
                   @"one player (%@)",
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
                 HostExpect([result isEqualToString:@"1"],
                            @"setVolume: is a player volume multiplier and "
                            @"leaves the element's volume at 1 (%@)",
                            result);
                 HostExpect([session setVolume:7 error:NULL] &&
                                probe.volume.doubleValue == 1.0,
                            @"setVolume: clamps to 1.0 (%@)", probe.volume);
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
        HostExpect(probe.pipWindow != nil &&
                       !HasControl(probe.pip.videoView),
                   @"webContentsShowPiP: hosts the bare video surface without controls");
        HostExpect([contents.tabTraits containsIndex:10],
                   @"tabTraits holds 10 (PiP playing) (%@)", contents.tabTraits);
        Script(contents, @"document.pictureInPictureElement ? 'in' : 'out'",
               ^(NSString* result) {
                 HostExpect([result isEqualToString:@"\"in\""],
                            @"the page sees its video in Picture-in-Picture (%@)",
                            result);
                 Script(contents,
                        @"window.pipWindowSizes.length ? "
                        @"window.pipWindowSizes[0].join('x') : 'none'",
                        ^(NSString* size) {
                          HostExpect([size isEqualToString:@"\"320x180\""],
                                     @"the page sees the host window size 320x180 "
                                     @"(%@ from %@)", size,
                                     [result isEqualToString:@"\"in\""] ?
                                         @"the PiP window" : @"no PiP window");
                          next();
                        });
               });
      });
    },
    ^(dispatch_block_t next) {
      HostAfter(1.5, ^{
        NSString* path = [[HostTestsDir()
            stringByAppendingPathComponent:@"../../out/host"]
            stringByAppendingPathComponent:@"media-pip.png"];
        double bright = CaptureBrightFraction(probe.pipWindow, path);
        double rightEdge = CaptureBrightRightEdge(path);
        HostLog(@"PiP window capture -> %@ (bright fraction %.3f, right edge %.3f)",
                path, bright, rightEdge);
        if (bright < 0) {
          HostLog(@"SKIP PiP frame check: no window capture (Screen Recording "
                  @"is not granted to this session)");
        } else {
          HostExpect(bright > 0.2,
                     @"the PiP videoView shows video frames, not black (%.3f)",
                     bright);
          HostExpect(rightEdge > 0.8,
                     @"the PiP picture fills the 842x474 hosted view width scaled into the window (right edge %.3f)",
                     rightEdge);
        }
        [probe.pipWindow setFrame:NSMakeRect(40, 40, 420, 236) display:YES];
        NSSize resized = probe.pipWindow.contentLayoutRect.size;
        ((NSView*)probe.pip.videoView).layer.affineTransform = CGAffineTransformMakeScale(
            resized.width / 842.0, resized.height / 474.0);
        HostAfter(0.5, ^{
          Script(contents,
                 @"window.pipWindowSizes.map(size=>size.join('x')).join(',')",
                 ^(NSString* sizes) {
                   HostExpect([sizes isEqualToString:@"\"320x180\""],
                              @"user resizing the host PiP window sends no page resize (%@)",
                              sizes);
                 });
        });
        HostExpect(AllBelow(probe.features, 10) && probe.features.count > 0,
                   @"pipFeatureStateChanged: uses Arc's 0 to 10 features (%@)",
                   probe.features);
        NSError* exitError = nil;
        NSUInteger closeBefore = [probe count:@"pipClose"];
        NSUInteger hideBefore = [probe count:@"pipHide"];
        NSUInteger eventsBefore = probe.events.count;
        HostExpect([session exitPictureInPicture:NO error:&exitError] && !exitError,
                   @"exitPictureInPicture:error: returns YES");
        HostWaitUntil(5, ^BOOL {
          return [probe count:@"pipHide"] >= hideBefore + 2;
        }, ^(BOOL hidden) {
          NSArray* sequence = [probe.events subarrayWithRange:NSMakeRange(
              eventsBefore, MIN(3, probe.events.count - eventsBefore))];
          HostExpect(hidden && [probe count:@"pipClose"] == closeBefore + 1 &&
                         sequence.count == 3 &&
                         [sequence[0] isEqualToString:@"pipClose"] &&
                         [sequence[1] isEqualToString:@"pipHide"] &&
                         [sequence[2] isEqualToString:@"pipHide"],
                     @"exitPictureInPicture: sends close, then hide twice (%@)",
                     probe.events);
          HostExpect(session.pipController == probe.pip,
                     @"pipController is kept for the next session");
          HostWaitUntil(3, ^BOOL {
            return ![contents.tabTraits containsIndex:10];
          }, ^(BOOL cleared) {
            HostExpect(cleared, @"tabTraits drops 10 after PiP (%@)",
                       contents.tabTraits);
          });
          Script(contents,
                 @"(document.pictureInPictureElement ? 'in' : 'out') + ',' + "
                 @"document.getElementById('v').paused",
                 ^(NSString* result) {
                   HostExpect([result isEqualToString:@"\"out,false\""],
                              @"the page left Picture-in-Picture and NO did not "
                              @"pause the video (%@)", result);
                   HostExpect(![session exitPictureInPicture:NO error:NULL],
                              @"exitPictureInPicture:error: returns NO when not "
                              @"in PiP");
                   next();
                 });
        });
      });
    },
    ^(dispatch_block_t next) {
      Script(contents, @"document.getElementById('v').disablePictureInPicture = true",
             ^(NSString* result) {
               HostExpect([session requestPictureInPicture:NULL],
                          @"requestPictureInPicture: returns YES with the "
                          @"attribute set");
               HostAfter(2, ^{
                 HostExpect([probe count:@"pipShow"] == 1,
                            @"no PiP for a video with disablePictureInPicture "
                            @"(%@)", probe.events);
                 [contents ignoreDisablePiPAttribute:YES];
                 HostExpect([session requestPictureInPicture:NULL],
                            @"requestPictureInPicture: returns YES");
                 HostAfter(2, ^{
                   HostExpect([probe count:@"pipShow"] == 1,
                              @"ignoreDisablePiPAttribute:YES still opens no "
                              @"window Blink would close (%@)", probe.events);
                   [contents ignoreDisablePiPAttribute:NO];
                   Script(contents,
                          @"document.getElementById('v').disablePictureInPicture "
                          @"= false",
                          ^(NSString* cleared) {
                   HostExpect([session requestPictureInPicture:NULL],
                              @"requestPictureInPicture: returns YES");
                   HostWaitUntil(10, ^BOOL {
                     return [probe count:@"pipShow"] == 2;
                   }, ^(BOOL again) {
                   HostExpect(again && [probe count:@"pipCreated"] == 1,
                              @"a second session reuses the controller (%@)",
                              probe.events);
                   NSUInteger hidesBeforeYes = [probe count:@"pipHide"];
                   HostExpect([session exitPictureInPicture:YES error:NULL],
                              @"exitPictureInPicture:YES returns YES");
                   HostWaitUntil(5, ^BOOL {
                     return [probe count:@"pipHide"] >= hidesBeforeYes + 2;
                   }, ^(BOOL hidden) {
                     Script(contents, @"document.getElementById('v').paused",
                            ^(NSString* paused) {
                              HostExpect(hidden && [paused isEqualToString:@"true"],
                                         @"exitPictureInPicture:YES hides and "
                                         @"pauses the video (%@)", paused);
                              next();
                            });
                   });
                   });
                          });
                 });
               });
             });
    },
    ^(dispatch_block_t next) {
      Script(contents,
             @"(async () => { const a = new RTCPeerConnection(),"
             @" b = new RTCPeerConnection(); window.arcPcs = [a, b];"
             @" window.arcChs = [a.createDataChannel('x')];"
             @" b.ondatachannel = e => window.arcChs.push(e.channel);"
             @" a.onicecandidate = e => e.candidate && b.addIceCandidate(e.candidate);"
             @" b.onicecandidate = e => e.candidate && a.addIceCandidate(e.candidate);"
             @" await a.setLocalDescription();"
             @" await b.setRemoteDescription(a.localDescription);"
             @" await b.setLocalDescription();"
             @" await a.setRemoteDescription(b.localDescription);"
             @" await a.addIceCandidate({candidate: '', sdpMid: '0'}); })(); 1",
             ^(NSString* result) {
               HostWaitUntil(5, ^BOOL {
                 return [contents.tabTraits containsIndex:13];
               }, ^(BOOL set) {
                 HostExpect(set, @"tabTraits has 13 while a connected "
                                 @"RTCPeerConnection is open (%@)", contents.tabTraits);
                 Script(contents, @"(async () => { await Promise.race([Promise.all(window.arcChs.map(c =>"
                        @" new Promise(r => { if (c.readyState === 'closed') r();"
                        @" c.onclose = r; c.close(); }))),"
                        @" new Promise(r => setTimeout(r, 3000))]);"
                        @" window.arcPcs.forEach(p => p.close()); window.arcPcs = null; })(); 1",
                        ^(NSString* closed) {
                          HostWaitUntil(10, ^BOOL {
                            return ![contents.tabTraits containsIndex:13];
                          }, ^(BOOL cleared) {
                            HostExpect(cleared, @"tabTraits drops 13 after "
                                                @"close() of the last peer "
                                                @"connection (%@)",
                                       contents.tabTraits);
                            next();
                          });
                        });
               });
             });
    },
    ^(dispatch_block_t next) {
      NSUInteger shows = [probe count:@"pipShow"];
      [session play:NULL];
      [session notifyAutoPipTabActivationChanged:NO error:NULL];
      HostAfter(1.5, ^{
        HostExpect([probe count:@"pipShow"] == shows,
                   @"no engine auto-PiP without useChromiumAutoPiP");
        next();
      });
    },
    ^(dispatch_block_t next) {
      load(@"media_tone.html", ^(BOOL loaded) {
        [session setVolume:0.05 error:NULL];
        Script(contents,
               @"document.getElementById('v').play().then(() => 'playing', "
               @"e => String(e))",
               ^(NSString* result) {
                 HostLog(@"tone play() -> %@", result);
               });
        HostAfter(2, ^{
          Script(contents,
                 @"(v => [v.paused, v.readyState, v.currentTime.toFixed(1), "
                 @"v.error && v.error.code].join(','))(document.getElementById('v'))",
                 ^(NSString* state) {
                   HostLog(@"tone video paused,readyState,time,error: %@", state);
                 });
        });
        HostWaitUntil(10, ^BOOL {
          return [contents.tabTraits containsIndex:3];
        }, ^(BOOL audible) {
          HostExpect(loaded && audible,
                     @"tabTraits holds 3 (audio playing) for audible media (%@)",
                     contents.tabTraits);
          HostExpect(![contents.tabTraits containsIndex:1],
                     @"no media recording trait without capture");
          contents.muted = YES;
          HostWaitUntil(3, ^BOOL {
            return [contents.tabTraits containsIndex:4];
          }, ^(BOOL muting) {
            HostExpect(muting,
                       @"tabTraits holds 4 (audio muting) once the audible tab "
                       @"is muted (%@)", contents.tabTraits);
            Script(contents, @"document.getElementById('v').pause()",
                   ^(NSString* ignored) {
                     contents.muted = NO;
                     [session setVolume:1 error:NULL];
                     next();
                   });
          });
        });
      });
    },
    ^(dispatch_block_t next) {
      load(@"media_fullscreen.html", ^(BOOL loaded) {
        HostExpect(loaded, @"fullscreen test page loads");
        BOOL sent = YES;
        SendKey(contents, 0, &sent);
        SendKey(contents, 3, &sent);
        SendKey(contents, 2, &sent);
        HostExpect(sent, @"fullscreen trigger key can be sent");
        HostWaitUntil(8, ^BOOL {
          return contents.isFullscreen;
        }, ^(BOOL entered) {
          HostExpect(entered, @"page full screen starts");
          BOOL pageEnterSeen = [host.hostEvents containsObject:@"fullscreen:1:2"];
          HostExpect(pageEnterSeen,
                     @"browser:didChangeFullscreenState:initiatedBy: reports (1, 2) for page full screen");
          ArcKeyEventData* escapeDown = [[ArcKeyEventData alloc]
              initWithEventType:0 domCode:@"Escape" key:@"Escape"
                  windowsVirtualKeyCode:27];
          ArcKeyEventData* escapeUp = [[ArcKeyEventData alloc]
              initWithEventType:2 domCode:@"Escape" key:@"Escape"
                  windowsVirtualKeyCode:27];
          NSString* tree = contents.rootFrameAccessibilityTreeId;
          [contents sendKeyEvent:escapeDown treeId:tree];
          [contents sendKeyEvent:escapeUp treeId:tree];
          HostWaitUntil(8, ^BOOL {
            return !contents.isFullscreen;
          }, ^(BOOL exited) {
            HostExpect(exited, @"Esc leaves page full screen");
            HostExpect([host.hostEvents containsObject:@"fullscreen:0:0"],
                       @"browser:didChangeFullscreenState:initiatedBy: reports (0, 0) for the Esc exit");
            Script(contents, @"String(window.escapeKeys)", ^(NSString* escapeKeys) {
              HostExpect([escapeKeys isEqualToString:@"\"0\""] ||
                             [escapeKeys isEqualToString:@"0"],
                         @"the page does not receive the Esc keydown (%@)", escapeKeys);
              NSUInteger nativeBefore = host.hostEvents.count;
              [host.window toggleFullScreen:nil];
              HostWaitUntil(8, ^BOOL {
                return host.hostEvents.count > nativeBefore &&
                       [host.hostEvents containsObject:@"fullscreen:1:1"];
              }, ^(BOOL nativeEntered) {
                HostExpect(nativeEntered,
                           @"browser:didChangeFullscreenState:initiatedBy: reports (1, 1) for window full screen");
                NSUInteger exitsBefore = CountEvent(host.hostEvents, @"fullscreen:0:0");
                [host.window toggleFullScreen:nil];
                HostWaitUntil(8, ^BOOL {
                  return CountEvent(host.hostEvents, @"fullscreen:0:0") > exitsBefore;
                }, ^(BOOL nativeExited) {
                  HostExpect(nativeExited,
                             @"browser:didChangeFullscreenState:initiatedBy: reports (0, 0) for window full screen exit");
                  next();
                });
              });
            });
          });
        });
      });
    },
    ^(dispatch_block_t next) {
      load(@"media_fullscreen.html", ^(BOOL loaded) {
        HostExpect(loaded, @"host-routed fullscreen test page loads");
        BOOL sent = YES;
        SendKey(contents, 0, &sent);
        SendKey(contents, 3, &sent);
        SendKey(contents, 2, &sent);
        HostExpect(sent, @"host-routed fullscreen trigger key can be sent");
        HostWaitUntil(8, ^BOOL {
          return contents.isFullscreen;
        }, ^(BOOL entered) {
          HostExpect(entered, @"host-routed page full screen starts");
          HostClickView(host.window, contents.nativeView);
          HostAfter(0.3, ^{
            HostPostKey(host.window, @"\x1b", 53, 0);
            HostWaitUntil(8, ^BOOL {
              return !contents.isFullscreen;
            }, ^(BOOL exited) {
              HostExpect(exited, @"host-routed Esc leaves page full screen");
              Script(contents, @"String(window.escapeKeys)", ^(NSString* escapeKeys) {
                HostExpect([escapeKeys isEqualToString:@"\"0\""] ||
                               [escapeKeys isEqualToString:@"0"],
                           @"the page does not receive the host-routed Esc keydown (%@)",
                           escapeKeys);
                next();
              });
            });
          });
        });
      });
    },
    ^(dispatch_block_t next) {
      NSUInteger before = host.engineBrowsers.count;
      load(@"media_docpip.html", ^(BOOL loaded) {
        HostAfter(0.5, ^{
          BOOL sent = YES;
          SendKey(contents, 0, &sent);
          SendKey(contents, 3, &sent);
          SendKey(contents, 2, &sent);
          if (!sent) {
            HostLog(@"Document PiP check skipped: sendKeyEvent:treeId: "
                    @"unavailable");
            next();
            return;
          }
          HostWaitUntil(10, ^BOOL {
            return host.engineBrowsers.count > before;
          }, ^(BOOL created) {
            ArcBrowser* pip = created ? host.engineBrowsers.lastObject : nil;
            HostExpect(pip.type == 3,
                       @"Document PiP is announced as an engine-created "
                       @"browser of type 3 (%ld)", (long)pip.type);
            HostExpect([probe.createdContents containsObject:@"about:blank:4"] &&
                           probe.documentPiPContents != nil,
                       @"Document PiP is delivered to the opener with disposition 4 "
                       @"(%@)", probe.createdContents);
            BOOL policySeen = NO;
            for (ArcNavigationAction* action in host.navigationActions) {
              policySeen = policySeen ||
                  ([action.url.absoluteString isEqualToString:@"about:blank"] &&
                   action.navigationDisposition == 4 && action.navigationType == 4 &&
                   [action.referrer.absoluteString hasPrefix:base]);
            }
            HostExpect(policySeen,
                       @"Document PiP first asks decidePolicyForNavigationAction: with about:blank, type 4 and disposition 4");
            CGSize size = pip.browserCreateParams.pipSize;
            HostExpect(size.width == 400 && size.height == 300,
                       @"browserCreateParams.pipSize is the requested 400x300 "
                       @"(%@)", NSStringFromSize(size));
            Script(contents, @"window.pipState", ^(NSString* state) {
              HostExpect([state isEqualToString:@"\"opened\""],
                         @"documentPictureInPicture.requestWindow resolves (%@)",
                         state);
              [pip tryToCloseSkipBeforeUnloadHandlers:YES callback:nil];
              next();
            });
          });
        });
      });
    },
    ^(dispatch_block_t next) {
      ArcBrowser* openerBrowser = [host.application createBrowser:host.context
                                                     withDelegate:nil
                                                        forWindow:NSUUID.UUID.UUIDString];
      [openerBrowser setWindow:host.window];
      [openerBrowser setDelegate:(id<ArcBrowserDelegate>)host];
      ArcWebContents* opener = [openerBrowser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
      [opener setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
      [opener setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)host];
      NSView* openerView = opener.nativeView;
      openerView.frame = NSMakeRect(0, 0, 32, 32);
      [host.window.contentView addSubview:openerView];
      [opener.navigationController load:page(@"media_docpip.html")
                        initiatorOrigin:nil
                             transition:1
                         fromAddressBar:YES
                    typedWithHttpScheme:NO];
      HostWaitUntil(10, ^BOOL {
        return [opener.url isEqual:page(@"media_docpip.html")] && !opener.isLoading;
      }, ^(BOOL loaded) {
        HostExpect(loaded, @"Document PiP opener-close page loads");
        __block BOOL sent = YES;
        HostAfter(0.5, ^{
          SendKey(opener, 0, &sent);
          SendKey(opener, 3, &sent);
          SendKey(opener, 2, &sent);
        });
        NSUInteger browsersBefore = host.engineBrowsers.count;
        HostWaitUntil(10, ^BOOL {
          return sent && host.engineBrowsers.count > browsersBefore;
        }, ^(BOOL created) {
          HostExpect(created, @"Document PiP opener-close creates a browser");
          NSUInteger eventsBefore = host.hostEvents.count;
          [openerBrowser tryToCloseSkipBeforeUnloadHandlers:YES callback:nil];
          NSUInteger childClose = NSNotFound;
          NSUInteger openerClose = NSNotFound;
          for (NSUInteger index = eventsBefore; index < host.hostEvents.count; index++) {
            NSString* event = host.hostEvents[index];
            if (childClose == NSNotFound && [event isEqualToString:@"closeBrowser:3"]) {
              childClose = index;
            }
            if (openerClose == NSNotFound && [event isEqualToString:@"closeBrowser:0"]) {
              openerClose = index;
            }
          }
          HostExpect(childClose == NSNotFound && openerClose != NSNotFound,
                     @"Document PiP opener close sends no type 3 browser close");
          [openerView removeFromSuperview];
          next();
        });
      });
    },
    ^(dispatch_block_t next) {
      [probe.states removeAllObjects];
      load(@"media_session.html", ^(BOOL loaded) {
        Script(contents, @"document.getElementById('v').play()",
               ^(NSString* playResult) {});
        __block NSString* paused = nil;
        HostWaitUntil(10, ^BOOL {
          Script(contents, @"document.getElementById('v').paused",
                 ^(NSString* result) {
                   paused = result;
                 });
          return [paused isEqualToString:@"false"];
        }, ^(BOOL playing) {
          HostExpect(playing, @"video plays again for the close-in-PiP check");
          NSUInteger showsBefore = [probe count:@"pipShow"];
          HostExpect([session requestPictureInPicture:NULL],
                     @"requestPictureInPicture: returns YES for the close check");
          HostWaitUntil(10, ^BOOL {
            return [probe count:@"pipShow"] > showsBefore;
          }, ^(BOOL shown) {
            HostExpect(shown, @"PiP is active when the contents closes");
            next();
          });
        });
      });
    },
  ];

  MediaRunSteps(steps, 0, ^{
    HostExpect(!probe.offMainThread, @"media callbacks arrive on the main thread");
    [view removeFromSuperview];
    host.webContents.nativeView.hidden = NO;
    NSUInteger closesBefore = [probe count:@"pipClose"];
    NSUInteger hidesBefore = [probe count:@"pipHide"];
    [browser tryToCloseSkipBeforeUnloadHandlers:YES callback:nil];
    NSUInteger close = NSNotFound;
    NSUInteger hide = NSNotFound;
    NSUInteger destroyed = NSNotFound;
    for (NSUInteger index = probe.events.count; index-- > 0;) {
      NSString* event = probe.events[index];
      if (close == NSNotFound && [event isEqualToString:@"pipClose"]) {
        close = index;
      }
      if (hide == NSNotFound && [event isEqualToString:@"pipHide"]) {
        hide = index;
      }
      if (destroyed == NSNotFound && [event isEqualToString:@"pipDestroyed"]) {
        destroyed = index;
      }
    }
    HostExpect([probe count:@"pipClose"] == closesBefore + 1 &&
                   [probe count:@"pipHide"] == hidesBefore + 1 &&
                   destroyed != NSNotFound && close < hide && hide < destroyed,
               @"closing a contents in PiP sends close, hide, then controller destroyed (%@)",
               [probe.events subarrayWithRange:NSMakeRange(
                                 probe.events.count > 4 ? probe.events.count - 4 : 0,
                                 MIN(probe.events.count, 4))]);
    NSNumber* browserCloseTime = nil;
    for (NSUInteger index = host.hostEvents.count; index-- > 0;) {
      NSString* event = host.hostEvents[index];
      if (!browserCloseTime && [event isEqualToString:@"closeBrowser:0"]) {
        browserCloseTime = host.hostEventTimes[index];
      }
    }
    HostExpect(browserCloseTime != nil && destroyed != NSNotFound &&
                   [probe.eventTimes[close] compare:browserCloseTime] == NSOrderedAscending &&
                   [probe.eventTimes[hide] compare:browserCloseTime] == NSOrderedAscending &&
                   [probe.eventTimes[destroyed] compare:browserCloseTime] == NSOrderedAscending,
               @"PiP close, hide and controller destruction precede didCloseBrowser:");
    probe.finished = YES;
    [server terminate];
    done();
  });
}
