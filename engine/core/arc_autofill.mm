// Password, address and credit card save prompts go to the tab's
// ArcWebContentsUIDelegate (spec: "Autofill and password saving") instead of
// Chrome's bubbles, which need a Browser (chromium-patches/0051).

#import "arc/core/arc_autofill.h"

#include <map>
#include <memory>
#include <optional>
#include <utility>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/functional/callback.h"
#include "base/memory/weak_ptr.h"
#include "components/autofill/core/browser/data_model/addresses/autofill_profile.h"
#include "components/autofill/core/browser/data_model/payments/credit_card.h"
#include "components/autofill/core/browser/foundations/autofill_client.h"
#include "components/autofill/core/browser/payments/payments_autofill_client.h"
#include "components/password_manager/core/browser/password_form_manager_for_ui.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"

using AddressDecision = autofill::AutofillClient::AddressPromptUserDecision;
using AddressCallback = autofill::AutofillClient::AddressProfileSavePromptCallback;
using CardDecision =
    autofill::payments::PaymentsAutofillClient::SaveCardOfferUserDecision;
using CardCallback =
    autofill::payments::PaymentsAutofillClient::LocalSaveCardPromptCallback;
using CardOptions =
    autofill::payments::PaymentsAutofillClient::SaveCreditCardOptions;
using password_manager::PasswordFormManagerForUI;

// chromium-patches/0051.
using EmbedderPasswordSavePromptHook = bool (*)(
    content::WebContents* web_contents,
    std::unique_ptr<PasswordFormManagerForUI>& form_to_save,
    bool update_password);
void SetEmbedderPasswordSavePromptHook(EmbedderPasswordSavePromptHook hook);

namespace autofill {
using EmbedderAddressSavePromptHook =
    bool (*)(content::WebContents* web_contents,
             const AutofillProfile& profile,
             const AutofillProfile* original_profile,
             AutofillClient::AddressProfileSavePromptCallback& callback);
void SetEmbedderAddressSavePromptHook(EmbedderAddressSavePromptHook hook);

namespace payments {
using EmbedderCardSavePromptHook = bool (*)(
    content::WebContents* web_contents,
    const CreditCard& card,
    const PaymentsAutofillClient::SaveCreditCardOptions& options,
    PaymentsAutofillClient::LocalSaveCardPromptCallback& callback);
void SetEmbedderCardSavePromptHook(EmbedderCardSavePromptHook hook);
}  // namespace payments
}  // namespace autofill

namespace {

// The prompts of one tab that the app has not answered. They die with the
// tab: the form managers point at the tab's password manager client.
class PendingSavePrompts
    : public content::WebContentsUserData<PendingSavePrompts>,
      public content::WebContentsObserver {
 public:
  ~PendingSavePrompts() override { DropAll(); }

  // Chrome keeps one pending password per tab; a newer submission replaces
  // the older prompt.
  int SetPassword(std::unique_ptr<PasswordFormManagerForUI> manager,
                  bool is_update) {
    if (password_) {
      password_->OnNoInteraction(password_is_update_);
    }
    password_ = std::move(manager);
    password_is_update_ = is_update;
    return ++password_generation_;
  }

  void ResolvePassword(int generation, void (^action)(PasswordFormManagerForUI*,
                                                      bool is_update)) {
    if (generation != password_generation_ || !password_) {
      return;
    }
    std::unique_ptr<PasswordFormManagerForUI> manager = std::move(password_);
    action(manager.get(), password_is_update_);
  }

  int AddAddress(AddressCallback callback) {
    address_callbacks_[++next_id_] = std::move(callback);
    return next_id_;
  }

  void ResolveAddress(int prompt_id, AddressDecision decision) {
    auto it = address_callbacks_.find(prompt_id);
    if (it == address_callbacks_.end()) {
      return;
    }
    AddressCallback callback = std::move(it->second);
    address_callbacks_.erase(it);
    std::move(callback).Run(decision, std::nullopt);
  }

  int AddCard(CardCallback callback) {
    card_callbacks_[++next_id_] = std::move(callback);
    return next_id_;
  }

  void ResolveCard(int prompt_id, CardDecision decision) {
    auto it = card_callbacks_.find(prompt_id);
    if (it == card_callbacks_.end()) {
      return;
    }
    CardCallback callback = std::move(it->second);
    card_callbacks_.erase(it);
    std::move(callback).Run(decision);
  }

  base::WeakPtr<PendingSavePrompts> GetWeakPtr() {
    return weak_factory_.GetWeakPtr();
  }

  // content::WebContentsObserver:
  void WebContentsDestroyed() override { DropAll(); }

 private:
  friend class content::WebContentsUserData<PendingSavePrompts>;

  explicit PendingSavePrompts(content::WebContents* contents)
      : content::WebContentsUserData<PendingSavePrompts>(*contents),
        content::WebContentsObserver(contents) {}

  void DropAll() {
    if (password_) {
      password_->OnNoInteraction(password_is_update_);
      password_.reset();
    }
    std::map<int, AddressCallback> addresses = std::move(address_callbacks_);
    for (auto& [prompt_id, callback] : addresses) {
      std::move(callback).Run(AddressDecision::kIgnored, std::nullopt);
    }
    std::map<int, CardCallback> cards = std::move(card_callbacks_);
    for (auto& [prompt_id, callback] : cards) {
      std::move(callback).Run(CardDecision::kIgnored);
    }
  }

  std::unique_ptr<PasswordFormManagerForUI> password_;
  bool password_is_update_ = false;
  int password_generation_ = 0;
  std::map<int, AddressCallback> address_callbacks_;
  std::map<int, CardCallback> card_callbacks_;
  int next_id_ = 0;
  base::WeakPtrFactory<PendingSavePrompts> weak_factory_{this};

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(PendingSavePrompts);

PendingSavePrompts* PromptsFor(content::WebContents* contents) {
  PendingSavePrompts::CreateForWebContents(contents);
  return PendingSavePrompts::FromWebContents(contents);
}

// The tab's wrapper when its UI delegate takes `selector`; nil hands the
// prompt back to Chrome.
ArcWebContents* WrapperAnswering(content::WebContents* contents, SEL selector) {
  if (arc::IsShuttingDown()) {
    return nil;
  }
  ArcWebContents* wrapper = [ArcWebContents arc_wrapperForWebContents:contents];
  return [wrapper.arc_uiDelegate respondsToSelector:selector] ? wrapper : nil;
}

// The app answers a request after showing its prompt; the engine keeps each
// one alive until it is answered or its tab goes away.
NSMapTable<ArcWebContents*, NSMutableSet*>* OpenRequests() {
  static NSMapTable<ArcWebContents*, NSMutableSet*>* requests =
      [NSMapTable weakToStrongObjectsMapTable];
  return requests;
}

void KeepRequest(ArcWebContents* wrapper, NSObject* request) {
  NSMutableSet* set = [OpenRequests() objectForKey:wrapper];
  if (!set) {
    set = [NSMutableSet set];
    [OpenRequests() setObject:set forKey:wrapper];
  }
  [set addObject:request];
}

void ReleaseRequest(ArcWebContents* wrapper, NSObject* request) {
  [[OpenRequests() objectForKey:wrapper] removeObject:request];
}

}  // namespace

@interface ArcLoginCredentialsSaveRequest ()
@property(nonatomic, weak) ArcWebContents* arc_owner;
- (instancetype)initArcWithPrompts:(base::WeakPtr<PendingSavePrompts>)prompts
                        generation:(int)generation
                          isUpdate:(BOOL)isUpdate;
@end

@interface ArcAddressEntrySaveRequest ()
@property(nonatomic, weak) ArcWebContents* arc_owner;
- (instancetype)initArcWithPrompts:(base::WeakPtr<PendingSavePrompts>)prompts
                          promptId:(int)promptId;
@end

@interface ArcCreditCardInfoSaveRequest ()
@property(nonatomic, weak) ArcWebContents* arc_owner;
- (instancetype)initArcWithPrompts:(base::WeakPtr<PendingSavePrompts>)prompts
                          promptId:(int)promptId;
@end

namespace {

bool OfferPasswordSave(content::WebContents* contents,
                       std::unique_ptr<PasswordFormManagerForUI>& form_to_save,
                       bool update_password) {
  SEL selector = @selector(webContents:didSubmitCredentials:);
  ArcWebContents* wrapper = WrapperAnswering(contents, selector);
  // Chrome only shows an icon for a site the user blocklisted.
  // TODO(arc-alive): spec-questions.md Q89 (whether stock asks the app here).
  if (!wrapper || !form_to_save || form_to_save->IsBlocklisted()) {
    return false;
  }
  PendingSavePrompts* prompts = PromptsFor(contents);
  int generation = prompts->SetPassword(std::move(form_to_save), update_password);
  ArcLoginCredentialsSaveRequest* request =
      [[ArcLoginCredentialsSaveRequest alloc]
          initArcWithPrompts:prompts->GetWeakPtr()
                  generation:generation
                    isUpdate:update_password];
  request.arc_owner = wrapper;
  KeepRequest(wrapper, request);
  __weak ArcWebContents* weakWrapper = wrapper;
  // Not from inside the password manager's submission handling.
  ArcPostToMain(^{
    ArcWebContents* strong = weakWrapper;
    if (strong && !arc::IsShuttingDown()) {
      [strong.arc_uiDelegate webContents:strong didSubmitCredentials:request];
    }
  });
  return true;
}

bool OfferAddressSave(content::WebContents* contents,
                      const autofill::AutofillProfile& profile,
                      const autofill::AutofillProfile* original_profile,
                      AddressCallback& callback) {
  SEL selector = @selector(webContents:didSubmitAddressEntry:);
  ArcWebContents* wrapper = WrapperAnswering(contents, selector);
  if (!wrapper) {
    return false;
  }
  PendingSavePrompts* prompts = PromptsFor(contents);
  int prompt_id = prompts->AddAddress(std::move(callback));
  ArcAddressEntrySaveRequest* request =
      [[ArcAddressEntrySaveRequest alloc] initArcWithPrompts:prompts->GetWeakPtr()
                                                    promptId:prompt_id];
  request.arc_owner = wrapper;
  KeepRequest(wrapper, request);
  __weak ArcWebContents* weakWrapper = wrapper;
  ArcPostToMain(^{
    ArcWebContents* strong = weakWrapper;
    if (strong && !arc::IsShuttingDown()) {
      [strong.arc_uiDelegate webContents:strong didSubmitAddressEntry:request];
    }
  });
  return true;
}

bool OfferCardSave(content::WebContents* contents,
                   const autofill::CreditCard& card,
                   const CardOptions& options,
                   CardCallback& callback) {
  SEL selector = @selector(webContents:didSubmitCreditCardInfo:);
  ArcWebContents* wrapper = WrapperAnswering(contents, selector);
  if (!wrapper) {
    return false;
  }
  // Chrome shows only an omnibox icon when no prompt is wanted (the user
  // declined this card before).
  if (!options.show_prompt) {
    std::move(callback).Run(CardDecision::kIgnored);
    return true;
  }
  PendingSavePrompts* prompts = PromptsFor(contents);
  int prompt_id = prompts->AddCard(std::move(callback));
  ArcCreditCardInfoSaveRequest* request = [[ArcCreditCardInfoSaveRequest alloc]
      initArcWithPrompts:prompts->GetWeakPtr()
                promptId:prompt_id];
  request.arc_owner = wrapper;
  KeepRequest(wrapper, request);
  __weak ArcWebContents* weakWrapper = wrapper;
  ArcPostToMain(^{
    ArcWebContents* strong = weakWrapper;
    if (strong && !arc::IsShuttingDown()) {
      [strong.arc_uiDelegate webContents:strong didSubmitCreditCardInfo:request];
    }
  });
  return true;
}

}  // namespace

@interface EngineSavePromptInstaller : NSObject
@end

@implementation EngineSavePromptInstaller

+ (void)load {
  SetEmbedderPasswordSavePromptHook(&OfferPasswordSave);
  autofill::SetEmbedderAddressSavePromptHook(&OfferAddressSave);
  autofill::payments::SetEmbedderCardSavePromptHook(&OfferCardSave);
}

@end

@implementation ArcLoginCredentials

@synthesize username = _username;
@synthesize password = _password;

- (instancetype)initArcWithURL:(NSURL*)url
                      username:(NSString*)username
                      password:(NSString*)password {
  if ((self = [super init])) {
    _url = url;
    _username = [username copy];
    _password = [password copy];
  }
  return self;
}

- (NSString*)username {
  return _username ?: @"";
}

- (NSString*)password {
  return _password ?: @"";
}

#include "arc/gen/stubs/ArcLoginCredentials.inc"

@end

@implementation ArcLoginCredentialsSaveRequest {
  __weak ArcWebContents* _arcOwner;
  base::WeakPtr<PendingSavePrompts> _prompts;
  int _generation;
  BOOL _answered;
}

@synthesize arc_owner = _arcOwner;

- (instancetype)initArcWithPrompts:(base::WeakPtr<PendingSavePrompts>)prompts
                        generation:(int)generation
                          isUpdate:(BOOL)isUpdate {
  if ((self = [super init])) {
    _prompts = prompts;
    _generation = generation;
    _isUpdate = isUpdate;
  }
  return self;
}

- (void)arc_resolve:(void (^)(PasswordFormManagerForUI*, bool))action {
  if (_answered) {
    return;
  }
  _answered = YES;
  ReleaseRequest(_arcOwner, self);
  if (_prompts) {
    _prompts->ResolvePassword(_generation, action);
  }
}

- (void)save {
  [self arc_resolve:^(PasswordFormManagerForUI* manager, bool is_update) {
    manager->Save();
  }];
}

- (void)neverAskAgain {
  [self arc_resolve:^(PasswordFormManagerForUI* manager, bool is_update) {
    if (is_update) {
      manager->OnNopeUpdateClicked();
    } else {
      manager->OnNeverClicked();
    }
  }];
}

- (void)cancel {
  [self arc_resolve:^(PasswordFormManagerForUI* manager, bool is_update) {
    if (is_update) {
      manager->OnNopeUpdateClicked();
    } else {
      manager->OnNoInteraction(/*is_update=*/false);
    }
  }];
}

#include "arc/gen/stubs/ArcLoginCredentialsSaveRequest.inc"

@end

@implementation ArcAddressEntrySaveRequest {
  __weak ArcWebContents* _arcOwner;
  base::WeakPtr<PendingSavePrompts> _prompts;
  int _promptId;
  BOOL _answered;
}

@synthesize arc_owner = _arcOwner;

- (instancetype)initArcWithPrompts:(base::WeakPtr<PendingSavePrompts>)prompts
                          promptId:(int)promptId {
  if ((self = [super init])) {
    _prompts = prompts;
    _promptId = promptId;
  }
  return self;
}

- (void)arc_resolve:(AddressDecision)decision {
  if (_answered) {
    return;
  }
  _answered = YES;
  ReleaseRequest(_arcOwner, self);
  if (_prompts) {
    _prompts->ResolveAddress(_promptId, decision);
  }
}

- (void)save {
  [self arc_resolve:AddressDecision::kAccepted];
}

- (void)cancel {
  [self arc_resolve:AddressDecision::kDeclined];
}

#include "arc/gen/stubs/ArcAddressEntrySaveRequest.inc"

@end

@implementation ArcCreditCardInfoSaveRequest {
  __weak ArcWebContents* _arcOwner;
  base::WeakPtr<PendingSavePrompts> _prompts;
  int _promptId;
  BOOL _answered;
}

@synthesize arc_owner = _arcOwner;

- (instancetype)initArcWithPrompts:(base::WeakPtr<PendingSavePrompts>)prompts
                          promptId:(int)promptId {
  if ((self = [super init])) {
    _prompts = prompts;
    _promptId = promptId;
  }
  return self;
}

- (void)arc_resolve:(CardDecision)decision {
  if (_answered) {
    return;
  }
  _answered = YES;
  ReleaseRequest(_arcOwner, self);
  if (_prompts) {
    _prompts->ResolveCard(_promptId, decision);
  }
}

- (void)save {
  [self arc_resolve:CardDecision::kAccepted];
}

- (void)cancel {
  [self arc_resolve:CardDecision::kDeclined];
}

#include "arc/gen/stubs/ArcCreditCardInfoSaveRequest.inc"

@end
