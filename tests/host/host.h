// Shared declarations of the test host (main.m) for the scenario files
// (scenario_*.m). A scenario runs after the first page finished loading and
// calls `done` exactly once when it is finished.

#import <AppKit/AppKit.h>

#import "ArcCore.h"

@interface HostDelegate : NSObject <NSApplicationDelegate,
                                    ArcBrowserApplicationDelegate,
                                    ArcNotificationCenter,
                                    ArcWebContentsNavigationObserver,
                                    ArcWebContentsNavigationDelegate>
@property(nonatomic, strong) ArcBrowserApplication* application;
@property(nonatomic, strong) ArcBrowserContext* context;
@property(nonatomic, strong) ArcBrowser* browser;
@property(nonatomic, strong) ArcWebContents* webContents;
@property(nonatomic, strong) NSWindow* window;
// Browsers announced through didCreateNewBrowser:.
@property(nonatomic, strong) NSMutableArray<ArcBrowser*>* engineBrowsers;
// Runs inside didCreateNewBrowser:, where the app sets the browser up.
@property(nonatomic, copy) void (^newBrowserHandler)(ArcBrowser* browser);
@property(nonatomic, copy) void (^closeBrowserHandler)
    (NSString* windowIdentifier, NSInteger type, ArcSessionID* restorationId);
@property(nonatomic, strong) NSMutableArray<ArcNavigationAction*>* navigationActions;
@property(nonatomic, strong) NSMutableArray<NSString*>* hostEvents;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* hostEventTimes;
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

// Accessibility at boot (scenario_ax_boot.m): the observer the host installs
// at startup, the modes it reported, and the reads Arc's startup makes after
// its accessibility call.
id<ArcAccessibilityObserver> HostAccessibilityRecorder(void);
NSArray<NSString*>* HostAccessibilityModes(void);
void HostEarlyAccessibilityReads(ArcBrowserApplication* application);

// Key and menu helpers (scenario_keys_scheme.m).
NSMenuItem* HostKeyMenuItem(NSString* key, SEL action, id target);
// Replaces the main menu with one holding `items`; returns the old menu.
NSMenu* HostInstallKeyMenu(NSArray<NSMenuItem*>* items);
// Select All, Copy, Cut, Paste, Undo with nil targets.
NSArray<NSMenuItem*>* HostEditMenuItems(void);
void HostPostKey(NSWindow* window, NSString* key, unsigned short keyCode,
                 NSEventModifierFlags flags);
void HostClickView(NSWindow* window, NSView* view);
void HostEval(ArcWebContents* contents, NSString* script,
              void (^done)(NSString* result));
// Evaluates `script` every 100 ms until it returns `expected` or `timeout`
// passes; `done` gets the last value.
void HostWaitForScript(ArcWebContents* contents, NSString* script,
                       NSString* expected, NSTimeInterval timeout,
                       void (^done)(NSString* last));
