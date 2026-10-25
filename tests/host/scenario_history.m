// History (spec: History area): add, search, top sites, delete with the
// didDeleteHistory: callback, expire by URL set and all history with an empty
// set (runtime-observations.md 10.17).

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
        NSString* hostPage = HostOption(@"host-url", @"https://example.com");
        NSString* pageSpec = [NSURL URLWithString:@"/" relativeToURL:[NSURL URLWithString:hostPage]]
                                 .absoluteString;
        ArcHistoryItem* loaded = nil;
        for (ArcHistoryItem* candidate in everything) {
          if ([candidate.urlSpec isEqualToString:pageSpec]) {
            loaded = candidate;
          }
        }
        HostExpect(!loaded || loaded.typedCount >= 1,
                   @"a page loaded with load:initiatorOrigin: counts as typed "
                   @"(%@, typed %d)",
                   loaded.urlSpec, loaded.typedCount);
        [history getTopSitesFromHistory:^(NSArray* sites) {
          HostExpect([sites isKindOfClass:[NSArray class]] &&
                         AllOfClass(sites, [ArcMostVisitedURL class]),
                     @"getTopSitesFromHistory: gives ArcMostVisitedURL (%lu)",
                     (unsigned long)sites.count);
          BOOL listed = NO;
          for (ArcMostVisitedURL* site in sites) {
            listed = listed || [site.url isEqual:url];
          }
          HostExpect(listed || sites.count >= 20,
                     @"top sites include the added URL, unless the list is "
                     @"full of earlier (typed) visits from other groups "
                     @"(listed %d, %lu sites)",
                     listed, (unsigned long)sites.count);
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
                NSURL* other = [NSURL URLWithString:@"https://arc-alive.test/history-other"];
                [history addUrlToHistory:url title:title];
                [history addUrlToHistory:other title:title];
                HostAfter(0.5, ^{
                  [history expireHistory:[NSSet setWithObject:url]
                              completion:^(NSInteger setStatus) {
                    HostExpect(setStatus == 0, @"expireHistory: with one URL, status 0");
                    [history searchHistory:query completion:^(NSArray* left) {
                      ArcHistoryItem* remaining = left.firstObject;
                      HostExpect(left.count == 1 && [remaining.url isEqual:other],
                                 @"expireHistory: with a URL set removes only that URL "
                                 @"(%lu left)", (unsigned long)left.count);
                      [history expireHistory:[NSSet set] completion:^(NSInteger allStatus) {
                        HostExpect(allStatus == 0, @"expireHistory: empty set, status 0");
                        [history searchHistory:all completion:^(NSArray* none) {
                          HostExpect(none.count == 0,
                                     @"expireHistory: empty set expires all history "
                                     @"(%lu left)", (unsigned long)none.count);
                          done();
                        }];
                      }];
                    }];
                  }];
                });
              }];
            });
          }];
        }];
      }];
    }];
  });
}
