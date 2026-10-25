#ifndef ARC_CORE_ARC_WC_TRANSLATE_H_
#define ARC_CORE_ARC_WC_TRANSLATE_H_

namespace arc {

// Routes Chromium's translate bubble steps of engine web contents to the UI
// delegate. Idempotent.
void InstallTranslateUI();

}  // namespace arc

#endif  // ARC_CORE_ARC_WC_TRANSLATE_H_
