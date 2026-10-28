// key_handoff: a key the page does not consume is offered to the app's main
// menu after the page saw it; a consumed key is not; the Edit items reach the
// page through the responder chain (spec-questions.md Q137-Q139).
// arc_scheme: arc://X loads chrome://X and is reported as arc://X, chrome://X
// is reported as arc://X too, newtab fails, autocomplete treats arc:// input
// as a URL with arc:// sub-page suggestions, page links to arc:// do nothing
// and window.open gets about:blank#blocked (Q140, Q141); the version and
// history pages (report 008, findings 3 and 4).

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

NSMenuItem* HostKeyMenuItem(NSString* key, SEL action, id target) {
  NSMenuItem* item =
      [[NSMenuItem alloc] initWithTitle:NSStringFromSelector(action)
                                 action:action
                          keyEquivalent:key];
  item.keyEquivalentModifierMask = NSEventModifierFlagCommand;
  item.target = target;
  return item;
}

NSMenu* HostInstallKeyMenu(NSArray<NSMenuItem*>* items) {
  NSMenu* old = NSApp.mainMenu;
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Main"];
  NSMenuItem* top = [[NSMenuItem alloc] initWithTitle:@"Host"
                                               action:nil
                                        keyEquivalent:@""];
  NSMenu* sub = [[NSMenu alloc] initWithTitle:@"Host"];
  for (NSMenuItem* item in items) {
    [sub addItem:item];
  }
  top.submenu = sub;
  [menu addItem:top];
  NSApp.mainMenu = menu;
  return old;
}

NSArray<NSMenuItem*>* HostEditMenuItems(void) {
  return @[
    HostKeyMenuItem(@"a", @selector(selectAll:), nil),
    HostKeyMenuItem(@"c", @selector(copy:), nil),
    HostKeyMenuItem(@"x", @selector(cut:), nil),
    HostKeyMenuItem(@"v", @selector(paste:), nil),
    HostKeyMenuItem(@"z", @selector(undo:), nil),
  ];
}

void HostPostKey(NSWindow* window, NSString* key, unsigned short keyCode,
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

void HostClickView(NSWindow* window, NSView* view) {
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

void HostEval(ArcWebContents* contents, NSString* script,
              void (^done)(NSString*)) {
  [contents executeJavascript:script
                       reason:@"host"
                   completion:^(NSString* result, BOOL success) {
                     if (!success) {
                       done(nil);
                       return;
                     }
                     id value = [NSJSONSerialization
                         JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding]
                                    options:NSJSONReadingFragmentsAllowed
                                      error:nil];
                     done([value isKindOfClass:[NSString class]] ? value : result);
                   }];
}

void HostWaitForScript(ArcWebContents* contents, NSString* script,
                       NSString* expected, NSTimeInterval timeout,
                       void (^done)(NSString* last)) {
  NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
  __block void (^poll)(void);
  __block __weak void (^weakPoll)(void);
  poll = ^{
    HostEval(contents, script, ^(NSString* value) {
      if ([value isEqualToString:expected] ||
          deadline.timeIntervalSinceNow < 0) {
        done(value);
        return;
      }
      void (^again)(void) = weakPoll;
      HostAfter(0.1, again);
    });
  };
  weakPoll = poll;
  poll();
  HostAfter(timeout + 1, ^{
    poll = nil;
  });
}

static NSString* Clipboard(void) {
  return [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
}

static void SetClipboard(NSString* text) {
  [NSPasteboard.generalPasteboard clearContents];
  if (text) {
    [NSPasteboard.generalPasteboard setString:text
                                      forType:NSPasteboardTypeString];
  }
}

static NSString* const kFieldValue = @"document.getElementById('f').value";

// Cmd-A, Cmd-C, Cmd-X, Cmd-V, Cmd-Z through the menu's nil-target Edit items.
static void CheckEditKeys(ArcWebContents* contents, NSWindow* window,
                          dispatch_block_t next) {
  SetClipboard(nil);
  HostPostKey(window, @"a", 0, NSEventModifierFlagCommand);
  HostPostKey(window, @"c", 8, NSEventModifierFlagCommand);
  HostWaitUntil(
      5, ^BOOL { return [Clipboard() isEqualToString:@"hello"]; },
      ^(BOOL copied) {
        HostExpect(copied, @"Cmd-A, Cmd-C through the menu copied the field (%@)",
                   Clipboard());
        SetClipboard(nil);
        HostPostKey(window, @"x", 7, NSEventModifierFlagCommand);
        HostWaitForScript(contents, kFieldValue, @"", 5, ^(NSString* afterCut) {
          HostExpect([afterCut isEqualToString:@""] &&
                         [Clipboard() isEqualToString:@"hello"],
                     @"Cmd-X cut the field (field '%@', clipboard %@)", afterCut,
                     Clipboard());
          SetClipboard(@"world");
          HostPostKey(window, @"v", 9, NSEventModifierFlagCommand);
          HostWaitForScript(contents, kFieldValue, @"world", 5, ^(NSString* pasted) {
            HostExpect([pasted isEqualToString:@"world"],
                       @"Cmd-V pasted into the field (%@)", pasted);
            HostPostKey(window, @"z", 6, NSEventModifierFlagCommand);
            HostWaitForScript(contents, kFieldValue, @"", 5, ^(NSString* undone) {
              HostExpect(![undone isEqualToString:@"world"],
                         @"Cmd-Z undid the paste (%@)", undone);
              next();
            });
          });
        });
      });
}

HOST_SCENARIO(key_handoff) {
  ArcWebContents* contents = host.webContents;
  NSWindow* window = host.window;
  g_keyMenuTarget = [[KeyMenuTarget alloc] init];
  KeyMenuTarget* target = g_keyMenuTarget;
  NSMutableArray<NSMenuItem*>* items = [NSMutableArray arrayWithArray:@[
    HostKeyMenuItem(@"r", @selector(hostReload:), target),
    HostKeyMenuItem(@"k", @selector(hostConsumed:), target),
  ]];
  [items addObjectsFromArray:HostEditMenuItems()];
  NSMenu* oldMenu = HostInstallKeyMenu(items);
  id menuObserver = [NSNotificationCenter.defaultCenter
      addObserverForName:NSMenuDidSendActionNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification* note) {
                NSMenuItem* item = note.userInfo[@"MenuItem"];
                HostLog(@"menu sent %@ to %@", item.title,
                        NSApp.keyWindow.firstResponder.className);
              }];
  void (^finish)(void) = ^{
    [NSNotificationCenter.defaultCenter removeObserver:menuObserver];
    HostEval(contents, @"JSON.stringify(window.keys)", ^(NSString* keys) {
      HostLog(@"page keys at the end %@", keys);
      NSApp.mainMenu = oldMenu;
      done();
    });
  };

  NSString* page =
      @"data:text/html,<title>Keys</title><body style='height:2000px'>"
      @"<input id=f value=hello autofocus><script>window.keys=[];"
      @"addEventListener('keydown',e=>{keys.push(e.key+(e.metaKey?'+meta':''));"
      @"if(e.key=='k')e.preventDefault();});</script></body>";
  [contents.navigationController
                 load:[NSURL URLWithString:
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
        HostClickView(window, contents.nativeView);
        HostAfter(0.5, ^{
        HostWaitForScript(contents,
                          @"document.getElementById('f').focus();"
                          @"document.activeElement.id",
                          @"f", 5, ^(NSString* focused) {
          HostExpect([focused isEqualToString:@"f"], @"the page field has focus");
          HostPostKey(window, @"r", 15, NSEventModifierFlagCommand);
          HostPostKey(window, @"k", 40, NSEventModifierFlagCommand);
          HostWaitUntil(
              5, ^BOOL { return target.reloads > 0; },
              ^(BOOL reloaded) {
                HostAfter(0.5, ^{
                  HostEval(contents, @"JSON.stringify(window.keys)", ^(NSString* keys) {
                    HostLog(@"page keys %@, reloads %ld, consumed %ld", keys,
                            (long)target.reloads, (long)target.consumedKeyActions);
                    HostExpect([keys containsString:@"r+meta"],
                               @"the page saw Cmd-R first (%@)", keys);
                    HostExpect(target.reloads == 1,
                               @"unconsumed Cmd-R reached the main menu once (%ld)",
                               (long)target.reloads);
                    HostExpect(target.consumedKeyActions == 0,
                               @"Cmd-K the page consumed did not reach the menu");
                    CheckEditKeys(contents, window, finish);
                  });
                });
              });
        });
        });
      });
}

@interface SchemeProbe : NSObject <ArcWebContentsNavigationObserver>
@property(nonatomic, strong) NSMutableArray<NSString*>* started;
@property(nonatomic, strong) NSMutableArray<NSString*>* failed;
@property(nonatomic, strong) NSMutableArray<NSString*>* titles;
@property(nonatomic, strong) NSURL* popupTarget;
@property(nonatomic, strong) ArcWebContents* popup;
@end

@implementation SchemeProbe
- (instancetype)init {
  if ((self = [super init])) {
    _started = [NSMutableArray array];
    _failed = [NSMutableArray array];
    _titles = [NSMutableArray array];
  }
  return self;
}
- (void)webContents:(ArcWebContents*)webContents
    didStartProvisionalNavigation:(ArcNavigation*)navigation {
  [_started addObject:navigation.url ?: @"(nil)"];
}
- (void)webContents:(ArcWebContents*)webContents
    didFailProvisionalNavigation:(ArcNavigation*)navigation
                       withError:(NSError*)error {
  [_failed addObject:navigation.url ?: @"(nil)"];
}
- (void)webContents:(ArcWebContents*)webContents
    didCommitNavigation:(ArcNavigation*)navigation {
}
- (void)webContents:(ArcWebContents*)webContents
    didFinishNavigation:(ArcNavigation*)navigation {
}
- (void)webContents:(ArcWebContents*)webContents
    didReceiveServerRedirectForProvisionalNavigation:(ArcNavigation*)navigation {
}
- (void)webContents:(ArcWebContents*)webContents
    didFailNavigation:(ArcNavigation*)navigation {
}
- (void)webContents:(ArcWebContents*)webContents
    didStartInPageNavigation:(ArcNavigation*)navigation {
}
- (void)webContents:(ArcWebContents*)webContents
    didFinishInPageNavigation:(ArcNavigation*)navigation {
}
- (void)webContents:(ArcWebContents*)webContents
    didCreateNewWebContent:(ArcWebContents*)createNewWebContent
                 targetURL:(NSURL*)targetURL
               disposition:(NSInteger)disposition {
  _popupTarget = targetURL;
  _popup = createNewWebContent;
}
- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  NSString* title = [object title];
  if (title.length && ![_titles.lastObject isEqualToString:title]) {
    [_titles addObject:title];
  }
}
@end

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

static void CheckAutocomplete(ArcBrowser* browser, dispatch_block_t next) {
  SchemeQuery(browser, @"arc://settings", ^(ArcAutocompleteResult* result) {
    ArcAutocompleteMatch* first = result.combinedMatches.firstObject;
    HostLog(@"arc://settings top match %@ %d %@", first.matchType,
            first.relevance, first.destinationUrlSpec);
    HostExpect([first.matchType isEqualToString:@"url-what-you-typed"] &&
                   [first.destinationUrlSpec isEqualToString:@"arc://settings/"],
               @"arc://settings is a typed URL, not a search");
    BOOL subPage = NO;
    BOOL search = NO;
    for (ArcAutocompleteMatch* match in result.combinedMatches) {
      subPage = subPage ||
                ([match.destinationUrlSpec hasPrefix:@"arc://settings/"] &&
                 match.destinationUrlSpec.length > 15);
      search = search || ([match.matchType isEqualToString:@"search-what-you-typed"] &&
                          match.relevance > first.relevance);
    }
    HostExpect(subPage, @"arc://settings offers arc://settings/ sub-pages");
    HostExpect(!search, @"no search match outranks the typed arc:// URL");
    next();
  });
}

static void CheckRendererInitiated(ArcWebContents* contents, SchemeProbe* probe,
                                   dispatch_block_t next) {
  NSString* page =
      @"data:text/html,<title>Links</title><a id=l href='arc://version'>v</a>"
      @"<script>window.marker=1</script>";
  SchemeLoad(contents,
             [page stringByAddingPercentEncodingWithAllowedCharacters:
                       NSCharacterSet.URLQueryAllowedCharacterSet],
             @"Links", ^(BOOL loaded) {
               HostExpect(loaded, @"link page loads");
               [probe.started removeAllObjects];
               HostEval(contents, @"document.getElementById('l').click();'ok'",
                        ^(NSString* clicked) {
                 HostAfter(2, ^{
                   HostEval(contents, @"String(window.marker)", ^(NSString* marker) {
                     HostExpect([marker isEqualToString:@"1"] &&
                                    probe.started.count == 0,
                                @"a page link to arc://version does nothing "
                                @"(marker %@, starts %@)",
                                marker, probe.started);
                     HostEval(contents,
                              @"String(window.open('chrome://version')===null)",
                              ^(NSString* chromeNull) {
                       HostExpect([chromeNull isEqualToString:@"true"],
                                  @"window.open(chrome://version) returns null (%@)",
                                  chromeNull);
                       HostEval(contents, @"window.open('arc://version');'ok'",
                                ^(NSString* opened) {
                         HostWaitUntil(
                             5, ^BOOL { return probe.popupTarget != nil; },
                             ^(BOOL created) {
                               HostExpect(
                                   created && [probe.popupTarget.absoluteString
                                                      .stringByRemovingPercentEncoding
                                                  isEqualToString:@"about:blank#blocked"],
                                   @"window.open(arc://version) targets "
                                   @"about:blank#blocked (%@)",
                                   probe.popupTarget);
                               [probe.popup close];
                               probe.popup = nil;
                               next();
                             });
                       });
                     });
                   });
                 });
               });
             });
}

static void CheckNewTabAndHistory(ArcWebContents* contents, SchemeProbe* probe,
                                  dispatch_block_t next) {
  [probe.failed removeAllObjects];
  [contents.navigationController load:[NSURL URLWithString:@"chrome://newtab"]
                      initiatorOrigin:nil];
  HostWaitUntil(
      10, ^BOOL { return probe.failed.count > 0 && !contents.isLoading; },
      ^(BOOL failed) {
        HostExpect(failed, @"chrome://newtab fails provisionally (%@)",
                   probe.failed);
        SchemeLoad(contents, @"arc://history", @"History", ^(BOOL history) {
          HostExpect(history, @"arc://history loads (title %@)", contents.title);
          HostWaitForScript(
              contents,
              @"String(!!document.querySelector('history-app'))", @"true", 5,
              ^(NSString* ready) {
                HostAfter(1, ^{
                  HostEval(contents,
                           @"(()=>{const a=document.querySelector('history-app');"
                           @"const r=a&&a.shadowRoot;const t=r&&r.querySelector("
                           @"'cr-tabs');return String(!!t&&!t.hidden&&"
                           @"t.getBoundingClientRect().height>0)})()",
                           ^(NSString* tabs) {
                             HostExpect([tabs isEqualToString:@"false"],
                                        @"history page shows no By date / By "
                                        @"group tabs (%@)",
                                        tabs);
                             next();
                           });
                });
              });
        });
      });
}

HOST_SCENARIO(arc_scheme) {
  ArcWebContents* contents = host.webContents;
  ArcBrowser* browser = host.browser;
  SchemeProbe* probe = [[SchemeProbe alloc] init];
  [contents.navigationController addObserver:probe];
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [contents addObserver:probe forKeyPath:@"title" options:0 context:nil];
  void (^finish)(void) = ^{
    [contents removeObserver:probe forKeyPath:@"title"];
    [contents.navigationController removeObserver:probe];
    [contents setUIDelegate:nil];
    done();
  };
  SchemeLoad(contents, @"arc://version", @"About Version", ^(BOOL loaded) {
    HostExpect(loaded, @"arc://version loads the version page (title %@)",
               contents.title);
    HostExpect([contents.url.absoluteString isEqualToString:@"arc://version/"],
               @"arc://version is reported as arc://version/ (%@)",
               contents.url.absoluteString);
    HostLog(@"titles %@", probe.titles);
    HostExpect([probe.titles.firstObject isEqualToString:@"chrome://version"],
               @"first title is chrome://version (%@)", probe.titles);
    HostEval(contents, @"document.body.innerText", ^(NSString* text) {
      HostExpect([text containsString:@"Arc"] &&
                     [text containsString:@"The Browser Company"],
                 @"version page names Arc and The Browser Company");
      SchemeLoad(contents, @"chrome://settings", @"Settings", ^(BOOL settings) {
        HostExpect(settings, @"chrome://settings loads (title %@)", contents.title);
        HostExpect([contents.url.absoluteString isEqualToString:@"arc://settings/"],
                   @"chrome://settings is reported as arc://settings/ (%@)",
                   contents.url.absoluteString);
        NSString* back = contents.backForwardList.backItem.url.absoluteString;
        HostExpect([back isEqualToString:@"arc://version/"],
                   @"back item is arc://version/ (%@)", back);
        SchemeLoad(contents, @"arc://version/?x=1#frag", @"About Version", ^(BOOL frag) {
          HostExpect([contents.url.absoluteString
                         isEqualToString:@"arc://version/?x=1#frag"],
                     @"query and fragment are kept (%@)", contents.url);
          CheckAutocomplete(browser, ^{
            CheckRendererInitiated(contents, probe, ^{
              CheckNewTabAndHistory(contents, probe, finish);
            });
          });
        });
      });
    });
  });
}
