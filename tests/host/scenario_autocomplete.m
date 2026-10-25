// Omnibox autocomplete through -[ArcBrowser autocomplete:...]
// (runtime-observations.md 7.5, 10.18): the first result arrives before the
// method returns, later ones asynchronously, the last one with done YES; a
// superseded query gets no further calls.

#import "host.h"

static void RunQuery(ArcBrowser* browser, NSString* text, BOOL startFresh,
                     void (^done)(ArcAutocompleteResult* last, BOOL sawDone,
                                  NSUInteger syncCalls, NSUInteger calls)) {
  __block BOOL returned = NO;
  __block NSUInteger syncCalls = 0;
  __block BOOL finished = NO;
  __block NSUInteger calls = 0;
  __block ArcAutocompleteResult* last = nil;
  NSError* error = nil;
  BOOL started = [browser autocomplete:text
                        cursorPosition:(int)text.length
             preventInlineAutocomplete:NO
                            startFresh:startFresh
                               keyword:@""
                                 error:&error
                            completion:^(ArcAutocompleteResult* result,
                                         BOOL isDone) {
                              if (!returned) {
                                syncCalls++;
                              }
                              calls++;
                              last = result;
                              if (isDone) {
                                finished = YES;
                              }
                            }];
  returned = YES;
  HostExpect(started && !error, @"autocomplete:%@ returns YES", text);
  HostWaitUntil(
      10, ^BOOL {
        return finished;
      },
      ^(BOOL satisfied) {
        done(last, satisfied, syncCalls, calls);
      });
}

static BOOL HasMatch(ArcAutocompleteResult* result,
                     BOOL (^test)(ArcAutocompleteMatch*)) {
  for (ArcAutocompleteMatch* match in result.combinedMatches) {
    if (test(match)) {
      return YES;
    }
  }
  return NO;
}

static void CheckTypedURL(ArcBrowser* browser, dispatch_block_t done) {
  // Integration report 002, finding 3: Return acts on the result the app
  // holds, so the synchronous first result must already have the typed URL
  // as its default match.
  __block ArcAutocompleteMatch* syncFirst = nil;
  __block BOOL returned = NO;
  [browser autocomplete:@"example.org/typed"
             cursorPosition:17
      preventInlineAutocomplete:NO
                 startFresh:YES
                    keyword:@""
                      error:nil
                 completion:^(ArcAutocompleteResult* result, BOOL isDone) {
                   if (!returned) {
                     syncFirst = result.combinedMatches.firstObject;
                   }
                 }];
  returned = YES;
  HostLog(@"synchronous first match: %@ %d %@ transition %@", syncFirst.matchType,
          syncFirst.relevance, syncFirst.destinationUrlSpec, syncFirst.transition);
  HostExpect([syncFirst.matchType isEqualToString:@"url-what-you-typed"] &&
                 [syncFirst.destinationUrlSpec
                     isEqualToString:@"http://example.org/typed"] &&
                 syncFirst.allowedToBeDefaultMatch &&
                 [syncFirst.transition isEqualToString:@"typed"],
             @"typed URL: the synchronous result's default match is "
             @"url-what-you-typed, allowed as default, transition typed");
  // Integration report 001, finding 4: without a url-what-you-typed match the
  // app turns every typed URL into a search.
  RunQuery(browser, @"127.0.0.1:8765/index.html", YES,
           ^(ArcAutocompleteResult* result, BOOL sawDone, NSUInteger syncCalls,
             NSUInteger calls) {
             ArcAutocompleteMatch* first = result.combinedMatches.firstObject;
             HostLog(@"typed URL: first %@ %d %@ -> %@", first.matchType,
                     first.relevance, first.contents, first.destinationUrlSpec);
             HostExpect([first.matchType isEqualToString:@"url-what-you-typed"] &&
                            [first.destinationUrlSpec
                                isEqualToString:@"http://127.0.0.1:8765/index.html"] &&
                            [first.contents
                                isEqualToString:@"127.0.0.1:8765/index.html"] &&
                            !first.isFromPrevious,
                        @"typed host:port/path: first match is url-what-you-typed "
                        @"to http://127.0.0.1:8765/index.html");
             HostExpect(HasMatch(result,
                                 ^BOOL(ArcAutocompleteMatch* m) {
                                   return [m.matchType
                                              isEqualToString:@"search-what-you-typed"] &&
                                          m.relevance < first.relevance;
                                 }),
                        @"typed host:port/path: a lower search-what-you-typed");
             BOOL stringData = YES;
             for (ArcAutocompleteMatch* match in result.combinedMatches) {
               for (id item in match.additionalData) {
                 ArcAutocompleteMatchAdditionalData* data = item;
                 stringData &=
                     [item isKindOfClass:[ArcAutocompleteMatchAdditionalData class]] &&
                     [data.key isKindOfClass:[NSString class]] &&
                     [data.value isKindOfClass:[NSString class]];
               }
             }
             HostExpect(stringData, @"additionalData items have NSString key/value");
             RunQuery(browser, @"e", YES,
                      ^(ArcAutocompleteResult* single, BOOL done3, NSUInteger sync3,
                        NSUInteger calls3) {
                        ArcAutocompleteMatch* top = single.combinedMatches.firstObject;
                        HostLog(@"\"e\": first %@ %d", top.matchType, top.relevance);
                        HostExpect(HasMatch(single,
                                            ^BOOL(ArcAutocompleteMatch* m) {
                                              return [m.matchType
                                                  isEqualToString:@"search-what-you-typed"];
                                            }),
                                   @"single character: a search-what-you-typed match");
                        done();
                      });
           });
}

static void CheckSuperseded(ArcBrowser* browser, dispatch_block_t done) {
  __block BOOL returned = NO;
  __block NSUInteger syncCalls = 0;
  __block NSUInteger lateCalls = 0;
  NSError* error = nil;
  [browser autocomplete:@"exa"
             cursorPosition:3
      preventInlineAutocomplete:NO
                 startFresh:YES
                    keyword:@""
                      error:&error
                 completion:^(ArcAutocompleteResult* result, BOOL isDone) {
                   if (returned) {
                     lateCalls++;
                   } else {
                     syncCalls++;
                   }
                 }];
  returned = YES;
  RunQuery(browser, @"exam", NO,
           ^(ArcAutocompleteResult* last, BOOL sawDone, NSUInteger sync,
             NSUInteger calls) {
             HostExpect(syncCalls == 1 && sync == 1,
                        @"superseded and superseding queries: one synchronous "
                        @"call each (%lu, %lu)",
                        (unsigned long)syncCalls, (unsigned long)sync);
             HostExpect(lateCalls == 0 && sawDone,
                        @"superseded query: no calls after the next query "
                        @"started (got %lu)",
                        (unsigned long)lateCalls);
             done();
           });
}

static BOOL HasExampleVisit(ArcAutocompleteResult* result) {
  return HasMatch(result, ^BOOL(ArcAutocompleteMatch* m) {
    return [m.destinationUrlSpec containsString:@"example.com"];
  });
}

typedef void (^QueryDone)(ArcAutocompleteResult*, BOOL, NSUInteger, NSUInteger);

static void QueryUntilVisited(ArcBrowser* browser, NSUInteger attemptsLeft,
                              QueryDone done) {
  RunQuery(browser, @"exam", YES,
           ^(ArcAutocompleteResult* result, BOOL sawDone, NSUInteger syncCalls,
             NSUInteger calls) {
             if (!HasExampleVisit(result) && attemptsLeft > 1) {
               HostAfter(1.0, ^{
                 QueryUntilVisited(browser, attemptsLeft - 1, done);
               });
               return;
             }
             done(result, sawDone, syncCalls, calls);
           });
}

// History may have been cleared by an earlier group, and visits reach the
// providers asynchronously: visit example.com here and query until it shows.
static void QueryAfterOwnVisit(HostDelegate* host, QueryDone done) {
  ArcWebContents* tab =
      [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [tab.navigationController
                 load:[NSURL URLWithString:@"https://example.com/?ef-autocomplete"]
      initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return tab.url != nil && !tab.isLoading;
      },
      ^(BOOL loaded) {
        HostExpect(loaded, @"autocomplete: own example.com visit loaded");
        QueryUntilVisited(host.browser, 10,
                          ^(ArcAutocompleteResult* result, BOOL sawDone,
                            NSUInteger syncCalls, NSUInteger calls) {
                            [tab close];
                            done(result, sawDone, syncCalls, calls);
                          });
      });
}

HOST_SCENARIO(autocomplete) {
  ArcBrowser* browser = host.browser;
  QueryAfterOwnVisit(
           host, ^(ArcAutocompleteResult* result, BOOL sawDone, NSUInteger syncCalls,
             NSUInteger calls) {
             HostExpect(sawDone, @"\"exam\": a completion with done YES");
             HostExpect(syncCalls == 1,
                        @"\"exam\": exactly one completion before the method "
                        @"returned (got %lu)",
                        (unsigned long)syncCalls);
             HostLog(@"\"exam\": %lu completion(s), %lu combined match(es)",
                     (unsigned long)calls,
                     (unsigned long)result.combinedMatches.count);
             BOOL typed = YES;
             for (id match in result.combinedMatches) {
               typed &= [match isKindOfClass:[ArcAutocompleteMatch class]];
             }
             HostExpect(result.combinedMatches.count > 0 && typed,
                        @"\"exam\": combinedMatches are ArcAutocompleteMatch");
             for (ArcAutocompleteMatch* match in result.combinedMatches) {
               HostLog(@"  %@ %d %@ -> %@", match.matchType, match.relevance,
                       match.contents, match.destinationUrlSpec);
             }
             HostExpect(HasMatch(result,
                                 ^BOOL(ArcAutocompleteMatch* m) {
                                   return [m.matchType hasPrefix:@"search"];
                                 }),
                        @"\"exam\": a search match");
             HostExpect(result.perProviderMatches.count > 0,
                        @"\"exam\": perProviderMatches has providers");
             HostExpect(HasExampleVisit(result),
                        @"\"exam\": the visited example.com page (needs the visit recorded in History)");
             RunQuery(
                 browser, @"example.com", NO,
                 ^(ArcAutocompleteResult* second, BOOL done2, NSUInteger sync2,
                   NSUInteger calls2) {
                   HostExpect(done2, @"\"example.com\": done");
                   HostExpect(
                       HasMatch(second,
                                ^BOOL(ArcAutocompleteMatch* m) {
                                  return [m.destinationUrlSpec
                                      hasPrefix:@"https://example.com"] ||
                                         [m.destinationUrlSpec
                                             hasPrefix:@"http://example.com"];
                                }),
                       @"\"example.com\": a URL match for example.com");
                   ArcAutocompleteMatch* first =
                       second.combinedMatches.firstObject;
                   [browser deleteAutocompleteMatch:first];
                   HostExpect(YES, @"deleteAutocompleteMatch: returns");
                   CheckSuperseded(browser, ^{
                     CheckTypedURL(browser, done);
                   });
                 });
           });
}
