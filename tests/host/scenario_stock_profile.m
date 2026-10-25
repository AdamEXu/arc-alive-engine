// Stock-written profiles (tests/stock_profile/run.sh): every profile of the
// synthetic user-data-dir loads, keeps its default search engine and its
// unpacked extension, and stays up long enough for Chromium's deferred
// tracked-preference revalidation with the Safe Storage key to run.

#import "host.h"

static void ExpectSearchEngine(ArcBrowserContext* context, NSString* keyword) {
  ArcSearchEngine* engine = [context.preferences getDefaultSearchEngine];
  HostExpect([engine.keyword isEqualToString:keyword],
             @"%@: default search engine %@ (got %@)",
             context.id.directoryBasename, keyword, engine.keyword);
}

HOST_SCENARIO(stock_profile) {
  ArcBrowserApplication* app = host.application;
  NSArray<ArcBrowserContextAttributes*>* attributes =
      app.availableBrowserContextAttributes;
  HostExpect(attributes.count == 3, @"three profiles in Local State (%lu)",
             (unsigned long)attributes.count);
  ExpectSearchEngine(host.context, @"duckduckgo.com");

  NSMutableDictionary<NSString*, ArcBrowserContext*>* loaded =
      [NSMutableDictionary dictionary];
  for (NSString* name in @[ @"Profile 1", @"Profile 2" ]) {
    [app loadBrowserContext:name
                       type:0
                 completion:^(ArcBrowserContext* context) {
                   HostExpect(context != nil, @"%@ loads", name);
                   if (context) {
                     loaded[name] = context;
                   }
                 }];
  }
  HostWaitUntil(
      20, ^BOOL {
        return loaded.count == 2;
      },
      ^(BOOL satisfied) {
        ArcBrowserContext* work = loaded[@"Profile 1"];
        ArcBrowserContext* hidden = loaded[@"Profile 2"];
        if (work) {
          ExpectSearchEngine(work, @"google.com");
          BOOL found = NO;
          for (ArcExtensionInfo* info in [work.extensions listExtensions]) {
            if ([info.name isEqualToString:@"Stock Profile Fixture"]) {
              found = info.enabled;
            }
          }
          HostExpect(found, @"Profile 1: unpacked extension loaded and enabled");
        }
        if (hidden) {
          ExpectSearchEngine(hidden, @"ecosia.org");
        }
        // PrefHashFilter revalidates with the encryptor after load.
        HostAfter(5, done);
      });
}
