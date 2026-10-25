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
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "chrome/app/chrome_main.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/chrome_browser_main.h"
#include "chrome/browser/chrome_browser_main_extra_parts.h"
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

bool g_engine_initialized = false;
bool g_browser_started = false;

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

ProfileManager* GetProfileManager() {
  if (!g_browser_process) {
    return nullptr;
  }
  return g_browser_process->profile_manager();
}

}  // namespace

int InitializeEngine(NSArray* argv, NSString* profile_path) {
  if (g_engine_initialized) {
    return 0;
  }
  std::vector<std::string> args;
  for (id arg in argv) {
    if ([arg isKindOfClass:[NSString class]]) {
      args.push_back(base::SysNSStringToUTF8(arg));
    }
  }
  if (args.empty()) {
    for (NSString* arg in NSProcessInfo.processInfo.arguments) {
      args.push_back(base::SysNSStringToUTF8(arg));
    }
  }
  if (!HasSwitch(args, "user-data-dir") && profile_path.length) {
    base::FilePath user_data_dir =
        base::FilePath(base::SysNSStringToUTF8(profile_path))
            .Append("User Data");
    args.push_back("--user-data-dir=" + user_data_dir.value());
  }
  // TODO(arc-alive): spec-questions.md Q6.
  if (!HasSwitch(args, "no-startup-window")) {
    args.push_back("--no-startup-window");
  }
  if (!HasSwitch(args, "no-first-run")) {
    args.push_back("--no-first-run");
  }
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

}  // namespace arc
