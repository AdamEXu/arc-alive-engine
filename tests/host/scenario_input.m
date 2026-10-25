// Page input reporting (runtime-observations.md 12.4): inputEvent JSON per DOM
// click, field input, key outside fields and selection, didConsumeKey: for
// consumed keys only, the accessibility tree as an array, action names, and
// activateTab:.

#import "host.h"

typedef void (^InputStep)(dispatch_block_t next);

@interface InputProbe : NSObject
@property(nonatomic, strong) NSMutableArray<NSDictionary*>* events;
@property(nonatomic, strong) NSMutableArray<NSArray<NSNumber*>*>* consumed;
@end

@implementation InputProbe

- (instancetype)init {
  if ((self = [super init])) {
    _events = [NSMutableArray array];
    _consumed = [NSMutableArray array];
  }
  return self;
}

- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  NSString* value = change[NSKeyValueChangeNewKey];
  if (![value isKindOfClass:[NSString class]]) {
    return;
  }
  HostLog(@"<- inputEvent %@", value);
  NSDictionary* json = [NSJSONSerialization
      JSONObjectWithData:[value dataUsingEncoding:NSUTF8StringEncoding]
                 options:0
                   error:nil];
  if ([json isKindOfClass:[NSDictionary class]] && json.count == 1) {
    NSString* kind = json.allKeys.firstObject;
    NSDictionary* body = json[kind];
    if ([body isKindOfClass:[NSDictionary class]]) {
      [_events addObject:@{
        @"kind" : kind,
        @"id" : body[@"id"] ?: @(-1),
        @"value" : body[@"value"] ?: [NSNull null],
        @"keys" : @(body.count)
      }];
    }
  }
}

- (void)webContents:(ArcWebContents*)webContents
          didConsumeKey:(int)key
      withModifierFlags:(int)flags
    underlyingEventType:(NSUInteger)type {
  HostLog(@"<- didConsumeKey: %d flags %d type %lu", key, flags,
          (unsigned long)type);
  [_consumed addObject:@[ @(key), @(flags), @(type) ]];
}

- (NSArray<NSDictionary*>*)eventsOfKind:(NSString*)kind from:(NSUInteger)start {
  NSMutableArray* result = [NSMutableArray array];
  for (NSUInteger i = start; i < _events.count; ++i) {
    if ([_events[i][@"kind"] isEqual:kind]) {
      [result addObject:_events[i]];
    }
  }
  return result;
}

@end

static void InputRunSteps(NSArray<InputStep>* steps, NSUInteger index,
                          dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    HostAfter(0.2, ^{
      InputRunSteps(steps, index + 1, done);
    });
  });
}

static NSTask* InputStartServer(NSString* root, int port) {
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

static void InputWritePage(NSString* root, NSString* name, NSString* html) {
  [html writeToFile:[root stringByAppendingPathComponent:name]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

static void InputRun(ArcWebContents* contents, NSString* script) {
  [contents executeJavascript:script
                       reason:@"test"
                   completion:^(NSString* result, BOOL success){
                   }];
}

static void InputKey(ArcWebContents* contents, NSString* code, NSString* key,
                     int vk, NSString* text) {
  ArcKeyEventData* (^event)(NSUInteger, NSString*) =
      ^ArcKeyEventData*(NSUInteger type, NSString* k) {
        return [[ArcKeyEventData alloc] initWithEventType:type
                                                  domCode:code
                                                      key:k
                                    windowsVirtualKeyCode:vk];
      };
  [contents sendKeyEvent:event(0, key) treeId:nil];
  if (text) {
    [contents sendKeyEvent:event(3, text) treeId:nil];
  }
  [contents sendKeyEvent:event(2, key) treeId:nil];
}

static void InputClick(NSWindow* window, NSView* view) {
  NSPoint point = [view convertPoint:NSMakePoint(NSMidX(view.bounds),
                                                 NSMidY(view.bounds))
                              toView:nil];
  NSEventType types[2] = {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp};
  for (int i = 0; i < 2; ++i) {
    [window sendEvent:[NSEvent mouseEventWithType:types[i]
                                         location:point
                                    modifierFlags:0
                                        timestamp:NSProcessInfo.processInfo
                                                      .systemUptime
                                     windowNumber:window.windowNumber
                                          context:nil
                                      eventNumber:0
                                       clickCount:1
                                         pressure:i == 0 ? 1.0 : 0.0]];
  }
}

static ArcAccessibilityTreeNode* InputFindNode(NSArray* nodes, NSString* role,
                                               NSString* name) {
  NSMutableArray<ArcAccessibilityTreeNode*>* queue = [nodes mutableCopy];
  while (queue.count) {
    ArcAccessibilityTreeNode* node = queue.firstObject;
    [queue removeObjectAtIndex:0];
    if ([node.role isEqualToString:role] && [node.name isEqualToString:name]) {
      return node;
    }
    [queue addObjectsFromArray:node.children];
  }
  return nil;
}

HOST_SCENARIO(input) {
  int port = 21000 + (int)(NSProcessInfo.processInfo.processIdentifier % 1000);
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString
                                         stringWithFormat:@"arc-alive-input-%d",
                                                          port]];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  NSString* body =
      @"<button id=b style='position:fixed;left:0;top:0;width:100%;"
      @"height:100%;opacity:0.3' onclick=\"document.title='clicked'\">Press "
      @"me</button><input id=f><input id=pw type=password>"
      @"<div id=ce contenteditable>e</div><p id=p>hello world</p>"
      @"<form id=fm action='done.html'><input id=q name=q>"
      @"<button id=s>Go</button></form><a id=l href='other.html'>other</a>";
  InputWritePage(root, @"index.html",
                 [NSString stringWithFormat:@"<html><head><title>Input</title>"
                                            @"</head><body>%@</body></html>",
                                            body]);
  InputWritePage(root, @"other.html",
                 [NSString stringWithFormat:@"<html><head><title>Other</title>"
                                            @"</head><body>%@</body></html>",
                                            body]);
  InputWritePage(root, @"done.html",
                 @"<html><head><title>Done</title></head><body>done</body></html>");
  NSTask* server = InputStartServer(root, port);
  NSURL* (^page)(NSString*) = ^NSURL*(NSString* name) {
    return [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/%@",
                                                           port, name]];
  };

  InputProbe* probe = [[InputProbe alloc] init];
  ArcBrowser* browser = [host.application createBrowser:host.context
                                           withDelegate:nil
                                              forWindow:NSUUID.UUID.UUIDString];
  [browser setWindow:host.window];
  ArcWebContents* contents =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [contents addObserver:probe
             forKeyPath:@"inputEvent"
                options:NSKeyValueObservingOptionNew
                context:nil];
  NSView* view = contents.nativeView;
  view.frame = host.window.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [host.window.contentView addSubview:view];
  [host.window orderFrontRegardless];

  BOOL (^titled)(NSString*) = ^BOOL(NSString* title) {
    return [contents.title isEqualToString:title] && !contents.isLoading;
  };
  __block NSNumber* fieldId = nil;
  __block NSInteger maxId = 0;
  void (^noteIds)(void) = ^{
    for (NSDictionary* e in probe.events) {
      maxId = MAX(maxId, [e[@"id"] integerValue]);
    }
  };

  NSArray<InputStep>* steps = @[
    ^(dispatch_block_t next) {
      [contents.navigationController load:page(@"index.html") initiatorOrigin:nil];
      HostWaitUntil(15, ^BOOL {
        return titled(@"Input");
      },
                    ^(BOOL ok) {
                      HostExpect(ok, @"input page loads");
                      HostAfter(0.5, next);
                    });
    },
    ^(dispatch_block_t next) {
      NSUInteger start = probe.events.count;
      [probe.consumed removeAllObjects];
      InputRun(contents, @"document.getElementById('f').focus(); 0");
      HostAfter(0.3, ^{
        InputKey(contents, @"KeyX", @"x", 0x58, @"x");
        InputKey(contents, @"KeyY", @"y", 0x59, @"y");
        HostWaitUntil(5, ^BOOL {
          return [probe eventsOfKind:@"input" from:start].count >= 2;
        },
                      ^(BOOL ok) {
                        NSArray* inputs = [probe eventsOfKind:@"input" from:start];
                        HostExpect(ok && inputs.count == 2 &&
                                       [inputs[0][@"value"] isEqual:@"x"] &&
                                       [inputs[1][@"value"] isEqual:@"xy"],
                                   @"typing in a field gives one input per DOM "
                                   @"input with the whole field value (%@)",
                                   inputs);
                        fieldId = inputs.count ? inputs[0][@"id"] : nil;
                        HostExpect(inputs.count == 2 && [fieldId integerValue] > 0 &&
                                       [inputs[1][@"id"] isEqual:fieldId],
                                   @"both inputs carry the field's element id");
                        BOOL charConsumed = NO;
                        for (NSArray<NSNumber*>* c in probe.consumed) {
                          charConsumed |= c[0].intValue == 7 && c[2].intValue == 3;
                        }
                        HostExpect(charConsumed,
                                   @"didConsumeKey: for the text key with key "
                                   @"code 7 and Blink type 3 (char) (%@)",
                                   probe.consumed);
                        next();
                      });
      });
    },
    ^(dispatch_block_t next) {
      NSUInteger start = probe.events.count;
      InputRun(contents, @"document.getElementById('pw').focus(); 0");
      HostAfter(0.3, ^{
        InputKey(contents, @"KeyS", @"s", 0x53, @"s");
        HostWaitUntil(5, ^BOOL {
          return [probe eventsOfKind:@"input" from:start].count >= 1;
        },
                      ^(BOOL ok) {
                        NSArray* inputs = [probe eventsOfKind:@"input" from:start];
                        HostExpect(ok && [inputs.firstObject[@"value"] isEqual:@"s"] &&
                                       ![inputs.firstObject[@"id"] isEqual:fieldId],
                                   @"a password field reports its value under its "
                                   @"own id (%@)",
                                   inputs);
                        next();
                      });
      });
    },
    ^(dispatch_block_t next) {
      NSUInteger start = probe.events.count;
      InputRun(contents, @"document.activeElement.blur(); 0");
      HostAfter(0.3, ^{
        [probe.consumed removeAllObjects];
        InputKey(contents, @"KeyA", @"a", 0x41, @"a");
        InputKey(contents, @"ArrowDown", @"ArrowDown", 0x28, nil);
        HostWaitUntil(5, ^BOOL {
          return [probe eventsOfKind:@"input" from:start].count >= 2;
        },
                      ^(BOOL ok) {
                        NSArray* inputs = [probe eventsOfKind:@"input" from:start];
                        HostExpect(ok && [inputs[0][@"value"] isEqual:@"a"] &&
                                       [inputs[1][@"value"] isEqual:@"ArrowDown"] &&
                                       ![inputs[0][@"id"] isEqual:fieldId],
                                   @"keys outside fields give one input with the "
                                   @"DOM key each (%@)",
                                   inputs);
                        BOOL textKeyConsumed = NO;
                        for (NSArray<NSNumber*>* c in probe.consumed) {
                          textKeyConsumed |= c[0].intValue == 0;
                        }
                        HostExpect(!textKeyConsumed,
                                   @"an unhandled key on the body is not reported "
                                   @"as consumed (%@)",
                                   probe.consumed);
                        next();
                      });
      });
    },
    ^(dispatch_block_t next) {
      if (!host.window.isKeyWindow) {
        HostLog(@"SKIP click checks: host window is not key, so the first "
                @"click only activates it");
        next();
        return;
      }
      NSUInteger start = probe.events.count;
      InputClick(host.window, view);
      HostAfter(0.3, ^{
        InputClick(host.window, view);
        HostWaitUntil(5, ^BOOL {
          return [probe eventsOfKind:@"click" from:start].count >= 2;
        },
                      ^(BOOL ok) {
                        NSArray* clicks = [probe eventsOfKind:@"click" from:start];
                        HostExpect(ok && clicks.count == 2 &&
                                       [clicks[0][@"id"] isEqual:clicks[1][@"id"]] &&
                                       ![clicks[0][@"id"] isEqual:fieldId],
                                   @"two clicks on the button give two click "
                                   @"events with the button's id (%@)",
                                   clicks);
                        next();
                      });
      });
    },
    ^(dispatch_block_t next) {
      if (!host.window.isKeyWindow) {
        HostLog(@"SKIP selectionchange check: the page has no focus while "
                @"the host window is not key, so Chromium reports no "
                @"selection changes");
        next();
        return;
      }
      NSUInteger start = probe.events.count;
      InputRun(contents,
               @"(() => { const r = document.createRange();"
               @" r.selectNodeContents(document.getElementById('p'));"
               @" const s = getSelection(); s.removeAllRanges(); s.addRange(r);"
               @" return 0; })()");
      HostWaitUntil(5, ^BOOL {
        return [probe eventsOfKind:@"selectionchange" from:start].count >= 1;
      },
                    ^(BOOL ok) {
                      NSArray* sel = [probe eventsOfKind:@"selectionchange" from:start];
                      HostExpect(ok && [sel.firstObject[@"value"]
                                           isEqual:@"hello world"],
                                 @"selecting text gives selectionchange with the "
                                 @"selected text (%@)",
                                 sel);
                      InputRun(contents, @"getSelection().removeAllRanges(); 0");
                      next();
                    });
    },
    ^(dispatch_block_t next) {
      NSUInteger start = probe.events.count;
      InputRun(contents, @"document.getElementById('q').focus(); 0");
      HostAfter(0.3, ^{
        InputKey(contents, @"Enter", @"Enter", 0x0D, @"\r");
        HostWaitUntil(10, ^BOOL {
          return titled(@"Done");
        },
                      ^(BOOL ok) {
                        NSArray* clicks = [probe eventsOfKind:@"click" from:start];
                        HostExpect(clicks.count == 1 &&
                                       [clicks[0] isKindOfClass:[NSDictionary class]] &&
                                       [clicks[0][@"keys"] isEqual:@1] &&
                                       [clicks[0][@"id"] integerValue] > 0,
                                   @"click JSON carries only an id (%@)", clicks);
                        HostExpect(ok && clicks.count == 1,
                                   @"Return in a form field submits it with one "
                                   @"implicit click (%@)",
                                   clicks);
                        next();
                      });
      });
    },
    ^(dispatch_block_t next) {
      noteIds();
      [contents.navigationController load:page(@"other.html") initiatorOrigin:nil];
      HostWaitUntil(15, ^BOOL {
        return titled(@"Other");
      },
                    ^(BOOL loaded) {
                      HostAfter(0.5, ^{
                        NSUInteger start = probe.events.count;
                        InputRun(contents, @"document.getElementById('f').focus(); 0");
                        HostAfter(0.3, ^{
                          InputKey(contents, @"KeyZ", @"z", 0x5A, @"z");
                          HostWaitUntil(5, ^BOOL {
                            return [probe eventsOfKind:@"input" from:start].count >= 1;
                          },
                                        ^(BOOL ok) {
                                          NSArray* inputs =
                                              [probe eventsOfKind:@"input" from:start];
                                          HostExpect(
                                              loaded && ok &&
                                                  [inputs.firstObject[@"value"]
                                                      isEqual:@"z"],
                                              @"input is reported after a same-site "
                                              @"navigation (%@)",
                                              inputs);
                                          HostLog(@"ids before navigation up to %ld, "
                                                  @"after %@",
                                                  (long)maxId,
                                                  inputs.firstObject[@"id"]);
                                          next();
                                        });
                        });
                      });
                    });
    },
    ^(dispatch_block_t next) {
      NSString* tree = contents.rootFrameAccessibilityTreeId;
      __block NSArray<ArcAccessibilityTreeNode*>* nodes = nil;
      HostWaitUntil(10, ^BOOL {
        nodes = [contents accessibilityTreeForTreeId:tree];
        return [nodes isKindOfClass:[NSArray class]] &&
               InputFindNode(nodes, @"button", @"Press me") != nil;
      },
                    ^(BOOL ok) {
                      ArcAccessibilityTreeNode* rootNode = nodes.firstObject;
                      HostExpect(ok && nodes.count == 1 &&
                                     [rootNode isKindOfClass:[ArcAccessibilityTreeNode
                                                                 class]] &&
                                     [rootNode.role isEqualToString:@"rootWebArea"],
                                 @"accessibilityTreeForTreeId: returns an array "
                                 @"holding the root web area (%@)",
                                 rootNode.role);
                      HostExpect([[contents accessibilityTreeForTreeId:@"not-a-tree"]
                                     isEqual:@[]],
                                 @"an unknown tree id gives an empty array");
                      ArcAccessibilityTreeNode* button =
                          InputFindNode(nodes, @"button", @"Press me");
                      HostExpect(![contents performAccessibilityAction:@"noSuchAction"
                                                                treeId:tree
                                                                nodeId:button.nodeId],
                                 @"an unknown action name is refused");
                      BOOL done = button &&
                                  [contents performAccessibilityAction:@"doDefault"
                                                                treeId:tree
                                                                nodeId:button.nodeId];
                      HostWaitUntil(10, ^BOOL {
                        return [contents.title isEqualToString:@"clicked"];
                      },
                                    ^(BOOL clicked) {
                                      HostExpect(done && clicked,
                                                 @"performAccessibilityAction: with "
                                                 @"the name doDefault clicks the "
                                                 @"button");
                                      next();
                                    });
                    });
    },
    ^(dispatch_block_t next) {
      NSError* error = nil;
      HostExpect([contents activateTab:&error] && error == nil,
                 @"activateTab: YES for an open tab in a browser");
      ArcWebContents* closed =
          [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
      [closed close];
      error = nil;
      HostExpect(![closed activateTab:&error] && error != nil,
                 @"activateTab: NO with an error for a closed tab");
      next();
    },
  ];

  InputRunSteps(steps, 0, ^{
    [contents removeObserver:probe forKeyPath:@"inputEvent"];
    [server terminate];
    done();
  });
}
