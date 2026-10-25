#ifndef ARC_CORE_ARC_AUTOCOMPLETE_H_
#define ARC_CORE_ARC_AUTOCOMPLETE_H_

#import "arc/api/ArcCore.h"

namespace arc {

// Back the ArcBrowser selectors of the same names (arc_browser.mm).
BOOL BrowserAutocomplete(ArcBrowser* browser,
                         NSString* text,
                         int cursorPosition,
                         BOOL preventInlineAutocomplete,
                         BOOL startFresh,
                         NSString* keyword,
                         NSError** error,
                         void (^completion)(ArcAutocompleteResult*, BOOL));
void BrowserDeleteAutocompleteMatch(ArcBrowser* browser,
                                    ArcAutocompleteMatch* match);

// Backs -[ArcBrowserContext createAutocompleteControllerWithProviders:].
ArcBrowserContextAutocomplete* ContextCreateAutocompleteController(
    ArcBrowserContext* context,
    NSUInteger providers);

}  // namespace arc

#endif  // ARC_CORE_ARC_AUTOCOMPLETE_H_
