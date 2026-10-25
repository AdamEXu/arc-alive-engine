#import "arc/core/arc_import.h"

#include <map>
#include <memory>
#include <string>
#include <vector>

#import "arc/core/arc_bookmarks.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/memory/scoped_refptr.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "base/uuid.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/importer/external_process_importer_host.h"
#include "chrome/browser/importer/importer_list.h"
#include "chrome/browser/importer/importer_progress_observer.h"
#include "chrome/browser/importer/profile_writer.h"
#include "chrome/browser/profiles/profile.h"
#include "components/bookmarks/browser/bookmark_node.h"
#include "components/user_data_importer/common/imported_bookmark_entry.h"
#include "components/user_data_importer/common/importer_data_types.h"

// Import goes through Chromium's importer (ImporterList detection,
// ExternalProcessImporterHost), which on macOS reads Safari and Firefox.
// TODO(arc-alive): spec-questions.md Q73 (raw values of ArcImportType,
// ArcImportSourceID, ArcImportCategoryType and
// ArcImportSourceProfileLoadAccess). Until then the source ids and types are
// Chromium's importer::ImporterType values and the categories Chromium's
// ImportItem bits (1 history, 2 bookmarks, 4 cookies, 8 passwords, 16 search
// engines, 32 home page, 64 autofill data).

@interface ArcImportSource ()
- (instancetype)initArcWithSourceID:(NSInteger)sourceID type:(NSInteger)type;
@end

@implementation ArcImportSource

#include "arc/gen/stubs/ArcImportSource.inc"

- (instancetype)initArcWithSourceID:(NSInteger)sourceID type:(NSInteger)type {
  if ((self = [super init])) {
    _sourceID = sourceID;
    _type = type;
  }
  return self;
}

@end

@implementation ArcImportSourceProfile {
  std::unique_ptr<user_data_importer::SourceProfile> _profile;
}

#include "arc/gen/stubs/ArcImportSourceProfile.inc"

- (instancetype)initArcWithSourceProfile:
    (const user_data_importer::SourceProfile&)profile {
  if ((self = [super init])) {
    _profile = std::make_unique<user_data_importer::SourceProfile>(profile);
    _name = base::SysUTF16ToNSString(profile.importer_name);
    _profileName = base::SysUTF16ToNSString(profile.profile);
    _type = profile.importer_type;
    _sourcePath = base::SysUTF8ToNSString(profile.source_path.value());
    _appPath = base::SysUTF8ToNSString(profile.app_path.value());
    _supportedCategories = profile.services_supported;
    _constraints = 0;
  }
  return self;
}

- (const user_data_importer::SourceProfile*)arc_sourceProfile {
  return _profile.get();
}

// Chromium's importers do not read extensions.
- (void)availableExtensions:(void (^)(NSArray*))extensions {
  void (^completion)(NSArray*) = [extensions copy];
  ArcPostCompletion(completion, ^{
    completion(@[]);
  });
}

@end

namespace {

void DetectSourceProfiles(
    void (^completion)(NSArray<ArcImportSourceProfile*>*)) {
  auto list = std::make_unique<ImporterList>();
  ImporterList* raw = list.get();
  std::string locale =
      g_browser_process ? g_browser_process->GetApplicationLocale() : "en-US";
  raw->DetectSourceProfiles(
      locale, /*include_interactive_profiles=*/true,
      base::BindOnce(
          [](std::unique_ptr<ImporterList> list,
             void (^completion)(NSArray<ArcImportSourceProfile*>*)) {
            NSMutableArray<ArcImportSourceProfile*>* profiles =
                [NSMutableArray array];
            for (size_t i = 0; i < list->count(); ++i) {
              [profiles addObject:[[ArcImportSourceProfile alloc]
                                      initArcWithSourceProfile:
                                          list->GetSourceProfileAt(i)]];
            }
            completion(profiles);
          },
          std::move(list), completion));
}

// Keeps a standalone copy of what the importer delivered so that
// getImportedBookmarksTree: can hand it to the app, and writes into the
// profile's bookmarks as Chromium does.
class ArcProfileWriter : public ProfileWriter {
 public:
  using BookmarksCallback =
      base::OnceCallback<void(std::unique_ptr<bookmarks::BookmarkNode>)>;

  ArcProfileWriter(Profile* profile, BookmarksCallback callback)
      : ProfileWriter(profile), callback_(std::move(callback)) {}

  void AddBookmarks(
      const std::vector<user_data_importer::ImportedBookmarkEntry>& entries,
      const std::u16string& top_level_folder_name) override {
    if (callback_) {
      std::move(callback_).Run(BuildTree(entries, top_level_folder_name));
    }
    ProfileWriter::AddBookmarks(entries, top_level_folder_name);
  }

 private:
  ~ArcProfileWriter() override = default;

  static std::unique_ptr<bookmarks::BookmarkNode> NewNode(
      const GURL& url,
      const std::u16string& title) {
    static int64_t next_id = 1;
    auto node = std::make_unique<bookmarks::BookmarkNode>(
        next_id++, base::Uuid::GenerateRandomV4(), url);
    node->SetTitle(title);
    return node;
  }

  static bookmarks::BookmarkNode* Folder(bookmarks::BookmarkNode* parent,
                                         const std::u16string& title) {
    for (const auto& child : parent->children()) {
      if (child->is_folder() && child->GetTitle() == title) {
        return child.get();
      }
    }
    return parent->Add(NewNode(GURL(), title));
  }

  static std::unique_ptr<bookmarks::BookmarkNode> BuildTree(
      const std::vector<user_data_importer::ImportedBookmarkEntry>& entries,
      const std::u16string& title) {
    std::unique_ptr<bookmarks::BookmarkNode> root = NewNode(GURL(), title);
    for (const auto& entry : entries) {
      bookmarks::BookmarkNode* parent = root.get();
      for (const std::u16string& folder : entry.path) {
        parent = Folder(parent, folder);
      }
      bookmarks::BookmarkNode* node =
          entry.is_folder ? Folder(parent, entry.title)
                          : parent->Add(NewNode(entry.url, entry.title));
      node->set_date_added(entry.creation_time);
    }
    return root;
  }

  BookmarksCallback callback_;
};

std::map<Profile*, std::unique_ptr<bookmarks::BookmarkNode>>&
ImportedBookmarks() {
  static base::NoDestructor<
      std::map<Profile*, std::unique_ptr<bookmarks::BookmarkNode>>>
      trees;
  return *trees;
}

NSError* ImportError(NSString* message) {
  return [NSError errorWithDomain:ArcErrorDomain
                             code:-1
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}

// Forwards ExternalProcessImporterHost progress to the ArcImportDelegate and
// deletes itself after ImportEnded, when the host deletes itself too.
class ImportObserver : public importer::ImporterProgressObserver {
 public:
  ImportObserver(ArcImportSourceProfile* source,
                 id<ArcImportDelegate> delegate)
      : source_(source), delegate_(delegate) {}

  void ImportStarted() override {
    if ([delegate_ respondsToSelector:@selector(didImportStart:)]) {
      [delegate_ didImportStart:source_];
    }
  }

  void ImportItemStarted(user_data_importer::ImportItem item) override {
    if ([delegate_ respondsToSelector:@selector
                   (didImportCategoryStart:withCategory:)]) {
      [delegate_ didImportCategoryStart:source_ withCategory:item];
    }
  }

  void ImportItemEnded(user_data_importer::ImportItem item) override {
    if ([delegate_ respondsToSelector:@selector
                   (didImportCategoryEnd:withCategory:withError:)]) {
      [delegate_ didImportCategoryEnd:source_ withCategory:item withError:nil];
    }
  }

  void ImportEnded() override {
    id<ArcImportDelegate> delegate = delegate_;
    ArcImportSourceProfile* source = source_;
    delete this;
    if ([delegate respondsToSelector:@selector(didImportEnd:withError:)]) {
      [delegate didImportEnd:source withError:nil];
    }
  }

 private:
  ~ImportObserver() override = default;

  ArcImportSourceProfile* source_;
  // The app keeps no other reference while the import runs.
  id<ArcImportDelegate> delegate_;
};

}  // namespace

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"

@implementation ArcBrowserApplication (Import)

// Chromium's importer needs no per-sequence state.
- (void)beginImportSequence {
}

- (void)endImportSequence {
}

- (void)availableImportSources:(void (^)(NSArray*))importSources {
  void (^completion)(NSArray*) = [importSources copy];
  DetectSourceProfiles(^(NSArray<ArcImportSourceProfile*>* profiles) {
    NSMutableArray<ArcImportSource*>* sources = [NSMutableArray array];
    NSMutableIndexSet* seen = [NSMutableIndexSet indexSet];
    for (ArcImportSourceProfile* profile in profiles) {
      if (profile.type < 0 || [seen containsIndex:profile.type]) {
        continue;
      }
      [seen addIndex:profile.type];
      [sources addObject:[[ArcImportSource alloc]
                             initArcWithSourceID:profile.type
                                            type:profile.type]];
    }
    ArcPostCompletion(completion, ^{
      completion(sources);
    });
  });
}

- (void)availableImportSourceProfiles:(void (^)(NSArray*))importSourceProfiles {
  void (^completion)(NSArray*) = [importSourceProfiles copy];
  DetectSourceProfiles(^(NSArray<ArcImportSourceProfile*>* profiles) {
    ArcPostCompletion(completion, ^{
      completion(profiles);
    });
  });
}

- (void)loadImportSourceProfiles:(NSInteger)importSourceProfiles
                      completion:
                          (void (^)(NSArray*, NSInteger, NSError*))completion {
  void (^callback)(NSArray*, NSInteger, NSError*) = [completion copy];
  DetectSourceProfiles(^(NSArray<ArcImportSourceProfile*>* profiles) {
    NSMutableArray<ArcImportSourceProfile*>* matching = [NSMutableArray array];
    for (ArcImportSourceProfile* profile in profiles) {
      if (profile.type == importSourceProfiles) {
        [matching addObject:profile];
      }
    }
    ArcPostCompletion(callback, ^{
      callback(matching, 0, nil);
    });
  });
}

@end

@implementation ArcBrowserContext (Import)

// The Firefox profile lock dialog is not shown (headless importer): a locked
// profile ends the import without data.
// TODO(arc-alive): spec-questions.md Q73 (didImportLockDialogShow:, allowed
// extensions, bookmark import targets and skipExistingCookies have no
// Chromium importer counterpart and are not used).
- (BOOL)import:(ArcImportSourceProfile*)import
                withCategories:(NSInteger)categories
         withAllowedExtensions:(id)allowedExtensions
     withBookmarkImportTargets:(ArcBookmarkImportTargets*)bookmarkImportTargets
           skipExistingCookies:(BOOL)skipExistingCookies
                  withDelegate:(id<ArcImportDelegate>)delegate
                         error:(NSError**)error {
  Profile* profile = self.arc_profile;
  const user_data_importer::SourceProfile* source =
      import ? [import arc_sourceProfile] : nullptr;
  uint16_t items = static_cast<uint16_t>(categories) &
                   (source ? source->services_supported : 0);
  if (!profile || !source || !items) {
    if (error) {
      *error = ImportError(!profile  ? @"The browser context is gone."
                           : !source ? @"Unknown import source profile."
                                     : @"Nothing to import.");
    }
    return NO;
  }
  if ([delegate respondsToSelector:@selector(didImportInitialize:)]) {
    [delegate didImportInitialize:import];
  }
  ImportedBookmarks().erase(profile);
  auto writer = base::MakeRefCounted<ArcProfileWriter>(
      profile, base::BindOnce(
                   [](Profile* profile,
                      std::unique_ptr<bookmarks::BookmarkNode> tree) {
                     ImportedBookmarks()[profile] = std::move(tree);
                   },
                   profile));
  // Both delete themselves when the import ends.
  auto* host = new ExternalProcessImporterHost();
  host->set_headless();
  host->set_observer(new ImportObserver(import, delegate));
  host->StartImportSettings(*source, profile, items, writer.get());
  return YES;
}

- (void)getImportedBookmarksTree:
    (void (^)(ArcBookmarkTreeNode*))importedBookmarksTree {
  void (^completion)(ArcBookmarkTreeNode*) = [importedBookmarksTree copy];
  Profile* profile = self.arc_profile;
  auto it = profile ? ImportedBookmarks().find(profile)
                    : ImportedBookmarks().end();
  ArcBookmarkTreeNode* tree = it != ImportedBookmarks().end()
                                  ? arc::BookmarkTreeNodeFromNode(it->second.get())
                                  : nil;
  ArcPostCompletion(completion, ^{
    completion(tree);
  });
}

// TODO(arc-alive): spec-questions.md Q73 (argument and effect of
// importPasswords:; passwords are imported with the PASSWORDS category).
- (void)importPasswords:(id)importPasswords {
}

@end

#pragma clang diagnostic pop
