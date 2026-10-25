#import "arc/api/ArcCore.h"

#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/command_line.h"
#include "base/logging.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_attributes_entry.h"
#include "chrome/browser/profiles/profile_attributes_storage.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/ui/profiles/profile_colors_util.h"
#include "components/os_crypt/common/keychain_password_mac.h"
#include "components/os_crypt/common/os_crypt_switches.h"
#include "components/version_info/version_info.h"
#include "crypto/apple/keychain_v2.h"
#include "third_party/skia/include/core/SkColor.h"

namespace {

__weak ArcBrowserApplication* g_current_application;

constexpr NSUInteger kTerminateNow = 1;
constexpr NSUInteger kTerminateLater = 2;

bool ProcessHasSwitch(const char* name) {
  if (base::CommandLine::InitializedForCurrentProcess()) {
    return base::CommandLine::ForCurrentProcess()->HasSwitch(name);
  }
  NSString* flag = [@"--" stringByAppendingString:@(name)];
  for (NSString* arg in NSProcessInfo.processInfo.arguments) {
    if ([arg isEqualToString:flag] ||
        [arg hasPrefix:[flag stringByAppendingString:@"="]]) {
      return true;
    }
  }
  return false;
}

}  // namespace

@implementation ArcBrowserApplicationConfiguration

- (id)init:(int)init
                              argv:(id)argv
                       profilePath:(id)profilePath
                     applicationID:(NSUInteger)applicationID
                      isProduction:(BOOL)production
          sessionRestorationPolicy:(NSUInteger)sessionRestorationPolicy
    shouldLoadAllProfilesAtStartup:(BOOL)startup
          quitRunLoopOnTermination:(BOOL)termination
             userDefaultsSuiteName:(id)userDefaultsSuiteName {
  if ((self = [super init])) {
    _argc = init;
    _argv = [argv isKindOfClass:[NSArray class]] ? [argv copy] : @[];
    _profilePath = [profilePath copy];
    _applicationID = applicationID;
    _isProduction = production;
    _sessionRestorationPolicy = sessionRestorationPolicy;
    _shouldLoadAllProfilesAtStartup = startup;
    _quitRunLoopOnTermination = termination;
    _userDefaultsSuiteName = [userDefaultsSuiteName copy];
  }
  return self;
}

#include "arc/gen/stubs/ArcBrowserApplicationConfiguration.inc"

@end

@implementation ArcBrowserApplication {
  __weak id<ArcBrowserApplicationDelegate> _delegate;
  __weak id<ArcNotificationCenter> _notificationCenter;
  __weak id<ArcHistogramSamplesDelegate> _histogramSamplesDelegate;
  __weak id<ArcAccessibilityObserver> _accessibilityObserver;
  ArcBrowserApplicationConfiguration* _configuration;
  ArcTracingController* _tracingController;
  NSMutableDictionary<NSNumber*, id>* _featureValues;
  NSMutableSet<ArcBrowser*>* _openBrowsers;
  NSNumber* _encryptionAvailable;
  BOOL _running;
  BOOL _terminating;
  void (^_breadcrumbCallback)(ArcBreadcrumb*);
  void (^_dumpWithoutCrashingCallback)(NSString*, NSInteger);
  void (^_webContentsCloseDebugLogCallback)(NSString*, NSInteger);
}

+ (ArcBrowserApplication*)arc_current {
  return g_current_application;
}

- (instancetype)init:(id<ArcBrowserApplicationDelegate>)delegate {
  if ((self = [super init])) {
    _delegate = delegate;
    _featureValues = [NSMutableDictionary dictionary];
    _openBrowsers = [NSMutableSet set];
    g_current_application = self;
  }
  return self;
}

- (NSInteger)initialize:(ArcBrowserApplicationConfiguration*)configuration {
  if (arc::IsEngineInitialized()) {
    return 0;
  }
  _configuration = configuration;
  g_current_application = self;
  // TODO(arc-alive): spec-questions.md Q3 (applicationID, isProduction,
  // sessionRestorationPolicy, shouldLoadAllProfilesAtStartup,
  // userDefaultsSuiteName are stored but not acted on yet).
  return arc::InitializeEngine(configuration.argv, configuration.profilePath);
}

- (NSInteger)run {
  if (!arc::IsEngineInitialized() || _running) {
    LOG(ERROR) << "ArcCore: -[ArcBrowserApplication run] called "
               << (_running ? "re-entrantly" : "before initialize:");
    return 1;
  }
  _running = YES;
  int rv = arc::RunEngine();
  _running = NO;
  id<ArcBrowserApplicationDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector(didQuitRunLoop)]) {
    [delegate didQuitRunLoop];
  }
  return rv;
}

- (BOOL)isEncryptionAvailable {
  if (!_encryptionAvailable) {
    BOOL available = NO;
    if (ProcessHasSwitch(os_crypt::switches::kUseMockKeychain)) {
      available = YES;
    } else {
      // TODO(arc-alive): spec-questions.md Q1 (keychain service and account
      // names that existing Arc profiles use).
      KeychainPassword password(crypto::apple::KeychainV2::GetInstance());
      available = !password.GetPassword().empty();
    }
    _encryptionAvailable = @(available);
  }
  return _encryptionAvailable.boolValue;
}

- (NSString*)version {
  return base::SysUTF8ToNSString(std::string(version_info::GetVersionNumber()));
}

- (ArcTracingController*)tracingController {
  @synchronized(self) {
    if (!_tracingController) {
      _tracingController = [[ArcTracingController alloc] init];
    }
    return _tracingController;
  }
}

- (ArcLocalState*)localState {
  if (!_localState) {
    _localState = [[ArcLocalState alloc] init];
  }
  return _localState;
}

- (void)setNotificationCenter:(id<ArcNotificationCenter>)notificationCenter {
  _notificationCenter = notificationCenter;
}

- (void)setHistogramSamplesDelegate:
    (id<ArcHistogramSamplesDelegate>)histogramSamplesDelegate {
  _histogramSamplesDelegate = histogramSamplesDelegate;
}

- (void)setAccessibilityObserver:
    (id<ArcAccessibilityObserver>)accessibilityObserver {
  _accessibilityObserver = accessibilityObserver;
}

- (void)setBreadcrumbCallback:(void (^)(ArcBreadcrumb*))breadcrumbCallback {
  _breadcrumbCallback = [breadcrumbCallback copy];
}

- (void)setDumpWithoutCrashingCallback:
    (void (^)(NSString*, NSInteger))dumpWithoutCrashingCallback {
  _dumpWithoutCrashingCallback = [dumpWithoutCrashingCallback copy];
}

- (void)setOnWebContentsCloseDebugLogCallback:
    (void (^)(NSString*, NSInteger))webContentsCloseDebugLogCallback {
  _webContentsCloseDebugLogCallback = [webContentsCloseDebugLogCallback copy];
}

// TODO(arc-alive): spec-questions.md Q2 (ArcFeature values are recorded but
// not mapped onto Chromium features).
- (void)setFeatureEnabled:(NSUInteger)featureEnabled enabled:(BOOL)enabled {
  VLOG(1) << "ArcCore: setFeatureEnabled " << featureEnabled << " " << enabled;
  _featureValues[@(featureEnabled)] = @(enabled);
}

- (BOOL)isFeatureEnabled:(NSUInteger)featureEnabled {
  id value = _featureValues[@(featureEnabled)];
  return [value isKindOfClass:[NSNumber class]] ? [value boolValue] : NO;
}

- (void)setIntFeatureValue:(NSUInteger)intFeatureValue value:(NSInteger)value {
  _featureValues[@(intFeatureValue)] = @(value);
}

- (void)setStringFeatureValue:(NSUInteger)stringFeatureValue
                        value:(NSString*)value {
  _featureValues[@(stringFeatureValue)] = [value copy] ?: @"";
}

- (NSArray<ArcBrowserContextAttributes*>*)availableBrowserContextAttributes {
  if (!g_browser_process || !g_browser_process->profile_manager()) {
    return @[];
  }
  ProfileAttributesStorage& storage =
      g_browser_process->profile_manager()->GetProfileAttributesStorage();
  NSMutableArray<ArcBrowserContextAttributes*>* result = [NSMutableArray array];
  for (ProfileAttributesEntry* entry : storage.GetAllProfilesAttributes()) {
    ArcColor* color = nil;
    if (std::optional<ProfileThemeColors> colors =
            entry->GetProfileThemeColorsIfSet()) {
      SkColor c = colors->profile_highlight_color;
      color = [[ArcColor alloc] initWithR:SkColorGetR(c)
                                        g:SkColorGetG(c)
                                        b:SkColorGetB(c)
                                        a:SkColorGetA(c)];
    }
    [result addObject:[[ArcBrowserContextAttributes alloc]
                          initArcWithDirectoryBasename:
                              base::SysUTF8ToNSString(
                                  entry->GetPath().BaseName().value())
                                        userVisibleName:
                                            base::SysUTF16ToNSString(
                                                entry->GetLocalProfileName())
                                              userColor:color]];
  }
  return result;
}

// TODO(arc-alive): spec-questions.md Q4 (meaning of the type argument for
// browser contexts); every type currently maps to the regular profile.
- (ArcBrowserContext*)getBrowserContext:(NSString*)browserContext
                                   type:(NSUInteger)type {
  Profile* profile =
      arc::GetOrLoadProfile(base::SysNSStringToUTF8(browserContext ?: @""));
  if (!profile) {
    LOG(WARNING) << "ArcCore: no browser context for "
                 << base::SysNSStringToUTF8(browserContext ?: @"");
    return nil;
  }
  return [ArcBrowserContext arc_contextForProfile:profile];
}

- (void)loadBrowserContext:(NSString*)browserContext
                      type:(NSUInteger)type
                completion:(void (^)(ArcBrowserContext*))completion {
  void (^callback)(ArcBrowserContext*) = [completion copy];
  arc::LoadProfileAsync(
      base::SysNSStringToUTF8(browserContext ?: @""),
      base::BindOnce(^(Profile* profile) {
        ArcBrowserContext* context =
            profile ? [ArcBrowserContext arc_contextForProfile:profile] : nil;
        ArcPostCompletion(callback, ^{
          callback(context);
        });
      }));
}

- (ArcBrowser*)createBrowser:(ArcBrowserContext*)context
                withDelegate:(id<ArcBrowserDelegate>)delegate
                   forWindow:(NSString*)windowIdentifier {
  if (!context) {
    return nil;
  }
  ArcBrowser* browser = [[ArcBrowser alloc] initArcWithContext:context
                                                           type:0
                                               windowIdentifier:windowIdentifier];
  if (delegate) {
    [browser setDelegate:delegate];
  }
  [_openBrowsers addObject:browser];
  return browser;
}

- (ArcBrowser*)createPopupBrowser:(ArcBrowserContext*)context
                     withDelegate:(id<ArcBrowserDelegate>)delegate {
  if (!context) {
    return nil;
  }
  ArcBrowser* browser = [[ArcBrowser alloc] initArcWithContext:context
                                                           type:1
                                               windowIdentifier:nil];
  if (delegate) {
    [browser setDelegate:delegate];
  }
  [_openBrowsers addObject:browser];
  return browser;
}

// TODO(arc-alive): spec-questions.md Q7. Beforeunload handlers and an orderly
// Chromium shutdown are not run yet; pending preference writes are flushed so
// the host can exit right after the decision.
- (NSUInteger)tryToTerminate:(void (^)(NSUInteger))terminate {
  void (^callback)(NSUInteger) = [terminate copy];
  _terminating = YES;
  for (ArcWebContents* webContents in [ArcWebContents arc_allWebContents]) {
    webContents.state = 2;
  }
  ArcPostToMain(^{
    arc::CommitPendingWrites();
    if (callback) {
      callback(kTerminateNow);
    }
  });
  return kTerminateLater;
}

- (void)arc_browserProcessDidStart {
  id<ArcBrowserApplicationDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector(didInitializeBrowserProcess)]) {
    [delegate didInitializeBrowserProcess];
  }
}

// TODO(arc-alive): spec-questions.md Q5 (meaning of the BOOL); the observed
// startup value NO is delivered once.
- (void)arc_gpuInfoDidUpdate {
  id<ArcBrowserApplicationDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector(didReceiveGPUInfoUpdate:)]) {
    [delegate didReceiveGPUInfoUpdate:NO];
  }
}

- (void)arc_networkProcessDidConnect {
  id<ArcBrowserApplicationDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector(didConnectToNetworkProcess)]) {
    [delegate didConnectToNetworkProcess];
  }
}

- (void)arc_didCloseBrowser:(ArcBrowser*)browser {
  if (![_openBrowsers containsObject:browser]) {
    return;
  }
  id<ArcBrowserApplicationDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector
                (didCloseBrowser:
                    forBrowserContextID:ofType:withRestorationSessionID:)]) {
    [delegate didCloseBrowser:browser.windowIdentifier
          forBrowserContextID:browser.context.id
                       ofType:browser.type
     withRestorationSessionID:nil];
  }
  [_openBrowsers removeObject:browser];
}

#include "arc/gen/stubs/ArcBrowserApplication.inc"

@end
