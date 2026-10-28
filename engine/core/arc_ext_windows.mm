#import "arc/core/arc_ext_windows.h"

#import <Cocoa/Cocoa.h>

#include <memory>
#include <optional>
#include <string>
#include <utility>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#include "base/functional/bind.h"
#include "base/memory/weak_ptr.h"
#include "base/values.h"
#include "chrome/browser/extensions/extension_tab_util.h"
#include "chrome/browser/extensions/window_controller.h"
#include "chrome/browser/extensions/window_controller_list.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/common/extensions/api/tabs.h"
#include "components/sessions/content/session_tab_helper.h"
#include "content/public/browser/visibility.h"
#include "content/public/browser/web_contents.h"
#include "extensions/browser/event_router.h"
#include "extensions/common/extension.h"
#include "extensions/common/mojom/context_type.mojom.h"
#include "extensions/common/mojom/event_dispatcher.mojom.h"
#include "ui/base/base_window.h"
#include "ui/base/mojom/window_show_state.mojom.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/mac/coordinate_conversion.h"

namespace {

class EngineBaseWindow final : public ui::BaseWindow {
 public:
  explicit EngineBaseWindow(ArcBrowser* browser) : browser_(browser) {}

  bool IsActive() const override { return Window().isKeyWindow; }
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

@interface EngineExtensionTabRecord : NSObject
@property(nonatomic) int tabId;
@property(nonatomic) int windowId;
@property(nonatomic) Profile* profile;
@end

@implementation EngineExtensionTabRecord
@synthesize tabId = _tabId;
@synthesize windowId = _windowId;
@synthesize profile = _profile;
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

void SendFocusChange(ArcBrowser* browser, bool focused) {
  if (EngineWindowController* controller = ControllerFor(browser)) {
    controller->NotifyWindowFocusChanged(focused);
  }
}

ArcBrowser* BrowserForWindow(NSWindow* window) {
  for (ArcBrowser* browser in Windows().keyEnumerator) {
    if (window && browser.arc_window == window) {
      return browser;
    }
  }
  return nil;
}

}  // namespace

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
  [KnownTabs() setObject:record forKey:tab];
  Broadcast(profile, extensions::events::TABS_ON_CREATED, "tabs.onCreated",
            base::ListValue(),
            base::BindRepeating(&WillDispatchTabCreated,
                                contents->GetWeakPtr(), index,
                                controller->GetActiveTab() == contents));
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
