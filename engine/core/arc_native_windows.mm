#import <AppKit/AppKit.h>

#include <map>
#include <memory>

#include "arc/core/arc_extensions.h"
#import "arc/core/arc_internal.h"
#include "arc/core/arc_url_alias.h"
#include "base/command_line.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/task/single_thread_task_runner.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/profiles/keep_alive/profile_keep_alive_types.h"
#include "chrome/browser/profiles/keep_alive/scoped_profile_keep_alive.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/sessions/session_restore.h"
#include "chrome/browser/sessions/session_service_factory.h"
#include "chrome/browser/signin/signin_ui_util.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/browser_commands.h"
#include "chrome/browser/ui/browser_live_tab_context.h"
#include "chrome/browser/ui/startup/startup_tab.h"
#include "chrome/browser/ui/browser_window/public/create_browser_window.h"
#include "chrome/browser/ui/browser_window/public/global_browser_collection.h"
#include "chrome/browser/ui/chrome_pages.h"
#include "chrome/browser/ui/navigator/browser_navigator.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/browser/ui/profiles/profile_picker.h"
#include "chrome/browser/ui/singleton_tabs.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "components/sessions/core/session_types.h"
#include "components/signin/public/base/signin_metrics.h"
#include "components/signin/public/identity_manager/account_info.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "ui/base/base_window.h"
#include "ui/base/mojom/window_show_state.mojom.h"
#include "ui/gfx/geometry/rect.h"

namespace arc {
void SetRefusedBrowserHandler(void (*handler)(Browser*));
using NavigateHook = bool (*)(NavigateParams* params);
void SetNavigateHook(NavigateHook hook);
}  // namespace arc

namespace {

constexpr char kProbeSwitch[] = "arc-alive-native-window-probes";

int g_refused_browsers = 0;

bool OpensInApp(const GURL& url) {
  return url.is_valid() && !url.IsAboutBlank() &&
         !arc::IsUnavailableBuiltinPage(url);
}

// TODO(arc-alive): spec-questions.md Q147 (what stock does with these pages).
void TakeOverRefusedBrowser(Browser* browser) {
  Profile* profile = browser->GetProfile();
  TabStripModel* tabs = browser->tab_strip_model();
  std::vector<GURL> urls;
  int active = tabs->active_index();
  for (int i = 0; i < tabs->count(); ++i) {
    urls.push_back(tabs->GetWebContentsAt(i)->GetVisibleURL());
  }
  if (ui::BaseWindow* window = browser->GetWindow()) {
    window->Close();
  }
  for (size_t i = 0; i < urls.size(); ++i) {
    if (!OpensInApp(urls[i])) {
      LOG(ERROR) << "ArcCore: dropped " << urls[i].possibly_invalid_spec()
                 << " from a refused Chromium browser window";
      continue;
    }
    if (!arc::OpenTabInAppWindow(profile, urls[i],
                                 static_cast<int>(i) == active, nullptr)) {
      LOG(ERROR) << "ArcCore: no app window for " << urls[i].spec()
                 << " from a refused Chromium browser window";
    }
  }
}

// A Chromium Browser holds a keep-alive on its profile; when the last one is
// released Chromium destroys the profile, which engine contexts still use.
// The engine keeps every profile that ever had such a browser alive itself.
void KeepProfileAlive(Profile* profile) {
  static base::NoDestructor<
      std::map<Profile*, std::unique_ptr<ScopedProfileKeepAlive>>>
      keep_alives;
  Profile* original = profile->GetOriginalProfile();
  auto& entry = (*keep_alives)[original];
  if (!entry) {
    entry = std::make_unique<ScopedProfileKeepAlive>(
        original, ProfileKeepAliveOrigin::kAppWindow);
  }
}

void DidCreateRefusedBrowser(Browser* browser) {
  ++g_refused_browsers;
  KeepProfileAlive(browser->GetProfile());
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(
                     [](base::WeakPtr<BrowserWindowInterface> weak) {
                       if (weak) {
                         TakeOverRefusedBrowser(
                             static_cast<Browser*>(weak.get()));
                       }
                     },
                     browser->GetWeakPtr()));
}

WindowOpenDisposition AppDisposition(WindowOpenDisposition disposition) {
  switch (disposition) {
    case WindowOpenDisposition::CURRENT_TAB:
    case WindowOpenDisposition::NEW_FOREGROUND_TAB:
    case WindowOpenDisposition::NEW_BACKGROUND_TAB:
    case WindowOpenDisposition::NEW_WINDOW:
    case WindowOpenDisposition::NEW_POPUP:
      return disposition;
    default:
      return WindowOpenDisposition::NEW_FOREGROUND_TAB;
  }
}

bool RouteNavigationToApp(NavigateParams* params) {
  content::WebContents* source = params->source_contents;
  bool engine_source =
      source && [ArcWebContents arc_wrapperForWebContents:source] &&
      source->GetDelegate();
  if (params->contents_to_insert) {
    if (engine_source) {
      content::WebContents* inserted = params->contents_to_insert.get();
      source->GetDelegate()->AddNewContents(
          source, std::move(params->contents_to_insert), params->url,
          AppDisposition(params->disposition), params->window_features,
          params->user_gesture, nullptr);
      params->navigated_or_inserted_contents = inserted;
    } else {
      LOG(ERROR) << "ArcCore: dropped a Chromium contents for "
                 << params->url.possibly_invalid_spec()
                 << " that needed a Chromium browser window";
    }
    return true;
  }
  if (params->disposition == WindowOpenDisposition::OFF_THE_RECORD ||
      params->disposition == WindowOpenDisposition::NEW_PICTURE_IN_PICTURE ||
      !OpensInApp(params->url)) {
    LOG(ERROR) << "ArcCore: refused " << params->url.possibly_invalid_spec()
               << " (disposition " << static_cast<int>(params->disposition)
               << "), it needs a Chromium browser window";
    return true;
  }
  if (engine_source) {
    content::OpenURLParams open(params->url, params->referrer,
                                AppDisposition(params->disposition),
                                params->transition,
                                params->is_renderer_initiated);
    open.initiator_origin = params->initiator_origin;
    open.source_site_instance = params->source_site_instance;
    open.post_data = params->post_data;
    open.extra_headers = params->extra_headers;
    open.user_gesture = params->user_gesture;
    params->navigated_or_inserted_contents =
        source->OpenURL(open, base::NullCallback());
    return true;
  }
  Profile* profile = params->initiating_profile;
  params->navigated_or_inserted_contents = arc::OpenTabInAppWindow(
      profile, params->url,
      params->disposition != WindowOpenDisposition::NEW_BACKGROUND_TAB,
      nullptr);
  if (!params->navigated_or_inserted_contents) {
    LOG(ERROR) << "ArcCore: no app window for " << params->url.spec();
  }
  return true;
}

GURL ProbeURL() {
  return GURL("https://example.com/?native-window-probe");
}

NSString* RunProbe(NSString* name, Profile* profile) {
  if (!base::CommandLine::ForCurrentProcess()->HasSwitch(kProbeSwitch)) {
    return @"disabled";
  }
  if ([name isEqualToString:@"new_window"]) {
    chrome::NewEmptyWindow(profile, /*should_trigger_session_restore=*/false);
  } else if ([name isEqualToString:@"new_window_session_restore"]) {
    chrome::NewEmptyWindow(profile, /*should_trigger_session_restore=*/true);
  } else if ([name isEqualToString:@"open_url_new_window"]) {
    NavigateParams params(profile, ProbeURL(), ui::PAGE_TRANSITION_LINK);
    params.disposition = WindowOpenDisposition::NEW_WINDOW;
    Navigate(&params);
  } else if ([name isEqualToString:@"open_url_new_popup"]) {
    NavigateParams params(profile, ProbeURL(), ui::PAGE_TRANSITION_LINK);
    params.disposition = WindowOpenDisposition::NEW_POPUP;
    Navigate(&params);
  } else if ([name isEqualToString:@"singleton_tab"]) {
    ShowSingletonTab(profile, ProbeURL());
  } else if ([name isEqualToString:@"settings_link"]) {
    chrome::ShowSettingsSubPageForProfile(profile, "people");
  } else if ([name isEqualToString:@"signin_promo"]) {
    signin_ui_util::SignInFromSingleAccountPromo(
        profile, CoreAccountInfo(), signin_metrics::AccessPoint::kSettings);
  } else if ([name isEqualToString:@"profile_picker"]) {
    ProfilePicker::Show(ProfilePicker::Params::FromEntryPoint(
        ProfilePicker::EntryPoint::kProfileMenuManageProfiles));
  } else if ([name isEqualToString:@"session_restore"]) {
    SessionRestore::RestoreSession(profile, nullptr,
                                   SessionRestore::ALWAYS_CREATE_TABBED_BROWSER,
                                   {});
  } else if ([name isEqualToString:@"tab_restore_window"]) {
    chrome::OpenWindowWithRestoredTabs(profile);
  } else if ([name isEqualToString:@"live_tab_context"]) {
    sessions::LiveTabContext* context = BrowserLiveTabContext::Create(
        profile, sessions::SessionWindow::TYPE_NORMAL, std::string(),
        gfx::Rect(), ui::mojom::WindowShowState::kNormal, std::string(),
        std::string(), {});
    if (context) {
      context->ShowBrowserWindow();
    }
  } else if ([name isEqualToString:@"app_window"]) {
    BrowserWindowInterface* browser =
        CreateBrowserWindow(BrowserWindowCreateParams::CreateForApp(
            "_crx_arcaliveprobe", true, gfx::Rect(), profile, true));
    browser->GetWindow()->Show();
  } else if ([name isEqualToString:@"raw_browser"]) {
    BrowserWindowInterface* browser =
        CreateBrowserWindow(BrowserWindowCreateParams(profile, true));
    NavigateParams params(static_cast<Browser*>(browser), ProbeURL(),
                          ui::PAGE_TRANSITION_LINK);
    params.disposition = WindowOpenDisposition::NEW_FOREGROUND_TAB;
    Navigate(&params);
    browser->GetWindow()->Show();
    browser->GetWindow()->Activate();
  } else {
    return @"unknown";
  }
  return @"ran";
}

}  // namespace

@interface ArcBrowserContext (ArcAliveNativeWindowProbes)
@end

@implementation ArcBrowserContext (ArcAliveNativeWindowProbes)

- (NSString*)arc_aliveRunNativeWindowProbe:(NSString*)name {
  return RunProbe(name, self.arc_profile);
}

- (NSDictionary*)arc_aliveNativeWindowState {
  if (!base::CommandLine::ForCurrentProcess()->HasSwitch(kProbeSwitch)) {
    return @{};
  }
  return @{
    @"browsers" : @(GlobalBrowserCollection::GetInstance()->GetSize()),
    @"refused" : @(g_refused_browsers),
    @"sessionService" :
        @(SessionServiceFactory::GetForProfileIfExisting(self.arc_profile) !=
          nullptr),
  };
}

@end

@interface EngineNativeWindowGuardInstaller : NSObject
@end

@implementation EngineNativeWindowGuardInstaller

+ (void)load {
  arc::SetRefusedBrowserHandler(&DidCreateRefusedBrowser);
  arc::SetNavigateHook(&RouteNavigationToApp);
}

@end
