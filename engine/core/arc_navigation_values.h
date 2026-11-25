// Arc's own numbering for navigation dispositions and navigation types
// (runtime-observations.md 10.5). The app stops with a fatal error on a
// disposition outside 0...11 or a navigation type outside 0...4, so every
// value that crosses the API goes through these functions.

#ifndef ARC_CORE_ARC_NAVIGATION_VALUES_H_
#define ARC_CORE_ARC_NAVIGATION_VALUES_H_

#import <Foundation/Foundation.h>

#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"

namespace arc {

enum ArcDisposition : NSInteger {
  kArcDispositionIgnore = 0,
  kArcDispositionCurrentTab = 1,
  kArcDispositionNewForegroundTab = 2,
  kArcDispositionNewBackgroundTab = 3,
  kArcDispositionPictureInPicture = 4,
  kArcDispositionNewWindow = 5,
  kArcDispositionPopup = 6,
  kArcDispositionLikeBackgroundTab7 = 7,
  kArcDispositionIncognito = 8,
  kArcDispositionSplitView = 9,
  kArcDispositionLittleArc = 10,
  kArcDispositionLikeBackgroundTab11 = 11,
  kArcDispositionMax = 11,
};

enum ArcNavigationType : NSUInteger {
  kArcNavigationTypeLink = 0,
  kArcNavigationTypeFormSubmission = 1,
  kArcNavigationTypeBackForward = 2,
  kArcNavigationTypeReload = 3,
  kArcNavigationTypeOther = 4,
};

inline NSInteger ArcDispositionFromChromium(WindowOpenDisposition d) {
  switch (d) {
    case WindowOpenDisposition::kIgnoreAction:
      return kArcDispositionIgnore;
    case WindowOpenDisposition::kNewForegroundTab:
    case WindowOpenDisposition::kSingletonTab:
      return kArcDispositionNewForegroundTab;
    case WindowOpenDisposition::kNewBackgroundTab:
      return kArcDispositionNewBackgroundTab;
    case WindowOpenDisposition::kNewPictureInPicture:
      return kArcDispositionPictureInPicture;
    case WindowOpenDisposition::kNewWindow:
      return kArcDispositionNewWindow;
    case WindowOpenDisposition::kNewPopup:
      return kArcDispositionPopup;
    case WindowOpenDisposition::kOffTheRecord:
      return kArcDispositionIncognito;
    case WindowOpenDisposition::kNewSplitView:
      return kArcDispositionSplitView;
    case WindowOpenDisposition::kUnknown:
    case WindowOpenDisposition::kCurrentTab:
    case WindowOpenDisposition::kSwitchToTab:
    case WindowOpenDisposition::kSaveToDisk:
      return kArcDispositionCurrentTab;
  }
  return kArcDispositionCurrentTab;
}

// Values outside 0...11 (which the app never produces) open in the current
// tab. 0 has no Chromium equivalent here; callers treat it as "do not
// navigate" before converting.
inline WindowOpenDisposition ChromiumDispositionFromArc(NSInteger d) {
  switch (d) {
    case kArcDispositionIgnore:
      return WindowOpenDisposition::kIgnoreAction;
    case kArcDispositionNewForegroundTab:
    case kArcDispositionSplitView:
      return WindowOpenDisposition::kNewForegroundTab;
    case kArcDispositionNewBackgroundTab:
    case kArcDispositionLikeBackgroundTab7:
    case kArcDispositionLikeBackgroundTab11:
      return WindowOpenDisposition::kNewBackgroundTab;
    case kArcDispositionPictureInPicture:
      return WindowOpenDisposition::kNewPictureInPicture;
    case kArcDispositionNewWindow:
      return WindowOpenDisposition::kNewWindow;
    case kArcDispositionPopup:
      return WindowOpenDisposition::kNewPopup;
    case kArcDispositionIncognito:
      return WindowOpenDisposition::kOffTheRecord;
    default:
      return WindowOpenDisposition::kCurrentTab;
  }
}

inline NSInteger ClampArcDisposition(NSInteger d) {
  return d >= 0 && d <= kArcDispositionMax ? d : kArcDispositionCurrentTab;
}

inline NSUInteger ArcNavigationTypeFromTransition(ui::PageTransition t,
                                                  bool is_form_submission) {
  if (t & ui::PAGE_TRANSITION_FORWARD_BACK) {
    return kArcNavigationTypeBackForward;
  }
  if (is_form_submission ||
      ui::PageTransitionCoreTypeIs(t, ui::PAGE_TRANSITION_FORM_SUBMIT)) {
    return kArcNavigationTypeFormSubmission;
  }
  if (ui::PageTransitionCoreTypeIs(t, ui::PAGE_TRANSITION_RELOAD)) {
    return kArcNavigationTypeReload;
  }
  if (ui::PageTransitionCoreTypeIs(t, ui::PAGE_TRANSITION_LINK) ||
      ui::PageTransitionCoreTypeIs(t, ui::PAGE_TRANSITION_MANUAL_SUBFRAME)) {
    return kArcNavigationTypeLink;
  }
  return kArcNavigationTypeOther;
}

}  // namespace arc

#endif  // ARC_CORE_ARC_NAVIGATION_VALUES_H_
