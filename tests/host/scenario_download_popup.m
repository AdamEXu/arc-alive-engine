#import "host.h"

@interface DownloadPopupProbe : NSObject
@property(nonatomic) BOOL downloadsInitialized;
@property(nonatomic, strong) ArcDownloadItem* completedItem;
@property(nonatomic, strong) ArcDownloadItem* cancelledItem;
@property(nonatomic, strong) NSMutableArray<NSString*>* downloadEvents;
@property(nonatomic, strong) NSMutableArray<ArcDownloadItem*>* allItems;
@property(nonatomic) NSInteger removedCount;
@property(nonatomic, strong) NSMutableArray<NSString*>* popupEvents;
@property(nonatomic, strong) ArcWebContents* popup;
@property(nonatomic, copy) NSURL* popupTarget;
@property(nonatomic) NSInteger popupDisposition;
@property(nonatomic) BOOL popupClosed;
@property(nonatomic, copy) NSString* chosenPath;
@property(nonatomic, copy) NSString* defaultFilename;
@end

@implementation DownloadPopupProbe

- (instancetype)init {
  if ((self = [super init])) {
    _downloadEvents = [NSMutableArray array];
    _allItems = [NSMutableArray array];
    _popupEvents = [NSMutableArray array];
  }
  return self;
}

- (void)browserContext:(ArcBrowserContext*)browserContext
    downloadManagerInitializedWithItems:(NSArray*)items {
  self.downloadsInitialized = YES;
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadCreated:(ArcDownloadItem*)downloadCreated {
  [self.downloadEvents
      addObject:[NSString stringWithFormat:@"created:%ld:%@",
                          (long)downloadCreated.currentState,
                          downloadCreated.sourceURL]];
  [self.allItems addObject:downloadCreated];
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadUpdated:(ArcDownloadItem*)downloadUpdated {
  [self.downloadEvents
      addObject:[NSString stringWithFormat:@"updated:%ld:%@:%@",
                          (long)downloadUpdated.currentState,
                          downloadUpdated.targetPath,
                          downloadUpdated.sourceURL]];
  if (downloadUpdated.currentState == 2 && !self.completedItem) {
    self.completedItem = downloadUpdated;
  }
  if (downloadUpdated.currentState == 3 && !self.cancelledItem) {
    self.cancelledItem = downloadUpdated;
  }
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadRemoved:(ArcDownloadItem*)downloadRemoved {
  self.removedCount++;
}

- (void)browserContext:(ArcBrowserContext*)browserContext
    onDeterminingFilename:(ArcDownloadItem*)determiningFilename
          defaultFilename:(NSString*)defaultFilename
        completionTimeout:(double)completionTimeout
               completion:(void (^)(NSString*))completion {
  self.defaultFilename = defaultFilename;
  [self.downloadEvents
      addObject:[NSString stringWithFormat:@"filename:%@", defaultFilename]];
  completion(self.chosenPath);
}

- (NSInteger)webContents:(ArcWebContents*)webContents
    decidePolicyForNavigationAction:(ArcNavigationAction*)navigationAction {
  [self.popupEvents
      addObject:[NSString stringWithFormat:@"policy:%@:%ld:%ld",
                          navigationAction.url,
                          (long)navigationAction.navigationType,
                          (long)navigationAction.navigationDisposition]];
  return navigationAction.navigationDisposition;
}

- (void)webContents:(ArcWebContents*)webContents
    didCreateNewWebContent:(ArcWebContents*)createNewWebContent
                 targetURL:(NSURL*)targetURL
               disposition:(NSInteger)disposition {
  [self.popupEvents
      addObject:[NSString stringWithFormat:@"created:%@:%ld", targetURL,
                          (long)disposition]];
  self.popup = createNewWebContent;
  self.popupTarget = targetURL;
  self.popupDisposition = disposition;
  [createNewWebContent setUIDelegate:(id<ArcWebContentsUIDelegate>)self];
  [createNewWebContent
      setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)self];
}

- (void)webContents:(ArcWebContents*)webContents
    didCloseWithSessionID:(ArcSessionID*)sessionID {
  if (webContents == self.popup) {
    self.popupClosed = YES;
    [self.popupEvents
        addObject:[NSString stringWithFormat:@"closed:%ld",
                            (long)sessionID.identifier]];
  }
}

@end

static NSTask* g_downloadPopupServer;

static void RunPopupCase(HostDelegate* host, DownloadPopupProbe* probe,
                         NSString* name, NSString* script,
                         dispatch_block_t next) {
  probe.completedItem = nil;
  probe.popup = nil;
  probe.popupTarget = nil;
  probe.popupDisposition = -100;
  probe.popupClosed = NO;
  [probe.downloadEvents removeAllObjects];
  [probe.popupEvents removeAllObjects];
  NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:
      [NSString stringWithFormat:@"arc-alive-%@-%@.bin", name, NSUUID.UUID.UUIDString]];
  probe.chosenPath = path;
  HostLog(@"popup download case %@: evaluate %@", name, script);
  [host.webContents executeJavascript:script
                               reason:@"scenario_download_popup"
                           completion:^(NSString* result, BOOL success) {
                             HostLog(@"popup download case %@ script -> %@ success %d",
                                     name, result, success);
                           }];
  HostWaitUntil(12, ^BOOL {
    return probe.completedItem != nil;
  }, ^(BOOL completed) {
    HostLog(@"popup download case %@ events: download %@ popup %@",
            name, probe.downloadEvents, probe.popupEvents);
    HostExpect(completed, @"%@ window.open attachment download completes", name);
    HostExpect(probe.popup != nil, @"%@ new contents is offered to the host", name);
    HostExpect([probe.popupTarget.absoluteString hasSuffix:@"/attachment"],
               @"%@ target URL is the attachment (%@)", name, probe.popupTarget);
    HostExpect(probe.popupClosed, @"%@ download-only new contents closes", name);
    HostExpect([probe.defaultFilename isEqualToString:@"popup-file.bin"],
               @"%@ suggested filename popup-file.bin (%@)", name,
               probe.defaultFilename);
    if (completed) {
      NSDictionary* attributes =
          [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
      HostExpect(attributes.fileSize > 100000,
                 @"%@ chosen download file is written (%@ bytes)", name,
                 attributes[NSFileSize]);
    }
    if (probe.popup) {
      [probe.popup close];
    }
    next();
  });
}

static NSSavePanel* VisibleSavePanel(void) {
  for (NSWindow* window in NSApp.windows) {
    if ([window isKindOfClass:[NSSavePanel class]] && window.isVisible) {
      return (NSSavePanel*)window;
    }
  }
  return nil;
}

static void RunPromptPopupCase(HostDelegate* host, DownloadPopupProbe* probe,
                               dispatch_block_t next) {
  probe.completedItem = nil;
  probe.popup = nil;
  probe.popupTarget = nil;
  probe.popupClosed = NO;
  probe.cancelledItem = nil;
  [probe.downloadEvents removeAllObjects];
  [probe.popupEvents removeAllObjects];
  NSString* directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
      [NSString stringWithFormat:@"arc-alive-popup-save-%@", NSUUID.UUID.UUIDString]];
  [NSFileManager.defaultManager createDirectoryAtPath:directory
                          withIntermediateDirectories:YES attributes:nil error:nil];
  host.context.preferences.downloadFilePath =
      [NSURL fileURLWithPath:directory isDirectory:YES];
  host.context.preferences.promptForDownloadPath = YES;
  [host.application setFeatureEnabled:2 enabled:NO];
  NSString* attachment = probe.popupTarget.absoluteString.length
      ? probe.popupTarget.absoluteString
      : @"";
  NSURL* pageURL = host.webContents.url;
  NSString* source = attachment.length
      ? attachment
      : [[pageURL URLByAppendingPathComponent:@"attachment"] absoluteString];
  HostLog(@"popup download prompt case: evaluate window.open(%@)", source);
  [host.webContents executeJavascript:
      [NSString stringWithFormat:@"window.open('%@','_blank');'ok'", source]
                               reason:@"scenario_download_popup"
                           completion:^(NSString* result, BOOL success) {
                             HostLog(@"popup download prompt script -> %@ success %d",
                                     result, success);
                           }];
  HostWaitUntil(8, ^BOOL {
    return VisibleSavePanel() != nil || probe.completedItem != nil;
  }, ^(BOOL shownOrCompleted) {
    NSSavePanel* panel = VisibleSavePanel();
    HostLog(@"popup download prompt events after first wait: download %@ popup %@ panel %@",
            probe.downloadEvents, probe.popupEvents, panel);
    HostExpect(panel != nil,
               @"window.open attachment with prompt enabled shows a save panel");
    if (!panel) {
      host.context.preferences.promptForDownloadPath = NO;
      next();
      return;
    }
    HostAfter(0.7, ^{
      panel.directoryURL = [NSURL fileURLWithPath:directory isDirectory:YES];
      panel.nameFieldStringValue = @"chosen-download.bin";
      [panel cancel:panel];
      HostWaitUntil(12, ^BOOL {
        return probe.cancelledItem != nil && probe.popupClosed;
      }, ^(BOOL completed) {
        HostLog(@"popup download prompt events: download %@ popup %@",
                probe.downloadEvents, probe.popupEvents);
        HostExpect(completed,
                   @"cancelling the popup download save panel cancels it and closes the popup");
        host.context.preferences.promptForDownloadPath = NO;
        if (probe.popup) {
          [probe.popup close];
        }
        next();
      });
    });
  });
}

HOST_SCENARIO(download_popup) {
  static DownloadPopupProbe* probe;
  probe = [[DownloadPopupProbe alloc] init];
  int port = 18600 + (int)(NSProcessInfo.processInfo.processIdentifier % 500);
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    [HostTestsDir() stringByAppendingPathComponent:@"download_popup_server.py"],
    [NSString stringWithFormat:@"%d", port]
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  g_downloadPopupServer = task;

  ArcWebContents* contents = host.webContents;
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [contents setNavigationDelegate:(id<ArcWebContentsNavigationDelegate>)probe];
  [host.context.downloads setDelegate:(id<ArcBrowserContextDownloadsDelegate>)probe];
  [host.application setFeatureEnabled:2 enabled:YES];
  NSURL* page = [NSURL URLWithString:
      [NSString stringWithFormat:@"http://127.0.0.1:%d/", port]];
  NSURL* attachment = [NSURL URLWithString:
      [NSString stringWithFormat:@"http://127.0.0.1:%d/attachment", port]];
  NSURL* redirected = [NSURL URLWithString:
      [NSString stringWithFormat:@"http://127.0.0.1:%d/redirect/attachment", port]];

  HostWaitUntil(10, ^BOOL {
    return probe.downloadsInitialized && [NSData dataWithContentsOfURL:page] != nil;
  }, ^(BOOL ready) {
    HostExpect(ready, @"download manager and popup download server are ready");
    [contents.navigationController load:page initiatorOrigin:nil];
    HostWaitUntil(10, ^BOOL {
      return [contents.title isEqualToString:@"Popup Download"] && !contents.isLoading;
    }, ^(BOOL loaded) {
      HostExpect(loaded, @"popup download opener page loads");
      NSString* normal = [NSString stringWithFormat:
          @"window.open('%@','_blank');'ok'", attachment];
      NSString* noopener = [NSString stringWithFormat:
          @"window.open('%@','_blank','noopener');'ok'", attachment];
      NSString* redirectScript = [NSString stringWithFormat:
          @"window.open('%@','_blank');'ok'", redirected];
      RunPopupCase(host, probe, @"plain", normal, ^{
        RunPopupCase(host, probe, @"noopener", noopener, ^{
          RunPopupCase(host, probe, @"redirect", redirectScript, ^{
            RunPromptPopupCase(host, probe, ^{
              [host.application setFeatureEnabled:2 enabled:NO];
              host.context.preferences.promptForDownloadPath = NO;
              for (ArcDownloadItem* item in probe.allItems) {
                [item remove];
              }
              HostWaitUntil(5, ^BOOL {
                return probe.removedCount >= (NSInteger)probe.allItems.count;
              }, ^(BOOL cleaned) {
                HostExpect(cleaned, @"popup download items are removed");
                [g_downloadPopupServer terminate];
                done();
              });
            });
          });
        });
      });
    });
  });
}
