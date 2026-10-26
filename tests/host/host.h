// Shared declarations of the test host (main.m) for the scenario files
// (scenario_*.m). A scenario runs after the first page finished loading and
// calls `done` exactly once when it is finished.

#import <AppKit/AppKit.h>

#import "ArcCore.h"

@interface HostDelegate : NSObject <NSApplicationDelegate,
                                    ArcBrowserApplicationDelegate,
                                    ArcNotificationCenter,
                                    ArcWebContentsNavigationObserver>
@property(nonatomic, strong) ArcBrowserApplication* application;
@property(nonatomic, strong) ArcBrowserContext* context;
@property(nonatomic, strong) ArcBrowser* browser;
@property(nonatomic, strong) ArcWebContents* webContents;
@property(nonatomic, strong) NSWindow* window;
// Browsers announced through didCreateNewBrowser:.
@property(nonatomic, strong) NSMutableArray<ArcBrowser*>* engineBrowsers;
@end

typedef void (*HostScenario)(HostDelegate* host, dispatch_block_t done);

void HostRegisterScenario(NSString* name, HostScenario scenario);

#define HOST_SCENARIO(name)                                              \
  static void HostScenario_##name(HostDelegate* host, dispatch_block_t done); \
  __attribute__((constructor)) static void HostRegister_##name(void) {   \
    HostRegisterScenario(@#name, HostScenario_##name);                   \
  }                                                                      \
  static void HostScenario_##name(HostDelegate* host, dispatch_block_t done)

void HostLog(NSString* format, ...) NS_FORMAT_FUNCTION(1, 2);
// Logs "CHECK ok" or "CHECK FAIL"; tests/host/check_run.py counts them.
void HostExpect(BOOL condition, NSString* format, ...) NS_FORMAT_FUNCTION(2, 3);
NSString* HostOption(NSString* name, NSString* fallback);
void HostAfter(NSTimeInterval seconds, dispatch_block_t block);
// tests/host of the checkout the running host was built into
// (<root>/out/host/ArcAliveTestHost.app), so runs in a test VM find it too.
NSString* HostTestsDir(void);
// Polls `condition` every 100 ms until it holds or `timeout` passes.
void HostWaitUntil(NSTimeInterval timeout, BOOL (^condition)(void),
                   void (^done)(BOOL satisfied));
