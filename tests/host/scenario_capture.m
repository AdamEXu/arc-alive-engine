// Capture: captureFullPage: delivers an NSImage whose size in points is the
// document size (taller than the viewport), captureRegion:completion: one of
// the region's size. Pages come from a local python3 http.server.

#import "host.h"

static NSTask* g_captureServer;

static void CaptureEval(ArcWebContents* contents, NSString* script,
                        void (^completion)(NSString* result)) {
  [contents executeJavascript:script
                       reason:@"scenario_capture"
                   completion:^(NSString* result, BOOL success) {
                     completion(success ? result : nil);
                   }];
}

static void CaptureRegion(ArcWebContents* contents, dispatch_block_t done) {
  [contents captureRegion:CGRectMake(10, 20, 120, 60)
               completion:^(NSImage* image) {
                 HostExpect([NSThread isMainThread],
                            @"captureRegion: completion on the main thread");
                 HostExpect(image != nil && image.size.width == 120 &&
                                image.size.height == 60,
                            @"captureRegion: image is 120x60 points (%@)",
                            image ? NSStringFromSize(image.size) : @"nil");
                 [g_captureServer terminate];
                 done();
               }];
}

HOST_SCENARIO(capture) {
  int port = 19100 + (int)(NSProcessInfo.processInfo.processIdentifier % 1000);
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:@"arc-alive-wcf-cap-%d",
                                                                port]];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [@"<!doctype html><html><head><title>Capture</title></head>"
   @"<body style='margin:0'><div style='width:700px;height:2600px;"
   @"background:linear-gradient(red,blue)'></div></body></html>"
      writeToFile:[root stringByAppendingPathComponent:@"wcf_tall.html"]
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
  g_captureServer = task;
  NSURL* url = [NSURL
      URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/wcf_tall.html",
                                               port]];
  ArcWebContents* contents = host.webContents;

  HostWaitUntil(
      10, ^BOOL { return [NSData dataWithContentsOfURL:url] != nil; },
      ^(BOOL up) {
        HostExpect(up, @"local test server answers");
        [contents.navigationController load:url initiatorOrigin:nil];
        HostWaitUntil(
            15,
            ^BOOL {
              return [contents.title isEqualToString:@"Capture"] &&
                     !contents.isLoading;
            },
            ^(BOOL loaded) {
              HostExpect(loaded, @"tall page loads");
              CaptureEval(
                  contents,
                  @"JSON.stringify([document.documentElement.scrollWidth,"
                  @"document.documentElement.scrollHeight,innerHeight])",
                  ^(NSString* result) {
                    NSArray* size = [NSJSONSerialization
                        JSONObjectWithData:[result ?: @"[]"
                                               dataUsingEncoding:NSUTF8StringEncoding]
                                   options:NSJSONReadingFragmentsAllowed
                                     error:nil];
                    if ([size isKindOfClass:[NSString class]]) {
                      size = [NSJSONSerialization
                          JSONObjectWithData:[(NSString*)size
                                                 dataUsingEncoding:NSUTF8StringEncoding]
                                     options:NSJSONReadingFragmentsAllowed
                                       error:nil];
                    }
                    double width = [size isKindOfClass:[NSArray class]] && size.count == 3
                                       ? [size[0] doubleValue]
                                       : 0;
                    double height = width > 0 ? [size[1] doubleValue] : 0;
                    double viewport = width > 0 ? [size[2] doubleValue] : 0;
                    HostExpect(height > viewport && viewport > 0,
                               @"document (%.0fx%.0f) is taller than the viewport "
                               @"(%.0f)",
                               width, height, viewport);
                    [contents captureFullPage:^(NSImage* image) {
                      HostExpect([NSThread isMainThread],
                                 @"captureFullPage: completion on the main thread");
                      HostExpect(image != nil &&
                                     fabs(image.size.width - width) <= 1 &&
                                     fabs(image.size.height - height) <= 1,
                                 @"captureFullPage: image size %@ equals the "
                                 @"document size %.0fx%.0f",
                                 image ? NSStringFromSize(image.size) : @"nil",
                                 width, height);
                      NSImageRep* rep = image.representations.firstObject;
                      HostExpect(rep.pixelsHigh >= height,
                                 @"full page bitmap has at least one pixel per "
                                 @"point (%ld rows)",
                                 (long)rep.pixelsHigh);
                      CaptureRegion(contents, done);
                    }];
                  });
            });
      });
}
