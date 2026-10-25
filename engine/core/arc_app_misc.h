#ifndef ARC_CORE_ARC_APP_MISC_H_
#define ARC_CORE_ARC_APP_MISC_H_

#import "arc/api/ArcCore.h"

namespace arc {

void SetAccessibilityObserver(id<ArcAccessibilityObserver> observer);
void SetHistogramSamplesDelegate(id<ArcHistogramSamplesDelegate> delegate);

// Starts what needs the browser process: the battery saver observer and the
// periodic histogram samples timer.
void StartAppMiscObservers();

// Sends the crash keys whose values changed since the last call to the
// crash keys observer (startup and committed main-frame navigations).
void EmitChangedCrashKeys();

}  // namespace arc

#endif  // ARC_CORE_ARC_APP_MISC_H_
