#ifndef ARC_CORE_ARC_APP_MISC_H_
#define ARC_CORE_ARC_APP_MISC_H_

#import "arc/api/ArcCore.h"

namespace arc {

void SetAccessibilityObserver(id<ArcAccessibilityObserver> observer);
void SetHistogramSamplesDelegate(id<ArcHistogramSamplesDelegate> delegate);

// Starts what needs the browser process: the battery saver observer and the
// histogram sample timers.
void StartAppMiscObservers();

void SetCrashKeysObserver(id<ArcCrashKeysObserver> observer);

// Sends the crash keys whose values changed since the last scan.
void EmitChangedCrashKeys();

// Feed the usage scenario of the current CPU sample interval. The first also
// sends changed crash keys.
void NoteMainFrameNavigationCommitted();
void NoteUserInteraction();

}  // namespace arc

#endif  // ARC_CORE_ARC_APP_MISC_H_
