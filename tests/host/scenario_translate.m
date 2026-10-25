// Translate (runtime-observations.md 10.16): a French page reports its source
// language, translateToTargetLanguage: shows progress and then completion or
// an error, the text changes, revertTranslation restores it. Translation needs
// translate.googleapis.com, so a network error is accepted in place of the
// completion. Pages come from a local python3 http.server.

#import "host.h"

@interface TranslateProbe : NSObject
@property(nonatomic, copy) NSString* sourceLanguage;
@property(nonatomic, copy) NSString* offeredTarget;
@property(nonatomic) BOOL inProgress;
@property(nonatomic, copy) NSString* completeLanguage;
@property(nonatomic, copy) NSString* onCompleteLanguage;
@property(nonatomic) int error;
@property(nonatomic) int onError;
@property(nonatomic) BOOL translateEnabled;
@property(nonatomic, copy) NSString* determinedTarget;
@property(nonatomic) BOOL bubbleShown;
@property(nonatomic) NSMutableArray<NSString*>* order;
@end

@implementation TranslateProbe

- (instancetype)init {
  if ((self = [super init])) {
    _error = -1;
    _onError = -1;
    _order = [NSMutableArray array];
  }
  return self;
}

- (void)webContents:(ArcWebContents*)webContents
    didDetermineSourceLanguage:(NSString*)determineSourceLanguage
            isTranslateEnabled:(BOOL)translateEnabled
                targetLanguage:(NSString*)targetLanguage
          isTranslationPending:(BOOL)translationPending {
  HostLog(@"<- didDetermineSourceLanguage: %@ enabled %d target %@",
          determineSourceLanguage, translateEnabled, targetLanguage);
  self.sourceLanguage = determineSourceLanguage;
  self.translateEnabled = translateEnabled;
  self.determinedTarget = targetLanguage;
}

- (void)webContents:(ArcWebContents*)webContents
    showTranslateBubble:(NSString*)translateBubble
     withTargetLanguage:(NSString*)targetLanguage {
  HostLog(@"<- showTranslateBubble: %@ withTargetLanguage: %@", translateBubble,
          targetLanguage);
  self.offeredTarget = targetLanguage;
  self.bubbleShown = YES;
}

- (void)webContentsShowTranslateInProgress:(ArcWebContents*)progress {
  HostLog(@"<- webContentsShowTranslateInProgress:");
  self.inProgress = YES;
}

- (void)webContents:(ArcWebContents*)webContents
    showTranslateComplete:(NSString*)translateComplete {
  HostLog(@"<- showTranslateComplete: %@", translateComplete);
  self.completeLanguage = translateComplete;
  [self.order addObject:@"showComplete"];
}

- (void)webContents:(ArcWebContents*)webContents
    onTranslateCompleteToLanguage:(NSString*)language {
  self.onCompleteLanguage = language;
  [self.order addObject:@"onComplete"];
}

- (void)webContents:(ArcWebContents*)webContents
    showTranslateError:(int)translateError {
  HostLog(@"<- showTranslateError: %d", translateError);
  self.error = translateError;
  [self.order addObject:@"showError"];
}

- (void)webContents:(ArcWebContents*)webContents
    onTranslateError:(int)translateError {
  self.onError = translateError;
  [self.order addObject:@"onError"];
}

@end

static TranslateProbe* g_translateProbe;
static NSTask* g_translateServer;

static NSTask* TranslateStartServer(NSString* root, int port) {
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

static void TranslateEval(ArcWebContents* contents, NSString* script,
                          void (^completion)(NSString* result)) {
  [contents executeJavascript:script
                       reason:@"scenario_translate"
                   completion:^(NSString* result, BOOL success) {
                     completion(success ? result : nil);
                   }];
}

static void TranslateFinish(ArcWebContents* contents, dispatch_block_t done) {
  [contents setUIDelegate:nil];
  [g_translateServer terminate];
  done();
}

static void TranslateRevert(ArcWebContents* contents, NSString* original,
                            dispatch_block_t done) {
  [contents revertTranslation];
  __block NSString* text = nil;
  HostWaitUntil(
      10,
      ^BOOL {
        TranslateEval(contents, @"document.body.innerText", ^(NSString* r) {
          text = r;
        });
        return [text isEqualToString:original];
      },
      ^(BOOL reverted) {
        HostExpect(reverted, @"revertTranslation restores the French text");
        TranslateFinish(contents, done);
      });
}

HOST_SCENARIO(translate) {
  int port = 19000 + (int)(NSProcessInfo.processInfo.processIdentifier % 1000);
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:@"arc-alive-wcf-tr-%d",
                                                                port]];
  [NSFileManager.defaultManager createDirectoryAtPath:root
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  NSString* html =
      @"<!doctype html><html lang=fr><head><meta charset=utf-8>"
      @"<title>Bonjour</title></head><body><h1>Le petit village</h1>"
      @"<p>Il était une fois un petit village au bord de la mer. Les habitants "
      @"se levaient tôt le matin pour aller pêcher, et les enfants jouaient "
      @"sur la plage pendant que leurs parents travaillaient.</p>"
      @"<p>Chaque dimanche, toute la famille se réunissait autour d'une grande "
      @"table pour partager un repas. On parlait des nouvelles de la semaine, "
      @"du temps qu'il faisait et des projets pour les vacances d'été.</p>"
      @"<p>Le boulanger du village préparait le meilleur pain de la région, et "
      @"les touristes venaient de loin pour goûter ses croissants.</p>"
      @"</body></html>";
  [html writeToFile:[root stringByAppendingPathComponent:@"wcf_french.html"]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
  g_translateServer = TranslateStartServer(root, port);
  NSURL* url = [NSURL
      URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/wcf_french.html",
                                               port]];

  ArcWebContents* contents = host.webContents;
  g_translateProbe = [[TranslateProbe alloc] init];
  TranslateProbe* probe = g_translateProbe;
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];

  [NSApp activateIgnoringOtherApps:YES];
  [host.window makeKeyAndOrderFront:nil];
  HostWaitUntil(
      10, ^BOOL { return [NSData dataWithContentsOfURL:url] != nil; },
      ^(BOOL up) {
        HostExpect(up, @"local test server answers");
        [contents.navigationController load:url initiatorOrigin:nil];
        // Chromium detects the page language on the first full lifecycle
        // update after parsing, which an occluded window (a locked or asleep
        // test machine) never runs. A DevTools screenshot forces one.
        HostWaitUntil(
            10, ^BOOL { return [contents.title isEqualToString:@"Bonjour"]; },
            ^(BOOL loaded) {
              if (contents.visibility != 2) {
                HostLog(@"window not visible (%ld), forcing a frame",
                        (long)contents.visibility);
                [contents captureFullPage:^(NSImage* image){
                }];
              }
            });
        HostWaitUntil(
            20,
            ^BOOL {
              return probe.sourceLanguage != nil &&
                     [contents.title isEqualToString:@"Bonjour"];
            },
            ^(BOOL determined) {
              HostExpect(determined && [probe.sourceLanguage isEqualToString:@"French"],
                         @"didDetermineSourceLanguage: French (%@)",
                         probe.sourceLanguage);
              HostExpect([contents.supportedTranslateLanguages
                             containsObject:@"English"],
                         @"supportedTranslateLanguages has English (%lu entries)",
                         (unsigned long)contents.supportedTranslateLanguages.count);
              __block NSString* original = nil;
              TranslateEval(contents, @"document.body.innerText", ^(NSString* r) {
                original = r;
                HostExpect([original containsString:@"village"],
                           @"French page text read");
                BOOL keyed = getenv("GOOGLE_API_KEY") != NULL;
                if (!keyed) {
                  HostExpect(!probe.translateEnabled &&
                                 [probe.determinedTarget isEqualToString:@""],
                             @"without an API key: isTranslateEnabled NO, "
                             @"targetLanguage empty (%d, '%@')",
                             probe.translateEnabled, probe.determinedTarget);
                  HostExpect(!probe.bubbleShown,
                             @"without an API key: no translate bubble");
                }
                [contents translateToTargetLanguage:@"English"];
                HostWaitUntil(
                    40,
                    ^BOOL {
                      return probe.completeLanguage != nil || probe.error >= 0;
                    },
                    ^(BOOL finished) {
                      HostExpect(finished,
                                 @"translate completes or reports an error");
                      if (probe.error >= 0) {
                        HostExpect([probe.order isEqualToArray:@[
                                     @"showError", @"onError"
                                   ]],
                                   @"showTranslateError: before "
                                   @"onTranslateError: (%@)",
                                   [probe.order componentsJoinedByString:@","]);
                        if (!keyed) {
                          HostExpect(probe.error == 2 && probe.onError == 2,
                                     @"without an API key: error 2 (%d)",
                                     probe.error);
                        }
                        HostExpect(probe.error > 0 && probe.error < 11 &&
                                       probe.onError == probe.error,
                                   @"translate error %d delivered to both "
                                   @"callbacks (no network or no API key "
                                   @"tolerated)",
                                   probe.error);
                        TranslateFinish(contents, done);
                        return;
                      }
                      HostExpect(probe.inProgress,
                                 @"webContentsShowTranslateInProgress: sent");
                      HostExpect([probe.order isEqualToArray:@[
                                   @"showComplete", @"onComplete"
                                 ]],
                                 @"showTranslateComplete: before "
                                 @"onTranslateCompleteToLanguage: (%@)",
                                 [probe.order componentsJoinedByString:@","]);
                      HostExpect([probe.completeLanguage isEqualToString:@"English"] &&
                                     [probe.onCompleteLanguage
                                         isEqualToString:@"English"],
                                 @"showTranslateComplete: and "
                                 @"onTranslateCompleteToLanguage: English (%@)",
                                 probe.completeLanguage);
                      __block NSString* translated = nil;
                      HostWaitUntil(
                          10,
                          ^BOOL {
                            TranslateEval(contents, @"document.body.innerText",
                                          ^(NSString* r) {
                                            translated = r;
                                          });
                            return translated && ![translated isEqualToString:original];
                          },
                          ^(BOOL changed) {
                            HostExpect(changed, @"page text changes (%@)",
                                       [translated substringToIndex:MIN(
                                                       translated.length, 40u)]);
                            TranslateRevert(contents, original, done);
                          });
                    });
              });
            });
      });
}
