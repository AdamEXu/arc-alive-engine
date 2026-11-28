// Downloads (spec: Downloads area; runtime-observations.md 7.3, 7.5, 7.6,
// 9.2): manager initialization, created/updated/removed callbacks, filename
// chosen by the app with ArcFeature 2, ArcDownloadItem getters.

#import "host.h"

@interface DownloadsProbe : NSObject <ArcBrowserContextDownloadsDelegate>
@property(nonatomic) BOOL initialized;
@property(nonatomic) NSUInteger initialItemCount;
@property(nonatomic) BOOL created;
@property(nonatomic) NSInteger createdState;
@property(nonatomic) BOOL createdPaused;
@property(nonatomic, strong) NSArray* initialItems;
@property(nonatomic) BOOL removed;
@property(nonatomic, copy) NSString* defaultFilename;
@property(nonatomic) double timeout;
@property(nonatomic, copy) NSString* chosenPath;
@property(nonatomic, strong) ArcDownloadItem* completedItem;
@property(nonatomic, strong) NSMutableSet<NSNumber*>* states;
@end

@implementation DownloadsProbe

- (void)browserContext:(ArcBrowserContext*)browserContext
    downloadManagerInitializedWithItems:(NSArray*)items {
  HostLog(@"<- downloadManagerInitializedWithItems: %lu", (unsigned long)items.count);
  BOOL allItems = YES;
  for (id item in items) {
    allItems = allItems && [item isKindOfClass:[ArcDownloadItem class]];
  }
  HostExpect(!self.initialized && allItems,
             @"downloadManagerInitializedWithItems: once, ArcDownloadItem elements");
  self.initialized = YES;
  self.initialItemCount = items.count;
  self.initialItems = items;
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadCreated:(ArcDownloadItem*)downloadCreated {
  HostLog(@"<- onDownloadCreated: %@ state %ld", downloadCreated.id,
          (long)downloadCreated.currentState);
  if (!self.created) {
    self.createdState = downloadCreated.currentState;
    self.createdPaused = downloadCreated.isPaused;
  }
  self.created = YES;
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadUpdated:(ArcDownloadItem*)downloadUpdated {
  [self.states addObject:@(downloadUpdated.currentState)];
  if (downloadUpdated.currentState == 2 && !self.completedItem) {
    HostLog(@"<- onDownloadUpdated: complete, %@", downloadUpdated.targetPath);
    self.completedItem = downloadUpdated;
  }
}

- (void)browserContext:(ArcBrowserContext*)browserContext
     onDownloadRemoved:(ArcDownloadItem*)downloadRemoved {
  HostLog(@"<- onDownloadRemoved: %@", downloadRemoved.id);
  self.removed = [downloadRemoved.id isEqual:self.completedItem.id];
}

- (void)browserContext:(ArcBrowserContext*)browserContext
    onDeterminingFilename:(ArcDownloadItem*)determiningFilename
          defaultFilename:(NSString*)defaultFilename
        completionTimeout:(double)completionTimeout
               completion:(void (^)(NSString*))completion {
  HostLog(@"<- onDeterminingFilename: %@ timeout %.1f targetPath \"%@\"",
          defaultFilename, completionTimeout, determiningFilename.targetPath);
  self.defaultFilename = defaultFilename;
  self.timeout = completionTimeout;
  completion(self.chosenPath);
}

@end

HOST_SCENARIO(downloads) {
  static DownloadsProbe* probe;
  probe = [[DownloadsProbe alloc] init];
  probe.states = [NSMutableSet set];
  NSString* profile = HostOption(@"host-profile-path", NSTemporaryDirectory());
  NSString* base = profile.stringByDeletingLastPathComponent;
  NSString* site = [base stringByAppendingPathComponent:@"testsite"];
  NSString* downloadsDir = [base stringByAppendingPathComponent:@"downloads"];
  [NSFileManager.defaultManager createDirectoryAtPath:site
                          withIntermediateDirectories:YES attributes:nil error:nil];
  [NSFileManager.defaultManager createDirectoryAtPath:downloadsDir
                          withIntermediateDirectories:YES attributes:nil error:nil];
  NSString* source = [site stringByAppendingPathComponent:@"file.bin"];
  NSMutableData* data = [NSMutableData dataWithLength:300000];
  memset(data.mutableBytes, 'a', data.length);
  [data writeToFile:source atomically:YES];
  probe.chosenPath = [downloadsDir stringByAppendingPathComponent:
      [NSString stringWithFormat:@"%@-file.bin", NSUUID.UUID.UUIDString]];

  ArcBrowserApplication* app = host.application;
  ArcBrowserContextDownloads* downloads = host.context.downloads;
  [downloads setDelegate:probe];
  HostWaitUntil(10, ^{ return probe.initialized; }, ^(BOOL initialized) {
    HostExpect(initialized, @"downloadManagerInitializedWithItems: arrives");
    HostLog(@"initial download items: %lu (more than 0 after a previous run)",
            (unsigned long)probe.initialItemCount);
    for (ArcDownloadItem* existing in probe.initialItems) {
      if (![existing.sourceURL hasPrefix:@"file:"]) {
        continue;
      }
      HostExpect(existing.currentState == 2 && [existing.id length] == 36 &&
                     [existing.targetPath hasPrefix:@"/"] &&
                     [existing.sourceURL isKindOfClass:[NSString class]] &&
                     existing.completedBytes == existing.totalBytes &&
                     existing.currentSpeed == 0 &&
                     existing.remainingTimeInSeconds == -1 &&
                     [existing.startTime isKindOfClass:[NSDate class]] &&
                     existing.webContents == nil,
                 @"persisted item %@ has stock values", existing.id);
    }
    [app setFeatureEnabled:2 enabled:YES];
    NSError* error = nil;
    [downloads startDownload:[NSURL fileURLWithPath:source] error:&error];
    HostExpect(error == nil, @"startDownload:error: accepts a file URL (%@)", error);
    HostWaitUntil(20, ^{ return (BOOL)(probe.completedItem != nil); }, ^(BOOL completed) {
      HostExpect(completed, @"download reaches currentState 2");
      HostExpect(probe.created, @"onDownloadCreated: sent");
      HostExpect([probe.defaultFilename isEqualToString:@"file.bin"] &&
                     probe.timeout == 15.0,
                 @"onDeterminingFilename: file.bin, 15.0 (got %@, %.1f)",
                 probe.defaultFilename, probe.timeout);
      ArcDownloadItem* item = probe.completedItem;
      HostExpect([item.targetPath isEqualToString:probe.chosenPath],
                 @"targetPath is the app's choice (%@)", item.targetPath);
      NSDictionary* attributes =
          [NSFileManager.defaultManager attributesOfItemAtPath:probe.chosenPath error:nil];
      HostExpect([attributes fileSize] == data.length &&
                     item.completedBytes == (NSInteger)data.length,
                 @"file written, completedBytes %ld", (long)item.completedBytes);
      HostExpect([item.id isKindOfClass:[NSString class]] && [item.id length] == 36,
                 @"id is a UUID string (%@)", item.id);
      HostExpect([item.sourceURL isKindOfClass:[NSString class]] &&
                     [item.sourceURL hasPrefix:@"file://"],
                 @"sourceURL is an NSString (%@)", item.sourceURL);
      HostExpect([item.startTime isKindOfClass:[NSDate class]], @"startTime is an NSDate");
      HostExpect(item.isDone && !item.isPaused, @"isDone, not paused");
      HostExpect([probe.states containsObject:@2], @"updated with state 2");
      HostExpect(item.currentSpeed == 0 && item.remainingTimeInSeconds == -1 &&
                     item.totalBytes == item.completedBytes && item.webContents == nil,
                 @"completed item: speed 0, remaining -1, total = completed, no web contents");
      HostExpect(probe.createdState == 1 && !probe.createdPaused,
                 @"onDownloadCreated: currentState 1, not paused (got %ld)",
                 (long)probe.createdState);
      // The first download is kept so that the next launch lists it in
      // downloadManagerInitializedWithItems:; a second one is removed.
      probe.completedItem = nil;
      probe.chosenPath = [downloadsDir stringByAppendingPathComponent:
          [NSString stringWithFormat:@"%@-removed.bin", NSUUID.UUID.UUIDString]];
      [downloads startDownload:[NSURL fileURLWithPath:source] error:nil];
      HostWaitUntil(20, ^{ return (BOOL)(probe.completedItem != nil); }, ^(BOOL second) {
        HostExpect(second, @"second download completes");
        [app setFeatureEnabled:2 enabled:NO];
        [probe.completedItem remove];
        HostWaitUntil(5, ^{ return probe.removed; }, ^(BOOL removed) {
          HostExpect(removed, @"onDownloadRemoved: for the removed item");
          done();
        });
      });
    });
  });
}
