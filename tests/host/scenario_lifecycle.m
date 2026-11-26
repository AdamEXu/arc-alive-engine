// Application lifecycle checks (spec handoff v2): browser context types,
// configuration effects and multiple browser windows.

#import "host.h"

@interface LifecycleURLLoadDelegate : NSObject <ArcURLLoadDelegate>
@property(nonatomic) int code;
@property(nonatomic) NSUInteger bytes;
@property(nonatomic) BOOL finished;
@property(nonatomic) int error;
@end

@implementation LifecycleURLLoadDelegate
- (void)didProgress:(NSString*)progress withProgress:(int)progress_ {
}
- (void)didReceiveHeaders:(NSString*)headers
             withFinalURL:(NSString*)finalURL
                 withCode:(int)code
              withHeaders:(NSDictionary*)headers_ {
  self.code = code;
}
- (void)didReceiveData:(NSString*)data withData:(NSData*)data_ {
  self.bytes += data_.length;
}
- (void)didFinish:(NSString*)finish {
  self.finished = YES;
}
- (void)didFail:(NSString*)fail withError:(int)error {
  self.error = error;
  self.finished = YES;
}
@end

@interface LifecycleHistogramDelegate : NSObject <ArcHistogramSamplesDelegate>
@property(nonatomic, strong) ArcHistogramSamples* samples;
@property(nonatomic) int deliveries;
@end

@implementation LifecycleHistogramDelegate
- (void)periodicHistogramSamplesAvailable:(ArcHistogramSamples*)samples {
  if (samples.averageTotalCpuPercent) {
    self.samples = samples;
  }
  self.deliveries++;
}
- (void)adhocHistogramSamplesAvailable:(ArcAdhocHistogramSamples*)samples {
}
@end

@interface LifecycleCrashKeysObserver : NSObject <ArcCrashKeysObserver>
@property(nonatomic) NSMutableDictionary<NSString*, NSString*>* keys;
@end

@implementation LifecycleCrashKeysObserver
- (void)onCrashKeyEmitted:(NSString*)crashKeyEmitted value:(NSString*)value {
  if (!self.keys) {
    self.keys = [NSMutableDictionary dictionary];
  }
  self.keys[crashKeyEmitted] = value;
}
@end

// Application-level helpers (integration report 001 item 14).
static void CheckApplicationHelpers(ArcBrowserApplication* app) {
  ArcCpuInfo* cpu = [[ArcCpuInfo alloc] init];
#if defined(__arm64__)
  HostExpect([cpu.vendor isEqualToString:@"unknown"] &&
                 [cpu.architecture isEqualToString:@"arm"],
             @"ArcCpuInfo vendor \"unknown\", architecture \"arm\" (%@, %@)",
             cpu.vendor, cpu.architecture);
#endif
  NSDictionary<NSString*, NSString*>* suffixes = @{
    @"a.b.example.co.uk" : @"co.uk",
    @"www.Example.COM" : @"COM",
    @"192.168.1.1" : @"",
    @"localhost" : @"",
    @"co.uk" : @"",
  };
  for (NSString* suffixHost in suffixes) {
    NSString* suffix =
        [ArcURLUtilities effectiveTopLevelDomainFromHost:suffixHost
                                includePrivateRegistries:NO];
    HostExpect([suffix ?: @"" isEqualToString:suffixes[suffixHost]],
               @"effectiveTopLevelDomainFromHost: %@ gives the public suffix "
               @"'%@' (%@)",
               suffixHost, suffixes[suffixHost], suffix);
  }
  HostExpect([[ArcURLUtilities effectiveTopLevelDomainFromHost:@"user.github.io"
                                     includePrivateRegistries:YES]
                 isEqualToString:@"github.io"] &&
                 [[ArcURLUtilities effectiveTopLevelDomainFromHost:@"user.github.io"
                                          includePrivateRegistries:NO]
                     isEqualToString:@"io"],
             @"effectiveTopLevelDomainFromHost: private registries");
  HostExpect([app getBase64EncodedEncryptionKey] == nil,
             @"getBase64EncodedEncryptionKey is nil");
  BOOL policiesUnset = YES;
  for (NSUInteger policy = 0; policy <= 9; policy++) {
    NSError* policyError = nil;
    policiesUnset &=
        [app.localState getBrowserPolicy:policy error:&policyError] == nil;
  }
  HostExpect(policiesUnset, @"getBrowserPolicy:error: nil on an unmanaged Mac");
  HostExpect([[ArcURLUtilities formatHostForDisplay:@"xn--bcher-kva.example"]
                 isEqualToString:@"b\u00fccher.example"],
             @"formatHostForDisplay: decodes IDN");
  HostExpect([[app getHistogramsJSON] length] > 0, @"getHistogramsJSON");
  HostExpect([app getGPULogMessages] != nil, @"getGPULogMessages is an array");
}

HOST_SCENARIO(lifecycle) {
  ArcBrowserApplication* app = host.application;
  CheckApplicationHelpers(app);
  static LifecycleCrashKeysObserver* crashKeys;
  crashKeys = [[LifecycleCrashKeysObserver alloc] init];
  [ArcCrashKeysReporter setArcCrashKeysObserver:crashKeys];
  LifecycleHistogramDelegate* histograms =
      [[LifecycleHistogramDelegate alloc] init];
  [app setHistogramSamplesDelegate:histograms];
  ArcCpuInfo* cpuBefore = [[ArcCpuInfo alloc] init];
  (void)cpuBefore.vendor;
  HostExpect(histograms.deliveries == 0,
             @"no histogram samples in response to the app's own calls");
  HostExpect(app.isEncryptionAvailable, @"isEncryptionAvailable");
  ArcBrowserContext* regular = [app getBrowserContext:@"Default" type:0];
  ArcBrowserContext* incognito = [app getBrowserContext:@"Default" type:1];
  HostExpect(regular != nil && !regular.id.isIncognito,
             @"type 0 is the regular profile");
  HostExpect(incognito != nil && incognito.id.isIncognito &&
                 [incognito.id.directoryBasename isEqualToString:@"Default"],
             @"type 1 is the off-the-record profile of Default");
  HostExpect(incognito != regular && ![incognito isEqual:regular],
             @"incognito context differs from the regular one");
  HostExpect([app getBrowserContext:@"Default" type:1] == incognito,
             @"context wrappers are unique");
  HostExpect([app getBrowserContext:@"No Such Profile" type:0] == nil,
             @"unknown profile gives nil");

  [app setFeatureEnabled:2 enabled:YES];
  HostExpect([app isFeatureEnabled:2], @"isFeatureEnabled: reflects set value");
  [app setFeatureEnabled:2 enabled:NO];

  HostExpect([app stringFeatureValue:96] == nil,
             @"stringFeatureValue: nil for a value never set");
  [app setStringFeatureValue:96 value:@"arc-alive-test"];
  HostExpect([[app stringFeatureValue:96] isEqualToString:@"arc-alive-test"],
             @"stringFeatureValue: reflects the set value (%@)",
             [app stringFeatureValue:96]);
  [app setStringFeatureValue:96 value:nil];
  HostExpect([[app stringFeatureValue:96] isEqualToString:@""],
             @"stringFeatureValue: setting nil stores the empty string");

  __block BOOL flagsDelivered = NO;
  __block BOOL flagsOnStack = YES;
  [app getNonDefaultFlags:^(NSArray* flags) {
    flagsDelivered = [flags isKindOfClass:[NSArray class]];
    HostExpect(!flagsOnStack, @"getNonDefaultFlags: completes asynchronously");
  }];
  flagsOnStack = NO;

  LifecycleURLLoadDelegate* loadDelegate = [[LifecycleURLLoadDelegate alloc] init];
  ArcURLLoadConfiguration* loadConfiguration =
      [[ArcURLLoadConfiguration alloc] init];
  loadConfiguration.url = [NSURL URLWithString:HostOption(@"host-url", @"https://example.com")];
  loadConfiguration.followRedirects = YES;
  ArcURLLoadCancellationToken* token = [app loadUrl:loadConfiguration
                                       withDelegate:loadDelegate];
  HostExpect(token != nil, @"loadUrl:withDelegate: returns a token");
  [app cancelUrlLoad:nil];
  LifecycleURLLoadDelegate* headDelegate = [[LifecycleURLLoadDelegate alloc] init];
  ArcURLLoadConfiguration* headConfiguration =
      [[ArcURLLoadConfiguration alloc] init];
  headConfiguration.url = loadConfiguration.url;
  headConfiguration.method = 1;
  headConfiguration.cachePolicy = 1;
  ArcURLLoadCancellationToken* headToken = [app loadUrl:headConfiguration
                                           withDelegate:headDelegate];

  [app loadBrowserContext:@"Default"
                     type:1
               completion:^(ArcBrowserContext* context) {
                 HostExpect(context == incognito,
                            @"loadBrowserContext:type:1 delivers the same "
                            @"incognito context");
                 ArcBrowser* second =
                     [app createBrowser:incognito
                           withDelegate:nil
                              forWindow:NSUUID.UUID.UUIDString];
                 HostExpect(second != nil && second.type == 0 &&
                                second.context == incognito,
                            @"second browser on the incognito context");
                 ArcWebContents* contents = [second
                     createWebContents:[[ArcWebContentsConfiguration alloc]
                                           init]];
                 HostExpect(contents != nil, @"incognito web contents");
                 [contents.navigationController
                                       load:[NSURL URLWithString:@"about:blank"]
                            initiatorOrigin:nil];
                 ArcBrowser* popup = [app createPopupBrowser:regular
                                                withDelegate:nil];
                 HostExpect(popup.type == 1, @"popup browser has type 1");
                 [popup tryToCloseSkipBeforeUnloadHandlers:NO
                                                  callback:^(NSInteger r) {
                                                    HostExpect(r == 0,
                                                               @"popup close "
                                                               @"callback 0");
                                                    [second
                                                        tryToCloseSkipBeforeUnloadHandlers:
                                                            NO
                                                                  callback:^(
                                                                      NSInteger
                                                                          r2) {
                                                                    HostWaitUntil(
                                                                        25,
                                                                        ^BOOL {
                                                                          return loadDelegate.finished &&
                                                                                 headDelegate.finished &&
                                                                                 flagsDelivered &&
                                                                                 histograms.samples;
                                                                        },
                                                                        ^(BOOL ok) {
                                                                          HostExpect(
                                                                              flagsDelivered,
                                                                              @"getNonDefaultFlags: delivers an array");
                                                                          HostExpect(
                                                                              loadDelegate.finished &&
                                                                                  (loadDelegate.error != 0 ||
                                                                                   loadDelegate.code > 0),
                                                                              @"URL load ends with headers or a net error (code %d, error %d, %lu bytes)",
                                                                              loadDelegate.code,
                                                                              loadDelegate.error,
                                                                              (unsigned long)loadDelegate.bytes);
                                                                          HostExpect(
                                                                              headDelegate.finished &&
                                                                                  (headDelegate.error != 0 ||
                                                                                   (headDelegate.code > 0 && headDelegate.bytes == 0)),
                                                                              @"method 1 is HEAD: headers, no body (code %d, error %d, %lu bytes)",
                                                                              headDelegate.code,
                                                                              headDelegate.error,
                                                                              (unsigned long)headDelegate.bytes);
                                                                          [app cancelUrlLoad:headToken];
                                                                          ArcHistogramSamples* samples = histograms.samples;
                                                                          HostExpect(
                                                                              samples.averageTotalCpuPercent.value != nil &&
                                                                                  samples.averageBrowserCpuPercent.value != nil &&
                                                                                  samples.averageGpuProcessCpuPercent.value != nil &&
                                                                                  samples.averageRendererProcessCpuPercent.value != nil &&
                                                                                  samples.idleWakeupsTotal.value != nil &&
                                                                                  samples.averageTotalCpuPercent.value.doubleValue >=
                                                                                      samples.averageBrowserCpuPercent.value.doubleValue &&
                                                                                  samples.browserMemoryFootprintMb == nil &&
                                                                                  samples.gpuMemoryFootprintMb == nil,
                                                                              @"periodicHistogramSamplesAvailable: CPU samples, no memory footprints (total %@%%, browser %@%%, gpu %@%%, renderer %@%%, wakeups %@/s, visible %d)",
                                                                              samples.averageTotalCpuPercent.value,
                                                                              samples.averageBrowserCpuPercent.value,
                                                                              samples.averageGpuProcessCpuPercent.value,
                                                                              samples.averageRendererProcessCpuPercent.value,
                                                                              samples.idleWakeupsTotal.value,
                                                                              samples.averageTotalCpuPercent.browserIsVisible);
                                                                          HostLog(
                                                                              @"onCrashKeyEmitted:value: after registration (no replay): %lu keys (%@)",
                                                                              (unsigned long)crashKeys.keys.count,
                                                                              [[crashKeys.keys.allKeys sortedArrayUsingSelector:@selector(compare:)]
                                                                                  componentsJoinedByString:@","]);
                                                                          [ArcCrashKeysReporter setArcCrashKeysObserver:nil];
                                                                          [app setHistogramSamplesDelegate:nil];
                                                                          done();
                                                                        });
                                                                  }];
                                                  }];
               }];
}
