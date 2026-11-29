#import "arc/api/ArcCore.h"

#include <memory>

#import "arc/core/arc_bundled_extensions.h"
#import "arc/core/arc_br_cookies.h"
#import "arc/core/arc_br_favicons.h"
#import "arc/core/arc_br_profiles.h"
#import "arc/core/arc_br_site_settings.h"
#import "arc/core/arc_engine.h"
#import "arc/core/arc_autocomplete.h"
#import "arc/core/arc_dh_metrics.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#import "arc/core/arc_web_contents_internal.h"
#include "base/memory/raw_ptr.h"
#include "base/scoped_observation.h"
#include "chrome/browser/profiles/profile_observer.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_attributes_entry.h"
#include "chrome/browser/profiles/profile_attributes_storage.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/search_engines/template_url_service_factory.h"
#include "components/search_engines/template_url_service.h"
#include "content/public/browser/web_contents.h"

@interface ArcBrowserContext ()
- (void)arc_profileWillBeDestroyed;
@end

namespace {

NSMapTable<NSValue*, ArcBrowserContext*>* ContextRegistry() {
  static NSMapTable<NSValue*, ArcBrowserContext*>* registry =
      [NSMapTable strongToStrongObjectsMapTable];
  return registry;
}

class ProfileLifetimeObserver : public ProfileObserver {
 public:
  ProfileLifetimeObserver(Profile* profile, ArcBrowserContext* owner)
      : owner_(owner) {
    observation_.Observe(profile);
  }

  void OnProfileWillBeDestroyed(Profile* profile) override {
    observation_.Reset();
    [owner_ arc_profileWillBeDestroyed];
  }

 private:
  __weak ArcBrowserContext* owner_;
  base::ScopedObservation<Profile, ProfileObserver> observation_{this};
};

ProfileAttributesEntry* AttributesEntryForProfile(Profile* profile) {
  if (!profile || !g_browser_process || !g_browser_process->profile_manager()) {
    return nullptr;
  }
  return g_browser_process->profile_manager()
      ->GetProfileAttributesStorage()
      .GetProfileAttributesWithPath(profile->GetPath());
}

}  // namespace

@implementation ArcBrowserContextID

- (instancetype)initArcWithDirectoryBasename:(NSString*)directoryBasename
                                  isIncognito:(BOOL)isIncognito {
  if ((self = [super init])) {
    _directoryBasename = [directoryBasename copy];
    _isIncognito = isIncognito;
  }
  return self;
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  if (![other isKindOfClass:[ArcBrowserContextID class]]) {
    return NO;
  }
  ArcBrowserContextID* otherID = other;
  return otherID.isIncognito == _isIncognito &&
         [otherID.directoryBasename isEqualToString:_directoryBasename];
}

- (NSUInteger)hash {
  return _directoryBasename.hash ^ (_isIncognito ? 1 : 0);
}

#include "arc/gen/stubs/ArcBrowserContextID.inc"

@end

@implementation ArcBrowserContextAttributes

- (instancetype)initArcWithDirectoryBasename:(NSString*)directoryBasename
                              userVisibleName:(NSString*)userVisibleName
                                    userColor:(ArcColor*)userColor {
  if ((self = [super init])) {
    _directoryBasename = [directoryBasename copy];
    _userVisibleName = [userVisibleName copy];
    _userColor = userColor;
  }
  return self;
}

#include "arc/gen/stubs/ArcBrowserContextAttributes.inc"

@end

// Category files (for example arc_bookmarks.mm) implement part of the class;
// tools/gen_api.py stubs every selector no file implements.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation ArcBrowserContext {
  // Cleared when ProfileManager destroys the profile; the wrapper then stays
  // messageable but inert.
  raw_ptr<Profile> _profile;
  std::unique_ptr<ProfileLifetimeObserver> _lifetimeObserver;
  NSUInteger _hash;
  __weak id<ArcBrowserContextDelegate> _delegate;
}

@synthesize preferences = _preferences;
@synthesize history = _history;
@synthesize downloads = _downloads;
@synthesize effects = _effects;
@synthesize pageContentExtraction = _pageContentExtraction;
@synthesize metrics = _metrics;
@synthesize extensions = _extensions;
@synthesize id = _id;

+ (ArcBrowserContext*)arc_contextForProfile:(Profile*)profile {
  if (!profile) {
    return nil;
  }
  NSValue* key = [NSValue valueWithPointer:profile];
  ArcBrowserContext* context = [ContextRegistry() objectForKey:key];
  if (!context) {
    arc::ObserveProfileAttributes();
    context = [[ArcBrowserContext alloc] initArcWithProfile:profile];
    [ContextRegistry() setObject:context forKey:key];
  }
  return context;
}

- (instancetype)initArcWithProfile:(Profile*)profile {
  if ((self = [super init])) {
    _profile = profile;
    _id = [[ArcBrowserContextID alloc]
        initArcWithDirectoryBasename:base::SysUTF8ToNSString(
                                          profile->GetBaseName().value())
                          isIncognito:profile->IsOffTheRecord()];
    _lifetimeObserver = std::make_unique<ProfileLifetimeObserver>(profile, self);
    _hash = reinterpret_cast<NSUInteger>(profile);
    arc::StartBundledExtensions(profile);
    // The app lists search engines right after looking up a context; start
    // reading the keyword data now so that the list is complete by then.
    if (TemplateURLService* service =
            TemplateURLServiceFactory::GetForProfile(profile)) {
      service->Load();
    }
  }
  return self;
}

- (void)arc_profileWillBeDestroyed {
  Profile* profile = _profile.get();
  [ContextRegistry() removeObjectForKey:[NSValue valueWithPointer:profile]];
  _profile = nullptr;
  _lifetimeObserver.reset();
  id<ArcBrowserContextDelegate> delegate = _delegate;
  if (!arc::IsShuttingDown() &&
      [delegate respondsToSelector:@selector(didDestroy:)]) {
    [delegate didDestroy:self];
  }
}

- (Profile*)arc_profile {
  return _profile.get();
}

- (ArcBrowserContextPreferences*)preferences {
  if (!_preferences) {
    _preferences = [[ArcBrowserContextPreferences alloc] init];
    _preferences.owner = self;
  }
  return _preferences;
}

- (ArcBrowserContextHistory*)history {
  if (!_history) {
    _history = [[ArcBrowserContextHistory alloc] init];
    _history.owner = self;
  }
  return _history;
}

- (ArcBrowserContextDownloads*)downloads {
  if (!_downloads) {
    _downloads = [[ArcBrowserContextDownloads alloc] init];
    _downloads.owner = self;
  }
  return _downloads;
}

- (ArcBrowserContextEffects*)effects {
  if (!_effects) {
    _effects = [[ArcBrowserContextEffects alloc] init];
    _effects.owner = self;
  }
  return _effects;
}

- (ArcBrowserContextPageContentExtraction*)pageContentExtraction {
  if (!_pageContentExtraction) {
    _pageContentExtraction =
        [[ArcBrowserContextPageContentExtraction alloc] init];
    _pageContentExtraction.owner = self;
  }
  return _pageContentExtraction;
}

- (ArcMetrics*)metrics {
  if (!_metrics) {
    _metrics = [[ArcMetrics alloc] initArcWithContext:self];
  }
  return _metrics;
}

- (ArcBrowserContextExtensions*)extensions {
  if (!_extensions) {
    _extensions = [[ArcBrowserContextExtensions alloc] init];
    _extensions.owner = self;
  }
  return _extensions;
}

- (ArcBrowserContextID*)id {
  return _id;
}

- (NSString*)userVisibleName {
  if (ProfileAttributesEntry* entry = AttributesEntryForProfile(_profile.get())) {
    return base::SysUTF16ToNSString(entry->GetLocalProfileName());
  }
  return _id.directoryBasename;
}

- (void)setUserVisibleName:(NSString*)userVisibleName {
  if (ProfileAttributesEntry* entry = AttributesEntryForProfile(_profile.get())) {
    entry->SetLocalProfileName(base::SysNSStringToUTF16(userVisibleName ?: @""),
                               /*is_default_name=*/false);
  }
}

- (void)setDelegate:(id<ArcBrowserContextDelegate>)delegate {
  _delegate = delegate;
}

- (id<ArcBrowserContextDelegate>)arc_delegate {
  return _delegate;
}

- (ArcWebContents*)createWebContents:(ArcWebContentsConfiguration*)webContents {
  return [self arc_createWebContents:webContents browser:nil];
}

- (ArcBrowserContextAutocomplete*)createAutocompleteControllerWithProviders:
    (NSUInteger)providers {
  return arc::ContextCreateAutocompleteController(self, providers);
}

- (ArcWebContents*)arc_createWebContents:(ArcWebContentsConfiguration*)config
                                 browser:(ArcBrowser*)browser {
  if (!_profile) {
    return nil;
  }
  content::WebContents::CreateParams params(_profile.get());
  params.initially_hidden = config ? config.initiallyHidden : YES;
  std::unique_ptr<content::WebContents> contents =
      content::WebContents::Create(params);
  ArcWebContents* webContents =
      [[ArcWebContents alloc] initArcWithWebContents:std::move(contents)
                                             context:self
                                             browser:browser];
  [webContents arc_applyConfiguration:config];
  return webContents;
}

- (ArcWebContents*)arc_createNonTabWebContentsForBrowser:(ArcBrowser*)browser {
  if (!_profile) {
    return nil;
  }
  content::WebContents::CreateParams params(_profile.get());
  params.initially_hidden = YES;
  ArcWebContents* webContents = [[ArcWebContents alloc]
      initArcNonTabWithWebContents:content::WebContents::Create(params)
                           context:self
                           browser:browser];
  [webContents arc_applyConfiguration:nil];
  return webContents;
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  if (![other isKindOfClass:[ArcBrowserContext class]] || !_profile) {
    return NO;
  }
  return ((ArcBrowserContext*)other).arc_profile == _profile.get();
}

- (void)getAllCookies:(void (^)(NSArray*))allCookies {
  arc::GetCookies(_profile.get(), nil, allCookies);
}

- (void)getAllCookies:(id)allCookies completion:(void (^)(NSArray*))completion {
  arc::GetCookies(_profile.get(), allCookies, completion);
}

- (void)deleteAllCookies:(void (^)(NSUInteger))allCookies {
  arc::DeleteAllCookies(_profile.get(), allCookies);
}

- (void)favicon:(id)favicon completion:(void (^)(NSImage*))completion {
  arc::GetFavicon(_profile.get(), favicon, completion);
}

- (void)favicon:(id)favicon
         iconTypes:(NSInteger)iconTypes
      sizeInPixels:(NSInteger)pixels
    fallbackToHost:(BOOL)host
        completion:(void (^)(NSImage*))completion {
  arc::GetSizedFavicon(_profile.get(), favicon, iconTypes, pixels, host,
                       completion);
}

- (void)faviconTempFileForPage:(id)page
                     iconTypes:(NSInteger)iconTypes
                  sizeInPixels:(NSInteger)pixels
                fallbackToHost:(BOOL)host
                    completion:(void (^)(NSURL*))completion {
  arc::GetFaviconTempFile(_profile.get(), page, iconTypes, pixels, host,
                          completion);
}

- (void)setFaviconData:(id)faviconData
               forPage:(id)page
               iconURL:(id)iconURL
              iconType:(NSInteger)iconType
            completion:(void (^)(BOOL))completion {
  arc::SetFaviconData(_profile.get(), faviconData, page, iconURL, iconType,
                      completion);
}

- (id)getContentSettingForOrigin:(id)origin
          withContentSettingType:(NSUInteger)contentSettingType {
  return arc::GetContentSetting(_profile.get(), origin, contentSettingType);
}

- (id)getChangedContentSettingsForOrigin:(id)origin {
  return arc::GetChangedContentSettings(_profile.get(), origin);
}

- (void)setContentSettingsForOrigin:(id)origin
            withContentSettingTypes:(id)contentSettingTypes
                    withSiteSetting:(NSUInteger)siteSetting {
  arc::SetContentSettings(_profile.get(), origin, contentSettingTypes,
                          siteSetting);
}

- (void)setPermissionsForOrigin:(id)origin
            withPermissionTypes:(id)permissionTypes
                withSiteSetting:(NSUInteger)siteSetting {
  arc::SetPermissions(_profile.get(), origin, permissionTypes, siteSetting);
}

- (NSUInteger)hash {
  return _hash;
}

// The engine has no ad blocker of its own (ArcFeature 11 is off in stock,
// runtime-observations.md 9.2), so there is nothing to report.
- (void)getAdBlockDebugInfo:(id)adBlockDebugInfo
                 completion:(void (^)(NSString*))completion {
  void (^callback)(NSString*) = [completion copy];
  ArcPostCompletion(callback, ^{
    callback(@"");
  });
}

#include "arc/gen/stubs/ArcBrowserContext.inc"

@end
#pragma clang diagnostic pop
