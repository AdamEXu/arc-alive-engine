// Import entry points (arccore-interface.md, "Bookmarks and browser data
// import"): every completion arrives asynchronously with arrays of the
// documented classes, and nothing has been imported yet.

#import "host.h"

HOST_SCENARIO(import) {
  ArcBrowserApplication* app = host.application;
  ArcBrowserContext* context = host.context;
  __block int pending = 4;
  __block BOOL onStack = YES;
  void (^finished)(void) = ^{
    if (--pending == 0) {
      [app endImportSequence];
      done();
    }
  };
  [app beginImportSequence];
  [app availableImportSources:^(NSArray* sources) {
    BOOL typed = YES;
    for (id source in sources) {
      typed = typed && [source isKindOfClass:[ArcImportSource class]];
    }
    HostExpect(!onStack && [sources isKindOfClass:[NSArray class]] && typed,
               @"availableImportSources: delivers ArcImportSource objects (%lu)",
               (unsigned long)sources.count);
    finished();
  }];
  [app availableImportSourceProfiles:^(NSArray* profiles) {
    BOOL typed = YES;
    for (id profile in profiles) {
      typed = typed && [profile isKindOfClass:[ArcImportSourceProfile class]];
    }
    HostExpect(!onStack && [profiles isKindOfClass:[NSArray class]] && typed,
               @"availableImportSourceProfiles: delivers ArcImportSourceProfile "
               @"objects (%lu)",
               (unsigned long)profiles.count);
    ArcImportSourceProfile* first = profiles.firstObject;
    if (!first) {
      finished();
      return;
    }
    [first availableExtensions:^(NSArray* extensions) {
      HostExpect([extensions isKindOfClass:[NSArray class]],
                 @"availableExtensions: delivers an array");
      finished();
    }];
  }];
  [app loadImportSourceProfiles:-2
                     completion:^(NSArray* profiles, NSInteger access,
                                  NSError* error) {
                       HostExpect(!onStack && profiles.count == 0,
                                  @"loadImportSourceProfiles: for an unknown "
                                  @"source is empty");
                       finished();
                     }];
  [context getImportedBookmarksTree:^(ArcBookmarkTreeNode* tree) {
    HostExpect(!onStack && tree == nil,
               @"getImportedBookmarksTree: is nil before any import");
    finished();
  }];
  NSError* error = nil;
  HostExpect(![context import:nil
                  withCategories:2
           withAllowedExtensions:nil
       withBookmarkImportTargets:nil
             skipExistingCookies:NO
                    withDelegate:nil
                           error:&error] &&
                 error != nil,
             @"import: without a source profile fails with an error");
  onStack = NO;
}
