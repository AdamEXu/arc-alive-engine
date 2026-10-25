#import "arc/core/arc_dh_metrics.h"

#include <vector>

#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "chrome/browser/engagement/site_engagement_service_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "components/site_engagement/content/site_engagement_service.h"
#include "net/base/apple/url_conversions.h"

@interface ArcSiteEngagementDetails ()
- (instancetype)initArcWithURL:(NSURL*)url score:(double)score;
@end

@implementation ArcSiteEngagementDetails

- (instancetype)initArcWithURL:(NSURL*)url score:(double)score {
  if ((self = [super init])) {
    _url = url;
    _score = score;
  }
  return self;
}

#include "arc/gen/stubs/ArcSiteEngagementDetails.inc"

@end

@implementation ArcMetrics {
  __weak ArcBrowserContext* _context;
}

- (instancetype)initArcWithContext:(ArcBrowserContext*)context {
  if ((self = [super init])) {
    _context = context;
  }
  return self;
}

- (NSArray<ArcSiteEngagementDetails*>*)getAllSiteEngagementDetails {
  Profile* profile = _context.arc_profile;
  site_engagement::SiteEngagementService* service =
      profile ? site_engagement::SiteEngagementServiceFactory::GetForProfile(
                    profile)
              : nullptr;
  NSMutableArray<ArcSiteEngagementDetails*>* result = [NSMutableArray array];
  if (!service) {
    return result;
  }
  for (const site_engagement::mojom::SiteEngagementDetails& details :
       service->GetAllDetails()) {
    NSURL* url = net::NSURLWithGURL(details.origin);
    if (url) {
      [result addObject:[[ArcSiteEngagementDetails alloc]
                            initArcWithURL:url
                                     score:details.total_score]];
    }
  }
  return result;
}

#include "arc/gen/stubs/ArcMetrics.inc"

@end
