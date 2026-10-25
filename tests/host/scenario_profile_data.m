// Profile data (runtime-observations.md 10.11, 10.13, 10.15): content settings
// with Arc's ArcContentSettingsType numbering, permissions, cookie sameSite and
// expiry encoding, search engine URL form and status, and localStorage access
// against the loaded page's origin.

#import "host.h"

typedef void (^ProfileDataStep)(dispatch_block_t next);

static void RunProfileDataSteps(NSArray<ProfileDataStep>* steps,
                                NSUInteger index,
                                dispatch_block_t done) {
  if (index >= steps.count) {
    done();
    return;
  }
  steps[index](^{
    RunProfileDataSteps(steps, index + 1, done);
  });
}

static id JSONValue(NSString* json) {
  NSData* data = [json dataUsingEncoding:NSUTF8StringEncoding];
  return data ? [NSJSONSerialization JSONObjectWithData:data
                                                options:NSJSONReadingFragmentsAllowed
                                                  error:nil]
              : nil;
}

static ArcSiteSettingInfo* SettingFor(ArcBrowserContext* context, NSURL* origin,
                                      NSUInteger type) {
  id info = [context getContentSettingForOrigin:origin withContentSettingType:type];
  return [info isKindOfClass:[ArcSiteSettingInfo class]] ? info : nil;
}

static void CheckContentSettings(HostDelegate* host, dispatch_block_t next) {
  ArcBrowserContext* context = host.context;
  NSURL* origin = [NSURL URLWithString:@"https://settings.arc-alive.test/"];

  BOOL inRange = YES;
  for (NSUInteger type = 0; type <= 36; ++type) {
    ArcSiteSettingInfo* info = SettingFor(context, origin, type);
    inRange = inRange && info && info.contentSettingsType == type &&
              info.siteSetting == 0;
  }
  HostExpect(inRange, @"types 0-36 each report their own type and no rule");
  HostExpect([context getContentSettingForOrigin:origin withContentSettingType:37] == nil,
             @"type 37 is outside ArcContentSettingsType");

  NSArray* types = @[ @6, @9, @29 ];
  [context setContentSettingsForOrigin:origin withContentSettingTypes:types withSiteSetting:2];
  BOOL blocked = YES;
  for (NSNumber* type in types) {
    ArcSiteSettingInfo* info = SettingFor(context, origin, type.unsignedIntegerValue);
    HostLog(@"type %@ -> contentSettingsType %lu siteSetting %lu permissionType %ld", type,
            (unsigned long)info.contentSettingsType, (unsigned long)info.siteSetting,
            (long)info.permissionType);
    blocked = blocked && info.contentSettingsType == type.unsignedIntegerValue &&
              info.siteSetting == 2;
  }
  HostExpect(blocked, @"notifications (6), popups (9), auto-PiP (29) block -> siteSetting 2");
  HostExpect(SettingFor(context, origin, 7).siteSetting == 0 &&
                 SettingFor(context, origin, 8).siteSetting == 0,
             @"JavaScript (7) and images (8) untouched");

  NSArray* changed = [context getChangedContentSettingsForOrigin:origin];
  NSMutableSet<NSNumber*>* changedTypes = [NSMutableSet set];
  BOOL changedInRange = [changed isKindOfClass:[NSArray class]];
  for (ArcSiteSettingInfo* info in changed) {
    changedInRange = changedInRange && [info isKindOfClass:[ArcSiteSettingInfo class]] &&
                     info.contentSettingsType <= 36 && info.siteSetting >= 1 &&
                     info.siteSetting <= 3;
    [changedTypes addObject:@(info.contentSettingsType)];
  }
  HostExpect(changedInRange && [changedTypes isEqualToSet:[NSSet setWithArray:types]],
             @"getChangedContentSettingsForOrigin: lists exactly 6, 9, 29 (%@)",
             [changedTypes.allObjects componentsJoinedByString:@","]);

  [context setContentSettingsForOrigin:origin withContentSettingTypes:@[ @9 ] withSiteSetting:1];
  HostExpect(SettingFor(context, origin, 9).siteSetting == 1, @"popups allow -> siteSetting 1");
  [context setContentSettingsForOrigin:origin withContentSettingTypes:types withSiteSetting:0];
  HostExpect([[context getChangedContentSettingsForOrigin:origin] count] == 0,
             @"siteSetting 0 removes the rules");
  [context setContentSettingsForOrigin:origin withContentSettingTypes:@[ @9 ] withSiteSetting:7];
  HostExpect(SettingFor(context, origin, 9).siteSetting == 0,
             @"out-of-range siteSetting is ignored");

  [context setContentSettingsForOrigin:origin withContentSettingTypes:@[ @1 ] withSiteSetting:2];
  NSArray<ArcSiteSettingInfo*>* location = [context getChangedContentSettingsForOrigin:origin];
  HostExpect(location.count == 1 && location.firstObject.contentSettingsType == 0 &&
                 SettingFor(context, origin, 0).siteSetting == 2 &&
                 SettingFor(context, origin, 1).siteSetting == 2,
             @"type 1 aliases geolocation, listed once as 0 (%lu entries)",
             (unsigned long)location.count);
  [context setContentSettingsForOrigin:origin withContentSettingTypes:@[ @0 ] withSiteSetting:0];

  [context setPermissionsForOrigin:origin withPermissionTypes:@[ @16 ] withSiteSetting:1];
  HostExpect(SettingFor(context, origin, 6).siteSetting == 1,
             @"setPermissionsForOrigin: request type 16 (notifications) -> content type 6");
  [context setPermissionsForOrigin:origin withPermissionTypes:@[ @16 ] withSiteSetting:0];
  HostExpect(SettingFor(context, origin, 6).siteSetting == 0, @"permission rule removed");
  next();
}

static ArcCookie* MakeCookie(NSString* name, NSInteger sameSite, BOOL secure,
                             double expiration) {
  ArcCookie* cookie = [[ArcCookie alloc] init];
  cookie.name = name;
  cookie.value = @"v";
  cookie.domain = @"cookies.arc-alive.test";
  cookie.path = @"/";
  cookie.secure = secure;
  cookie.sameSite = sameSite;
  cookie.expirationDate = expiration;
  return cookie;
}

static void CheckCookies(HostDelegate* host, dispatch_block_t next) {
  NSURL* url = [NSURL URLWithString:@"https://cookies.arc-alive.test/"];
  double expiry = floor([[NSDate dateWithTimeIntervalSinceNow:86400] timeIntervalSince1970]);
  NSDictionary<NSString*, NSNumber*>* expected = @{
    @"unspecified" : @0,
    @"none" : @1,
    @"lax" : @2,
    @"strict" : @3,
    @"outOfRange" : @0,
  };
  [host.browser setCookie:url withCookie:MakeCookie(@"unspecified", 0, YES, expiry)];
  [host.browser setCookie:url withCookie:MakeCookie(@"none", 1, YES, expiry)];
  [host.browser setCookie:url withCookie:MakeCookie(@"lax", 2, YES, expiry)];
  [host.browser setCookie:url withCookie:MakeCookie(@"strict", 3, YES, 0)];
  [host.browser setCookie:url withCookie:MakeCookie(@"outOfRange", 9, YES, expiry)];
  HostAfter(0.5, ^{
    [host.context getAllCookies:url completion:^(NSArray* cookies) {
      NSMutableDictionary<NSString*, ArcCookie*>* byName = [NSMutableDictionary dictionary];
      for (ArcCookie* cookie in cookies) {
        if ([cookie isKindOfClass:[ArcCookie class]]) {
          byName[cookie.name] = cookie;
        }
      }
      for (NSString* name in expected) {
        ArcCookie* cookie = byName[name];
        HostExpect(cookie && cookie.sameSite == expected[name].integerValue,
                   @"cookie %@ sameSite %ld (expected %@)", name, (long)cookie.sameSite,
                   expected[name]);
      }
      HostExpect(fabs(byName[@"lax"].expirationDate - expiry) < 1 && !byName[@"lax"].session,
                 @"expirationDate is seconds since 1970 (%f vs %f)",
                 byName[@"lax"].expirationDate, expiry);
      HostExpect(byName[@"strict"].expirationDate == 0 && byName[@"strict"].session,
                 @"session cookie reports expirationDate 0");
      for (NSString* name in expected) {
        [host.browser removeCookie:url withName:name];
      }
      next();
    }];
  });
}

static void CheckSearchEngines(HostDelegate* host, dispatch_block_t next) {
  ArcBrowserContextPreferences* preferences = host.context.preferences;
  HostWaitUntil(10, ^{
    return (BOOL)([preferences getSearchEngines].count > 0);
  }, ^(BOOL loaded) {
    HostExpect(loaded, @"search engines loaded");
    ArcSearchEngine* engine = [[ArcSearchEngine alloc] init:@"arc-alive search"
                                                    keyword:@"arcalive.test"
                                                        url:@"https://search.arc-alive.test/find?q=%s&src=arc"
                                                 faviconUrl:nil];
    NSError* error = nil;
    BOOL added = [preferences addSearchEngine:engine error:&error];
    HostExpect(added, @"addSearchEngine: with %%s (%@)", error);
    ArcSearchEngine* stored = nil;
    BOOL prepopulatedStatusOK = YES;
    for (ArcSearchEngine* candidate in [preferences getSearchEngines]) {
      if ([candidate.keyword isEqualToString:@"arcalive.test"]) {
        stored = candidate;
      }
      if (candidate.isPrepopulated) {
        prepopulatedStatusOK = prepopulatedStatusOK && candidate.status >= 0 &&
                               candidate.status <= 2;
      }
    }
    HostExpect(stored.status == 1 && !stored.isPrepopulated,
               @"app-added engine reports status 1 (%ld)", (long)stored.status);
    HostExpect([stored.url isEqualToString:
                               @"https://search.arc-alive.test/find?q=%7BsearchTerms%7D&src=arc"],
               @"returned URL has %%7BsearchTerms%%7D (%@)", stored.url);
    HostExpect(prepopulatedStatusOK, @"prepopulated engines report status 0-2");
    ArcSearchEngine* defaultEngine = [preferences getDefaultSearchEngine];
    HostLog(@"default engine %@ status %ld prepopulated %d: %@", defaultEngine.keyword,
            (long)defaultEngine.status, defaultEngine.isPrepopulated, defaultEngine.url);
    HostExpect([defaultEngine.url containsString:@"%7BsearchTerms%7D"] &&
                   ![defaultEngine.url containsString:@"{"],
               @"default engine URL is expanded except the search terms");
    HostExpect([preferences removeSearchEngine:stored error:nil], @"removeSearchEngine:");
    next();
  });
}

// A C function, so that clang's retain-cycle heuristic for set* selectors does
// not see the receiver captured by the nested blocks.
static void SetLocalStorage(ArcBrowserContext* context, NSURL* origin, NSString* key,
                            NSString* value, void (^completion)(BOOL)) {
  [context setLocalStorage:origin key:key value:value completion:completion];
}

static void CheckLocalStorage(HostDelegate* host, dispatch_block_t next) {
  ArcWebContents* contents = host.webContents;
  NSURL* origin = contents.url;
  NSString* value = @"arc-alive café €";
  SetLocalStorage(host.context, origin, @"arcAliveKey", value, ^(BOOL ok) {
    HostExpect(ok, @"setLocalStorage:key:value:completion: YES for %@", origin);
    [contents executeJavascript:@"localStorage.getItem('arcAliveKey')"
                         reason:@"test"
                     completion:^(NSString* result, BOOL success) {
      HostExpect(success && [JSONValue(result) isEqual:value],
                 @"page sees the value set through the API (%@)", result);
      [contents executeJavascript:@"localStorage.setItem('pageKey', 'from page'); 1"
                           reason:@"test"
                       completion:^(NSString* r, BOOL s) {
        HostAfter(0.5, ^{
          [host.context getLocalStorage:origin.absoluteString key:@"pageKey"
                        completion:^(NSString* pageValue) {
            HostExpect([pageValue isEqualToString:@"from page"],
                       @"getLocalStorage: reads a value the page set (%@)", pageValue);
            [host.context getLocalStorage:origin key:@"arcAliveMissing"
                          completion:^(NSString* missing) {
              HostExpect(missing == nil, @"missing key -> nil");
              SetLocalStorage(host.context, origin, @"arcAliveKey", nil, ^(BOOL removed) {
                [host.context getLocalStorage:origin key:@"arcAliveKey"
                              completion:^(NSString* gone) {
                  HostExpect(removed && gone == nil, @"nil value removes the key");
                  next();
                }];
              });
            }];
          }];
        });
      }];
    }];
  });
}

HOST_SCENARIO(profile_data) {
  NSArray<ProfileDataStep>* steps = @[
    ^(dispatch_block_t next) {
      CheckContentSettings(host, next);
    },
    ^(dispatch_block_t next) {
      CheckCookies(host, next);
    },
    ^(dispatch_block_t next) {
      CheckSearchEngines(host, next);
    },
    ^(dispatch_block_t next) {
      CheckLocalStorage(host, next);
    },
  ];
  RunProfileDataSteps(steps, 0, done);
}
