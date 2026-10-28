#include "arc/core/arc_url_alias.h"

#include "content/public/common/url_constants.h"

namespace content {
void SetEmbedderBlockedNavigationFilter(bool (*filter)(const GURL&));
}  // namespace content

namespace arc {

namespace {

GURL ReplaceScheme(const GURL& url, const char* scheme) {
  GURL::Replacements replacements;
  replacements.SetSchemeStr(scheme);
  return url.ReplaceComponents(replacements);
}

bool DropsBlockedNavigation(const GURL& url) {
  return url.SchemeIs(kArcAliasScheme);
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

bool IsUnavailableBuiltinPage(const GURL& url) {
  return url.SchemeIs(content::kChromeUIScheme) &&
         (url.GetHost() == "newtab" || url.GetHost() == "new-tab-page");
}

bool UsesProductFavicon(const GURL& url) {
  GURL chrome_url = AliasURLToChrome(url);
  return chrome_url.SchemeIs(content::kChromeUIScheme) &&
         chrome_url.GetHost() == "version";
}

void InstallArcSchemeNavigationFilter() {
  content::SetEmbedderBlockedNavigationFilter(&DropsBlockedNavigation);
}

}  // namespace arc
