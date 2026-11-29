#import "arc/core/arc_app_misc.h"

#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#include <sys/sysctl.h>

#include <algorithm>
#include <atomic>
#include <array>
#include <cmath>
#include <optional>
#include <map>
#include <set>
#include <memory>
#include <string>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/apple/scoped_cftyperef.h"
#include "base/auto_reset.h"
#include "base/command_line.h"
#include "base/cpu.h"
#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/metrics/statistics_recorder.h"
#include "base/no_destructor.h"
#include "base/process/process.h"
#include "base/process/process_handle.h"
#include "base/process/process_metrics.h"
#include "base/scoped_observation.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/sys_string_conversions.h"
#include "base/synchronization/lock.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/single_thread_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/uuid.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/browser/media/webrtc/media_stream_capture_indicator.h"
#include "chrome/browser/net/system_network_context_manager.h"
#include "chrome/browser/performance_manager/public/user_tuning/battery_saver_mode_manager.h"
#include "chrome/browser/profiles/profile.h"
#include "components/url_formatter/url_formatter.h"
#include "content/public/browser/browser_accessibility_state.h"
#include "content/public/browser/browser_child_process_host.h"
#include "content/public/browser/browser_child_process_host_iterator.h"
#include "content/public/browser/child_process_data.h"
#include "content/public/common/process_type.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/render_view_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/render_widget_host_iterator.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/scoped_accessibility_mode.h"
#include "content/public/browser/storage_partition.h"
#include "extensions/browser/process_map.h"
#include "extensions/common/extension.h"
#include "extensions/common/manifest_handlers/background_info.h"
#include "net/base/apple/url_conversions.h"
#include "net/base/ip_address.h"
#include "net/base/load_flags.h"
#include "net/base/net_errors.h"
#include "net/base/url_util.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "net/http/http_response_headers.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/resource_coordinator/public/cpp/memory_instrumentation/browser_metrics.h"
#include "services/resource_coordinator/public/cpp/memory_instrumentation/global_memory_dump.h"
#include "services/resource_coordinator/public/cpp/memory_instrumentation/memory_instrumentation.h"
#include "third_party/crashpad/crashpad/client/annotation.h"
#include "third_party/crashpad/crashpad/client/annotation_list.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/cpp/simple_url_loader_stream_consumer.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "ui/accessibility/ax_mode.h"

@interface ArcURLLoadCancellationToken ()
- (instancetype)initArcWithRequestID:(NSString*)requestID;
@property(nonatomic, readonly) NSString* arc_requestID;
@end

@interface ArcHistogramSample ()
- (instancetype)initArcWithValue:(NSNumber*)value
                browserIsVisible:(BOOL)browserIsVisible;
@end

@interface ArcHistogramSamples ()
- (instancetype)initArcWithValues:(NSDictionary<NSString*, NSNumber*>*)values
                 browserIsVisible:(BOOL)browserIsVisible;
@end

@interface ArcImageRep ()
- (instancetype)initArcWithImage:(CGImageRef)image scale:(CGFloat)scale;
@end

namespace {

__weak id<ArcAccessibilityObserver> g_accessibility_observer;
__weak id<ArcPerformanceObserver> g_performance_observer;
__weak id<ArcCrashKeysObserver> g_crash_keys_observer;
NSArray<NSString*>* g_excluded_domains;

std::unique_ptr<content::ScopedAccessibilityMode>& BasicAccessibility() {
  static base::NoDestructor<std::unique_ptr<content::ScopedAccessibilityMode>>
      mode;
  return *mode;
}

std::unique_ptr<content::ScopedAccessibilityMode>& ScreenReaderAccessibility() {
  static base::NoDestructor<std::unique_ptr<content::ScopedAccessibilityMode>>
      mode;
  return *mode;
}

// Only real mode changes are reported, so an observer that toggles the mode
// again from its callback cannot loop.
bool g_accessibility_state_exists = false;
bool g_screen_reader_requested_early = false;
bool g_basic_requested_early = false;

void NotifyAccessibilityMode() {
  if (!g_accessibility_state_exists) {
    return;
  }
  ArcPostToMain(^{
    static base::NoDestructor<std::string> last_reported;
    std::string mode =
        content::BrowserAccessibilityState::GetInstance()
            ->GetAccessibilityMode()
            .ToString();
    if (mode == *last_reported) {
      return;
    }
    *last_reported = mode;
    id<ArcAccessibilityObserver> observer = g_accessibility_observer;
    if ([observer respondsToSelector:@selector(accessibilityModeChanged:)]) {
      [observer accessibilityModeChanged:base::SysUTF8ToNSString(mode)];
    }
  });
}

void SetProcessAccessibility(
    std::unique_ptr<content::ScopedAccessibilityMode>& slot,
    ui::AXMode mode) {
  if (!slot) {
    slot = content::BrowserAccessibilityState::GetInstance()
               ->CreateScopedModeForProcess(mode);
  }
  NotifyAccessibilityMode();
}

class BatterySaverObserver
    : public performance_manager::user_tuning::BatterySaverModeManager::
          Observer {
 public:
  void Start() {
    if (observation_.IsObserving() ||
        !performance_manager::user_tuning::BatterySaverModeManager::
            HasInstance()) {
      return;
    }
    observation_.Observe(performance_manager::user_tuning::
                             BatterySaverModeManager::GetInstance());
  }

  void OnBatterySaverActiveChanged(bool is_active) override {
    id<ArcPerformanceObserver> observer = g_performance_observer;
    if ([observer respondsToSelector:@selector(onBatterySaverModeChanged:)]) {
      [observer onBatterySaverModeChanged:is_active];
    }
  }

 private:
  base::ScopedObservation<
      performance_manager::user_tuning::BatterySaverModeManager,
      performance_manager::user_tuning::BatterySaverModeManager::Observer>
      observation_{this};
};

BatterySaverObserver& GetBatterySaverObserver() {
  static base::NoDestructor<BatterySaverObserver> observer;
  return *observer;
}

// periodicHistogramSamplesAvailable: (runtime-observations.md 12.7, Q112): CPU
// and idle wakeups come every 120 s (Chromium's long power metrics interval)
// with the memory getters nil; values are integers, percent of one core x 100
// averaged over the interval, every process kind 0 rather than nil. Memory
// footprints come in separate deliveries at Chromium's Poisson-distributed
// memory log delay, batched per DeliverMemorySamples, with the CPU getters
// nil. --arc-alive-histogram-interval and --arc-alive-memory-sample-delay
// (seconds) shorten both for tests. Per-process CPU readings run on a
// background sequence (not BEST_EFFORT: those tasks are held back until
// Chromium's startup fence lifts).
constexpr base::TimeDelta kHistogramSamplesPeriod = base::Minutes(2);
constexpr char kHistogramIntervalSwitch[] = "arc-alive-histogram-interval";
constexpr char kMemorySampleDelaySwitch[] = "arc-alive-memory-sample-delay";
__weak id<ArcHistogramSamplesDelegate> g_histogram_samples_delegate;

std::optional<base::TimeDelta> SwitchSeconds(const char* name) {
  int seconds = 0;
  const base::CommandLine* command_line = base::CommandLine::ForCurrentProcess();
  if (command_line->HasSwitch(name) &&
      base::StringToInt(command_line->GetSwitchValueASCII(name), &seconds) &&
      seconds > 0) {
    return base::Seconds(seconds);
  }
  return std::nullopt;
}

base::TimeDelta HistogramSamplesPeriod() {
  return SwitchSeconds(kHistogramIntervalSwitch)
      .value_or(kHistogramSamplesPeriod);
}

base::TimeDelta NextMemorySampleDelay() {
  return SwitchSeconds(kMemorySampleDelaySwitch)
      .value_or(memory_instrumentation::GetDelayForNextMemoryLog());
}

bool BrowserIsVisible() {
  for (NSWindow* window in NSApp.windows) {
    if (window.isVisible &&
        (window.occlusionState & NSWindowOcclusionStateVisible)) {
      return true;
    }
  }
  return false;
}

enum class ProcessKind {
  kBrowser,
  kGpu,
  kNetwork,
  kRenderer,
  kExtensionEvent,
  kExtensionPersistent,
  kOther
};

struct SampledProcess {
  base::ProcessId pid;
  base::ProcessHandle handle;
  ProcessKind kind;
};

ProcessKind RendererKind(content::RenderProcessHost* host) {
  extensions::ProcessMap* map =
      extensions::ProcessMap::Get(host->GetBrowserContext());
  if (!map || !map->Contains(host->GetID())) {
    return ProcessKind::kRenderer;
  }
  const extensions::Extension* extension =
      map->GetEnabledExtensionByProcessID(host->GetID());
  return extension &&
                 extensions::BackgroundInfo::HasPersistentBackgroundPage(
                     extension)
             ? ProcessKind::kExtensionPersistent
             : ProcessKind::kExtensionEvent;
}

std::vector<SampledProcess> SampledProcesses() {
  std::vector<SampledProcess> processes;
  processes.push_back({base::GetCurrentProcId(), base::GetCurrentProcessHandle(),
                       ProcessKind::kBrowser});
  for (content::BrowserChildProcessHostIterator it; !it.Done(); ++it) {
    const content::ChildProcessData& data = it.GetData();
    const base::Process& child = it.GetProcess();
    if (!child.IsValid()) {
      continue;
    }
    ProcessKind kind = ProcessKind::kOther;
    if (data.process_type == content::PROCESS_TYPE_GPU) {
      kind = ProcessKind::kGpu;
    } else if (data.metrics_name == "network.mojom.NetworkService") {
      kind = ProcessKind::kNetwork;
    }
    processes.push_back({child.Pid(), child.Handle(), kind});
  }
  for (auto it = content::RenderProcessHost::AllHostsIterator(); !it.IsAtEnd();
       it.Advance()) {
    content::RenderProcessHost* host = it.GetCurrentValue();
    if (!host->GetProcess().IsValid()) {
      continue;
    }
    processes.push_back({host->GetProcess().Pid(), host->GetProcess().Handle(),
                         RendererKind(host)});
  }
  return processes;
}

struct CpuTotals {
  bool valid = false;
  double total = 0, browser = 0, gpu = 0, network = 0, renderer = 0,
         extension_event = 0, extension_persistent = 0;
  int wakeups = 0;
};

scoped_refptr<base::SequencedTaskRunner> CpuSamplingRunner() {
  static base::NoDestructor<scoped_refptr<base::SequencedTaskRunner>> runner(
      base::ThreadPool::CreateSequencedTaskRunner(
          {base::MayBlock(), base::TaskPriority::USER_VISIBLE}));
  return *runner;
}

// Lives on CpuSamplingRunner(). The first reading of a process only sets its
// baseline, so a process counts from its second sample on.
CpuTotals ReadCpu(std::vector<SampledProcess> processes) {
  static base::NoDestructor<
      std::map<base::ProcessId, std::unique_ptr<base::ProcessMetrics>>>
      metrics;
  std::map<base::ProcessId, std::unique_ptr<base::ProcessMetrics>> next;
  CpuTotals totals;
  for (const SampledProcess& process : processes) {
    auto found = metrics->find(process.pid);
    bool baseline = found == metrics->end();
    std::unique_ptr<base::ProcessMetrics> entry =
        baseline ? base::ProcessMetrics::CreateProcessMetrics(
                       process.handle,
                       content::BrowserChildProcessHost::GetPortProvider())
                 : std::move(found->second);
    double cpu = entry->GetPlatformIndependentCPUUsage().value_or(0);
    // A process whose task info cannot be read reports a wrapped rate.
    int wakeups = entry->GetIdleWakeupsPerSecond();
    if (wakeups < 0 || wakeups > 1000000) {
      wakeups = 0;
    }
    next[process.pid] = std::move(entry);
    if (baseline) {
      continue;
    }
    totals.valid = true;
    totals.total += cpu;
    totals.wakeups += wakeups;
    switch (process.kind) {
      case ProcessKind::kBrowser:
        totals.browser += cpu;
        break;
      case ProcessKind::kGpu:
        totals.gpu += cpu;
        break;
      case ProcessKind::kNetwork:
        totals.network += cpu;
        break;
      case ProcessKind::kRenderer:
        totals.renderer += cpu;
        break;
      case ProcessKind::kExtensionEvent:
        totals.extension_event += cpu;
        break;
      case ProcessKind::kExtensionPersistent:
        totals.extension_persistent += cpu;
        break;
      case ProcessKind::kOther:
        break;
    }
  }
  *metrics = std::move(next);
  return totals;
}

NSNumber* CpuValue(double percent) {
  return @(std::lround(percent * 100));
}

int g_interval_navigations = 0;
int g_interval_interactions = 0;

enum class UsageScenario {
  kNone,
  kZeroWindow,
  kBackground,
  kFullscreenVideo,
  kNavigation,
  kInteraction,
  kIdleForeground
};

// Chromium's GetLongIntervalScenario order, read from the state at the end of
// the interval plus the navigations and interactions counted during it.
// TODO(arc-alive): spec-questions.md Q117 (scenarios other than navigation
// and video were not observed on stock).
UsageScenario CurrentScenario(bool visible) {
  bool any_tab = false, audio = false, video = false, fullscreen_video = false,
       capture = false;
  MediaStreamCaptureIndicator* indicator =
      MediaCaptureDevicesDispatcher::GetInstance()
          ->GetMediaStreamCaptureIndicator()
          .get();
  std::unique_ptr<content::RenderWidgetHostIterator> widgets =
      content::RenderWidgetHost::GetRenderWidgetHosts();
  while (content::RenderWidgetHost* widget = widgets->GetNextHost()) {
    content::RenderViewHost* view = content::RenderViewHost::From(widget);
    content::WebContents* contents =
        view ? content::WebContents::FromRenderViewHost(view) : nullptr;
    if (!contents) {
      continue;
    }
    any_tab = true;
    audio |= contents->IsCurrentlyAudible();
    video |= contents->GetCurrentlyPlayingVideoCount() > 0;
    fullscreen_video |= contents->HasActiveEffectivelyFullscreenVideo();
    capture |= indicator && indicator->IsCapturingVideo(contents);
  }
  if (!any_tab) {
    return UsageScenario::kZeroWindow;
  }
  if (!visible) {
    return UsageScenario::kBackground;
  }
  if (capture) {
    return UsageScenario::kNone;
  }
  if (fullscreen_video) {
    return UsageScenario::kFullscreenVideo;
  }
  if (video || audio) {
    return UsageScenario::kNone;
  }
  if (g_interval_navigations > 0) {
    return UsageScenario::kNavigation;
  }
  if (g_interval_interactions > 0) {
    return UsageScenario::kInteraction;
  }
  return UsageScenario::kIdleForeground;
}

void DeliverHistogramSamples(bool visible,
                             UsageScenario scenario,
                             CpuTotals totals) {
  id<ArcHistogramSamplesDelegate> delegate = g_histogram_samples_delegate;
  if (!totals.valid || arc::IsShuttingDown() ||
      ![delegate respondsToSelector:@selector
                 (periodicHistogramSamplesAvailable:)]) {
    return;
  }
  NSNumber* total = CpuValue(totals.total);
  NSMutableDictionary<NSString*, NSNumber*>* values = [@{
    @"averageTotalCpuPercent" : total,
    @"averageBrowserCpuPercent" : CpuValue(totals.browser),
    @"averageGpuProcessCpuPercent" : CpuValue(totals.gpu),
    @"averageNetworkProcessCpuPercent" : CpuValue(totals.network),
    @"averageRendererProcessCpuPercent" : CpuValue(totals.renderer),
    @"averageExtensionEventProcessCpuPercent" :
        CpuValue(totals.extension_event),
    @"averageExtensionPersistentProcessCpuPercent" :
        CpuValue(totals.extension_persistent),
    @"averageAIServiceCpuPercent" : @0,
    @"idleWakeupsTotal" : @(totals.wakeups),
  } mutableCopy];
  switch (scenario) {
    case UsageScenario::kBackground:
      values[@"averageTotalCpuWhileInBackgroundPercent"] = total;
      values[@"idleWakeupsTotalWhileInBackground"] = @(totals.wakeups);
      break;
    case UsageScenario::kFullscreenVideo:
      values[@"averageTotalCpuDuringFullscreenVideoPercent"] = total;
      break;
    case UsageScenario::kNavigation:
      values[@"averageTotalCpuWithNavigationPercent"] = total;
      break;
    case UsageScenario::kInteraction:
      values[@"averageTotalCpuWithInteractionPercent"] = total;
      break;
    case UsageScenario::kIdleForeground:
      values[@"averageTotalCpuWhenIdleForegroundPercent"] = total;
      break;
    case UsageScenario::kNone:
    case UsageScenario::kZeroWindow:
      break;
  }
  [delegate periodicHistogramSamplesAvailable:[[ArcHistogramSamples alloc]
                                                  initArcWithValues:values
                                                   browserIsVisible:visible]];
}

void SampleHistograms() {
  if (arc::IsShuttingDown()) {
    return;
  }
  bool visible = BrowserIsVisible();
  UsageScenario scenario = g_histogram_samples_delegate
                               ? CurrentScenario(visible)
                               : UsageScenario::kNone;
  g_interval_navigations = 0;
  g_interval_interactions = 0;
  CpuSamplingRunner()->PostTaskAndReplyWithResult(
      FROM_HERE, base::BindOnce(&ReadCpu, SampledProcesses()),
      base::BindOnce(&DeliverHistogramSamples, visible, scenario));
}

base::RepeatingTimer& HistogramSamplesTimer() {
  static base::NoDestructor<base::RepeatingTimer> timer;
  return *timer;
}

base::OneShotTimer& MemorySamplesTimer() {
  static base::NoDestructor<base::OneShotTimer> timer;
  return *timer;
}

NSNumber* MemoryMb(uint64_t kb) {
  return @(static_cast<int64_t>(kb / 1024));
}

constexpr base::TimeDelta kMemoryTotalsDelay = base::Seconds(5);

void SendMemoryDelivery(bool visible, NSDictionary<NSString*, NSNumber*>* values) {
  id<ArcHistogramSamplesDelegate> delegate = g_histogram_samples_delegate;
  if (arc::IsShuttingDown() || !values.count ||
      ![delegate respondsToSelector:@selector
                 (periodicHistogramSamplesAvailable:)]) {
    return;
  }
  [delegate periodicHistogramSamplesAvailable:[[ArcHistogramSamples alloc]
                                                  initArcWithValues:values
                                                   browserIsVisible:visible]];
}

// Per-process samples are batched with at most one value per field, a new
// delivery starting when a field repeats; the last batch goes out with the
// totals about 5 s later (runtime-observations.md 13.2). Audio service, AI
// service and swap stay nil, as on stock.
void DeliverMemorySamples(
    bool visible,
    std::set<base::ProcessId> extension_pids,
    memory_instrumentation::mojom::RequestOutcome outcome,
    std::unique_ptr<memory_instrumentation::GlobalMemoryDump> dump) {
  if (!dump || arc::IsShuttingDown() || !g_histogram_samples_delegate) {
    return;
  }
  using memory_instrumentation::mojom::ProcessType;
  uint64_t total = 0, renderers = 0, shared = 0, resident = 0, gpu_mapped = 0,
           tiles = 0;
  bool has_gpu_mapped = false, has_tiles = false;
  NSMutableArray<NSMutableDictionary<NSString*, NSNumber*>*>* batches =
      [NSMutableArray array];
  for (const auto& process : dump->process_dumps()) {
    const auto& os = process.os_dump();
    total += os.private_footprint_kb;
    shared += os.shared_footprint_kb;
    resident += os.resident_set_kb;
    if (std::optional<uint64_t> mapped =
            process.GetMetric("gpu/mapped_memory", "size")) {
      gpu_mapped += *mapped;
      has_gpu_mapped = true;
    }
    if (std::optional<uint64_t> tile =
            process.GetMetric("cc/tile_memory", "size")) {
      tiles += *tile;
      has_tiles = true;
    }
    NSString* key = nil;
    switch (process.process_type()) {
      case ProcessType::BROWSER:
        key = @"browserMemoryFootprintMb";
        break;
      case ProcessType::GPU:
        key = @"gpuMemoryFootprintMb";
        break;
      case ProcessType::RENDERER:
        if (extension_pids.contains(process.pid())) {
          key = @"extensionMemoryFootprintMb";
        } else {
          key = @"rendererMemoryFootprintMb";
          renderers += os.private_footprint_kb;
        }
        break;
      case ProcessType::UTILITY: {
        const std::string service = process.service_name().value_or("");
        if (service == "network.mojom.NetworkService") {
          key = @"networkServiceMemoryFootprintMb";
        } else if (service != "audio.mojom.AudioService") {
          key = @"utilityMemoryFootprintMb";
        }
        break;
      }
      default:
        break;
    }
    if (!key) {
      continue;
    }
    NSMutableDictionary<NSString*, NSNumber*>* batch = batches.lastObject;
    if (!batch || batch[key]) {
      batch = [NSMutableDictionary dictionary];
      [batches addObject:batch];
    }
    batch[key] = MemoryMb(os.private_footprint_kb);
  }
  NSMutableDictionary<NSString*, NSNumber*>* last =
      batches.count > 1 ? batches.lastObject : [NSMutableDictionary dictionary];
  if (batches.count > 1) {
    [batches removeLastObject];
  }
  last[@"totalMemoryFootprintMb"] = MemoryMb(total);
  last[@"totalRendererMemoryFootprintMb"] = MemoryMb(renderers);
  last[@"totalSharedMemoryFootprintMb"] = MemoryMb(shared);
  last[@"totalResidentSetMb"] = MemoryMb(resident);
  if (has_gpu_mapped) {
    last[@"totalGpuMappedMemoryMb"] = @(gpu_mapped / (1024 * 1024));
  }
  if (has_tiles) {
    last[@"totalTileMemoryMb"] = @(tiles / (1024 * 1024));
  }
  for (NSDictionary<NSString*, NSNumber*>* batch in batches) {
    SendMemoryDelivery(visible, batch);
  }
  NSDictionary<NSString*, NSNumber*>* trailing = [last copy];
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE, base::BindOnce(^{
        SendMemoryDelivery(visible, trailing);
      }),
      kMemoryTotalsDelay);
}

void ScheduleMemorySamples();

void SampleMemory() {
  ScheduleMemorySamples();
  memory_instrumentation::MemoryInstrumentation* instrumentation =
      memory_instrumentation::MemoryInstrumentation::GetInstance();
  if (!g_histogram_samples_delegate || arc::IsShuttingDown() ||
      !instrumentation) {
    return;
  }
  std::set<base::ProcessId> extension_pids;
  for (auto it = content::RenderProcessHost::AllHostsIterator(); !it.IsAtEnd();
       it.Advance()) {
    content::RenderProcessHost* host = it.GetCurrentValue();
    if (host->GetProcess().IsValid() &&
        RendererKind(host) != ProcessKind::kRenderer) {
      extension_pids.insert(host->GetProcess().Pid());
    }
  }
  instrumentation->RequestGlobalDump(
      {"gpu/mapped_memory", "cc/tile_memory"},
      base::BindOnce(&DeliverMemorySamples, BrowserIsVisible(),
                     std::move(extension_pids)));
}

void ScheduleMemorySamples() {
  MemorySamplesTimer().Start(FROM_HERE, NextMemorySampleDelay(),
                             base::BindOnce(&SampleMemory));
}

bool g_histogram_timers_started = false;

std::string SysctlString(const char* name) {
  size_t size = 0;
  if (sysctlbyname(name, nullptr, &size, nullptr, 0) != 0 || size == 0) {
    return std::string();
  }
  std::string value(size, '\0');
  if (sysctlbyname(name, value.data(), &size, nullptr, 0) != 0) {
    return std::string();
  }
  return std::string(value.c_str());
}

int SysctlInt(const char* name) {
  int value = 0;
  size_t size = sizeof(value);
  if (sysctlbyname(name, &value, &size, nullptr, 0) != 0) {
    return 0;
  }
  return value;
}

// Out-of-band loads (arccore-interface.md, "Out-of-band URL loading"; values
// in runtime-observations.md 11.4).
const char* MethodName(NSUInteger method) {
  switch (method) {
    case 1:
      return "HEAD";
    case 2:
      return "POST";
    case 3:
      return "PUT";
    default:
      return "GET";
  }
}

int LoadFlagsForCachePolicy(NSUInteger cache_policy) {
  return cache_policy == 1 ? net::LOAD_BYPASS_CACHE : net::LOAD_NORMAL;
}

bool IsLocalRequest(const GURL& url) {
  if (net::IsLocalhost(url)) {
    return true;
  }
  net::IPAddress address;
  return address.AssignFromIPLiteral(url.HostNoBracketsPiece()) &&
         !address.IsPubliclyRoutable();
}

constexpr net::NetworkTrafficAnnotationTag kURLLoadAnnotation =
    net::DefineNetworkTrafficAnnotation("arccore_url_load", R"(
      semantics {
        sender: "ArcCore"
        description: "A request the Arc app makes through the browser's "
          "network stack (loadUrl:withDelegate:)."
        trigger: "The Arc app."
        data: "Whatever the app puts in the request."
        destination: OTHER
      }
      policy {
        cookies_allowed: YES
        setting: "None."
        policy_exception_justification: "Requested by the embedding app."
      })");

class URLLoad;

std::map<std::string, std::unique_ptr<URLLoad>>& ActiveLoads() {
  static base::NoDestructor<std::map<std::string, std::unique_ptr<URLLoad>>>
      loads;
  return *loads;
}

class URLLoad : public network::SimpleURLLoaderStreamConsumer {
 public:
  URLLoad(std::string request_id,
          id<ArcURLLoadDelegate> delegate,
          bool stream,
          bool follow_redirects)
      : request_id_(std::move(request_id)),
        delegate_(delegate),
        stream_(stream),
        follow_redirects_(follow_redirects) {}

  void Start(std::unique_ptr<network::ResourceRequest> request,
             ArcURLLoadConfiguration* configuration,
             scoped_refptr<network::SharedURLLoaderFactory> factory) {
    loader_ = network::SimpleURLLoader::Create(std::move(request),
                                               kURLLoadAnnotation);
    loader_->SetAllowHttpErrorResults(true);
    if (configuration.timeout > 0) {
      loader_->SetTimeoutDuration(base::Seconds(configuration.timeout));
    }
    std::string content_type =
        base::SysNSStringToUTF8(configuration.payloadContentType ?: @"");
    if (configuration.payloadFileURL.isFileURL) {
      base::FilePath path(
          base::SysNSStringToUTF8(configuration.payloadFileURL.path));
      if (content_type.empty()) {
        loader_->AttachFileForUpload(path);
      } else {
        loader_->AttachFileForUpload(path, content_type);
      }
    } else if (configuration.payloadData || configuration.payload) {
      std::string body =
          configuration.payloadData
              ? std::string(
                    static_cast<const char*>(configuration.payloadData.bytes),
                    configuration.payloadData.length)
              : base::SysNSStringToUTF8(configuration.payload);
      loader_->AttachStringForUpload(std::move(body), content_type.empty()
                                                          ? "text/plain"
                                                          : content_type);
    }
    loader_->SetOnRedirectCallback(base::BindRepeating(
        &URLLoad::OnRedirect, base::Unretained(this)));
    loader_->SetOnResponseStartedCallback(
        base::BindOnce(&URLLoad::OnResponseStarted, base::Unretained(this)));
    loader_->DownloadAsStream(factory.get(), this);
  }

  // network::SimpleURLLoaderStreamConsumer:
  void OnDataReceived(std::string_view data, base::OnceClosure resume) override {
    if (stream_) {
      NSData* chunk = [NSData dataWithBytes:data.data() length:data.size()];
      [delegate_ didReceiveData:base::SysUTF8ToNSString(request_id_)
                       withData:chunk];
    } else {
      buffer_.append(data);
    }
    std::move(resume).Run();
  }

  void OnComplete(bool success) override {
    int error = loader_->NetError();
    if (!success && error == net::OK) {
      error = net::ERR_FAILED;
    }
    Finish(error);
  }

  void OnRetry(base::OnceClosure start_retry) override {
    buffer_.clear();
    std::move(start_retry).Run();
  }

  static void FailWithoutLoader(const std::string& request_id,
                                id<ArcURLLoadDelegate> delegate,
                                int error) {
    NSString* identifier = base::SysUTF8ToNSString(request_id);
    ArcPostToMain(^{
      [delegate didFail:identifier withError:error];
    });
  }

 private:
  void OnRedirect(const GURL& url_before_redirect,
                  const net::RedirectInfo& redirect_info,
                  const network::mojom::URLResponseHead& response_head,
                  std::vector<std::string>* removed_headers) {
    if (follow_redirects_) {
      return;
    }
    SendHeaders(url_before_redirect, response_head);
    Finish(net::OK);
  }

  void OnResponseStarted(const GURL& final_url,
                         const network::mojom::URLResponseHead& response_head) {
    SendHeaders(final_url, response_head);
  }

  void SendHeaders(const GURL& url,
                   const network::mojom::URLResponseHead& response_head) {
    NSMutableDictionary<NSString*, NSString*>* headers =
        [NSMutableDictionary dictionary];
    int code = 0;
    if (response_head.headers) {
      code = response_head.headers->response_code();
      size_t iter = 0;
      std::string name;
      std::string value;
      while (response_head.headers->EnumerateHeaderLines(&iter, &name,
                                                         &value)) {
        NSString* key = base::SysUTF8ToNSString(name);
        NSString* item = base::SysUTF8ToNSString(value);
        headers[key] =
            headers[key] ? [NSString stringWithFormat:@"%@, %@", headers[key],
                                                      item]
                         : item;
      }
    }
    [delegate_ didReceiveHeaders:base::SysUTF8ToNSString(request_id_)
                    withFinalURL:base::SysUTF8ToNSString(url.spec())
                        withCode:code
                     withHeaders:headers];
  }

  // Deletes this.
  void Finish(int error) {
    id<ArcURLLoadDelegate> delegate = delegate_;
    NSString* identifier = base::SysUTF8ToNSString(request_id_);
    if (error == net::OK && !stream_ && !buffer_.empty()) {
      [delegate didReceiveData:identifier
                      withData:[NSData dataWithBytes:buffer_.data()
                                              length:buffer_.size()]];
    }
    ActiveLoads().erase(request_id_);
    if (error == net::OK) {
      [delegate didFinish:identifier];
    } else {
      [delegate didFail:identifier withError:error];
    }
  }

  const std::string request_id_;
  // Held until the load ends: the token is all the app keeps.
  id<ArcURLLoadDelegate> delegate_;
  const bool stream_;
  const bool follow_redirects_;
  std::string buffer_;
  std::unique_ptr<network::SimpleURLLoader> loader_;
};

ArcURLLoadCancellationToken* StartURLLoad(
    ArcURLLoadConfiguration* configuration,
    id<ArcURLLoadDelegate> delegate,
    scoped_refptr<network::SharedURLLoaderFactory> factory) {
  std::string request_id =
      base::Uuid::GenerateRandomV4().AsLowercaseString();
  ArcURLLoadCancellationToken* token = [[ArcURLLoadCancellationToken alloc]
      initArcWithRequestID:base::SysUTF8ToNSString(request_id)];
  GURL url = net::GURLWithNSURL(configuration.url);
  if (!delegate) {
    return token;
  }
  if (!url.is_valid() || !url.SchemeIsHTTPOrHTTPS() || !factory) {
    URLLoad::FailWithoutLoader(request_id, delegate,
                               factory ? net::ERR_INVALID_URL : net::ERR_FAILED);
    return token;
  }
  if (configuration.blockLocalRequest && IsLocalRequest(url)) {
    URLLoad::FailWithoutLoader(request_id, delegate, net::ERR_ACCESS_DENIED);
    return token;
  }
  auto request = std::make_unique<network::ResourceRequest>();
  request->url = url;
  request->method = MethodName(configuration.method);
  request->load_flags = LoadFlagsForCachePolicy(configuration.cachePolicy);
  for (id key in configuration.headers) {
    id value = configuration.headers[key];
    if ([key isKindOfClass:[NSString class]] &&
        [value isKindOfClass:[NSString class]]) {
      request->headers.SetHeader(base::SysNSStringToUTF8(key),
                                 base::SysNSStringToUTF8(value));
    }
  }
  auto load = std::make_unique<URLLoad>(request_id, delegate,
                                        configuration.streamResponseData,
                                        configuration.followRedirects);
  URLLoad* raw = load.get();
  ActiveLoads()[request_id] = std::move(load);
  raw->Start(std::move(request), configuration, std::move(factory));
  return token;
}

void CancelURLLoad(ArcURLLoadCancellationToken* token) {
  if (token.arc_requestID) {
    ActiveLoads().erase(base::SysNSStringToUTF8(token.arc_requestID));
  }
}

}  // namespace

namespace arc {

void SetAccessibilityObserver(id<ArcAccessibilityObserver> observer) {
  g_accessibility_observer = observer;
}

void SetHistogramSamplesDelegate(id<ArcHistogramSamplesDelegate> delegate) {
  g_histogram_samples_delegate = delegate;
}

}  // namespace arc

namespace {

// Crash keys are observed at the set call (chromium-patches/0078), so empty
// values arrive and scoped keys are seen even though their scope clears them
// again; clears never reach Annotation::SetSize. Only changes are posted, each
// once (runtime-observations.md 12.7, 13.2).
base::Lock& CrashKeyLock() {
  static base::NoDestructor<base::Lock> lock;
  return *lock;
}

std::map<std::string, std::string>& LastCrashKeyValues() {
  static base::NoDestructor<std::map<std::string, std::string>> values;
  return *values;
}

scoped_refptr<base::SingleThreadTaskRunner>& CrashKeyMainRunner() {
  static base::NoDestructor<scoped_refptr<base::SingleThreadTaskRunner>> runner;
  return *runner;
}

thread_local bool g_in_crash_key_hook = false;
std::atomic<bool> g_crash_keys_observed{false};

void DeliverCrashKey(std::string name, std::string value) {
  id<ArcCrashKeysObserver> observer = g_crash_keys_observer;
  if (arc::IsShuttingDown() ||
      ![observer respondsToSelector:@selector(onCrashKeyEmitted:value:)]) {
    return;
  }
  NSString* key = base::SysUTF8ToNSString(name);
  NSString* text = base::SysUTF8ToNSString(value);
  if (key.length && text) {
    [observer onCrashKeyEmitted:key value:text];
  }
}

void OnAnnotationSet(const crashpad::Annotation* annotation) {
  if (g_in_crash_key_hook ||
      annotation->type() != crashpad::Annotation::Type::kString ||
      !annotation->name()) {
    return;
  }
  base::AutoReset<bool> guard(&g_in_crash_key_hook, true);
  std::string name(annotation->name());
  // Content sets these scoped keys around every navigation and DevTools
  // message; stock sends neither (integration report 005).
  if (name == "top-origin" || name == "url-chunk") {
    return;
  }
  // SAFETY: a string annotation holds size() bytes at value().
  std::string value(UNSAFE_BUFFERS(std::string(
      static_cast<const char*>(annotation->value()), annotation->size())));
  scoped_refptr<base::SingleThreadTaskRunner> runner;
  {
    base::AutoLock lock(CrashKeyLock());
    auto [it, inserted] = LastCrashKeyValues().try_emplace(name, value);
    if (!inserted && it->second == value) {
      return;
    }
    it->second = value;
    runner = CrashKeyMainRunner();
  }
  if (runner && g_crash_keys_observed.load(std::memory_order_relaxed)) {
    runner->PostTask(FROM_HERE, base::BindOnce(&DeliverCrashKey,
                                               std::move(name),
                                               std::move(value)));
  }
}

}  // namespace

namespace crashpad {
// chromium-patches/0078-crashpad-annotation-set-observer.patch
void SetAnnotationSetObserver(void (*observer)(const Annotation*));
}  // namespace crashpad

namespace arc {

void SetCrashKeysObserver(id<ArcCrashKeysObserver> observer) {
  g_crash_keys_observer = observer;
  g_crash_keys_observed = observer != nil;
}

void NoteMainFrameNavigationCommitted() {
  ++g_interval_navigations;
}

void NoteUserInteraction() {
  ++g_interval_interactions;
}

void ApplyEarlyAccessibilityRequests() {
  g_accessibility_state_exists = true;
  if (g_screen_reader_requested_early) {
    SetProcessAccessibility(ScreenReaderAccessibility(), ui::kAXModeComplete);
  }
  if (g_basic_requested_early) {
    SetProcessAccessibility(BasicAccessibility(), ui::kAXModeBasic);
  }
  g_screen_reader_requested_early = false;
  g_basic_requested_early = false;
  NotifyAccessibilityMode();
}

void StartAppMiscObservers() {
  GetBatterySaverObserver().Start();
  {
    base::AutoLock lock(CrashKeyLock());
    CrashKeyMainRunner() = base::SingleThreadTaskRunner::GetCurrentDefault();
  }
  crashpad::SetAnnotationSetObserver(&OnAnnotationSet);
  if (!g_histogram_timers_started) {
    g_histogram_timers_started = true;
    CpuSamplingRunner()->PostTask(
        FROM_HERE,
        base::BindOnce(base::IgnoreResult(&ReadCpu), SampledProcesses()));
    HistogramSamplesTimer().Start(FROM_HERE, HistogramSamplesPeriod(),
                                  base::BindRepeating(&SampleHistograms));
    ScheduleMemorySamples();
  }
}

}  // namespace arc

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"

@implementation ArcBrowserApplication (AppMisc)

// No app consumer; key material is never exposed (runtime-observations.md
// 11.4).
- (id)getBase64EncodedEncryptionKey {
  return nil;
}

// Stock delivered an empty array (runtime-observations.md 7.3).
- (void)getNonDefaultFlags:(void (^)(NSArray*))nonDefaultFlags {
  void (^completion)(NSArray*) = [nonDefaultFlags copy];
  ArcPostCompletion(completion, ^{
    completion(@[]);
  });
}

- (ArcURLLoadCancellationToken*)loadUrl:(ArcURLLoadConfiguration*)url
                           withDelegate:(id<ArcURLLoadDelegate>)delegate {
  scoped_refptr<network::SharedURLLoaderFactory> factory;
  if (g_browser_process && g_browser_process->system_network_context_manager()) {
    factory = g_browser_process->system_network_context_manager()
                  ->GetSharedURLLoaderFactory();
  }
  return StartURLLoad(url, delegate, std::move(factory));
}

- (void)cancelUrlLoad:(ArcURLLoadCancellationToken*)urlLoad {
  CancelURLLoad(urlLoad);
}

- (void)disableAccessibility {
  g_screen_reader_requested_early = false;
  g_basic_requested_early = false;
  BasicAccessibility().reset();
  ScreenReaderAccessibility().reset();
  NotifyAccessibilityMode();
}

- (void)enableAccessibilityForScreenReader {
  if (!g_accessibility_state_exists) {
    g_screen_reader_requested_early = true;
    return;
  }
  SetProcessAccessibility(ScreenReaderAccessibility(), ui::kAXModeComplete);
}

- (void)ensureBasicAccessibilityEnabled {
  if (!g_accessibility_state_exists) {
    g_basic_requested_early = true;
    return;
  }
  SetProcessAccessibility(BasicAccessibility(), ui::kAXModeBasic);
}

// Stock passed an empty array (runtime-observations.md 7.5).
// Host exclusions of the native ad blocker (runtime-observations.md 11.4),
// which arc-alive does not have. TODO(arc-alive): spec-questions.md Q69 (match
// rule).
- (void)setExcludedDomains:(id)excludedDomains {
  g_excluded_domains =
      [excludedDomains isKindOfClass:[NSArray class]] ? [excludedDomains copy]
                                                      : @[];
}

- (id)getHistogramsJSON {
  return base::SysUTF8ToNSString(base::StatisticsRecorder::ToJSON(
      base::JSON_VERBOSITY_LEVEL_FULL));
}

// GPU log messages are kept inside content's GpuDataManagerImpl, which has no
// public accessor; the app only reads them for diagnostics.
- (NSArray<ArcGPULogMessage*>*)getGPULogMessages {
  return @[];
}

@end

@implementation ArcBrowserContext (AppMisc)

- (ArcURLLoadCancellationToken*)loadUrl:(ArcURLLoadConfiguration*)url
                           withDelegate:(id<ArcURLLoadDelegate>)delegate {
  Profile* profile = self.arc_profile;
  scoped_refptr<network::SharedURLLoaderFactory> factory;
  if (profile) {
    factory = profile->GetDefaultStoragePartition()
                  ->GetURLLoaderFactoryForBrowserProcess();
  }
  return StartURLLoad(url, delegate, std::move(factory));
}

- (void)cancelUrlLoad:(ArcURLLoadCancellationToken*)urlLoad {
  CancelURLLoad(urlLoad);
}

@end

#pragma clang diagnostic pop

@implementation ArcURLLoadCancellationToken {
  NSString* _requestID;
}

- (instancetype)initArcWithRequestID:(NSString*)requestID {
  if ((self = [super init])) {
    _requestID = [requestID copy];
  }
  return self;
}

- (NSString*)arc_requestID {
  return _requestID;
}

#include "arc/gen/stubs/ArcURLLoadCancellationToken.inc"

@end

@implementation ArcHistogramSample

#include "arc/gen/stubs/ArcHistogramSample.inc"

- (instancetype)initArcWithValue:(NSNumber*)value
                browserIsVisible:(BOOL)browserIsVisible {
  if ((self = [super init])) {
    _value = value;
    _browserIsVisible = browserIsVisible;
  }
  return self;
}

@end

@implementation ArcHistogramSamples

#include "arc/gen/stubs/ArcHistogramSamples.inc"

- (instancetype)initArcWithValues:(NSDictionary<NSString*, NSNumber*>*)values
                 browserIsVisible:(BOOL)browserIsVisible {
  if ((self = [super init])) {
    [values enumerateKeysAndObjectsUsingBlock:^(NSString* key, NSNumber* value,
                                                BOOL* stop) {
      [self setValue:[[ArcHistogramSample alloc]
                         initArcWithValue:value
                         browserIsVisible:browserIsVisible]
              forKey:key];
    }];
  }
  return self;
}

@end

@implementation ArcCpuInfo

#include "arc/gen/stubs/ArcCpuInfo.inc"

// Stock on Apple silicon: vendor "unknown", architecture "arm" (integration
// report 001 item 14).
- (id)init {
  if ((self = [super init])) {
    base::CPU cpu;
    std::string vendor = cpu.vendor_name();
    _vendor = vendor.empty() ? @"unknown" : base::SysUTF8ToNSString(vendor);
#if defined(ARCH_CPU_ARM_FAMILY)
    _architecture = @"arm";
    _brand = base::SysUTF8ToNSString(SysctlString("machdep.cpu.brand_string"));
#else
    _architecture = @"x86";
    _brand = base::SysUTF8ToNSString(cpu.cpu_brand());
#endif
    _type = cpu.type();
    _family = cpu.family();
    _model = cpu.model();
    _stepping = cpu.stepping();
    _extModel = cpu.extended_model();
    _extFamily = cpu.extended_family();
    _isHypervisorActive = SysctlInt("kern.hv_vmm_present") != 0;
    _hasMTE = cpu.has_mte();
    _hasBTI = cpu.has_bti();
#if defined(ARCH_CPU_X86_FAMILY)
    _hasMMX = cpu.has_mmx();
    _hasSSE = cpu.has_sse();
    _hasSSE2 = cpu.has_sse2();
    _hasSSE3 = cpu.has_sse3();
    _hasSSSE3 = cpu.has_ssse3();
    _hasSSE41 = cpu.has_sse41();
    _hasSSE42 = cpu.has_sse42();
    _hasPOPCNT = cpu.has_popcnt();
    _hasAVX = cpu.has_avx();
    _hasAVX2 = cpu.has_avx2();
    _hasFMA3 = cpu.has_fma3();
    _hasAESNI = cpu.has_aesni();
#endif
  }
  return self;
}

@end

@implementation ArcLocalState

#include "arc/gen/stubs/ArcLocalState.inc"

// Dia enterprise policies (runtime-observations.md 11.4), read from the app's
// managed preferences; anything unset, unmanaged or of the wrong class is nil.
- (id)getBrowserPolicy:(NSUInteger)browserPolicy error:(NSError**)error {
  struct Policy {
    CFStringRef key;
    Class type;
  };
  const std::array<Policy, 9> kPolicies = {{
      {CFSTR("DiaAIRestrictedDomains"), [NSArray class]},
      {CFSTR("DiaAIRestrictedDomainsExceptions"), [NSArray class]},
      {CFSTR("DiaEnforceAutomaticUpdates"), [NSNumber class]},
      {CFSTR("DiaAIRestrictedFileTypes"), [NSArray class]},
      {CFSTR("DiaManagedUpdatesDeferralLimit"), [NSNumber class]},
      {CFSTR("DiaMinimumVersion"), [NSString class]},
      {CFSTR("DiaRestrictLoginDomains"), [NSArray class]},
      {CFSTR("DiaSyncEscrowPublicKey"), [NSString class]},
      {CFSTR("DiaUpdateAfter"), [NSNumber class]},
  }};
  if (error) {
    *error = nil;
  }
  if (browserPolicy >= kPolicies.size()) {
    return nil;
  }
  const Policy& policy = kPolicies[browserPolicy];
  if (!CFPreferencesAppValueIsForced(policy.key,
                                     kCFPreferencesCurrentApplication)) {
    return nil;
  }
  id value = CFBridgingRelease(
      CFPreferencesCopyAppValue(policy.key, kCFPreferencesCurrentApplication));
  if (![value isKindOfClass:policy.type]) {
    return nil;
  }
  if ([value isKindOfClass:[NSArray class]]) {
    for (id item in (NSArray*)value) {
      if (![item isKindOfClass:[NSString class]]) {
        return nil;
      }
    }
  }
  return value;
}

@end

@implementation ArcURLUtilities

#include "arc/gen/stubs/ArcURLUtilities.inc"

// The public suffix itself, in the host's own case; @"" for IP addresses,
// single labels and registries (runtime-observations.md 11.4).
+ (NSString*)effectiveTopLevelDomainFromHost:(NSString*)host
                    includePrivateRegistries:(BOOL)includePrivateRegistries {
  std::u16string value = base::SysNSStringToUTF16(host ?: @"");
  std::optional<std::u16string_view> registry =
      net::registry_controlled_domains::PermissiveGetHostRegistry(
          value, net::registry_controlled_domains::EXCLUDE_UNKNOWN_REGISTRIES,
          includePrivateRegistries
              ? net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES
              : net::registry_controlled_domains::EXCLUDE_PRIVATE_REGISTRIES);
  if (!registry || registry->empty() || registry->size() == value.size()) {
    return @"";
  }
  return base::SysUTF16ToNSString(*registry);
}

+ (NSString*)formatHostForDisplay:(NSString*)display {
  return base::SysUTF16ToNSString(
      url_formatter::IDNToUnicode(base::SysNSStringToUTF8(display ?: @"")));
}

@end

@implementation ArcImageRep {
  base::apple::ScopedCFTypeRef<CGImageRef> _image;
  CGFloat _scale;
}

#include "arc/gen/stubs/ArcImageRep.inc"

- (instancetype)initArcWithImage:(CGImageRef)image scale:(CGFloat)scale {
  if ((self = [super init])) {
    _image.reset(image, base::scoped_policy::RETAIN);
    _scale = scale > 0 ? scale : 1;
  }
  return self;
}

- (BOOL)isNull {
  return !_image;
}

- (NSInteger)pixelWidth {
  return _image ? static_cast<NSInteger>(CGImageGetWidth(_image.get())) : 0;
}

- (NSInteger)pixelHeight {
  return _image ? static_cast<NSInteger>(CGImageGetHeight(_image.get())) : 0;
}

- (NSImage*)toNSImage {
  if (!_image) {
    return nil;
  }
  NSSize size = NSMakeSize(CGImageGetWidth(_image.get()) / _scale,
                           CGImageGetHeight(_image.get()) / _scale);
  return [[NSImage alloc] initWithCGImage:_image.get() size:size];
}

// Decodes off the main thread; the completion runs on the main thread with an
// ArcImageRep whose isNull is YES when the data is not an image.
+ (void)decodeFromData:(NSData*)data
                 scale:(float)scale
            completion:(void (^)(ArcImageRep*))completion {
  void (^callback)(ArcImageRep*) = [completion copy];
  NSData* bytes = [data copy];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    base::apple::ScopedCFTypeRef<CGImageRef> image;
    if (bytes.length) {
      base::apple::ScopedCFTypeRef<CGImageSourceRef> source(
          CGImageSourceCreateWithData((__bridge CFDataRef)bytes, nullptr));
      if (source && CGImageSourceGetCount(source.get()) > 0) {
        image.reset(
            CGImageSourceCreateImageAtIndex(source.get(), 0, nullptr));
      }
    }
    ArcImageRep* rep = [[ArcImageRep alloc] initArcWithImage:image.get()
                                                       scale:scale];
    ArcPostCompletion(callback, ^{
      callback(rep);
    });
  });
}

@end

@implementation ArcImage

#include "arc/gen/stubs/ArcImage.inc"

+ (void)decodeFromData:(NSData*)data
                 scale:(float)scale
            completion:(void (^)(ArcImageRep*))completion {
  [ArcImageRep decodeFromData:data scale:scale completion:completion];
}

@end

// simulateLowBatteryStateForDuration: is in arc_app_services.mm.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation ArcPerformanceController

#include "arc/gen/stubs/ArcPerformanceController.inc"

+ (void)setArcPerformanceObserver:
    (id<ArcPerformanceObserver>)arcPerformanceObserver {
  g_performance_observer = arcPerformanceObserver;
  GetBatterySaverObserver().Start();
}

@end
#pragma clang diagnostic pop

@implementation ArcCrashKeysReporter

#include "arc/gen/stubs/ArcCrashKeysReporter.inc"

+ (void)setArcCrashKeysObserver:(id<ArcCrashKeysObserver>)arcCrashKeysObserver {
  if (NSThread.isMainThread) {
    arc::SetCrashKeysObserver(arcCrashKeysObserver);
    return;
  }
  __weak id<ArcCrashKeysObserver> observer = arcCrashKeysObserver;
  ArcPostToMain(^{
    arc::SetCrashKeysObserver(observer);
  });
}

@end
