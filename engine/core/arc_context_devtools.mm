#import "arc/api/ArcCore.h"

#include <memory>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_engine_hooks.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/functional/callback.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_observation.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/devtools/devtools_connection_dialog.h"
#include "chrome/browser/devtools/devtools_ui_bindings.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_observer.h"
#include "chrome/browser/ui/webui/devtools/devtools_ui.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/devtools_manager_delegate.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/web_contents.h"
#include "ui/base/page_transition_types.h"
#include "ui/gfx/geometry/rect.h"
#include "url/gurl.h"

using EmbedderDevToolsOpenHandler =
    bool (*)(scoped_refptr<content::DevToolsAgentHost>, Profile*);
void SetEmbedderDevToolsOpenHandler(EmbedderDevToolsOpenHandler handler);
using EmbedderDevToolsConnectionDialogHandler =
    void (*)(DevToolsConnectionDialog::AcceptCallback);
void SetEmbedderDevToolsConnectionDialogHandler(
    EmbedderDevToolsConnectionDialogHandler handler);
using EmbedderIsTabContents = bool (*)(content::WebContents*);
void SetEmbedderIsTabContents(EmbedderIsTabContents predicate);

@interface ArcBrowserContextDevTools ()
- (instancetype)initArcWithHost:(scoped_refptr<content::DevToolsAgentHost>)host
                        profile:(Profile*)profile;
- (BOOL)arc_show;
- (void)arc_frontendRequestedClose;
- (void)arc_frontendNeedsFocus;
@end

@interface ArcDevToolsConnectionDialog ()
- (instancetype)initArcWithCallback:
    (DevToolsConnectionDialog::AcceptCallback)callback;
@end

namespace {

constexpr char kFrontendURL[] = "devtools://devtools/bundled/devtools_app.html";
constexpr char kWorkerFrontendURL[] =
    "devtools://devtools/bundled/worker_app.html";

NSMutableDictionary<NSString*, ArcBrowserContextDevTools*>* OpenFrontends() {
  static NSMutableDictionary* frontends = [NSMutableDictionary dictionary];
  return frontends;
}

bool IsWorker(content::DevToolsAgentHost& host) {
  return host.GetType() == content::DevToolsAgentHost::kTypeServiceWorker ||
         host.GetType() == content::DevToolsAgentHost::kTypeSharedWorker;
}

class ContextFrontendDelegate : public DevToolsUIBindings::Delegate,
                                public ProfileObserver {
 public:
  ContextFrontendDelegate(ArcBrowserContextDevTools* owner,
                          content::DevToolsAgentHost* host,
                          Profile* profile)
      : owner_(owner) {
    if (content::WebContents* inspected = host->GetWebContents()) {
      inspected_ = inspected->GetWeakPtr();
    }
    profile_observation_.Observe(profile);
  }
  ~ContextFrontendDelegate() override = default;

  content::WebContents* GetInspectedWebContents() override {
    return inspected_.get();
  }
  void ActivateWindow() override { [Owner() arc_frontendNeedsFocus]; }
  void CloseWindow() override { [Owner() arc_frontendRequestedClose]; }
  void Inspect(scoped_refptr<content::DevToolsAgentHost> host) override {}
  void SetInspectedPageBounds(const gfx::Rect& rect) override {}
  void InspectElementCompleted() override {}
  void SetIsDocked(bool is_docked) override {}
  void OpenInNewTab(const std::string& url) override {}
  void OpenSearchResultsInNewTab(const std::string& query) override {}
  void SetWhitelistedShortcuts(const std::string& message) override {}
  void SetEyeDropperActive(bool active) override {}
  void OpenNodeFrontend() override {}
  void InspectedContentsClosing() override {
    [Owner() arc_frontendRequestedClose];
  }
  void OnLoadCompleted() override {}
  void ReadyForTest() override {}
  void ConnectionReady() override {}
  void SetOpenNewWindowForPopups(bool value) override {}
  infobars::ContentInfoBarManager* GetInfoBarManager() override {
    return nullptr;
  }
  void RenderProcessGone(bool crashed) override {}
  void ShowCertificateViewer(const std::string& cert_chain) override {}
  int GetDockStateForLogging() override { return 0; }
  int GetOpenedByForLogging() override { return 0; }
  int GetClosedByForLogging() override { return 0; }

  void OnProfileWillBeDestroyed(Profile* profile) override {
    profile_observation_.Reset();
    [owner_ close];
  }

 private:
  ArcBrowserContextDevTools* Owner() const {
    return arc::IsShuttingDown() ? nil : owner_;
  }

  __weak ArcBrowserContextDevTools* owner_;
  base::WeakPtr<content::WebContents> inspected_;
  base::ScopedObservation<Profile, ProfileObserver> profile_observation_{this};
};

bool OpenDevTools(scoped_refptr<content::DevToolsAgentHost> host,
                  Profile* profile) {
  if (!host || !profile || arc::IsShuttingDown() ||
      !host->GetFrontendURL().empty()) {
    return false;
  }
  if (content::WebContents* contents = host->GetWebContents()) {
    ArcWebContents* wrapper = [ArcWebContents arc_wrapperForWebContents:contents];
    if (wrapper.arc_uiDelegate && !wrapper.arc_isClosed) {
      [wrapper.devTools open];
      return true;
    }
  }
  NSString* identifier = base::SysUTF8ToNSString(host->GetId());
  ArcBrowserContextDevTools* devTools = OpenFrontends()[identifier];
  if (!devTools) {
    devTools = [[ArcBrowserContextDevTools alloc] initArcWithHost:host
                                                          profile:profile];
    if (!devTools) {
      return true;
    }
    OpenFrontends()[identifier] = devTools;
  }
  if (![devTools arc_show]) {
    [devTools close];
  }
  return true;
}

// Engine tabs are DevTools "page" targets, as tab-strip tabs are in Chrome;
// untracked contents (previews, embeds, background fetches) and DevTools
// front ends stay "other".
bool IsEngineTab(content::WebContents* contents) {
  if (!contents || arc::IsShuttingDown() ||
      contents->GetLastCommittedURL().SchemeIs("devtools")) {
    return false;
  }
  ArcWebContents* wrapper = [ArcWebContents arc_wrapperForWebContents:contents];
  return wrapper && !wrapper.arc_isUntracked && !wrapper.arc_isClosed;
}

void AskToAcceptDebugging(DevToolsConnectionDialog::AcceptCallback callback) {
  ArcDevToolsConnectionDialog* dialog =
      [[ArcDevToolsConnectionDialog alloc] initArcWithCallback:std::move(callback)];
  id<ArcBrowserApplicationDelegate> delegate =
      [ArcBrowserApplication arc_current].arc_delegate;
  if (arc::IsShuttingDown() ||
      ![delegate respondsToSelector:@selector(didRequestDevToolsDebugging:)]) {
    [dialog deny];
    return;
  }
  [delegate didRequestDevToolsDebugging:dialog];
}

}  // namespace

namespace arc {

void InstallContextDevToolsHooks() {
  SetEmbedderDevToolsOpenHandler(&OpenDevTools);
  SetEmbedderDevToolsConnectionDialogHandler(&AskToAcceptDebugging);
  SetEmbedderIsTabContents(&IsEngineTab);
}

}  // namespace arc

// DevTools for targets that are not app-hosted tabs (service workers,
// extension background pages and popups, other frames), hosted by the app
// through browserContext:showDevTools:for:.
@implementation ArcBrowserContextDevTools {
  scoped_refptr<content::DevToolsAgentHost> _host;
  raw_ptr<Profile> _profile;
  NSString* _identifier;
  std::unique_ptr<content::WebContents> _frontendContents;
  raw_ptr<DevToolsUIBindings> _bindings;
  ArcWebContents* _frontend;
  BOOL _shown;
}

- (instancetype)initArcWithHost:(scoped_refptr<content::DevToolsAgentHost>)host
                        profile:(Profile*)profile {
  if (!(self = [super init])) {
    return nil;
  }
  _host = host;
  _profile = profile;
  _identifier = base::SysUTF8ToNSString(host->GetId());
  bool worker = IsWorker(*host);
  std::string url = std::string(worker ? kWorkerFrontendURL : kFrontendURL) +
                    "?remoteBase=" + DevToolsUI::GetRemoteBaseURL().spec();
  if (!worker) {
    url += "&targetType=tab";
  }
  _frontendContents = content::WebContents::Create(
      content::WebContents::CreateParams(profile));
  _frontendContents->GetController().LoadURL(
      GURL(url), content::Referrer(), ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
      std::string());
  _bindings = DevToolsUIBindings::ForWebContents(_frontendContents.get());
  if (!_bindings) {
    _frontendContents.reset();
    return nil;
  }
  _bindings->SetDelegate(new ContextFrontendDelegate(self, host.get(), profile));
  if (worker) {
    _bindings->AttachViaBrowserTarget(host);
  } else {
    _bindings->AttachTo(host);
  }
  _frontend =
      [ArcWebContents arc_wrapperForUnownedWebContents:_frontendContents.get()];
  return self;
}

- (BOOL)arc_show {
  ArcBrowserContext* context =
      _profile ? [ArcBrowserContext arc_contextForProfile:_profile] : nil;
  id<ArcBrowserContextDelegate> delegate = context.arc_delegate;
  if (!_frontendContents ||
      ![delegate respondsToSelector:@selector(browserContext:
                                               showDevTools:for:)]) {
    LOG(WARNING) << "ArcCore: no host for DevTools of "
                 << base::SysNSStringToUTF8(_identifier);
    return NO;
  }
  _shown = YES;
  // TODO(arc-alive): spec-questions.md Q103 (the `for:` string of
  // showDevTools:for: and didCloseDevTools:; the agent host id is sent).
  [delegate browserContext:context showDevTools:self for:_identifier];
  return YES;
}

- (id)webContents {
  return _frontend;
}

- (void)close {
  if (!_frontendContents) {
    return;
  }
  NSString* identifier = _identifier;
  ArcBrowserContextDevTools* keepAlive = self;
  [OpenFrontends() removeObjectForKey:identifier];
  if (_bindings) {
    _bindings->Detach();
    _bindings = nullptr;
  }
  _frontend = nil;
  std::unique_ptr<content::WebContents> contents = std::move(_frontendContents);
  contents.reset();
  _host = nullptr;
  BOOL shown = _shown;
  _shown = NO;
  ArcBrowserContext* context =
      _profile ? [ArcBrowserContext arc_contextForProfile:_profile] : nil;
  _profile = nullptr;
  id<ArcBrowserContextDelegate> delegate = context.arc_delegate;
  if (shown && !arc::IsShuttingDown() &&
      [delegate respondsToSelector:@selector(browserContext:
                                           didCloseDevTools:)]) {
    [delegate browserContext:context didCloseDevTools:identifier];
  }
  (void)keepAlive;
}

- (void)arc_frontendRequestedClose {
  __weak ArcBrowserContextDevTools* weakSelf = self;
  ArcPostToMain(^{
    [weakSelf close];
  });
}

- (void)arc_frontendNeedsFocus {
  if (_shown) {
    [self arc_show];
  }
}

- (BOOL)isEqual:(id)other {
  return self == other;
}

- (NSUInteger)hash {
  return reinterpret_cast<NSUInteger>(self);
}

#include "arc/gen/stubs/ArcBrowserContextDevTools.inc"

@end

@implementation ArcDevToolsConnectionDialog {
  DevToolsConnectionDialog::AcceptCallback _callback;
}

- (instancetype)initArcWithCallback:
    (DevToolsConnectionDialog::AcceptCallback)callback {
  if ((self = [super init])) {
    _callback = std::move(callback);
  }
  return self;
}

- (void)dealloc {
  if (_callback) {
    std::move(_callback).Run(
        content::DevToolsManagerDelegate::AcceptConnectionResult::kDeny);
  }
}

- (void)arc_answer:(content::DevToolsManagerDelegate::AcceptConnectionResult)
        result {
  if (_callback) {
    std::move(_callback).Run(result);
  }
}

- (void)accept {
  [self arc_answer:content::DevToolsManagerDelegate::AcceptConnectionResult::
                       kAllow];
}

- (void)deny {
  [self arc_answer:content::DevToolsManagerDelegate::AcceptConnectionResult::
                       kDeny];
}

// Chrome's dialog sends the user to chrome://inspect to turn remote debugging
// off; the app has no such page, so the user-enabled pref is cleared here.
// TODO(arc-alive): spec-questions.md Q104 (what disable means to the
// app).
- (void)disable {
  if (PrefService* local_state = g_browser_process
                                     ? g_browser_process->local_state()
                                     : nullptr) {
    local_state->SetBoolean(prefs::kDevToolsRemoteDebuggingEnabled, false);
  }
  [self deny];
}

#include "arc/gen/stubs/ArcDevToolsConnectionDialog.inc"

@end
