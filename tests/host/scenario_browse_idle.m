// Integration reports 006 and 007: the main process stepped up by about
// 160 MB once, minutes into a session with public sites, with no input. This
// group browses public sites, then idles while tests/tools/memwatch.sh
// records the process. Not part of the default groups (needs the network
// and about 20 minutes). Options: --browse-idle-seconds (default 900).

#import "host.h"

HOST_SCENARIO(browse_idle) {
  NSArray<NSString*>* sites = @[
    @"https://en.wikipedia.org/wiki/Web_browser", @"https://news.ycombinator.com/",
    @"https://developer.mozilla.org/en-US/docs/Web/HTML",
    @"https://github.com/chromium/chromium", @"https://www.bbc.com/news",
    @"https://stackoverflow.com/questions", @"https://www.openstreetmap.org/",
    @"https://www.youtube.com/", @"https://duolingo.com/", @"https://www.reddit.com/"
  ];
  NSMutableArray<ArcWebContents*>* tabs = [NSMutableArray array];
  for (NSUInteger i = 0; i < 5; ++i) {
    ArcWebContents* tab =
        [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
    [tabs addObject:tab];
  }
  __block NSUInteger index = 0;
  __block void (^step)(void);
  void (^stepBlock)(void) = ^{
    if (index >= sites.count * 2) {
      NSTimeInterval idle = HostOption(@"browse-idle-seconds", @"900").doubleValue;
      HostLog(@"browse_idle: %lu loads done, idling %.0f s",
              (unsigned long)index, idle);
      HostAfter(idle, ^{
        step = nil;
        HostExpect(YES, @"browse_idle finished its loads and idle period");
        done();
      });
      return;
    }
    ArcWebContents* tab = tabs[index % tabs.count];
    NSView* view = tab.nativeView;
    view.frame = host.window.contentView.bounds;
    [host.window.contentView addSubview:view];
    [tab.navigationController
                   load:[NSURL URLWithString:sites[index % sites.count]]
        initiatorOrigin:nil];
    index++;
    HostWaitUntil(20, ^BOOL {
      return !tab.isLoading;
    },
                  ^(BOOL loaded) {
                    HostAfter(4, ^{
                      [view removeFromSuperview];
                      step();
                    });
                  });
  };
  step = stepBlock;
  step();
}
