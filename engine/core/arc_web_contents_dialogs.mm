#import "arc/core/arc_web_contents_dialogs.h"

#include <memory>
#include <optional>
#include <string>
#include <variant>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#import "arc/core/arc_web_contents_internal.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "components/permissions/permission_prompt.h"
#include "components/permissions/permission_request.h"
#include "components/permissions/permission_request_manager.h"
#include "components/permissions/permission_uma_constants.h"
#include "components/permissions/request_type.h"
#include "components/permissions/resolvers/permission_prompt_options.h"
#include "components/url_formatter/elide_url.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace arc {
namespace {

ArcWebContents* WrapperFor(content::WebContents* contents) {
  if (arc::IsShuttingDown()) {
    return nil;
  }
  return [ArcWebContents arc_wrapperForWebContents:contents];
}

NSString* OriginDisplayString(
    const GURL& url,
    url_formatter::SchemeDisplay scheme_display =
        url_formatter::SchemeDisplay::OMIT_HTTP_AND_HTTPS) {
  url::Origin origin = url::Origin::Create(url);
  if (origin.opaque() || url.SchemeIsFile()) {
    return nil;
  }
  return base::SysUTF16ToNSString(
      url_formatter::FormatOriginForSecurityDisplay(origin, scheme_display));
}

NSString* DialogTitle(content::RenderFrameHost* frame) {
  NSString* origin =
      frame ? OriginDisplayString(frame->GetLastCommittedURL()) : nil;
  return origin.length ? [NSString stringWithFormat:@"%@ says", origin]
                       : @"This page says";
}

// Arc's own ArcPermissionRequestType, 0 to 27 (runtime-observations.md
// 10.6); the app asserts on anything else. Every macOS RequestType has a
// namesake there, so no value needs to be approximated.
NSInteger ArcPermissionType(permissions::RequestType type) {
  using permissions::RequestType;
  switch (type) {
    case RequestType::kArSession:
      return 0;
    case RequestType::kCameraPanTiltZoom:
      return 1;
    case RequestType::kCameraStream:
      return 2;
    case RequestType::kCapturedSurfaceControl:
      return 3;
    case RequestType::kClipboard:
      return 4;
    case RequestType::kTopLevelStorageAccess:
      return 5;
    case RequestType::kDiskQuota:
      return 6;
    case RequestType::kFileSystemAccess:
      return 7;
    case RequestType::kLocalFonts:
      return 8;
    case RequestType::kGeolocation:
      return 9;
    case RequestType::kHandTracking:
      return 10;
    case RequestType::kIdentityProvider:
      return 11;
    case RequestType::kIdleDetection:
      return 12;
    case RequestType::kMicStream:
      return 13;
    case RequestType::kMidiSysex:
      return 14;
    case RequestType::kMultipleDownloads:
      return 15;
    case RequestType::kNotifications:
      return 16;
    case RequestType::kKeyboardLock:
      return 17;
    case RequestType::kPointerLock:
      return 18;
    case RequestType::kRegisterProtocolHandler:
      return 19;
    case RequestType::kSensors:
      return 20;
    case RequestType::kStorageAccess:
      return 21;
    case RequestType::kVrSession:
      return 22;
    case RequestType::kWebAppInstallation:
      return 23;
    case RequestType::kWindowManagement:
      return 24;
    case RequestType::kLocalNetwork:
      return 25;
    case RequestType::kLoopbackNetwork:
      return 26;
    case RequestType::kAmbientLogin:
      return 27;
  }
  // Unreachable on macOS; storage access is a harmless in-range fallback.
  return 21;
}

class ArcPermissionPrompt : public permissions::PermissionPrompt {
 public:
  ArcPermissionPrompt(content::WebContents* contents, Delegate* delegate)
      : contents_(contents), delegate_(delegate->GetWeakPtr()) {
    Show();
  }
  ArcPermissionPrompt(const ArcPermissionPrompt&) = delete;
  ArcPermissionPrompt& operator=(const ArcPermissionPrompt&) = delete;

  ~ArcPermissionPrompt() override {
    if (!shown_ || answered_) {
      return;
    }
    ArcWebContents* wrapper = WrapperFor(contents_);
    id<ArcWebContentsUIDelegate> ui = wrapper.arc_uiDelegate;
    if ([ui respondsToSelector:@selector(webContentsClosePermission:)]) {
      [ui webContentsClosePermission:wrapper];
    }
  }

  // permissions::PermissionPrompt:
  bool UpdateAnchor() override { return true; }
  // runtime-observations.md 16.2: a hidden tab's prompt closes
  // (webContentsClosePermission:) with its requests kept; the app's later
  // completion for it is not a decision, and the tab asks again when shown.
  TabSwitchingBehavior GetTabSwitchingBehavior() override {
    return kDestroyPromptButKeepRequestPending;
  }
  permissions::PermissionPromptDisposition GetPromptDisposition()
      const override {
    return permissions::PermissionPromptDisposition::ANCHORED_BUBBLE;
  }
  bool IsAskPrompt() const override { return true; }
  std::optional<gfx::Rect> GetViewBoundsInScreen() const override {
    return std::nullopt;
  }
  std::vector<permissions::ElementAnchoredBubbleVariant> GetPromptVariants()
      const override {
    return {};
  }
  std::optional<permissions::feature_params::PermissionElementPromptPosition>
  GetPromptPosition() const override {
    return std::nullopt;
  }

 private:
  void Show() {
    ArcWebContents* wrapper = WrapperFor(contents_);
    id<ArcWebContentsUIDelegate> ui = wrapper.arc_uiDelegate;
    if (!delegate_ ||
        ![ui respondsToSelector:@selector
             (webContents:
                 willAskForPermission:withRequests:withQuietUIReason:completion:)]) {
      return;
    }
    GURL origin = delegate_->GetRequestingOrigin();
    NSString* originString = base::SysUTF8ToNSString(origin.spec());
    // Stock's prompt names http origins with their scheme (report 006).
    NSString* display =
        OriginDisplayString(origin,
                            url_formatter::SchemeDisplay::OMIT_CRYPTOGRAPHIC) ?:
        originString;
    NSMutableArray<ArcPermissionRequest*>* requests = [NSMutableArray array];
    for (const auto& request : delegate_->Requests()) {
      [requests
          addObject:[[ArcPermissionRequest alloc]
                        initArcWithType:ArcPermissionType(
                                            request->request_type())
                              originUrl:base::SysUTF8ToNSString(
                                            request->requesting_origin()
                                                .spec())
                         additionalData:nil]];
    }
    NSUInteger quietReason = 0;
    if (delegate_->ShouldCurrentRequestUseQuietUI()) {
      if (auto reason = delegate_->ReasonForUsingQuietUi()) {
        quietReason = static_cast<NSUInteger>(*reason) + 1;
      }
    }
    shown_ = true;
    delegate_->SetPromptShown();
    base::WeakPtr<ArcPermissionPrompt> weak = weak_factory_.GetWeakPtr();
    showing_ = true;
    [ui webContents:wrapper
        willAskForPermission:[[ArcDisplayNameOrOrigin alloc]
                                 initArcWithNameOrOrigin:display
                                                isOrigin:YES]
                withRequests:requests
           withQuietUIReason:quietReason
                  completion:^(NSUInteger response) {
                    if (weak) {
                      weak->Respond(response);
                    }
                  }];
    showing_ = false;
  }

  // permissions::PermissionAction numbering (runtime-observations.md 11.5):
  // the app sends 0 Allow, 2 Not Now and 3 when the quiet UI is used; 1 and 5
  // are never sent but keep their Chromium meaning.
  void Respond(NSUInteger response) {
    if (answered_ || !delegate_) {
      return;
    }
    // The app answers 3 from inside willAskForPermission:, while the
    // permission manager is still creating this prompt.
    if (showing_) {
      base::WeakPtr<ArcPermissionPrompt> weak = weak_factory_.GetWeakPtr();
      ArcPostToMain(^{
        if (weak) {
          weak->Respond(response);
        }
      });
      return;
    }
    answered_ = true;
    PromptOptions options = std::monostate();
    base::WeakPtr<Delegate> delegate = delegate_;
    switch (response) {
      case 0:
        delegate->Accept(options);
        break;
      case 1:
        delegate->Deny(options);
        break;
      case 3:
        delegate->Ignore(options);
        break;
      case 5:
        delegate->AcceptThisTime(options);
        break;
      default:
        delegate->Dismiss(options);
        break;
    }
  }

  raw_ptr<content::WebContents> contents_;
  base::WeakPtr<Delegate> delegate_;
  bool shown_ = false;
  bool showing_ = false;
  bool answered_ = false;
  base::WeakPtrFactory<ArcPermissionPrompt> weak_factory_{this};
};

}  // namespace

void InstallPermissionPrompt(content::WebContents* contents) {
  auto* manager =
      permissions::PermissionRequestManager::FromWebContents(contents);
  if (!manager) {
    return;
  }
  manager->set_view_factory_for_testing(base::BindRepeating(
      [](content::WebContents* web_contents,
         permissions::PermissionPrompt::Delegate* delegate)
          -> std::unique_ptr<permissions::PermissionPrompt> {
        return std::make_unique<ArcPermissionPrompt>(web_contents, delegate);
      }));
}

JavaScriptDialogManager* JavaScriptDialogManager::GetInstance() {
  static base::NoDestructor<JavaScriptDialogManager> instance;
  return instance.get();
}

JavaScriptDialogManager::JavaScriptDialogManager() = default;
JavaScriptDialogManager::~JavaScriptDialogManager() = default;

void JavaScriptDialogManager::RunJavaScriptDialog(
    content::WebContents* web_contents,
    content::RenderFrameHost* render_frame_host,
    content::JavaScriptDialogType dialog_type,
    const std::u16string& message_text,
    const std::u16string& default_prompt_text,
    DialogClosedCallback callback,
    bool* did_suppress_message) {
  ArcWebContents* wrapper = WrapperFor(web_contents);
  id<ArcWebContentsUIDelegate> ui = wrapper.arc_uiDelegate;
  NSString* title = DialogTitle(render_frame_host);
  NSString* message = base::SysUTF16ToNSString(message_text);
  SEL selector = nullptr;
  switch (dialog_type) {
    case content::JAVASCRIPT_DIALOG_TYPE_ALERT:
      selector = @selector(webContents:
                willRunJavaScriptAlertPanel:withMessage:completion:);
      break;
    case content::JAVASCRIPT_DIALOG_TYPE_CONFIRM:
      selector = @selector(webContents:
              willRunJavaScriptConfirmPanel:withMessage:completion:);
      break;
    case content::JAVASCRIPT_DIALOG_TYPE_PROMPT:
      selector = @selector
          (webContents:
              willRunJavaScriptTextInputPanel:withMessage:withDefaultText:completion:);
      break;
  }
  if (!wrapper || wrapper.isBlockingJavascriptPopups ||
      ![ui respondsToSelector:selector]) {
    *did_suppress_message = true;
    return;
  }
  [wrapper arc_javascriptPopupShown];
  int id = ++next_dialog_id_;
  pending_[web_contents].push_back({id, std::move(callback), false});
  auto finish = [this, web_contents, id](bool success,
                                         const std::u16string& input) {
    Finish(web_contents, id, success, input);
  };
  __block auto block_finish = finish;
  switch (dialog_type) {
    case content::JAVASCRIPT_DIALOG_TYPE_ALERT:
      [ui webContents:wrapper
          willRunJavaScriptAlertPanel:title
                          withMessage:message
                           completion:^{
                             block_finish(true, std::u16string());
                           }];
      break;
    case content::JAVASCRIPT_DIALOG_TYPE_CONFIRM:
      [ui webContents:wrapper
          willRunJavaScriptConfirmPanel:title
                            withMessage:message
                             completion:^(BOOL accepted) {
                               block_finish(accepted, std::u16string());
                             }];
      break;
    case content::JAVASCRIPT_DIALOG_TYPE_PROMPT:
      [ui webContents:wrapper
          willRunJavaScriptTextInputPanel:title
                              withMessage:message
                          withDefaultText:base::SysUTF16ToNSString(
                                              default_prompt_text)
                               completion:^(NSString* text) {
                                 block_finish(text != nil,
                                              base::SysNSStringToUTF16(
                                                  text ?: @""));
                               }];
      break;
  }
}

void JavaScriptDialogManager::RunBeforeUnloadDialog(
    content::WebContents* web_contents,
    content::RenderFrameHost* render_frame_host,
    bool is_reload,
    DialogClosedCallback callback) {
  ArcWebContents* wrapper = WrapperFor(web_contents);
  id<ArcWebContentsUIDelegate> ui = wrapper.arc_uiDelegate;
  SEL selector = @selector
      (webContents:
          runJavaScriptApplicationModalBeforeUnloadPanel:withMessage:withPrimaryButtonLabel:completion:);
  if (!wrapper || ![ui respondsToSelector:selector]) {
    std::move(callback).Run(true, std::u16string());
    return;
  }
  int id = ++next_dialog_id_;
  pending_[web_contents].push_back({id, std::move(callback), true});
  auto finish = [this, web_contents, id](bool success) {
    Finish(web_contents, id, success, std::u16string());
  };
  __block auto block_finish = finish;
  [ui webContents:wrapper
      runJavaScriptApplicationModalBeforeUnloadPanel:
          is_reload ? @"Reload site?" : @"Leave site?"
                                         withMessage:
                                             @"Changes you made may not be "
                                             @"saved."
                              withPrimaryButtonLabel:is_reload ? @"Reload"
                                                               : @"Leave"
                                          completion:^(BOOL proceed) {
                                            block_finish(proceed);
                                          }];
}

bool JavaScriptDialogManager::HandleJavaScriptDialog(
    content::WebContents* web_contents,
    bool accept,
    const std::u16string* prompt_override) {
  auto it = pending_.find(web_contents);
  if (it == pending_.end() || it->second.empty()) {
    return false;
  }
  Finish(web_contents, it->second.front().id, accept,
         prompt_override ? *prompt_override : std::u16string());
  return true;
}

void JavaScriptDialogManager::CancelDialogs(content::WebContents* web_contents,
                                            bool reset_state) {
  auto it = pending_.find(web_contents);
  if (it == pending_.end()) {
    return;
  }
  std::vector<PendingDialog> dialogs = std::move(it->second);
  pending_.erase(it);
  for (PendingDialog& dialog : dialogs) {
    std::move(dialog.callback).Run(false, std::u16string());
    NotifyClosed(web_contents, dialog.before_unload);
  }
}

void JavaScriptDialogManager::WebContentsDestroyed(
    content::WebContents* web_contents) {
  pending_.erase(web_contents);
}

void JavaScriptDialogManager::Finish(content::WebContents* web_contents,
                                     int id,
                                     bool success,
                                     const std::u16string& input) {
  auto it = pending_.find(web_contents);
  if (it == pending_.end()) {
    return;
  }
  for (auto dialog = it->second.begin(); dialog != it->second.end();
       ++dialog) {
    if (dialog->id != id) {
      continue;
    }
    DialogClosedCallback callback = std::move(dialog->callback);
    bool before_unload = dialog->before_unload;
    it->second.erase(dialog);
    if (it->second.empty()) {
      pending_.erase(it);
    }
    std::move(callback).Run(success, input);
    if (!before_unload) {
      NotifyClosed(web_contents, false);
    }
    return;
  }
}

void JavaScriptDialogManager::NotifyClosed(content::WebContents* web_contents,
                                           bool before_unload) {
  ArcWebContents* wrapper = WrapperFor(web_contents);
  id<ArcWebContentsUIDelegate> ui = wrapper.arc_uiDelegate;
  if (before_unload) {
    if ([ui respondsToSelector:@selector
            (webContentsCloseJavaScriptApplicationModalBeforeUnloadPanel:)]) {
      [ui webContentsCloseJavaScriptApplicationModalBeforeUnloadPanel:wrapper];
    }
    return;
  }
  if ([ui respondsToSelector:@selector(webContentsWillCloseJavaScriptPanel:)]) {
    [ui webContentsWillCloseJavaScriptPanel:wrapper];
  }
}

}  // namespace arc
