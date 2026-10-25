#ifndef ARC_CORE_ARC_APP_MISC_H_
#define ARC_CORE_ARC_APP_MISC_H_

#import "arc/api/ArcCore.h"

namespace arc {

void SetAccessibilityObserver(id<ArcAccessibilityObserver> observer);

// Starts the observers that need the browser process (battery saver).
void StartAppMiscObservers();

}  // namespace arc

#endif  // ARC_CORE_ARC_APP_MISC_H_
