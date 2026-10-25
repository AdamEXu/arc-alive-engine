#ifndef ARC_CORE_ARC_DH_METRICS_H_
#define ARC_CORE_ARC_DH_METRICS_H_

#import "arc/api/ArcCore.h"

@interface ArcMetrics ()
// Implemented in arc_dh_metrics.mm.
- (instancetype)initArcWithContext:(ArcBrowserContext*)context;
@end

#endif  // ARC_CORE_ARC_DH_METRICS_H_
