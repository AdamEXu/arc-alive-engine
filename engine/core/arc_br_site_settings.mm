#import "arc/core/arc_br_site_settings.h"

#include <array>
#include <optional>

#import "arc/core/arc_stub_support.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "components/content_settings/core/browser/content_settings_registry.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings.h"
#include "components/content_settings/core/common/content_settings_types.h"
#include "components/content_settings/core/common/content_settings_utils.h"
#include "net/base/apple/url_conversions.h"
#include "url/gurl.h"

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

// ArcContentSettingsType is Arc's own enum (runtime-observations.md 10.13).
constexpr auto kArcContentSettingsTypes = std::to_array<ContentSettingsType>({
    ContentSettingsType::GEOLOCATION,
    // 1 aliases geolocation and is never listed (runtime-observations.md
    // 11.5).
    ContentSettingsType::GEOLOCATION,
    ContentSettingsType::MEDIASTREAM_CAMERA,
    ContentSettingsType::CAMERA_PAN_TILT_ZOOM,
    ContentSettingsType::MEDIASTREAM_MIC,
    ContentSettingsType::SENSORS,
    ContentSettingsType::NOTIFICATIONS,
    ContentSettingsType::JAVASCRIPT,
    ContentSettingsType::IMAGES,
    ContentSettingsType::POPUPS,
    ContentSettingsType::WINDOW_MANAGEMENT,
    ContentSettingsType::ADS,
    ContentSettingsType::BACKGROUND_SYNC,
    ContentSettingsType::SOUND,
    ContentSettingsType::AUTOMATIC_DOWNLOADS,
    ContentSettingsType::MIDI_SYSEX,
    ContentSettingsType::CLIPBOARD_READ_WRITE,
    ContentSettingsType::USB_GUARD,
    ContentSettingsType::HID_GUARD,
    ContentSettingsType::SERIAL_GUARD,
    ContentSettingsType::FILE_SYSTEM_WRITE_GUARD,
    ContentSettingsType::LOCAL_FONTS,
    ContentSettingsType::BLUETOOTH_GUARD,
    ContentSettingsType::BLUETOOTH_SCANNING,
    ContentSettingsType::HAND_TRACKING,
    ContentSettingsType::VR,
    ContentSettingsType::AR,
    ContentSettingsType::IDLE_DETECTION,
    ContentSettingsType::FEDERATED_IDENTITY_API,
    ContentSettingsType::AUTO_PICTURE_IN_PICTURE,
    ContentSettingsType::CAPTURED_SURFACE_CONTROL,
    ContentSettingsType::AUTOMATIC_FULLSCREEN,
    ContentSettingsType::KEYBOARD_LOCK,
    ContentSettingsType::POINTER_LOCK,
    ContentSettingsType::WEB_APP_INSTALLATION,
    ContentSettingsType::LOCAL_NETWORK,
    ContentSettingsType::LOOPBACK_NETWORK,
});
static_assert(kArcContentSettingsTypes.size() == 37);
constexpr NSUInteger kGeolocationAlias = 1;

bool IsRegistered(ContentSettingsType type) {
  return content_settings::ContentSettingsRegistry::GetInstance()->Get(type);
}

std::optional<ContentSettingsType> ContentTypeFromArcType(NSUInteger value) {
  if (value >= kArcContentSettingsTypes.size()) {
    return std::nullopt;
  }
  ContentSettingsType type = kArcContentSettingsTypes[value];
  if (!IsRegistered(type)) {
    return std::nullopt;
  }
  return type;
}

// ArcPermissionRequestType (runtime-observations.md 10.6) to the content
// setting that stores the decision; Chromium's
// permissions::RequestTypeToContentSettingsType, plus the content settings
// Chromium keeps for multiple downloads and file system access.
std::optional<ContentSettingsType> ContentTypeFromPermissionType(
    NSUInteger value) {
  std::optional<ContentSettingsType> type;
  switch (value) {
    case 0:
      type = ContentSettingsType::AR;
      break;
    case 1:
      type = ContentSettingsType::CAMERA_PAN_TILT_ZOOM;
      break;
    case 2:
      type = ContentSettingsType::MEDIASTREAM_CAMERA;
      break;
    case 3:
      type = ContentSettingsType::CAPTURED_SURFACE_CONTROL;
      break;
    case 4:
      type = ContentSettingsType::CLIPBOARD_READ_WRITE;
      break;
    case 5:
      type = ContentSettingsType::TOP_LEVEL_STORAGE_ACCESS;
      break;
    case 7:
      type = ContentSettingsType::FILE_SYSTEM_WRITE_GUARD;
      break;
    case 8:
      type = ContentSettingsType::LOCAL_FONTS;
      break;
    case 9:
      type = content_settings::GeolocationContentSettingsType();
      break;
    case 10:
      type = ContentSettingsType::HAND_TRACKING;
      break;
    case 12:
      type = ContentSettingsType::IDLE_DETECTION;
      break;
    case 13:
      type = ContentSettingsType::MEDIASTREAM_MIC;
      break;
    case 14:
      type = ContentSettingsType::MIDI_SYSEX;
      break;
    case 15:
      type = ContentSettingsType::AUTOMATIC_DOWNLOADS;
      break;
    case 16:
      type = ContentSettingsType::NOTIFICATIONS;
      break;
    case 17:
      type = ContentSettingsType::KEYBOARD_LOCK;
      break;
    case 18:
      type = ContentSettingsType::POINTER_LOCK;
      break;
    case 20:
      type = ContentSettingsType::SENSORS;
      break;
    case 21:
      type = ContentSettingsType::STORAGE_ACCESS;
      break;
    case 22:
      type = ContentSettingsType::VR;
      break;
    case 23:
      type = ContentSettingsType::WEB_APP_INSTALLATION;
      break;
    case 24:
      type = ContentSettingsType::WINDOW_MANAGEMENT;
      break;
    case 25:
      type = ContentSettingsType::LOCAL_NETWORK;
      break;
    case 26:
      type = ContentSettingsType::LOOPBACK_NETWORK;
      break;
    default:
      break;
  }
  if (!type || !IsRegistered(*type)) {
    return std::nullopt;
  }
  return type;
}

// ArcSiteSetting: 0 no rule of the origin's own, otherwise Chromium's
// ContentSetting (1 allow, 2 block, 3 ask; runtime-observations.md 10.13).
NSUInteger OriginSetting(HostContentSettingsMap* map,
                         const GURL& url,
                         ContentSettingsType type) {
  content_settings::SettingInfo info;
  ContentSetting setting = map->GetContentSetting(url, url, type, &info);
  if (info.source != content_settings::SettingSource::kUser ||
      info.primary_pattern.MatchesAllHosts() ||
      setting > CONTENT_SETTING_ASK) {
    return CONTENT_SETTING_DEFAULT;
  }
  return static_cast<NSUInteger>(setting);
}

NSArray* NumbersFromArgument(id values) {
  if ([values isKindOfClass:[NSArray class]]) {
    return values;
  }
  if ([values isKindOfClass:[NSSet class]] ||
      [values isKindOfClass:[NSOrderedSet class]]) {
    return [values allObjects];
  }
  if ([values isKindOfClass:[NSIndexSet class]]) {
    NSMutableArray* result = [NSMutableArray array];
    [values enumerateIndexesUsingBlock:^(NSUInteger index, BOOL*) {
      [result addObject:@(index)];
    }];
    return result;
  }
  if ([values isKindOfClass:[NSNumber class]]) {
    return @[ values ];
  }
  return @[];
}

void ApplySetting(HostContentSettingsMap* map,
                  const GURL& url,
                  ContentSettingsType type,
                  ContentSetting setting) {
  if (setting != CONTENT_SETTING_DEFAULT &&
      !content_settings::ContentSettingsRegistry::GetInstance()
           ->Get(type)
           ->IsSettingValid(setting)) {
    return;
  }
  map->SetContentSettingDefaultScope(url, url, type, setting);
}

}  // namespace

ArcSiteSettingInfo* GetContentSetting(Profile* profile,
                                      id origin,
                                      NSUInteger contentSettingsType) {
  if (contentSettingsType >= kArcContentSettingsTypes.size()) {
    return nil;
  }
  GURL url = URLFromArgument(origin);
  NSUInteger setting = CONTENT_SETTING_DEFAULT;
  std::optional<ContentSettingsType> type =
      ContentTypeFromArcType(contentSettingsType);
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
  for (NSUInteger arcType = 0; arcType < kArcContentSettingsTypes.size();
       ++arcType) {
    if (arcType == kGeolocationAlias) {
      continue;
    }
    std::optional<ContentSettingsType> type = ContentTypeFromArcType(arcType);
    if (!type) {
      continue;
    }
    NSUInteger setting = OriginSetting(map, url, *type);
    if (setting != CONTENT_SETTING_DEFAULT) {
      [result addObject:[[ArcSiteSettingInfo alloc]
                            initArcWithOrigin:spec
                          contentSettingsType:arcType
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
  if (!profile || !url.is_valid() || siteSetting > CONTENT_SETTING_ASK) {
    return;
  }
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile);
  for (id value in NumbersFromArgument(contentSettingsTypes)) {
    if (![value isKindOfClass:[NSNumber class]]) {
      continue;
    }
    if (std::optional<ContentSettingsType> type =
            ContentTypeFromArcType([value unsignedIntegerValue])) {
      ApplySetting(map, url, *type, static_cast<ContentSetting>(siteSetting));
    }
  }
}

// An NSIndexSet whose elements are taken to be ArcPermissionRequestType; the
// app never calls it (runtime-observations.md 11.5).
void SetPermissions(Profile* profile,
                    id origin,
                    id permissionTypes,
                    NSUInteger siteSetting) {
  GURL url = URLFromArgument(origin);
  if (!profile || !url.is_valid() || siteSetting > CONTENT_SETTING_ASK) {
    return;
  }
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile);
  for (id value in NumbersFromArgument(permissionTypes)) {
    if (![value isKindOfClass:[NSNumber class]]) {
      continue;
    }
    if (std::optional<ContentSettingsType> type =
            ContentTypeFromPermissionType([value unsignedIntegerValue])) {
      ApplySetting(map, url, *type, static_cast<ContentSetting>(siteSetting));
    }
  }
}

}  // namespace arc
