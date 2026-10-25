#import "arc/core/arc_engine.h"

#include <memory>
#include <string>
#include <vector>

#import "arc/core/arc_internal.h"
#include "base/check.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/path_service.h"
#include "base/barrier_closure.h"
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

  void PostBrowserStart() override {
    g_browser_started = true;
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

// Appends `features` to the --<name>=a,b switch in `args`, adding the switch
// if it is missing.
void MergeFeatureSwitch(std::vector<std::string>& args,
                        const std::string& name,
                        const std::vector<std::string>& features) {
  if (features.empty()) {
    return;
  }
  const std::string prefix = "--" + name + "=";
  std::string joined = base::JoinString(features, ",");
  for (std::string& arg : args) {
    if (base::StartsWith(arg, prefix)) {
      arg += (arg.size() > prefix.size() ? "," : "") + joined;
      return;
    }
  }
  args.push_back(prefix + joined);
}

std::vector<std::string> FeatureList(id value) {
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
    NSString* name = [item stringByTrimmingCharactersInSet:
                               NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (name.length) {
      features.push_back(base::SysNSStringToUTF8(name));
    }
  }
  return features;
}

// The app sets every ArcFeature after initialize: (runtime-observations.md
// 9.2), too late for Chromium's FeatureList, and keeps the Chromium-facing
// ones in its user defaults (9.3). Those are applied at startup.
// TODO(arc-alive): spec-questions.md Q8.
void ApplyFeatureDefaults(NSString* suite, std::vector<std::string>& args) {
  NSUserDefaults* defaults =
      suite.length ? [[NSUserDefaults alloc] initWithSuiteName:suite]
                   : NSUserDefaults.standardUserDefaults;
  std::vector<std::string> enabled =
      FeatureList([defaults objectForKey:@"chromiumEnabledFeatures"]);
  std::vector<std::string> disabled =
      FeatureList([defaults objectForKey:@"chromiumDisabledFeatures"]);
  if ([defaults boolForKey:@"disableSkiaGraphite"]) {
    disabled.push_back("SkiaGraphite");
  }
  MergeFeatureSwitch(args, "enable-features", enabled);
  MergeFeatureSwitch(args, "disable-features", disabled);
}

ProfileManager* GetProfileManager() {
  if (!g_browser_process) {
    return nullptr;
  }
  return g_browser_process->profile_manager();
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
  ApplyFeatureDefaults(options.user_defaults_suite, args);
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
  return 0;
}

int RunEngine() {
  CHECK(g_engine_initialized);
  return ChromeMainEmbeddedRun();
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
