#ifndef ARC_CORE_ARC_WC_TRANSLATE_H_
#define ARC_CORE_ARC_WC_TRANSLATE_H_

namespace arc {

// Routes Chromium's translate bubble steps of engine web contents to the UI
// delegate. Idempotent.
void InstallTranslateUI();

// A Google API key reached Chromium (GOOGLE_API_KEY, or the defaults key
// arcAliveGoogleAPIKey copied into it at startup). arc-alive ships none.
bool TranslateKeyConfigured();

}  // namespace arc

#endif  // ARC_CORE_ARC_WC_TRANSLATE_H_
