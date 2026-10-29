#import "arc/core/arc_br_favicons.h"

#import "arc/core/arc_stub_support.h"
#include "base/functional/bind.h"
#include "base/hash/sha1.h"
#include "base/memory/ref_counted_memory.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/cancelable_task_tracker.h"
#include "base/task/thread_pool.h"
#include "chrome/browser/favicon/favicon_service_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "components/favicon/core/favicon_service.h"
#include "arc/core/arc_url_alias.h"
#include "components/favicon_base/favicon_types.h"
#include "net/base/apple/url_conversions.h"
#include "ui/gfx/image/image.h"
#include "url/gurl.h"

namespace arc {
namespace {

GURL URLFromArgument(id url) {
  if ([url isKindOfClass:[NSURL class]]) {
    return AliasURLToChrome(net::GURLWithNSURL(url));
  }
  if ([url isKindOfClass:[NSString class]]) {
    return AliasURLToChrome(GURL(base::SysNSStringToUTF8(url)));
  }
  return GURL();
}

base::CancelableTaskTracker* Tracker() {
  static base::NoDestructor<base::CancelableTaskTracker> tracker;
  return tracker.get();
}

favicon::FaviconService* Service(Profile* profile) {
  return profile ? FaviconServiceFactory::GetForProfile(
                       profile, ServiceAccessType::EXPLICIT_ACCESS)
                 : nullptr;
}

// Read as a bit mask over Chromium's IconType order (1 favicon, 2 touch icon,
// 4 precomposed touch icon, 8 web manifest icon), 0 meaning all. Chromium 156
// IconType is a plain enum (1 to 4, runtime-observations.md 10.14), so a
// single type value 3 or 4 would be misread here.
favicon_base::IconTypeSet IconTypesFromMask(NSInteger mask) {
  favicon_base::IconTypeSet types;
  int bit = 0;
  for (favicon_base::IconType type :
       {favicon_base::IconType::kFavicon, favicon_base::IconType::kTouchIcon,
        favicon_base::IconType::kTouchPrecomposedIcon,
        favicon_base::IconType::kWebManifestIcon}) {
    if (!mask || (mask & (1 << bit))) {
      types.insert(type);
    }
    ++bit;
  }
  return types;
}

favicon_base::IconType IconTypeFromValue(NSInteger value) {
  favicon_base::IconTypeSet types = IconTypesFromMask(value);
  return types.size() == 1 ? *types.begin() : favicon_base::IconType::kFavicon;
}

NSData* DataFromBitmap(const favicon_base::FaviconRawBitmapResult& result) {
  if (!result.is_valid()) {
    return nil;
  }
  return [NSData dataWithBytes:result.bitmap_data->front()
                        length:result.bitmap_data->size()];
}

void GetRawFavicon(Profile* profile,
                   id pageURL,
                   NSInteger iconTypes,
                   NSInteger sizeInPixels,
                   BOOL fallbackToHost,
                   void (^done)(NSData*)) {
  favicon::FaviconService* service = Service(profile);
  GURL url = URLFromArgument(pageURL);
  if (!service || !url.is_valid()) {
    ArcPostToMain(^{
      done(nil);
    });
    return;
  }
  service->GetRawFaviconForPageURL(
      url, IconTypesFromMask(iconTypes), static_cast<int>(sizeInPixels),
      fallbackToHost,
      base::BindOnce(^(const favicon_base::FaviconRawBitmapResult& result) {
        NSData* data = DataFromBitmap(result);
        ArcPostToMain(^{
          done(data);
        });
      }),
      Tracker());
}

}  // namespace

void GetFavicon(Profile* profile, id pageURL, void (^completion)(NSImage*)) {
  void (^callback)(NSImage*) = [completion copy];
  favicon::FaviconService* service = Service(profile);
  GURL url = URLFromArgument(pageURL);
  if (UsesProductFavicon(url)) {
    NSImage* icon = NSApp.applicationIconImage;
    ArcPostCompletion(callback, ^{
      callback(icon);
    });
    return;
  }
  if (!service || !url.is_valid()) {
    ArcPostCompletion(callback, ^{
      callback(nil);
    });
    return;
  }
  service->GetFaviconImageForPageURL(
      url,
      base::BindOnce(^(const favicon_base::FaviconImageResult& result) {
        NSImage* image =
            result.image.IsEmpty() ? nil : result.image.ToNSImage();
        ArcPostCompletion(callback, ^{
          callback(image);
        });
      }),
      Tracker());
}

void GetSizedFavicon(Profile* profile,
                     id pageURL,
                     NSInteger iconTypes,
                     NSInteger sizeInPixels,
                     BOOL fallbackToHost,
                     void (^completion)(NSImage*)) {
  void (^callback)(NSImage*) = [completion copy];
  GetRawFavicon(profile, pageURL, iconTypes, sizeInPixels, fallbackToHost,
                ^(NSData* data) {
                  if (callback) {
                    callback(data ? [[NSImage alloc] initWithData:data] : nil);
                  }
                });
}

static NSURL* WriteFaviconTempFile(NSData* data) {
  std::string digest = base::HexEncodeLower(base::SHA1HashString(
      std::string_view(static_cast<const char*>(data.bytes), data.length)));
  NSString* name = [NSString
      stringWithFormat:@"arc-favicon-%s.png", digest.c_str()];
  NSString* path =
      [NSTemporaryDirectory() stringByAppendingPathComponent:name];
  if (![NSFileManager.defaultManager fileExistsAtPath:path] &&
      ![data writeToFile:path atomically:YES]) {
    return nil;
  }
  return [NSURL fileURLWithPath:path];
}

void GetFaviconTempFile(Profile* profile,
                        id pageURL,
                        NSInteger iconTypes,
                        NSInteger sizeInPixels,
                        BOOL fallbackToHost,
                        void (^completion)(NSURL*)) {
  void (^callback)(NSURL*) = [completion copy];
  GetRawFavicon(profile, pageURL, iconTypes, sizeInPixels, fallbackToHost,
                ^(NSData* data) {
                  if (!data) {
                    if (callback) {
                      callback(nil);
                    }
                    return;
                  }
                  base::ThreadPool::PostTaskAndReplyWithResult(
                      FROM_HERE,
                      {base::MayBlock(), base::TaskPriority::USER_VISIBLE,
                       base::TaskShutdownBehavior::SKIP_ON_SHUTDOWN},
                      base::BindOnce(&WriteFaviconTempFile, data),
                      base::BindOnce(^(NSURL* file) {
                        if (callback) {
                          callback(file);
                        }
                      }));
                });
}

void SetFaviconData(Profile* profile,
                    id data,
                    id pageURL,
                    id iconURL,
                    NSInteger iconType,
                    void (^completion)(BOOL)) {
  void (^callback)(BOOL) = [completion copy];
  favicon::FaviconService* service = Service(profile);
  GURL page = URLFromArgument(pageURL);
  GURL icon = URLFromArgument(iconURL);
  NSImage* image = [data isKindOfClass:[NSData class]]
                       ? [[NSImage alloc] initWithData:data]
                   : [data isKindOfClass:[NSImage class]] ? data
                                                          : nil;
  if (!service || !page.is_valid() || !icon.is_valid() || !image) {
    ArcPostCompletion(callback, ^{
      callback(NO);
    });
    return;
  }
  service->SetOnDemandFavicons(page, icon, IconTypeFromValue(iconType),
                               gfx::Image(image),
                               base::BindOnce(^(bool stored) {
                                 ArcPostCompletion(callback, ^{
                                   callback(stored);
                                 });
                               }));
}

}  // namespace arc
