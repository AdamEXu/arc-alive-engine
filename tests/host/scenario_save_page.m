#import "host.h"

#import <objc/message.h>
#import <objc/runtime.h>

@interface SavePageProbe : NSObject <ArcBrowserContextDownloadsDelegate>
@property(nonatomic) BOOL initialized;
@property(nonatomic, strong) NSMutableArray<NSString*>* events;
@property(nonatomic, strong) NSMutableArray<ArcDownloadItem*>* allItems;
@property(nonatomic, copy) NSString* defaultFilename;
@property(nonatomic) double filenameTimeout;
@property(nonatomic, copy) NSString* filenameSourceURL;
@property(nonatomic, copy) NSString* filenameTargetPath;
@property(nonatomic) NSInteger filenameState;
@property(nonatomic) NSInteger filenameTotalBytes;
@property(nonatomic, strong) ArcDownloadItem* completedItem;
@property(nonatomic, copy) NSString* createdTargetPath;
@property(nonatomic) NSInteger createdState;
@property(nonatomic) NSUInteger createdCount;
@property(nonatomic) NSUInteger updatedCount;
@property(nonatomic) NSUInteger removedCount;
@end

@implementation SavePageProbe

- (instancetype)init {
  if ((self = [super init])) {
    _events = [NSMutableArray array];
    _allItems = [NSMutableArray array];
  }
  return self;
}

- (void)resetCase {
  [self.events removeAllObjects];
  self.defaultFilename = nil;
  self.filenameTimeout = 0;
  self.filenameSourceURL = nil;
  self.filenameTargetPath = nil;
  self.filenameState = 0;
  self.filenameTotalBytes = 0;
  self.completedItem = nil;
  self.createdTargetPath = nil;
  self.createdState = 0;
  self.createdCount = 0;
  self.updatedCount = 0;
}

- (void)browserContext:(ArcBrowserContext*)browserContext
    downloadManagerInitializedWithItems:(NSArray*)items {
  self.initialized = YES;
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadCreated:(ArcDownloadItem*)downloadCreated {
  self.createdCount++;
  self.createdState = downloadCreated.currentState;
  self.createdTargetPath = [downloadCreated.targetPath copy];
  [self.events addObject:@"created"];
  [self.allItems addObject:downloadCreated];
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadUpdated:(ArcDownloadItem*)downloadUpdated {
  self.updatedCount++;
  [self.events addObject:
      [NSString stringWithFormat:@"updated:%ld",
                                 (long)downloadUpdated.currentState]];
  if (downloadUpdated.currentState == 2 && !self.completedItem) {
    self.completedItem = downloadUpdated;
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
  self.defaultFilename = [defaultFilename copy];
  self.filenameTimeout = completionTimeout;
  self.filenameSourceURL = [determiningFilename.sourceURL copy];
  self.filenameTargetPath = [determiningFilename.targetPath copy];
  self.filenameState = determiningFilename.currentState;
  self.filenameTotalBytes = determiningFilename.totalBytes;
  [self.events addObject:[NSString stringWithFormat:@"filename:%@", defaultFilename]];
  completion(defaultFilename);
}

@end

typedef void (^SavePageStep)(dispatch_block_t next);

static NSTask* g_savePageServer;

static void SavePageRunSteps(NSArray<SavePageStep>* steps, NSUInteger index,
                             dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    HostAfter(0.2, ^{
      SavePageRunSteps(steps, index + 1, done);
    });
  });
}

static NSSavePanel* SavePageVisiblePanel(void) {
  for (NSWindow* window in NSApp.windows) {
    if ([window isKindOfClass:[NSSavePanel class]] && window.isVisible) {
      return (NSSavePanel*)window;
    }
  }
  return nil;
}

static BOOL SavePageSamePath(NSString* first, NSString* second) {
  return [first.stringByResolvingSymlinksInPath
      isEqualToString:second.stringByResolvingSymlinksInPath];
}

static BOOL SavePageWriteControl(NSString* action) {
  NSString* control = HostOption(@"arc-alive-test-select-file", nil);
  if (!control.length) {
    return NO;
  }
  return [action writeToFile:control
                  atomically:YES
                    encoding:NSUTF8StringEncoding
                       error:nil];
}

static void SavePageExpectControl(NSString* action) {
  HostExpect(SavePageWriteControl(action),
             @"test select-file control accepts an action");
}

static NSArray<NSArray<NSString*>*>* SavePageRequests(NSString* logPath) {
  NSString* text = [NSString stringWithContentsOfFile:logPath
                                             encoding:NSUTF8StringEncoding
                                                error:nil];
  NSMutableArray<NSArray<NSString*>*>* requests = [NSMutableArray array];
  for (NSString* line in [text componentsSeparatedByCharactersInSet:
                            NSCharacterSet.newlineCharacterSet]) {
    NSArray<NSString*>* fields = [line componentsSeparatedByString:@"\t"];
    if (fields.count >= 4) {
      [requests addObject:fields];
    }
  }
  return requests;
}

static NSInteger SavePageRequestCount(NSString* logPath, NSString* path) {
  NSInteger count = 0;
  for (NSArray<NSString*>* fields in SavePageRequests(logPath)) {
    count += [fields[1] isEqualToString:path];
  }
  return count;
}

static NSString* SavePageLastRange(NSString* logPath, NSString* path) {
  NSString* range = nil;
  for (NSArray<NSString*>* fields in SavePageRequests(logPath)) {
    if ([fields[1] isEqualToString:path]) {
      range = fields[2];
    }
  }
  return range;
}

static NSArray<NSString*>* SavePageCrdownloadFiles(NSString* directory) {
  NSMutableArray<NSString*>* files = [NSMutableArray array];
  for (NSString* name in [NSFileManager.defaultManager
           contentsOfDirectoryAtPath:directory error:nil]) {
    if ([name.pathExtension isEqualToString:@"crdownload"]) {
      [files addObject:name];
    }
  }
  return files;
}

static void SavePageCheckPanel(NSSavePanel* panel, HostDelegate* host,
                               NSString* downloadsDir, NSString* filename,
                               NSString* typeIdentifier) {
  HostExpect(panel.sheetParent == host.window,
             @"save panel is a sheet on the tab window");
  HostExpect(SavePageSamePath(panel.directoryURL.path, downloadsDir),
             @"save panel opens in the download directory (%@)",
             panel.directoryURL.path);
  HostExpect([panel.nameFieldStringValue isEqualToString:filename],
             @"save panel suggests %@ (%@)", filename,
             panel.nameFieldStringValue);
  HostExpect(panel.extensionHidden && panel.allowsOtherFileTypes,
             @"save panel hides the extension and allows other file types");
  HostExpect(panel.accessoryView == nil,
             @"resource save panel has no format accessory view");
  NSArray* types = panel.allowedContentTypes;
  NSString* identifier = [[types.firstObject valueForKey:@"identifier"] description];
  HostExpect(types.count == 1 && [identifier isEqualToString:typeIdentifier],
             @"save panel type is %@ (%@)", typeIdentifier, identifier);
}

static void SavePageCheckFilenameStep(SavePageProbe* probe, NSURL* url,
                                      NSString* path) {
  HostExpect([probe.defaultFilename isEqualToString:path.lastPathComponent],
             @"default filename is %@ (%@)", path.lastPathComponent,
             probe.defaultFilename);
  HostExpect(probe.filenameTimeout == 15.0,
             @"filename completion timeout is 15.0 (%.1f)",
             probe.filenameTimeout);
  HostExpect([probe.filenameSourceURL isEqualToString:url.absoluteString] &&
                 probe.filenameTargetPath.length == 0 &&
                 probe.filenameState == 1,
             @"filename item is the page URL, in progress, with no target");
  HostExpect(probe.filenameTotalBytes > 0,
             @"filename item has a total byte count (%ld)",
             (long)probe.filenameTotalBytes);
}

static void SavePageRunRealPanelCase(HostDelegate* host, SavePageProbe* probe,
                                     NSString* downloadsDir, NSURL* url,
                                     NSString* path, NSString* mimeType,
                                     NSString* typeIdentifier,
                                     dispatch_block_t next) {
  [probe resetCase];
  SavePageExpectControl(@"real");
  ArcWebContents* contents = host.webContents;
  [contents.navigationController load:url initiatorOrigin:nil];
  HostWaitUntil(15, ^BOOL {
    return [contents.contentsMimeType isEqualToString:mimeType] &&
           !contents.isLoading;
  }, ^(BOOL loaded) {
    HostExpect(loaded, @"real-panel case loads as %@", mimeType);
    [contents save];
    HostWaitUntil(10, ^BOOL {
      return probe.defaultFilename != nil && SavePageVisiblePanel() != nil;
    }, ^(BOOL shown) {
      NSSavePanel* panel = SavePageVisiblePanel();
      HostExpect(shown && panel != nil,
                 @"real save panel still appears with the test hook installed");
      if (!panel) {
        next();
        return;
      }
      SavePageCheckFilenameStep(probe, url, path);
      HostExpect(probe.createdCount == 0,
                 @"filename callback precedes onDownloadCreated:");
      SavePageCheckPanel(panel, host, downloadsDir, path.lastPathComponent,
                         typeIdentifier);
      [panel cancel:panel];
      HostAfter(1.0, ^{
        HostExpect(probe.createdCount == 0 && probe.updatedCount == 0,
                   @"cancelling the real save panel sends no download callbacks");
        next();
      });
    });
  });
}

static void SavePageRunSaveCase(HostDelegate* host, SavePageProbe* probe,
                                NSString* logPath, NSString* downloadsDir,
                                NSString* sourceFile, NSURL* url, NSString* path,
                                NSString* mimeType, NSString* savedName,
                                dispatch_block_t next) {
  [probe resetCase];
  NSString* target = [downloadsDir stringByAppendingPathComponent:savedName];
  [NSFileManager.defaultManager removeItemAtPath:target error:nil];
  SavePageExpectControl(target);
  ArcWebContents* contents = host.webContents;
  [contents.navigationController load:url initiatorOrigin:nil];
  HostWaitUntil(15, ^BOOL {
    return [contents.contentsMimeType isEqualToString:mimeType] &&
           !contents.isLoading;
  }, ^(BOOL loaded) {
    HostExpect(loaded, @"%@ loads as %@", path, mimeType);
    NSInteger requestsBefore = SavePageRequestCount(logPath, path);
    NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
    [contents save];
    NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - started;
    HostExpect(elapsed < 0.2, @"save returns immediately (%.3f s)", elapsed);
    HostWaitUntil(15, ^BOOL {
      return probe.completedItem != nil;
    }, ^(BOOL completed) {
      HostLog(@"%@ save events: %@", path, probe.events);
      HostExpect(completed, @"%@ save completes", path);
      SavePageCheckFilenameStep(probe, url, path);
      HostExpect(probe.createdCount == 1 && probe.createdState == 1 &&
                     [probe.createdTargetPath isEqualToString:target],
                 @"created once, in progress, with the chosen target");
      NSUInteger filenameIndex = [probe.events indexOfObject:
          [NSString stringWithFormat:@"filename:%@", path.lastPathComponent]];
      NSUInteger createdIndex = [probe.events indexOfObject:@"created"];
      HostExpect(filenameIndex != NSNotFound && createdIndex != NSNotFound &&
                     filenameIndex < createdIndex,
                 @"save event order is filename, created, updated");
      HostExpect(SavePageVisiblePanel() == nil,
                 @"%@ save completion uses no visible save panel", path);
      NSData* saved = [NSData dataWithContentsOfFile:target];
      NSData* source = [NSData dataWithContentsOfFile:sourceFile];
      HostExpect(saved.length > 0 && [saved isEqualToData:source],
                 @"saved file has the resource bytes");
      NSInteger requestsAfter = SavePageRequestCount(logPath, path);
      NSString* lastRange = SavePageLastRange(logPath, path);
      HostExpect(requestsAfter > requestsBefore &&
                     (lastRange == nil || [lastRange isEqualToString:@"-"]),
                 @"save re-downloads %@ without a Range header (%ld -> %ld, range %@)",
                 path, (long)requestsBefore, (long)requestsAfter, lastRange);
      [NSFileManager.defaultManager removeItemAtPath:target error:nil];
      next();
    });
  });
}

static void SavePageRunCancelCase(HostDelegate* host, SavePageProbe* probe,
                                  NSString* downloadsDir, NSURL* url,
                                  NSString* mimeType, dispatch_block_t next) {
  [probe resetCase];
  SavePageExpectControl(@"cancel");
  ArcWebContents* contents = host.webContents;
  [contents.navigationController load:url initiatorOrigin:nil];
  HostWaitUntil(15, ^BOOL {
    return [contents.contentsMimeType isEqualToString:mimeType] &&
           !contents.isLoading;
  }, ^(BOOL loaded) {
    HostExpect(loaded, @"cancel case loads %@", url.lastPathComponent);
    NSString* defaultDownloads = host.context.preferences.downloadFilePath.path;
    NSArray<NSString*>* baseline = [SavePageCrdownloadFiles(downloadsDir)
        arrayByAddingObjectsFromArray:SavePageCrdownloadFiles(defaultDownloads)];
    [contents save];
    HostWaitUntil(10, ^BOOL {
      return probe.defaultFilename != nil;
    }, ^(BOOL reached) {
      HostExpect(reached, @"cancel case reaches the filename step");
      HostAfter(1.0, ^{
        NSArray<NSString*>* after = [SavePageCrdownloadFiles(downloadsDir)
            arrayByAddingObjectsFromArray:SavePageCrdownloadFiles(defaultDownloads)];
        NSMutableSet<NSString*>* baselineSet =
            [NSMutableSet setWithArray:baseline];
        NSMutableSet<NSString*>* afterSet =
            [NSMutableSet setWithArray:after];
        BOOL restored = [afterSet isEqualToSet:baselineSet];
        HostLog(@"cancel events: %@, crdownload baseline %@ after %@",
                probe.events, baseline, after);
        HostExpect(SavePageVisiblePanel() == nil,
                   @"cancel case uses no visible save panel");
        HostExpect(probe.createdCount == 0 && probe.updatedCount == 0,
                   @"cancelling save sends no download created or updated callback");
        HostExpect(restored,
                   @"cancelling save removes the temporary download file");
        next();
      });
    });
  });
}

static void SavePageRunHTMLCase(HostDelegate* host, SavePageProbe* probe,
                                NSURL* url, dispatch_block_t next) {
  [probe resetCase];
  SavePageExpectControl(@"real");
  ArcWebContents* contents = host.webContents;
  [contents.navigationController load:url initiatorOrigin:nil];
  HostWaitUntil(15, ^BOOL {
    return [contents.contentsMimeType isEqualToString:@"text/html"] &&
           !contents.isLoading;
  }, ^(BOOL loaded) {
    HostExpect(loaded, @"HTML page loads for save");
    [contents save];
    HostWaitUntil(10, ^BOOL {
      return SavePageVisiblePanel() != nil;
    }, ^(BOOL shown) {
      NSSavePanel* panel = SavePageVisiblePanel();
      HostExpect(shown && panel != nil, @"HTML save still shows a save panel");
      if (!panel) {
        next();
        return;
      }
      HostExpect(!panel.allowsOtherFileTypes && panel.accessoryView != nil,
                 @"HTML save keeps its format chooser and fixed type");
      [panel cancel:panel];
      HostAfter(0.5, next);
    });
  });
}

HOST_SCENARIO(save_page) {
  static SavePageProbe* probe;
  probe = [[SavePageProbe alloc] init];
  int port = 18100 + (int)(NSProcessInfo.processInfo.processIdentifier % 500);
  NSString* root = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:@"arc-alive-save-page-%d",
                                                                port]];
  NSString* www = [root stringByAppendingPathComponent:@"www"];
  NSString* logPath = [root stringByAppendingPathComponent:@"requests.log"];
  [NSFileManager.defaultManager createDirectoryAtPath:www
                          withIntermediateDirectories:YES attributes:nil error:nil];
  NSString* clipSource = [[HostTestsDir()
      stringByAppendingPathComponent:@"pages"] stringByAppendingPathComponent:
      @"media_clip.webm"];
  NSString* clip = [www stringByAppendingPathComponent:@"clip.webm"];
  BOOL clipCopied = [NSFileManager.defaultManager copyItemAtPath:clipSource
                                                            toPath:clip
                                                             error:nil];
  HostExpect(clipCopied, @"save-page video fixture is copied");
  NSString* pngBase64 =
      @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
  NSData* png = [[NSData alloc] initWithBase64EncodedString:pngBase64 options:0];
  [png writeToFile:[www stringByAppendingPathComponent:@"image.png"] atomically:YES];
  [@"<!doctype html><title>Save HTML</title><body>html</body>"
      writeToFile:[www stringByAppendingPathComponent:@"page.html"]
       atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = @[
    [HostTestsDir() stringByAppendingPathComponent:@"save_page_server.py"],
    [NSString stringWithFormat:@"%d", port], logPath, www
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launchAndReturnError:nil];
  g_savePageServer = task;

  NSString* downloadsDir = [NSHomeDirectory()
      stringByAppendingPathComponent:@"Downloads"];
  host.context.preferences.promptForDownloadPath = NO;
  [host.context.downloads setDelegate:probe];
  [host.application setFeatureEnabled:2 enabled:YES];
  HostExpect(HostOption(@"arc-alive-test-select-file", nil).length > 0,
             @"save_page runs with --arc-alive-test-select-file");

  NSString* base = [NSString stringWithFormat:@"http://127.0.0.1:%d/", port];
  NSURL* videoURL = [NSURL URLWithString:[base stringByAppendingString:@"clip.webm"]];
  NSURL* imageURL = [NSURL URLWithString:[base stringByAppendingString:@"image.png"]];
  NSURL* htmlURL = [NSURL URLWithString:[base stringByAppendingString:@"page.html"]];
  NSString* token = NSUUID.UUID.UUIDString;
  NSString* videoName = [NSString stringWithFormat:@"saved-video-%@.webm", token];
  NSString* imageName = [NSString stringWithFormat:@"saved-image-%@.png", token];

  NSArray<SavePageStep>* steps = @[
    ^(dispatch_block_t next) {
      SavePageRunRealPanelCase(host, probe, downloadsDir, videoURL,
                               @"/clip.webm", @"video/webm",
                               @"org.webmproject.webm", next);
    },
    ^(dispatch_block_t next) {
      SavePageRunSaveCase(host, probe, logPath, downloadsDir, clip, videoURL,
                          @"/clip.webm", @"video/webm", videoName, next);
    },
    ^(dispatch_block_t next) {
      NSString* imageFile = [www stringByAppendingPathComponent:@"image.png"];
      SavePageRunSaveCase(host, probe, logPath, downloadsDir, imageFile, imageURL,
                          @"/image.png", @"image/png", imageName, next);
    },
    ^(dispatch_block_t next) {
      SavePageRunCancelCase(host, probe, downloadsDir, videoURL,
                            @"video/webm", next);
    },
    ^(dispatch_block_t next) {
      SavePageRunHTMLCase(host, probe, htmlURL, next);
    },
  ];

  HostWaitUntil(10, ^BOOL {
    return probe.initialized && [NSData dataWithContentsOfURL:htmlURL] != nil;
  }, ^(BOOL ready) {
    HostExpect(ready, @"download manager and save-page server are ready");
    SavePageRunSteps(steps, 0, ^{
      [host.application setFeatureEnabled:2 enabled:NO];
      host.context.preferences.promptForDownloadPath = NO;
      NSUInteger expectedRemovals = probe.allItems.count;
      for (ArcDownloadItem* item in probe.allItems) {
        [item remove];
      }
      HostWaitUntil(5, ^BOOL {
        return probe.removedCount >= expectedRemovals;
      }, ^(BOOL removed) {
        HostExpect(removed, @"save-page download items are removed");
        [g_savePageServer terminate];
        done();
      });
    });
  });
}
