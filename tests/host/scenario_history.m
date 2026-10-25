// History (spec: History area): add, search, top sites, delete with the
// didDeleteHistory: callback, expire.

#import "host.h"

@interface HistoryProbe : NSObject <ArcBrowserContextHistoryDelegate>
@property(nonatomic, strong) NSMutableArray<ArcHistoryDeletion*>* deletions;
@end

@implementation HistoryProbe

- (void)browserContext:(ArcBrowserContext*)browserContext
      didDeleteHistory:(ArcHistoryDeletion*)deleteHistory {
  HostLog(@"<- didDeleteHistory: %lu items, all %d, expiration %d",
          (unsigned long)deleteHistory.deletedItems.count, deleteHistory.isAllHistory,
          deleteHistory.isFromExpiration);
  [self.deletions addObject:deleteHistory];
}

@end

static BOOL AllOfClass(NSArray* items, Class cls) {
  for (id item in items) {
    if (![item isKindOfClass:cls]) {
      return NO;
    }
  }
  return YES;
}

HOST_SCENARIO(history) {
  static HistoryProbe* probe;
  probe = [[HistoryProbe alloc] init];
  probe.deletions = [NSMutableArray array];
  ArcBrowserContextHistory* history = host.context.history;
  [history setDelegate:probe];
  NSURL* url = [NSURL URLWithString:@"https://arc-alive.test/history-check"];
  NSString* title = @"arc-alive history check";
  [history addUrlToHistory:url title:title];

  ArcHistoryQueryOptions* query = [[ArcHistoryQueryOptions alloc] init];
  query.searchText = title;
  query.maxResults = 10;
  HostAfter(1.0, ^{
    [history searchHistory:query completion:^(NSArray* items) {
      HostExpect(AllOfClass(items, [ArcHistoryItem class]), @"search results are ArcHistoryItem");
      ArcHistoryItem* item = items.firstObject;
      HostExpect(items.count == 1 && [item.url isEqual:url] &&
                     [item.title isEqualToString:title] && item.visitCount >= 1 &&
                     [item.lastVisitTime isKindOfClass:[NSDate class]] &&
                     item.historyID.length > 0,
                 @"added URL found by searchHistory: (%lu results)",
                 (unsigned long)items.count);
      ArcHistoryQueryOptions* all = [[ArcHistoryQueryOptions alloc] init];
      [history searchHistory:all completion:^(NSArray* everything) {
        HostLog(@"searchHistory: all -> %lu items (the loaded page is recorded "
                @"only once tab helpers are attached)", (unsigned long)everything.count);
        [history getTopSitesFromHistory:^(NSArray* sites) {
          HostExpect([sites isKindOfClass:[NSArray class]] &&
                         AllOfClass(sites, [ArcMostVisitedURL class]),
                     @"getTopSitesFromHistory: gives ArcMostVisitedURL (%lu)",
                     (unsigned long)sites.count);
          BOOL listed = NO;
          for (ArcMostVisitedURL* site in sites) {
            listed = listed || [site.url isEqual:url];
          }
          HostExpect(listed, @"top sites include the added URL");
          NSArray* engagement = [host.context.metrics getAllSiteEngagementDetails];
          BOOL engagementOK = [engagement isKindOfClass:[NSArray class]] &&
                              AllOfClass(engagement, [ArcSiteEngagementDetails class]);
          for (ArcSiteEngagementDetails* details in engagement) {
            engagementOK = engagementOK && [details.url isKindOfClass:[NSURL class]];
          }
          HostExpect(engagementOK,
                     @"getAllSiteEngagementDetails: ArcSiteEngagementDetails with NSURL (%lu)",
                     (unsigned long)engagement.count);
          [history deleteUrlsFromHistory:@[ url ] completion:^(NSInteger status) {
            HostExpect(status == 0, @"deleteUrlsFromHistory: status 0");
            HostWaitUntil(5, ^{ return (BOOL)(probe.deletions.count > 0); }, ^(BOOL deleted) {
              ArcHistoryDeletion* deletion = probe.deletions.firstObject;
              ArcHistoryItem* gone = deletion.deletedItems.firstObject;
              HostExpect(deleted && !deletion.isAllHistory &&
                             AllOfClass(deletion.deletedItems, [ArcHistoryItem class]) &&
                             [gone.url isEqual:url],
                         @"didDeleteHistory: lists the deleted URL");
              [history searchHistory:query completion:^(NSArray* after) {
                HostExpect(after.count == 0, @"deleted URL no longer found");
                [history addUrlToHistory:url title:title];
                ArcHistoryQueryOptions* range = [[ArcHistoryQueryOptions alloc] init];
                range.beginTime = [NSDate dateWithTimeIntervalSinceNow:-60];
                [history expireHistory:range completion:^(NSInteger expireStatus) {
                  HostExpect(expireStatus == 0, @"expireHistory: status 0");
                  done();
                }];
              }];
            });
          }];
        }];
      }];
    }];
  });
}
