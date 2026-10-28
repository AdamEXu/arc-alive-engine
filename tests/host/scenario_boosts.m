// boosts: ArcBrowserContextEffects applies stylesheets, scripts, colour
// filters, colour schemes and zoom per host pattern to matching pages only,
// including pages loaded later, and removes them live; the tab's own
// applyColorFilter: / applyColorScheme:; the Boost IDE bridge between a page
// under --custom-boost-ide and ArcWebContentsBoostIDEDelegate
// (spec-questions.md Q145, Q146). Pages come from a local python3 http.server
// on the port run.sh passes in --custom-boost-ide.

#import "host.h"

static NSTask* g_boostServer;

@interface BoostIDEProbe : NSObject <ArcWebContentsBoostIDEDelegate>
@property(nonatomic) NSInteger opened;
@property(nonatomic) NSInteger closing;
@property(nonatomic, copy) NSString* command;
@property(nonatomic, copy) NSString* json;
@end

@implementation BoostIDEProbe
- (void)boostIDEDidOpen:(ArcWebContentsBoostIDE*)boostIDE {
  HostLog(@"<- boostIDEDidOpen:");
  self.opened++;
}
- (void)boostIDEWillClose:(ArcWebContentsBoostIDE*)boostIDE {
  HostLog(@"<- boostIDEWillClose:");
  self.closing++;
}
- (void)boostIDE:(ArcWebContentsBoostIDE*)boostIDE
    didRequestExecuteCommand:(NSString*)command
                  jsonString:(NSString*)json {
  HostLog(@"<- boostIDE:didRequestExecuteCommand: %@ %@", command, json);
  self.command = command;
  self.json = json;
}
@end

static BoostIDEProbe* g_ideProbe;

static NSString* const kState =
    @"JSON.stringify({color: getComputedStyle(document.getElementById('t'))"
    @".color, boost: document.documentElement.dataset.boost || '',"
    @" isolated: typeof window.boostIsolated, dark: matchMedia("
    @"'(prefers-color-scheme: dark)').matches, filter: getComputedStyle("
    @"document.documentElement).filter})";

static void WriteBoostPages(NSString* root) {
  NSDictionary<NSString*, NSString*>* pages = @{
    @"boost.html" :
        @"<!doctype html><title>Boost</title><p id=t>text</p>",
    @"boost_ide.html" :
        @"<!doctype html><title>Boost IDE</title><script>"
        @"window.received = [];"
        @"addEventListener('arcboostide', e => received.push(e.detail));"
        @"(function send() {"
        @"  if (typeof arcBoostIDEExecuteCommand !== 'function') {"
        @"    setTimeout(send, 100); return; }"
        @"  arcBoostIDEExecuteCommand(JSON.stringify("
        @"      {command: 'ping', json: '{\"a\":1}'}));"
        @"})();</script>",
  };
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  for (NSString* name in pages) {
    [pages[name] writeToFile:[root stringByAppendingPathComponent:name]
                  atomically:YES
                    encoding:NSUTF8StringEncoding
                       error:nil];
  }
}

static NSDictionary* ParseState(NSString* json) {
  id value = json ? [NSJSONSerialization
                        JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                   options:0
                                     error:nil]
                  : nil;
  return [value isKindOfClass:[NSDictionary class]] ? value : @{};
}

static void BoostLoad(ArcWebContents* contents, NSString* url, NSString* title,
                      void (^done)(BOOL)) {
  [contents.navigationController load:[NSURL URLWithString:url]
                      initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return [contents.title isEqualToString:title] && !contents.isLoading &&
               [contents.url.absoluteString isEqualToString:url];
      },
      done);
}

static void BoostState(ArcWebContents* contents, void (^done)(NSDictionary*)) {
  HostAfter(0.5, ^{
    HostEval(contents, kState, ^(NSString* json) {
      HostLog(@"page state %@ zoom %.2f", json, contents.zoomFactor);
      done(ParseState(json));
    });
  });
}

static float* HueMatrix(float hueOffset, float out[20]) {
  for (int i = 0; i < 20; ++i) {
    out[i] = (i % 6 == 0) ? 1 : 0;
  }
  out[4] = hueOffset;
  return out;
}

static void CheckBoostIDE(ArcWebContents* contents, int port,
                          dispatch_block_t next) {
  g_ideProbe = [[BoostIDEProbe alloc] init];
  [contents.boostIDE setDelegate:g_ideProbe];
  NSString* ide =
      [NSString stringWithFormat:@"http://127.0.0.1:%d/boost_ide.html", port];
  BoostLoad(contents, ide, @"Boost IDE", ^(BOOL loaded) {
    HostExpect(loaded, @"Boost IDE page loads");
    HostWaitUntil(
        10, ^BOOL { return g_ideProbe.command != nil; },
        ^(BOOL requested) {
          HostExpect(g_ideProbe.opened == 1, @"boostIDEDidOpen: once (%ld)",
                     (long)g_ideProbe.opened);
          HostExpect([g_ideProbe.command isEqualToString:@"ping"] &&
                         [g_ideProbe.json isEqualToString:@"{\"a\":1}"],
                     @"the page's command reaches the delegate (%@ %@)",
                     g_ideProbe.command, g_ideProbe.json);
          [contents.boostIDE sendResponse:@"ping" jsonString:@"{\"ok\":true}"];
          [contents.boostIDE sendErrorResponse:@"ping" jsonString:@"{}"];
          [contents.boostIDE sendEvent:@"saved" jsonString:@"[1]"];
          HostWaitForScript(
              contents,
              @"received.map(d => d.type + ':' + d.name + ':' + d.json)"
              @".join('|')",
              @"response:ping:{\"ok\":true}|error:ping:{}|event:saved:[1]", 5,
              ^(NSString* received) {
                HostExpect([received isEqualToString:
                                         @"response:ping:{\"ok\":true}|"
                                         @"error:ping:{}|event:saved:[1]"],
                           @"responses, errors and events reach the page in "
                           @"order (%@)",
                           received);
                NSString* other = [NSString
                    stringWithFormat:@"http://127.0.0.1:%d/boost.html", port];
                BoostLoad(contents, other, @"Boost", ^(BOOL left) {
                  HostExpect(g_ideProbe.closing == 1,
                             @"leaving the IDE page sends boostIDEWillClose: "
                             @"(%ld)",
                             (long)g_ideProbe.closing);
                  [contents.boostIDE setDelegate:nil];
                  next();
                });
              });
        });
  });
}

static void CheckTabEffects(ArcWebContents* contents, NSString* other,
                            NSDictionary* baseline, dispatch_block_t next) {
  BoostLoad(contents, other, @"Boost", ^(BOOL loaded) {
    float m[20];
    [contents applyColorFilter:[[ArcHSLAMatrix alloc]
                                   initWithMatrix:HueMatrix(0.25f, m)]];
    [contents applyColorScheme:[baseline[@"dark"] boolValue] ? 1 : 2];
    BoostState(contents, ^(NSDictionary* applied) {
      HostExpect([applied[@"filter"] containsString:@"url("],
                 @"applyColorFilter: filters the page (%@)", applied[@"filter"]);
      HostExpect([applied[@"dark"] boolValue] != [baseline[@"dark"] boolValue],
                 @"applyColorScheme: flips prefers-color-scheme");
      [contents removeColorFilter];
      [contents removeColorScheme];
      BoostState(contents, ^(NSDictionary* removed) {
        HostExpect([removed[@"filter"] isEqualToString:@"none"],
                   @"removeColorFilter removes it (%@)", removed[@"filter"]);
        HostExpect([removed[@"dark"] boolValue] == [baseline[@"dark"] boolValue],
                   @"removeColorScheme restores the system scheme");
        next();
      });
    });
  });
}

HOST_SCENARIO(boosts) {
  ArcWebContents* contents = host.webContents;
  ArcBrowserContextEffects* effects = host.context.effects;
  int port = [HostOption(@"host-boost-port", @"19791") intValue];
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString
                                         stringWithFormat:@"arc-alive-boosts-%d",
                                                          port]];
  WriteBoostPages(root);
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", port], @"--bind",
    @"127.0.0.1", @"--directory", root
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  g_boostServer = task;
  dispatch_block_t finish = ^{
    [g_boostServer terminate];
    done();
  };
  NSString* boosted =
      [NSString stringWithFormat:@"http://127.0.0.1:%d/boost.html", port];
  NSString* other =
      [NSString stringWithFormat:@"http://localhost:%d/boost.html", port];
  HostWaitUntil(
      10,
      ^BOOL {
        return [NSData dataWithContentsOfURL:[NSURL URLWithString:boosted]] != nil;
      },
      ^(BOOL up) {
        HostExpect(up, @"local test server answers");
        BoostLoad(contents, other, @"Boost", ^(BOOL baseLoaded) {
          BoostState(contents, ^(NSDictionary* baseline) {
            HostExpect(baseLoaded && [baseline[@"filter"] isEqualToString:@"none"],
                       @"baseline page loads unfiltered");
            float m[20];
            NSString* only = HostOption(@"host-boost-only", @"");
            BOOL (^want)(NSString*) = ^BOOL(NSString* name) {
              return !only.length || [only isEqualToString:name];
            };
            if (want(@"css"))
            [effects registerStylesheet:@"#t { color: rgb(1, 2, 3) !important }"
                         withIdentifier:@"boost-css"
                         forHostPattern:@"127.0.0.1"];
            if (want(@"js"))
            [effects registerScript:@"document.documentElement.dataset.boost ="
                                    @" 'ran'; window.boostIsolated = 1;"
                     withIdentifier:@"boost-js"
                     forHostPattern:@"127.0.0.1"];
            if (want(@"filter"))
            [effects registerColorFilter:HueMatrix(0.5f, m)
                          forHostPattern:@"127.0.0.1"];
            if (want(@"scheme"))
            [effects registerColorScheme:[baseline[@"dark"] boolValue] ? 1 : 2
                          forHostPattern:@"127.0.0.1"];
            if (want(@"zoom"))
            [effects registerZoomFactor:1.5f forHostPattern:@"127.0.0.1"];
            BoostState(contents, ^(NSDictionary* unmatched) {
              HostExpect(![unmatched[@"color"] isEqualToString:@"rgb(1, 2, 3)"] &&
                             [unmatched[@"filter"] isEqualToString:@"none"],
                         @"effects for 127.0.0.1 leave localhost alone");
              BoostLoad(contents, boosted, @"Boost", ^(BOOL loaded) {
                BoostState(contents, ^(NSDictionary* applied) {
                  HostExpect([applied[@"color"] isEqualToString:@"rgb(1, 2, 3)"],
                             @"registered stylesheet applies (%@)",
                             applied[@"color"]);
                  HostExpect([applied[@"boost"] isEqualToString:@"ran"],
                             @"registered script ran on the page");
                  HostExpect([applied[@"isolated"] isEqualToString:@"undefined"],
                             @"the script runs in its own world (%@)",
                             applied[@"isolated"]);
                  HostExpect([applied[@"filter"] containsString:@"url("],
                             @"registered colour filter applies (%@)",
                             applied[@"filter"]);
                  HostExpect([applied[@"dark"] boolValue] !=
                                 [baseline[@"dark"] boolValue],
                             @"registered colour scheme applies");
                  HostExpect(fabsf(contents.zoomFactor - 1.5f) < 0.01f,
                             @"registered zoom factor applies (%.2f)",
                             contents.zoomFactor);
                  [effects unregisterStylesheet:@"boost-css"];
                  [effects unregisterColorFilter:@"127.0.0.1"];
                  [effects unregisterColorScheme:@"127.0.0.1"];
                  [effects unregisterZoomFactor:@"127.0.0.1"];
                  [effects unregisterScript:@"boost-js"];
                  BoostState(contents, ^(NSDictionary* removed) {
                    HostExpect(![removed[@"color"] isEqualToString:@"rgb(1, 2, 3)"] &&
                                   [removed[@"filter"] isEqualToString:@"none"] &&
                                   [removed[@"dark"] boolValue] ==
                                       [baseline[@"dark"] boolValue],
                               @"unregistering removes the effects live");
                    HostExpect(fabsf(contents.zoomFactor - 1.0f) < 0.01f,
                               @"unregistering the zoom factor restores 1.0 "
                               @"(%.2f)",
                               contents.zoomFactor);
                    [contents.navigationController reload];
                    HostAfter(1.5, ^{
                      BoostState(contents, ^(NSDictionary* reloaded) {
                        HostExpect([reloaded[@"boost"] isEqualToString:@""],
                                   @"an unregistered script no longer runs");
                        CheckTabEffects(contents, other, baseline, ^{
                          CheckBoostIDE(contents, port, finish);
                        });
                      });
                    });
                  });
                });
              });
            });
          });
        });
      });
}
