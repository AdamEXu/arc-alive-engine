#ifndef ARC_CORE_ARC_URL_ALIAS_H_
#define ARC_CORE_ARC_URL_ALIAS_H_

#include "url/gurl.h"

namespace arc {

// arc:// is a browser-side alias of chrome:// (spec-questions.md Q140, Q141).
// Pages load as chrome:// and are reported to the app as arc://.
inline constexpr char kArcAliasScheme[] = "arc";

GURL AliasURLToChrome(const GURL& url);
GURL ChromeURLToAlias(const GURL& url);

// chrome://newtab and chrome://new-tab-page fail provisionally
// (runtime-observations.md 18.4), and so do Chromium's sign-in, sync and
// profile picker pages: the engine has no Chromium account sign-in.
bool IsUnavailableBuiltinPage(const GURL& url);

// Pages whose favicon is Chromium's product icon (only chrome://version); the
// engine shows the host application's icon instead (Q141).
bool UsesProductFavicon(const GURL& url);

// Renderer-initiated navigations to arc:// are dropped instead of committing
// about:blank#blocked (chromium-patches/0082, Q141).
// TODO(arc-alive): spec-questions.md Q143 (other blocked URLs).
void InstallArcSchemeNavigationFilter();

}  // namespace arc

#endif  // ARC_CORE_ARC_URL_ALIAS_H_
