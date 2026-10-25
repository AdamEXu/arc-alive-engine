#ifndef ARC_CORE_ARC_ENGINE_H_
#define ARC_CORE_ARC_ENGINE_H_

#import <Foundation/Foundation.h>

#include "base/files/file_path.h"
#include "base/functional/callback.h"

class Profile;

namespace arc {

struct EngineOptions {
  NSArray* argv = nil;
  NSString* profile_path = nil;
  NSUInteger application_id = 0;
  // nil selects the host's standard user defaults domain.
  NSString* user_defaults_suite = nil;
};

// Initializes the browser process inside the host application. Returns 0 on
// success (ArcResultCode OK) or a Chromium result code.
int InitializeEngine(const EngineOptions& options);

// Runs the browser main loop on the host's run loop until it quits.
int RunEngine();

// The defaults domain selected by userDefaultsSuiteName (nil: standard).
NSUserDefaults* AppUserDefaults();

bool IsEngineInitialized();
bool IsBrowserProcessStarted();

// The Chromium user data directory, or an empty path before initialization.
base::FilePath GetUserDataDir();

// Lookup by profile directory basename. GetLoadedProfile() never loads;
// GetOrLoadProfile() loads synchronously when the directory is known.
Profile* GetLoadedProfile(const std::string& directory_basename);
Profile* GetOrLoadProfile(const std::string& directory_basename);
void LoadProfileAsync(const std::string& directory_basename,
                      base::OnceCallback<void(Profile*)> callback);

// Flushes Local State and the preferences of every loaded profile.
void CommitPendingWrites();

// Starts Chromium's shutdown without leaving the main loop: unload-free
// renderers are shut down, every loaded profile and Local State are marked as
// cleanly exited, and `done` runs once those writes are on disk. Engine
// objects stay usable afterwards.
void BeginShutdown(base::OnceClosure done);
bool IsShuttingDown();

// Ends the browser main loop so that RunEngine() returns after Chromium's
// teardown.
void QuitEngine();

}  // namespace arc

#endif  // ARC_CORE_ARC_ENGINE_H_
