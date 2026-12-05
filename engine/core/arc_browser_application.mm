#import "arc/api/ArcCore.h"

#include <string>

#include "arc/core/arc_url_alias.h"
#import "arc/core/arc_app_misc.h"
#include "arc/core/arc_memory_diag.h"
#import "arc/core/arc_br_profiles.h"
#import "arc/core/arc_engine.h"
#import "arc/core/arc_engine_hooks.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#import <Security/Security.h>

#include "base/command_line.h"
#include "base/containers/span.h"
#include "base/types/expected.h"
#include "base/logging.h"
#include "base/time/time.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/after_startup_task_utils.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_attributes_entry.h"
#include "chrome/browser/profiles/profile_attributes_storage.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/ui/dialogs/browser_dialogs.h"
#include "chrome/browser/ui/profiles/profile_colors_util.h"
#include "components/enterprise/browser/controller/browser_dm_token_storage.h"
#include "components/os_crypt/common/keychain_password_mac.h"
#include "components/os_crypt/common/os_crypt_switches.h"
#include "components/version_info/version_info.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "crypto/apple/keychain_v2.h"
#include "third_party/skia/include/core/SkColor.h"

namespace {

__weak ArcBrowserApplication* g_current_application;

constexpr NSUInteger kTerminateNow = 1;
constexpr NSUInteger kTerminateLater = 2;
constexpr NSUInteger kFeatureSessionRestorationWriter = 7;

Profile* ContextProfile(Profile* profile, NSUInteger type) {
  if (!profile || type != 1) {
    return profile;
  }
  return profile->GetPrimaryOTRProfile(/*create_if_needed=*/true);
}

// With ArcFeature 7 on, the app holds every browser of a regular profile in a
// session-restoration state, dropping restored and new contents, until the
// engine reports restore progress for that profile. Stock reports a skip for
// each browser it creates, on a later main-loop turn, after the app has set
// the browser's delegate (integration report 039).
void ReportSessionRestoreSkipped(ArcBrowserContext* context) {
  Profile* profile = context.arc_profile;
  if (!profile || profile->IsOffTheRecord()) {
    return;
  }
  ArcPostToMain(^{
    id<ArcBrowserContextDelegate> delegate = context.arc_delegate;
    if ([delegate respondsToSelector:@selector(didSkipRestoringSession:)]) {
      [delegate didSkipRestoringSession:context];
    }
  });
}

std::string ProcessSwitchValue(const char* name) {
  if (base::CommandLine::InitializedForCurrentProcess()) {
    return base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(name);
  }
  NSString* prefix = [NSString stringWithFormat:@"--%s=", name];
  for (NSString* arg in NSProcessInfo.processInfo.arguments) {
    if ([arg hasPrefix:prefix]) {
      return base::SysNSStringToUTF8([arg substringFromIndex:prefix.length]);
    }
  }
  return std::string();
}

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

// Test hosts only: a per-run item (--arc-alive-keychain-service) can be
// created with a known password so that a pre-built profile validates
// (tests/stock_profile). An item added by another binary would raise a
// Keychain access prompt for an ad-hoc signed host.
std::string TestItemPassword() {
  if (!ProcessHasSwitch("arc-alive-keychain-service")) {
    return std::string();
  }
  return ProcessSwitchValue("arc-alive-keychain-create-password");
}

// The login keychain item "Arc Safe Storage" / "Arc" (chromium-patches/0005).
// The app asks before -run, when Chromium's FeatureList does not exist yet, so
// KeychainPassword::GetPassword() (base64 and histograms are feature-gated)
// cannot be used here. A missing item is created the way Chromium creates it:
// 16 random bytes, base64-encoded. An unreadable item reports NO; there is no
// fallback key.
void LogBrowserStartupComplete(base::TimeTicks initialized) {
  LOG(INFO) << "ArcCore: browser startup complete "
            << (base::TimeTicks::Now() - initialized).InMillisecondsF()
            << " ms after didInitializeBrowserProcess";
}

// Chromium releases BEST_EFFORT work only once AfterStartupTaskUtils sees a
// visible page finish loading (3 minute failsafe). An app that shows no
// engine page at launch would hold that work back for 3 minutes; 30 s
// matches a slow first page load. The public completion entry point is the
// ForTesting one; the plain one is private to Android.
void WatchBrowserStartupCompletion() {
  base::TimeTicks initialized = base::TimeTicks::Now();
  AfterStartupTaskUtils::PostTask(
      FROM_HERE, content::GetUIThreadTaskRunner({}),
      base::BindOnce(&LogBrowserStartupComplete, initialized));
  content::GetUIThreadTaskRunner({})->PostDelayedTask(
      FROM_HERE, base::BindOnce([] {
        if (!AfterStartupTaskUtils::IsBrowserStartupComplete()) {
          LOG(WARNING) << "ArcCore: no visible page finished loading within "
                          "30 s of startup; marking startup complete";
          AfterStartupTaskUtils::SetBrowserStartupIsCompleteForTesting(
              StartupIsCompleteReason::kFailsafeTimeout);
        }
      }),
      base::Seconds(30));
}

bool ReadOrCreateSafeStorageKey() {
  crypto::apple::KeychainV2& keychain = crypto::apple::KeychainV2::GetInstance();
  const std::string& service = KeychainPassword::GetServiceName();
  const std::string& account = KeychainPassword::GetAccountName();
  base::expected<std::vector<uint8_t>, OSStatus> password =
      keychain.FindGenericPassword(service, account);
  if (password.has_value()) {
    return !password->empty();
  }
  if (password.error() != errSecItemNotFound) {
    LOG(ERROR) << "ArcCore: keychain lookup of " << service
               << " failed: " << password.error();
    return false;
  }
  std::string value = TestItemPassword();
  if (value.empty()) {
    uint8_t bytes[16];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(bytes), bytes) !=
        errSecSuccess) {
      return false;
    }
    value = base::SysNSStringToUTF8([[NSData dataWithBytes:bytes
                                                    length:sizeof(bytes)]
        base64EncodedStringWithOptions:0]);
  }
  OSStatus status =
      keychain.AddGenericPassword(service, account, base::as_byte_span(value));
  if (status != errSecSuccess) {
    LOG(ERROR) << "ArcCore: creating keychain item " << service
               << " failed: " << status;
    return false;
  }
  return true;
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

// Some selectors live in categories (arc_app_misc.mm, arc_import.mm).
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation ArcBrowserApplication {
  __weak id<ArcBrowserApplicationDelegate> _delegate;
  __weak id<ArcNotificationCenter> _notificationCenter;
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
  id _blockLists;
  id _artifactAllowedScriptSources;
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
  // isProduction and sessionRestorationPolicy have no observable effect
  // (runtime-observations.md 9.3); they are kept on the configuration only.
  arc::EngineOptions options;
  options.argv = configuration.argv;
  options.profile_path = configuration.profilePath;
  options.application_id = configuration.applicationID;
  options.user_defaults_suite = configuration.userDefaultsSuiteName;
  return arc::InitializeEngine(options);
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
      LOG(WARNING) << "ArcCore: --use-mock-keychain: cookies, passwords and "
                      "tracked preferences of an existing profile will not "
                      "validate with the mock key";
      available = YES;
    } else {
      available = ReadOrCreateSafeStorageKey();
      if (!available) {
        LOG(ERROR) << "ArcCore: the Arc Safe Storage keychain item is not "
                      "readable; encryption is unavailable";
      }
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
  arc::SetHistogramSamplesDelegate(histogramSamplesDelegate);
}

- (void)setAccessibilityObserver:
    (id<ArcAccessibilityObserver>)accessibilityObserver {
  arc::SetAccessibilityObserver(accessibilityObserver);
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

// Values arrive after Chromium's FeatureList is fixed; arc_engine.mm applies
// the Chromium-facing ones from the app's user defaults at startup and the
// engine reads the runtime ones (2: the app names downloads) where they apply.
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

- (NSString*)stringFeatureValue:(NSUInteger)feature {
  id value = _featureValues[@(feature)];
  return [value isKindOfClass:[NSString class]] ? value : nil;
}

- (NSArray<ArcBrowserContextAttributes*>*)availableBrowserContextAttributes {
  if (!g_browser_process || !g_browser_process->profile_manager()) {
    return @[];
  }
  ProfileAttributesStorage& storage =
      g_browser_process->profile_manager()->GetProfileAttributesStorage();
  NSMutableArray<ArcBrowserContextAttributes*>* result = [NSMutableArray array];
  for (ProfileAttributesEntry* entry : storage.GetAllProfilesAttributes()) {
    [result addObject:arc::AttributesForEntry(entry)];
  }
  return result;
}

// For contexts, type 0 is the regular profile and 1 its primary
// off-the-record profile (runtime-observations.md 9.4).
- (ArcBrowserContext*)getBrowserContext:(NSString*)browserContext
                                   type:(NSUInteger)type {
  Profile* profile = ContextProfile(
      arc::GetOrLoadProfile(base::SysNSStringToUTF8(browserContext ?: @"")),
      type);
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
      base::BindOnce(^(Profile* loaded) {
        Profile* profile = ContextProfile(loaded, type);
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
  if ([self isFeatureEnabled:kFeatureSessionRestorationWriter]) {
    ReportSessionRestoreSkipped(context);
  }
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
  if ([self isFeatureEnabled:kFeatureSessionRestorationWriter]) {
    ReportSessionRestoreSkipped(context);
  }
  return browser;
}

// Returns "later", then delivers "now" once Local State and every profile's
// preferences carry the clean-exit markers (runtime-observations.md 9.7). No
// delegate callback follows and engine objects stay usable until the host
// exits; run returns only with quitRunLoopOnTermination.
// TODO(arc-alive): spec-questions.md Q7 (beforeunload handlers at quit are not
// run).
- (NSUInteger)tryToTerminate:(void (^)(NSUInteger))terminate {
  void (^callback)(NSUInteger) = [terminate copy];
  _terminating = YES;
  BOOL quitRunLoop = _configuration.quitRunLoopOnTermination;
  ArcPostToMain(^{
    arc::BeginShutdown(base::BindOnce(^{
      if (callback) {
        callback(kTerminateNow);
      }
      if (quitRunLoop) {
        ArcPostToMain(^{
          arc::QuitEngine();
        });
      }
    }));
  });
  return kTerminateLater;
}

- (id<ArcBrowserApplicationDelegate>)arc_delegate {
  return _delegate;
}

- (id<ArcNotificationCenter>)arc_notificationCenter {
  return _notificationCenter;
}

- (NSArray<ArcBrowser*>*)arc_openBrowsers {
  return _openBrowsers.allObjects;
}

- (void)arc_addEngineCreatedBrowser:(ArcBrowser*)browser {
  if (!browser || [_openBrowsers containsObject:browser]) {
    return;
  }
  [_openBrowsers addObject:browser];
  id<ArcBrowserApplicationDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector(didCreateNewBrowser:)]) {
    [delegate didCreateNewBrowser:browser];
  }
}

- (void)arc_browserProcessDidStart {
  arc::StartAppMiscObservers();
  arc::StartAllocatorDumpLogging();
  arc::InstallWebLoginHandlerFactory();
  arc::InstallContextDevToolsHooks();
  arc::InstallArcSchemeNavigationFilter();
  arc::RenameChromiumDefaultProfileNames();
  WatchBrowserStartupCompletion();
  if (_configuration.shouldLoadAllProfilesAtStartup) {
    for (ArcBrowserContextAttributes* attributes in
         [self availableBrowserContextAttributes]) {
      arc::GetOrLoadProfile(
          base::SysNSStringToUTF8(attributes.directoryBasename ?: @""));
    }
  }
  id<ArcBrowserApplicationDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector(didInitializeBrowserProcess)]) {
    [delegate didInitializeBrowserProcess];
  }
}

// The app ignores the value (runtime-observations.md 9.5); stock sends NO once.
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
  [self arc_didCloseBrowser:browser notifyingApplication:YES];
}

- (void)arc_didCloseBrowser:(ArcBrowser*)browser
       notifyingApplication:(BOOL)notifyApplication {
  if (![_openBrowsers containsObject:browser] || arc::IsShuttingDown()) {
    return;
  }
  id<ArcBrowserApplicationDelegate> delegate = _delegate;
  if (notifyApplication &&
      [delegate respondsToSelector:@selector
                (didCloseBrowser:
                    forBrowserContextID:ofType:withRestorationSessionID:)]) {
    [delegate didCloseBrowser:browser.windowIdentifier
          forBrowserContextID:browser.context.id
                       ofType:browser.type
     withRestorationSessionID:nil];
  }
  [_openBrowsers removeObject:browser];
}

- (BOOL)createBrowserContext:(NSString*)browserContext
                    isHidden:(BOOL)hidden
                        type:(NSUInteger)type
                  completion:(void (^)(ArcBrowserContext*))completion
                       error:(NSError**)error {
  return arc::CreateBrowserContext(browserContext, hidden, type, completion,
                                   error);
}

- (BOOL)deleteBrowserContext:(NSString*)browserContext error:(NSError**)error {
  return arc::DeleteBrowserContext(browserContext, error);
}

// Chromium session restore is off (ArcFeature 6 and 7, runtime-observations.md
// 7.11, 10.12) and the app never calls this, so there is no window to restore.
- (void)restoreBrowser:(id)browser
             withSessionID:(ArcSessionID*)sessionID
    browserCreatedCallback:(void (^)(ArcBrowser*))browserCreatedCallback
          finishedCallback:(void (^)(ArcBrowser*))finishedCallback {
  void (^finished)(ArcBrowser*) = [finishedCallback copy];
  ArcPostCompletion(finished, ^{
    finished(nil);
  });
}

- (id)devToolsWebSocketDebugURL {
  return arc::DevToolsWebSocketDebugURL();
}

- (NSArray<ArcBrowserApplicationDebugProperty*>*)debugProperties {
  return arc::DebugProperties();
}

- (void)showTaskManager {
  if (!arc::IsShuttingDown()) {
    chrome::ShowTaskManager(nullptr);
  }
}

// NSValue of the NSScreen frame in Cocoa coordinates for a CGDirectDisplayID
// (runtime-observations.md 12.7).
- (id)frameForDisplayId:(NSInteger)displayId error:(NSError**)error {
  for (NSScreen* screen in [NSScreen screens]) {
    NSNumber* number = screen.deviceDescription[@"NSScreenNumber"];
    if ([number isKindOfClass:[NSNumber class]] &&
        number.integerValue == displayId) {
      return [NSValue valueWithRect:screen.frame];
    }
  }
  if (error) {
    *error = [NSError
        errorWithDomain:ArcErrorDomain
                   code:-1
               userInfo:@{NSLocalizedDescriptionKey : @"no such display"}];
  }
  return nil;
}

// Chromium's machine-level enrollment client id, only while the browser is
// enrolled in cloud management; nil on an unmanaged Mac.
- (id)getEnterpriseDeviceID {
  policy::BrowserDMTokenStorage* storage = policy::BrowserDMTokenStorage::Get();
  if (!storage || !storage->RetrieveDMToken().is_valid()) {
    return nil;
  }
  std::string client_id = storage->RetrieveClientId();
  return client_id.empty() ? nil : base::SysUTF8ToNSString(client_id);
}

// Lists for the native ad blocker (ArcFeature 11, off in stock,
// runtime-observations.md 9.2), which the engine does not have; kept only.
- (void)setBlockLists:(id)blockLists {
  _blockLists = blockLists;
}

- (void)setArtifactAllowedScriptSources:(id)artifactAllowedScriptSources {
  _artifactAllowedScriptSources = artifactAllowedScriptSources;
}

#include "arc/gen/stubs/ArcBrowserApplication.inc"

@end
#pragma clang diagnostic pop
