#ifndef ARC_CORE_ARC_URL_ALIAS_H_
#define ARC_CORE_ARC_URL_ALIAS_H_

#include "url/gurl.h"

namespace arc {

// arc:// is a browser-side alias of chrome:// (spec-questions.md Q140, Q141).
// Pages load as chrome:// and are reported to the app as arc://.
inline constexpr char kArcAliasScheme[] = "arc";

GURL AliasURLToChrome(const GURL& url);
GURL ChromeURLToAlias(const GURL& url);

}  // namespace arc

#endif  // ARC_CORE_ARC_URL_ALIAS_H_
