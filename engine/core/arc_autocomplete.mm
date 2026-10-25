#import "arc/core/arc_autocomplete.h"

#import "arc/core/arc_stub_support.h"

namespace arc {

BOOL BrowserAutocomplete(ArcBrowser* browser,
                         NSString* text,
                         int cursorPosition,
                         BOOL preventInlineAutocomplete,
                         BOOL startFresh,
                         NSString* keyword,
                         NSError** error,
                         void (^completion)(ArcAutocompleteResult*, BOOL)) {
  ArcStubLog(browser, @selector(autocomplete:cursorPosition:preventInlineAutocomplete:startFresh:keyword:error:completion:));
  if (error) {
    *error = ArcStubError(browser, @selector(autocomplete:cursorPosition:preventInlineAutocomplete:startFresh:keyword:error:completion:));
  }
  return NO;
}

void BrowserDeleteAutocompleteMatch(ArcBrowser* browser,
                                    ArcAutocompleteMatch* match) {
  ArcStubLog(browser, @selector(deleteAutocompleteMatch:));
}

}  // namespace arc
