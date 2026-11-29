// Integration report 025 section 3: Arc's startup turns screen-reader
// accessibility on between initialize: and run when VoiceOver (or another
// assistive client) is active, the boot path main.m follows with
// --host-ax-at-boot. The engine must not trap there, must apply the mode once
// the browser process runs, and every key path the app observes on a web
// contents (spec/runtime-observations.md 7.4) must deliver its values.

#import "host.h"

@interface HostAXRecorder : NSObject <ArcAccessibilityObserver>
@property(nonatomic, strong) NSMutableArray<NSString*>* modes;
@end

@implementation HostAXRecorder
- (instancetype)init {
  if ((self = [super init])) {
    _modes = [NSMutableArray array];
  }
  return self;
}
- (void)accessibilityModeChanged:(NSString*)accessibilityModeChanged {
  HostLog(@"accessibilityModeChanged: %@", accessibilityModeChanged);
  [_modes addObject:accessibilityModeChanged ?: @""];
}
@end

static HostAXRecorder* Recorder(void) {
  static HostAXRecorder* recorder;
  if (!recorder) {
    recorder = [[HostAXRecorder alloc] init];
  }
  return recorder;
}

id<ArcAccessibilityObserver> HostAccessibilityRecorder(void) {
  return Recorder();
}

NSArray<NSString*>* HostAccessibilityModes(void) {
  return Recorder().modes;
}

static NSMutableArray<NSString*>* g_early_reads;

void HostEarlyAccessibilityReads(ArcBrowserApplication* application) {
  g_early_reads = [NSMutableArray array];
  [application ensureBasicAccessibilityEnabled];
  [g_early_reads addObject:[NSString stringWithFormat:@"version=%@", application.version]];
  [application enableAccessibilityForScreenReader];
  [g_early_reads addObject:@"enableAccessibilityForScreenReader twice"];
  HostLog(@"early accessibility reads: %@", g_early_reads);
}

static NSArray<NSString*>* ObservedKeyPaths(void) {
  return @[
    @"title", @"url", @"isLoading", @"loadProgress", @"canGoBack", @"canGoForward",
    @"favicon", @"backForwardList", @"undoableFieldActive", @"freeformTextFieldActive",
    @"passwordTextFieldActive", @"tabTraits", @"state", @"zoomLevel", @"themeColor",
    @"selectedText", @"isReadyToDisplay", @"pendingRenderFrameViewportSize",
    @"navigationID", @"hadFormOrUserEdits", @"hasDirtyTextField",
    @"rootBackgroundColor", @"inputEvent", @"blockedResourceCount", @"visibility",
    @"hasFocus"
  ];
}

@interface HostAXKVO : NSObject
@property(nonatomic, strong) NSMutableDictionary<NSString*, id>* initial;
@property(nonatomic, strong) NSMutableDictionary<NSString*, NSNumber*>* counts;
@end

@implementation HostAXKVO
- (instancetype)init {
  if ((self = [super init])) {
    _initial = [NSMutableDictionary dictionary];
    _counts = [NSMutableDictionary dictionary];
  }
  return self;
}
- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary*)change
                       context:(void*)context {
  if (!_counts[keyPath]) {
    _initial[keyPath] = change[NSKeyValueChangeNewKey] ?: NSNull.null;
  }
  _counts[keyPath] = @(_counts[keyPath].integerValue + 1);
}
@end

HOST_SCENARIO(ax_boot) {
  HostExpect(HostOption(@"host-ax-at-boot", nil) != nil ||
                 NSWorkspace.sharedWorkspace.isVoiceOverEnabled,
             @"ax_boot: the host turned accessibility on before run");
  HostExpect(g_early_reads.count == 2,
             @"ax_boot: accessibility calls and reads before run returned (%@)",
             g_early_reads);
  NSString* mode = HostAccessibilityModes().lastObject;
  HostExpect([mode containsString:@"kWebContents"] &&
                 [mode containsString:@"kInlineTextBoxes"],
             @"ax_boot: the screen-reader mode requested before run is active (%@)",
             HostAccessibilityModes());

  ArcWebContents* contents =
      [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  HostAXKVO* kvo = [[HostAXKVO alloc] init];
  for (NSString* keyPath in ObservedKeyPaths()) {
    [contents addObserver:kvo
               forKeyPath:keyPath
                  options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial
                  context:nil];
  }
  NSMutableArray<NSString*>* missing = [NSMutableArray array];
  for (NSString* keyPath in ObservedKeyPaths()) {
    if (!kvo.counts[keyPath]) {
      [missing addObject:keyPath];
    }
  }
  HostExpect(missing.count == 0,
             @"ax_boot: all %lu observed key paths deliver an initial value (missing %@)",
             (unsigned long)ObservedKeyPaths().count, missing);
  NSMutableArray<NSString*>* notNil = [NSMutableArray array];
  for (NSString* keyPath in @[ @"title", @"url", @"favicon", @"themeColor", @"selectedText",
                               @"rootBackgroundColor", @"inputEvent" ]) {
    if (kvo.initial[keyPath] != NSNull.null) {
      [notNil addObject:[NSString stringWithFormat:@"%@=%@", keyPath, kvo.initial[keyPath]]];
    }
  }
  HostExpect(notNil.count == 0, @"ax_boot: initial values are nil as on stock (%@)", notNil);
  HostExpect([kvo.initial[@"isLoading"] isEqual:@NO] &&
                 [kvo.initial[@"isReadyToDisplay"] isEqual:@NO] &&
                 [kvo.initial[@"loadProgress"] doubleValue] == 0,
             @"ax_boot: initial isLoading %@, isReadyToDisplay %@, loadProgress %@",
             kvo.initial[@"isLoading"], kvo.initial[@"isReadyToDisplay"],
             kvo.initial[@"loadProgress"]);

  NSView* content = host.window.contentView;
  host.webContents.nativeView.hidden = YES;
  contents.nativeView.frame = content.bounds;
  [content addSubview:contents.nativeView];
  NSString* page =
      @"data:text/html,<title>ax boot</title><h1>Heading</h1><p>Some text</p>"
      @"<button>Press</button><input value=typed>";
  [contents.navigationController load:[NSURL URLWithString:page] initiatorOrigin:nil];
  HostWaitUntil(
      20,
      ^BOOL {
        return [contents.title isEqualToString:@"ax boot"] && !contents.isLoading &&
               contents.isReadyToDisplay;
      },
      ^(BOOL loaded) {
        HostExpect(loaded,
                   @"ax_boot: a page loads with accessibility on (title %@, loading %d, "
                   @"ready %d, progress %.2f)",
                   contents.title, contents.isLoading, contents.isReadyToDisplay,
                   contents.loadProgress);
        NSMutableArray<NSString*>* unchanged = [NSMutableArray array];
        for (NSString* keyPath in @[ @"title", @"url", @"isLoading", @"loadProgress",
                                     @"isReadyToDisplay", @"navigationID" ]) {
          if (kvo.counts[keyPath].integerValue < 2) {
            [unchanged addObject:keyPath];
          }
        }
        HostExpect(unchanged.count == 0,
                   @"ax_boot: KVO change notifications arrive for the load (none for %@)",
                   unchanged);
        NSMutableArray<NSString*>* values = [NSMutableArray array];
        for (NSString* keyPath in ObservedKeyPaths()) {
          id value = [contents valueForKey:keyPath];
          [values addObject:[NSString stringWithFormat:@"%@=%@", keyPath,
                                                       [[value description]
                                                           substringToIndex:MIN(40u, [[value description] length])]]];
        }
        HostLog(@"ax_boot: values after load: %@", [values componentsJoinedByString:@", "]);
        HostWaitUntil(
            10,
            ^BOOL {
              NSString* tree = contents.rootFrameAccessibilityTreeId;
              return tree.length > 0 &&
                     [contents accessibilityTreeForTreeId:tree].count > 0;
            },
            ^(BOOL tree) {
              HostExpect(tree, @"ax_boot: the page's accessibility tree is available (%@)",
                         contents.rootFrameAccessibilityTreeId);
              for (NSString* keyPath in ObservedKeyPaths()) {
                [contents removeObserver:kvo forKeyPath:keyPath];
              }
              [contents.nativeView removeFromSuperview];
              [contents close];
              host.webContents.nativeView.hidden = NO;
              HostAfter(1, done);
            });
      });
}
