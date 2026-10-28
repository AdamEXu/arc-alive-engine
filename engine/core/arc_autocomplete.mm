#import "arc/core/arc_autocomplete.h"

#include <memory>
#include <string>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "arc/core/arc_url_alias.h"
#include "base/auto_reset.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_observation.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "chrome/browser/autocomplete/chrome_autocomplete_provider_client.h"
#include "chrome/browser/autocomplete/chrome_autocomplete_scheme_classifier.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_observer.h"
#include "components/omnibox/browser/autocomplete_classifier.h"
#include "components/omnibox/browser/autocomplete_controller.h"
#include "components/omnibox/browser/autocomplete_controller_config.h"
#include "components/omnibox/browser/autocomplete_input.h"
#include "components/omnibox/browser/autocomplete_match.h"
#include "components/omnibox/browser/autocomplete_provider.h"
#include "components/omnibox/browser/autocomplete_result.h"
#include "content/public/common/url_constants.h"
#include "net/base/apple/url_conversions.h"
#include "third_party/metrics_proto/omnibox_event.pb.h"
#include "ui/base/page_transition_types.h"

@interface ArcAutocompleteMatch ()
- (instancetype)initArcWithMatch:(const AutocompleteMatch&)match;
- (const AutocompleteMatch*)arc_match;
@end

@interface ArcAutocompleteMatchAdditionalData ()
- (instancetype)initArcWithKey:(NSString*)key value:(NSString*)value;
@end

@interface ArcAutocompleteResult ()
- (instancetype)initArcWithCombined:(NSArray*)combined
                        perProvider:(NSDictionary*)perProvider;
@end

@interface ArcBrowserContextAutocomplete ()
- (instancetype)initArcWithProfile:(Profile*)profile providers:(int)providers;
@end

namespace {

// Builtin pages are offered as arc:// (spec-questions.md Q140).
class EngineAutocompleteProviderClient
    : public ChromeAutocompleteProviderClient {
 public:
  using ChromeAutocompleteProviderClient::ChromeAutocompleteProviderClient;

  std::string GetEmbedderRepresentationOfAboutScheme() const override {
    return arc::kArcAliasScheme;
  }

  std::vector<std::u16string> GetBuiltinsToProvideAsUserTypes() override {
    std::vector<std::u16string> builtins =
        ChromeAutocompleteProviderClient::GetBuiltinsToProvideAsUserTypes();
    const std::u16string chrome_prefix =
        base::ASCIIToUTF16(std::string(content::kChromeUIScheme) + "://");
    const std::u16string alias_prefix =
        base::ASCIIToUTF16(std::string(arc::kArcAliasScheme) + "://");
    for (std::u16string& url : builtins) {
      if (base::StartsWith(url, chrome_prefix)) {
        url.replace(0, chrome_prefix.size(), alias_prefix);
      }
    }
    return builtins;
  }
};

ArcAutocompleteResult* ConvertResult(AutocompleteController* controller) {
  NSMutableArray<ArcAutocompleteMatch*>* combined = [NSMutableArray array];
  for (const AutocompleteMatch& match : controller->result()) {
    [combined addObject:[[ArcAutocompleteMatch alloc] initArcWithMatch:match]];
  }
  NSMutableDictionary<NSString*, NSArray*>* perProvider =
      [NSMutableDictionary dictionary];
  for (const auto& provider : controller->providers()) {
    if (provider->matches().empty()) {
      continue;
    }
    NSMutableArray<ArcAutocompleteMatch*>* matches = [NSMutableArray array];
    for (const AutocompleteMatch& match : provider->matches()) {
      [matches addObject:[[ArcAutocompleteMatch alloc] initArcWithMatch:match]];
    }
    perProvider[@(provider->GetName())] = matches;
  }
  return [[ArcAutocompleteResult alloc] initArcWithCombined:combined
                                                perProvider:perProvider];
}

// One controller per ArcBrowser, kept across keystrokes so that providers can
// reuse their previous results unless the app starts afresh.
class AutocompleteSession : public AutocompleteController::Observer,
                            public ProfileObserver {
 public:
  AutocompleteSession(Profile* profile, int providers) : profile_(profile) {
    AutocompleteControllerConfig config{.provider_types = providers};
    controller_ = std::make_unique<AutocompleteController>(
        std::make_unique<EngineAutocompleteProviderClient>(profile), config);
    controller_->AddObserver(this);
    profile_observation_.Observe(profile);
  }
  AutocompleteSession(const AutocompleteSession&) = delete;
  AutocompleteSession& operator=(const AutocompleteSession&) = delete;
  ~AutocompleteSession() override { Reset(); }

  Profile* profile() const { return profile_; }
  AutocompleteController* controller() const { return controller_.get(); }

  void Start(NSString* text,
             int cursor_position,
             BOOL prevent_inline,
             BOOL start_fresh,
             NSString* keyword,
             void (^completion)(ArcAutocompleteResult*, BOOL)) {
    if (!controller_) {
      return;
    }
    if (start_fresh) {
      controller_->Stop(AutocompleteStopReason::kClobbered);
    }
    std::u16string input_text = base::SysNSStringToUTF16(text ?: @"");
    size_t cursor = cursor_position < 0
                        ? std::u16string::npos
                        : static_cast<size_t>(cursor_position);
    bool keyword_mode = keyword.length > 0;
    if (keyword_mode) {
      std::u16string prefix = base::SysNSStringToUTF16(keyword) + u" ";
      input_text = prefix + input_text;
      if (cursor != std::u16string::npos) {
        cursor += prefix.size();
      }
    }
    if (cursor != std::u16string::npos && cursor > input_text.size()) {
      cursor = input_text.size();
    }
    AutocompleteInput input(input_text, cursor,
                            metrics::OmniboxEventProto::OTHER,
                            ChromeAutocompleteSchemeClassifier(profile_));
    input.set_prevent_inline_autocomplete(prevent_inline);
    if (keyword_mode) {
      input.set_in_keyword_mode(true);
      input.set_allow_exact_keyword_match(true);
    }
    completion_ = [completion copy];
    ++generation_;
    {
      base::AutoReset<bool> starting(&starting_, true);
      controller_->Start(input);
    }
    // runtime-observations.md 10.18: the first result is delivered before
    // autocomplete:... returns; later updates arrive asynchronously.
    DeliverSynchronously();
  }

  void DeleteMatch(const AutocompleteMatch& match) {
    if (controller_ && controller_->done() && match.SupportsDeletion()) {
      controller_->DeleteMatch(match);
    }
  }

  // AutocompleteController::Observer:
  void OnResultChanged(AutocompleteController* controller,
                       bool default_match_changed) override {
    void (^completion)(ArcAutocompleteResult*, BOOL) = completion_;
    if (starting_ || !completion || arc::IsShuttingDown()) {
      return;
    }
    ArcAutocompleteResult* result = ConvertResult(controller);
    BOOL done = controller->done();
    if (done) {
      completion_ = nil;
    }
    uint64_t generation = generation_;
    base::WeakPtr<AutocompleteSession> weak = weak_factory_.GetWeakPtr();
    // Posted so that a new query started from the completion does not
    // re-enter the controller while it notifies its observers.
    ArcPostCompletion(completion, ^{
      if (weak && weak->generation_ == generation && !arc::IsShuttingDown()) {
        completion(result, done);
      }
    });
  }

  // ProfileObserver:
  void OnProfileWillBeDestroyed(Profile* profile) override { Reset(); }

 private:
  void DeliverSynchronously() {
    void (^completion)(ArcAutocompleteResult*, BOOL) = completion_;
    if (!completion || !controller_ || arc::IsShuttingDown()) {
      return;
    }
    BOOL done = controller_->done();
    if (done) {
      completion_ = nil;
    }
    completion(ConvertResult(controller_.get()), done);
  }

  void Reset() {
    completion_ = nil;
    if (controller_) {
      controller_->RemoveObserver(this);
      controller_.reset();
    }
    profile_observation_.Reset();
  }

  raw_ptr<Profile> profile_;
  std::unique_ptr<AutocompleteController> controller_;
  base::ScopedObservation<Profile, ProfileObserver> profile_observation_{this};
  void (^completion_)(ArcAutocompleteResult*, BOOL);
  uint64_t generation_ = 0;
  bool starting_ = false;
  base::WeakPtrFactory<AutocompleteSession> weak_factory_{this};
};

}  // namespace

@interface EngineAutocompleteSessionHolder : NSObject {
 @public
  std::unique_ptr<AutocompleteSession> session;
}
@end

@implementation EngineAutocompleteSessionHolder
@end

namespace {

NSMapTable<ArcBrowser*, EngineAutocompleteSessionHolder*>* Sessions() {
  static NSMapTable<ArcBrowser*, EngineAutocompleteSessionHolder*>* sessions =
      [NSMapTable weakToStrongObjectsMapTable];
  return sessions;
}

AutocompleteSession* SessionForBrowser(ArcBrowser* browser, bool create) {
  Profile* profile = browser.context.arc_profile;
  if (!profile || !browser.isInitialized) {
    return nullptr;
  }
  EngineAutocompleteSessionHolder* holder = [Sessions() objectForKey:browser];
  if (holder && holder->session && holder->session->controller() &&
      holder->session->profile() == profile) {
    return holder->session.get();
  }
  if (!create) {
    return nullptr;
  }
  holder = [[EngineAutocompleteSessionHolder alloc] init];
  holder->session = std::make_unique<AutocompleteSession>(
      profile, AutocompleteClassifier::DefaultOmniboxProviders());
  [Sessions() setObject:holder forKey:browser];
  return holder->session.get();
}

}  // namespace

namespace arc {

BOOL BrowserAutocomplete(ArcBrowser* browser,
                         NSString* text,
                         int cursorPosition,
                         BOOL preventInlineAutocomplete,
                         BOOL startFresh,
                         NSString* keyword,
                         NSError** error,
                         void (^completion)(ArcAutocompleteResult*, BOOL)) {
  AutocompleteSession* session = SessionForBrowser(browser, /*create=*/true);
  if (!session) {
    if (error) {
      *error = [NSError
          errorWithDomain:ArcErrorDomain
                     code:-1
                 userInfo:@{
                   NSLocalizedDescriptionKey :
                       @"autocomplete needs a live browser with a profile"
                 }];
    }
    return NO;
  }
  NSString* query = [text isKindOfClass:[NSString class]] ? text : @"";
  NSString* keywordText =
      [keyword isKindOfClass:[NSString class]] ? keyword : @"";
  session->Start(query, cursorPosition, preventInlineAutocomplete, startFresh,
                 keywordText, completion);
  return YES;
}

void BrowserDeleteAutocompleteMatch(ArcBrowser* browser,
                                    ArcAutocompleteMatch* match) {
  AutocompleteSession* session = SessionForBrowser(browser, /*create=*/false);
  if (session && match.arc_match) {
    session->DeleteMatch(*match.arc_match);
  }
}

ArcBrowserContextAutocomplete* ContextCreateAutocompleteController(
    ArcBrowserContext* context,
    NSUInteger providers) {
  Profile* profile = context.arc_profile;
  if (!profile) {
    return nil;
  }
  // runtime-observations.md 10.18: Chromium AutocompleteProvider::Type bits,
  // 0 for the omnibox defaults.
  int provider_types = providers
                           ? static_cast<int>(providers)
                           : AutocompleteClassifier::DefaultOmniboxProviders();
  return [[ArcBrowserContextAutocomplete alloc]
      initArcWithProfile:profile
               providers:provider_types];
}

}  // namespace arc

@implementation ArcAutocompleteResult

@synthesize combinedMatches = _combinedMatches;
@synthesize perProviderMatches = _perProviderMatches;

- (instancetype)initArcWithCombined:(NSArray*)combined
                        perProvider:(NSDictionary*)perProvider {
  if ((self = [super init])) {
    _combinedMatches = [combined copy];
    _perProviderMatches = [perProvider copy];
  }
  return self;
}

- (id)init:(id)init perProviderMatches:(id)perProviderMatches {
  return [self
      initArcWithCombined:[init isKindOfClass:[NSArray class]] ? init : @[]
              perProvider:[perProviderMatches isKindOfClass:[NSDictionary class]]
                              ? perProviderMatches
                              : @{}];
}

- (NSArray*)combinedMatches {
  return _combinedMatches ?: @[];
}

- (NSDictionary*)perProviderMatches {
  return _perProviderMatches ?: @{};
}

#include "arc/gen/stubs/ArcAutocompleteResult.inc"

@end

@implementation ArcAutocompleteMatch {
  std::unique_ptr<AutocompleteMatch> _match;
}

@synthesize additionalData = _additionalData;
@synthesize duplicates = _duplicates;

- (instancetype)initArcWithMatch:(const AutocompleteMatch&)match {
  if ((self = [super init])) {
    _match = std::make_unique<AutocompleteMatch>(match);
    _destinationUrl = net::NSURLWithGURL(match.destination_url);
    _destinationUrlSpec = base::SysUTF8ToNSString(match.destination_url.spec());
    _imageUrl = net::NSURLWithGURL(match.image_url);
    _imageUrlSpec = base::SysUTF8ToNSString(match.image_url.spec());
    _relevance = match.relevance;
    _contents = base::SysUTF16ToNSString(match.contents);
    _matchType = base::SysUTF8ToNSString(omnibox::AutocompleteMatchTypeToString(match.type));
    _providerType = match.provider ? @(match.provider->GetName()) : @"";
    _inlineAutocompleteText =
        base::SysUTF16ToNSString(match.inline_autocompletion);
    _description = base::SysUTF16ToNSString(match.description);
    NSMutableArray<ArcAutocompleteMatchAdditionalData*>* additional =
        [NSMutableArray array];
    for (const auto& [key, value] : match.additional_info) {
      [additional addObject:[[ArcAutocompleteMatchAdditionalData alloc]
                                initArcWithKey:base::SysUTF8ToNSString(key)
                                         value:base::SysUTF8ToNSString(value)]];
    }
    _additionalData = additional;
    _hasTabMatch = match.has_tab_match.value_or(false);
    _allowedToBeDefaultMatch = match.allowed_to_be_default_match;
    _deletable = match.deletable;
    _swapContentsAndDescription = match.swap_contents_and_description;
    _isFromPrevious = match.from_previous;
    _isFromKeyword = match.from_keyword;
    _keyword = base::SysUTF16ToNSString(match.keyword);
    _fillIntoEdit = base::SysUTF16ToNSString(match.fill_into_edit);
    _fillIntoEditAdditionalText =
        base::SysUTF16ToNSString(match.additional_text);
    _transition = @(ui::PageTransitionGetCoreTransitionString(match.transition));
    NSMutableArray<ArcAutocompleteMatch*>* duplicates = [NSMutableArray array];
    for (const AutocompleteMatch& duplicate : match.duplicate_matches) {
      [duplicates addObject:[[ArcAutocompleteMatch alloc]
                                initArcWithMatch:duplicate]];
    }
    _duplicates = duplicates;
  }
  return self;
}

- (const AutocompleteMatch*)arc_match {
  return _match.get();
}

- (NSArray*)additionalData {
  return _additionalData ?: @[];
}

- (NSArray*)duplicates {
  return _duplicates ?: @[];
}

#include "arc/gen/stubs/ArcAutocompleteMatch.inc"

@end

@implementation ArcAutocompleteMatchAdditionalData

- (instancetype)initArcWithKey:(NSString*)key value:(NSString*)value {
  if ((self = [super init])) {
    _key = [key copy];
    _value = [value copy];
  }
  return self;
}

- (id)init:(id)init value:(id)value {
  return [self initArcWithKey:[init isKindOfClass:[NSString class]] ? init : @""
                        value:[value isKindOfClass:[NSString class]] ? value
                                                                     : @""];
}

#include "arc/gen/stubs/ArcAutocompleteMatchAdditionalData.inc"

@end

@implementation ArcBrowserContextAutocomplete {
  std::unique_ptr<AutocompleteSession> _session;
}

- (instancetype)initArcWithProfile:(Profile*)profile providers:(int)providers {
  if ((self = [super init])) {
    _session = std::make_unique<AutocompleteSession>(profile, providers);
  }
  return self;
}

- (void)stop {
  if (_session && _session->controller()) {
    _session->controller()->Stop(AutocompleteStopReason::kInteraction);
  }
}

#include "arc/gen/stubs/ArcBrowserContextAutocomplete.inc"

@end
