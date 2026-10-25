#import "arc/api/ArcCore.h"

#import "arc/core/arc_engine.h"
#include "base/functional/bind.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "chrome/browser/browser_process.h"
#include "components/performance_manager/public/user_tuning/prefs.h"
#include "components/prefs/pref_service.h"

namespace {

namespace tuning_prefs = performance_manager::user_tuning::prefs;

int g_simulation_generation = 0;
bool g_simulating = false;
bool g_had_user_state = false;
int g_user_state = 0;

void EndBatterySimulation(int generation) {
  PrefService* local_state =
      g_browser_process ? g_browser_process->local_state() : nullptr;
  if (generation != g_simulation_generation || !g_simulating || !local_state ||
      arc::IsShuttingDown()) {
    return;
  }
  g_simulating = false;
  if (g_had_user_state) {
    local_state->SetInteger(tuning_prefs::kBatterySaverModeState, g_user_state);
  } else {
    local_state->ClearPref(tuning_prefs::kBatterySaverModeState);
  }
}

}  // namespace

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcPerformanceController (Simulation)

// Debug hook: turns Chromium's battery saver on for `duration` seconds, as if
// the battery had run low, then restores the user's setting. The app hears
// about it through onBatterySaverModeChanged:.
+ (void)simulateLowBatteryStateForDuration:(unsigned int)duration {
  PrefService* local_state =
      g_browser_process ? g_browser_process->local_state() : nullptr;
  if (!local_state || arc::IsShuttingDown()) {
    return;
  }
  if (!g_simulating) {
    const PrefService::Preference* pref =
        local_state->FindPreference(tuning_prefs::kBatterySaverModeState);
    g_had_user_state = pref && pref->HasUserSetting();
    g_user_state = local_state->GetInteger(tuning_prefs::kBatterySaverModeState);
  }
  g_simulating = true;
  int generation = ++g_simulation_generation;
  local_state->SetInteger(
      tuning_prefs::kBatterySaverModeState,
      static_cast<int>(tuning_prefs::BatterySaverModeState::kEnabled));
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE, base::BindOnce(&EndBatterySimulation, generation),
      base::Seconds(duration));
}

@end
#pragma clang diagnostic pop
