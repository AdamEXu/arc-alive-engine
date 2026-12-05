#import "arc/core/arc_ext_windows.h"

#import <Cocoa/Cocoa.h>

#include <memory>
#include <optional>
#include <set>
#include <string>
#include <utility>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#include "base/functional/bind.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_observation.h"
#include "base/values.h"
#include "chrome/browser/extensions/api/tabs/tabs_api.h"
#include "chrome/browser/extensions/extension_tab_util.h"
#include "chrome/browser/extensions/window_controller.h"
#include "chrome/browser/extensions/window_controller_list.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/common/extensions/api/tabs.h"
#include "components/favicon/content/content_favicon_driver.h"
#include "components/favicon/core/favicon_driver_observer.h"
#include "components/sessions/content/session_tab_helper.h"
#include "components/zoom/zoom_controller.h"
#include "components/zoom/zoom_observer.h"
#include "content/public/browser/favicon_status.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/visibility.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "extensions/browser/event_router.h"
#include "extensions/common/extension.h"
#include "extensions/common/mojom/context_type.mojom.h"
#include "extensions/common/mojom/event_dispatcher.mojom.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "ui/base/base_window.h"
#include "ui/base/mojom/window_show_state.mojom.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/mac/coordinate_conversion.h"

namespace {

// An extension popup, or another window the app parents to a browser window,
// keeps that browser focused for extensions, as on stock.
NSWindow* BrowserWindowOwning(NSWindow* window) {
  NSWindow* candidate = window;
  while (candidate.parentWindow || candidate.sheetParent) {
    candidate = candidate.parentWindow ?: candidate.sheetParent;
  }
  return candidate;
}

class EngineBaseWindow final : public ui::BaseWindow {
 public:
  explicit EngineBaseWindow(ArcBrowser* browser) : browser_(browser) {}

  bool IsActive() const override {
    NSWindow* window = Window();
    return window && BrowserWindowOwning(NSApp.keyWindow) == window;
  }
  bool IsMaximized() const override { return Window().isZoomed; }
  bool IsMinimized() const override { return Window().isMiniaturized; }
  bool IsFullscreen() const override {
    return (Window().styleMask & NSWindowStyleMaskFullScreen) != 0;
  }
  gfx::NativeWindow GetNativeWindow() const override {
    return gfx::NativeWindow(Window());
  }
  gfx::Rect GetRestoredBounds() const override { return GetBounds(); }
  ui::mojom::WindowShowState GetRestoredState() const override {
    return ui::mojom::WindowShowState::kNormal;
  }
  gfx::Rect GetBounds() const override {
    NSWindow* window = Window();
    return window ? gfx::ScreenRectFromNSRect(window.frame) : gfx::Rect();
  }
  void Show() override {}
  void Hide() override {}
  bool IsVisible() const override { return Window().isVisible; }
  void ShowInactive() override {}
  void Close() override {}
  void Activate() override {}
  void Deactivate() override {}
  void Maximize() override {}
  void Minimize() override {}
  void Restore() override {}
  void SetBounds(const gfx::Rect& bounds) override {}
  void FlashFrame(bool flash) override {}
  ui::ZOrderLevel GetZOrderLevel() const override {
    return Window().level > NSNormalWindowLevel
               ? ui::ZOrderLevel::kFloatingWindow
               : ui::ZOrderLevel::kNormal;
  }
  void SetZOrderLevel(ui::ZOrderLevel order) override {}

 private:
  NSWindow* Window() const { return browser_.arc_window; }

  __weak ArcBrowser* browser_;
};

// The app owns window placement and the tab model, so the controller only
// reports; window-changing calls are no-ops.
class EngineWindowController : public extensions::WindowController {
 public:
  EngineWindowController(ArcBrowser* browser,
                         std::unique_ptr<EngineBaseWindow> base_window,
                         Profile* profile)
      : extensions::WindowController(base_window.get(), profile),
        browser_(browser),
        window_id_(static_cast<int>(browser.sessionId.identifier)),
        popup_(browser.type != 0),
        base_window_(std::move(base_window)) {
    extensions::WindowControllerList::GetInstance()->AddExtensionWindow(this);
  }

  ~EngineWindowController() override {
    extensions::WindowControllerList::GetInstance()->RemoveExtensionWindow(
        this);
  }

  int GetWindowId() const override { return window_id_; }
  std::string GetWindowTypeText() const override {
    return popup_ ? "popup" : "normal";
  }
  void SetFullscreenMode(bool is_fullscreen,
                         const GURL& extension_url) const override {}
  content::WebContents* GetActiveTab() const override {
    content::WebContents* first = nullptr;
    for (ArcWebContents* tab in Tabs()) {
      content::WebContents* contents = tab.arc_webContents;
      if (contents->GetVisibility() == content::Visibility::VISIBLE) {
        return contents;
      }
      first = first ? first : contents;
    }
    return first;
  }
  int GetTabCount() const override { return static_cast<int>(Tabs().count); }
  content::WebContents* GetWebContentsAt(int i) const override {
    NSArray<ArcWebContents*>* tabs = Tabs();
    return i >= 0 && i < static_cast<int>(tabs.count) ? tabs[i].arc_webContents
                                                      : nullptr;
  }
  bool IsVisibleToTabsAPIForExtension(
      const extensions::Extension* extension,
      bool include_dev_tools_windows) const override {
    return true;
  }
  base::DictValue CreateWindowValueForExtension(
      const extensions::Extension* extension,
      PopulateTabBehavior populate_tab_behavior,
      extensions::mojom::ContextType context) const override {
    base::DictValue dict;
    dict.Set("id", window_id_);
    dict.Set("type", GetWindowTypeText());
    dict.Set("focused", window()->IsActive());
    dict.Set("incognito", profile()->IsOffTheRecord());
    dict.Set("alwaysOnTop",
             window()->GetZOrderLevel() == ui::ZOrderLevel::kFloatingWindow);
    dict.Set("state", window()->IsMinimized()    ? "minimized"
                      : window()->IsFullscreen() ? "fullscreen"
                      : window()->IsMaximized()  ? "maximized"
                                                 : "normal");
    gfx::Rect bounds = window()->GetBounds();
    dict.Set("left", bounds.x());
    dict.Set("top", bounds.y());
    dict.Set("width", bounds.width());
    dict.Set("height", bounds.height());
    if (populate_tab_behavior == kPopulateTabs) {
      dict.Set("tabs", CreateTabList(extension, context));
    }
    return dict;
  }
  base::ListValue CreateTabList(
      const extensions::Extension* extension,
      extensions::mojom::ContextType context) const override {
    base::ListValue list;
    content::WebContents* active = GetActiveTab();
    NSArray<ArcWebContents*>* tabs = Tabs();
    for (NSUInteger i = 0; i < tabs.count; ++i) {
      content::WebContents* contents = tabs[i].arc_webContents;
      list.Append(TabValue(contents, extension, context, static_cast<int>(i),
                           contents == active));
    }
    return list;
  }
  bool OpenOptionsPage(const extensions::Extension* extension,
                       const GURL& url,
                       bool open_in_tab) override {
    return false;
  }

  int IndexOf(content::WebContents* contents) const {
    NSArray<ArcWebContents*>* tabs = Tabs();
    for (NSUInteger i = 0; i < tabs.count; ++i) {
      if (tabs[i].arc_webContents == contents) {
        return static_cast<int>(i);
      }
    }
    return -1;
  }

  static base::DictValue TabValue(content::WebContents* contents,
                                  const extensions::Extension* extension,
                                  extensions::mojom::ContextType context,
                                  int index,
                                  bool active) {
    extensions::api::tabs::Tab tab =
        extensions::ExtensionTabUtil::CreateTabObject(
            contents,
            extensions::ExtensionTabUtil::GetScrubTabBehavior(
                extension, context, contents),
            extension);
    tab.index = index;
    tab.active = active;
    tab.selected = active;
    tab.highlighted = active;
    return tab.ToValue();
  }

 private:
  NSArray<ArcWebContents*>* Tabs() const {
    NSMutableArray<ArcWebContents*>* tabs = [NSMutableArray array];
    for (ArcWebContents* tab in browser_.arc_webContentsList) {
      if (!tab.arc_isClosed && !tab.arc_isUntracked && tab.arc_webContents) {
        [tabs addObject:tab];
      }
    }
    return tabs;
  }

  __weak ArcBrowser* browser_;
  int window_id_;
  bool popup_;
  std::unique_ptr<EngineBaseWindow> base_window_;
};

}  // namespace

@interface EngineExtensionWindow : NSObject {
 @public
  std::unique_ptr<EngineWindowController> controller;
}
@end

@implementation EngineExtensionWindow
@end

namespace {

class EngineTabObserver;

}  // namespace

@interface EngineExtensionTabRecord : NSObject {
 @public
  std::unique_ptr<EngineTabObserver> observer;
}
@property(nonatomic) int tabId;
@property(nonatomic) int windowId;
@property(nonatomic) Profile* profile;
@end

@interface EngineExtensionWindowState : NSObject
@property(nonatomic) int activeTabId;
@end

@implementation EngineExtensionWindowState
@synthesize activeTabId = _activeTabId;
@end

namespace {

NSMapTable<ArcBrowser*, EngineExtensionWindow*>* Windows() {
  static NSMapTable<ArcBrowser*, EngineExtensionWindow*>* windows =
      [NSMapTable weakToStrongObjectsMapTable];
  return windows;
}

NSMapTable<ArcWebContents*, EngineExtensionTabRecord*>* KnownTabs() {
  static NSMapTable<ArcWebContents*, EngineExtensionTabRecord*>* tabs =
      [NSMapTable weakToStrongObjectsMapTable];
  return tabs;
}

EngineWindowController* ControllerFor(ArcBrowser* browser) {
  EngineExtensionWindow* window = [Windows() objectForKey:browser];
  return window ? window->controller.get() : nullptr;
}

void Broadcast(Profile* profile,
               extensions::events::HistogramValue histogram,
               const std::string& name,
               base::ListValue args,
               extensions::Event::WillDispatchCallback will_dispatch =
                   extensions::Event::WillDispatchCallback()) {
  extensions::EventRouter* router =
      profile ? extensions::EventRouter::Get(profile) : nullptr;
  if (!router || !router->HasEventListener(name)) {
    return;
  }
  auto event = std::make_unique<extensions::Event>(
      histogram, name,
      base::MakeRefCounted<extensions::EventArgs>(std::move(args)), profile);
  event->will_dispatch_callback = std::move(will_dispatch);
  router->BroadcastEvent(std::move(event));
}

bool WillDispatchTabCreated(
    base::WeakPtr<content::WebContents> contents,
    int index,
    bool active,
    content::BrowserContext* context,
    extensions::mojom::ContextType target_context,
    const extensions::Extension* extension,
    const base::DictValue* listener_filter,
    std::optional<base::ListValue>& event_args_out,
    extensions::mojom::EventFilteringInfoPtr& event_filtering_info_out,
    bool* dispatch_separate_event_out) {
  if (!contents) {
    return false;
  }
  base::ListValue args;
  args.Append(EngineWindowController::TabValue(contents.get(), extension,
                                               target_context, index, active));
  event_args_out = std::move(args);
  return true;
}

bool WillDispatchTabUpdated(
    base::WeakPtr<content::WebContents> contents,
    const std::set<std::string>& changed,
    content::BrowserContext* context,
    extensions::mojom::ContextType target_context,
    const extensions::Extension* extension,
    const base::DictValue* listener_filter,
    std::optional<base::ListValue>& event_args_out,
    extensions::mojom::EventFilteringInfoPtr& event_filtering_info_out,
    bool* dispatch_separate_event_out) {
  if (!contents) {
    return false;
  }
  ArcWebContents* tab = [ArcWebContents arc_wrapperForWebContents:contents.get()];
  EngineWindowController* controller = ControllerFor(tab.arc_browser);
  int index = controller ? controller->IndexOf(contents.get()) : -1;
  bool active = controller && controller->GetActiveTab() == contents.get();
  base::DictValue tab_value = EngineWindowController::TabValue(
      contents.get(), extension, target_context, index, active);
  base::DictValue changed_values;
  for (const std::string& name : changed) {
    if (const base::Value* value = tab_value.Find(name)) {
      changed_values.Set(name, value->Clone());
    }
  }
  base::ListValue args;
  args.Append(extensions::ExtensionTabUtil::GetTabId(contents.get()));
  args.Append(std::move(changed_values));
  args.Append(std::move(tab_value));
  event_args_out = std::move(args);
  return true;
}

void SendTabUpdated(content::WebContents* contents,
                    std::set<std::string> changed) {
  Broadcast(Profile::FromBrowserContext(contents->GetBrowserContext()),
            extensions::events::TABS_ON_UPDATED, "tabs.onUpdated",
            base::ListValue(),
            base::BindRepeating(&WillDispatchTabUpdated,
                                contents->GetWeakPtr(), std::move(changed)));
}

// The parts of Chrome's TabsEventRouter::TabEntry that need no TabInterface.
class EngineTabObserver final : public content::WebContentsObserver,
                                public favicon::FaviconDriverObserver,
                                public zoom::ZoomObserver {
 public:
  explicit EngineTabObserver(content::WebContents* contents)
      : content::WebContentsObserver(contents), url_(contents->GetURL()) {
    if (auto* driver =
            favicon::ContentFaviconDriver::FromWebContents(contents)) {
      favicon_observation_.Observe(driver);
    }
    if (auto* zoom = zoom::ZoomController::FromWebContents(contents)) {
      zoom_observation_.Observe(zoom);
    }
  }

  void NavigationEntryCommitted(
      const content::LoadCommittedDetails& details) override {
    complete_waiting_on_load_ = true;
    std::set<std::string> changed = {"status"};
    AddUrlIfChanged(changed);
    SendTabUpdated(web_contents(), std::move(changed));
  }

  void DidStopLoading() override {
    if (!complete_waiting_on_load_) {
      return;
    }
    complete_waiting_on_load_ = false;
    std::set<std::string> changed = {"status"};
    AddUrlIfChanged(changed);
    SendTabUpdated(web_contents(), std::move(changed));
  }

  void TitleWasSet(content::NavigationEntry* entry) override {
    SendTabUpdated(web_contents(), {"title"});
  }

  void DidUpdateAudioMutingState(bool muted) override {
    SendTabUpdated(web_contents(), {"mutedInfo"});
  }

  void WebContentsDestroyed() override {
    favicon_observation_.Reset();
    zoom_observation_.Reset();
  }

  void OnZoomChanged(
      const zoom::ZoomController::ZoomChangedEventData& data) override {
    int tab_id = extensions::ExtensionTabUtil::GetTabId(data.web_contents);
    if (tab_id < 0) {
      return;
    }
    extensions::api::tabs::OnZoomChange::ZoomChangeInfo info;
    info.tab_id = tab_id;
    info.old_zoom_factor = blink::ZoomLevelToZoomFactor(data.old_zoom_level);
    info.new_zoom_factor = blink::ZoomLevelToZoomFactor(data.new_zoom_level);
    extensions::ZoomModeToZoomSettings(data.zoom_mode, &info.zoom_settings);
    Broadcast(
        Profile::FromBrowserContext(data.web_contents->GetBrowserContext()),
        extensions::events::TABS_ON_ZOOM_CHANGE,
        extensions::api::tabs::OnZoomChange::kEventName,
        extensions::api::tabs::OnZoomChange::Create(info));
  }

  void OnZoomControllerDestroyed(
      zoom::ZoomController* zoom_controller) override {
    zoom_observation_.Reset();
  }

  void OnFaviconUpdated(favicon::FaviconDriver* driver,
                        NotificationIconType icon_type,
                        const GURL& icon_url,
                        bool icon_url_changed,
                        const gfx::Image& image) override {
    content::NavigationEntry* entry =
        web_contents()
            ? web_contents()->GetController().GetVisibleEntry()
            : nullptr;
    if (icon_type == NON_TOUCH_16_DIP && icon_url_changed && entry &&
        entry->GetFavicon().valid) {
      SendTabUpdated(web_contents(), {"favIconUrl"});
    }
  }

 private:
  void AddUrlIfChanged(std::set<std::string>& changed) {
    if (web_contents()->GetURL() != url_) {
      url_ = web_contents()->GetURL();
      changed.insert("url");
    }
  }

  GURL url_;
  bool complete_waiting_on_load_ = false;
  base::ScopedObservation<favicon::FaviconDriver,
                          favicon::FaviconDriverObserver>
      favicon_observation_{this};
  base::ScopedObservation<zoom::ZoomController, zoom::ZoomObserver>
      zoom_observation_{this};
};

NSMapTable<ArcBrowser*, EngineExtensionWindowState*>* WindowStates() {
  static NSMapTable<ArcBrowser*, EngineExtensionWindowState*>* states =
      [NSMapTable weakToStrongObjectsMapTable];
  return states;
}

void SendActiveTabIfChanged(ArcBrowser* browser) {
  EngineWindowController* controller = ControllerFor(browser);
  content::WebContents* active = controller ? controller->GetActiveTab() : nullptr;
  if (!active ||
      active->GetVisibility() != content::Visibility::VISIBLE) {
    return;
  }
  int tab_id = extensions::ExtensionTabUtil::GetTabId(active);
  EngineExtensionWindowState* state = [WindowStates() objectForKey:browser];
  if (!state) {
    state = [[EngineExtensionWindowState alloc] init];
    [WindowStates() setObject:state forKey:browser];
  }
  if (tab_id < 0 || state.activeTabId == tab_id) {
    return;
  }
  state.activeTabId = tab_id;
  Profile* profile = Profile::FromBrowserContext(active->GetBrowserContext());
  int window_id = controller->GetWindowId();
  for (const char* name : {"tabs.onSelectionChanged", "tabs.onActiveChanged"}) {
    base::DictValue select;
    select.Set("windowId", window_id);
    base::ListValue args;
    args.Append(tab_id);
    args.Append(std::move(select));
    Broadcast(profile,
              std::string(name) == "tabs.onActiveChanged"
                  ? extensions::events::TABS_ON_ACTIVE_CHANGED
                  : extensions::events::TABS_ON_SELECTION_CHANGED,
              name, std::move(args));
  }
  base::DictValue info;
  info.Set("tabId", tab_id);
  info.Set("windowId", window_id);
  base::ListValue args;
  args.Append(std::move(info));
  Broadcast(profile, extensions::events::TABS_ON_ACTIVATED, "tabs.onActivated",
            std::move(args));
}

void SendFocusChange(ArcBrowser* browser, bool focused) {
  if (EngineWindowController* controller = ControllerFor(browser)) {
    controller->NotifyWindowFocusChanged(focused);
  }
}

ArcBrowser* BrowserForWindow(NSWindow* window) {
  window = BrowserWindowOwning(window);
  for (ArcBrowser* browser in Windows().keyEnumerator) {
    if (window && browser.arc_window == window) {
      return browser;
    }
  }
  return nil;
}

}  // namespace

@implementation EngineExtensionTabRecord
@synthesize tabId = _tabId;
@synthesize windowId = _windowId;
@synthesize profile = _profile;
@end

@interface EngineExtensionWindowFocusObserver : NSObject
@end

@implementation EngineExtensionWindowFocusObserver

+ (instancetype)shared {
  static EngineExtensionWindowFocusObserver* observer;
  if (!observer) {
    observer = [[EngineExtensionWindowFocusObserver alloc] init];
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    [center addObserver:observer
               selector:@selector(windowDidBecomeKey:)
                   name:NSWindowDidBecomeKeyNotification
                 object:nil];
    [center addObserver:observer
               selector:@selector(windowDidResignKey:)
                   name:NSWindowDidResignKeyNotification
                 object:nil];
  }
  return observer;
}

- (void)windowDidBecomeKey:(NSNotification*)note {
  if (ArcBrowser* browser = BrowserForWindow(note.object)) {
    SendFocusChange(browser, true);
  }
}

// Chromium reports WINDOW_ID_NONE only when no browser window is key, so the
// check waits for AppKit to settle the next key window.
- (void)windowDidResignKey:(NSNotification*)note {
  __weak ArcBrowser* browser = BrowserForWindow(note.object);
  if (!browser) {
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    if (browser && !BrowserForWindow(NSApp.keyWindow)) {
      SendFocusChange(browser, false);
    }
  });
}

@end

namespace arc {

void ExtensionWindowsBrowserOpened(ArcBrowser* browser) {
  Profile* profile = browser.context.arc_profile;
  if (!browser || !profile || !browser.sessionId || arc::IsShuttingDown() ||
      [Windows() objectForKey:browser]) {
    return;
  }
  [EngineExtensionWindowFocusObserver shared];
  EngineExtensionWindow* window = [[EngineExtensionWindow alloc] init];
  window->controller = std::make_unique<EngineWindowController>(
      browser, std::make_unique<EngineBaseWindow>(browser), profile);
  [Windows() setObject:window forKey:browser];
}

void ExtensionWindowsBrowserClosed(ArcBrowser* browser) {
  if (browser) {
    [Windows() removeObjectForKey:browser];
    [WindowStates() removeObjectForKey:browser];
  }
}

void ExtensionWindowsTabAdded(ArcBrowser* browser, ArcWebContents* tab) {
  content::WebContents* contents = tab.arc_webContents;
  if (!contents || tab.arc_isUntracked || arc::IsShuttingDown()) {
    return;
  }
  ExtensionWindowsBrowserOpened(browser);
  EngineWindowController* controller = ControllerFor(browser);
  SessionID tab_id = sessions::SessionTabHelper::IdForTab(contents);
  if (!controller || !tab_id.is_valid()) {
    return;
  }
  int window_id = controller->GetWindowId();
  int index = controller->IndexOf(contents);
  Profile* profile = Profile::FromBrowserContext(contents->GetBrowserContext());
  EngineExtensionTabRecord* record = [KnownTabs() objectForKey:tab];
  if (record && record.windowId == window_id) {
    return;
  }
  if (record) {
    base::DictValue detach;
    detach.Set("oldWindowId", record.windowId);
    detach.Set("oldPosition", 0);
    base::ListValue detach_args;
    detach_args.Append(record.tabId);
    detach_args.Append(std::move(detach));
    Broadcast(profile, extensions::events::TABS_ON_DETACHED, "tabs.onDetached",
              std::move(detach_args));
    base::DictValue attach;
    attach.Set("newWindowId", window_id);
    attach.Set("newPosition", index);
    base::ListValue attach_args;
    attach_args.Append(record.tabId);
    attach_args.Append(std::move(attach));
    Broadcast(profile, extensions::events::TABS_ON_ATTACHED, "tabs.onAttached",
              std::move(attach_args));
    record.windowId = window_id;
    return;
  }
  record = [[EngineExtensionTabRecord alloc] init];
  record.tabId = tab_id.id();
  record.windowId = window_id;
  record.profile = profile;
  record->observer = std::make_unique<EngineTabObserver>(contents);
  [KnownTabs() setObject:record forKey:tab];
  Broadcast(profile, extensions::events::TABS_ON_CREATED, "tabs.onCreated",
            base::ListValue(),
            base::BindRepeating(&WillDispatchTabCreated,
                                contents->GetWeakPtr(), index,
                                controller->GetActiveTab() == contents));
  SendActiveTabIfChanged(browser);
}

void ExtensionWindowsTabVisibilityChanged(ArcBrowser* browser,
                                          ArcWebContents* tab) {
  if (browser && [KnownTabs() objectForKey:tab] && !arc::IsShuttingDown()) {
    SendActiveTabIfChanged(browser);
  }
}

void ExtensionWindowsTabRemoved(ArcBrowser* browser, ArcWebContents* tab) {
  EngineExtensionTabRecord* record = [KnownTabs() objectForKey:tab];
  if (!record || !tab.arc_isClosed || arc::IsShuttingDown()) {
    return;
  }
  [KnownTabs() removeObjectForKey:tab];
  base::DictValue info;
  info.Set("windowId", record.windowId);
  info.Set("isWindowClosing", !browser.isInitialized);
  base::ListValue args;
  args.Append(record.tabId);
  args.Append(std::move(info));
  Broadcast(record.profile, extensions::events::TABS_ON_REMOVED,
            "tabs.onRemoved", std::move(args));
}

}  // namespace arc
