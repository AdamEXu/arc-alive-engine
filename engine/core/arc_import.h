#ifndef ARC_CORE_ARC_IMPORT_H_
#define ARC_CORE_ARC_IMPORT_H_

#import "arc/api/ArcCore.h"

namespace user_data_importer {
struct SourceProfile;
}  // namespace user_data_importer

namespace arc::import {
struct DetectedProfile;
}  // namespace arc::import

@interface ArcImportSourceProfile ()
- (instancetype)initArcWithSourceProfile:
    (const user_data_importer::SourceProfile&)profile;
- (instancetype)initArcWithDetectedProfile:
    (const arc::import::DetectedProfile&)profile;
- (const user_data_importer::SourceProfile*)arc_sourceProfile;
- (const arc::import::DetectedProfile*)arc_detectedProfile;
@end

#endif  // ARC_CORE_ARC_IMPORT_H_
