#import "arc/core/arc_br_cookies.h"

#include <string>
#include <vector>

#import "arc/core/arc_stub_support.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/logging.h"
#include "base/strings/sys_string_conversions.h"
#include "base/time/time.h"
#include "chrome/browser/profiles/profile.h"
#include "content/public/browser/storage_partition.h"
#include "net/base/apple/url_conversions.h"
#include "net/cookies/canonical_cookie.h"
#include "net/cookies/cookie_access_result.h"
#include "net/cookies/cookie_constants.h"
#include "net/cookies/cookie_inclusion_status.h"
#include "net/cookies/cookie_options.h"
#include "net/cookies/cookie_partition_key_collection.h"
#include "services/network/public/mojom/cookie_manager.mojom.h"
#include "url/gurl.h"

namespace arc {
namespace {

GURL URLFromArgument(id url) {
  if ([url isKindOfClass:[NSURL class]]) {
    return net::GURLWithNSURL(url);
  }
  if ([url isKindOfClass:[NSString class]]) {
    return GURL(base::SysNSStringToUTF8(url));
  }
  return GURL();
}

network::mojom::CookieManager* CookieManager(Profile* profile) {
  if (!profile) {
    return nullptr;
  }
  return profile->GetDefaultStoragePartition()
      ->GetCookieManagerForBrowserProcess();
}

// ArcCookie.sameSite is net::CookieSameSite + 1 (runtime-observations.md
// 10.11).
net::CookieSameSite SameSiteFromInteger(NSInteger value) {
  switch (value) {
    case 1:
      return net::CookieSameSite::NO_RESTRICTION;
    case 2:
      return net::CookieSameSite::LAX_MODE;
    case 3:
      return net::CookieSameSite::STRICT_MODE;
    default:
      return net::CookieSameSite::UNSPECIFIED;
  }
}

NSInteger IntegerFromSameSite(net::CookieSameSite value) {
  switch (value) {
    case net::CookieSameSite::NO_RESTRICTION:
      return 1;
    case net::CookieSameSite::LAX_MODE:
      return 2;
    case net::CookieSameSite::STRICT_MODE:
      return 3;
    case net::CookieSameSite::UNSPECIFIED:
      return 0;
  }
  return 0;
}

ArcCookie* ArcCookieFromCanonical(const net::CanonicalCookie& cookie) {
  ArcCookie* result = [[ArcCookie alloc] init];
  result.name = base::SysUTF8ToNSString(cookie.Name());
  result.value = base::SysUTF8ToNSString(cookie.Value());
  result.domain = base::SysUTF8ToNSString(cookie.Domain());
  result.path = base::SysUTF8ToNSString(cookie.Path());
  result.hostOnly = cookie.IsHostCookie();
  result.httpOnly = cookie.IsHttpOnly();
  result.secure = cookie.SecureAttribute();
  result.session = !cookie.IsPersistent();
  result.expirationDate = cookie.IsPersistent()
                              ? cookie.ExpiryDate().InSecondsFSinceUnixEpoch()
                              : 0;
  result.sameSite = IntegerFromSameSite(cookie.SameSite());
  return result;
}

}  // namespace

void GetCookies(Profile* profile, id url, void (^completion)(NSArray*)) {
  void (^callback)(NSArray*) = [completion copy];
  network::mojom::CookieManager* manager = CookieManager(profile);
  GURL gurl = URLFromArgument(url);
  if (!manager || (url && !gurl.is_valid())) {
    ArcPostCompletion(callback, ^{
      callback(@[]);
    });
    return;
  }
  if (!url) {
    manager->GetAllCookies(
        base::BindOnce(^(const std::vector<net::CanonicalCookie>& cookies) {
          NSMutableArray<ArcCookie*>* result = [NSMutableArray array];
          for (const net::CanonicalCookie& cookie : cookies) {
            [result addObject:ArcCookieFromCanonical(cookie)];
          }
          ArcPostCompletion(callback, ^{
            callback(result);
          });
        }));
    return;
  }
  manager->GetCookieList(
      gurl, net::CookieOptions::MakeAllInclusive(),
      net::CookiePartitionKeyCollection(),
      base::BindOnce(^(const net::CookieAccessResultList& included,
                       const net::CookieAccessResultList& excluded) {
        NSMutableArray<ArcCookie*>* result = [NSMutableArray array];
        for (const net::CookieWithAccessResult& entry : included) {
          [result addObject:ArcCookieFromCanonical(entry.cookie)];
        }
        ArcPostCompletion(callback, ^{
          callback(result);
        });
      }));
}

void SetCookie(Profile* profile, id url, ArcCookie* cookie) {
  network::mojom::CookieManager* manager = CookieManager(profile);
  GURL gurl = URLFromArgument(url);
  if (!manager || !cookie || !gurl.is_valid()) {
    return;
  }
  base::Time now = base::Time::Now();
  base::Time expiry =
      cookie.session || cookie.expirationDate <= 0
          ? base::Time()
          : base::Time::FromSecondsSinceUnixEpoch(cookie.expirationDate);
  std::string domain = base::SysNSStringToUTF8(cookie.domain ?: @"");
  if (cookie.hostOnly) {
    domain.clear();
  }
  net::CookieInclusionStatus status;
  std::unique_ptr<net::CanonicalCookie> canonical =
      net::CanonicalCookie::CreateSanitizedCookie(
          gurl, base::SysNSStringToUTF8(cookie.name ?: @""),
          base::SysNSStringToUTF8(cookie.value ?: @""), domain,
          base::SysNSStringToUTF8(cookie.path ?: @""), now, expiry, now,
          cookie.secure, cookie.httpOnly, SameSiteFromInteger(cookie.sameSite),
          net::COOKIE_PRIORITY_DEFAULT, std::nullopt, &status);
  if (!canonical) {
    LOG(WARNING) << "ArcCore: setCookie rejected for " << gurl.spec();
    return;
  }
  manager->SetCanonicalCookie(*canonical, gurl,
                              net::CookieOptions::MakeAllInclusive(),
                              base::DoNothing());
}

void RemoveCookie(Profile* profile, id url, id name) {
  network::mojom::CookieManager* manager = CookieManager(profile);
  GURL gurl = URLFromArgument(url);
  if (!manager || !gurl.is_valid()) {
    return;
  }
  auto filter = network::mojom::CookieDeletionFilter::New();
  filter->url = gurl;
  if ([name isKindOfClass:[NSString class]]) {
    filter->cookie_name = base::SysNSStringToUTF8(name);
  }
  manager->DeleteCookies(std::move(filter), base::DoNothing());
}

void DeleteAllCookies(Profile* profile, void (^completion)(NSUInteger)) {
  void (^callback)(NSUInteger) = [completion copy];
  network::mojom::CookieManager* manager = CookieManager(profile);
  if (!manager) {
    ArcPostCompletion(callback, ^{
      callback(0);
    });
    return;
  }
  manager->DeleteCookies(network::mojom::CookieDeletionFilter::New(),
                         base::BindOnce(^(uint32_t deleted) {
                           ArcPostCompletion(callback, ^{
                             callback(deleted);
                           });
                         }));
}

}  // namespace arc
