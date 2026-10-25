#import "arc/core/arc_wc_misc.h"

#include <map>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#import "arc/core/arc_wc_external_protocol.h"
#import "arc/core/arc_wc_translate.h"
#include "base/functional/callback_helpers.h"
#include "base/json/string_escape.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_observation.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/unguessable_token.h"
#include "base/json/values_util.h"
#include "base/values.h"
#include "chrome/browser/chrome_content_browser_client.h"
#include "chrome/browser/printing/print_view_manager_common.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "components/blocked_content/popup_blocker_tab_helper.h"
#include "components/blocked_content/popup_navigation_delegate.h"
#include "components/infobars/content/content_infobar_manager.h"
#include "components/infobars/core/confirm_infobar_delegate.h"
#include "components/infobars/core/infobar.h"
#include "components/infobars/core/infobar_manager.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browsing_data_filter_builder.h"
#include "content/public/browser/browsing_data_remover.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/page_navigator.h"
#include "content/public/browser/reload_type.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/site_instance.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "net/base/apple/url_conversions.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "third_party/blink/public/mojom/window_features/window_features.mojom.h"
#include "ui/accessibility/ax_tree_id.h"
#include "ui/base/page_transition_types.h"
#include "url/gurl.h"

@interface ArcConfirmInfobar ()
- (instancetype)initArcWithInfoBar:(infobars::InfoBar*)infobar;
- (void)arc_infoBarRemoved;
@end

namespace arc {
namespace {

std::string StringArgument(id value) {
  if ([value isKindOfClass:[NSString class]]) {
    return base::SysNSStringToUTF8(value);
  }
  if ([value isKindOfClass:[NSAttributedString class]]) {
    return base::SysNSStringToUTF8([(NSAttributedString*)value string]);
  }
  return value ? base::SysNSStringToUTF8([value description]) : std::string();
}

// Stylesheets are constructed sheets adopted by the document from the
// engine's isolated world: unlike <style> elements they are not subject to
// the page's style-src policy, and page scripts cannot see the map.
std::u16string StylesheetScript(const std::string& identifier,
                                const std::string* css) {
  std::string script =
      "(function(id, css) {"
      "  const sheets = document.__arcAliveSheets ||"
      "      (document.__arcAliveSheets = new Map());"
      "  let sheet = sheets.get(id);"
      "  if (css === null) {"
      "    if (sheet) {"
      "      document.adoptedStyleSheets ="
      "          document.adoptedStyleSheets.filter(s => s !== sheet);"
      "      sheets.delete(id);"
      "    }"
      "    return;"
      "  }"
      "  if (!sheet) {"
      "    sheet = new CSSStyleSheet();"
      "    sheets.set(id, sheet);"
      "    document.adoptedStyleSheets ="
      "        [...document.adoptedStyleSheets, sheet];"
      "  }"
      "  sheet.replaceSync(css);"
      "})(" +
      base::GetQuotedJSONString(identifier) + ", " +
      (css ? base::GetQuotedJSONString(*css) : std::string("null")) + ");";
  return base::UTF8ToUTF16(script);
}

class EngineWebContentsFeatures
    : public content::WebContentsObserver,
      public content::WebContentsUserData<EngineWebContentsFeatures>,
      public infobars::InfoBarManager::Observer {
 public:
  EngineWebContentsFeatures(const EngineWebContentsFeatures&) = delete;
  EngineWebContentsFeatures& operator=(const EngineWebContentsFeatures&) =
      delete;
  ~EngineWebContentsFeatures() override {
    for (auto& [infobar, wrapper] : infobars_) {
      [wrapper arc_infoBarRemoved];
    }
  }

  static EngineWebContentsFeatures* Get(content::WebContents* contents) {
    CreateForWebContents(contents);
    return FromWebContents(contents);
  }

  void SetStylesheet(const std::string& identifier, const std::string& css) {
    bool replaced = false;
    for (auto& entry : stylesheets_) {
      if (entry.first == identifier) {
        entry.second = css;
        replaced = true;
      }
    }
    if (!replaced) {
      stylesheets_.emplace_back(identifier, css);
    }
    Run(StylesheetScript(identifier, &css));
  }

  void RemoveStylesheet(const std::string& identifier) {
    std::erase_if(stylesheets_,
                  [&](const auto& entry) { return entry.first == identifier; });
    Run(StylesheetScript(identifier, nullptr));
  }

  void PopupBlocked() { SetHasBlockedPopups(true); }

  void ShowBlockedPopups() {
    if (auto* helper = blocked_content::PopupBlockerTabHelper::FromWebContents(
            web_contents())) {
      helper->ShowAllBlockedPopups();
    }
    SetHasBlockedPopups(false);
  }

  void set_safe_area_insets(NSEdgeInsets insets) { safe_area_insets_ = insets; }

  // content::WebContentsObserver:
  void PrimaryMainDocumentElementAvailable() override {
    for (const auto& [identifier, css] : stylesheets_) {
      Run(StylesheetScript(identifier, &css));
    }
  }

  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame() && handle->HasCommitted() &&
        !handle->IsSameDocument()) {
      SetHasBlockedPopups(false);
    }
  }

  // infobars::InfoBarManager::Observer:
  void OnInfoBarAdded(infobars::InfoBar* infobar) override {
    if (!infobar->delegate() ||
        !infobar->delegate()->AsConfirmInfoBarDelegate()) {
      return;
    }
    ArcConfirmInfobar* wrapper =
        [[ArcConfirmInfobar alloc] initArcWithInfoBar:infobar];
    infobars_[infobar] = wrapper;
    PostToUIDelegate(web_contents(), ^(ArcWebContents* contents,
                                       id<ArcWebContentsUIDelegate> delegate) {
      if ([delegate respondsToSelector:@selector(webContents:
                                               willShowConfirmInfobar:)]) {
        [delegate webContents:contents willShowConfirmInfobar:wrapper];
      }
    });
  }

  void OnInfoBarRemoved(infobars::InfoBar* infobar, bool animate) override {
    auto it = infobars_.find(infobar);
    if (it == infobars_.end()) {
      return;
    }
    ArcConfirmInfobar* wrapper = it->second;
    infobars_.erase(it);
    [wrapper arc_infoBarRemoved];
    PostToUIDelegate(web_contents(), ^(ArcWebContents* contents,
                                       id<ArcWebContentsUIDelegate> delegate) {
      if ([delegate respondsToSelector:@selector(webContents:
                                               willCloseConfirmInfobar:)]) {
        [delegate webContents:contents willCloseConfirmInfobar:wrapper];
      }
    });
  }

  void OnInfoBarReplaced(infobars::InfoBar* old_infobar,
                         infobars::InfoBar* new_infobar) override {
    OnInfoBarRemoved(old_infobar, false);
    OnInfoBarAdded(new_infobar);
  }

  void OnManagerWillBeDestroyed(infobars::InfoBarManager* manager) override {
    infobar_observation_.Reset();
  }

 private:
  friend class content::WebContentsUserData<EngineWebContentsFeatures>;

  explicit EngineWebContentsFeatures(content::WebContents* contents)
      : content::WebContentsObserver(contents),
        content::WebContentsUserData<EngineWebContentsFeatures>(*contents) {
    if (auto* manager =
            infobars::ContentInfoBarManager::FromWebContents(contents)) {
      infobar_observation_.Observe(manager);
    }
  }

  void Run(const std::u16string& script) {
    if (content::RenderFrameHost* frame =
            web_contents()->GetPrimaryMainFrame()) {
      if (frame->IsRenderFrameLive()) {
        frame->ExecuteJavaScriptInIsolatedWorld(
            script, base::DoNothing(), ISOLATED_WORLD_ID_CHROME_INTERNAL);
      }
    }
  }

  void SetHasBlockedPopups(bool has_blocked_popups) {
    if (has_blocked_popups_ == has_blocked_popups) {
      return;
    }
    has_blocked_popups_ = has_blocked_popups;
    PostToUIDelegate(web_contents(), ^(ArcWebContents* contents,
                                       id<ArcWebContentsUIDelegate> delegate) {
      if ([delegate respondsToSelector:@selector
                    (webContents:hasBlockedPopupWindowsChanged:)]) {
        [delegate webContents:contents
            hasBlockedPopupWindowsChanged:has_blocked_popups];
      }
    });
  }

  std::vector<std::pair<std::string, std::string>> stylesheets_;
  bool has_blocked_popups_ = false;
  NSEdgeInsets safe_area_insets_ = NSEdgeInsetsZero;
  std::map<infobars::InfoBar*, ArcConfirmInfobar*> infobars_;
  base::ScopedObservation<infobars::InfoBarManager,
                          infobars::InfoBarManager::Observer>
      infobar_observation_{this};

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(EngineWebContentsFeatures);

// Shows blocked popups through the source contents' delegate, which announces
// them to the app like any other new contents, instead of Chrome's Navigate()
// that would open a Chrome browser window.
class EnginePopupNavigationDelegate
    : public blocked_content::PopupNavigationDelegate {
 public:
  explicit EnginePopupNavigationDelegate(NavigateParams params)
      : url_(params.url),
        referrer_(params.referrer),
        initiator_origin_(params.initiator_origin),
        source_site_instance_(params.source_site_instance),
        disposition_(params.disposition),
        original_user_gesture_(params.user_gesture),
        opener_(params.opener) {
    if (params.source_contents) {
      source_ = params.source_contents->GetWeakPtr();
    }
  }
  EnginePopupNavigationDelegate(const EnginePopupNavigationDelegate&) = delete;
  EnginePopupNavigationDelegate& operator=(
      const EnginePopupNavigationDelegate&) = delete;
  ~EnginePopupNavigationDelegate() override = default;

  content::RenderFrameHost* GetOpener() override { return opener_; }
  bool GetOriginalUserGesture() override { return original_user_gesture_; }
  GURL GetURL() override { return url_; }

  NavigateResult NavigateWithGesture(
      const blink::mojom::WindowFeatures& window_features,
      std::optional<WindowOpenDisposition> updated_disposition) override {
    WindowOpenDisposition disposition =
        updated_disposition.value_or(disposition_);
    if (!source_) {
      return NavigateResult{nullptr, disposition};
    }
    content::OpenURLParams params(url_, referrer_, disposition,
                                  ui::PAGE_TRANSITION_LINK,
                                  /*is_renderer_initiated=*/false);
    params.initiator_origin = initiator_origin_;
    params.source_site_instance = source_site_instance_;
    params.user_gesture = true;
    content::WebContents* opened =
        source_->OpenURL(params, base::NullCallback());
    return NavigateResult{opened, disposition};
  }

  void OnPopupBlocked(content::WebContents* web_contents,
                      int total_popups_blocked_on_page) override {
    if (web_contents && [ArcWebContents arc_wrapperForWebContents:web_contents]) {
      EngineWebContentsFeatures::Get(web_contents)->PopupBlocked();
    }
  }

 private:
  GURL url_;
  content::Referrer referrer_;
  std::optional<url::Origin> initiator_origin_;
  scoped_refptr<content::SiteInstance> source_site_instance_;
  WindowOpenDisposition disposition_;
  bool original_user_gesture_;
  raw_ptr<content::RenderFrameHost> opener_;
  base::WeakPtr<content::WebContents> source_;
};

std::unique_ptr<blocked_content::PopupNavigationDelegate>
CreatePopupNavigationDelegate(NavigateParams params) {
  return std::make_unique<EnginePopupNavigationDelegate>(std::move(params));
}

// Reloads the contents once the remover is done, then deletes itself.
class SiteDataClearer : public content::BrowsingDataRemover::Observer {
 public:
  SiteDataClearer(content::BrowsingDataRemover* remover,
                  content::WebContents* contents)
      : remover_(remover), contents_(contents->GetWeakPtr()) {
    remover_->AddObserver(this);
  }
  SiteDataClearer(const SiteDataClearer&) = delete;
  SiteDataClearer& operator=(const SiteDataClearer&) = delete;
  ~SiteDataClearer() override { remover_->RemoveObserver(this); }

  void OnBrowsingDataRemoverDone(uint64_t failed_data_types) override {
    if (contents_) {
      contents_->GetController().Reload(content::ReloadType::NORMAL, true);
    }
    delete this;
  }

 private:
  raw_ptr<content::BrowsingDataRemover> remover_;
  base::WeakPtr<content::WebContents> contents_;
};

NSError* WebContentsError(NSString* description) {
  return [NSError errorWithDomain:ArcErrorDomain
                             code:1
                         userInfo:@{NSLocalizedDescriptionKey : description}];
}

}  // namespace

void InstallWebContentsFeatureHooks() {
  static bool installed = false;
  if (installed) {
    return;
  }
  installed = true;
  InstallTranslateUI();
  InstallExternalProtocolPrompt();
  ChromeContentBrowserClient::GetPopupNavigationDelegateFactoryForTesting() =
      &CreatePopupNavigationDelegate;
}

void AttachWebContentsFeatures(content::WebContents* contents) {
  InstallWebContentsFeatureHooks();
  if (contents) {
    EngineWebContentsFeatures::Get(contents);
    AttachModalDialogHost(contents);
  }
}

void PostToUIDelegate(ArcWebContents* wrapper, UIDelegateCall call) {
  if (!wrapper || !call) {
    return;
  }
  __weak ArcWebContents* weak_wrapper = wrapper;
  UIDelegateCall copied = [call copy];
  ArcPostToMain(^{
    ArcWebContents* strong = weak_wrapper;
    if (!strong || strong.arc_isClosed || IsShuttingDown()) {
      return;
    }
    id<ArcWebContentsUIDelegate> delegate = strong.arc_uiDelegate;
    if (delegate) {
      copied(strong, delegate);
    }
  });
}

void PostToUIDelegate(content::WebContents* contents, UIDelegateCall call) {
  if (contents) {
    PostToUIDelegate([ArcWebContents arc_wrapperForWebContents:contents], call);
  }
}

}  // namespace arc

@implementation ArcConfirmInfobar {
  raw_ptr<infobars::InfoBar> _infobar;
  NSString* _messageText;
}

- (instancetype)initArcWithInfoBar:(infobars::InfoBar*)infobar {
  if ((self = [super init])) {
    _infobar = infobar;
    if (const ConfirmInfoBarDelegate* delegate =
            infobar->delegate()->AsConfirmInfoBarDelegate()) {
      _messageText = base::SysUTF16ToNSString(delegate->GetMessageText());
    }
  }
  return self;
}

- (void)arc_infoBarRemoved {
  _infobar = nullptr;
}

- (void)accept {
  infobars::InfoBar* infobar = _infobar;
  if (!infobar || !infobar->delegate()) {
    return;
  }
  ConfirmInfoBarDelegate* delegate =
      infobar->delegate()->AsConfirmInfoBarDelegate();
  if (delegate && delegate->Accept()) {
    infobar->RemoveSelf();
  }
}

- (id)messageText {
  return _messageText ?: @"";
}

#include "arc/gen/stubs/ArcConfirmInfobar.inc"

@end

// The selectors are declared on the class itself in the generated header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcWebContents (Misc)

// runtime-observations.md 11.2: one stylesheet per identifier, replaced by a
// later insert with the same identifier, applied to the main frame of every
// later document until removed. The argument order is not settled; the CSS is
// the argument with braces.
- (void)insertStylesheet:(id)stylesheet stylesheet:(id)stylesheet_ {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return;
  }
  std::string identifier = arc::StringArgument(stylesheet);
  std::string css = arc::StringArgument(stylesheet_);
  // A CSS text has braces, an identifier normally none.
  if (identifier.find('{') != std::string::npos &&
      css.find('{') == std::string::npos) {
    std::swap(identifier, css);
  }
  arc::EngineWebContentsFeatures::Get(contents)->SetStylesheet(identifier, css);
}

- (void)removeStylesheet:(id)stylesheet {
  if (content::WebContents* contents = self.arc_webContents) {
    arc::EngineWebContentsFeatures::Get(contents)->RemoveStylesheet(
        arc::StringArgument(stylesheet));
  }
}

// Cookies, storage, cache and media licenses of the page's site (registrable
// domain, or host for IP addresses); the page reloads once they are gone.
- (BOOL)clearSiteDataAndReload:(NSError**)clearSiteDataAndReload {
  content::WebContents* contents = self.arc_webContents;
  GURL url = contents ? contents->GetLastCommittedURL() : GURL();
  if (!url.SchemeIsHTTPOrHTTPS()) {
    if (clearSiteDataAndReload) {
      *clearSiteDataAndReload =
          arc::WebContentsError(@"The page has no site data to clear");
    }
    return NO;
  }
  std::string domain = net::registry_controlled_domains::GetDomainAndRegistry(
      url, net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
  if (domain.empty()) {
    domain = url.GetHost();
  }
  std::unique_ptr<content::BrowsingDataFilterBuilder> filter =
      content::BrowsingDataFilterBuilder::Create(
          content::BrowsingDataFilterBuilder::Mode::kDelete);
  filter->AddRegisterableDomain(domain);
  content::BrowsingDataRemover* remover =
      contents->GetBrowserContext()->GetBrowsingDataRemover();
  auto* clearer = new arc::SiteDataClearer(remover, contents);
  remover->RemoveWithFilterAndReply(
      base::Time(), base::Time::Max(),
      content::BrowsingDataRemover::DATA_TYPE_COOKIES |
          content::BrowsingDataRemover::DATA_TYPE_DOM_STORAGE |
          content::BrowsingDataRemover::DATA_TYPE_CACHE |
          content::BrowsingDataRemover::DATA_TYPE_MEDIA_LICENSES,
      content::BrowsingDataRemover::ORIGIN_TYPE_UNPROTECTED_WEB,
      std::move(filter), clearer);
  return YES;
}

- (void)showBlockedPopups {
  if (content::WebContents* contents = self.arc_webContents) {
    arc::EngineWebContentsFeatures::Get(contents)->ShowBlockedPopups();
  }
}

// runtime-observations.md 11.2: Chromium's print preview, over the tab. A tab
// outside any window gets the system print panel.
- (void)print {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return;
  }
  if (arc::CanHostModalDialog(contents)) {
    printing::StartPrint(contents, /*print_preview_disabled=*/false,
                         /*has_selection=*/false);
  } else {
    printing::StartBasicPrint(contents);
  }
}

- (void)basicPrint {
  if (content::WebContents* contents = self.arc_webContents) {
    printing::StartBasicPrint(contents);
  }
}

- (void)save {
  content::WebContents* contents = self.arc_webContents;
  if (contents && contents->IsSavable()) {
    contents->OnSavePage();
  }
}

- (void)setSafeAreaInsets:(float)safeAreaInsets
                     left:(float)left
                   bottom:(float)bottom
                    right:(float)right {
  if (content::WebContents* contents = self.arc_webContents) {
    arc::EngineWebContentsFeatures::Get(contents)->set_safe_area_insets(
        NSEdgeInsetsMake(safeAreaInsets, left, bottom, right));
  }
}

// Replaces the selection of the focused frame with the text. Content cannot
// move focus to another frame, so a tree id of an unfocused frame fails.
- (BOOL)typeText:(id)typeText
    inFrameWIthAccessibilityTreeId:(id)frameWIthAccessibilityTreeId {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || ![typeText isKindOfClass:[NSString class]]) {
    return NO;
  }
  content::RenderFrameHost* frame = nullptr;
  if ([frameWIthAccessibilityTreeId isKindOfClass:[NSString class]] &&
      [frameWIthAccessibilityTreeId length]) {
    std::optional<base::UnguessableToken> token = base::ValueToUnguessableToken(
        base::Value(base::SysNSStringToUTF8(frameWIthAccessibilityTreeId)));
    if (!token) {
      return NO;
    }
    frame = content::RenderFrameHost::FromAXTreeID(
        ui::AXTreeID::FromToken(*token));
  }
  content::RenderFrameHost* focused = contents->GetFocusedFrame();
  if (!focused || (frame && frame != focused)) {
    return NO;
  }
  contents->Replace(base::SysNSStringToUTF16(typeText));
  return YES;
}

@end
#pragma clang diagnostic pop
