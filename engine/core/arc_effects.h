#ifndef ARC_CORE_ARC_EFFECTS_H_
#define ARC_CORE_ARC_EFFECTS_H_

#include <string>

class GURL;

namespace content {
class WebContents;
}  // namespace content

namespace arc {

// Applies the profile's Boosts (ArcBrowserContextEffects) and the tab's own
// colour filter and colour scheme to an engine web contents. Idempotent.
void AttachEffects(content::WebContents* contents);

// Host patterns of ArcBrowserContextEffects (spec-questions.md Q145): `*`,
// a host (also matching its subdomains), `*.host`, or a match pattern with a
// scheme (`https://*.example.com/*`).
bool EffectsHostPatternMatches(const std::string& pattern, const GURL& url);

}  // namespace arc

#endif  // ARC_CORE_ARC_EFFECTS_H_
