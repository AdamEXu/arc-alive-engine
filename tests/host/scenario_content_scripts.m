// Owner report on 157: the 1Password extension's popup worked but nothing on
// pages did (autofill, passkeys). Those need content scripts in every frame,
// both declared and registered with chrome.scripting, in the isolated and the
// main world, a main-world override of navigator.credentials, and messages
// between content scripts and the service worker.
// --host-cs-mode=keep leaves the probe installed and reuse checks it in a
// later run (another engine version) without installing it again; the default
// installs and uninstalls it.

#import "host.h"

static const int kContentScriptsPort = 19795;

static void WriteFile(NSString* dir, NSString* name, NSString* text) {
  [text writeToFile:[dir stringByAppendingPathComponent:name]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

static NSString* WriteContentScriptExtension(void) {
  NSString* dir = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-content-scripts-extension"];
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  NSDictionary* manifest = @{
    @"manifest_version" : @3,
    @"name" : @"Content script probe",
    @"version" : @"1.0",
    @"permissions" : @[ @"scripting", @"tabs" ],
    @"host_permissions" : @[ @"<all_urls>" ],
    @"background" : @{@"service_worker" : @"bg.js"},
    @"content_scripts" : @[
      @{
        @"matches" : @[ @"<all_urls>" ],
        @"js" : @[ @"static.js" ],
        @"all_frames" : @YES,
        @"match_about_blank" : @YES,
        @"run_at" : @"document_start",
      },
      @{
        @"matches" : @[ @"<all_urls>" ],
        @"js" : @[ @"static_main.js" ],
        @"all_frames" : @YES,
        @"match_about_blank" : @YES,
        @"run_at" : @"document_start",
        @"world" : @"MAIN",
      },
    ],
  };
  [[NSJSONSerialization dataWithJSONObject:manifest options:0 error:nil]
      writeToFile:[dir stringByAppendingPathComponent:@"manifest.json"]
       atomically:YES];
  WriteFile(dir, @"bg.js",
            @"async function register() {\n"
            @"  const old = await chrome.scripting.getRegisteredContentScripts();\n"
            @"  if (old.length) await chrome.scripting.unregisterContentScripts();\n"
            @"  await chrome.scripting.registerContentScripts([\n"
            @"    {id: 'dyn', matches: ['<all_urls>'], js: ['dyn.js'],\n"
            @"     allFrames: true, matchOriginAsFallback: true,\n"
            @"     runAt: 'document_start', persistAcrossSessions: true},\n"
            @"    {id: 'dynmain', matches: ['<all_urls>'], js: ['dyn_main.js'],\n"
            @"     allFrames: true, matchOriginAsFallback: true,\n"
            @"     runAt: 'document_start', world: 'MAIN',\n"
            @"     persistAcrossSessions: true}]);\n"
            @"}\n"
            @"chrome.runtime.onInstalled.addListener(register);\n"
            @"chrome.runtime.onMessage.addListener((msg, sender, reply) => {\n"
            @"  reply({pong: msg.ping, tab: sender.tab ? sender.tab.id : -1,\n"
            @"         frame: sender.frameId});\n"
            @"});\n");
  WriteFile(dir, @"static.js",
            @"document.documentElement.dataset.staticIsolated = '1';\n"
            @"chrome.runtime.sendMessage({ping: location.href}, r => {\n"
            @"  document.documentElement.dataset.roundTrip =\n"
            @"      r && r.pong === location.href && r.tab >= 0 ? 'ok' :\n"
            @"      'bad ' + JSON.stringify(r) + ' ' + chrome.runtime.lastError;\n"
            @"});\n");
  WriteFile(dir, @"static_main.js",
            @"document.documentElement.dataset.staticMain = '1';\n"
            @"if (navigator.credentials) {\n"
            @"  const fake = () => Promise.resolve('overridden');\n"
            @"  navigator.credentials.get = fake;\n"
            @"  navigator.credentials.create = fake;\n"
            @"}\n");
  WriteFile(dir, @"dyn.js",
            @"document.documentElement.dataset.dynIsolated = '1';\n");
  WriteFile(dir, @"dyn_main.js",
            @"document.documentElement.dataset.dynMain = '1';\n");
  return dir;
}

static NSString* WriteContentScriptPages(void) {
  NSString* dir = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"arc-alive-content-scripts-pages"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  WriteFile(dir, @"index.html",
            @"<title>Content scripts</title>"
            @"<iframe id=same src='sub.html'></iframe>"
            @"<iframe id=blank src='about:blank'></iframe>"
            @"<script>"
            @"window.addEventListener('load', () => setTimeout(async () => {"
            @"  const r = async f => { try { return String(await f); }"
            @"                         catch (e) { return 'error ' + e.name; } };"
            @"  document.documentElement.dataset.credGet = await r("
            @"      navigator.credentials.get({publicKey: {challenge: new Uint8Array(16),"
            @"          timeout: 1000}}));"
            @"  document.documentElement.dataset.credCreate = await r("
            @"      navigator.credentials.create({publicKey: {challenge: new Uint8Array(16),"
            @"          rp: {name: 'x'}, user: {id: new Uint8Array(4), name: 'u',"
            @"          displayName: 'u'}, pubKeyCredParams: [{type: 'public-key',"
            @"          alg: -7}], timeout: 1000}}));"
            @"}, 1500));"
            @"</script>");
  WriteFile(dir, @"sub.html", @"<title>Sub</title><p>sub frame</p>");
  return dir;
}

static NSTask* StartContentScriptServer(NSString* root) {
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    @"-m", @"http.server", [NSString stringWithFormat:@"%d", kContentScriptsPort],
    @"--bind", @"127.0.0.1", @"--directory", root
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  return task;
}

static NSString* const kFrameState =
    @"JSON.stringify([document, document.getElementById('same').contentDocument,"
    @"  document.getElementById('blank').contentDocument].map(d => {"
    @"  if (!d) return null; const s = d.documentElement.dataset;"
    @"  return {staticIsolated: s.staticIsolated || '', staticMain: s.staticMain || '',"
    @"          dynIsolated: s.dynIsolated || '', dynMain: s.dynMain || '',"
    @"          roundTrip: s.roundTrip || '', credGet: s.credGet || '',"
    @"          credCreate: s.credCreate || ''}; }))";

HOST_SCENARIO(content_scripts) {
  ArcBrowserContextExtensions* extensions = host.context.extensions;
  ArcWebContents* contents = host.webContents;
  NSString* mode = HostOption(@"host-cs-mode", @"fresh");
  NSTask* server = StartContentScriptServer(WriteContentScriptPages());
  __block NSString* extensionId = nil;
  if ([mode isEqualToString:@"reuse"]) {
    for (ArcExtensionInfo* info in [extensions listExtensions]) {
      if ([info.name isEqualToString:@"Content script probe"]) {
        extensionId = info.id;
        HostLog(@"reusing the installed probe %@ (enabled %d)", info.id,
                info.enabled);
      }
    }
    extensionId = extensionId ?: @"";
  } else {
    [extensions installExtensionFromUnpackedPath:WriteContentScriptExtension()
                                      completion:^(NSString* installed,
                                                   NSUInteger result) {
                                        extensionId = result == 0 ? installed : @"";
                                      }];
  }
  void (^finish)(void) = ^{
    if (extensionId.length && [mode isEqualToString:@"fresh"]) {
      [extensions uninstallExtension:extensionId];
    }
    [server terminate];
    done();
  };
  HostWaitUntil(
      15, ^BOOL { return extensionId != nil; },
      ^(BOOL installed) {
        HostExpect(installed && extensionId.length == 32,
                   @"content script probe installs (%@)", extensionId);
        if (!extensionId.length) {
          finish();
          return;
        }
        HostAfter([mode isEqualToString:@"reuse"] ? 8 : 3, ^{
          NSString* url = [NSString
              stringWithFormat:@"http://127.0.0.1:%d/index.html", kContentScriptsPort];
          [contents.navigationController load:[NSURL URLWithString:url]
                              initiatorOrigin:nil];
          HostWaitForScript(
              contents,
              @"document.documentElement.dataset.credCreate ? 'done' : 'wait'",
              @"done", 20, ^(NSString* ready) {
                HostEval(contents, kFrameState, ^(NSString* result) {
                  HostLog(@"content script state: %@", result);
                  NSArray* frames = [NSJSONSerialization
                      JSONObjectWithData:[result ?: @"[]"
                                             dataUsingEncoding:NSUTF8StringEncoding]
                                 options:0
                                   error:nil];
                  NSArray* names = @[ @"main frame", @"same-origin frame",
                                      @"about:blank frame" ];
                  for (NSUInteger i = 0; i < names.count; ++i) {
                    NSDictionary* f =
                        i < frames.count && [frames[i] isKindOfClass:[NSDictionary class]]
                            ? frames[i]
                            : @{};
                    HostExpect([f[@"staticIsolated"] isEqual:@"1"],
                               @"%@: declared isolated-world script ran", names[i]);
                    HostExpect([f[@"staticMain"] isEqual:@"1"],
                               @"%@: declared main-world script ran", names[i]);
                    HostExpect([f[@"dynIsolated"] isEqual:@"1"],
                               @"%@: registerContentScripts isolated script ran",
                               names[i]);
                    HostExpect([f[@"dynMain"] isEqual:@"1"],
                               @"%@: registerContentScripts main-world script ran",
                               names[i]);
                    if (i < 2) {
                      HostExpect([f[@"roundTrip"] isEqual:@"ok"],
                                 @"%@: content script to service worker message "
                                 @"round trip with a tab id (%@)",
                                 names[i], f[@"roundTrip"]);
                    }
                  }
                  NSDictionary* main = frames.count ? frames[0] : @{};
                  HostExpect([main[@"credGet"] isEqual:@"overridden"] &&
                                 [main[@"credCreate"] isEqual:@"overridden"],
                             @"the page sees the main-world navigator.credentials "
                             @"override (get %@, create %@)",
                             main[@"credGet"], main[@"credCreate"]);
                  finish();
                });
              });
        });
      });
}
