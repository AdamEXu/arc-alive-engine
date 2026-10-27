#include "arc/core/arc_url_alias.h"

#include "content/public/common/url_constants.h"

namespace arc {

namespace {

GURL ReplaceScheme(const GURL& url, const char* scheme) {
  GURL::Replacements replacements;
  replacements.SetSchemeStr(scheme);
  return url.ReplaceComponents(replacements);
}

}  // namespace

GURL AliasURLToChrome(const GURL& url) {
  return url.SchemeIs(kArcAliasScheme)
             ? ReplaceScheme(url, content::kChromeUIScheme)
             : url;
}

GURL ChromeURLToAlias(const GURL& url) {
  return url.SchemeIs(content::kChromeUIScheme)
             ? ReplaceScheme(url, kArcAliasScheme)
             : url;
}

}  // namespace arc
