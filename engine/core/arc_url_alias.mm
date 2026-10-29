#include "arc/core/arc_url_alias.h"

#include <algorithm>
#include <string_view>

#include "chrome/common/webui_url_constants.h"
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
  static constexpr std::string_view kHosts[] = {
      "newtab",
      "new-tab-page",
      chrome::kChromeUIBatchUploadHost,
      chrome::kChromeUIChromeSigninHost,
      chrome::kChromeUICrossDeviceSigninQrBubbleHost,
      chrome::kChromeUIDiceWebSigninInterceptHost,
      chrome::kChromeUIHistorySyncOptinHost,
      chrome::kChromeUIIntroHost,
      chrome::kChromeUIManagedUserProfileNoticeHost,
      chrome::kChromeUIProfileCustomizationHost,
      chrome::kChromeUIProfilePickerHost,
      chrome::kChromeUISigninEmailConfirmationHost,
      chrome::kChromeUISigninErrorHost,
      chrome::kChromeUISignoutConfirmationHost,
      chrome::kChromeUISyncConfirmationHost,
  };
  return url.SchemeIs(content::kChromeUIScheme) &&
         std::ranges::contains(kHosts, url.host());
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
