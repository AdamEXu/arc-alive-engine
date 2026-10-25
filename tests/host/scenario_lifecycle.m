// Application lifecycle checks (spec handoff v2): browser context types,
// configuration effects and multiple browser windows.

#import "host.h"

HOST_SCENARIO(lifecycle) {
  ArcBrowserApplication* app = host.application;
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
                                                                    done();
                                                                  }];
                                                  }];
               }];
}
