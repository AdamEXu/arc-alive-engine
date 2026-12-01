// Integration report 033: opening a .crx never crashes. A user-opened CRX
// whose tab is gone used to make Chromium create a browser window, which the
// engine refuses, and read its missing tab. Every case here must end with the
// engine running, no Chromium browser window, nothing installed and the
// install error shown as a confirm infobar on the window's active tab. The
// fixture is signed with its own key only, so, as in Chrome, every install
// stops at the missing Web Store proof.

#import <objc/message.h>

#import "host.h"

@interface CrxOpenDownloads : NSObject <ArcBrowserContextDownloadsDelegate>
@property(nonatomic, strong) NSMutableDictionary<NSString*, ArcDownloadItem*>* items;
@property(nonatomic, strong) NSMutableArray<ArcDownloadItem*>* created;
@property(nonatomic, copy) void (^onCreated)(ArcDownloadItem* item);
@end

@implementation CrxOpenDownloads
- (void)browserContext:(ArcBrowserContext*)browserContext
    downloadManagerInitializedWithItems:(NSArray*)items {
}
- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadCreated:(ArcDownloadItem*)downloadCreated {
  HostLog(@"crx_open: download created %@", downloadCreated.sourceURL);
  _items[downloadCreated.sourceURL] = downloadCreated;
  [_created addObject:downloadCreated];
  if (_onCreated) {
    void (^onCreated)(ArcDownloadItem*) = _onCreated;
    _onCreated = nil;
    onCreated(downloadCreated);
  }
}
- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadUpdated:(ArcDownloadItem*)downloadUpdated {
  _items[downloadUpdated.sourceURL] = downloadUpdated;
}
- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadRemoved:(ArcDownloadItem*)downloadRemoved {
}
- (void)browserContext:(ArcBrowserContext*)browserContext
    onDeterminingFilename:(ArcDownloadItem*)determiningFilename
          defaultFilename:(NSString*)defaultFilename
        completionTimeout:(double)completionTimeout
               completion:(void (^)(NSString*))completion {
  completion(nil);
}
@end

@interface CrxOpenInfobars : NSObject
@property(nonatomic, strong) NSMutableArray<NSString*>* messages;
@end

@implementation CrxOpenInfobars
- (void)webContents:(ArcWebContents*)webContents
    willShowConfirmInfobar:(ArcConfirmInfobar*)showConfirmInfobar {
  NSString* message = [showConfirmInfobar messageText];
  HostLog(@"crx_open: infobar \"%@\"", message);
  [_messages addObject:[message isKindOfClass:[NSString class]] ? message : @""];
  [showConfirmInfobar accept];
}
@end

typedef NS_ENUM(NSInteger, CrxOpenHow) {
  CrxOpenTypedTabStays,
  CrxOpenTypedTabCloses,
  CrxOpenTypedTabNavigatesAway,
  CrxOpenLinkTabStays,
  CrxOpenHttpTyped,
  CrxOpenStartDownload,
};

typedef struct {
  __unsafe_unretained NSString* name;
  __unsafe_unretained NSString* file;
  CrxOpenHow how;
  __unsafe_unretained NSString* message;
} CrxOpenCase;

static NSDictionary* CrxOpenWindowState(ArcBrowserContext* context) {
  SEL selector = NSSelectorFromString(@"arc_aliveNativeWindowState");
  if (![context respondsToSelector:selector]) {
    return @{};
  }
  return ((NSDictionary * (*)(id, SEL)) objc_msgSend)(context, selector);
}

static NSTask* g_crxServer;
static CrxOpenDownloads* g_crxDownloads;
static CrxOpenInfobars* g_crxInfobars;

static void RunCrxCase(HostDelegate* host, NSString* dir, NSString* extensionId,
                       int port, CrxOpenCase c, dispatch_block_t next) {
  NSString* name = c.name;
  NSString* path = [dir stringByAppendingPathComponent:c.file];
  NSURL* fileURL = [NSURL fileURLWithPath:path];
  NSString* source =
      c.how == CrxOpenLinkTabStays || c.how == CrxOpenHttpTyped
          ? [NSString stringWithFormat:@"http://127.0.0.1:%d/%@", port, c.file]
          : fileURL.absoluteString;
  NSUInteger infobarsBefore = g_crxInfobars.messages.count;
  HostLog(@"crx_open: case %@ (%@)", name, source);

  ArcWebContents* tab = nil;
  if (c.how != CrxOpenStartDownload) {
    tab = [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  }
  __block ArcWebContents* keep = tab;
  if (c.how == CrxOpenTypedTabCloses || c.how == CrxOpenTypedTabNavigatesAway) {
    g_crxDownloads.onCreated = ^(ArcDownloadItem* item) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (c.how == CrxOpenTypedTabCloses) {
          [keep close];
          keep = nil;
        } else {
          [keep.navigationController load:[NSURL URLWithString:@"about:blank"]
                          initiatorOrigin:nil];
        }
      });
    };
  }
  switch (c.how) {
    case CrxOpenTypedTabStays:
    case CrxOpenTypedTabCloses:
    case CrxOpenTypedTabNavigatesAway:
    case CrxOpenHttpTyped:
      [tab.navigationController load:[NSURL URLWithString:source]
                     initiatorOrigin:nil
                          transition:1
                      fromAddressBar:YES
                 typedWithHttpScheme:NO];
      break;
    case CrxOpenLinkTabStays: {
      NSURL* page = [NSURL
          URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/link.html", port]];
      [tab.navigationController load:page initiatorOrigin:nil];
      HostWaitForScript(tab, @"String(!!document.getElementById('crx'))", @"true", 15,
                        ^(NSString* last) {
        [tab executeJavascript:@"document.getElementById('crx').click()"
                        reason:@"scenario_crx_open"
                    completion:^(NSString* result, BOOL success){
                    }];
      });
      break;
    }
    case CrxOpenStartDownload:
      [host.context.downloads startDownload:fileURL error:nil];
      break;
  }

  if (!c.message) {
    HostAfter(5.0, ^{
      ArcDownloadItem* item = g_crxDownloads.items[source];
      HostExpect(item != nil && !item.isDone &&
                     g_crxInfobars.messages.count == infobarsBefore,
                 @"%@: the download waits for the user to keep it, no install "
                 @"(state %ld, %lu infobars)",
                 name, (long)item.currentState,
                 (unsigned long)(g_crxInfobars.messages.count - infobarsBefore));
      [item cancel:YES];
      HostAfter(1.0, ^{
        HostExpect(g_crxInfobars.messages.count == infobarsBefore &&
                       [host.context.extensions getExtensionInfo:extensionId] == nil,
                   @"%@: cancelled, nothing installed", name);
        [keep close];
        next();
      });
    });
    return;
  }
  HostWaitUntil(
      20,
      ^BOOL {
        ArcDownloadItem* item = g_crxDownloads.items[source];
        return item && item.isDone &&
               g_crxInfobars.messages.count > infobarsBefore;
      },
      ^(BOOL finished) {
        ArcDownloadItem* item = g_crxDownloads.items[source];
        HostExpect(item != nil, @"%@: the CRX is a download", name);
        HostExpect(item.isDone, @"%@: the download finishes (state %ld)", name,
                   (long)item.currentState);
        NSString* message = g_crxInfobars.messages.count > infobarsBefore
                                ? g_crxInfobars.messages[infobarsBefore]
                                : nil;
        HostExpect([message rangeOfString:c.message
                                  options:NSCaseInsensitiveSearch]
                           .location != NSNotFound,
                   @"%@: the install error is a confirm infobar on the window's "
                   @"active tab (\"%@\")",
                   name, message);
        HostAfter(1.0, ^{
          HostExpect(g_crxInfobars.messages.count == infobarsBefore + 1,
                     @"%@: one infobar (%lu)", name,
                     (unsigned long)(g_crxInfobars.messages.count - infobarsBefore));
          HostExpect([host.context.extensions getExtensionInfo:extensionId] == nil,
                     @"%@: nothing installed", name);
          [keep close];
          next();
        });
      });
}

static void RunCrxCases(HostDelegate* host, NSString* dir, NSString* extensionId,
                        int port, NSArray<NSValue*>* cases, NSUInteger index,
                        dispatch_block_t finished) {
  if (index >= cases.count) {
    finished();
    return;
  }
  CrxOpenCase c;
  [cases[index] getValue:&c];
  RunCrxCase(host, dir, extensionId, port, c, ^{
    RunCrxCases(host, dir, extensionId, port, cases, index + 1, finished);
  });
}

HOST_SCENARIO(crx_open) {
  NSString* profile = HostOption(@"host-profile-path", NSTemporaryDirectory());
  NSString* dir = [profile.stringByDeletingLastPathComponent
      stringByAppendingPathComponent:@"crx-fixture"];
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  NSTask* fixture = [[NSTask alloc] init];
  fixture.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  fixture.arguments = @[
    @"-I", [HostTestsDir() stringByAppendingPathComponent:@"crx_fixture.py"], dir
  ];
  [fixture launchAndReturnError:nil];
  [fixture waitUntilExit];
  NSString* extensionId =
      [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"valid.id"]
                                encoding:NSUTF8StringEncoding
                                   error:nil];
  HostExpect(fixture.terminationStatus == 0 && extensionId.length == 32,
             @"CRX fixture written (%@)", extensionId);
  [@"<!doctype html><title>crx</title><a id=crx href=valid.crx>crx</a>"
      writeToFile:[dir stringByAppendingPathComponent:@"link.html"]
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];

  int port = 19731;
  g_crxServer = [[NSTask alloc] init];
  g_crxServer.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  g_crxServer.currentDirectoryURL = [NSURL fileURLWithPath:dir];
  NSString* server = @"import http.server, os, sys, threading, time\n"
                     @"def watch():\n"
                     @"    while os.getppid() != 1:\n"
                     @"        time.sleep(1)\n"
                     @"    os._exit(0)\n"
                     @"threading.Thread(target=watch, daemon=True).start()\n"
                     @"h = http.server.SimpleHTTPRequestHandler\n"
                     @"h.extensions_map['.crx'] = 'application/x-chrome-extension'\n"
                     @"http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), h)"
                     @".serve_forever()\n";
  g_crxServer.arguments =
      @[ @"-I", @"-c", server, [NSString stringWithFormat:@"%d", port] ];
  g_crxServer.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  g_crxServer.standardError = [NSFileHandle fileHandleWithNullDevice];
  [g_crxServer launchAndReturnError:nil];

  g_crxDownloads = [[CrxOpenDownloads alloc] init];
  g_crxDownloads.items = [NSMutableDictionary dictionary];
  g_crxDownloads.created = [NSMutableArray array];
  [host.context.downloads setDelegate:g_crxDownloads];
  g_crxInfobars = [[CrxOpenInfobars alloc] init];
  g_crxInfobars.messages = [NSMutableArray array];
  [host.webContents setUIDelegate:(id<ArcWebContentsUIDelegate>)g_crxInfobars];
  NSDictionary* stateBefore = CrxOpenWindowState(host.context);

  NSString* selfSigned = @"Package is invalid: 'CRX_REQUIRED_PROOF_MISSING'";
  NSString* invalid = @"Package is invalid: 'CRX_HEADER_INVALID'";
  CrxOpenCase cases[] = {
      {@"file URL typed, tab closes", @"valid.crx", CrxOpenTypedTabCloses, selfSigned},
      {@"file URL typed, tab navigates away", @"valid.crx",
       CrxOpenTypedTabNavigatesAway, selfSigned},
      {@"file URL typed, tab stays", @"valid.crx", CrxOpenTypedTabStays, selfSigned},
      {@"invalid CRX typed, tab closes", @"invalid.crx", CrxOpenTypedTabCloses,
       invalid},
      {@"link on a local site, no gesture", @"valid.crx", CrxOpenLinkTabStays, nil},
      {@"local site URL typed", @"valid.crx", CrxOpenHttpTyped, selfSigned},
      {@"startDownload:", @"valid.crx", CrxOpenStartDownload, selfSigned},
  };
  NSMutableArray<NSValue*>* list = [NSMutableArray array];
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
    [list addObject:[NSValue valueWithBytes:&cases[i] objCType:@encode(CrxOpenCase)]];
  }
  NSURL* linkPage =
      [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/link.html", port]];
  HostWaitUntil(
      10, ^BOOL { return [NSData dataWithContentsOfURL:linkPage] != nil; },
      ^(BOOL up) {
        HostExpect(up, @"local test server answers");
        RunCrxCases(host, dir, extensionId, port, list, 0, ^{
          NSString* installed = [[profile stringByAppendingPathComponent:
                                              @"User Data/Default/Extensions"]
              stringByAppendingPathComponent:extensionId];
          HostExpect(![NSFileManager.defaultManager fileExistsAtPath:installed],
                     @"no Extensions/<id> folder for the CRX");
          NSDictionary* stateAfter = CrxOpenWindowState(host.context);
          HostExpect(stateBefore.count && [stateBefore[@"refused"]
                                              isEqual:stateAfter[@"refused"]],
                     @"no Chromium browser window was asked for (refused %@ -> %@)",
                     stateBefore[@"refused"], stateAfter[@"refused"]);
          for (ArcDownloadItem* item in g_crxDownloads.created) {
            [item remove];
          }
          [host.webContents setUIDelegate:nil];
          [host.context.downloads setDelegate:nil];
          [g_crxServer terminate];
          HostEval(host.webContents, @"6 * 7", ^(NSString* result) {
            HostExpect([result isEqualToString:@"42"],
                       @"the window's tab still runs script (%@)", result);
            done();
          });
        });
      });
}
