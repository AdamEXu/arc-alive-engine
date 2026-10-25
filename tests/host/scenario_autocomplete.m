// Omnibox autocomplete through -[ArcBrowser autocomplete:...]
// (runtime-observations.md 7.5): results arrive asynchronously, possibly
// several times, the last one with the BOOL set.

#import "host.h"

static void RunQuery(ArcBrowser* browser, NSString* text, BOOL startFresh,
                     void (^done)(ArcAutocompleteResult* last, BOOL sawDone,
                                  BOOL wasAsync, NSUInteger calls)) {
  __block BOOL returned = NO;
  __block BOOL async = YES;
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
                                async = NO;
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
        done(last, satisfied, async, calls);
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
  // Integration report 001, finding 4: without a url-what-you-typed match the
  // app turns every typed URL into a search.
  RunQuery(browser, @"127.0.0.1:8765/index.html", YES,
           ^(ArcAutocompleteResult* result, BOOL sawDone, BOOL wasAsync,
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
                      ^(ArcAutocompleteResult* single, BOOL done3, BOOL async3,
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

HOST_SCENARIO(autocomplete) {
  ArcBrowser* browser = host.browser;
  RunQuery(browser, @"exam", YES,
           ^(ArcAutocompleteResult* result, BOOL sawDone, BOOL wasAsync,
             NSUInteger calls) {
             HostExpect(sawDone, @"\"exam\": a completion with done YES");
             HostExpect(wasAsync, @"\"exam\": completions are asynchronous");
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
             HostExpect(HasMatch(result,
                                 ^BOOL(ArcAutocompleteMatch* m) {
                                   return [m.destinationUrlSpec
                                              containsString:@"example.com"];
                                 }),
                        @"\"exam\": the visited example.com page (needs the visit recorded in History)");
             RunQuery(
                 browser, @"example.com", NO,
                 ^(ArcAutocompleteResult* second, BOOL done2, BOOL async2,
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
                   CheckTypedURL(browser, done);
                 });
           });
}
