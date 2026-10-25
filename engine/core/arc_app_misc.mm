#import "arc/core/arc_app_misc.h"

#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#include <sys/sysctl.h>

#include <array>
#include <map>
#include <set>
#include <memory>
#include <string>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/apple/scoped_cftyperef.h"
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
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/uuid.h"
#include "chrome/browser/browser_process.h"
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
#include "content/public/browser/scoped_accessibility_mode.h"
#include "content/public/browser/storage_partition.h"
#include "extensions/browser/process_map.h"
#include "net/base/apple/url_conversions.h"
#include "net/base/ip_address.h"
#include "net/base/load_flags.h"
#include "net/base/net_errors.h"
#include "net/base/url_util.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "net/http/http_response_headers.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/resource_request.h"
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
- (instancetype)initArcWithCpu:(NSDictionary<NSString*, NSNumber*>*)cpu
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
void NotifyAccessibilityMode() {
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

// periodicHistogramSamplesAvailable: (integration report 003, "Other
// differences"): stock fills the CPU samples (percent of one core, averaged
// since the previous sample, and idle wakeups per second) and leaves the memory
// footprints nil. Samples are taken every 60 s and once 10 s after a delegate
// is registered, only while one is, and never in response to the app's read
// calls. Per-process readings run on a background sequence (not
// BEST_EFFORT: those tasks are held back until Chromium's startup fence lifts,
// which can take longer than the first sample).
constexpr base::TimeDelta kHistogramSamplesPeriod = base::Seconds(60);
constexpr base::TimeDelta kFirstHistogramSamplesDelay = base::Seconds(10);
__weak id<ArcHistogramSamplesDelegate> g_histogram_samples_delegate;

bool BrowserIsVisible() {
  for (NSWindow* window in NSApp.windows) {
    if (window.isVisible &&
        (window.occlusionState & NSWindowOcclusionStateVisible)) {
      return true;
    }
  }
  return false;
}

enum class ProcessKind { kBrowser, kGpu, kNetwork, kRenderer, kExtension, kOther };

struct SampledProcess {
  base::ProcessId pid;
  base::ProcessHandle handle;
  ProcessKind kind;
};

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
    extensions::ProcessMap* map =
        extensions::ProcessMap::Get(host->GetBrowserContext());
    bool extension = map && map->Contains(host->GetDeprecatedID());
    processes.push_back({host->GetProcess().Pid(), host->GetProcess().Handle(),
                         extension ? ProcessKind::kExtension
                                   : ProcessKind::kRenderer});
  }
  return processes;
}

struct CpuTotals {
  bool valid = false;
  double total = 0, browser = 0, gpu = 0, network = 0, renderer = 0,
         extension = 0;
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
    int wakeups = entry->GetIdleWakeupsPerSecond();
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
      case ProcessKind::kExtension:
        totals.extension += cpu;
        break;
      case ProcessKind::kOther:
        break;
    }
  }
  *metrics = std::move(next);
  return totals;
}

void DeliverHistogramSamples(bool visible, CpuTotals totals) {
  id<ArcHistogramSamplesDelegate> delegate = g_histogram_samples_delegate;
  if (!totals.valid || arc::IsShuttingDown() ||
      ![delegate respondsToSelector:@selector
                 (periodicHistogramSamplesAvailable:)]) {
    return;
  }
  NSMutableDictionary<NSString*, NSNumber*>* cpu = [@{
    @"total" : @(totals.total),
    @"browser" : @(totals.browser),
    @"gpu" : @(totals.gpu),
    @"network" : @(totals.network),
    @"renderer" : @(totals.renderer),
    @"extensionEvent" : @(totals.extension),
    @"wakeups" : @(totals.wakeups),
  } mutableCopy];
  if (!visible) {
    cpu[@"totalInBackground"] = @(totals.total);
    cpu[@"wakeupsInBackground"] = @(totals.wakeups);
  }
  [delegate periodicHistogramSamplesAvailable:[[ArcHistogramSamples alloc]
                                                  initArcWithCpu:cpu
                                                browserIsVisible:visible]];
}

void SampleHistograms() {
  if (!g_histogram_samples_delegate || arc::IsShuttingDown()) {
    return;
  }
  bool visible = BrowserIsVisible();
  CpuSamplingRunner()->PostTaskAndReplyWithResult(
      FROM_HERE, base::BindOnce(&ReadCpu, SampledProcesses()),
      base::BindOnce(&DeliverHistogramSamples, visible));
}

void PrimeCpuSamples() {
  CpuSamplingRunner()->PostTask(
      FROM_HERE, base::BindOnce(base::IgnoreResult(&ReadCpu),
                                SampledProcesses()));
}

base::RepeatingTimer& HistogramSamplesTimer() {
  static base::NoDestructor<base::RepeatingTimer> timer;
  return *timer;
}

bool g_histogram_timers_started = false;

void ScheduleFirstHistogramSample() {
  static base::NoDestructor<base::OneShotTimer> timer;
  if (g_histogram_timers_started && g_histogram_samples_delegate) {
    PrimeCpuSamples();
    timer->Start(FROM_HERE, kFirstHistogramSamplesDelay,
                 base::BindOnce(&SampleHistograms));
  }
}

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
  ScheduleFirstHistogramSample();
}

void EmitChangedCrashKeys() {
  id<ArcCrashKeysObserver> observer = g_crash_keys_observer;
  crashpad::AnnotationList* list = crashpad::AnnotationList::Get();
  if (!list || IsShuttingDown() ||
      ![observer respondsToSelector:@selector(onCrashKeyEmitted:value:)]) {
    return;
  }
  static base::NoDestructor<std::map<std::string, std::string>> sent;
  NSMutableArray<NSArray<NSString*>*>* changed = [NSMutableArray array];
  for (const crashpad::Annotation* annotation : *list) {
    if (annotation->type() != crashpad::Annotation::Type::kString ||
        !annotation->is_set() || !annotation->name()) {
      continue;
    }
    std::string name(annotation->name());
    // SAFETY: a set string annotation holds size() bytes at value().
    std::string value(UNSAFE_BUFFERS(
        std::string(static_cast<const char*>(annotation->value()),
                    annotation->size())));
    auto [it, inserted] = sent->try_emplace(name, value);
    if (!inserted && it->second == value) {
      continue;
    }
    it->second = value;
    NSString* key = base::SysUTF8ToNSString(name);
    NSString* text = base::SysUTF8ToNSString(value);
    if (key && text) {
      [changed addObject:@[ key, text ]];
    }
  }
  for (NSArray<NSString*>* entry in changed) {
    [observer onCrashKeyEmitted:entry[0] value:entry[1]];
  }
}

void StartAppMiscObservers() {
  GetBatterySaverObserver().Start();
  EmitChangedCrashKeys();
  if (!g_histogram_timers_started) {
    g_histogram_timers_started = true;
    HistogramSamplesTimer().Start(FROM_HERE, kHistogramSamplesPeriod,
                                  base::BindRepeating(&SampleHistograms));
    ScheduleFirstHistogramSample();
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
  BasicAccessibility().reset();
  ScreenReaderAccessibility().reset();
  NotifyAccessibilityMode();
}

- (void)enableAccessibilityForScreenReader {
  SetProcessAccessibility(ScreenReaderAccessibility(), ui::kAXModeComplete);
}

- (void)ensureBasicAccessibilityEnabled {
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

- (instancetype)initArcWithCpu:(NSDictionary<NSString*, NSNumber*>*)cpu
              browserIsVisible:(BOOL)browserIsVisible {
  if ((self = [super init])) {
    auto sample = ^ArcHistogramSample*(NSString* key) {
      return cpu[key] ? [[ArcHistogramSample alloc]
                               initArcWithValue:cpu[key]
                               browserIsVisible:browserIsVisible]
                      : nil;
    };
    _averageTotalCpuPercent = sample(@"total");
    _averageTotalCpuWhileInBackgroundPercent = sample(@"totalInBackground");
    _averageBrowserCpuPercent = sample(@"browser");
    _averageGpuProcessCpuPercent = sample(@"gpu");
    _averageNetworkProcessCpuPercent = sample(@"network");
    _averageRendererProcessCpuPercent = sample(@"renderer");
    _averageExtensionEventProcessCpuPercent = sample(@"extensionEvent");
    _idleWakeupsTotal = sample(@"wakeups");
    _idleWakeupsTotalWhileInBackground = sample(@"wakeupsInBackground");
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

// Chromium sets its crash keys directly in Crashpad's annotation list with no
// notification, so the list is read at startup and after each committed
// main-frame navigation and changed keys are sent (integration report 003).
// TODO(arc-alive): spec-questions.md Q109 (which keys stock sends).
+ (void)setArcCrashKeysObserver:(id<ArcCrashKeysObserver>)arcCrashKeysObserver {
  g_crash_keys_observer = arcCrashKeysObserver;
  ArcPostToMain(^{
    arc::EmitChangedCrashKeys();
  });
}

@end
