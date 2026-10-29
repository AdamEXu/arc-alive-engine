// Owner report: clicking an <input type=file> did nothing while dropping
// files worked. The click must show the macOS open panel as a sheet of the
// tab's window, and cancelling it must reach the page as a cancel event.

#import "host.h"

static NSWindow* OpenPanelSheet(NSWindow* window) {
  NSWindow* sheet = window.attachedSheet;
  return [sheet isKindOfClass:[NSOpenPanel class]] ? sheet : nil;
}

static BOOL AnyOtherOpenPanel(NSWindow* window) {
  for (NSWindow* candidate in NSApp.windows) {
    if ([candidate isKindOfClass:[NSOpenPanel class]] && candidate.isVisible &&
        candidate.sheetParent != window) {
      return YES;
    }
  }
  return NO;
}

HOST_SCENARIO(file_chooser) {
  ArcWebContents* contents = host.webContents;
  NSWindow* window = host.window;
  NSString* page =
      @"data:text/html,<title>Upload</title>"
      @"<input id=f type=file multiple style='position:fixed;left:0;top:0;"
      @"width:100%;height:80px;margin:0'>"
      @"<script>window.events=[];f.addEventListener('cancel',()=>events.push("
      @"'cancel'));f.addEventListener('change',()=>events.push('change'));"
      @"</script>";
  [contents.navigationController
                 load:[NSURL URLWithString:[page stringByAddingPercentEncodingWithAllowedCharacters:
                                                     NSCharacterSet.URLQueryAllowedCharacterSet]]
      initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return [contents.title isEqualToString:@"Upload"] && !contents.isLoading;
      },
      ^(BOOL loaded) {
        HostExpect(loaded, @"upload page loads");
        HostAfter(1, ^{
          [window makeKeyAndOrderFront:nil];
          HostClickView(window, contents.nativeView);
          HostWaitUntil(
              10, ^BOOL { return OpenPanelSheet(window) != nil; },
              ^(BOOL shown) {
                HostExpect(shown,
                           @"clicking the file input shows an open panel as a "
                           @"sheet of the tab's window (sheet %@)",
                           window.attachedSheet);
                HostExpect(!AnyOtherOpenPanel(window),
                           @"no open panel appears on another window");
                NSWindow* sheet = OpenPanelSheet(window);
                if (sheet) {
                  NSOpenPanel* panel = (NSOpenPanel*)sheet;
                  HostExpect(panel.allowsMultipleSelection,
                             @"the panel allows several files for <input multiple>");
                  [window endSheet:sheet returnCode:NSModalResponseCancel];
                }
                HostWaitForScript(
                    contents, @"events.join(',')", @"cancel", 10,
                    ^(NSString* events) {
                      HostExpect([events isEqualToString:@"cancel"],
                                 @"cancelling the panel reaches the page as a "
                                 @"cancel event (%@)",
                                 events);
                      HostExpect(window.attachedSheet == nil,
                                 @"the panel is gone after cancelling");
                      done();
                    });
              });
        });
      });
}
