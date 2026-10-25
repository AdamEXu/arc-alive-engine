#ifndef ARC_CORE_ARC_BR_FAVICONS_H_
#define ARC_CORE_ARC_BR_FAVICONS_H_

#import "arc/api/ArcCore.h"

class Profile;

namespace arc {

void GetFavicon(Profile* profile, id pageURL, void (^completion)(NSImage*));
void GetSizedFavicon(Profile* profile,
                     id pageURL,
                     NSInteger iconTypes,
                     NSInteger sizeInPixels,
                     BOOL fallbackToHost,
                     void (^completion)(NSImage*));
void GetFaviconTempFile(Profile* profile,
                        id pageURL,
                        NSInteger iconTypes,
                        NSInteger sizeInPixels,
                        BOOL fallbackToHost,
                        void (^completion)(NSURL*));
void SetFaviconData(Profile* profile,
                    id data,
                    id pageURL,
                    id iconURL,
                    NSInteger iconType,
                    void (^completion)(BOOL));

}  // namespace arc

#endif  // ARC_CORE_ARC_BR_FAVICONS_H_
