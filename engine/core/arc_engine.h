#ifndef ARC_CORE_ARC_ENGINE_H_
#define ARC_CORE_ARC_ENGINE_H_

#import <Foundation/Foundation.h>

#include "base/files/file_path.h"
#include "base/functional/callback.h"

class Profile;

namespace arc {

// Initializes the browser process inside the host application. Returns 0 on
// success (ArcResultCode OK) or a Chromium result code.
int InitializeEngine(NSArray* argv, NSString* profile_path);

// Runs the browser main loop on the host's run loop until it quits.
int RunEngine();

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

}  // namespace arc

#endif  // ARC_CORE_ARC_ENGINE_H_
