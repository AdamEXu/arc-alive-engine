#import "arc/api/ArcCore.h"

#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/memory/raw_ptr.h"
#include "base/scoped_observation.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/cancelable_task_tracker.h"
#include "base/time/time.h"
#include "chrome/browser/history/history_service_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "components/history/core/browser/history_service.h"
#include "components/history/core/browser/history_service_observer.h"
#include "components/history/core/browser/history_types.h"
#include "components/keyed_service/core/service_access_type.h"
#include "components/query_parser/query_parser.h"
#include "net/base/apple/url_conversions.h"
#include "url/gurl.h"

namespace {

constexpr int kTopSitesCount = 20;
constexpr NSInteger kStatusOK = 0;
constexpr NSInteger kStatusUnavailable = 1;

NSDate* DateFromTime(base::Time time) {
  return time.is_null() ? nil : time.ToNSDate();
}

base::Time TimeFromDate(id date) {
  return [date isKindOfClass:[NSDate class]] ? base::Time::FromNSDate(date)
                                             : base::Time();
}

GURL GURLFromValue(id value) {
  if ([value isKindOfClass:[NSURL class]]) {
    return net::GURLWithNSURL(value);
  }
  if ([value isKindOfClass:[NSString class]]) {
    return GURL(base::SysNSStringToUTF8(value));
  }
  return GURL();
}

std::vector<GURL> GURLsFromValue(id value) {
  std::vector<GURL> urls;
  NSArray* items = [value isKindOfClass:[NSArray class]]   ? value
                   : [value isKindOfClass:[NSSet class]]    ? [value allObjects]
                   : value                                  ? @[ value ]
                                                            : @[];
  for (id item in items) {
    GURL url = GURLFromValue(item);
    if (url.is_valid()) {
      urls.push_back(url);
    }
  }
  return urls;
}

history::HistoryService* HistoryForContext(ArcBrowserContext* context) {
  Profile* profile = context.arc_profile;
  if (!profile || profile->IsOffTheRecord()) {
    return nullptr;
  }
  return HistoryServiceFactory::GetForProfile(
      profile, ServiceAccessType::EXPLICIT_ACCESS);
}

}  // namespace

@interface ArcHistoryItem ()
- (instancetype)initArcWithURL:(const GURL&)url
                            id:(int64_t)rowId
                         title:(const std::u16string&)title
                    visitCount:(int)visitCount
                    typedCount:(int)typedCount
                     lastVisit:(base::Time)lastVisit
                     visitTime:(base::Time)visitTime;
@end

@interface ArcHistoryDeletion ()
- (instancetype)initArcWithDeletionInfo:(const history::DeletionInfo&)info;
@end

@interface ArcMostVisitedURL ()
- (instancetype)initArcWithURL:(const GURL&)url
                         title:(const std::u16string&)title;
@end

@interface ArcBrowserContextHistory ()
- (void)arc_historyDeleted:(const history::DeletionInfo&)info;
@end

namespace arc {

class HistoryBridge : public history::HistoryServiceObserver {
 public:
  HistoryBridge(history::HistoryService* service,
                ArcBrowserContextHistory* owner)
      : owner_(owner) {
    observation_.Observe(service);
  }
  HistoryBridge(const HistoryBridge&) = delete;
  HistoryBridge& operator=(const HistoryBridge&) = delete;
  ~HistoryBridge() override = default;

  void OnHistoryDeletions(history::HistoryService* history_service,
                          const history::DeletionInfo& deletion_info) override {
    [owner_ arc_historyDeleted:deletion_info];
  }

  void HistoryServiceBeingDeleted(
      history::HistoryService* history_service) override {
    observation_.Reset();
  }

  base::CancelableTaskTracker& tracker() { return tracker_; }

 private:
  __weak ArcBrowserContextHistory* owner_;
  base::ScopedObservation<history::HistoryService,
                          history::HistoryServiceObserver>
      observation_{this};
  base::CancelableTaskTracker tracker_;
};

}  // namespace arc

@implementation ArcHistoryItem

- (instancetype)initArcWithURL:(const GURL&)url
                            id:(int64_t)rowId
                         title:(const std::u16string&)title
                    visitCount:(int)visitCount
                    typedCount:(int)typedCount
                     lastVisit:(base::Time)lastVisit
                     visitTime:(base::Time)visitTime {
  if ((self = [super init])) {
    _historyID = [@(rowId) stringValue];
    _url = net::NSURLWithGURL(url);
    _urlSpec = base::SysUTF8ToNSString(url.spec());
    _title = base::SysUTF16ToNSString(title);
    _visitCount = visitCount;
    _typedCount = typedCount;
    _lastVisitTime = DateFromTime(lastVisit);
    _visitTime = DateFromTime(visitTime);
  }
  return self;
}

#include "arc/gen/stubs/ArcHistoryItem.inc"

@end

@implementation ArcHistoryDeletion

@synthesize deletedItems = _deletedItems;

- (instancetype)initArcWithDeletionInfo:(const history::DeletionInfo&)info {
  if ((self = [super init])) {
    _isAllHistory = info.IsAllHistory();
    _isFromExpiration = info.is_from_expiration();
    _hasTimeRange = info.time_range().IsValid();
    if (_hasTimeRange) {
      _timeRangeStart = DateFromTime(info.time_range().begin());
      _timeRangeEnd = DateFromTime(info.time_range().end());
    }
    NSMutableArray<ArcHistoryItem*>* items = [NSMutableArray array];
    for (const history::URLRow& row : info.deleted_rows()) {
      [items addObject:[[ArcHistoryItem alloc]
                           initArcWithURL:row.url()
                                       id:row.id()
                                    title:row.title()
                               visitCount:row.visit_count()
                               typedCount:row.typed_count()
                                lastVisit:row.last_visit()
                                visitTime:base::Time()]];
    }
    _deletedItems = items;
    NSMutableSet<NSURL*>* favicons = [NSMutableSet set];
    for (const GURL& url : info.favicon_urls()) {
      if (NSURL* nsurl = net::NSURLWithGURL(url)) {
        [favicons addObject:nsurl];
      }
    }
    _faviconUrls = favicons;
    NSMutableSet<NSURL*>* restrict = [NSMutableSet set];
    if (info.restrict_urls()) {
      for (const GURL& url : *info.restrict_urls()) {
        if (NSURL* nsurl = net::NSURLWithGURL(url)) {
          [restrict addObject:nsurl];
        }
      }
    }
    _restrictUrls = restrict;
    NSMutableArray<NSNumber*>* visitIds = [NSMutableArray array];
    for (history::VisitID visitId : info.deleted_visit_ids()) {
      [visitIds addObject:@(visitId)];
    }
    _deletedVisitIds = visitIds;
  }
  return self;
}

- (NSArray*)deletedItems {
  return _deletedItems ?: @[];
}

#include "arc/gen/stubs/ArcHistoryDeletion.inc"

@end

@implementation ArcMostVisitedURL

- (instancetype)initArcWithURL:(const GURL&)url
                         title:(const std::u16string&)title {
  if ((self = [super init])) {
    _url = net::NSURLWithGURL(url);
    _urlSpec = base::SysUTF8ToNSString(url.spec());
    _title = base::SysUTF16ToNSString(title);
  }
  return self;
}

#include "arc/gen/stubs/ArcMostVisitedURL.inc"

@end

@implementation ArcBrowserContextHistory {
  __weak id<ArcBrowserContextHistoryDelegate> _delegate;
  std::unique_ptr<arc::HistoryBridge> _bridge;
}

- (arc::HistoryBridge*)arc_bridge {
  if (!_bridge) {
    if (history::HistoryService* service = HistoryForContext(self.owner)) {
      _bridge = std::make_unique<arc::HistoryBridge>(service, self);
    }
  }
  return _bridge.get();
}

- (void)setDelegate:(id<ArcBrowserContextHistoryDelegate>)delegate {
  _delegate = delegate;
  [self arc_bridge];
}

- (void)arc_historyDeleted:(const history::DeletionInfo&)info {
  if (arc::IsShuttingDown()) {
    return;
  }
  id<ArcBrowserContextHistoryDelegate> delegate = _delegate;
  if (![delegate respondsToSelector:@selector(browserContext:
                                            didDeleteHistory:)]) {
    return;
  }
  ArcHistoryDeletion* deletion =
      [[ArcHistoryDeletion alloc] initArcWithDeletionInfo:info];
  ArcBrowserContext* context = self.owner;
  [delegate browserContext:context didDeleteHistory:deletion];
}

- (void)addUrlToHistory:(id)history title:(id)title {
  history::HistoryService* service = HistoryForContext(self.owner);
  GURL url = GURLFromValue(history);
  if (!service || !url.is_valid()) {
    return;
  }
  service->AddPage(url, base::Time::Now(), history::SOURCE_BROWSED);
  if ([title isKindOfClass:[NSString class]] && [title length]) {
    service->SetPageTitle(url, base::SysNSStringToUTF16(title));
  }
}

// TODO(arc-alive): spec-questions.md Q31 (status values; 0 = done here).
- (void)deleteUrlsFromHistory:(id)history
                   completion:(void (^)(NSInteger))completion {
  void (^callback)(NSInteger) = [completion copy];
  history::HistoryService* service = HistoryForContext(self.owner);
  std::vector<GURL> urls = GURLsFromValue(history);
  NSInteger status = service ? kStatusOK : kStatusUnavailable;
  if (service && !urls.empty()) {
    service->DeleteURLs(urls);
  }
  ArcPostCompletion(callback, ^{
    callback(status);
  });
}

// TODO(arc-alive): spec-questions.md Q32 (argument of expireHistory:).
- (void)expireHistory:(id)expireHistory
           completion:(void (^)(NSInteger))completion {
  void (^callback)(NSInteger) = [completion copy];
  arc::HistoryBridge* bridge = [self arc_bridge];
  history::HistoryService* service = HistoryForContext(self.owner);
  if (!service || !bridge) {
    ArcPostCompletion(callback, ^{
      callback(kStatusUnavailable);
    });
    return;
  }
  std::set<GURL> restrict_urls;
  base::Time begin;
  base::Time end = base::Time::Max();
  if ([expireHistory isKindOfClass:[ArcHistoryQueryOptions class]]) {
    ArcHistoryQueryOptions* options = expireHistory;
    begin = TimeFromDate(options.beginTime);
    if (options.endTime) {
      end = TimeFromDate(options.endTime);
    }
  } else if ([expireHistory isKindOfClass:[NSDate class]]) {
    end = TimeFromDate(expireHistory);
  } else {
    for (const GURL& url : GURLsFromValue(expireHistory)) {
      restrict_urls.insert(url);
    }
  }
  service->ExpireHistoryBetween(restrict_urls, std::nullopt, begin, end,
                                /*user_initiated=*/true,
                                base::BindOnce(^{
                                  ArcPostCompletion(callback, ^{
                                    callback(kStatusOK);
                                  });
                                }),
                                &bridge->tracker());
}

- (void)getTopSitesFromHistory:(void (^)(NSArray*))history {
  void (^callback)(NSArray*) = [history copy];
  arc::HistoryBridge* bridge = [self arc_bridge];
  history::HistoryService* service = HistoryForContext(self.owner);
  if (!service || !bridge) {
    ArcPostCompletion(callback, ^{
      callback(@[]);
    });
    return;
  }
  service->QueryMostVisitedURLs(
      kTopSitesCount,
      base::BindOnce(^(history::MostVisitedURLList sites) {
        NSMutableArray<ArcMostVisitedURL*>* result = [NSMutableArray array];
        for (const history::MostVisitedURL& site : sites) {
          [result addObject:[[ArcMostVisitedURL alloc]
                                initArcWithURL:site.url
                                         title:site.title]];
        }
        ArcPostCompletion(callback, ^{
          callback(result);
        });
      }),
      &bridge->tracker());
}

- (void)searchHistory:(ArcHistoryQueryOptions*)searchHistory
           completion:(void (^)(NSArray*))completion {
  void (^callback)(NSArray*) = [completion copy];
  arc::HistoryBridge* bridge = [self arc_bridge];
  history::HistoryService* service = HistoryForContext(self.owner);
  if (!service || !bridge) {
    ArcPostCompletion(callback, ^{
      callback(@[]);
    });
    return;
  }
  history::QueryOptions options;
  options.begin_time = TimeFromDate(searchHistory.beginTime);
  options.end_time = TimeFromDate(searchHistory.endTime);
  options.max_count = searchHistory ? searchHistory.maxResults : 0;
  // TODO(arc-alive): spec-questions.md Q34 (duplicateHandlingPolicy and
  // matchingAlgorithm are taken to be Chromium's QueryOptions values).
  NSInteger policy = searchHistory.duplicateHandlingPolicy;
  if (policy >= history::QueryOptions::REMOVE_ALL_DUPLICATES &&
      policy <= history::QueryOptions::KEEP_ALL_DUPLICATES) {
    options.duplicate_policy =
        static_cast<history::QueryOptions::DuplicateHandling>(policy);
  }
  if (searchHistory.matchingAlgorithm == 1) {
    options.matching_algorithm =
        query_parser::MatchingAlgorithm::ALWAYS_PREFIX_SEARCH;
  }
  std::u16string text =
      base::SysNSStringToUTF16(searchHistory.searchText ?: @"");
  service->QueryHistory(
      text, options, base::BindOnce(^(history::QueryResults results) {
        NSMutableArray<ArcHistoryItem*>* items = [NSMutableArray array];
        for (const history::URLResult& row : results) {
          [items addObject:[[ArcHistoryItem alloc]
                               initArcWithURL:row.url()
                                           id:row.id()
                                        title:row.title()
                                   visitCount:row.visit_count()
                                   typedCount:row.typed_count()
                                    lastVisit:row.last_visit()
                                    visitTime:row.visit_time()]];
        }
        ArcPostCompletion(callback, ^{
          callback(items);
        });
      }),
      &bridge->tracker());
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  return [other isKindOfClass:[ArcBrowserContextHistory class]] &&
         [((ArcBrowserContextHistory*)other).owner isEqual:self.owner];
}

- (NSUInteger)hash {
  return self.owner.hash;
}

#include "arc/gen/stubs/ArcBrowserContextHistory.inc"

@end
