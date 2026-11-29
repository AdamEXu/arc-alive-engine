#import "arc/core/arc_engine.h"

#include <algorithm>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

#import "arc/core/arc_app_misc.h"
#import "arc/core/arc_internal.h"
#include "arc/core/arc_test_select_file.h"
#include "base/check.h"
#include "base/command_line.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/path_service.h"
#include "base/barrier_closure.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/stringprintf.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "chrome/app/chrome_main.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/chrome_browser_main.h"
#include "chrome/browser/chrome_browser_main_extra_parts.h"
#include "chrome/browser/lifetime/browser_shutdown.h"
#include "chrome/browser/sessions/exit_type_service.h"
#include "chrome/common/pref_names.h"
#include "components/metrics/metrics_service.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/common/chrome_constants.h"
#include "chrome/common/chrome_paths.h"
#include "components/keep_alive_registry/keep_alive_types.h"
#include "components/keep_alive_registry/scoped_keep_alive.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/browser_main_parts.h"
#include "content/public/browser/network_service_instance.h"
#include "content/public/browser/service_process_host.h"
#include "content/public/browser/service_process_info.h"

namespace arc {
namespace {

// Recognized by the patched Chrome startup code: the host application owns
// NSApp, its delegate and the main menu (chromium-patches/).
constexpr char kEmbeddedSwitch[] = "--arc-embedded";
constexpr char kNetworkServiceInterface[] = "network.mojom.NetworkService";
constexpr char kAppIdSwitch[] = "bcny-app-id";

constexpr const char* kFeatureSwitches[] = {"enable-features",
                                            "disable-features",
                                            "force-fieldtrials"};

// The app's own values of kFeatureSwitches, nullopt when it gave none.
std::map<std::string, std::optional<std::string>>& AppFeatureSwitches() {
  static base::NoDestructor<std::map<std::string, std::optional<std::string>>>
      values;
  return *values;
}

void RememberAppFeatureSwitches(const std::vector<std::string>& args) {
  for (const char* name : kFeatureSwitches) {
    const std::string prefix = std::string("--") + name + "=";
    std::optional<std::string> value;
    for (const std::string& arg : args) {
      if (base::StartsWith(arg, prefix)) {
        value = arg.substr(prefix.size());
      }
    }
    AppFeatureSwitches()[name] = value;
  }
}

// chrome://version shows the browser command line, where stock has only the
// app's switches (runtime-observations.md 17.3, integration report 009
// finding 4). The FeatureList and field trials are built by now, and child
// processes get their state from them, not from this command line.
void RestoreAppFeatureSwitches() {
  base::CommandLine* command_line = base::CommandLine::ForCurrentProcess();
  for (const auto& [name, value] : AppFeatureSwitches()) {
    command_line->RemoveSwitch(name);
    if (value) {
      command_line->AppendSwitchASCII(name, *value);
    }
  }
}


bool g_engine_initialized = false;
bool g_browser_started = false;
bool g_shutting_down = false;

std::unique_ptr<ScopedKeepAlive>& EngineKeepAlive() {
  static base::NoDestructor<std::unique_ptr<ScopedKeepAlive>> keep_alive;
  return *keep_alive;
}

class ArcBrowserMainExtraParts : public ChromeBrowserMainExtraParts,
                                 public content::ServiceProcessHost::Observer {
 public:
  ArcBrowserMainExtraParts() = default;
  ArcBrowserMainExtraParts(const ArcBrowserMainExtraParts&) = delete;
  ArcBrowserMainExtraParts& operator=(const ArcBrowserMainExtraParts&) =
      delete;
  ~ArcBrowserMainExtraParts() override = default;

  // Without AppController nothing else keeps the browser process alive while
  // it has no Chrome browser windows; the host decides when to quit.
  void PostCreateThreads() override {
    EngineKeepAlive() = std::make_unique<ScopedKeepAlive>(
        KeepAliveOrigin::APP_CONTROLLER, KeepAliveRestartOption::DISABLED);
  }

  void PostCreateMainMessageLoop() override {
    ApplyEarlyAccessibilityRequests();
  }

  void PostBrowserStart() override {
    g_browser_started = true;
    RestoreAppFeatureSwitches();
    auto runner = base::SequencedTaskRunner::GetCurrentDefault();
    runner->PostTask(FROM_HERE, base::BindOnce([] {
                       [[ArcBrowserApplication arc_current]
                           arc_browserProcessDidStart];
                       [[ArcBrowserApplication arc_current]
                           arc_gpuInfoDidUpdate];
                     }));
    content::ServiceProcessHost::AddObserver(this);
    for (const auto& info :
         content::ServiceProcessHost::GetRunningProcessInfo()) {
      if (info.service_interface_name() == kNetworkServiceInterface) {
        PostNetworkConnected();
      }
    }
    content::GetNetworkService();
  }

  void PostMainMessageLoopRun() override {
    content::ServiceProcessHost::RemoveObserver(this);
    EngineKeepAlive().reset();
  }

  void OnServiceProcessLaunched(
      const content::ServiceProcessInfo& info) override {
    if (info.service_interface_name() == kNetworkServiceInterface) {
      PostNetworkConnected();
    }
  }

 private:
  void PostNetworkConnected() {
    if (network_connected_) {
      return;
    }
    network_connected_ = true;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce([] {
          [[ArcBrowserApplication arc_current] arc_networkProcessDidConnect];
        }));
  }

  bool network_connected_ = false;
};

void AddArcMainParts(content::BrowserMainParts* parts) {
  static_cast<ChromeBrowserMainParts*>(parts)->AddParts(
      std::make_unique<ArcBrowserMainExtraParts>());
}

bool HasSwitch(const std::vector<std::string>& args, const std::string& name) {
  const std::string bare = "--" + name;
  for (const std::string& arg : args) {
    if (arg == bare || base::StartsWith(arg, bare + "=")) {
      return true;
    }
  }
  return false;
}

struct FeatureOverride {
  std::string feature;
  bool enable;
  std::string trial;
  std::string group;
  std::string params;
};

// Stock's fixed Chromium feature state (runtime-observations.md 10.2). The
// trials are named after the file declaring the feature, group ArcDefault;
// the names are diagnostic only. The engine's own ArcDisableBluetoothForTests
// has no Chromium counterpart and is left out.
struct StockFeature {
  const char* feature;
  const char* trial;
  bool enable;
};
constexpr StockFeature kStockFeatures[] = {
    {"AutofillServerCommunication", "autofill_features", false},
    {"BrowsingTopics", "network_features", false},
    {"ContextualCueingV2", "contextual_cueing_features", false},
    {"ContextualTasks", "contextual_tasks_features", false},
    {"EnforcePrivacySandboxAttestations", "privacy_sandbox_features", false},
    {"FedCm", "content_features", false},
    {"Glic", "chrome_features", false},
    {"Indigo", "chrome_features", false},
    {"LensOverlay", "lens_features", false},
    {"LiveCaption", "media_switches", false},
    {"MacAppCodeSignClone", "code_sign_clone_manager", false},
    {"MacAppCodeSignCloneRenameAsBundle", "code_sign_clone_manager", false},
    {"MerchantTrust", "page_info_features", false},
    {"NetworkTimeServiceQuerying", "network_time_tracker", false},
    {"PageContentCache", "page_content_annotations_features", false},
    {"PageInfoAboutThisSite", "page_info_features", false},
    {"PageInfoAboutThisSiteMoreLangs", "page_info_features", false},
    {"PreloadMediaEngagementData", "media_switches", false},
    {"ServiceWorkerAutoPreload", "content_features", false},
    {"TailoredSecurityIntegration", "safe_browsing_features", false},
    {"AnnotatedPageContentExtraction", "page_content_annotations_features",
     true},
    {"LocationProviderManager", "device_features", true},
};
constexpr char kStockGroup[] = "ArcDefault";
constexpr char kOverrideTrialPrefix[] = "ArcFeatureOverrideStudy_";

bool IsPlainFeatureName(const std::string& name) {
  return !name.empty() &&
         std::all_of(name.begin(), name.end(), [](char c) {
           return base::IsAsciiAlphaNumeric(c) || c == '_' || c == '-';
         });
}

std::vector<std::string> FeatureNames(id value) {
  std::vector<std::string> features;
  NSArray* items = nil;
  if ([value isKindOfClass:[NSString class]]) {
    items = [value componentsSeparatedByString:@","];
  } else if ([value isKindOfClass:[NSArray class]]) {
    items = value;
  }
  for (id item in items) {
    if (![item isKindOfClass:[NSString class]]) {
      continue;
    }
    std::string name = base::SysNSStringToUTF8([item
        stringByTrimmingCharactersInSet:NSCharacterSet
                                            .whitespaceAndNewlineCharacterSet]);
    if (name.empty()) {
      continue;
    }
    if (!IsPlainFeatureName(name)) {
      LOG(WARNING) << "ArcCore: ignoring invalid feature name \"" << name
                   << "\" in the user defaults";
      continue;
    }
    features.push_back(name);
  }
  return features;
}

// Feature names already given on the app's command line; those entries win.
std::set<std::string> CommandLineFeatures(const std::vector<std::string>& args) {
  std::set<std::string> names;
  for (const std::string& arg : args) {
    for (const char* prefix : {"--enable-features=", "--disable-features="}) {
      if (!base::StartsWith(arg, prefix)) {
        continue;
      }
      for (const std::string& entry :
           base::SplitString(arg.substr(strlen(prefix)), ",",
                             base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY)) {
        std::string name = entry.substr(0, entry.find_first_of("<:"));
        if (!name.empty() && name[0] == '*') {
          name.erase(0, 1);
        }
        names.insert(name);
      }
    }
  }
  return names;
}

void AppendToSwitch(std::vector<std::string>& args,
                    const std::string& name,
                    const std::string& separator,
                    const std::vector<std::string>& values) {
  if (values.empty()) {
    return;
  }
  const std::string prefix = "--" + name + "=";
  std::string joined = base::JoinString(values, separator);
  for (std::string& arg : args) {
    if (base::StartsWith(arg, prefix)) {
      if (arg.size() > prefix.size() && !arg.ends_with(separator)) {
        arg += separator;
      }
      arg += joined;
      return;
    }
  }
  args.push_back(prefix + joined);
}

// Builds Chromium's FeatureList input the way the stock engine does
// (runtime-observations.md 10.1, 10.2): stock's fixed overrides, the
// Chromium-facing keys of the app's user defaults (each listed feature becomes
// a forced one-group trial ArcFeatureOverrideStudy_<Feature>, Enable or
// Disable), and no field-trial testing config. Values the app later passes to
// the ArcFeature setters are only stored.
void ApplyFeatureState(NSString* suite, std::vector<std::string>& args) {
  NSUserDefaults* defaults =
      suite.length ? [[NSUserDefaults alloc] initWithSuiteName:suite]
                   : NSUserDefaults.standardUserDefaults;
  NSString* api_key = [defaults stringForKey:@"arcAliveGoogleAPIKey"];
  if (api_key.length && !getenv("GOOGLE_API_KEY")) {
    setenv("GOOGLE_API_KEY", api_key.UTF8String, 0);
  }
  std::vector<FeatureOverride> overrides;
  auto set = [&overrides](FeatureOverride entry) {
    std::erase_if(overrides, [&entry](const FeatureOverride& existing) {
      return existing.feature == entry.feature;
    });
    overrides.push_back(std::move(entry));
  };
  auto user = [](const std::string& feature, bool enable) {
    return FeatureOverride{feature, enable, kOverrideTrialPrefix + feature,
                           enable ? "Enable" : "Disable", ""};
  };
  auto has_key = [defaults](NSString* key) {
    return [defaults objectForKey:key] != nil;
  };

  for (const StockFeature& stock : kStockFeatures) {
    set({stock.feature, stock.enable, stock.trial, kStockGroup, ""});
  }
  set({"UkmSamplingRate", true, "UkmSamplingRate", "Sampled_NoSeed_Stable",
       "_default_sampling/1000000"});

  if (![defaults boolForKey:@"backForwardCacheEnabled"] ||
      [defaults boolForKey:@"disableBackForwardCache"]) {
    set(user("BackForwardCache", false));
  }
  if ([defaults boolForKey:@"disableSkiaGraphite"]) {
    set(user("SkiaGraphite", false));
  }
  if (has_key(@"enableCertificateTransparency")) {
    set(user("CertificateTransparencyAskBeforeEnabling",
             [defaults boolForKey:@"enableCertificateTransparency"]));
  }
  if (has_key(@"autoPictureInPictureOnWindowOccluded")) {
    set(user("AutoPictureInPictureOnWindowOccluded",
             [defaults boolForKey:@"autoPictureInPictureOnWindowOccluded"]));
  }
  // TODO(arc-alive): spec-questions.md Q66 (disableCompositorRecycling,
  // useMetalByDefault, useChromiumAutoPiP, useChromiumAutoPiPForGMeetOnly,
  // macCoalescedResizing, enablePageContentExtraction,
  // enableTopBandColorSampling, enableDetailedUserActivityEvents and
  // homeSurfaceExtensionEnabled have no Chromium feature of the same meaning
  // and are not applied).

  for (const std::string& feature :
       FeatureNames([defaults objectForKey:@"chromiumEnabledFeatures"])) {
    set(user(feature, true));
  }
  // Chromium lets a disable win over an enable of the same feature.
  for (const std::string& feature :
       FeatureNames([defaults objectForKey:@"chromiumDisabledFeatures"])) {
    set(user(feature, false));
  }

  std::set<std::string> given = CommandLineFeatures(args);
  std::vector<std::string> enable;
  std::vector<std::string> disable;
  std::vector<std::string> trials;
  std::set<std::string> created_trials;
  for (const FeatureOverride& entry : overrides) {
    if (given.contains(entry.feature)) {
      continue;
    }
    if (entry.enable) {
      std::string value = entry.feature + "<" + entry.trial;
      if (!entry.params.empty()) {
        // ParseEnableFeatures creates trials that carry parameters itself.
        enable.push_back(value + "." + entry.group + ":" + entry.params);
        continue;
      }
      enable.push_back(value);
    } else {
      disable.push_back(entry.feature + "<" + entry.trial);
    }
    if (created_trials.insert(entry.trial).second) {
      trials.push_back(entry.trial + "/" + entry.group);
    }
  }
  AppendToSwitch(args, "force-fieldtrials", "/", trials);
  AppendToSwitch(args, "enable-features", ",", enable);
  AppendToSwitch(args, "disable-features", ",", disable);
  // Stock never applies Chromium's field-trial testing config (10.2); the
  // build leaves it out (disable_fieldtrial_testing_config) and the switch
  // keeps that true for a build that includes it.
  if (!HasSwitch(args, "disable-field-trial-config")) {
    args.push_back("--disable-field-trial-config");
  }
}

ProfileManager* GetProfileManager() {
  if (!g_browser_process) {
    return nullptr;
  }
  return g_browser_process->profile_manager();
}

NSString* __strong& AppUserDefaultsSuite() {
  static NSString* __strong suite = nil;
  return suite;
}

}  // namespace

int InitializeEngine(const EngineOptions& options) {
  if (g_engine_initialized) {
    return 0;
  }
  std::vector<std::string> args;
  for (id arg in options.argv) {
    if ([arg isKindOfClass:[NSString class]]) {
      args.push_back(base::SysNSStringToUTF8(arg));
    }
  }
  if (args.empty()) {
    for (NSString* arg in NSProcessInfo.processInfo.arguments) {
      args.push_back(base::SysNSStringToUTF8(arg));
    }
  }
  if (!HasSwitch(args, "user-data-dir") && options.profile_path.length) {
    base::FilePath user_data_dir =
        base::FilePath(base::SysNSStringToUTF8(options.profile_path))
            .Append("User Data");
    args.push_back("--user-data-dir=" + user_data_dir.value());
  }
  if (!HasSwitch(args, kAppIdSwitch)) {
    args.push_back(base::StringPrintf("--%s=%lu", kAppIdSwitch,
                                      static_cast<unsigned long>(
                                          options.application_id)));
  }
  // The host creates every window itself and never shows Chromium's first-run
  // UI; an existing First Run sentinel is left untouched.
  if (!HasSwitch(args, "no-startup-window")) {
    args.push_back("--no-startup-window");
  }
  if (!HasSwitch(args, "no-first-run")) {
    args.push_back("--no-first-run");
  }
  AppUserDefaultsSuite() = [options.user_defaults_suite copy];
  RememberAppFeatureSwitches(args);
  ApplyFeatureState(options.user_defaults_suite, args);
  args.push_back(kEmbeddedSwitch);

  // CommandLine and the process title keep pointers into argv for the
  // lifetime of the process.
  static base::NoDestructor<std::vector<std::string>> engine_args;
  static base::NoDestructor<std::vector<const char*>> engine_argv;
  *engine_args = std::move(args);
  for (const std::string& arg : *engine_args) {
    engine_argv->push_back(arg.c_str());
  }
  engine_argv->push_back(nullptr);

  int rv = ChromeMainEmbeddedInitialize(
      static_cast<int>(engine_args->size()), engine_argv->data(),
      base::BindOnce(&AddArcMainParts));
  if (rv >= 0) {
    LOG(ERROR) << "ArcCore: browser process initialization failed: " << rv;
    return rv;
  }
  g_engine_initialized = true;
  InstallTestSelectFileDialogFactory();
  return 0;
}

int RunEngine() {
  CHECK(g_engine_initialized);
  return ChromeMainEmbeddedRun();
}

NSUserDefaults* AppUserDefaults() {
  NSString* suite = AppUserDefaultsSuite();
  return suite.length ? [[NSUserDefaults alloc] initWithSuiteName:suite]
                      : NSUserDefaults.standardUserDefaults;
}

bool IsEngineInitialized() {
  return g_engine_initialized;
}

bool IsBrowserProcessStarted() {
  return g_browser_started;
}

base::FilePath GetUserDataDir() {
  base::FilePath dir;
  if (!g_engine_initialized || !base::PathService::Get(chrome::DIR_USER_DATA, &dir)) {
    return base::FilePath();
  }
  return dir;
}

Profile* GetLoadedProfile(const std::string& directory_basename) {
  ProfileManager* manager = GetProfileManager();
  if (!manager || directory_basename.empty()) {
    return nullptr;
  }
  return manager->GetProfileByPath(
      manager->user_data_dir().Append(directory_basename));
}

Profile* GetOrLoadProfile(const std::string& directory_basename) {
  ProfileManager* manager = GetProfileManager();
  if (!manager || directory_basename.empty() ||
      directory_basename.find('/') != std::string::npos) {
    return nullptr;
  }
  base::FilePath path = manager->user_data_dir().Append(directory_basename);
  if (Profile* profile = manager->GetProfileByPath(path)) {
    return profile;
  }
  if (directory_basename != chrome::kInitialProfile &&
      !base::DirectoryExists(path)) {
    return nullptr;
  }
  return manager->GetProfile(path);
}

void LoadProfileAsync(const std::string& directory_basename,
                      base::OnceCallback<void(Profile*)> callback) {
  ProfileManager* manager = GetProfileManager();
  if (!manager || directory_basename.empty() ||
      directory_basename.find('/') != std::string::npos) {
    std::move(callback).Run(nullptr);
    return;
  }
  base::FilePath path = manager->user_data_dir().Append(directory_basename);
  if (directory_basename == chrome::kInitialProfile) {
    manager->CreateProfileAsync(path, std::move(callback));
    return;
  }
  manager->LoadProfileByPath(path, /*incognito=*/false, std::move(callback));
}

void CommitPendingWrites() {
  if (!g_browser_process) {
    return;
  }
  if (PrefService* local_state = g_browser_process->local_state()) {
    local_state->CommitPendingWrite();
  }
  if (ProfileManager* manager = GetProfileManager()) {
    for (Profile* profile : manager->GetLoadedProfiles()) {
      profile->GetPrefs()->CommitPendingWrite();
    }
  }
}

void BeginShutdown(base::OnceClosure done) {
  if (g_shutting_down || !g_browser_process) {
    std::move(done).Run();
    return;
  }
  g_shutting_down = true;
  browser_shutdown::OnShutdownStarting(
      browser_shutdown::ShutdownType::kBrowserExit);

  std::vector<Profile*> profiles;
  if (ProfileManager* manager = GetProfileManager()) {
    profiles = manager->GetLoadedProfiles();
  }
  for (Profile* profile : profiles) {
    if (ExitTypeService* service =
            ExitTypeService::GetInstanceForProfile(profile)) {
      service->SetCurrentSessionExitType(ExitType::kClean);
    }
    // ExitTypeService defers the clean marker after a crashed session until
    // Chromium's crash bubble is acknowledged; the host has no such UI.
    profile->GetPrefs()->SetString(prefs::kSessionExitType, "Normal");
  }
  if (metrics::MetricsService* metrics = g_browser_process->metrics_service()) {
    metrics->LogCleanShutdown();
  }
  browser_shutdown::RecordShutdownInfoPrefs();

  base::RepeatingClosure barrier =
      base::BarrierClosure(profiles.size() + 1, std::move(done));
  for (Profile* profile : profiles) {
    profile->GetPrefs()->CommitPendingWrite(barrier);
  }
  g_browser_process->local_state()->CommitPendingWrite(barrier);
}

bool IsShuttingDown() {
  return g_shutting_down;
}

void QuitEngine() {
  EngineKeepAlive().reset();
}

}  // namespace arc
