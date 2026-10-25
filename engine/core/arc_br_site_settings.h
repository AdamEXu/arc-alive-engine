#ifndef ARC_CORE_ARC_BR_SITE_SETTINGS_H_
#define ARC_CORE_ARC_BR_SITE_SETTINGS_H_

#import "arc/api/ArcCore.h"

class Profile;

namespace arc {

ArcSiteSettingInfo* GetContentSetting(Profile* profile,
                                      id origin,
                                      NSUInteger contentSettingsType);
NSArray<ArcSiteSettingInfo*>* GetChangedContentSettings(Profile* profile,
                                                        id origin);
void SetContentSettings(Profile* profile,
                        id origin,
                        id contentSettingsTypes,
                        NSUInteger siteSetting);
void SetPermissions(Profile* profile,
                    id origin,
                    id permissionTypes,
                    NSUInteger siteSetting);

}  // namespace arc

#endif  // ARC_CORE_ARC_BR_SITE_SETTINGS_H_
