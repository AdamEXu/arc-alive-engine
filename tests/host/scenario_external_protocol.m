// External protocol: a page navigating to an external scheme makes the
// engine ask the app with webContents:showExternalProtocolDialog:. The scheme
// is x-apple.systempreferences:, which System Settings handles on every macOS
// 13+ install: Chromium only prompts for schemes with a registered handler.
// The scenario only cancels, so nothing is launched. Pages come from a local
// python3 http.server.

#import "host.h"

@interface ExternalProtocolProbe : NSObject
@property(nonatomic, strong) ArcExternalProtocolDialog* dialog;
@property(nonatomic) NSInteger dialogs;
@end

@implementation ExternalProtocolProbe

- (void)webContents:(ArcWebContents*)webContents
    showExternalProtocolDialog:(ArcExternalProtocolDialog*)externalProtocolDialog {
  HostLog(@"<- showExternalProtocolDialog: program %@ origin %@",
          externalProtocolDialog.programName, externalProtocolDialog.origin);
  HostExpect([NSThread isMainThread], @"external protocol dialog on the main thread");
  self.dialog = externalProtocolDialog;
  self.dialogs++;
}

@end

static ExternalProtocolProbe* g_externalProtocolProbe;
static NSTask* g_externalProtocolServer;

HOST_SCENARIO(external_protocol) {
  int port = 19200 + (int)(NSProcessInfo.processInfo.processIdentifier % 1000);
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:@"arc-alive-wcf-ep-%d",
                                                                port]];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [@"<!doctype html><html><head><title>External</title></head><body>"
   @"<a id=l href='x-apple.systempreferences:com.apple.preference.general'>"
   @"settings</a></body></html>"
      writeToFile:[root stringByAppendingPathComponent:@"wcf_external.html"]
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", port], @"--bind",
    @"127.0.0.1", @"--directory", root
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  g_externalProtocolServer = task;
  NSURL* url = [NSURL
      URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/wcf_external.html",
                                               port]];

  ArcWebContents* contents = host.webContents;
  g_externalProtocolProbe = [[ExternalProtocolProbe alloc] init];
  ExternalProtocolProbe* probe = g_externalProtocolProbe;
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];

  HostWaitUntil(
      10, ^BOOL { return [NSData dataWithContentsOfURL:url] != nil; },
      ^(BOOL up) {
        HostExpect(up, @"local test server answers");
        [contents.navigationController load:url initiatorOrigin:nil];
        HostWaitUntil(
            15,
            ^BOOL {
              return [contents.title isEqualToString:@"External"] &&
                     !contents.isLoading;
            },
            ^(BOOL loaded) {
              HostExpect(loaded, @"page loads");
              [contents executeJavascript:@"document.getElementById('l').click()"
                                   reason:@"scenario_external_protocol"
                               completion:^(NSString* result, BOOL success){
                               }];
              HostWaitUntil(
                  15, ^BOOL { return probe.dialog != nil; },
                  ^(BOOL shown) {
                    ArcExternalProtocolDialog* dialog = probe.dialog;
                    HostExpect(shown && [dialog isKindOfClass:
                                                    [ArcExternalProtocolDialog class]],
                               @"showExternalProtocolDialog: delivered");
                    HostExpect(dialog.programName.length > 0,
                               @"programName names the handler (%@)",
                               dialog.programName);
                    HostExpect([dialog.origin containsString:@"127.0.0.1"],
                               @"origin is the initiating page (%@)", dialog.origin);
                    HostExpect(![contents consumeExternalProtocolLaunchPermission],
                               @"the page's launch used the shared anti-flood "
                               @"permission");
                    [dialog cancel];
                    [dialog close];
                    HostAfter(1.0, ^{
                      HostExpect(probe.dialogs == 1 &&
                                     [contents.title isEqualToString:@"External"],
                                 @"one dialog, page stays after cancel");
                      [contents setUIDelegate:nil];
                      [g_externalProtocolServer terminate];
                      done();
                    });
                  });
            });
      });
}
