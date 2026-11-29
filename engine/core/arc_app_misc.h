#ifndef ARC_CORE_ARC_APP_MISC_H_
#define ARC_CORE_ARC_APP_MISC_H_

#import "arc/api/ArcCore.h"

namespace arc {

void SetAccessibilityObserver(id<ArcAccessibilityObserver> observer);
void SetHistogramSamplesDelegate(id<ArcHistogramSamplesDelegate> delegate);

// Starts what needs the browser process: the battery saver observer and the
// histogram sample timers.
void StartAppMiscObservers();

// The app sets accessibility modes from its startup code, before -run creates
// content's accessibility state (spec/runtime-observations.md 7.3); those
// requests are applied once it exists.
void ApplyEarlyAccessibilityRequests();

void SetCrashKeysObserver(id<ArcCrashKeysObserver> observer);

// Feed the usage scenario of the current CPU sample interval.
void NoteMainFrameNavigationCommitted();
void NoteUserInteraction();

}  // namespace arc

#endif  // ARC_CORE_ARC_APP_MISC_H_
