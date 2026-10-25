#ifndef ARC_CORE_ARC_BR_COOKIES_H_
#define ARC_CORE_ARC_BR_COOKIES_H_

#import "arc/api/ArcCore.h"

class Profile;

namespace arc {

// `url` is an NSURL or NSString; nil lists every cookie of the profile.
void GetCookies(Profile* profile, id url, void (^completion)(NSArray*));
void SetCookie(Profile* profile, id url, ArcCookie* cookie);
void RemoveCookie(Profile* profile, id url, id name);
void DeleteAllCookies(Profile* profile, void (^completion)(NSUInteger));

}  // namespace arc

#endif  // ARC_CORE_ARC_BR_COOKIES_H_
