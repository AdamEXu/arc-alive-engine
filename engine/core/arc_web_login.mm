#import "arc/api/ArcCore.h"

#include <memory>
#include <string>
#include <string_view>

#import "arc/core/arc_autofill.h"
#import "arc/core/arc_engine.h"
#import "arc/core/arc_engine_hooks.h"
#import "arc/core/arc_internal.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/ui/login/login_handler.h"
#include "components/password_manager/core/browser/http_auth_manager.h"
#include "components/password_manager/core/browser/http_auth_observer.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/web_contents.h"
#include "net/base/auth.h"

using EmbedderLoginHandlerFactory = std::unique_ptr<LoginHandler> (*)(
    const net::AuthChallengeInfo&,
    content::WebContents*,
    content::LoginDelegate::LoginAuthRequiredCallback*);
void SetEmbedderLoginHandlerFactory(EmbedderLoginHandlerFactory factory);

namespace {
class ArcLoginHandler;
}

@interface ArcWebLoginDialog ()
- (instancetype)initArcWithHandler:(base::WeakPtr<ArcLoginHandler>)handler
                         authority:(NSString*)authority
                       trustworthy:(BOOL)trustworthy
                             proxy:(BOOL)proxy;
- (void)arc_invalidate;
@end

namespace {

ArcWebContents* WrapperFor(content::WebContents* contents) {
  if (!contents || arc::IsShuttingDown()) {
    return nil;
  }
  return [ArcWebContents arc_wrapperForWebContents:contents];
}

class ArcLoginHandler : public LoginHandler,
                        public password_manager::HttpAuthObserver {
 public:
  ArcLoginHandler(
      const net::AuthChallengeInfo& auth_info,
      content::WebContents* web_contents,
      content::LoginDelegate::LoginAuthRequiredCallback auth_required_callback)
      : LoginHandler(auth_info,
                     web_contents,
                     std::move(auth_required_callback)),
        is_proxy_(auth_info.is_proxy) {}
  ArcLoginHandler(const ArcLoginHandler&) = delete;
  ArcLoginHandler& operator=(const ArcLoginHandler&) = delete;

  ~ArcLoginHandler() override {
    PrepareForDestruction();
    CloseDialog();
  }

  void Accept(const std::u16string& username, const std::u16string& password) {
    SetAuth(username, password);
  }
  void Cancel() { CancelAuth(/*notify_others=*/true); }

 protected:
  bool BuildViewImpl(const std::u16string& authority,
                     const std::u16string& explanation,
                     LoginModelData* login_model_data) override {
    ArcWebContents* wrapper = WrapperFor(web_contents());
    id<ArcWebContentsUIDelegate> ui = wrapper.arc_uiDelegate;
    if (![ui respondsToSelector:@selector(webContents:showWebLoginDialog:)]) {
      return false;
    }
    dialog_ = [[ArcWebLoginDialog alloc]
        initArcWithHandler:weak_factory_.GetWeakPtr()
                 authority:base::SysUTF16ToNSString(authority)
               trustworthy:explanation.empty()
                     proxy:is_proxy_];
    shown_ = true;
    base::WeakPtr<ArcLoginHandler> weak_this = weak_factory_.GetWeakPtr();
    [ui webContents:wrapper showWebLoginDialog:dialog_];
    if (!weak_this || !shown_) {
      return false;
    }
    if (login_model_data) {
      model_ = login_model_data->model;
      model_->SetObserverAndDeliverCredentials(this, *login_model_data->form);
    }
    return true;
  }

  void CloseDialog() override {
    if (model_) {
      model_->DetachObserver(this);
      model_ = nullptr;
    }
    if (!shown_) {
      return;
    }
    shown_ = false;
    [dialog_ arc_invalidate];
    dialog_ = nil;
    ArcWebContents* wrapper = WrapperFor(web_contents());
    id<ArcWebContentsUIDelegate> ui = wrapper.arc_uiDelegate;
    if ([ui respondsToSelector:@selector(webContentsDidCloseWebLoginDialog:)]) {
      [ui webContentsDidCloseWebLoginDialog:wrapper];
    }
  }

  void OnAutofillDataAvailable(std::u16string_view username,
                               std::u16string_view password) override {
    ArcWebContents* wrapper = WrapperFor(web_contents());
    id<ArcWebContentsUIDelegate> ui = wrapper.arc_uiDelegate;
    if (!shown_ || ![ui respondsToSelector:@selector(webContents:
                                               didAutoFillWebLoginDialog:)]) {
      return;
    }
    NSURL* url = nil;
    if (content::NavigationEntry* entry =
            web_contents()->GetController().GetVisibleEntry()) {
      url = [NSURL URLWithString:base::SysUTF8ToNSString(entry->GetURL().spec())];
    }
    [ui webContents:wrapper
        didAutoFillWebLoginDialog:
            [[ArcLoginCredentials alloc]
                initArcWithURL:url
                      username:base::SysUTF16ToNSString(username)
                      password:base::SysUTF16ToNSString(password)]];
  }

  void OnLoginModelDestroying() override { model_ = nullptr; }

 private:
  const bool is_proxy_;
  bool shown_ = false;
  ArcWebLoginDialog* dialog_ = nil;
  raw_ptr<password_manager::HttpAuthManager> model_ = nullptr;
  base::WeakPtrFactory<ArcLoginHandler> weak_factory_{this};
};

std::unique_ptr<LoginHandler> CreateLoginHandler(
    const net::AuthChallengeInfo& auth_info,
    content::WebContents* web_contents,
    content::LoginDelegate::LoginAuthRequiredCallback* callback) {
  if (!WrapperFor(web_contents)) {
    return nullptr;
  }
  return std::make_unique<ArcLoginHandler>(auth_info, web_contents,
                                           std::move(*callback));
}

std::u16string StringArgument(id value) {
  return [value isKindOfClass:[NSString class]]
             ? base::SysNSStringToUTF16(value)
             : std::u16string();
}

}  // namespace

namespace arc {

void InstallWebLoginHandlerFactory() {
  SetEmbedderLoginHandlerFactory(&CreateLoginHandler);
}

}  // namespace arc

@implementation ArcWebLoginDialog {
  base::WeakPtr<ArcLoginHandler> _handler;
}

@synthesize isProxyLogin = _isProxyLogin;
@synthesize isURLPotentiallyTrustworthy = _isURLPotentiallyTrustworthy;
@synthesize authority = _authority;

- (instancetype)initArcWithHandler:(base::WeakPtr<ArcLoginHandler>)handler
                         authority:(NSString*)authority
                       trustworthy:(BOOL)trustworthy
                             proxy:(BOOL)proxy {
  if ((self = [super init])) {
    _handler = handler;
    _authority = [authority copy];
    _isURLPotentiallyTrustworthy = trustworthy;
    _isProxyLogin = proxy;
  }
  return self;
}

- (NSString*)authority {
  return _authority ?: @"";
}

- (void)arc_invalidate {
  _handler = nullptr;
}

- (void)accept:(id)accept with:(id)with {
  base::WeakPtr<ArcLoginHandler> handler = _handler;
  _handler = nullptr;
  if (handler) {
    handler->Accept(StringArgument(accept), StringArgument(with));
  }
}

- (void)cancel {
  base::WeakPtr<ArcLoginHandler> handler = _handler;
  _handler = nullptr;
  if (handler) {
    handler->Cancel();
  }
}

- (void)close {
  [self cancel];
}

#include "arc/gen/stubs/ArcWebLoginDialog.inc"

@end
