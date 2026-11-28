// Owner report on the 159 base: Settings' "Sign in" opened a Chromium-native
// browser window and Chromium wrote its own Sessions/ files. The engine must
// never show a Chromium browser window, has no Chromium sign-in, and names and
// draws the product after the host app (this host is not called Arc). Needs
// --arc-alive-native-window-probes (tests/host/run.sh adds it).

#import "host.h"

#import <objc/message.h>

static NSString* const kProbeMarker = @"native-window-probe";

@interface NativeWindowRecorder : NSObject <ArcWebContentsNavigationObserver>
@property(nonatomic, weak) id original;
@property(nonatomic, strong) NSMutableArray<ArcWebContents*>* createdTabs;
@property(nonatomic, strong) NSMutableArray<NSString*>* failed;
@property(nonatomic, strong) NSMutableArray<NSString*>* committed;
@end

@implementation NativeWindowRecorder
- (instancetype)init {
  if ((self = [super init])) {
    _createdTabs = [NSMutableArray array];
    _failed = [NSMutableArray array];
    _committed = [NSMutableArray array];
  }
  return self;
}
- (BOOL)respondsToSelector:(SEL)selector {
  return [super respondsToSelector:selector] ||
         [_original respondsToSelector:selector];
}
- (id)forwardingTargetForSelector:(SEL)selector {
  return _original;
}
- (void)browser:(ArcBrowser*)browser
    didCreateNewWebContents:(ArcWebContents*)contents
                   isActive:(BOOL)active {
  HostLog(@"<- browser:didCreateNewWebContents:isActive: %d", active);
  [_createdTabs addObject:contents];
}
- (void)webContents:(ArcWebContents*)webContents
    didStartProvisionalNavigation:(ArcNavigation*)navigation {
}
- (void)webContents:(ArcWebContents*)webContents
    didFailProvisionalNavigation:(ArcNavigation*)navigation
                       withError:(NSError*)error {
  [_failed addObject:navigation.url ?: @"(nil)"];
}
- (void)webContents:(ArcWebContents*)webContents
    didCommitNavigation:(ArcNavigation*)navigation {
  [_committed addObject:navigation.url ?: @"(nil)"];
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
@end

typedef void (^NativeStep)(dispatch_block_t next);

static void NativeRun(NSArray<NativeStep>* steps, NSUInteger i,
                      dispatch_block_t done) {
  if (i >= steps.count) {
    done();
    return;
  }
  steps[i](^{
    NativeRun(steps, i + 1, done);
  });
}

static NSString* HostName(void) {
  NSDictionary* info = NSBundle.mainBundle.infoDictionary;
  return info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"];
}

static NSString* RunProbe(ArcBrowserContext* context, NSString* name) {
  SEL selector = NSSelectorFromString(@"arc_aliveRunNativeWindowProbe:");
  if (![context respondsToSelector:selector]) {
    return @"missing";
  }
  return ((NSString * (*)(id, SEL, NSString*)) objc_msgSend)(context, selector,
                                                            name);
}

static NSDictionary* WindowState(ArcBrowserContext* context) {
  SEL selector = NSSelectorFromString(@"arc_aliveNativeWindowState");
  if (![context respondsToSelector:selector]) {
    return @{};
  }
  return ((NSDictionary * (*)(id, SEL)) objc_msgSend)(context, selector);
}

static NSArray<NSWindow*>* VisibleWindows(void) {
  NSMutableArray* visible = [NSMutableArray array];
  for (NSWindow* window in NSApp.windows) {
    if (window.isVisible) {
      [visible addObject:window];
    }
  }
  return visible;
}

// Samples the visible windows for `seconds` and returns the class names of
// every window that was not visible at the start.
static void WatchForNewWindows(NSTimeInterval seconds,
                               void (^done)(NSArray<NSString*>* appeared)) {
  NSArray<NSWindow*>* before = VisibleWindows();
  NSMutableOrderedSet<NSString*>* appeared = [NSMutableOrderedSet orderedSet];
  __block int remaining = (int)(seconds * 20);
  __block void (^tick)(void) = nil;
  tick = ^{
    for (NSWindow* window in VisibleWindows()) {
      if (![before containsObject:window]) {
        [appeared addObject:[NSString stringWithFormat:@"%@ \"%@\"",
                                                       NSStringFromClass(
                                                           window.class),
                                                       window.title]];
      }
    }
    if (--remaining <= 0) {
      tick = nil;
      done(appeared.array);
      return;
    }
    HostAfter(0.05, tick);
  };
  tick();
}

static NSString* const kDeepFind =
    @"function deepAll(root, sel, out) {"
    @"  out = out || [];"
    @"  root.querySelectorAll(sel).forEach(e => out.push(e));"
    @"  root.querySelectorAll('*').forEach(e => {"
    @"    if (e.shadowRoot) deepAll(e.shadowRoot, sel, out); });"
    @"  return out; }"
    @"function deep(sel) { return deepAll(document, sel)[0] || null; }"
    @"function deepText(root) {"
    @"  let t = root.innerText || root.textContent || '';"
    @"  root.querySelectorAll('*').forEach(e => {"
    @"    if (e.shadowRoot) t += ' ' + deepText(e.shadowRoot); });"
    @"  return t; }";

// Product-name mentions of Chromium, leaving the open source project's name.
static NSString* const kChromiumProductMention =
    @"/\\bChromium\\b(?! (Authors|authors|project|Project|open source|OS))/";

static NativeStep LoadStep(ArcWebContents* contents, NSString* url,
                           NSString* titlePrefix) {
  return ^(dispatch_block_t next) {
    [contents.navigationController load:[NSURL URLWithString:url]
                        initiatorOrigin:nil];
    HostWaitUntil(
        15,
        ^BOOL {
          NSString* path =
              [url substringFromIndex:[url rangeOfString:@"://"].location + 3];
          // An image document can keep reporting isLoading.
          return [contents.url.absoluteString containsString:path] &&
                 [contents.title hasPrefix:titlePrefix] &&
                 (!contents.isLoading || [path hasPrefix:@"theme/"]);
        },
        ^(BOOL loaded) {
          HostExpect(loaded, @"%@ loads (title %@)", url, contents.title);
          HostAfter(1.5, next);
        });
  };
}

static NativeStep PeoplePageStep(HostDelegate* host) {
  return ^(dispatch_block_t next) {
    NSString* script = [kDeepFind stringByAppendingString:
        @"JSON.stringify({"
        @"  promo: !!deep('settings-sync-account-control'),"
        @"  profile: !!deep('#profile-row'),"
        @"  name: (deep('#profile-name') || {}).textContent || '',"
        @"  setup: !!deep('#sync-setup'),"
        @"  google: !!deep('#google-services'),"
        @"  importRow: !!deep('#importDataDialogTrigger'),"
        @"  manage: !!deep('#manage-google-account')})"];
    HostEval(host.webContents, script, ^(NSString* result) {
      HostLog(@"people page: %@", result);
      NSDictionary* page = [NSJSONSerialization
          JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding]
                     options:0
                       error:nil];
      HostExpect([page[@"promo"] isEqual:@NO],
                 @"You and Google has no sign-in card");
      HostExpect([page[@"profile"] isEqual:@YES],
                 @"You and Google shows the profile row");
      HostExpect([page[@"setup"] isEqual:@NO] && [page[@"google"] isEqual:@NO] &&
                     [page[@"importRow"] isEqual:@NO] &&
                     [page[@"manage"] isEqual:@NO],
                 @"You and Google shows only the profile row (%@)", result);
      HostExpect(![page[@"name"] containsString:@"Chromium"],
                 @"the profile row does not name Chromium (%@)", page[@"name"]);
      next();
    });
  };
}

static NativeStep SettingsSignInStep(HostDelegate* host) {
  return ^(dispatch_block_t next) {
    WatchForNewWindows(3, ^(NSArray<NSString*>* appeared) {
      NSDictionary* state = WindowState(host.context);
      HostExpect(appeared.count == 0,
                 @"Settings' sign-in message shows no window (%@)", appeared);
      HostExpect([state[@"browsers"] intValue] == 0,
                 @"Settings' sign-in message leaves no Chromium browser (%@)",
                 state);
      HostEval(host.webContents, @"location.href", ^(NSString* href) {
        HostExpect([href hasPrefix:@"chrome://settings"],
                   @"the settings tab stays on Settings (%@)", href);
        next();
      });
    });
    HostEval(host.webContents,
             @"chrome.send('SyncSetupStartSignIn', [0]);"
             @"chrome.send('SyncSetupStartSyncingWithEmail', ['a@example.com', true]);"
             @"'sent'",
             ^(NSString* result) {
               HostLog(@"sign-in messages: %@", result);
             });
  };
}

// Host scripts run in an isolated world, so only the rendered text is checked.
static NativeStep StringsStep(HostDelegate* host, NSString* page,
                              BOOL namesHost) {
  return ^(dispatch_block_t next) {
    NSString* script = [NSString
        stringWithFormat:
            @"%@ (() => { const re = %@;"
            @"const text = deepText(document.body);"
            @"const m = text.match(/.{0,30}\\bChromium\\b.{0,30}/g) || [];"
            @"return JSON.stringify({length: text.length, "
            @"textBad: m.filter(s => re.test(s)).slice(0, 5), "
            @"hasHost: text.includes(%@)});"
            @"})()",
            kDeepFind, kChromiumProductMention,
            [NSString stringWithFormat:@"'%@'", HostName()]];
    HostEval(host.webContents, script, ^(NSString* result) {
      HostLog(@"%@ strings: %@", page, result);
      NSDictionary* found = [NSJSONSerialization
          JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding]
                     options:0
                       error:nil];
      HostExpect([found[@"textBad"] count] == 0 && [found[@"length"] intValue] > 0,
                 @"%@ names no Chromium product (%@)", page, result);
      if (namesHost) {
        HostExpect([found[@"hasHost"] isEqual:@YES],
                   @"%@ names the host app %@", page, HostName());
      }
      next();
    });
  };
}

static NativeStep AboutPageStep(HostDelegate* host) {
  return ^(dispatch_block_t next) {
    NSString* script = [kDeepFind stringByAppendingString:
        @"JSON.stringify({"
        @"  title: (deep('.product-title') || {}).textContent || '',"
        @"  logo: (deep('#productLogo') || {}).currentSrc || '',"
        @"  toolbarLogo: (deep('#product-logo') || {}).currentSrc || '',"
        @"  darkSources: deepAll(document, 'picture source').length,"
        @"  updateHidden: !deep('#updateStatusMessage') ||"
        @"      deep('#updateStatusMessage').hidden,"
        @"  updateText: (deep('#updateStatusMessage') || {}).innerText || '',"
        @"  iconHidden: !deep('.icon-container') ||"
        @"      deep('.icon-container').hidden,"
        @"  throbberHidden: !deep('#throbber') || deep('#throbber').hidden,"
        @"  versionText: deepAll(document, '.secondary')"
        @"      .map(e => e.innerText || e.textContent || '')"
        @"      .find(t => t.indexOf('Version ') === 0) || '',"
        @"  creditText: (deepAll(document, '.info-section')"
        @"      .map(e => e.innerText || e.textContent || '')"
        @"      .find(t => t.indexOf('made possible') !== -1) || '')"
        @"      .replace(/\\s+/g, ' ').trim(),"
        @"  chromiumLinks: deepAll(document, 'a')"
        @"      .filter(a => a.href === 'https://www.chromium.org/')"
        @"      .map(a => (a.innerText || a.textContent || '').trim()),"
        @"  hasChromiumAuthors: deepText(document.body)"
        @"      .indexOf('The Chromium Authors') !== -1,"
        @"  heading: document.title})"];
    HostEval(host.webContents, script, ^(NSString* result) {
      HostLog(@"about page: %@", result);
      NSDictionary* page = [NSJSONSerialization
          JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding]
                     options:0
                       error:nil];
      HostExpect([page[@"title"] containsString:HostName()],
                 @"About names the host app (%@)", page[@"title"]);
      HostExpect([page[@"logo"] hasPrefix:@"chrome://theme/current-channel-logo"] &&
                     [page[@"toolbarLogo"]
                         hasPrefix:@"chrome://theme/current-channel-logo"] &&
                     [page[@"darkSources"] intValue] == 0,
                 @"About and the toolbar draw the product logo only from "
                 @"chrome://theme (%@)",
                 result);
      HostExpect([page[@"updateHidden"] isEqual:@YES],
                 @"About hides Chromium's update status (%@)", result);
      HostExpect([page[@"iconHidden"] isEqual:@YES] &&
                     [page[@"throbberHidden"] isEqual:@YES],
                 @"About shows no update error icon or spinner (%@)", result);
      NSString* update_text = page[@"updateText"];
      HostExpect(![update_text containsString:@"error"] &&
                     ![update_text containsString:@"checking"] &&
                     ![update_text containsString:@"updat"],
                 @"About attempts no Chromium update check (%@)", update_text);
      HostExpect([page[@"versionText"] containsString:@"Version "],
                 @"About still shows the version line (%@)", page[@"versionText"]);
      NSString* expected_credit = [NSString
          stringWithFormat:@"%@ is made possible by the Chromium open source "
                           @"project and other open source software.",
                           HostName()];
      HostExpect([page[@"creditText"] isEqualToString:expected_credit],
                 @"About credits the Chromium project (%@)", page[@"creditText"]);
      NSArray* chromium_links = page[@"chromiumLinks"];
      HostExpect(chromium_links.count == 1 &&
                     [chromium_links.firstObject isEqualToString:@"Chromium"],
                 @"About links the Chromium project as Chromium (%@)",
                 chromium_links);
      HostExpect([page[@"hasChromiumAuthors"] isEqual:@YES],
                 @"About keeps the Chromium Authors copyright");
      next();
    });
  };
}

// The host's icon is a solid colour, so the logo's pixels show where it came
// from.
static NativeStep LogoStep(HostDelegate* host) {
  return ^(dispatch_block_t next) {
    NSString* script =
        @"(() => { const img = document.images[0]; if (!img) return 'none';"
        @"const c = document.createElement('canvas');"
        @"c.width = img.naturalWidth; c.height = img.naturalHeight;"
        @"const g = c.getContext('2d'); g.drawImage(img, 0, 0);"
        @"const p = g.getImageData(c.width >> 1, c.height >> 1, 1, 1).data;"
        @"return [c.width, c.height, p[0], p[1], p[2]].join(','); })()";
    HostWaitForScript(
        host.webContents, @"document.images.length && document.images[0].complete ? 'y' : 'n'",
        @"y", 10, ^(NSString* ready) {
          HostEval(host.webContents, script, ^(NSString* result) {
            HostLog(@"logo pixels: %@", result);
            NSArray* v = [result componentsSeparatedByString:@","];
            BOOL size = v.count == 5 && [v[0] intValue] == 64 && [v[1] intValue] == 64;
            BOOL colour = v.count == 5 && abs([v[2] intValue] - 30) < 25 &&
                          abs([v[3] intValue] - 160) < 25 &&
                          abs([v[4] intValue] - 220) < 25;
            HostExpect(size, @"current-channel-logo@2x is 64 px (%@)", result);
            HostExpect(colour, @"the product logo is the host app's icon (%@)",
                       result);
            next();
          });
        });
  };
}

static NativeStep VersionStep(HostDelegate* host) {
  return ^(dispatch_block_t next) {
    HostEval(host.webContents, @"document.body.innerText", ^(NSString* text) {
      NSString* copyright =
          NSBundle.mainBundle.infoDictionary[@"NSHumanReadableCopyright"];
      HostExpect([text containsString:HostName()],
                 @"the version page names the host app %@", HostName());
      HostExpect([text containsString:@"Juniper Works"] &&
                     [text containsString:copyright],
                 @"the version page names the host app's maker and copyright");
      HostExpect(![text containsString:@"Browser Company"] &&
                     ![text containsString:@"Chromium Authors"],
                 @"the version page names no other maker");
      next();
    });
  };
}

static NativeStep BlockedPageStep(HostDelegate* host,
                                  NativeWindowRecorder* recorder,
                                  NSString* url) {
  return ^(dispatch_block_t next) {
    [recorder.failed removeAllObjects];
    [recorder.committed removeAllObjects];
    [host.webContents.navigationController load:[NSURL URLWithString:url]
                                initiatorOrigin:nil];
    WatchForNewWindows(4, ^(NSArray<NSString*>* appeared) {
      HostExpect(recorder.failed.count > 0 && recorder.committed.count == 0,
                 @"%@ fails without a commit (failed %@, committed %@)", url,
                 recorder.failed, recorder.committed);
      HostExpect(appeared.count == 0, @"%@ shows no window (%@)", url,
                 appeared);
      next();
    });
  };
}

static NativeStep ProbeStep(HostDelegate* host, NativeWindowRecorder* recorder,
                            NSString* name, BOOL routesURL) {
  return ^(dispatch_block_t next) {
    NSUInteger tabsBefore = recorder.createdTabs.count;
    WatchForNewWindows(3, ^(NSArray<NSString*>* appeared) {
      HostExpect(appeared.count == 0, @"%@ shows no window (%@)", name,
                 appeared);
      HostWaitUntil(
          5,
          ^BOOL {
            return [WindowState(host.context)[@"browsers"] intValue] == 0;
          },
          ^(BOOL gone) {
            HostExpect(gone, @"%@ leaves no Chromium browser (%@)", name,
                       WindowState(host.context));
            NSArray* created = [recorder.createdTabs
                subarrayWithRange:NSMakeRange(tabsBefore,
                                              recorder.createdTabs.count -
                                                  tabsBefore)];
            if (routesURL) {
              BOOL found = NO;
              for (ArcWebContents* tab in created) {
                found = found || [tab.url.absoluteString containsString:kProbeMarker];
              }
              HostExpect(found, @"%@ opens its page as an app tab (%lu new)",
                         name, (unsigned long)created.count);
            }
            for (ArcWebContents* tab in created) {
              HostLog(@"%@ opened app tab %@", name, tab.url);
              [tab close];
            }
            next();
          });
    });
    NSString* result = RunProbe(host.context, name);
    HostExpect([result isEqualToString:@"ran"], @"probe %@ ran (%@)", name,
               result);
  };
}

static NSArray<NSString*>* SessionFilesWrittenSince(NSDate* start) {
  NSString* root = HostOption(@"host-profile-path", @"");
  NSMutableArray* files = [NSMutableArray array];
  NSDirectoryEnumerator* walk =
      [NSFileManager.defaultManager enumeratorAtPath:root];
  for (NSString* path in walk) {
    NSString* name = path.lastPathComponent;
    if ([path.stringByDeletingLastPathComponent.lastPathComponent
            isEqualToString:@"Sessions"] &&
        ([name hasPrefix:@"Session_"] || [name hasPrefix:@"Apps_"]) &&
        [walk.fileAttributes.fileModificationDate compare:start] !=
            NSOrderedAscending) {
      [files addObject:path];
    }
  }
  return files;
}

HOST_SCENARIO(native_windows) {
  NSDate* start = [NSDate dateWithTimeIntervalSinceNow:-1];
  NativeWindowRecorder* recorder = [[NativeWindowRecorder alloc] init];
  recorder.original = host;
  [host.browser setDelegate:(id<ArcBrowserDelegate>)recorder];
  [host.webContents.navigationController addObserver:recorder];
  NSImage* savedIcon = NSApp.applicationIconImage;
  NSImage* icon = [NSImage imageWithSize:NSMakeSize(256, 256)
                                 flipped:NO
                          drawingHandler:^BOOL(NSRect rect) {
                            [[NSColor colorWithSRGBRed:30 / 255.0
                                                 green:160 / 255.0
                                                  blue:220 / 255.0
                                                 alpha:1] setFill];
                            NSRectFill(rect);
                            return YES;
                          }];
  NSApp.applicationIconImage = icon;
  HostLog(@"host app name %@", HostName());
  HostExpect(![HostName() containsString:@"Arc"],
             @"the test host is not named Arc (%@)", HostName());
  ArcWebContents* contents = host.webContents;
  NSMutableArray<NativeStep>* steps = [NSMutableArray arrayWithArray:@[
    LoadStep(contents, @"chrome://settings/people", @"Settings"),
    PeoplePageStep(host),
    StringsStep(host, @"Settings", NO),
    SettingsSignInStep(host),
    LoadStep(contents, @"chrome://settings/help", @"Settings"),
    AboutPageStep(host),
    StringsStep(host, @"About", YES),
    LoadStep(contents, @"chrome://theme/current-channel-logo@2x",
             @"current-channel-logo"),
    LogoStep(host),
    LoadStep(contents, @"chrome://version", @"About Version"),
    VersionStep(host),
    StringsStep(host, @"Version", NO),
  ]];
  for (NSString* url in @[
         @"chrome://profile-picker/", @"chrome://intro/",
         @"chrome://signin-dice-web-intercept.top-chrome/",
         @"chrome://sync-confirmation/", @"chrome://history-sync-optin/",
         @"chrome://signin-error/"
       ]) {
    [steps addObject:BlockedPageStep(host, recorder, url)];
  }
  NSDictionary<NSString*, NSNumber*>* probes = @{
    @"new_window" : @NO,
    @"new_window_session_restore" : @NO,
    @"open_url_new_window" : @YES,
    @"open_url_new_popup" : @YES,
    @"singleton_tab" : @YES,
    @"settings_link" : @NO,
    @"signin_promo" : @NO,
    @"profile_picker" : @NO,
    @"session_restore" : @NO,
    @"tab_restore_window" : @NO,
    @"live_tab_context" : @NO,
    @"app_window" : @NO,
    @"raw_browser" : @YES,
  };
  for (NSString* name in [probes.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    [steps addObject:ProbeStep(host, recorder, name, probes[name].boolValue)];
  }
  [steps addObject:^(dispatch_block_t next) {
    NSDictionary* state = WindowState(host.context);
    HostLog(@"native window state %@", state);
    HostExpect([state[@"refused"] intValue] > 0,
               @"the engine took over the probes' Chromium browsers (%@)",
               state);
    HostExpect([state[@"sessionService"] isEqual:@NO],
               @"Chromium's session service is not running");
    NSArray* files = SessionFilesWrittenSince(start);
    HostExpect(files.count == 0,
               @"Chromium wrote no Session_/Apps_ files during the run (%@)",
               files);
    next();
  }];
  NativeRun(steps, 0, ^{
    [host.webContents.navigationController removeObserver:recorder];
    [host.browser setDelegate:(id<ArcBrowserDelegate>)host];
    NSApp.applicationIconImage = savedIcon;
    done();
  });
}
