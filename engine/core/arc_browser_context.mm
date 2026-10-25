#import "arc/api/ArcCore.h"

#include <memory>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/memory/raw_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_attributes_entry.h"
#include "chrome/browser/profiles/profile_attributes_storage.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "content/public/browser/web_contents.h"

namespace {

NSMapTable<NSValue*, ArcBrowserContext*>* ContextRegistry() {
  static NSMapTable<NSValue*, ArcBrowserContext*>* registry =
      [NSMapTable strongToStrongObjectsMapTable];
  return registry;
}

ProfileAttributesEntry* AttributesEntryForProfile(Profile* profile) {
  if (!g_browser_process || !g_browser_process->profile_manager()) {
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

@implementation ArcBrowserContext {
  // Profiles are owned by ProfileManager and outlive their wrapper's use.
  // TODO(arc-alive): drop the wrapper when a profile is destroyed.
  raw_ptr<Profile> _profile;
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
  }
  return self;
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
    _metrics = [[ArcMetrics alloc] init];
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

- (ArcWebContents*)arc_createWebContents:(ArcWebContentsConfiguration*)config
                                 browser:(ArcBrowser*)browser {
  content::WebContents::CreateParams params(_profile.get());
  params.initially_hidden = config ? config.initiallyHidden : YES;
  // TODO(arc-alive): web contents area. The remaining configuration flags
  // (foreground, untracked, autoplay, context menus, transparency, muting,
  // forced view size) are not applied yet.
  std::unique_ptr<content::WebContents> contents =
      content::WebContents::Create(params);
  return [[ArcWebContents alloc] initArcWithWebContents:std::move(contents)
                                                 context:self
                                                 browser:browser];
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  if (![other isKindOfClass:[ArcBrowserContext class]]) {
    return NO;
  }
  return ((ArcBrowserContext*)other).arc_profile == _profile.get();
}

- (NSUInteger)hash {
  return reinterpret_cast<NSUInteger>(_profile.get());
}

#include "arc/gen/stubs/ArcBrowserContext.inc"

@end
