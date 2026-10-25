#ifndef ARC_CORE_ARC_IMPORT_H_
#define ARC_CORE_ARC_IMPORT_H_

#import "arc/api/ArcCore.h"

namespace user_data_importer {
struct SourceProfile;
}  // namespace user_data_importer

@interface ArcImportSourceProfile ()
- (instancetype)initArcWithSourceProfile:
    (const user_data_importer::SourceProfile&)profile;
- (const user_data_importer::SourceProfile*)arc_sourceProfile;
@end

#endif  // ARC_CORE_ARC_IMPORT_H_
