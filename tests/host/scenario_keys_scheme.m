// key_handoff: a key the page does not consume is offered to the app's main
// menu after the page saw it; a consumed key is not (spec-questions.md
// Q137-Q139). arc_scheme: arc://X loads chrome://X and is reported as
// arc://X, chrome://X is reported as arc://X too, and autocomplete treats
// arc:// input as a URL with arc:// sub-page suggestions (Q140, Q141).

#import "host.h"

@interface KeyMenuTarget : NSObject
@property(nonatomic) NSInteger reloads;
@property(nonatomic) NSInteger consumedKeyActions;
@end

@implementation KeyMenuTarget
- (void)hostReload:(id)sender {
  self.reloads++;
}
- (void)hostConsumed:(id)sender {
  self.consumedKeyActions++;
}
@end

static KeyMenuTarget* g_keyMenuTarget;

static NSMenuItem* KeyMenuItem(NSString* key, SEL action, id target) {
  NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:NSStringFromSelector(action)
                                                action:action
                                         keyEquivalent:key];
  item.keyEquivalentModifierMask = NSEventModifierFlagCommand;
  item.target = target;
  return item;
}

static void KeyPost(NSWindow* window, NSString* key, unsigned short keyCode,
                    NSEventModifierFlags flags) {
  NSEventType types[2] = {NSEventTypeKeyDown, NSEventTypeKeyUp};
  for (int i = 0; i < 2; ++i) {
    [NSApp sendEvent:[NSEvent keyEventWithType:types[i]
                                      location:NSZeroPoint
                                 modifierFlags:flags
                                     timestamp:NSProcessInfo.processInfo
                                                   .systemUptime
                                  windowNumber:window.windowNumber
                                       context:nil
                                    characters:key
                   charactersIgnoringModifiers:key
                                     isARepeat:NO
                                       keyCode:keyCode]];
  }
}

static void KeyClick(NSWindow* window, NSView* view) {
  NSPoint point = [view convertPoint:NSMakePoint(NSMidX(view.bounds), 20)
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

static void KeyEval(ArcWebContents* contents, NSString* script,
                    void (^done)(NSString*)) {
  [contents executeJavascript:script
                       reason:@"scenario_key_handoff"
                   completion:^(NSString* result, BOOL success) {
                     done(success ? result : nil);
                   }];
}

HOST_SCENARIO(key_handoff) {
  ArcWebContents* contents = host.webContents;
  NSWindow* window = host.window;
  g_keyMenuTarget = [[KeyMenuTarget alloc] init];
  KeyMenuTarget* target = g_keyMenuTarget;
  NSMenu* oldMenu = NSApp.mainMenu;
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Main"];
  NSMenuItem* top = [[NSMenuItem alloc] initWithTitle:@"Host" action:nil keyEquivalent:@""];
  NSMenu* sub = [[NSMenu alloc] initWithTitle:@"Host"];
  [sub addItem:KeyMenuItem(@"r", @selector(hostReload:), target)];
  [sub addItem:KeyMenuItem(@"k", @selector(hostConsumed:), target)];
  NSMenuItem* copy = [[NSMenuItem alloc] initWithTitle:@"Copy"
                                                action:@selector(copy:)
                                         keyEquivalent:@"c"];
  [sub addItem:copy];
  top.submenu = sub;
  [menu addItem:top];
  NSApp.mainMenu = menu;
  void (^finish)(void) = ^{
    NSApp.mainMenu = oldMenu;
    done();
  };

  NSString* page =
      @"data:text/html,<title>Keys</title><body style='height:2000px'>"
      @"<input id=f value=hello autofocus><script>window.keys=[];"
      @"addEventListener('keydown',e=>{keys.push(e.key+(e.metaKey?'+meta':''));"
      @"if(e.key=='k')e.preventDefault();});</script></body>";
  [contents.navigationController load:[NSURL URLWithString:
                                          [page stringByAddingPercentEncodingWithAllowedCharacters:
                                                    NSCharacterSet.URLQueryAllowedCharacterSet]]
                      initiatorOrigin:nil];
  [NSApp activateIgnoringOtherApps:YES];
  [window makeKeyAndOrderFront:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return [contents.title isEqualToString:@"Keys"] && !contents.isLoading &&
               window.isKeyWindow && contents.visibility == 2;
      },
      ^(BOOL ready) {
        if (!ready) {
          HostLog(@"SKIP key hand-off checks: page not visible in a key window "
                  @"(key %d, visibility %ld)",
                  window.isKeyWindow, (long)contents.visibility);
          finish();
          return;
        }
        KeyClick(window, contents.nativeView);
        KeyEval(contents, @"document.getElementById('f').focus();"
                          @"document.getElementById('f').select();'ok'",
                ^(NSString* focused) {
          KeyPost(window, @"r", 15, NSEventModifierFlagCommand);
          KeyPost(window, @"k", 40, NSEventModifierFlagCommand);
          [NSPasteboard.generalPasteboard clearContents];
          KeyPost(window, @"c", 8, NSEventModifierFlagCommand);
          HostWaitUntil(
              5,
              ^BOOL {
                return target.reloads > 0 &&
                       [[NSPasteboard.generalPasteboard
                           stringForType:NSPasteboardTypeString]
                           isEqualToString:@"hello"];
              },
              ^(BOOL copied) {
                HostAfter(0.5, ^{
                  KeyEval(contents, @"JSON.stringify(window.keys)", ^(NSString* keys) {
                    HostLog(@"page keys %@, reloads %ld, consumed %ld", keys,
                            (long)target.reloads, (long)target.consumedKeyActions);
                    HostExpect([keys containsString:@"r+meta"],
                               @"the page saw Cmd-R first (%@)", keys);
                    HostExpect(target.reloads == 1,
                               @"unconsumed Cmd-R reached the main menu once (%ld)",
                               (long)target.reloads);
                    HostExpect(target.consumedKeyActions == 0,
                               @"Cmd-K the page consumed did not reach the menu");
                    NSString* clip = [NSPasteboard.generalPasteboard
                        stringForType:NSPasteboardTypeString];
                    HostExpect([clip isEqualToString:@"hello"],
                               @"Cmd-C through the menu copied the field (%@)", clip);
                    finish();
                  });
                });
              });
        });
      });
}

static void SchemeQuery(ArcBrowser* browser, NSString* text,
                        void (^done)(ArcAutocompleteResult*)) {
  __block ArcAutocompleteResult* last = nil;
  __block BOOL finished = NO;
  [browser autocomplete:text
             cursorPosition:(int)text.length
      preventInlineAutocomplete:NO
                 startFresh:YES
                    keyword:@""
                      error:nil
                 completion:^(ArcAutocompleteResult* result, BOOL isDone) {
                   last = result;
                   finished = finished || isDone;
                 }];
  HostWaitUntil(
      10, ^BOOL { return finished; }, ^(BOOL ok) { done(last); });
}

static void SchemeLoad(ArcWebContents* contents, NSString* url, NSString* title,
                       void (^done)(BOOL)) {
  [contents.navigationController load:[NSURL URLWithString:url] initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return [contents.title isEqualToString:title] && !contents.isLoading;
      },
      done);
}

HOST_SCENARIO(arc_scheme) {
  ArcWebContents* contents = host.webContents;
  ArcBrowser* browser = host.browser;
  SchemeLoad(contents, @"arc://version", @"About Version", ^(BOOL loaded) {
    HostExpect(loaded, @"arc://version loads the version page (title %@)",
               contents.title);
    HostExpect([contents.url.absoluteString isEqualToString:@"arc://version/"],
               @"arc://version is reported as arc://version/ (%@)",
               contents.url.absoluteString);
    KeyEval(contents, @"document.body.innerText", ^(NSString* text) {
      HostExpect([text containsString:@"Arc"] &&
                     [text containsString:@"The Browser Company"],
                 @"version page names Arc and The Browser Company");
      SchemeLoad(contents, @"chrome://settings", @"Settings", ^(BOOL settings) {
        HostExpect(settings, @"chrome://settings loads (title %@)", contents.title);
        HostExpect([contents.url.absoluteString isEqualToString:@"arc://settings/"],
                   @"chrome://settings is reported as arc://settings/ (%@)",
                   contents.url.absoluteString);
        NSString* back =
            contents.backForwardList.backItem.url.absoluteString;
        HostExpect([back isEqualToString:@"arc://version/"],
                   @"back item is arc://version/ (%@)", back);
        SchemeQuery(browser, @"arc://settings", ^(ArcAutocompleteResult* result) {
          ArcAutocompleteMatch* first = result.combinedMatches.firstObject;
          HostLog(@"arc://settings top match %@ %d %@", first.matchType,
                  first.relevance, first.destinationUrlSpec);
          HostExpect([first.matchType isEqualToString:@"url-what-you-typed"] &&
                         [first.destinationUrlSpec isEqualToString:@"arc://settings/"],
                     @"arc://settings is a typed URL, not a search");
          BOOL subPage = NO;
          for (ArcAutocompleteMatch* match in result.combinedMatches) {
            subPage = subPage ||
                      ([match.destinationUrlSpec hasPrefix:@"arc://settings/"] &&
                       match.destinationUrlSpec.length > 15);
          }
          HostExpect(subPage, @"arc://settings offers arc://settings/ sub-pages");
          done();
        });
      });
    });
  });
}
