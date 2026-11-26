#import "host.h"

static NSString* const kWidevineComponentId =
    @"oimompecagnajdejgnnjijobebaeigek";

static NSString* WidevineRowScript(void) {
  return [NSString stringWithFormat:
      @"(()=>{const b=[...document.querySelectorAll('.button-check-update')]"
      @".find(x=>x.id==='%@');if(!b)return 'missing';"
      @"const v=document.getElementById('version-'+b.id);"
      @"const s=document.getElementById('status-'+b.id);"
      @"return [b.id,v?v.textContent.trim():'',s?s.textContent.trim():'']"
      @".join('|')})()",
      kWidevineComponentId];
}

static NSTask* StartWidevineServer(NSString* root, int port) {
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", port], @"--bind",
    @"127.0.0.1", @"--directory", root
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  return task;
}

static void WidevineLoad(ArcWebContents* contents, NSString* url,
                         void (^done)(BOOL)) {
  [contents.navigationController load:[NSURL URLWithString:url]
                      initiatorOrigin:nil];
  HostWaitUntil(15, ^BOOL {
    return [contents.url.absoluteString hasPrefix:url] && !contents.isLoading;
  }, done);
}

static void WidevineWaitForEval(ArcWebContents* contents, NSString* script,
                                BOOL (^ready)(NSString*),
                                NSTimeInterval timeout,
                                void (^done)(NSString*, BOOL)) {
  NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
  __block void (^poll)(void);
  __block __weak void (^weakPoll)(void);
  poll = ^{
    HostEval(contents, script, ^(NSString* value) {
      BOOL satisfied = value.length && ready(value);
      if (satisfied || deadline.timeIntervalSinceNow < 0) {
        done(value, satisfied);
        return;
      }
      void (^again)(void) = weakPoll;
      HostAfter(0.25, again);
    });
  };
  weakPoll = poll;
  poll();
  HostAfter(timeout + 1, ^{
    poll = nil;
  });
}

static NSString* WidevineField(NSString* row, NSUInteger index) {
  NSArray<NSString*>* parts = [row componentsSeparatedByString:@"|"];
  return parts.count > index ? parts[index] : nil;
}

static BOOL WidevineVersionLooksInstalled(NSString* version) {
  return version.length > 0 && ![version isEqualToString:@"0.0.0.0"];
}

static BOOL WidevineInstallExists(NSString* profilePath, NSString* version,
                                  NSString** installPath) {
  NSString* root = [[profilePath stringByAppendingPathComponent:@"User Data"]
      stringByAppendingPathComponent:@"WidevineCdm"];
  NSString* base = [root stringByAppendingPathComponent:version];
  NSString* library = [[base stringByAppendingPathComponent:@"_platform_specific/mac_arm64"]
      stringByAppendingPathComponent:@"libwidevinecdm.dylib"];
  BOOL ok = [NSFileManager.defaultManager fileExistsAtPath:
      [base stringByAppendingPathComponent:@"manifest.json"]] &&
      [NSFileManager.defaultManager fileExistsAtPath:library];
  if (installPath) {
    *installPath = base;
  }
  return ok;
}

static void CheckWidevineEme(ArcWebContents* contents, dispatch_block_t next) {
  NSString* start =
      @"window.emeState='pending';"
      @"navigator.requestMediaKeySystemAccess('com.widevine.alpha',[{"
      @"initDataTypes:['cenc'],"
      @"audioCapabilities:[{contentType:'audio/mp4;codecs=\"mp4a.40.2\"'}],"
      @"videoCapabilities:[{contentType:'video/mp4;codecs=\"avc1.42E01E\"'}],"
      @"distinctiveIdentifier:'optional',persistentState:'optional',"
      @"sessionTypes:['temporary']}]).then(()=>{window.emeState='ok'})"
      @".catch(e=>{window.emeState='error:'+e.name+':'+e.message});'started'";
  HostEval(contents, start, ^(NSString* started) {
    HostExpect([started isEqualToString:@"started"], @"EME check starts (%@)",
               started);
    WidevineWaitForEval(contents, @"String(window.emeState||'')",
        ^BOOL(NSString* state) {
          return [state hasPrefix:@"ok"] || [state hasPrefix:@"error:"];
        }, 20, ^(NSString* state, BOOL finished) {
          HostExpect(finished && [state isEqualToString:@"ok"],
                     @"requestMediaKeySystemAccess com.widevine.alpha resolves (%@)",
                     state);
          next();
        });
  });
}

static void CheckWidevinePlayback(ArcWebContents* contents, NSString* base,
                                  dispatch_block_t next) {
  NSString* url = [base stringByAppendingString:@"widevine_shaka.html"];
  WidevineLoad(contents, url, ^(BOOL loaded) {
    HostExpect(loaded, @"Widevine Shaka test page loads");
    WidevineWaitForEval(contents, @"String(window.drmState||'')",
        ^BOOL(NSString* state) {
          return [state hasPrefix:@"playing:"] ||
                 [state hasPrefix:@"shaka-error:"] ||
                 [state hasPrefix:@"play-error:"] ||
                 [state hasPrefix:@"load-error:"] ||
                 [state hasPrefix:@"unhandled:"];
        }, 90, ^(NSString* state, BOOL finished) {
          HostExpect(finished && [state hasPrefix:@"playing:"],
                     @"public Widevine Shaka stream plays past 2 seconds (%@)",
                     state);
          next();
        });
  });
}

HOST_SCENARIO(widevine) {
  int port = 19000 + (int)(NSProcessInfo.processInfo.processIdentifier % 1000);
  NSString* pages = [HostTestsDir() stringByAppendingPathComponent:@"pages"];
  NSTask* server = StartWidevineServer(pages, port);
  NSString* base = [NSString stringWithFormat:@"http://127.0.0.1:%d/", port];
  ArcWebContents* contents = host.webContents;
  void (^finish)(void) = ^{
    [server terminate];
    done();
  };

  [contents.navigationController load:[NSURL URLWithString:@"arc://components"]
                      initiatorOrigin:nil];
  WidevineWaitForEval(contents, WidevineRowScript(),
      ^BOOL(NSString* row) {
        return row.length && ![row isEqualToString:@"missing"];
      }, 20, ^(NSString* row, BOOL found) {
        HostExpect(found, @"arc://components lists Widevine (%@)", row);
        if (!found) {
          finish();
          return;
        }
        NSString* click = [NSString stringWithFormat:
            @"(()=>{const b=[...document.querySelectorAll("
            @"'.button-check-update')].find(x=>x.id==='%@');"
            @"if(!b)return 'missing';b.click();return 'clicked'})()",
            kWidevineComponentId];
        HostEval(contents, click, ^(NSString* clicked) {
          HostExpect([clicked isEqualToString:@"clicked"],
                     @"Widevine check-for-update click starts (%@)", clicked);
          WidevineWaitForEval(contents, WidevineRowScript(),
              ^BOOL(NSString* updated) {
                NSString* version = WidevineField(updated, 1);
                NSString* status = WidevineField(updated, 2);
                return WidevineVersionLooksInstalled(version) &&
                       ([status isEqualToString:@"Updated"] ||
                        [status isEqualToString:@"Up-to-date"]);
              }, 120, ^(NSString* updated, BOOL updatedOk) {
                NSString* version = WidevineField(updated, 1);
                HostExpect(updatedOk,
                           @"Widevine component updates and installs (%@)",
                           updated);
                if (!updatedOk) {
                  finish();
                  return;
                }
                NSString* installPath = nil;
                BOOL installOk = WidevineInstallExists(
                    HostOption(@"host-profile-path", @""), version, &installPath);
                HostExpect(installOk,
                           @"Widevine CDM manifest and mac_arm64 library exist in the user data dir (%@)",
                           installPath);
                WidevineLoad(contents,
                    [base stringByAppendingString:@"media_plain.html"],
                    ^(BOOL localLoaded) {
                      HostExpect(localLoaded, @"local secure-context test page loads");
                      CheckWidevineEme(contents, ^{
                        CheckWidevinePlayback(contents, base, ^{
                          finish();
                        });
                      });
                    });
              });
        });
      });
}
