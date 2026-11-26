#import "arc/core/arc_import.h"

#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <tuple>
#include <vector>

#import "arc/core/arc_bookmarks.h"
#import "arc/core/arc_import_reader.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/barrier_closure.h"
#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/ref_counted.h"
#include "base/memory/scoped_refptr.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "base/uuid.h"
#include "chrome/browser/autofill/personal_data_manager_factory.h"
#include "chrome/browser/bookmarks/bookmark_model_factory.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/importer/external_process_importer_host.h"
#include "chrome/browser/importer/firefox_profile_lock.h"
#include "chrome/browser/importer/importer_list.h"
#include "chrome/browser/importer/importer_progress_observer.h"
#include "chrome/browser/importer/profile_writer.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "components/autofill/core/browser/data_manager/payments/payments_data_manager.h"
#include "components/autofill/core/browser/data_manager/personal_data_manager.h"
#include "components/bookmarks/browser/bookmark_model.h"
#include "components/bookmarks/browser/bookmark_node.h"
#include "components/user_data_importer/common/imported_bookmark_entry.h"
#include "components/user_data_importer/common/importer_data_types.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/storage_partition.h"
#include "extensions/browser/disable_reason.h"
#include "extensions/browser/extension_registrar.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/common/extension.h"
#include "extensions/common/extension_l10n_util.h"
#include "extensions/common/mojom/manifest.mojom-shared.h"
#include "net/cookies/cookie_options.h"
#include "net/cookies/cookie_util.h"
#include "services/network/public/mojom/cookie_manager.mojom.h"

// Source ids are Arc's ArcImportSourceID (runtime-observations.md 11.5).
// Firefox goes through Chromium's importer; Safari and every Chromium-family
// browser through the engine's own readers (arc_import_reader.mm), because
// Chromium's mac importer reads only Safari bookmarks and no Chromium-family
// data.
// `type` is the source id and categories are ArcImportCategoryType bits
// (runtime-observations.md 12.6).

namespace aimport = arc::import;

@interface ArcExtensionInfo ()
- (instancetype)initArcWithExtension:(const extensions::Extension*)extension
                             profile:(Profile*)profile;
@end

namespace {

std::vector<scoped_refptr<const extensions::Extension>> LoadSourceExtensions(
    base::FilePath dir) {
  std::vector<scoped_refptr<const extensions::Extension>> loaded;
  for (aimport::SourceExtension& source : aimport::ReadFamilyExtensions(dir)) {
    std::string error;
    extension_l10n_util::LocalizeExtension(
        source.path, &source.manifest,
        extension_l10n_util::GzippedMessagesPermission::kDisallow, &error);
    std::u16string create_error;
    scoped_refptr<const extensions::Extension> extension =
        extensions::Extension::Create(
            source.path,
            source.unpacked ? extensions::mojom::ManifestLocation::kUnpacked
                            : extensions::mojom::ManifestLocation::kInternal,
            source.manifest,
            source.from_webstore ? extensions::Extension::FROM_WEBSTORE
                                 : extensions::Extension::NO_FLAGS,
            source.id, &create_error);
    if (extension) {
      loaded.push_back(std::move(extension));
    }
  }
  return loaded;
}

}  // namespace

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
  std::unique_ptr<aimport::DetectedProfile> _detected;
}

#include "arc/gen/stubs/ArcImportSourceProfile.inc"

- (instancetype)initArcWithSourceProfile:
    (const user_data_importer::SourceProfile&)profile {
  if ((self = [super init])) {
    _profile = std::make_unique<user_data_importer::SourceProfile>(profile);
    _name = base::SysUTF16ToNSString(profile.importer_name);
    _profileName = base::SysUTF16ToNSString(profile.profile);
    _type = aimport::kSourceFirefox;
    _sourcePath = base::SysUTF8ToNSString(profile.source_path.value());
    _appPath = base::SysUTF8ToNSString(profile.app_path.value());
    _supportedCategories = profile.services_supported;
    _constraints = 0;
  }
  return self;
}

- (instancetype)initArcWithDetectedProfile:
    (const aimport::DetectedProfile&)profile {
  if ((self = [super init])) {
    _detected = std::make_unique<aimport::DetectedProfile>(profile);
    _name = base::SysUTF8ToNSString(profile.name);
    _profileName = base::SysUTF8ToNSString(profile.profile_name);
    _type = profile.source_id;
    _sourcePath = base::SysUTF8ToNSString(profile.source_path.value());
    _appPath = base::SysUTF8ToNSString(profile.app_path.value());
    _supportedCategories = profile.services;
    _constraints = 0;
  }
  return self;
}

- (const user_data_importer::SourceProfile*)arc_sourceProfile {
  return _profile.get();
}

- (const aimport::DetectedProfile*)arc_detectedProfile {
  return _detected.get();
}

// NSArray<ArcExtensionInfo *> of what an import with 0x80 would install
// (runtime-observations.md 12.6, Q101); `enabled` is NO since they are not
// installed in any engine profile.
- (void)availableExtensions:(void (^)(NSArray*))extensions {
  void (^completion)(NSArray*) = [extensions copy];
  if (!_detected || _detected->source_id == aimport::kSourceSafari) {
    ArcPostCompletion(completion, ^{
      completion(@[]);
    });
    return;
  }
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(&LoadSourceExtensions, _detected->source_path),
      base::BindOnce(
          [](void (^completion)(NSArray*),
             std::vector<scoped_refptr<const extensions::Extension>> loaded) {
            NSMutableArray<ArcExtensionInfo*>* infos = [NSMutableArray array];
            for (const auto& extension : loaded) {
              [infos addObject:[[ArcExtensionInfo alloc]
                                   initArcWithExtension:extension.get()
                                                profile:nullptr]];
            }
            completion(infos);
          },
          completion));
}

@end

@implementation ArcImportLockDialogData

@synthesize dialogTitle = _dialogTitle;
@synthesize dialogBody = _dialogBody;
@synthesize confirmButtonCaption = _confirmButtonCaption;

- (id)initArcWithTitle:(NSString*)title
                  body:(NSString*)body
    confirmButtonCaption:(NSString*)confirmButtonCaption {
  if ((self = [super init])) {
    _dialogTitle = [title copy];
    _dialogBody = [body copy];
    _confirmButtonCaption = [confirmButtonCaption copy];
  }
  return self;
}

#include "arc/gen/stubs/ArcImportLockDialogData.inc"

@end

namespace {

struct Detection {
  NSArray<ArcImportSourceProfile*>* profiles = nil;
  bool safari_present = false;
};

struct OwnDetection {
  std::vector<aimport::DetectedProfile> family;
  std::vector<aimport::DetectedProfile> safari;
  bool safari_present = false;
};

OwnDetection DetectOwnSources() {
  OwnDetection detection;
  detection.family = aimport::DetectFamilyProfiles();
  detection.safari = aimport::DetectSafariProfiles(&detection.safari_present);
  return detection;
}

void FinishDetection(NSArray<ArcImportSourceProfile*>* firefox,
                     void (^completion)(const Detection&)) {
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(&DetectOwnSources),
      base::BindOnce(
          [](NSArray<ArcImportSourceProfile*>* firefox,
             void (^completion)(const Detection&), OwnDetection own) {
            NSMutableArray<ArcImportSourceProfile*>* profiles =
                [NSMutableArray array];
            for (const auto& profile : own.family) {
              [profiles addObject:[[ArcImportSourceProfile alloc]
                                      initArcWithDetectedProfile:profile]];
            }
            [profiles addObjectsFromArray:firefox];
            for (const auto& profile : own.safari) {
              [profiles addObject:[[ArcImportSourceProfile alloc]
                                      initArcWithDetectedProfile:profile]];
            }
            Detection detection;
            detection.profiles = profiles;
            detection.safari_present = own.safari_present;
            completion(detection);
          },
          firefox, completion));
}

void DetectSourceProfiles(void (^completion)(const Detection&)) {
  if (aimport::HasTestRoot()) {
    FinishDetection(@[], completion);
    return;
  }
  auto list = std::make_unique<ImporterList>();
  ImporterList* raw = list.get();
  std::string locale =
      g_browser_process ? g_browser_process->GetApplicationLocale() : "en-US";
  raw->DetectSourceProfiles(
      locale, /*include_interactive_profiles=*/true,
      base::BindOnce(
          [](std::unique_ptr<ImporterList> list,
             void (^completion)(const Detection&)) {
            NSMutableArray<ArcImportSourceProfile*>* firefox =
                [NSMutableArray array];
            for (size_t i = 0; i < list->count(); ++i) {
              const auto& source = list->GetSourceProfileAt(i);
              if (source.importer_type == user_data_importer::TYPE_FIREFOX) {
                [firefox addObject:[[ArcImportSourceProfile alloc]
                                       initArcWithSourceProfile:source]];
              }
            }
            FinishDetection(firefox, completion);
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

scoped_refptr<ArcProfileWriter> MakeWriter(Profile* profile) {
  return base::MakeRefCounted<ArcProfileWriter>(
      profile, base::BindOnce(
                   [](Profile* profile,
                      std::unique_ptr<bookmarks::BookmarkNode> tree) {
                     ImportedBookmarks()[profile] = std::move(tree);
                   },
                   profile));
}

NSError* ImportError(NSString* message) {
  return [NSError errorWithDomain:ArcErrorDomain
                             code:-1
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}

bool ProfileIsAlive(Profile* profile) {
  return profile && g_browser_process && g_browser_process->profile_manager() &&
         g_browser_process->profile_manager()->IsValidProfile(profile);
}

// Asks the app to have the user quit the source browser until `is_locked`
// reports it released its profile, then runs `proceed(true)`; the user's
// cancel runs `proceed(false)`. `is_locked` runs on a blocking sequence.
void WaitForSourceUnlocked(id<ArcImportDelegate> delegate,
                           NSString* browser,
                           base::RepeatingCallback<bool()> is_locked,
                           base::OnceCallback<void(bool)> proceed) {
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::OnceCallback<bool()>(is_locked),
      base::BindOnce(
          [](id<ArcImportDelegate> delegate, NSString* browser,
             base::RepeatingCallback<bool()> is_locked,
             base::OnceCallback<void(bool)> proceed, bool locked) {
            if (!locked) {
              std::move(proceed).Run(true);
              return;
            }
            SEL new_selector = @selector(didImportLockDialogShow:completion:);
            SEL old_selector =
                @selector(didImportLockDialogShow:withDialogBody:completion:);
            if (![delegate respondsToSelector:new_selector] &&
                ![delegate respondsToSelector:old_selector]) {
              std::move(proceed).Run(false);
              return;
            }
            auto pending = std::make_shared<base::OnceCallback<void(bool)>>(
                std::move(proceed));
            base::RepeatingCallback<bool()> check = is_locked;
            NSString* title =
                [NSString stringWithFormat:@"Quit %@ to continue importing",
                                           browser];
            NSString* body = [NSString
                stringWithFormat:
                    @"%@ is still running and holds its data. "
                    @"Quit %@, then continue.",
                    browser, browser];
            void (^completion)(BOOL) = ^(BOOL continue_import) {
              ArcPostToMain(^{
                if (!*pending) {
                  return;
                }
                if (!continue_import) {
                  std::move(*pending).Run(false);
                  return;
                }
                WaitForSourceUnlocked(delegate, browser, check,
                                      std::move(*pending));
              });
            };
            // 1.171.0 replaced the two-string callback with one carrying an
            // ArcImportLockDialogData and implements nothing under the old
            // selector, so the new one wins when both answer.
            if ([delegate respondsToSelector:new_selector]) {
              [delegate didImportLockDialogShow:
                            [[ArcImportLockDialogData alloc]
                                initArcWithTitle:title
                                            body:body
                            confirmButtonCaption:@"Continue"]
                                      completion:completion];
            } else {
              [delegate didImportLockDialogShow:title
                                 withDialogBody:body
                                     completion:completion];
            }
          },
          delegate, browser, is_locked, std::move(proceed)));
}

bool FirefoxIsLocked(base::FilePath path) {
  FirefoxProfileLock lock(path);
  return !lock.HasAcquired();
}

// Forwards ExternalProcessImporterHost progress to the ArcImportDelegate and
// deletes itself after ImportEnded, when the host deletes itself too. The app
// asserts on an end without a start, so every requested bit gets exactly one
// start and one end (runtime-observations.md 12.6).
class ImportObserver : public importer::ImporterProgressObserver {
 public:
  ImportObserver(ArcImportSourceProfile* source,
                 uint16_t items,
                 id<ArcImportDelegate> delegate)
      : source_(source), pending_(items), delegate_(delegate) {}

  void ImportStarted() override {
    if ([delegate_ respondsToSelector:@selector(didImportStart:)]) {
      [delegate_ didImportStart:source_];
    }
  }

  void ImportItemStarted(user_data_importer::ImportItem item) override {
    Start(static_cast<uint16_t>(item));
  }

  void ImportItemEnded(user_data_importer::ImportItem item) override {
    End(static_cast<uint16_t>(item));
  }

  void ImportEnded() override {
    for (uint16_t bit = 1; bit && (pending_ || started_); bit <<= 1) {
      if (started_ & bit) {
        End(bit);
      } else if (pending_ & bit) {
        Start(bit);
        End(bit);
      }
    }
    id<ArcImportDelegate> delegate = delegate_;
    ArcImportSourceProfile* source = source_;
    delete this;
    if ([delegate respondsToSelector:@selector(didImportEnd:withError:)]) {
      [delegate didImportEnd:source withError:nil];
    }
  }

 private:
  ~ImportObserver() override = default;

  void Start(uint16_t item) {
    if (!(pending_ & item)) {
      return;
    }
    pending_ &= ~item;
    started_ |= item;
    if ([delegate_ respondsToSelector:@selector
                   (didImportCategoryStart:withCategory:)]) {
      [delegate_ didImportCategoryStart:source_ withCategory:item];
    }
  }

  void End(uint16_t item) {
    if (!(started_ & item)) {
      return;
    }
    started_ &= ~item;
    if ([delegate_ respondsToSelector:@selector
                   (didImportCategoryEnd:withCategory:withError:)]) {
      [delegate_ didImportCategoryEnd:source_ withCategory:item withError:nil];
    }
  }

  ArcImportSourceProfile* source_;
  uint16_t pending_;
  uint16_t started_ = 0;
  // The app keeps no other reference while the import runs.
  id<ArcImportDelegate> delegate_;
};

void StartFirefoxImport(Profile* profile,
                        ArcImportSourceProfile* import,
                        uint16_t items,
                        id<ArcImportDelegate> delegate) {
  const user_data_importer::SourceProfile* source = [import arc_sourceProfile];
  WaitForSourceUnlocked(
      delegate, @"Firefox",
      base::BindRepeating(&FirefoxIsLocked, source->source_path),
      base::BindOnce(
          [](Profile* profile, ArcImportSourceProfile* import, uint16_t items,
             id<ArcImportDelegate> delegate, bool proceed) {
            if (!proceed || !ProfileIsAlive(profile)) {
              if ([delegate respondsToSelector:@selector
                            (didImportEnd:withError:)]) {
                [delegate didImportEnd:import
                             withError:ImportError(@"The import was cancelled.")];
              }
              return;
            }
            // Both delete themselves when the import ends.
            auto* host = new ExternalProcessImporterHost();
            host->set_headless();
            host->set_observer(new ImportObserver(import, items, delegate));
            host->StartImportSettings(*[import arc_sourceProfile], profile,
                                      items & aimport::kChromiumImporterItems,
                                      MakeWriter(profile).get());
          },
          profile, import, items, delegate));
}

using CookieKey = std::tuple<std::string, std::string, std::string>;

CookieKey KeyOf(const net::CanonicalCookie& cookie) {
  return {cookie.Name(), cookie.Domain(), cookie.Path()};
}

// One import from Safari or a Chromium-family browser: each category is read
// on a blocking sequence and written on the UI thread, in ImportItem order.
class OwnImportJob : public base::RefCounted<OwnImportJob> {
 public:
  OwnImportJob(Profile* profile,
               ArcBrowserContext* context,
               ArcImportSourceProfile* import,
               uint16_t items,
               bool skip_existing_cookies,
               std::optional<std::set<std::string>> allowed_extensions,
               id<ArcImportDelegate> delegate)
      : profile_(profile),
        context_(context),
        import_(import),
        source_(*[import arc_detectedProfile]),
        remaining_(items),
        skip_existing_cookies_(skip_existing_cookies),
        allowed_extensions_(std::move(allowed_extensions)),
        delegate_(delegate),
        writer_(MakeWriter(profile)) {}

  void Start() {
    if (source_.source_id != aimport::kSourceSafari) {
      Begin(true);
      return;
    }
    WaitForSourceUnlocked(delegate_, @"Safari",
                          base::BindRepeating(&aimport::SafariIsRunning),
                          base::BindOnce(&OwnImportJob::Begin, base::WrapRefCounted(this)));
  }

 private:
  friend class base::RefCounted<OwnImportJob>;
  ~OwnImportJob() = default;

  void Begin(bool proceed) {
    if (!proceed) {
      Finish(ImportError(@"The import was cancelled."));
      return;
    }
    if ([delegate_ respondsToSelector:@selector(didImportStart:)]) {
      [delegate_ didImportStart:import_];
    }
    Next();
  }

  void Next() {
    if (!ProfileIsAlive(profile_)) {
      Finish(ImportError(@"The browser context is gone."));
      return;
    }
    if (!remaining_) {
      Finish(nil);
      return;
    }
    current_ = static_cast<uint16_t>(remaining_ & (~remaining_ + 1));
    remaining_ &= ~current_;
    if ([delegate_ respondsToSelector:@selector
                   (didImportCategoryStart:withCategory:)]) {
      [delegate_ didImportCategoryStart:import_ withCategory:current_];
    }
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(&aimport::ReadItem, source_, current_),
        base::BindOnce(&OwnImportJob::Write, base::WrapRefCounted(this)));
  }

  void Write(aimport::ReadResult result) {
    if (!ProfileIsAlive(profile_)) {
      Finish(ImportError(@"The browser context is gone."));
      return;
    }
    error_ = result.error.empty()
                 ? nil
                 : ImportError(base::SysUTF8ToNSString(result.error));
    switch (current_) {
      case aimport::kCategoryHistory:
        writer_->AddHistoryPage(
            result.history, source_.source_id == aimport::kSourceSafari
                                ? history::SOURCE_SAFARI_IMPORTED
                                : history::SOURCE_OS_MIGRATION_IMPORTED);
        break;
      case aimport::kCategoryBookmarks:
        WriteBookmarks(std::move(result.bookmarks));
        return;
      case aimport::kCategoryCookies:
        WriteCookies(std::move(result.cookies));
        return;
      case aimport::kCategoryExtensions:
        InstallExtensions(std::move(result.extensions));
        return;
      case aimport::kCategoryPasswords:
        for (const auto& form : result.passwords) {
          writer_->AddPasswordForm(form);
        }
        break;
      case aimport::kCategoryAutofill:
        if (!result.autocomplete.empty()) {
          writer_->AddAutocompleteFormDataEntries(result.autocomplete);
        }
        break;
      case aimport::kCategoryPayments:
        WriteCards(result.cards);
        break;
      default:
        break;
    }
    EndCategory();
  }

  void WriteBookmarks(
      std::vector<user_data_importer::ImportedBookmarkEntry> entries) {
    bookmarks::BookmarkModel* model =
        BookmarkModelFactory::GetForBrowserContext(profile_);
    if (model && !model->loaded()) {
      content::GetUIThreadTaskRunner({})->PostDelayedTask(
          FROM_HERE,
          base::BindOnce(&OwnImportJob::WriteBookmarks,
                         base::WrapRefCounted(this), std::move(entries)),
          base::Milliseconds(100));
      return;
    }
    if (model) {
      ImportedBookmarks().erase(profile_);
      writer_->AddBookmarks(
          entries, u"Imported From " + base::UTF8ToUTF16(source_.name));
    }
    EndCategory();
  }

  void WriteCookies(std::vector<std::unique_ptr<net::CanonicalCookie>> cookies) {
    network::mojom::CookieManager* manager =
        profile_->GetDefaultStoragePartition()
            ->GetCookieManagerForBrowserProcess();
    if (!manager || cookies.empty()) {
      EndCategory();
      return;
    }
    if (!skip_existing_cookies_) {
      SetCookies(std::move(cookies), {});
      return;
    }
    manager->GetAllCookies(base::BindOnce(
        [](scoped_refptr<OwnImportJob> job,
           std::vector<std::unique_ptr<net::CanonicalCookie>> cookies,
           const std::vector<net::CanonicalCookie>& existing) {
          std::set<CookieKey> keys;
          for (const auto& cookie : existing) {
            keys.insert(KeyOf(cookie));
          }
          job->SetCookies(std::move(cookies), std::move(keys));
        },
        scoped_refptr<OwnImportJob>(this), std::move(cookies)));
  }

  void SetCookies(std::vector<std::unique_ptr<net::CanonicalCookie>> cookies,
                  std::set<CookieKey> skip) {
    network::mojom::CookieManager* manager =
        ProfileIsAlive(profile_) ? profile_->GetDefaultStoragePartition()
                                       ->GetCookieManagerForBrowserProcess()
                                 : nullptr;
    if (!manager) {
      EndCategory();
      return;
    }
    std::vector<std::unique_ptr<net::CanonicalCookie>> to_set;
    for (auto& cookie : cookies) {
      if (!skip.count(KeyOf(*cookie))) {
        to_set.push_back(std::move(cookie));
      }
    }
    base::RepeatingClosure done = base::BarrierClosure(
        to_set.size(), base::BindOnce(&OwnImportJob::EndCategory, base::WrapRefCounted(this)));
    for (const auto& cookie : to_set) {
      GURL url = net::cookie_util::CookieOriginToURL(cookie->Domain(),
                                                     cookie->SecureAttribute());
      manager->SetCanonicalCookie(
          *cookie, url, net::CookieOptions::MakeAllInclusive(),
          base::BindOnce([](base::RepeatingClosure done,
                            net::CookieAccessResult) { done.Run(); },
                         done));
    }
    if (to_set.empty()) {
      EndCategory();
    }
  }

  // Installs Web Store extensions through the context's normal entry point,
  // so the app hears of each one through its usual extension callbacks.
  // Unpacked ones are skipped: their folder belongs to the other browser and
  // installing them turns on developer mode; extensions disabled in the
  // source stay disabled (runtime-observations.md 13.3).
  void InstallExtensions(std::vector<aimport::SourceExtension> sources) {
    ArcBrowserContextExtensions* extensions = context_.extensions;
    extensions::ExtensionRegistry* registry =
        extensions::ExtensionRegistry::Get(profile_);
    std::vector<aimport::SourceExtension> wanted;
    for (auto& source : sources) {
      if (!source.unpacked &&
          (!allowed_extensions_ ||
           allowed_extensions_->count(source.id)) &&
          !registry->GetInstalledExtension(source.id)) {
        wanted.push_back(std::move(source));
      }
    }
    if (!extensions || wanted.empty()) {
      EndCategory();
      return;
    }
    scoped_refptr<OwnImportJob> job(this);
    auto failures = std::make_shared<int>(0);
    base::RepeatingClosure done = base::BarrierClosure(
        wanted.size(), base::BindOnce(
                           [](scoped_refptr<OwnImportJob> job,
                              std::shared_ptr<int> failures) {
                             if (*failures) {
                               job->error_ = ImportError([NSString
                                   stringWithFormat:@"%d extensions could not "
                                                    @"be installed.",
                                                    *failures]);
                             }
                             job->EndCategory();
                           },
                           job, failures));
    raw_ptr<Profile> profile = profile_;
    for (const auto& source : wanted) {
      std::string id = source.id;
      bool disable = source.disabled;
      [extensions
          installExtensionFromWebstore:base::SysUTF8ToNSString(id)
                            unattended:YES
                            completion:^(NSString*, NSUInteger result) {
                              if (result != 0) {
                                ++*failures;
                              } else if (disable && profile) {
                                extensions::ExtensionRegistrar::Get(profile)
                                    ->DisableExtension(
                                        id, {extensions::disable_reason::
                                                 DISABLE_USER_ACTION});
                              }
                              done.Run();
                            }];
    }
  }

  void WriteCards(const std::vector<autofill::CreditCard>& cards) {
    if (cards.empty()) {
      return;
    }
    autofill::PersonalDataManager* manager =
        autofill::PersonalDataManagerFactory::GetForBrowserContext(profile_);
    if (!manager) {
      return;
    }
    autofill::PaymentsDataManager& payments = manager->payments_data_manager();
    std::set<std::u16string> numbers;
    for (const autofill::CreditCard* card : payments.GetLocalCreditCards()) {
      numbers.insert(card->number());
    }
    for (const auto& card : cards) {
      if (numbers.insert(card.number()).second) {
        payments.AddCreditCard(card);
      }
    }
  }

  void EndCategory() {
    if ([delegate_ respondsToSelector:@selector
                   (didImportCategoryEnd:withCategory:withError:)]) {
      [delegate_ didImportCategoryEnd:import_
                         withCategory:current_
                            withError:error_];
    }
    error_ = nil;
    Next();
  }

  void Finish(NSError* error) {
    if ([delegate_ respondsToSelector:@selector(didImportEnd:withError:)]) {
      [delegate_ didImportEnd:import_ withError:error];
    }
  }

  raw_ptr<Profile> profile_;
  __weak ArcBrowserContext* context_;
  ArcImportSourceProfile* import_;
  const aimport::DetectedProfile source_;
  uint16_t remaining_;
  uint16_t current_ = 0;
  const bool skip_existing_cookies_;
  const std::optional<std::set<std::string>> allowed_extensions_;
  // The app keeps no other reference while the import runs.
  id<ArcImportDelegate> delegate_;
  NSError* error_ = nil;
  scoped_refptr<ArcProfileWriter> writer_;
};

}  // namespace

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"

@implementation ArcBrowserApplication (Import)

- (void)beginImportSequence {
}

- (void)endImportSequence {
}

- (void)availableImportSources:(void (^)(NSArray*))importSources {
  void (^completion)(NSArray*) = [importSources copy];
  DetectSourceProfiles(^(const Detection& detection) {
    NSMutableIndexSet* ids = [NSMutableIndexSet indexSet];
    for (ArcImportSourceProfile* profile in detection.profiles) {
      [ids addIndex:profile.type];
    }
    if (detection.safari_present) {
      [ids addIndex:aimport::kSourceSafari];
    }
    NSMutableArray<ArcImportSource*>* sources = [NSMutableArray array];
    [ids enumerateIndexesUsingBlock:^(NSUInteger sourceID, BOOL*) {
      [sources addObject:[[ArcImportSource alloc]
                             initArcWithSourceID:sourceID
                                            type:sourceID]];
    }];
    ArcPostCompletion(completion, ^{
      completion(sources);
    });
  });
}

- (void)availableImportSourceProfiles:(void (^)(NSArray*))importSourceProfiles {
  void (^completion)(NSArray*) = [importSourceProfiles copy];
  DetectSourceProfiles(^(const Detection& detection) {
    NSArray* profiles = detection.profiles;
    ArcPostCompletion(completion, ^{
      completion(profiles);
    });
  });
}

// Load access (runtime-observations.md 11.5): 0 complete, 1 restricted, which
// is Safari's data without Full Disk Access. Source 12 (Safari exported data)
// is never offered; the app has no use for it (12.6, Q102).
- (void)loadImportSourceProfiles:(NSInteger)importSourceProfiles
                      completion:
                          (void (^)(NSArray*, NSInteger, NSError*))completion {
  void (^callback)(NSArray*, NSInteger, NSError*) = [completion copy];
  NSInteger wanted = importSourceProfiles == aimport::kSourceEdgeLegacy
                         ? aimport::kSourceEdge
                         : importSourceProfiles;
  DetectSourceProfiles(^(const Detection& detection) {
    NSMutableArray<ArcImportSourceProfile*>* matching = [NSMutableArray array];
    for (ArcImportSourceProfile* profile in detection.profiles) {
      if (profile.type == wanted) {
        [matching addObject:profile];
      }
    }
    NSInteger access = wanted == aimport::kSourceSafari && matching.count == 0 &&
                               detection.safari_present
                           ? 1
                           : 0;
    ArcPostCompletion(callback, ^{
      callback(matching, access, nil);
    });
  });
}

@end

@implementation ArcBrowserContext (Import)

// nil allowedExtensions means no filter, otherwise extension ids (strings or
// ArcExtensionInfo). didImportSessionWindows: is never sent; 0x800 is never
// offered (runtime-observations.md 12.6). skipExistingCookies YES keeps a
// cookie that already exists with the same name, domain and path (11.5,
// "presumably").
// TODO(arc-alive): bookmarkImportTargets is not applied (the app passes nil).
- (BOOL)import:(ArcImportSourceProfile*)import
                withCategories:(NSInteger)categories
         withAllowedExtensions:(id)allowedExtensions
     withBookmarkImportTargets:(ArcBookmarkImportTargets*)bookmarkImportTargets
           skipExistingCookies:(BOOL)skipExistingCookies
                  withDelegate:(id<ArcImportDelegate>)delegate
                         error:(NSError**)error {
  Profile* profile = self.arc_profile;
  bool known = import && ([import arc_sourceProfile] ||
                          [import arc_detectedProfile]);
  uint16_t items = static_cast<uint16_t>(categories) &
                   (known ? static_cast<uint16_t>(import.supportedCategories)
                          : 0);
  if (!profile || !known || !items) {
    if (error) {
      *error = ImportError(!profile ? @"The browser context is gone."
                           : !known ? @"Unknown import source profile."
                                    : @"Nothing to import.");
    }
    return NO;
  }
  if ([delegate respondsToSelector:@selector(didImportInitialize:)]) {
    [delegate didImportInitialize:import];
  }
  if ([import arc_sourceProfile]) {
    ImportedBookmarks().erase(profile);
    StartFirefoxImport(profile, import, items, delegate);
    return YES;
  }
  std::optional<std::set<std::string>> allowed;
  if ([allowedExtensions isKindOfClass:[NSArray class]]) {
    allowed.emplace();
    for (id entry in (NSArray*)allowedExtensions) {
      NSString* extensionId = [entry isKindOfClass:[ArcExtensionInfo class]]
                                  ? [(ArcExtensionInfo*)entry id]
                                  : entry;
      if ([extensionId isKindOfClass:[NSString class]]) {
        allowed->insert(base::SysNSStringToUTF8(extensionId));
      }
    }
  }
  base::MakeRefCounted<OwnImportJob>(profile, self, import, items,
                                     skipExistingCookies, std::move(allowed),
                                     delegate)
      ->Start();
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

// The argument is the path of a Safari-exported Passwords.csv
// (runtime-observations.md 11.5); its entries go to the profile's password
// store.
- (void)importPasswords:(id)importPasswords {
  NSString* path = [importPasswords isKindOfClass:[NSURL class]]
                       ? [(NSURL*)importPasswords path]
                       : importPasswords;
  Profile* profile = self.arc_profile;
  if (!profile || ![path isKindOfClass:[NSString class]] || !path.length) {
    return;
  }
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(&aimport::ReadSafariPasswordsCSV,
                     base::FilePath(base::SysNSStringToUTF8(path))),
      base::BindOnce(
          [](Profile* profile, aimport::ReadResult result) {
            if (!ProfileIsAlive(profile)) {
              return;
            }
            scoped_refptr<ArcProfileWriter> writer = MakeWriter(profile);
            for (const auto& form : result.passwords) {
              writer->AddPasswordForm(form);
            }
          },
          profile));
}

@end

#pragma clang diagnostic pop
