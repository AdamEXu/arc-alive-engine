// Import entry points (arccore-interface.md, "Bookmarks and browser data
// import"; runtime-observations.md 11.5). With --arc-alive-import-root (run.sh
// creates the fixture with import_fixture.py) it also imports a synthetic
// Chrome profile and Safari library, exercises the Safari lock dialog and the
// restricted load access, and imports a Safari Passwords.csv; run.sh checks
// the stored passwords, autocomplete entries and cards after the run.

#import <Security/Security.h>

#import "host.h"

@class ImportRecorder;

@interface ImportRecorder : NSObject <ArcImportDelegate>
@property(nonatomic, strong) NSMutableArray<NSString*>* events;
@property(nonatomic, strong) NSMutableSet<NSString*>* sourcePaths;
@property(nonatomic, strong) NSMutableArray<NSError*>* categoryErrors;
@property(nonatomic, copy) NSString* lockTitle;
@property(nonatomic, copy) void (^onLock)(void (^reply)(BOOL));
@property(nonatomic, copy) void (^onEnd)(ImportRecorder* recorder, NSError* error);
@end

// The 1.170.0 shape: answers only the two-string lock dialog, so the engine
// must fall back to it. ArcImportDelegate marks both callbacks required,
// though no host release implements both.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
@implementation ImportRecorder

- (instancetype)init {
  if ((self = [super init])) {
    _events = [NSMutableArray array];
    _sourcePaths = [NSMutableSet set];
    _categoryErrors = [NSMutableArray array];
  }
  return self;
}

- (void)note:(NSString*)event source:(ArcImportSourceProfile*)source {
  [self.events addObject:event];
  [self.sourcePaths addObject:source.sourcePath ?: @"(nil)"];
}

- (void)didImportInitialize:(ArcImportSourceProfile*)source {
  [self note:@"init" source:source];
}

- (void)didImportStart:(ArcImportSourceProfile*)source {
  [self note:@"start" source:source];
}

- (void)didImportCategoryStart:(ArcImportSourceProfile*)source
                  withCategory:(NSInteger)category {
  [self note:[NSString stringWithFormat:@"s%ld", (long)category] source:source];
}

- (void)didImportCategoryEnd:(ArcImportSourceProfile*)source
                withCategory:(NSInteger)category
                   withError:(NSError*)error {
  [self note:[NSString stringWithFormat:@"e%ld", (long)category] source:source];
  if (error) {
    [self.categoryErrors addObject:error];
  }
}

- (void)didImportEnd:(ArcImportSourceProfile*)source withError:(NSError*)error {
  [self note:@"end" source:source];
  if (self.onEnd) {
    void (^onEnd)(ImportRecorder*, NSError*) = self.onEnd;
    self.onEnd = nil;
    onEnd(self, error);
  }
}

- (void)didImportLockDialogShow:(NSString*)title
                 withDialogBody:(NSString*)body
                     completion:(void (^)(BOOL))completion {
  [self.events addObject:@"lock"];
  self.lockTitle = title;
  if (self.onLock) {
    self.onLock(completion);
  } else {
    completion(NO);
  }
}

- (void)didImportSessionWindows:(NSArray*)windows {
  [self.events addObject:@"windows"];
}

@end
#pragma clang diagnostic pop

// Implements both lock dialog callbacks; the engine must prefer the 1.171.0
// one carrying an ArcImportLockDialogData.
@interface ImportRecorderNewLock : ImportRecorder
@property(nonatomic, strong) ArcImportLockDialogData* lockData;
@end

@implementation ImportRecorderNewLock

- (void)didImportLockDialogShow:(ArcImportLockDialogData*)data
                     completion:(void (^)(BOOL))completion {
  [self.events addObject:@"lock"];
  self.lockData = data;
  self.lockTitle = data.dialogTitle;
  if (self.onLock) {
    self.onLock(completion);
  } else {
    completion(NO);
  }
}

@end

static NSString* const kChromeSafeStorage = @"Chrome Safe Storage";

static NSDictionary* ImportKeychainQuery(NSString* prefix) {
  return @{
    (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
    (__bridge id)kSecAttrService :
        [prefix stringByAppendingString:kChromeSafeStorage],
    (__bridge id)kSecAttrAccount : @"Chrome",
  };
}

static BOOL TreeContainsTitle(ArcBookmarkTreeNode* node, NSString* title) {
  if ([node.title isEqualToString:title]) {
    return YES;
  }
  for (ArcBookmarkTreeNode* child in node.liveChildren) {
    if (TreeContainsTitle(child, title)) {
      return YES;
    }
  }
  return NO;
}

static void FindProfile(ArcBrowserApplication* app,
                        NSInteger sourceID,
                        void (^completion)(ArcImportSourceProfile*,
                                           NSInteger access,
                                           NSUInteger count)) {
  [app loadImportSourceProfiles:sourceID
                     completion:^(NSArray* profiles, NSInteger access,
                                  NSError* error) {
                       completion(profiles.firstObject, access, profiles.count);
                     }];
}

static void SearchHistory(ArcBrowserContext* context,
                          NSString* text,
                          void (^completion)(BOOL found)) {
  ArcHistoryQueryOptions* query = [[ArcHistoryQueryOptions alloc] init];
  query.searchText = text;
  query.maxResults = 10;
  [context.history searchHistory:query
                      completion:^(NSArray* items) {
                        BOOL found = NO;
                        for (ArcHistoryItem* item in items) {
                          found = found || [item.title isEqualToString:text];
                        }
                        completion(found);
                      }];
}

static void RunFixtureImports(HostDelegate* host,
                              NSString* root,
                              NSString* prefix,
                              dispatch_block_t done) {
  ArcBrowserApplication* app = host.application;
  ArcBrowserContext* context = host.context;
  NSFileManager* files = NSFileManager.defaultManager;
  NSString* safari = [root stringByAppendingPathComponent:@"Safari"];
  NSString* marker =
      [safari stringByAppendingPathComponent:@"arc-alive-safari-running"];
  NSString* password = [[NSString
      stringWithContentsOfFile:[root stringByAppendingPathComponent:
                                         @"keychain-password"]
                      encoding:NSUTF8StringEncoding
                         error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSMutableDictionary* item = [ImportKeychainQuery(prefix) mutableCopy];
  item[(__bridge id)kSecValueData] =
      [password dataUsingEncoding:NSUTF8StringEncoding];
  OSStatus added = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
  HostExpect(added == errSecSuccess, @"fixture Safe Storage item added (%d)",
             (int)added);
  dispatch_block_t finish = ^{
    SecItemDelete((__bridge CFDictionaryRef)ImportKeychainQuery(prefix));
    HostAfter(2.0, done);
  };

  [app availableImportSources:^(NSArray* sources) {
    NSMutableIndexSet* ids = [NSMutableIndexSet indexSet];
    BOOL typed = YES;
    for (ArcImportSource* source in sources) {
      [ids addIndex:source.sourceID];
      typed = typed && source.type == source.sourceID;
    }
    NSMutableIndexSet* expected = [NSMutableIndexSet indexSetWithIndex:2];
    [expected addIndex:4];
    HostExpect([ids isEqualToIndexSet:expected] && typed,
               @"availableImportSources: offers Chrome (2) and Safari (4) from "
               @"the fixture (%@)",
               ids);
    FindProfile(app, 2, ^(ArcImportSourceProfile* chrome, NSInteger access,
                          NSUInteger count) {
      NSString* chromePath =
          [root stringByAppendingPathComponent:@"Google/Chrome/Default"];
      HostExpect(count == 1 && access == 0 &&
                     [chrome.name isEqualToString:@"Google Chrome"] &&
                     [chrome.profileName isEqualToString:@"Person 1"] &&
                     [chrome.sourcePath isEqualToString:chromePath] &&
                     chrome.type == 2 && chrome.supportedCategories == 0x1CF,
                 @"loadImportSourceProfiles:2 -> Chrome profile, access 0 "
                 @"(%lu, %ld, %@, %@, %ld)",
                 (unsigned long)count, (long)access, chrome.profileName,
                 chrome.sourcePath, (long)chrome.supportedCategories);
      if (!chrome) {
        finish();
        return;
      }
      NSString* unpackedId = [NSString
          stringWithContentsOfFile:[root stringByAppendingPathComponent:
                                             @"unpacked-extension-id"]
                          encoding:NSUTF8StringEncoding
                             error:nil];
      ImportRecorder* chromeRecorder = [[ImportRecorder alloc] init];
      chromeRecorder.onEnd = ^(ImportRecorder* recorder, NSError* error) {
        NSArray* expectedEvents = @[
          @"init", @"start", @"s1", @"e1", @"s2", @"e2", @"s4", @"e4", @"s8",
          @"e8", @"s64", @"e64", @"s128", @"e128", @"s256", @"e256", @"end"
        ];
        HostExpect(error == nil && [recorder.events isEqual:expectedEvents] &&
                       recorder.categoryErrors.count == 0,
                   @"Chrome import: callbacks in order without errors (%@ %@)",
                   [recorder.events componentsJoinedByString:@" "],
                   recorder.categoryErrors.firstObject);
        HostExpect(recorder.sourcePaths.count == 1 &&
                       [recorder.sourcePaths containsObject:chromePath],
                   @"Chrome import: every callback has the same sourcePath");
        BOOL unpackedInstalled = NO;
        BOOL storeInstalled = NO;
        for (ArcExtensionInfo* info in [context.extensions listExtensions]) {
          unpackedInstalled |=
              [info.name isEqualToString:@"Import Unpacked Extension"];
          storeInstalled |= [info.name isEqualToString:@"Import Store Extension"];
        }
        HostExpect(!unpackedInstalled && !storeInstalled,
                   @"Chrome import 0x80: skips the unpacked source extension "
                   @"even when allowed, installs nothing outside the allow "
                   @"list (%d %d)",
                   unpackedInstalled, storeInstalled);
        SearchHistory(context, @"Imported Chrome Page", ^(BOOL found) {
          HostExpect(found, @"Chrome import: history visible to searchHistory:");
          [context getImportedBookmarksTree:^(ArcBookmarkTreeNode* tree) {
            HostExpect(TreeContainsTitle(tree, @"Import Work") &&
                           TreeContainsTitle(tree, @"Import Other"),
                       @"Chrome import: getImportedBookmarksTree: has the "
                       @"source bookmarks");
            NSURL* cookieURL =
                [NSURL URLWithString:@"https://import-cookie.example/"];
            [context getAllCookies:cookieURL
                        completion:^(NSArray* cookies) {
              ArcCookie* match = nil;
              for (ArcCookie* cookie in cookies) {
                if ([cookie.name isEqualToString:@"imported_cookie"]) {
                  match = cookie;
                }
              }
              HostExpect([match.value isEqualToString:@"chrome-cookie-value"] &&
                             match.secure,
                         @"Chrome import: cookie decrypted and set (%@)",
                         match.value);
              FindProfile(app, 4, ^(ArcImportSourceProfile* safariProfile,
                                    NSInteger safariAccess, NSUInteger n) {
                HostExpect(n == 1 && safariAccess == 0 &&
                               safariProfile.type == 4 &&
                               safariProfile.supportedCategories == 3,
                           @"loadImportSourceProfiles:4 -> Safari, access 0 "
                           @"(%lu, %ld, %ld)",
                           (unsigned long)n, (long)safariAccess,
                           (long)safariProfile.supportedCategories);
                ImportRecorderNewLock* safariImport =
                    [[ImportRecorderNewLock alloc] init];
                safariImport.onLock = ^(void (^reply)(BOOL)) {
                  [files removeItemAtPath:marker error:nil];
                  reply(YES);
                };
                safariImport.onEnd = ^(ImportRecorder* safariRecorder,
                                       NSError* safariError) {
                  NSArray* safariEvents = @[
                    @"init", @"lock", @"start", @"s1", @"e1", @"s2", @"e2",
                    @"end"
                  ];
                  HostExpect(safariError == nil &&
                                 [safariRecorder.events isEqual:safariEvents] &&
                                 [safariRecorder.lockTitle
                                     containsString:@"Safari"],
                             @"Safari import: lock dialog while Safari runs, "
                             @"then the import (%@)",
                             [safariRecorder.events
                                 componentsJoinedByString:@" "]);
                  HostExpect(safariImport.lockData.dialogBody.length > 0 &&
                                 safariImport.lockData.confirmButtonCaption.length > 0 &&
                                 [safariImport.lockData.dialogTitle
                                     containsString:@"Safari"],
                             @"Safari import: the 1.171.0 lock dialog wins "
                             @"and carries title, body and button caption");
                  SearchHistory(context, @"Imported Safari Page", ^(BOOL hit) {
                    HostExpect(hit, @"Safari import: history with the latest "
                                    @"visit title");
                    [context getImportedBookmarksTree:^(
                                 ArcBookmarkTreeNode* tree) {
                      HostExpect(TreeContainsTitle(tree, @"Safari Bar") &&
                                     TreeContainsTitle(tree, @"Safari Menu") &&
                                     !TreeContainsTitle(tree, @"Reading"),
                                 @"Safari import: bar and menu bookmarks, no "
                                 @"reading list");
                      [files createFileAtPath:marker contents:nil attributes:nil];
                      ImportRecorder* cancelImport = [[ImportRecorder alloc] init];
                      cancelImport.onLock = ^(void (^reply)(BOOL)) {
                        reply(NO);
                      };
                      cancelImport.onEnd = ^(ImportRecorder* cancel,
                                             NSError* cancelError) {
                        HostExpect(cancelError != nil &&
                                       [cancel.events isEqual:@[
                                         @"init", @"lock", @"end"
                                       ]],
                                   @"Safari import: declining the lock dialog "
                                   @"ends the import with an error (%@)",
                                   [cancel.events componentsJoinedByString:@" "]);
                        [files removeItemAtPath:marker error:nil];
                        NSArray* guarded = @[
                          [safari stringByAppendingPathComponent:
                                      @"Bookmarks.plist"],
                          [safari stringByAppendingPathComponent:@"History.db"]
                        ];
                        for (NSString* path in guarded) {
                          [files setAttributes:@{NSFilePosixPermissions : @0}
                                  ofItemAtPath:path
                                         error:nil];
                        }
                        FindProfile(app, 4, ^(ArcImportSourceProfile* none,
                                              NSInteger restricted,
                                              NSUInteger zero) {
                          HostExpect(zero == 0 && restricted == 1,
                                     @"loadImportSourceProfiles:4 without "
                                     @"access to Safari's data -> restricted "
                                     @"(1), empty (%ld, %lu)",
                                     (long)restricted, (unsigned long)zero);
                          for (NSString* path in guarded) {
                            [files setAttributes:@{
                              NSFilePosixPermissions : @0644
                            }
                                    ofItemAtPath:path
                                           error:nil];
                          }
                          [context importPasswords:[root
                                                       stringByAppendingPathComponent:
                                                           @"Passwords.csv"]];
                          finish();
                        });
                      };
                      NSError* cancelStartError = nil;
                      [context import:safariProfile
                                     withCategories:2
                              withAllowedExtensions:nil
                          withBookmarkImportTargets:nil
                                skipExistingCookies:NO
                                       withDelegate:cancelImport
                                              error:&cancelStartError];
                    }];
                  });
                };
                NSError* safariStartError = nil;
                BOOL started = [context import:safariProfile
                                     withCategories:0x7f
                              withAllowedExtensions:nil
                          withBookmarkImportTargets:nil
                                skipExistingCookies:NO
                                       withDelegate:safariImport
                                              error:&safariStartError];
                HostExpect(started, @"Safari import started (%@)",
                           safariStartError);
                if (!started) {
                  finish();
                }
              });
            }];
          }];
        });
      };
      [chrome availableExtensions:^(NSArray* extensions) {
        NSMutableDictionary<NSString*, ArcExtensionInfo*>* byName =
            [NSMutableDictionary dictionary];
        BOOL typed = YES;
        for (id info in extensions) {
          typed = typed && [info isKindOfClass:[ArcExtensionInfo class]];
          if (typed) {
            byName[[(ArcExtensionInfo*)info name]] = info;
          }
        }
        ArcExtensionInfo* store = byName[@"Import Store Extension"];
        ArcExtensionInfo* unpacked = byName[@"Import Unpacked Extension"];
        HostExpect(typed && extensions.count == 2 && store.fromWebstore &&
                       [store.id isEqualToString:
                                     @"abcdefghijklmnopabcdefghijklmnop"] &&
                       [store.version isEqualToString:@"2.0"] &&
                       unpacked && !unpacked.fromWebstore,
                   @"availableExtensions: lists the Web Store and unpacked "
                   @"source extensions as ArcExtensionInfo, no component or "
                   @"default ones (%@)",
                   [byName.allKeys componentsJoinedByString:@", "]);
        NSError* startError = nil;
        BOOL started = [context import:chrome
                             withCategories:0x1CF
                      withAllowedExtensions:@[ unpackedId ?: @"" ]
                  withBookmarkImportTargets:nil
                        skipExistingCookies:YES
                               withDelegate:chromeRecorder
                                      error:&startError];
        HostExpect(started, @"Chrome import started (%@)", startError);
        if (!started) {
          finish();
        }
      }];
    });
  }];
}

HOST_SCENARIO(import) {
  ArcBrowserApplication* app = host.application;
  ArcBrowserContext* context = host.context;
  NSString* root = HostOption(@"arc-alive-import-root", nil);
  NSString* prefix = HostOption(@"arc-alive-import-keychain-prefix", @"");
  __block int pending = 4;
  __block BOOL onStack = YES;
  void (^finished)(void) = ^{
    if (--pending == 0) {
      [app endImportSequence];
      if (root) {
        RunFixtureImports(host, root, prefix, done);
      } else {
        done();
      }
    }
  };
  [app beginImportSequence];
  [app availableImportSources:^(NSArray* sources) {
    BOOL typed = YES;
    BOOL inRange = YES;
    for (id source in sources) {
      typed = typed && [source isKindOfClass:[ArcImportSource class]];
      NSInteger sourceID = [(ArcImportSource*)source sourceID];
      inRange = inRange && sourceID >= 2 && sourceID <= 12;
    }
    HostExpect(!onStack && [sources isKindOfClass:[NSArray class]] && typed &&
                   inRange,
               @"availableImportSources: delivers ArcImportSource objects with "
               @"Arc source ids 2 to 12 (%lu)",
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
