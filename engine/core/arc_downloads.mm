#import "arc/api/ArcCore.h"

#include <map>
#include <memory>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "chrome/browser/download/chrome_download_manager_delegate.h"
#include "chrome/browser/download/download_core_service.h"
#include "chrome/browser/download/download_core_service_factory.h"
#include "chrome/browser/history/history_service_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "components/download/content/public/all_download_item_notifier.h"
#include "components/download/public/common/download_item.h"
#include "components/download/public/common/download_path_reservation_tracker.h"
#include "components/download/public/common/download_url_parameters.h"
#include "components/history/core/browser/history_service.h"
#include "components/keyed_service/core/service_access_type.h"
#include "content/public/browser/download_item_utils.h"
#include "content/public/browser/download_manager.h"
#include "net/base/apple/url_conversions.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "url/gurl.h"

namespace {

// runtime-observations.md 7.6.
constexpr double kFilenameCompletionTimeout = 15.0;
constexpr NSUInteger kFeatureAppNamesDownloads = 2;

constexpr net::NetworkTrafficAnnotationTag kStartDownloadAnnotation =
    net::DefineNetworkTrafficAnnotation("arc_core_start_download", R"(
        semantics {
          sender: "ArcCore"
          description: "Downloads a file the embedding app asked for."
          trigger: "-[ArcBrowserContextDownloads startDownload:error:]."
          data: "None beyond the request for the URL."
          destination: WEBSITE
        }
        policy {
          cookies_allowed: YES
          cookies_store: "user"
          setting: "None."
          policy_exception_justification: "Not implemented."
        })");

NSString* StringOrEmpty(const std::string& value) {
  return base::SysUTF8ToNSString(value) ?: @"";
}

bool IsSavePromptWaitingForTarget(download::DownloadItem* item) {
  return item->GetTargetDisposition() ==
             download::DownloadItem::TARGET_DISPOSITION_PROMPT &&
         item->GetTargetFilePath().empty();
}

}  // namespace

@interface ArcDownloadItem ()
- (instancetype)initArcWithItem:(download::DownloadItem*)item
                        context:(ArcBrowserContext*)context;
@end

@interface ArcBrowserContextDownloads ()
- (void)arc_managerInitialized;
- (void)arc_itemCreated:(download::DownloadItem*)item;
- (void)arc_itemUpdated:(download::DownloadItem*)item;
- (void)arc_itemRemoved:(download::DownloadItem*)item;
- (BOOL)arc_determineFilename:(download::DownloadItem*)item
              suggestedPath:(const base::FilePath&)suggestedPath
                   callback:(base::OnceCallback<void(const base::FilePath&)>&)
                                callback;
@end

namespace arc {

// Chrome's delegate, except that the app picks the filename when it asked
// for that with ArcFeature 2 (runtime-observations.md 9.2). Chrome hands the
// same decision to extensions at this step.
class ArcDownloadManagerDelegate : public ChromeDownloadManagerDelegate {
 public:
  ArcDownloadManagerDelegate(Profile* profile,
                             ArcBrowserContextDownloads* owner)
      : ChromeDownloadManagerDelegate(profile), owner_(owner) {}

 protected:
  void NotifyExtensions(download::DownloadItem* download,
                        const base::FilePath& suggested_virtual_path,
                        NotifyExtensionsCallback callback) override {
    auto shared = std::make_shared<NotifyExtensionsCallback>(std::move(callback));
    base::OnceCallback<void(const base::FilePath&)> chosen = base::BindOnce(
        &ArcDownloadManagerDelegate::OnAppChoseFilename,
        weak_factory_.GetWeakPtr(), download->GetGuid(), shared);
    if ([owner_ arc_determineFilename:download
                        suggestedPath:suggested_virtual_path
                             callback:chosen]) {
      return;
    }
    ChromeDownloadManagerDelegate::NotifyExtensions(
        download, suggested_virtual_path, std::move(*shared));
  }

  // The app's choice replaces the path here rather than through the
  // NotifyExtensions callback: Chrome confines extension suggestions to the
  // download directory and ignores them for file: URLs.
  void ReserveVirtualPath(
      download::DownloadItem* download,
      const base::FilePath& virtual_path,
      bool create_directory,
      download::DownloadPathReservationTracker::FilenameConflictAction
          conflict_action,
      const base::FilePath& containment_directory,
      ReservedPathCallback callback) override {
    auto it = chosen_paths_.find(download->GetGuid());
    if (it == chosen_paths_.end()) {
      ChromeDownloadManagerDelegate::ReserveVirtualPath(
          download, virtual_path, create_directory, conflict_action,
          containment_directory, std::move(callback));
      return;
    }
    base::FilePath path = it->second;
    chosen_paths_.erase(it);
    ChromeDownloadManagerDelegate::ReserveVirtualPath(
        download, path, /*create_directory=*/true,
        download::DownloadPathReservationTracker::UNIQUIFY, path.DirName(),
        std::move(callback));
  }

 private:
  void OnAppChoseFilename(const std::string& guid,
                          std::shared_ptr<NotifyExtensionsCallback> callback,
                          const base::FilePath& path) {
    if (!path.empty()) {
      chosen_paths_[guid] = path;
    }
    std::move(*callback).Run(base::FilePath(),
                             download::DownloadPathReservationTracker::UNIQUIFY);
  }

  __weak ArcBrowserContextDownloads* owner_;
  std::map<std::string, base::FilePath> chosen_paths_;
  base::WeakPtrFactory<ArcDownloadManagerDelegate> weak_factory_{this};
};

class DownloadsBridge : public download::AllDownloadItemNotifier::Observer {
 public:
  DownloadsBridge(content::DownloadManager* manager,
                  ArcBrowserContextDownloads* owner)
      : owner_(owner), notifier_(manager, this) {}
  DownloadsBridge(const DownloadsBridge&) = delete;
  DownloadsBridge& operator=(const DownloadsBridge&) = delete;
  ~DownloadsBridge() override = default;

  void OnManagerInitialized(content::DownloadManager* manager) override {
    [owner_ arc_managerInitialized];
  }
  void OnDownloadCreated(content::DownloadManager* manager,
                         download::DownloadItem* item) override {
    [owner_ arc_itemCreated:item];
  }
  void OnDownloadUpdated(content::DownloadManager* manager,
                         download::DownloadItem* item) override {
    [owner_ arc_itemUpdated:item];
  }
  void OnDownloadRemoved(content::DownloadManager* manager,
                         download::DownloadItem* item) override {
    [owner_ arc_itemRemoved:item];
  }

  content::DownloadManager* manager() { return notifier_.GetManager(); }

 private:
  __weak ArcBrowserContextDownloads* owner_;
  download::AllDownloadItemNotifier notifier_;
};

}  // namespace arc

@implementation ArcDownloadItem {
  __weak ArcBrowserContext* _context;
  NSString* _guid;
  std::string _guidUTF8;
  uint32_t _downloadId;
}

- (instancetype)initArcWithItem:(download::DownloadItem*)item
                        context:(ArcBrowserContext*)context {
  if ((self = [super init])) {
    _context = context;
    _guid = StringOrEmpty(item->GetGuid());
    _guidUTF8 = item->GetGuid();
    _downloadId = item->GetId();
  }
  return self;
}

- (download::DownloadItem*)arc_item {
  Profile* profile = _context.arc_profile;
  content::DownloadManager* manager =
      profile ? profile->GetDownloadManager() : nullptr;
  if (!manager) {
    return nullptr;
  }
  download::DownloadItem* item = manager->GetDownload(_downloadId);
  if (item && item->GetGuid() == _guidUTF8) {
    return item;
  }
  item = manager->GetDownloadByGuid(_guidUTF8);
  if (item) {
    _downloadId = item->GetId();
  }
  return item;
}

- (id)id {
  return _guid;
}

- (BOOL)isEqual:(id)other {
  return self == other || ([other isKindOfClass:[ArcDownloadItem class]] &&
                           [[other id] isEqual:_guid]);
}

- (NSUInteger)hash {
  return _guid.hash;
}

- (BOOL)canResume {
  download::DownloadItem* item = [self arc_item];
  return item && item->CanResume();
}

- (void)cancel:(BOOL)cancel {
  if (download::DownloadItem* item = [self arc_item]) {
    item->Cancel(cancel);
  }
}

- (NSInteger)completedBytes {
  download::DownloadItem* item = [self arc_item];
  return item ? item->GetReceivedBytes() : 0;
}

- (NSInteger)currentSpeed {
  download::DownloadItem* item = [self arc_item];
  return item && item->GetState() == download::DownloadItem::IN_PROGRESS
             ? item->CurrentSpeed()
             : 0;
}

// Chromium's DownloadState plus one (runtime-observations.md 10.17).
- (NSInteger)currentState {
  download::DownloadItem* item = [self arc_item];
  return item ? static_cast<NSInteger>(item->GetState()) + 1 : 0;
}

- (BOOL)isDone {
  download::DownloadItem* item = [self arc_item];
  return item && item->IsDone();
}

- (BOOL)isPaused {
  download::DownloadItem* item = [self arc_item];
  return item && item->IsPaused();
}

- (void)pause {
  if (download::DownloadItem* item = [self arc_item]) {
    item->Pause();
  }
}

- (NSInteger)remainingTimeInSeconds {
  download::DownloadItem* item = [self arc_item];
  base::TimeDelta remaining;
  if (!item || item->GetState() != download::DownloadItem::IN_PROGRESS ||
      !item->TimeRemaining(&remaining)) {
    return -1;
  }
  return remaining.InSeconds();
}

- (void)remove {
  if (download::DownloadItem* item = [self arc_item]) {
    item->Remove();
  }
}

- (void)resume {
  if (download::DownloadItem* item = [self arc_item]) {
    item->Resume(/*user_resume=*/true);
  }
}

- (NSString*)sourceURL {
  download::DownloadItem* item = [self arc_item];
  return item ? StringOrEmpty(item->GetURL().spec()) : @"";
}

- (id)startTime {
  download::DownloadItem* item = [self arc_item];
  return item && !item->GetStartTime().is_null()
             ? item->GetStartTime().ToNSDate()
             : nil;
}

- (NSString*)targetPath {
  download::DownloadItem* item = [self arc_item];
  return item ? StringOrEmpty(item->GetTargetFilePath().value()) : @"";
}

- (NSInteger)totalBytes {
  download::DownloadItem* item = [self arc_item];
  return item ? item->GetTotalBytes() : 0;
}

- (id)webContents {
  download::DownloadItem* item = [self arc_item];
  content::WebContents* contents =
      item ? content::DownloadItemUtils::GetWebContents(item) : nullptr;
  return contents ? [ArcWebContents arc_wrapperForWebContents:contents] : nil;
}

#include "arc/gen/stubs/ArcDownloadItem.inc"

@end

@implementation ArcBrowserContextDownloads {
  __weak id<ArcBrowserContextDownloadsDelegate> _delegate;
  std::unique_ptr<arc::DownloadsBridge> _bridge;
  NSMutableSet<NSString*>* _savePromptsWaitingForTarget;
  BOOL _initializedSent;
  BOOL _initializedPending;
}

- (void)setDelegate:(id<ArcBrowserContextDownloadsDelegate>)delegate {
  _delegate = delegate;
  if (delegate && !_bridge) {
    [self arc_attach];
  }
}

- (void)arc_attach {
  ArcBrowserContext* context = self.owner;
  Profile* profile = context.arc_profile;
  if (!profile) {
    return;
  }
  content::DownloadManager* manager = profile->GetDownloadManager();
  if (DownloadCoreService* service =
          DownloadCoreServiceFactory::GetForBrowserContext(profile)) {
    // Chrome's own setup (history, extension router, id source) runs first;
    // then only the delegate is replaced. This happens when the app installs
    // the delegate right after the profile lookup, before any download, so no
    // id request is pending on the replaced delegate.
    service->GetDownloadManagerDelegate();
    auto delegate =
        std::make_unique<arc::ArcDownloadManagerDelegate>(profile, self);
    arc::ArcDownloadManagerDelegate* raw = delegate.get();
    service->SetDownloadManagerDelegateForTesting(std::move(delegate));
    if (!profile->IsOffTheRecord()) {
      if (history::HistoryService* history =
              HistoryServiceFactory::GetForProfile(
                  profile, ServiceAccessType::EXPLICIT_ACCESS)) {
        history->GetNextDownloadId(raw->GetDownloadIdReceiverCallback());
      }
    }
  }
  _bridge = std::make_unique<arc::DownloadsBridge>(manager, self);
  if (manager->IsManagerInitialized()) {
    [self arc_managerInitialized];
  }
}

- (id<ArcBrowserContextDownloadsDelegate>)arc_liveDelegate {
  return arc::IsShuttingDown() ? nil : _delegate;
}

- (ArcDownloadItem*)arc_wrap:(download::DownloadItem*)item {
  return [[ArcDownloadItem alloc] initArcWithItem:item context:self.owner];
}

- (void)arc_managerInitialized {
  if (_initializedSent || _initializedPending || !_bridge) {
    return;
  }
  _initializedPending = YES;
  __weak ArcBrowserContextDownloads* weakSelf = self;
  ArcPostToMain(^{
    [weakSelf arc_sendInitialized];
  });
}

- (void)arc_sendInitialized {
  _initializedPending = NO;
  if (_initializedSent || !_bridge) {
    return;
  }
  _initializedSent = YES;
  content::DownloadManager* manager = _bridge->manager();
  NSMutableArray<ArcDownloadItem*>* items = [NSMutableArray array];
  if (manager) {
    content::DownloadManager::DownloadVector downloads;
    manager->GetAllDownloads(&downloads);
    for (download::DownloadItem* item : downloads) {
      if (!item->IsTransient()) {
        [items addObject:[self arc_wrap:item]];
      }
    }
  }
  id<ArcBrowserContextDownloadsDelegate> delegate = [self arc_liveDelegate];
  if ([delegate respondsToSelector:@selector
                (browserContext:downloadManagerInitializedWithItems:)]) {
    [delegate browserContext:self.owner
        downloadManagerInitializedWithItems:items];
  }
}

- (void)arc_itemCreated:(download::DownloadItem*)item {
  if (!_initializedSent || item->IsTransient()) {
    return;
  }
  if (IsSavePromptWaitingForTarget(item)) {
    if (!_savePromptsWaitingForTarget) {
      _savePromptsWaitingForTarget = [NSMutableSet set];
    }
    [_savePromptsWaitingForTarget addObject:StringOrEmpty(item->GetGuid())];
    return;
  }
  id<ArcBrowserContextDownloadsDelegate> delegate = [self arc_liveDelegate];
  if ([delegate respondsToSelector:@selector(browserContext:
                                          onDownloadCreated:)]) {
    [delegate browserContext:self.owner onDownloadCreated:[self arc_wrap:item]];
  }
}

- (void)arc_itemUpdated:(download::DownloadItem*)item {
  if (!_initializedSent || item->IsTransient()) {
    return;
  }
  NSString* guid = StringOrEmpty(item->GetGuid());
  BOOL waitingForTarget = IsSavePromptWaitingForTarget(item) ||
                          [_savePromptsWaitingForTarget containsObject:guid];
  BOOL sendCreated = NO;
  if (waitingForTarget && !item->GetTargetFilePath().empty()) {
    [_savePromptsWaitingForTarget removeObject:guid];
    waitingForTarget = NO;
    sendCreated = YES;
  }
  id<ArcBrowserContextDownloadsDelegate> delegate = [self arc_liveDelegate];
  if (sendCreated &&
      [delegate respondsToSelector:@selector(browserContext:
                                          onDownloadCreated:)]) {
    [delegate browserContext:self.owner onDownloadCreated:[self arc_wrap:item]];
  }
  // Integration report 003, finding 5: stock's updates carry the final target
  // path, so none go out while the target is still being chosen. A cancelled
  // save-as download never reaches the app (integration report 022).
  if (waitingForTarget ||
      (item->GetState() == download::DownloadItem::IN_PROGRESS &&
       item->GetTargetFilePath().empty())) {
    if (item->IsDone()) {
      [_savePromptsWaitingForTarget removeObject:guid];
    }
    return;
  }
  if ([delegate respondsToSelector:@selector(browserContext:
                                          onDownloadUpdated:)]) {
    [delegate browserContext:self.owner onDownloadUpdated:[self arc_wrap:item]];
  }
}

- (void)arc_itemRemoved:(download::DownloadItem*)item {
  if (!_initializedSent || item->IsTransient()) {
    return;
  }
  NSString* guid = StringOrEmpty(item->GetGuid());
  if (IsSavePromptWaitingForTarget(item) ||
      [_savePromptsWaitingForTarget containsObject:guid]) {
    [_savePromptsWaitingForTarget removeObject:guid];
    return;
  }
  id<ArcBrowserContextDownloadsDelegate> delegate = [self arc_liveDelegate];
  if ([delegate respondsToSelector:@selector(browserContext:
                                          onDownloadRemoved:)]) {
    [delegate browserContext:self.owner onDownloadRemoved:[self arc_wrap:item]];
  }
}

// Returns NO when Chrome's default step should run. Otherwise the app's
// answer (a filename, an absolute path, or nil for the default) completes
// `callback`, or the default does after kFilenameCompletionTimeout.
- (BOOL)arc_determineFilename:(download::DownloadItem*)item
              suggestedPath:(const base::FilePath&)suggestedPath
                   callback:(base::OnceCallback<void(const base::FilePath&)>&)
                                callback {
  id<ArcBrowserContextDownloadsDelegate> delegate = [self arc_liveDelegate];
  if (![[ArcBrowserApplication arc_current]
          isFeatureEnabled:kFeatureAppNamesDownloads] ||
      ![delegate respondsToSelector:@selector
                 (browserContext:
                     onDeterminingFilename:defaultFilename:completionTimeout:
                                completion:)]) {
    return NO;
  }
  auto pending =
      std::make_shared<base::OnceCallback<void(const base::FilePath&)>>(
          std::move(callback));
  base::FilePath directory = suggestedPath.DirName();
  void (^finish)(NSString*) = ^(NSString* chosen) {
    if (!*pending) {
      return;
    }
    base::FilePath path;
    if ([chosen isKindOfClass:[NSString class]] && chosen.length) {
      path = chosen.isAbsolutePath
                 ? base::FilePath(base::SysNSStringToUTF8(chosen))
                 : directory.Append(base::SysNSStringToUTF8(
                       chosen.lastPathComponent));
    }
    std::move(*pending).Run(path);
  };
  void (^completion)(NSString*) = ^(NSString* chosen) {
    if ([NSThread isMainThread]) {
      finish(chosen);
    } else {
      dispatch_async(dispatch_get_main_queue(), ^{
        finish(chosen);
      });
    }
  };
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE, base::BindOnce(^{
        finish(nil);
      }),
      base::Seconds(kFilenameCompletionTimeout));
  [delegate browserContext:self.owner
       onDeterminingFilename:[self arc_wrap:item]
             defaultFilename:base::SysUTF8ToNSString(
                                 suggestedPath.BaseName().value())
           completionTimeout:kFilenameCompletionTimeout
                  completion:completion];
  return YES;
}

// The app passes an NSURL (runtime-observations.md 10.17).
- (void)startDownload:(id)download error:(NSError**)error {
  Profile* profile = self.owner.arc_profile;
  GURL url;
  if ([download isKindOfClass:[NSURL class]]) {
    url = net::GURLWithNSURL(download);
  } else if ([download isKindOfClass:[NSString class]]) {
    url = GURL(base::SysNSStringToUTF8(download));
  }
  if (!profile || !url.is_valid()) {
    if (error) {
      *error = [NSError
          errorWithDomain:ArcErrorDomain
                     code:-1
                 userInfo:@{
                   NSLocalizedDescriptionKey : profile
                       ? @"startDownload: needs a valid URL"
                       : @"startDownload: the browser context is gone"
                 }];
    }
    return;
  }
  auto params = std::make_unique<download::DownloadUrlParameters>(
      url, kStartDownloadAnnotation);
  params->set_content_initiated(false);
  profile->GetDownloadManager()->DownloadUrl(std::move(params),
                                             /*blob_url_loader_factory=*/nullptr);
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  return [other isKindOfClass:[ArcBrowserContextDownloads class]] &&
         [((ArcBrowserContextDownloads*)other).owner isEqual:self.owner];
}

- (NSUInteger)hash {
  return self.owner.hash;
}

#include "arc/gen/stubs/ArcBrowserContextDownloads.inc"

@end
