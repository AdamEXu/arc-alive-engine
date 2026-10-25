#import "arc/api/ArcCore.h"

#include <memory>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/scoped_observation.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/download/download_prefs.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_attributes_entry.h"
#include "chrome/browser/profiles/profile_attributes_storage.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/search_engines/template_url_service_factory.h"
#include "chrome/browser/ui/profiles/profile_colors_util.h"
#include "chrome/common/pref_names.h"
#include "components/autofill/core/common/autofill_prefs.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings.h"
#include "components/content_settings/core/common/content_settings_types.h"
#include "components/omnibox/browser/omnibox_pref_names.h"
#include "components/password_manager/core/common/password_manager_pref_names.h"
#include "components/prefs/pref_change_registrar.h"
#include "components/prefs/pref_service.h"
#include "components/search_engines/template_url.h"
#include "components/search_engines/search_terms_data.h"
#include "components/search_engines/template_url_data.h"
#include "components/search_engines/template_url_service.h"
#include "components/search_engines/template_url_service_observer.h"
#include "net/base/apple/url_conversions.h"
#include "third_party/skia/include/core/SkColor.h"
#include "url/gurl.h"

@interface ArcSearchEngine ()
- (instancetype)initArcWithTemplateURL:(const TemplateURL*)templateURL
                        searchTermsData:(const SearchTermsData*)searchTermsData;
@end

@interface ArcBrowserContextPreferences ()
- (void)arc_prefsChanged;
- (void)arc_searchEnginesChanged;
@end

namespace {

// Every Chromium token except the search terms is expanded, and the literal
// "{searchTerms}" comes back percent-encoded, as stock returns
// https://www.google.com/search?q=%7BsearchTerms%7D&sourceid=chrome&ie=UTF-8
// (runtime-observations.md 10.15).
std::string ExpandedURL(const TemplateURL* templateURL,
                        const SearchTermsData* searchTermsData) {
  if (searchTermsData && templateURL->url_ref().IsValid(*searchTermsData)) {
    std::string expanded = templateURL->url_ref().ReplaceSearchTerms(
        TemplateURLRef::SearchTermsArgs(u"{searchTerms}"), *searchTermsData);
    if (!expanded.empty()) {
      return expanded;
    }
  }
  std::string url = templateURL->url();
  base::ReplaceSubstringsAfterOffset(&url, 0, "{searchTerms}",
                                     "%7BsearchTerms%7D");
  return url;
}

NSError* PreferencesError(NSString* message) {
  return [NSError errorWithDomain:ArcErrorDomain
                             code:-1
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}

NSString* StringArgument(id value) {
  return [value isKindOfClass:[NSString class]] ? value : nil;
}

// The app passes "%s" for the query and stock stores "{searchTerms}"
// (runtime-observations.md 10.15).
std::string TemplateURLString(NSString* url) {
  std::string value = base::SysNSStringToUTF8(url ?: @"");
  base::ReplaceSubstringsAfterOffset(&value, 0, "%s", "{searchTerms}");
  return value;
}

class PreferencesBridge : public TemplateURLServiceObserver {
 public:
  PreferencesBridge(Profile* profile, ArcBrowserContextPreferences* owner)
      : owner_(owner) {
    registrar_.Init(profile->GetPrefs());
    for (const char* pref :
         {prefs::kPromptForDownload, prefs::kDownloadDefaultDirectory,
          prefs::kSearchSuggestEnabled,
          password_manager::prefs::kCredentialsEnableService,
          autofill::prefs::kAutofillCreditCardEnabled,
          omnibox::kKeywordSpaceTriggeringEnabled}) {
      registrar_.Add(pref, base::BindRepeating(&PreferencesBridge::PrefChanged,
                                               base::Unretained(this)));
    }
    if (TemplateURLService* service =
            TemplateURLServiceFactory::GetForProfile(profile)) {
      observation_.Observe(service);
      service->Load();
    }
  }

  void OnTemplateURLServiceChanged() override {
    if (!arc::IsShuttingDown()) {
      [owner_ arc_searchEnginesChanged];
    }
  }

  void OnTemplateURLServiceShuttingDown() override { observation_.Reset(); }

 private:
  void PrefChanged() {
    if (!arc::IsShuttingDown()) {
      [owner_ arc_prefsChanged];
    }
  }

  __weak ArcBrowserContextPreferences* owner_;
  PrefChangeRegistrar registrar_;
  base::ScopedObservation<TemplateURLService, TemplateURLServiceObserver>
      observation_{this};
};

}  // namespace

@implementation ArcSearchEngine

- (id)init:(id)init keyword:(id)keyword url:(id)url faviconUrl:(id)faviconUrl {
  if ((self = [super init])) {
    _name = [StringArgument(init) copy] ?: @"";
    _keyword = [StringArgument(keyword) copy] ?: @"";
    _url = [StringArgument(url) copy] ?: @"";
    _faviconUrl = [StringArgument(faviconUrl) copy];
  }
  return self;
}

- (instancetype)initArcWithTemplateURL:(const TemplateURL*)templateURL
                        searchTermsData:(const SearchTermsData*)searchTermsData {
  if ((self = [super init])) {
    _name = base::SysUTF16ToNSString(templateURL->short_name());
    _keyword = base::SysUTF16ToNSString(templateURL->keyword());
    _url = base::SysUTF8ToNSString(ExpandedURL(templateURL, searchTermsData));
    if (templateURL->favicon_url().is_valid()) {
      _faviconUrl = base::SysUTF8ToNSString(templateURL->favicon_url().spec());
    }
    _isPrepopulated = templateURL->prepopulate_id() > 0;
    _status = static_cast<NSInteger>(templateURL->is_active());
  }
  return self;
}

- (void*)mutableSearchEngineTemplateURL {
  return nullptr;
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  if (![other isKindOfClass:[ArcSearchEngine class]]) {
    return NO;
  }
  ArcSearchEngine* engine = other;
  return [engine.keyword isEqualToString:_keyword] &&
         [engine.url isEqualToString:_url];
}

- (NSUInteger)hash {
  return _keyword.hash;
}

#include "arc/gen/stubs/ArcSearchEngine.inc"

@end

@implementation ArcBrowserContextPreferences {
  std::unique_ptr<PreferencesBridge> _bridge;
  NSHashTable<id<ArcBrowserContextPreferencesObserver>>* _observers;
}

- (Profile*)arc_profile {
  return self.owner.arc_profile;
}

- (PrefService*)arc_prefs {
  Profile* profile = [self arc_profile];
  return profile ? profile->GetPrefs() : nullptr;
}

- (TemplateURLService*)arc_templateURLService {
  Profile* profile = [self arc_profile];
  return profile ? TemplateURLServiceFactory::GetForProfile(profile) : nullptr;
}

- (void)addObserver:(id<ArcBrowserContextPreferencesObserver>)observer {
  if (!observer) {
    return;
  }
  if (!_observers) {
    _observers = [NSHashTable weakObjectsHashTable];
  }
  [_observers addObject:observer];
  [self arc_ensureBridge];
  // A loaded service sends no change notification of its own; the app expects
  // the search engine list soon after registering (runtime-observations.md
  // 7.3).
  TemplateURLService* service = [self arc_templateURLService];
  if (service && service->loaded()) {
    __weak ArcBrowserContextPreferences* weakSelf = self;
    ArcPostToMain(^{
      [weakSelf arc_searchEnginesChanged];
    });
  }
}

// The bridge starts the keyword data load and reports its end as
// browserContextPreferencesDidUpdateSearchEngines:.
- (void)arc_ensureBridge {
  Profile* profile = [self arc_profile];
  if (profile && !_bridge) {
    _bridge = std::make_unique<PreferencesBridge>(profile, self);
  }
}

- (void)removeObserver:(id<ArcBrowserContextPreferencesObserver>)observer {
  if (observer) {
    [_observers removeObject:observer];
  }
}

- (void)arc_prefsChanged {
  ArcBrowserContext* context = self.owner;
  for (id<ArcBrowserContextPreferencesObserver> observer in _observers
           .allObjects) {
    if ([observer respondsToSelector:@selector
                  (browserContextPreferencesDidUpdate:)]) {
      [observer browserContextPreferencesDidUpdate:context];
    }
  }
}

- (void)arc_searchEnginesChanged {
  ArcBrowserContext* context = self.owner;
  for (id<ArcBrowserContextPreferencesObserver> observer in _observers
           .allObjects) {
    if ([observer respondsToSelector:@selector
                  (browserContextPreferencesDidUpdateSearchEngines:)]) {
      [observer browserContextPreferencesDidUpdateSearchEngines:context];
    }
  }
}

- (BOOL)arc_boolPref:(const char*)name {
  PrefService* prefs = [self arc_prefs];
  return prefs && prefs->GetBoolean(name);
}

- (void)arc_setBoolPref:(const char*)name value:(BOOL)value {
  if (PrefService* prefs = [self arc_prefs]) {
    prefs->SetBoolean(name, value);
  }
}

- (BOOL)arc_isManaged:(const char*)name {
  PrefService* prefs = [self arc_prefs];
  return !prefs || prefs->IsManagedPreference(name);
}

- (BOOL)promptForDownloadPath {
  return [self arc_boolPref:prefs::kPromptForDownload];
}

- (void)setPromptForDownloadPath:(BOOL)promptForDownloadPath {
  [self arc_setBoolPref:prefs::kPromptForDownload value:promptForDownloadPath];
}

// Never nil: the app reads it at launch as a non-optional URL. Stock returns
// a directory URL with a trailing slash, for example file:///Users/<u>/Downloads/.
- (NSURL*)downloadFilePath {
  base::FilePath path;
  if (Profile* profile = [self arc_profile]) {
    if (DownloadPrefs* downloadPrefs = DownloadPrefs::FromBrowserContext(profile)) {
      path = downloadPrefs->DownloadPath();
    }
  }
  if (path.empty()) {
    path = DownloadPrefs::GetDefaultDownloadDirectory();
  }
  NSString* directory =
      path.empty()
          ? [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"]
          : base::SysUTF8ToNSString(path.value());
  return [NSURL fileURLWithPath:directory isDirectory:YES];
}

- (void)setDownloadFilePath:(NSURL*)downloadFilePath {
  PrefService* prefs = [self arc_prefs];
  if (!prefs || !downloadFilePath.isFileURL) {
    return;
  }
  prefs->SetFilePath(prefs::kDownloadDefaultDirectory,
                     base::FilePath(base::SysNSStringToUTF8(
                         downloadFilePath.path)));
}

- (NSURL*)historyDatabaseFilePath {
  Profile* profile = [self arc_profile];
  if (!profile) {
    return nil;
  }
  return [NSURL fileURLWithPath:base::SysUTF8ToNSString(
                                    profile->GetPath().Append("History").value())];
}

- (BOOL)searchSuggestEnabled {
  return [self arc_boolPref:prefs::kSearchSuggestEnabled];
}

- (void)setSearchSuggestEnabled:(BOOL)searchSuggestEnabled {
  [self arc_setBoolPref:prefs::kSearchSuggestEnabled value:searchSuggestEnabled];
}

- (BOOL)canEnablePasswordSaving {
  return ![self arc_isManaged:password_manager::prefs::kCredentialsEnableService];
}

- (BOOL)passwordSavingEnabled {
  return [self arc_boolPref:password_manager::prefs::kCredentialsEnableService];
}

- (void)setPasswordSavingEnabled:(BOOL)passwordSavingEnabled {
  [self arc_setBoolPref:password_manager::prefs::kCredentialsEnableService
                  value:passwordSavingEnabled];
}

- (BOOL)canEnableCreditCardsSaving {
  return ![self arc_isManaged:autofill::prefs::kAutofillCreditCardEnabled];
}

- (BOOL)creditCardsSavingEnabled {
  return [self arc_boolPref:autofill::prefs::kAutofillCreditCardEnabled];
}

- (void)setCreditCardsSavingEnabled:(BOOL)creditCardsSavingEnabled {
  [self arc_setBoolPref:autofill::prefs::kAutofillCreditCardEnabled
                  value:creditCardsSavingEnabled];
}

- (BOOL)keywordSearchSpaceTriggeringEnabled {
  return [self arc_boolPref:omnibox::kKeywordSpaceTriggeringEnabled];
}

- (void)setKeywordSearchSpaceTriggeringEnabled:
    (BOOL)keywordSearchSpaceTriggeringEnabled {
  [self arc_setBoolPref:omnibox::kKeywordSpaceTriggeringEnabled
                  value:keywordSearchSpaceTriggeringEnabled];
}

// Sites may ask for notification permission unless the profile's default for
// notifications is "block".
- (BOOL)notificationPermissionRequestsEnabled {
  Profile* profile = [self arc_profile];
  if (!profile) {
    return NO;
  }
  return HostContentSettingsMapFactory::GetForProfile(profile)
             ->GetDefaultContentSetting(ContentSettingsType::NOTIFICATIONS) !=
         CONTENT_SETTING_BLOCK;
}

- (void)setNotificationPermissionRequestsEnabled:
    (BOOL)notificationPermissionRequestsEnabled {
  if (Profile* profile = [self arc_profile]) {
    HostContentSettingsMapFactory::GetForProfile(profile)
        ->SetDefaultContentSetting(ContentSettingsType::NOTIFICATIONS,
                                   notificationPermissionRequestsEnabled
                                       ? CONTENT_SETTING_ASK
                                       : CONTENT_SETTING_BLOCK);
    [self arc_prefsChanged];
  }
}

- (NSArray*)autoOpenFileExtensions {
  return @[];
}

- (TemplateURL*)arc_findTemplateURL:(ArcSearchEngine*)engine {
  TemplateURLService* service = [self arc_templateURLService];
  if (!service || !engine.keyword.length) {
    return nullptr;
  }
  return service->GetTemplateURLForKeyword(
      base::SysNSStringToUTF16(engine.keyword));
}

// Before the keyword data is loaded this lists only the engines known from
// prefs; observers hear browserContextPreferencesDidUpdateSearchEngines: once
// the load ends (integration report 002, profile C).
- (NSArray<ArcSearchEngine*>*)getSearchEngines {
  NSMutableArray<ArcSearchEngine*>* engines = [NSMutableArray array];
  TemplateURLService* service = [self arc_templateURLService];
  if (!service) {
    return @[];
  }
  if (!service->loaded()) {
    [self arc_ensureBridge];
  }
  for (TemplateURL* templateURL : service->GetTemplateURLs()) {
    if (templateURL->type() == TemplateURL::NORMAL) {
      [engines addObject:[[ArcSearchEngine alloc]
                             initArcWithTemplateURL:templateURL
                                    searchTermsData:&service
                                                        ->search_terms_data()]];
    }
  }
  return [engines copy];
}

- (ArcSearchEngine*)getDefaultSearchEngine {
  TemplateURLService* service = [self arc_templateURLService];
  const TemplateURL* templateURL =
      service ? service->GetDefaultSearchProvider() : nullptr;
  if (!templateURL) {
    return nil;
  }
  return [[ArcSearchEngine alloc]
      initArcWithTemplateURL:templateURL
             searchTermsData:&service->search_terms_data()];
}

- (BOOL)setDefaultSearchEngine:(ArcSearchEngine*)defaultSearchEngine {
  TemplateURLService* service = [self arc_templateURLService];
  TemplateURL* templateURL = [self arc_findTemplateURL:defaultSearchEngine];
  if (!templateURL && defaultSearchEngine &&
      [self addSearchEngine:defaultSearchEngine error:nil]) {
    templateURL = [self arc_findTemplateURL:defaultSearchEngine];
  }
  if (!service || !templateURL || !service->CanMakeDefault(templateURL)) {
    return NO;
  }
  service->SetUserSelectedDefaultSearchProvider(templateURL);
  return YES;
}

- (BOOL)addSearchEngine:(ArcSearchEngine*)searchEngine error:(NSError**)error {
  TemplateURLService* service = [self arc_templateURLService];
  if (!service || !service->loaded()) {
    if (error) {
      *error = PreferencesError(@"search engines are not loaded yet");
    }
    return NO;
  }
  if (!searchEngine.keyword.length || !searchEngine.url.length) {
    if (error) {
      *error = PreferencesError(@"a search engine needs a keyword and a URL");
    }
    return NO;
  }
  if ([self arc_findTemplateURL:searchEngine]) {
    if (error) {
      *error = PreferencesError(@"a search engine with this keyword exists");
    }
    return NO;
  }
  TemplateURLData data;
  data.SetShortName(base::SysNSStringToUTF16(searchEngine.name ?: @""));
  data.SetKeyword(base::SysNSStringToUTF16(searchEngine.keyword));
  data.SetURL(TemplateURLString(searchEngine.url));
  if (searchEngine.faviconUrl.length) {
    data.favicon_url = GURL(base::SysNSStringToUTF8(searchEngine.faviconUrl));
  }
  data.safe_for_autoreplace = false;
  data.is_active = TemplateURLData::ActiveStatus::kTrue;
  if (!service->Add(std::make_unique<TemplateURL>(data))) {
    if (error) {
      *error = PreferencesError(@"the search engine was rejected");
    }
    return NO;
  }
  return YES;
}

- (BOOL)removeSearchEngine:(ArcSearchEngine*)searchEngine
                     error:(NSError**)error {
  TemplateURLService* service = [self arc_templateURLService];
  TemplateURL* templateURL = [self arc_findTemplateURL:searchEngine];
  if (!service || !templateURL) {
    if (error) {
      *error = PreferencesError(@"no such search engine");
    }
    return NO;
  }
  if (templateURL == service->GetDefaultSearchProvider()) {
    if (error) {
      *error = PreferencesError(@"the default search engine cannot be removed");
    }
    return NO;
  }
  service->Remove(templateURL);
  return YES;
}

- (void)setUserColor:(ArcColor*)userColor {
  Profile* profile = [self arc_profile];
  if (!profile || !userColor || !g_browser_process ||
      !g_browser_process->profile_manager()) {
    return;
  }
  ProfileAttributesEntry* entry =
      g_browser_process->profile_manager()
          ->GetProfileAttributesStorage()
          .GetProfileAttributesWithPath(profile->GetPath());
  if (!entry) {
    return;
  }
  SkColor color = SkColorSetARGB(userColor.a, userColor.r, userColor.g,
                                 userColor.b);
  entry->SetProfileThemeColors(
      GetProfileThemeColorsForAutogeneratedColor(color));
}

- (BOOL)isEqual:(id)other {
  return self == other;
}

- (NSUInteger)hash {
  return reinterpret_cast<NSUInteger>(self);
}

#include "arc/gen/stubs/ArcBrowserContextPreferences.inc"

@end
