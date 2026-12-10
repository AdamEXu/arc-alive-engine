#import "arc/core/arc_br_profiles.h"

#include <optional>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/command_line.h"
#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "base/scoped_observation.h"
#include "base/functional/callback_helpers.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/delete_profile_helper.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_attributes_entry.h"
#include "chrome/browser/profiles/profile_attributes_storage.h"
#include "chrome/browser/profiles/profile_attributes_storage_observer.h"
#include "chrome/browser/profiles/profile_avatar_icon_util.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/profiles/profile_metrics.h"
#include "chrome/browser/ui/profiles/profile_colors_util.h"
#include "components/version_info/version_info.h"
#include "content/public/common/content_constants.h"
#include "third_party/skia/include/core/SkColor.h"

@implementation ArcBrowserApplicationDebugProperty

- (instancetype)initArcWithName:(NSString*)name value:(NSString*)value {
  if ((self = [super init])) {
    _name = [name copy];
    _value = [value copy];
  }
  return self;
}

#include "arc/gen/stubs/ArcBrowserApplicationDebugProperty.inc"

@end

namespace arc {
namespace {

NSError* ProfileError(NSString* message) {
  return [NSError errorWithDomain:ArcErrorDomain
                             code:-1
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}

ProfileManager* Manager() {
  return g_browser_process ? g_browser_process->profile_manager() : nullptr;
}

class AttributesObserver : public ProfileAttributesStorageObserver {
 public:
  void Start() {
    ProfileManager* manager = Manager();
    if (!manager || observation_.IsObserving()) {
      return;
    }
    observation_.Observe(&manager->GetProfileAttributesStorage());
  }

  void OnProfileNameChanged(const base::FilePath& profile_path,
                            const std::u16string& old_profile_name) override {
    Notify(profile_path);
  }
  void OnProfileThemeColorsChanged(const base::FilePath& profile_path) override {
    Notify(profile_path);
  }
  void OnProfileAdded(const base::FilePath& profile_path) override {
    Notify(profile_path);
  }

 private:
  void Notify(const base::FilePath& profile_path) {
    ProfileManager* manager = Manager();
    if (!manager || arc::IsShuttingDown()) {
      return;
    }
    ProfileAttributesEntry* entry =
        manager->GetProfileAttributesStorage().GetProfileAttributesWithPath(
            profile_path);
    id<ArcBrowserApplicationDelegate> delegate =
        [ArcBrowserApplication arc_current].arc_delegate;
    if (!entry || ![delegate respondsToSelector:@selector
                             (didChangeBrowserContextAttributes:)]) {
      return;
    }
    [delegate didChangeBrowserContextAttributes:AttributesForEntry(entry)];
  }

  base::ScopedObservation<ProfileAttributesStorage,
                          ProfileAttributesStorageObserver>
      observation_{this};
};

}  // namespace

ArcBrowserContextAttributes* AttributesForEntry(ProfileAttributesEntry* entry) {
  ArcColor* color = nil;
  if (std::optional<ProfileThemeColors> colors =
          entry->GetProfileThemeColorsIfSet()) {
    SkColor c = colors->profile_highlight_color;
    color = [[ArcColor alloc] initWithR:SkColorGetR(c)
                                      g:SkColorGetG(c)
                                      b:SkColorGetB(c)
                                      a:SkColorGetA(c)];
  }
  if (!color) {
    // A profile without its own colour shows Chromium's default highlight,
    // 0xFF0B57D0 (stock: r 11, g 87, b 208, a 255).
    color = [[ArcColor alloc] initWithR:0x0B g:0x57 b:0xD0 a:0xFF];
  }
  return [[ArcBrowserContextAttributes alloc]
      initArcWithDirectoryBasename:base::SysUTF8ToNSString(
                                       entry->GetPath().BaseName().value())
                   userVisibleName:base::SysUTF16ToNSString(
                                       entry->GetLocalProfileName())
                         userColor:color];
}

void ObserveProfileAttributes() {
  static base::NoDestructor<AttributesObserver> observer;
  observer->Start();
}

BOOL CreateBrowserContext(NSString* userVisibleName,
                          BOOL hidden,
                          NSUInteger type,
                          void (^completion)(ArcBrowserContext*),
                          NSError** error) {
  if (!Manager()) {
    if (error) {
      *error = ProfileError(@"the browser process is not running");
    }
    return NO;
  }
  void (^callback)(ArcBrowserContext*) = [completion copy];
  ProfileManager::CreateMultiProfileAsync(
      base::SysNSStringToUTF16(userVisibleName ?: @""),
      profiles::GetPlaceholderAvatarIndex(), hidden,
      base::BindOnce(^(Profile* profile) {
        if (profile && type == 1) {
          profile = profile->GetPrimaryOTRProfile(/*create_if_needed=*/true);
        }
        ArcBrowserContext* context =
            profile ? [ArcBrowserContext arc_contextForProfile:profile] : nil;
        ArcPostCompletion(callback, ^{
          callback(context);
        });
      }));
  return YES;
}

BOOL DeleteBrowserContext(NSString* directoryBasename, NSError** error) {
  ProfileManager* manager = Manager();
  std::string basename = base::SysNSStringToUTF8(directoryBasename ?: @"");
  if (!manager || basename.empty() || basename.find('/') != std::string::npos) {
    if (error) {
      *error = ProfileError(@"invalid browser context");
    }
    return NO;
  }
  base::FilePath path = manager->user_data_dir().Append(basename);
  if (!manager->GetProfileAttributesStorage().GetProfileAttributesWithPath(
          path)) {
    if (error) {
      *error = ProfileError(@"no such browser context");
    }
    return NO;
  }
  manager->GetDeleteProfileHelper().MaybeScheduleProfileForDeletion(
      path, base::DoNothing(),
      ProfileMetrics::DELETE_PROFILE_SETTINGS);
  return YES;
}

// Set while Chromium's remote debugging server runs (--remote-debugging-port
// or the chrome://inspect pref), from the DevToolsActivePort file it writes.
NSString* DevToolsWebSocketDebugURL() {
  base::FilePath dir = arc::GetUserDataDir();
  if (dir.empty()) {
    return nil;
  }
  // A small file read; base's blocking checks do not apply to Foundation.
  NSString* file = base::SysUTF8ToNSString(
      dir.Append(content::kDevToolsActivePortFileName).value());
  NSString* text = [NSString stringWithContentsOfFile:file
                                             encoding:NSUTF8StringEncoding
                                                error:nil];
  if (!text) {
    return nil;
  }
  std::string content = base::SysNSStringToUTF8(text);
  std::vector<std::string> lines = base::SplitString(
      content, "\n", base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY);
  if (lines.size() < 2) {
    return nil;
  }
  return base::SysUTF8ToNSString("ws://127.0.0.1:" + lines[0] + lines[1]);
}

NSArray<ArcBrowserApplicationDebugProperty*>* DebugProperties() {
  NSMutableArray* properties = [NSMutableArray array];
  auto add = ^(NSString* name, const std::string& value) {
    [properties addObject:[[ArcBrowserApplicationDebugProperty alloc]
                              initArcWithName:name
                                        value:base::SysUTF8ToNSString(value)]];
  };
  add(@"Chromium version", std::string(version_info::GetVersionNumber()));
  add(@"User data directory", arc::GetUserDataDir().value());
  if (base::CommandLine::InitializedForCurrentProcess()) {
    add(@"Command line",
        base::CommandLine::ForCurrentProcess()->GetCommandLineString());
  }
  if (ProfileManager* manager = Manager()) {
    add(@"Loaded profiles",
        base::NumberToString(manager->GetLoadedProfiles().size()));
  }
  return properties;
}

}  // namespace arc
