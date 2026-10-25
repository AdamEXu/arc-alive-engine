#ifndef ARC_CORE_ARC_WC_PAGE_EVENTS_H_
#define ARC_CORE_ARC_WC_PAGE_EVENTS_H_

#import <Foundation/Foundation.h>

@class ArcWebContents;

namespace content {
class WebContents;
}

namespace arc {

// Reports DOM input of `contents` to `owner.inputEvent` as one-key JSON
// objects (runtime-observations.md 12.4). Idempotent.
void AttachPageEventReporter(content::WebContents* contents,
                             ArcWebContents* owner);

// Collects queued page events now and shortly after, for changes that come
// without an input event (Find selecting a match).
void FetchPageEvents(content::WebContents* contents);

}  // namespace arc

#endif  // ARC_CORE_ARC_WC_PAGE_EVENTS_H_
