// Manifest V2 extensions (mv2) and the bundled uBlock Origin (bundled_ubo,
// driven across simulated engine updates by run_bundled.sh).

#import "host.h"

static NSString* const kUBlockId = @"lgcmfmbjfpdmlpamhngpdpbdakjgmibd";

// Answers the popup and extension calls it records and forwards every other
// delegate call to the host.
@interface BundledRecorder : NSObject
@property(nonatomic, weak) id hostDelegate;
@property(nonatomic, strong) NSView* hostView;
@property(nonatomic, strong) NSMutableArray<NSString*>* events;
@property(nonatomic, strong) NSMutableArray<NSString*>* manifestErrors;
@property(nonatomic, strong) ArcWebContents* popupContents;
@end

@implementation BundledRecorder

- (instancetype)init {
  if ((self = [super init])) {
    _events = [NSMutableArray array];
    _manifestErrors = [NSMutableArray array];
  }
  return self;
}

- (BOOL)respondsToSelector:(SEL)selector {
  return [super respondsToSelector:selector] ||
         [_hostDelegate respondsToSelector:selector];
}

- (id)forwardingTargetForSelector:(SEL)selector {
  return [_hostDelegate respondsToSelector:selector] ? _hostDelegate : nil;
}

- (void)browserContext:(ArcBrowserContext*)browserContext
    didInstallExtension:(NSString*)installExtension {
  [_events addObject:[@"install:" stringByAppendingString:installExtension]];
}
- (void)browserContext:(ArcBrowserContext*)browserContext
    didUninstallExtension:(NSString*)uninstallExtension {
  [_events addObject:[@"uninstall:" stringByAppendingString:uninstallExtension]];
}
- (void)browserContext:(ArcBrowserContext*)browserContext
               didFail:(NSString*)fail
     withManifestError:(NSString*)manifestError {
  HostLog(@"<- manifest error %@: %@", fail, manifestError);
  [_manifestErrors addObject:[NSString stringWithFormat:@"%@: %@", fail,
                                                        manifestError]];
}
- (void)browserContext:(ArcBrowserContext*)browserContext
               didFail:(NSString*)fail
      withRuntimeError:(ArcExtensionRuntimeError*)runtimeError {
  HostLog(@"<- runtime error %@: %@", fail, runtimeError.message);
}

- (void)browser:(ArcBrowser*)browser
    didOpenExtensionPopup:(NSString*)openExtensionPopup
              webContents:(ArcWebContents*)webContents {
  HostLog(@"<- didOpenExtensionPopup: %@", openExtensionPopup);
  _popupContents = webContents;
  NSView* view = webContents.nativeView;
  view.frame = NSMakeRect(0, 0, 360, 480);
  [_hostView addSubview:view];
}
- (void)browser:(ArcBrowser*)browser
    didResizeExtensionPopup:(NSString*)resizeExtensionPopup
                       size:(CGSize)size {
  [_popupContents.nativeView setFrameSize:NSSizeFromCGSize(size)];
}
- (void)browser:(ArcBrowser*)browser
    didCloseExtensionPopup:(NSString*)closeExtensionPopup {
  HostLog(@"<- didCloseExtensionPopup: %@", closeExtensionPopup);
  [_popupContents.nativeView removeFromSuperview];
  _popupContents = nil;
}

@end

static BundledRecorder* g_bundled;

static ArcExtensionInfo* FindExtension(ArcBrowserContextExtensions* extensions,
                                       NSString* extensionId) {
  for (ArcExtensionInfo* info in [extensions listExtensions]) {
    if ([info.id isEqualToString:extensionId]) {
      return info;
    }
  }
  return nil;
}

static void Load(ArcWebContents* contents, NSString* url) {
  [contents.navigationController load:[NSURL URLWithString:url]
                      initiatorOrigin:nil];
}

static void Start(HostDelegate* host, void (^ready)(ArcBrowserContextExtensions*)) {
  g_bundled = [[BundledRecorder alloc] init];
  g_bundled.hostView = host.window.contentView;
  g_bundled.hostDelegate = host;
  [host.browser setDelegate:(id<ArcBrowserDelegate>)g_bundled];
  ArcBrowserContextExtensions* extensions = host.context.extensions;
  [extensions setDelegate:(id<ArcBrowserContextExtensionsDelegate>)g_bundled];
  HostWaitUntil(
      20,
      ^BOOL {
        return extensions.isExtensionSystemReady;
      },
      ^(BOOL isReady) {
        HostExpect(isReady, @"extension system ready");
        ready(extensions);
      });
}

static void Finish(HostDelegate* host, dispatch_block_t done) {
  [host.browser setDelegate:(id<ArcBrowserDelegate>)host];
  [host.context.extensions setDelegate:nil];
  done();
}

#pragma mark - mv2

// A page fetch of `path` on example.com: "loaded <final path>" or "blocked".
static void FetchFromPage(ArcWebContents* contents, NSString* path,
                          void (^done)(NSString* result)) {
  NSString* key = [NSString stringWithFormat:@"mv2_%u", arc4random()];
  HostEval(contents,
           [NSString stringWithFormat:
                         @"window.%@ = 'pending';"
                         @"fetch('%@', {cache: 'no-store'}).then("
                         @"  r => window.%@ = 'loaded ' + new URL(r.url).pathname"
                         @"    + new URL(r.url).search,"
                         @"  () => window.%@ = 'blocked'); 'started'",
                         key, path, key, key],
           ^(NSString* started) {
             HostWaitForScript(
                 contents,
                 [NSString stringWithFormat:@"String(window.%@ !== 'pending')", key],
                 @"true", 15, ^(NSString* last) {
                   HostEval(contents,
                            [NSString stringWithFormat:@"String(window.%@)", key],
                            done);
                 });
           });
}

HOST_SCENARIO(mv2) {
  Start(host, ^(ArcBrowserContextExtensions* extensions) {
    NSString* dir = [HostTestsDir() stringByAppendingPathComponent:@"mv2ext"];
    __block NSString* extensionId = nil;
    __block NSUInteger installResult = NSUIntegerMax;
    [extensions installExtensionFromUnpackedPath:dir
                                      completion:^(NSString* installed,
                                                   NSUInteger result) {
                                        extensionId = installed ?: @"";
                                        installResult = result;
                                      }];
    HostWaitUntil(
        15,
        ^BOOL {
          return extensionId != nil;
        },
        ^(BOOL installed) {
          HostExpect(installed && installResult == 0 && extensionId.length == 32,
                     @"MV2 extension installs (%@, result %lu)", extensionId,
                     (unsigned long)installResult);
          if (!extensionId.length) {
            Finish(host, done);
            return;
          }
          ArcExtensionInfo* info = [extensions getExtensionInfo:extensionId];
          HostExpect(info.enabled && info.hasAction &&
                         [info.permissions containsObject:@"webRequestBlocking"],
                     @"MV2 extension enabled with its browser action and "
                     @"webRequestBlocking (%@)",
                     info.permissions);
          HostWaitUntil(
              10,
              ^BOOL {
                return [extensions runJSInExtensionBackgroundPage:extensionId
                                                          js_code:@"0"];
              },
              ^(BOOL running) {
                HostExpect(running, @"MV2 persistent background page runs");
                ArcWebContents* page = host.webContents;
                Load(page, @"https://example.com/?mv2");
                HostWaitForScript(
                    page, @"String(location.search === '?mv2' && document.readyState)",
                    @"complete", 15, ^(NSString* loaded) {
                      FetchFromPage(page, @"/arc-alive-mv2-blocked", ^(NSString* blocked) {
                        HostExpect([blocked isEqualToString:@"blocked"],
                                   @"blocking webRequest cancels a request (%@)",
                                   blocked);
                        FetchFromPage(page, @"/arc-alive-mv2-redirect", ^(NSString* redirected) {
                          HostExpect([redirected isEqualToString:
                                                     @"loaded /?mv2-redirected"],
                                     @"blocking webRequest redirects a request (%@)",
                                     redirected);
                          FetchFromPage(page, @"/?mv2-allowed", ^(NSString* allowed) {
                            HostExpect([allowed isEqualToString:@"loaded /?mv2-allowed"],
                                       @"other requests pass (%@)", allowed);
                            HostExpect(g_bundled.manifestErrors.count == 0,
                                       @"no manifest warning or error for the MV2 "
                                       @"extension (%@)",
                                       g_bundled.manifestErrors);
                            [extensions uninstallExtension:extensionId];
                            Finish(host, done);
                          });
                        });
                      });
                    });
              });
        });
  });
}

#pragma mark - bundled_ubo

static NSString* AdURL(NSString* pageHost, NSString* nonce) {
  return [NSString stringWithFormat:@"http://%@:%@/page.html?n=%@", pageHost,
                                    HostOption(@"host-ad-port", @"19801"), nonce];
}

// Loads the ad page on `pageHost` and reports whether its ad and control
// images reached the server.
static void LoadAdPage(ArcWebContents* contents, NSString* pageHost,
                       void (^done)(BOOL ad, BOOL control)) {
  NSString* nonce = [NSUUID.UUID.UUIDString substringToIndex:8];
  Load(contents, AdURL(pageHost, nonce));
  HostWaitForScript(
      contents,
      [NSString stringWithFormat:@"String(window.arcNonce === '%@' && "
                                 @"window.arcDone === true)",
                                 nonce],
      @"true", 15, ^(NSString* last) {
        NSString* log = [NSString
            stringWithContentsOfFile:HostOption(@"host-ad-log", @"")
                            encoding:NSUTF8StringEncoding
                               error:nil];
        NSString* ad = [@"ib.adnxs.com /arc-alive-ad.gif?n=" stringByAppendingString:nonce];
        NSString* control =
            [@"cdn.arcalive.test /arc-alive-ok.gif?n=" stringByAppendingString:nonce];
        done([log containsString:ad], [log containsString:control]);
      });
}

static void ExpectAds(ArcWebContents* contents, NSString* pageHost,
                      BOOL blocked, NSDate* deadline, NSString* label,
                      dispatch_block_t next) {
  LoadAdPage(contents, pageHost, ^(BOOL ad, BOOL control) {
    if (control && ad != blocked) {
      HostExpect(YES, @"%@", label);
      next();
      return;
    }
    if (deadline.timeIntervalSinceNow > 0) {
      HostAfter(2, ^{
        ExpectAds(contents, pageHost, blocked, deadline, label, next);
      });
      return;
    }
    HostExpect(NO, @"%@ (ad request seen %d, control seen %d)", label, ad, control);
    next();
  });
}

static void ExpectAdsWithin(ArcWebContents* contents, NSString* pageHost,
                            BOOL blocked, NSTimeInterval timeout,
                            NSString* label, dispatch_block_t next) {
  ExpectAds(contents, pageHost, blocked,
            [NSDate dateWithTimeIntervalSinceNow:timeout], label, next);
}

static void WaitForUBlock(ArcBrowserContextExtensions* extensions,
                          NSString* version,
                          void (^done)(ArcExtensionInfo* info)) {
  HostWaitUntil(
      90,
      ^BOOL {
        return [FindExtension(extensions, kUBlockId).version isEqualToString:version];
      },
      ^(BOOL found) {
        done(FindExtension(extensions, kUBlockId));
      });
}

static void TrustSiteFromPopup(HostDelegate* host, dispatch_block_t next) {
  [host.browser executeExtensionAction:kUBlockId];
  HostWaitUntil(
      10,
      ^BOOL {
        return g_bundled.popupContents != nil;
      },
      ^(BOOL shown) {
        ArcWebContents* popup = g_bundled.popupContents;
        HostExpect(shown, @"the toolbar action opens uBlock Origin's popup");
        if (!popup) {
          next();
          return;
        }
        HostWaitForScript(
            popup,
            @"String(!document.body.classList.contains('loading') && "
            @"document.getElementById('hostname').textContent.includes('a.test'))",
            @"true", 15, ^(NSString* named) {
              HostExpect([named isEqualToString:@"true"],
                         @"the popup shows the current site, a.test");
              HostEval(
                  popup,
                  @"const was = document.body.classList.contains('off');"
                  @"document.getElementById('switch').click();"
                  @"String(!was && document.body.classList.contains('off'))",
                  ^(NSString* toggled) {
                    HostExpect([toggled isEqualToString:@"true"],
                               @"the popup's power switch turns uBlock Origin off "
                               @"for a.test");
                    HostAfter(1, next);
                  });
            });
      });
}

static void CheckDashboard(ArcWebContents* contents, dispatch_block_t next) {
  Load(contents, [NSString stringWithFormat:@"chrome-extension://%@/dashboard.html",
                                            kUBlockId]);
  HostWaitForScript(
      contents,
      @"(() => { const f = document.getElementById('iframe');"
      @" const d = f && f.contentDocument;"
      @" return String(!!d && d.querySelectorAll('[data-setting-name]').length > 5); })()",
      @"true", 20, ^(NSString* settings) {
        HostExpect([settings isEqualToString:@"true"],
                   @"the dashboard opens on its settings pane");
        Load(contents, [NSString stringWithFormat:
                                     @"chrome-extension://%@/whitelist.html",
                                     kUBlockId]);
        HostWaitForScript(contents,
                          @"String(document.body.innerText.includes('a.test'))",
                          @"true", 20, ^(NSString* listed) {
                            HostExpect([listed isEqualToString:@"true"],
                                       @"the trusted-sites pane lists a.test");
                            next();
                          });
      });
}

static void Phase1(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                   dispatch_block_t done) {
  WaitForUBlock(extensions, @"1.77.4", ^(ArcExtensionInfo* info) {
    HostExpect(info != nil, @"bundled uBlock Origin 1.77.4 installs on a fresh "
                            @"profile as %@",
               kUBlockId);
    if (!info) {
      done();
      return;
    }
    HostExpect(info.enabled && info.hasAction && !info.fromWebstore &&
                   [info.name isEqualToString:@"uBlock Origin"] &&
                   [info.permissions containsObject:@"webRequestBlocking"],
               @"uBlock Origin is enabled with its toolbar action (%@)",
               info.permissions);
    HostExpect([[extensions getPinnedExtensionOrder] containsObject:kUBlockId],
               @"uBlock Origin is pinned on first install (%@)",
               [extensions getPinnedExtensionOrder]);
    ArcWebContents* page = host.webContents;
    ExpectAdsWithin(page, @"b.test", YES, 90, @"uBlock Origin blocks the ad request on b.test", ^{
      ExpectAdsWithin(page, @"a.test", YES, 20, @"uBlock Origin blocks the ad request on a.test", ^{
        TrustSiteFromPopup(host, ^{
          ExpectAdsWithin(page, @"a.test", NO, 20,
                          @"with a.test trusted, its ad request goes through", ^{
            ExpectAdsWithin(page, @"b.test", YES, 20, @"b.test is still blocked", ^{
              CheckDashboard(page, done);
            });
          });
        });
      });
    });
  });
}

static void Phase2(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                   dispatch_block_t done) {
  WaitForUBlock(extensions, @"1.77.4.1", ^(ArcExtensionInfo* info) {
    HostExpect(info.enabled,
               @"a newer bundled uBlock Origin (1.77.4.1) updates it in place, "
               @"enabled");
    HostExpect(![g_bundled.events containsObject:[@"install:" stringByAppendingString:kUBlockId]],
               @"the update is not a new install");
    ArcWebContents* page = host.webContents;
    ExpectAdsWithin(page, @"b.test", YES, 90, @"after the update b.test is still blocked", ^{
      ExpectAdsWithin(page, @"a.test", NO, 20,
                      @"after the update a.test is still trusted (settings kept)", ^{
        [extensions disableExtension:kUBlockId];
        HostWaitUntil(
            10,
            ^BOOL {
              return !FindExtension(extensions, kUBlockId).enabled;
            },
            ^(BOOL disabled) {
              HostExpect(disabled, @"disableExtension: disables uBlock Origin");
              HostAfter(2, done);
            });
      });
    });
  });
}

static void Phase3(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                   dispatch_block_t done) {
  WaitForUBlock(extensions, @"1.77.4.2", ^(ArcExtensionInfo* info) {
    HostExpect(info != nil && !info.enabled,
               @"after the next engine update uBlock Origin is updated (1.77.4.2) "
               @"and still disabled (enabled %d)",
               info.enabled);
    ExpectAdsWithin(host.webContents, @"b.test", NO, 20,
                    @"while disabled it blocks nothing", ^{
      [extensions uninstallExtension:kUBlockId];
      HostWaitUntil(
          10,
          ^BOOL {
            return FindExtension(extensions, kUBlockId) == nil;
          },
          ^(BOOL removed) {
            HostExpect(removed, @"uninstallExtension: removes uBlock Origin");
            HostAfter(2, done);
          });
    });
  });
}

static void Phase4(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                   dispatch_block_t done) {
  HostAfter(20, ^{
    HostExpect(FindExtension(extensions, kUBlockId) == nil &&
                   ![g_bundled.events containsObject:[@"install:" stringByAppendingString:kUBlockId]],
               @"a removed uBlock Origin is not reinstalled by a newer engine "
               @"(1.77.4.3)");
    ExpectAdsWithin(host.webContents, @"b.test", NO, 20,
                    @"with uBlock Origin removed nothing is blocked", done);
  });
}

HOST_SCENARIO(bundled_ubo) {
  int phase = HostOption(@"host-bundled-phase", @"1").intValue;
  Start(host, ^(ArcBrowserContextExtensions* extensions) {
    dispatch_block_t finish = ^{
      Finish(host, done);
    };
    switch (phase) {
      case 1:
        Phase1(host, extensions, finish);
        break;
      case 2:
        Phase2(host, extensions, finish);
        break;
      case 3:
        Phase3(host, extensions, finish);
        break;
      default:
        Phase4(host, extensions, finish);
        break;
    }
  });
}
