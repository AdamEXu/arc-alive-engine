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

#pragma mark - bundled_ubo coexistence

static NSString* const kUBlockLiteId = @"ddkjiahejlhfcafbddmgiahcphecmpfh";

static NSArray<NSString*>* SetupIds(void) {
  NSString* text = [NSString stringWithContentsOfFile:HostOption(@"host-bundled-ids", @"")
                                             encoding:NSUTF8StringEncoding
                                                error:nil];
  NSMutableArray<NSString*>* ids = [NSMutableArray array];
  for (NSString* line in [text componentsSeparatedByString:@"\n"]) {
    if (line.length == 32) {
      [ids addObject:line];
    }
  }
  return ids;
}

static void InstallEach(ArcBrowserContextExtensions* extensions,
                        NSArray<NSString*>* dirs, NSMutableArray<NSString*>* ids,
                        dispatch_block_t done) {
  if (dirs.count == 0) {
    done();
    return;
  }
  NSString* dir = dirs.firstObject;
  NSArray<NSString*>* rest = [dirs subarrayWithRange:NSMakeRange(1, dirs.count - 1)];
  __block NSString* installedId = nil;
  __block NSUInteger installResult = NSUIntegerMax;
  [extensions installExtensionFromUnpackedPath:dir
                                    completion:^(NSString* installed, NSUInteger result) {
                                      installedId = installed ?: @"";
                                      installResult = result;
                                    }];
  HostWaitUntil(
      20,
      ^BOOL {
        return installedId != nil;
      },
      ^(BOOL finished) {
        HostExpect(installedId.length == 32 && installResult == 0,
                   @"setup installs %@ unpacked (%@, result %lu)",
                   dir.lastPathComponent, installedId, (unsigned long)installResult);
        if (installedId.length == 32) {
          [ids addObject:installedId];
        }
        InstallEach(extensions, rest, ids, done);
      });
}

static BOOL Flag(NSString* name) {
  return [HostOption(name, @"0") isEqualToString:@"1"];
}

// Runs `script` (which settles window.arcUbo) on one of uBlock Origin's own
// pages, where vAPI.messaging talks to its background page.
static void RunInUBlock(HostDelegate* host, NSString* extensionId, NSString* script,
                        void (^done)(NSString* result)) {
  ArcWebContents* page = host.webContents;
  NSString* nonce = [NSUUID.UUID.UUIDString substringToIndex:8];
  Load(page, [NSString stringWithFormat:@"chrome-extension://%@/dashboard.html?arc=%@",
                                        extensionId, nonce]);
  HostWaitForScript(
      page,
      [NSString stringWithFormat:@"String(location.search === '?arc=%@' && "
                                 @"typeof vAPI === 'object' && !!vAPI && !!vAPI.messaging)",
                                 nonce],
      @"true", 30,
      ^(NSString* ready) {
        HostEval(page, [@"window.arcUbo = 'pending';" stringByAppendingString:script],
                 ^(NSString* started) {
                   HostWaitForScript(page, @"String(window.arcUbo !== 'pending')", @"true",
                                     60, ^(NSString* last) {
                                       HostEval(page, @"String(window.arcUbo)", done);
                                     });
                 });
      });
}

static NSString* const kUBlockSettingsScript =
    @"(async () => {"
    @"  const m = vAPI.messaging;"
    @"  await m.send('dashboard', {what: 'getLists'});"
    @"  await m.send('dashboard', {what: 'writeUserFilters',"
    @"    content: '||migrated-filter.test^\\nexample.com##.arc-alive-migrated',"
    @"    enabled: true, trusted: false});"
    @"  const wl = await m.send('dashboard', {what: 'getWhitelist'});"
    @"  await m.send('dashboard', {what: 'setWhitelist',"
    @"    whitelist: wl.whitelist.concat(['a.test']).join('\\n')});"
    @"  await m.send('dashboard', {what: 'applyFilterListSelection',"
    @"    toSelect: ['adguard-spyware-url'], merge: true});"
    @"  await m.send('dashboard', {what: 'modifyRuleset', permanent: true,"
    @"    toAdd: 'c.test d.test * block', toRemove: ''});"
    @"  await m.send('dashboard', {what: 'toggleHostnameSwitch',"
    @"    name: 'no-large-media', hostname: 'c.test', state: true, persist: true});"
    @"  await m.send('dashboard', {what: 'userSettings',"
    @"    name: 'advancedUserEnabled', value: true});"
    @"  await m.send('dashboard', {what: 'reloadAllFilters'});"
    @"  return 'done';"
    @"})().then(v => window.arcUbo = v, e => window.arcUbo = 'error ' + e);";

static NSString* const kUBlockReadScript =
    @"(async () => {"
    @"  const m = vAPI.messaging;"
    @"  let lists;"
    @"  for (let i = 0; i < 60 && !(lists && lists.available); i++) {"
    @"    if (i) await new Promise(r => setTimeout(r, 500));"
    @"    lists = await m.send('dashboard', {what: 'getLists'});"
    @"  }"
    @"  const filters = await m.send('dashboard', {what: 'readUserFilters'});"
    @"  const wl = await m.send('dashboard', {what: 'getWhitelist'});"
    @"  const rules = await m.send('dashboard', {what: 'getRules'});"
    @"  const us = await m.send('dashboard', {what: 'userSettings'});"
    @"  const list = lists.available['adguard-spyware-url'];"
    @"  return JSON.stringify({"
    @"    'custom filter': filters.content.includes('||migrated-filter.test^'),"
    @"    'trusted site': wl.whitelist.includes('a.test'),"
    @"    'filter list': !!list && list.off !== true,"
    @"    'my rule': rules.permanentRules.includes('c.test d.test * block'),"
    @"    'per-site switch': rules.permanentRules.includes('no-large-media: c.test true'),"
    @"    'dashboard setting': us.advancedUserEnabled === true});"
    @"})().then(v => window.arcUbo = v, e => window.arcUbo = 'error ' + e);";

// Each piece of the settings written by kUBlockSettingsScript, as uBlock
// Origin itself reports it.
static void ExpectUBlockSettings(HostDelegate* host, NSString* extensionId,
                                 NSString* label, dispatch_block_t next) {
  RunInUBlock(host, extensionId, kUBlockReadScript, ^(NSString* json) {
    NSDictionary* found = [NSJSONSerialization
        JSONObjectWithData:[json ?: @"" dataUsingEncoding:NSUTF8StringEncoding]
                   options:0
                     error:nil];
    HostExpect([found isKindOfClass:NSDictionary.class],
               @"%@: uBlock Origin reports its settings (%@)", label, json);
    for (NSString* name in @[ @"custom filter", @"trusted site", @"filter list",
                              @"my rule", @"per-site switch", @"dashboard setting" ]) {
      HostExpect([found[name] isEqual:@YES], @"%@: the %@ is there", label, name);
    }
    next();
  });
}

static void ConfigureUBlock(HostDelegate* host, NSString* extensionId, int attempt,
                            dispatch_block_t next) {
  RunInUBlock(host, extensionId, kUBlockSettingsScript, ^(NSString* result) {
    if (![result isEqualToString:@"done"] && attempt < 3) {
      HostLog(@"configuring uBlock Origin: %@, retrying", result);
      HostAfter(5, ^{
        ConfigureUBlock(host, extensionId, attempt + 1, next);
      });
      return;
    }
    HostExpect([result isEqualToString:@"done"],
               @"setup changes uBlock Origin's settings through its own messaging (%@)",
               result);
    HostAfter(3, ^{
      ExpectUBlockSettings(host, extensionId, @"setup", next);
    });
  });
}

// Fills a profile before any bundled copy exists (the phase runs with an empty
// bundled-extensions dir).
static void PhaseSetup(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                       dispatch_block_t done) {
  NSArray<NSString*>* dirs =
      [HostOption(@"host-bundled-setup", @"") componentsSeparatedByString:@","];
  NSMutableArray<NSString*>* ids = [NSMutableArray array];
  InstallEach(extensions, dirs, ids, ^{
    [[ids componentsJoinedByString:@"\n"] writeToFile:HostOption(@"host-bundled-ids", @"")
                                           atomically:YES
                                             encoding:NSUTF8StringEncoding
                                                error:nil];
    dispatch_block_t finish = ^{
      if (Flag(@"host-bundled-pin")) {
        [extensions setPinnedExtensionOrder:ids];
      }
      if (Flag(@"host-bundled-setup-disable")) {
        for (NSString* extensionId in ids) {
          [extensions disableExtension:extensionId];
        }
      }
      HostAfter(3, ^{
        if (Flag(@"host-bundled-pin")) {
          HostExpect([[extensions getPinnedExtensionOrder] isEqualToArray:ids],
                     @"setup pins %@ in order (%@)", ids,
                     [extensions getPinnedExtensionOrder]);
        }
        BOOL present = FindExtension(extensions, kUBlockId) != nil;
        HostExpect(present == Flag(@"host-bundled-setup-again"),
                   Flag(@"host-bundled-setup-again")
                       ? @"the bundled uBlock Origin from the earlier migration is still there"
                       : @"no bundled uBlock Origin during setup");
        done();
      });
    };
    if (Flag(@"host-bundled-configure") && ids.count > 0) {
      HostAfter(10, ^{
        ConfigureUBlock(host, ids.firstObject, 1, finish);
      });
      return;
    }
    finish();
  });
}

// The Web Store copy (the first setup id, named through
// --arc-alive-test-webstore-ublock-ids) is replaced by the bundled copy.
static void PhaseMigrate(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                         dispatch_block_t done) {
  NSArray<NSString*>* ids = SetupIds();
  NSString* old = ids.firstObject;
  BOOL expectEnabled = !Flag(@"host-bundled-expect-disabled");
  NSString* label = [HostOption(@"host-bundled-label", @"the Web Store copy")
      stringByReplacingOccurrencesOfString:@"_"
                                withString:@" "];
  WaitForUBlock(extensions, @"1.77.4", ^(ArcExtensionInfo* info) {
    HostExpect(info != nil, @"%@ is replaced by the bundled uBlock Origin", label);
    if (!info) {
      done();
      return;
    }
    HostWaitUntil(
        20,
        ^BOOL {
          return FindExtension(extensions, old) == nil;
        },
        ^(BOOL removed) {
          HostExpect(removed, @"%@ (%@) is uninstalled after the migration", label, old);
          ArcExtensionInfo* current = FindExtension(extensions, kUBlockId);
          HostExpect(current.enabled == expectEnabled,
                     @"the bundled copy is %@ (enabled %d)",
                     expectEnabled ? @"enabled" : @"disabled, as the user had it",
                     current.enabled);
          if (Flag(@"host-bundled-pin")) {
            NSMutableArray* expected = [ids mutableCopy];
            expected[0] = kUBlockId;
            HostExpect([[extensions getPinnedExtensionOrder] isEqualToArray:expected],
                       @"the bundled copy is pinned where %@ was (%@)", label,
                       [extensions getPinnedExtensionOrder]);
          }
          dispatch_block_t check = ^{
            ExpectUBlockSettings(host, kUBlockId, @"after the migration", ^{
              if (!Flag(@"host-bundled-check-blocking")) {
                done();
                return;
              }
              ArcWebContents* page = host.webContents;
              ExpectAdsWithin(page, @"b.test", YES, 90,
                              @"the migrated copy blocks the ad request on b.test", ^{
                ExpectAdsWithin(page, @"a.test", NO, 20,
                                @"the migrated trusted site a.test is not filtered", done);
              });
            });
          };
          if (current.enabled) {
            check();
            return;
          }
          [extensions enableExtension:kUBlockId];
          HostWaitUntil(
              10,
              ^BOOL {
                return FindExtension(extensions, kUBlockId).enabled;
              },
              ^(BOOL enabled) {
                HostExpect(enabled, @"the user can turn the bundled copy on");
                HostAfter(5, check);
              });
        });
  });
}

static void PhaseMigrateUpdate(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                               dispatch_block_t done) {
  WaitForUBlock(extensions, @"1.77.4.1", ^(ArcExtensionInfo* info) {
    HostExpect(info.enabled && ![g_bundled.events containsObject:
                                    [@"install:" stringByAppendingString:kUBlockId]],
               @"after the migration a newer engine updates the bundled copy in place "
               @"(1.77.4.1, enabled %d)",
               info.enabled);
    HostExpect(FindExtension(extensions, SetupIds().firstObject) == nil,
               @"the Web Store copy stays removed");
    ExpectUBlockSettings(host, kUBlockId, @"after the update", ^{
      ExpectAdsWithin(host.webContents, @"b.test", YES, 90,
                      @"after the update b.test is still blocked", done);
    });
  });
}

static void PhaseNextToDisabled(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                                dispatch_block_t done) {
  WaitForUBlock(extensions, @"1.77.4", ^(ArcExtensionInfo* info) {
    HostExpect(info.enabled,
               @"a disabled sideloaded uBlock Origin does not stop the bundled install");
    for (NSString* extensionId in SetupIds()) {
      ArcExtensionInfo* other = FindExtension(extensions, extensionId);
      HostExpect(other != nil && !other.enabled,
                 @"the disabled sideloaded copy (%@) is left installed and off", extensionId);
    }
    ExpectAdsWithin(host.webContents, @"b.test", YES, 90,
                    @"the bundled copy blocks the ad request on b.test", done);
  });
}

static void PhaseMigrateFailed(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                               dispatch_block_t done) {
  NSString* old = SetupIds().firstObject;
  HostAfter(20, ^{
    HostExpect(FindExtension(extensions, kUBlockId) == nil &&
                   ![g_bundled.events containsObject:[@"install:" stringByAppendingString:kUBlockId]],
               @"after a failed migration the bundled uBlock Origin is not added");
    ArcExtensionInfo* info = FindExtension(extensions, old);
    HostExpect(info != nil && info.enabled,
               @"after a failed migration the Web Store copy (%@) is still installed and "
               @"enabled",
               old);
    ExpectUBlockSettings(host, old, @"after a failed migration, the Web Store copy", done);
  });
}

static void PhaseMigrateAgain(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                              dispatch_block_t done) {
  HostAfter(20, ^{
    HostExpect(FindExtension(extensions, kUBlockId).enabled &&
                   ![g_bundled.events containsObject:[@"install:" stringByAppendingString:kUBlockId]],
               @"the bundled uBlock Origin stays as it is");
    for (NSString* extensionId in SetupIds()) {
      ArcExtensionInfo* info = FindExtension(extensions, extensionId);
      HostExpect(info != nil && info.enabled,
                 @"a Web Store copy added after the migration (%@) is left alone: the "
                 @"migration does not run twice",
                 extensionId);
    }
    done();
  });
}

static void PhaseSkip(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                      dispatch_block_t done) {
  BOOL expectDisabled =
      [HostOption(@"host-bundled-setup-disable", @"0") isEqualToString:@"1"];
  NSString* label = [HostOption(@"host-bundled-label", @"another uBlock Origin")
      stringByReplacingOccurrencesOfString:@"_"
                                withString:@" "];
  HostAfter(20, ^{
    HostExpect(FindExtension(extensions, kUBlockId) == nil &&
                   ![g_bundled.events containsObject:[@"install:" stringByAppendingString:kUBlockId]],
               @"the bundled uBlock Origin is not added next to %@", label);
    for (NSString* extensionId in SetupIds()) {
      ArcExtensionInfo* info = FindExtension(extensions, extensionId);
      HostExpect(info != nil && info.enabled == !expectDisabled,
                 @"%@ (%@) is still installed and %@", label, extensionId,
                 expectDisabled ? @"disabled" : @"enabled");
    }
    if (![HostOption(@"host-bundled-remove-setup", @"0") isEqualToString:@"1"]) {
      done();
      return;
    }
    for (NSString* extensionId in SetupIds()) {
      [extensions uninstallExtension:extensionId];
    }
    HostWaitUntil(
        10,
        ^BOOL {
          for (NSString* extensionId in SetupIds()) {
            if (FindExtension(extensions, extensionId)) {
              return NO;
            }
          }
          return YES;
        },
        ^(BOOL removed) {
          HostExpect(removed, @"%@ is removed", label);
          HostAfter(2, done);
        });
  });
}

static void PhaseLiteFirst(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                           dispatch_block_t done) {
  WaitForUBlock(extensions, @"1.77.4", ^(ArcExtensionInfo* info) {
    HostExpect(info.enabled,
               @"with only uBlock Origin Lite installed, the bundled uBlock "
               @"Origin is added");
    HostWaitUntil(
        10,
        ^BOOL {
          return !FindExtension(extensions, kUBlockLiteId).enabled;
        },
        ^(BOOL disabled) {
          ArcExtensionInfo* lite = FindExtension(extensions, kUBlockLiteId);
          HostExpect(lite != nil && disabled,
                     @"uBlock Origin Lite is disabled, not removed (installed %d)",
                     lite != nil);
          [extensions enableExtension:kUBlockLiteId];
          HostWaitUntil(
              10,
              ^BOOL {
                return FindExtension(extensions, kUBlockLiteId).enabled;
              },
              ^(BOOL enabled) {
                HostExpect(enabled, @"the user can turn uBlock Origin Lite back on");
                HostAfter(2, done);
              });
        });
  });
}

static void PhaseLiteUpdate(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                            dispatch_block_t done) {
  WaitForUBlock(extensions, @"1.77.4.1", ^(ArcExtensionInfo* info) {
    HostExpect(info.enabled, @"the bundled uBlock Origin updates to 1.77.4.1");
    HostAfter(5, ^{
      HostExpect(FindExtension(extensions, kUBlockLiteId).enabled,
                 @"uBlock Origin Lite, turned back on by the user, stays on "
                 @"after the engine update");
      done();
    });
  });
}

// Runs the same developerPrivate call chrome://extensions (arc://extensions)
// renders its Safety Check review panel from.
static void CheckSafetyCheck(HostDelegate* host, NSArray<NSString*>* unknownIds,
                             dispatch_block_t next) {
  ArcWebContents* page = host.webContents;
  Load(page, @"chrome://extensions/");
  HostWaitForScript(
      page, @"String(typeof chrome.developerPrivate?.getExtensionsInfo === 'function')",
      @"true", 20, ^(NSString* ready) {
        HostExpect([ready isEqualToString:@"true"],
                   @"chrome://extensions exposes developerPrivate");
        HostEval(
            page,
            @"window.arcSafety = 'pending';"
            @"chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode: false})"
            @".then(() => chrome.developerPrivate.getExtensionsInfo("
            @"{includeDisabled: true, includeTerminated: true}))"
            @".then(list => window.arcSafety = JSON.stringify(Object.fromEntries("
            @"list.map(e => [e.id, e.safetyCheckText ? e.safetyCheckText.panelString || 'flagged' : '']))),"
            @"e => window.arcSafety = 'error ' + e); 'started'",
            ^(NSString* started) {
              HostWaitForScript(
                  page, @"String(window.arcSafety !== 'pending')", @"true", 20,
                  ^(NSString* last) {
                    HostEval(page, @"String(window.arcSafety)", ^(NSString* json) {
                      NSDictionary* panels = [NSJSONSerialization
                          JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                     options:0
                                       error:nil];
                      HostExpect([panels isKindOfClass:NSDictionary.class] &&
                                     panels[kUBlockId] != nil,
                                 @"Safety Check lists the extensions (%@)", json);
                      HostExpect([panels[kUBlockId] length] == 0,
                                 @"Safety Check does not flag the bundled uBlock "
                                 @"Origin (%@)",
                                 panels[kUBlockId]);
                      for (NSString* extensionId in unknownIds) {
                        HostExpect([panels[extensionId] length] > 0,
                                   @"Safety Check still flags an unknown unpacked "
                                   @"extension %@ (%@)",
                                   extensionId, panels[extensionId]);
                      }
                      next();
                    });
                  });
            });
      });
}

static void PhaseSimilar(HostDelegate* host, ArcBrowserContextExtensions* extensions,
                         dispatch_block_t done) {
  WaitForUBlock(extensions, @"1.77.4", ^(ArcExtensionInfo* info) {
    HostExpect(info.enabled,
               @"extensions named like uBlock Origin but not it do not stop the "
               @"bundled install");
    for (NSString* extensionId in SetupIds()) {
      HostExpect(FindExtension(extensions, extensionId).enabled,
                 @"the similarly named extension %@ is left on", extensionId);
    }
    CheckSafetyCheck(host, SetupIds(), done);
  });
}

HOST_SCENARIO(bundled_ubo) {
  NSString* phaseName = HostOption(@"host-bundled-phase", @"1");
  int phase = phaseName.intValue;
  Start(host, ^(ArcBrowserContextExtensions* extensions) {
    dispatch_block_t finish = ^{
      Finish(host, done);
    };
    if ([phaseName isEqualToString:@"setup"]) {
      PhaseSetup(host, extensions, finish);
      return;
    }
    if ([phaseName isEqualToString:@"skip"]) {
      PhaseSkip(host, extensions, finish);
      return;
    }
    if ([phaseName isEqualToString:@"lite1"]) {
      PhaseLiteFirst(host, extensions, finish);
      return;
    }
    if ([phaseName isEqualToString:@"lite2"]) {
      PhaseLiteUpdate(host, extensions, finish);
      return;
    }
    if ([phaseName isEqualToString:@"migrate"]) {
      PhaseMigrate(host, extensions, finish);
      return;
    }
    if ([phaseName isEqualToString:@"migrate-failed"]) {
      PhaseMigrateFailed(host, extensions, finish);
      return;
    }
    if ([phaseName isEqualToString:@"migrate-update"]) {
      PhaseMigrateUpdate(host, extensions, finish);
      return;
    }
    if ([phaseName isEqualToString:@"next-to-disabled"]) {
      PhaseNextToDisabled(host, extensions, finish);
      return;
    }
    if ([phaseName isEqualToString:@"migrate-again"]) {
      PhaseMigrateAgain(host, extensions, finish);
      return;
    }
    if ([phaseName isEqualToString:@"similar"]) {
      PhaseSimilar(host, extensions, finish);
      return;
    }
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
