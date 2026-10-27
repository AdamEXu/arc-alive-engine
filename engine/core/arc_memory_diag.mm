#include "arc/core/arc_memory_diag.h"

#import "arc/api/ArcCore.h"
#import "arc/core/arc_internal.h"

#include <algorithm>
#include <string>
#include <utility>
#include <vector>

#include "base/command_line.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/rand_util.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/stringprintf.h"
#include "base/timer/timer.h"
#include "partition_alloc/memory_reclaimer.h"
#include "base/sampling_heap_profiler/poisson_allocation_sampler.h"
#include "base/sampling_heap_profiler/sampling_heap_profiler.h"
#include <dlfcn.h>
#include <map>
#include <set>
#include "base/trace_event/memory_allocator_dump.h"
#include "base/trace_event/memory_dump_manager.h"
#include "base/trace_event/memory_dump_request_args.h"
#include "base/trace_event/process_memory_dump.h"
#include "content/public/browser/browser_accessibility_state.h"
#include "content/public/browser/web_contents.h"
#include "ui/accessibility/ax_mode.h"

namespace arc {
namespace {

constexpr char kSwitch[] = "arc-alive-allocator-dumps";

uint64_t SizeOf(const base::trace_event::MemoryAllocatorDump& dump) {
  for (const auto& entry : dump.entries()) {
    if (entry.name == base::trace_event::MemoryAllocatorDump::kNameSize &&
        entry.entry_type ==
            base::trace_event::MemoryAllocatorDump::Entry::kUint64) {
      return entry.value_uint64;
    }
  }
  return 0;
}

void LogDump(base::trace_event::ProcessMemoryDumpOutcome outcome,
             uint64_t guid,
             std::unique_ptr<base::trace_event::ProcessMemoryDump> pmd) {
  if (!pmd) {
    return;
  }
  std::vector<std::pair<uint64_t, std::string>> sizes;
  for (const auto& [name, dump] : pmd->allocator_dumps()) {
    uint64_t size = SizeOf(*dump);
    // Leaves only, so totals are not counted twice with their children.
    bool has_child = false;
    for (const auto& [other, unused] : pmd->allocator_dumps()) {
      if (other.size() > name.size() && other.compare(0, name.size(), name) == 0 &&
          other[name.size()] == '/') {
        has_child = true;
        break;
      }
    }
    if (!has_child && size >= 2 * 1024 * 1024) {
      sizes.emplace_back(size, name);
    }
  }
  std::sort(sizes.rbegin(), sizes.rend());
  std::string line;
  for (size_t i = 0; i < std::min<size_t>(sizes.size(), 25); ++i) {
    line += " " + sizes[i].second + "=" +
            base::NumberToString(sizes[i].first / (1024 * 1024)) + "M";
  }
  std::string modes;
  for (ArcWebContents* wrapper in [ArcWebContents arc_allWebContents]) {
    if (content::WebContents* contents = wrapper.arc_webContents) {
      modes += " " + contents->GetAccessibilityMode().ToString();
    }
  }
  LOG(INFO) << "ArcCore: allocator dumps:" << line << " | ax global "
            << content::BrowserAccessibilityState::GetInstance()
                   ->GetAccessibilityMode()
                   .ToString()
            << " | ax contents" << modes;
}

std::optional<base::SamplingHeapProfiler::Session>& HeapSession() {
  static std::optional<base::SamplingHeapProfiler::Session> session;
  return session;
}

// Live sampled bytes by allocation site, as offsets into the framework
// (symbolize with atos -o <unstripped ArcCore> -l 0 <offsets>).
void LogHeapSites() {
  if (!HeapSession()) {
    return;
  }
  Dl_info self{};
  dladdr(reinterpret_cast<const void*>(&LogHeapSites), &self);
  uintptr_t base = reinterpret_cast<uintptr_t>(self.dli_fbase);
  std::map<std::string, size_t> sites;
  std::map<uintptr_t, size_t> inclusive;
  size_t total = 0;
  for (const auto& sample :
       base::SamplingHeapProfiler::Get()->GetSamples(HeapSession())) {
    std::string key;
    int kept = 0;
    int skipped = 0;
    for (const void* frame : sample.stack) {
      if (skipped++ < 6) {
        continue;
      }
      Dl_info info{};
      if (!dladdr(frame, &info) ||
          reinterpret_cast<uintptr_t>(info.dli_fbase) != base) {
        continue;
      }
      uintptr_t offset = reinterpret_cast<uintptr_t>(frame) - base;
      key += base::StringPrintf(" 0x%lx", offset);
      if (++kept == 16) {
        break;
      }
    }
    sites[key] += sample.total;
    std::set<uintptr_t> seen;
    for (const void* frame : sample.stack) {
      Dl_info info{};
      if (dladdr(frame, &info) &&
          reinterpret_cast<uintptr_t>(info.dli_fbase) == base) {
        uintptr_t offset = reinterpret_cast<uintptr_t>(frame) - base;
        if (seen.insert(offset).second) {
          inclusive[offset] += sample.total;
        }
      }
    }
    total += sample.total;
  }
  std::vector<std::pair<size_t, std::string>> sorted;
  for (auto& [key, bytes] : sites) {
    sorted.emplace_back(bytes, key);
  }
  std::sort(sorted.rbegin(), sorted.rend());
  LOG(INFO) << "ArcCore: heap sampled " << total / (1024 * 1024) << "M";
  std::vector<std::pair<size_t, uintptr_t>> frames;
  for (auto& [offset, bytes] : inclusive) {
    frames.emplace_back(bytes, offset);
  }
  std::sort(frames.rbegin(), frames.rend());
  std::string line;
  for (size_t i = 0; i < std::min<size_t>(frames.size(), 60); ++i) {
    line += base::StringPrintf(" 0x%lx=%zuM", frames[i].second,
                               frames[i].first / (1024 * 1024));
  }
  LOG(INFO) << "ArcCore: heap frames" << line;
  for (size_t i = 0; i < std::min<size_t>(sorted.size(), 8); ++i) {
    LOG(INFO) << "ArcCore: heap site " << sorted[i].first / (1024 * 1024)
              << "M" << sorted[i].second;
  }
}

void RequestDump() {
  if (base::CommandLine::ForCurrentProcess()->HasSwitch(
          "arc-alive-reclaim-all")) {
    partition_alloc::MemoryReclaimer::Instance()->ReclaimAll();
  }
  LogHeapSites();
  base::trace_event::MemoryDumpRequestArgs args{
      base::RandUint64(),
      base::trace_event::MemoryDumpType::kExplicitlyTriggered,
      base::trace_event::MemoryDumpLevelOfDetail::kDetailed,
      base::trace_event::MemoryDumpDeterminism::kNone};
  base::trace_event::MemoryDumpManager::GetInstance()->CreateProcessDump(
      args, base::BindOnce(&LogDump));
}

}  // namespace

void StartAllocatorDumpLogging() {
  int seconds = 0;
  if (!base::StringToInt(
          base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(kSwitch),
          &seconds) ||
      seconds <= 0) {
    return;
  }
  base::PoissonAllocationSampler::Init();
  base::SamplingHeapProfiler::Init();
  HeapSession() = base::SamplingHeapProfiler::Get()->Start(
      base::KiB(64), base::SamplingHeapProfiler::Priority::kBackground);
  static base::NoDestructor<base::RepeatingTimer> timer;
  timer->Start(FROM_HERE, base::Seconds(seconds),
               base::BindRepeating(&RequestDump));
}

}  // namespace arc
