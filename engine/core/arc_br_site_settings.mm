#import "arc/core/arc_br_site_settings.h"

#include <optional>

#import "arc/core/arc_stub_support.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "components/content_settings/core/browser/content_settings_registry.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings.h"
#include "components/content_settings/core/common/content_settings_types.h"
#include "net/base/apple/url_conversions.h"
#include "url/gurl.h"

// ArcContentSettingsType carries Chromium's ContentSettingsType value and
// ArcSiteSetting Chromium's ContentSetting (0 default, 1 allow, 2 block,
// 3 ask, 4 session only); siteSetting 0 means the origin has no rule of its
// own. TODO(arc-alive): spec-questions.md Q24.
@implementation ArcSiteSettingInfo

- (instancetype)initArcWithOrigin:(NSString*)origin
              contentSettingsType:(NSUInteger)contentSettingsType
                      siteSetting:(NSUInteger)siteSetting {
  if ((self = [super init])) {
    _originUrl = [origin copy];
    _contentSettingsType = contentSettingsType;
    _permissionType = static_cast<NSInteger>(contentSettingsType);
    _siteSetting = siteSetting;
  }
  return self;
}

#include "arc/gen/stubs/ArcSiteSettingInfo.inc"

@end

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

std::optional<ContentSettingsType> ContentTypeFromInteger(NSUInteger value) {
  auto type = static_cast<ContentSettingsType>(static_cast<int32_t>(value));
  if (!content_settings::mojom::IsKnownEnumValue(type) ||
      !content_settings::ContentSettingsRegistry::GetInstance()->Get(type)) {
    return std::nullopt;
  }
  return type;
}

NSUInteger OriginSetting(HostContentSettingsMap* map,
                         const GURL& url,
                         ContentSettingsType type) {
  content_settings::SettingInfo info;
  ContentSetting setting = map->GetContentSetting(url, url, type, &info);
  if (info.source != content_settings::SettingSource::kUser ||
      info.primary_pattern.MatchesAllHosts()) {
    return CONTENT_SETTING_DEFAULT;
  }
  return static_cast<NSUInteger>(setting);
}

}  // namespace

ArcSiteSettingInfo* GetContentSetting(Profile* profile,
                                      id origin,
                                      NSUInteger contentSettingsType) {
  GURL url = URLFromArgument(origin);
  NSUInteger setting = CONTENT_SETTING_DEFAULT;
  std::optional<ContentSettingsType> type =
      ContentTypeFromInteger(contentSettingsType);
  if (profile && url.is_valid() && type) {
    setting = OriginSetting(HostContentSettingsMapFactory::GetForProfile(profile),
                            url, *type);
  }
  return [[ArcSiteSettingInfo alloc]
      initArcWithOrigin:base::SysUTF8ToNSString(url.spec())
      contentSettingsType:contentSettingsType
              siteSetting:setting];
}

NSArray<ArcSiteSettingInfo*>* GetChangedContentSettings(Profile* profile,
                                                        id origin) {
  GURL url = URLFromArgument(origin);
  NSMutableArray<ArcSiteSettingInfo*>* result = [NSMutableArray array];
  if (!profile || !url.is_valid()) {
    return result;
  }
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile);
  NSString* spec = base::SysUTF8ToNSString(url.spec());
  for (const content_settings::ContentSettingsInfo* info :
       *content_settings::ContentSettingsRegistry::GetInstance()) {
    ContentSettingsType type = info->website_settings_info()->type();
    NSUInteger setting = OriginSetting(map, url, type);
    if (setting != CONTENT_SETTING_DEFAULT) {
      [result addObject:[[ArcSiteSettingInfo alloc]
                            initArcWithOrigin:spec
                          contentSettingsType:static_cast<NSUInteger>(type)
                                  siteSetting:setting]];
    }
  }
  return result;
}

void SetContentSettings(Profile* profile,
                        id origin,
                        id contentSettingsTypes,
                        NSUInteger siteSetting) {
  GURL url = URLFromArgument(origin);
  if (!profile || !url.is_valid() ||
      siteSetting >= CONTENT_SETTING_NUM_SETTINGS) {
    return;
  }
  NSArray* types = [contentSettingsTypes isKindOfClass:[NSArray class]]
                       ? contentSettingsTypes
                   : [contentSettingsTypes isKindOfClass:[NSNumber class]]
                       ? @[ contentSettingsTypes ]
                       : @[];
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile);
  for (id value in types) {
    if (![value isKindOfClass:[NSNumber class]]) {
      continue;
    }
    std::optional<ContentSettingsType> type =
        ContentTypeFromInteger([value unsignedIntegerValue]);
    if (!type || (siteSetting != CONTENT_SETTING_DEFAULT &&
                  !content_settings::ContentSettingsRegistry::GetInstance()
                       ->Get(*type)
                       ->IsSettingValid(static_cast<ContentSetting>(siteSetting)))) {
      continue;
    }
    map->SetContentSettingDefaultScope(url, url, *type,
                                       static_cast<ContentSetting>(siteSetting));
  }
}

}  // namespace arc
