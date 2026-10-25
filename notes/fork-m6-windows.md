# Fork m6 windows: Q115 (ArcBrowser as extension windows)

Materials: spec/ (v6, runtime-observations.md 13.4), Chromium 156.0.8078.48 at /Volumes/T9/chromium/src, this repo. Compile-checked only (`scripts/compile_one.sh` for arc_ext_windows.mm and arc_extensions.mm, `clang -fsyntax-only` for scenario_extensions.m). Nothing built or run, nothing committed.

## What changed

- New `engine/core/arc_ext_windows.{h,mm}`:
  - `EngineWindowController : extensions::WindowController` per open ArcBrowser, registered with `WindowControllerList`. id = `browser.sessionId.identifier`, type `normal` for type 0 and `popup` for 1 and 2, `focused` = its NSWindow is key, `state` (minimized, fullscreen, maximized, normal) and bounds (`gfx::ScreenRectFromNSRect`) from the window, `incognito` from the profile, `alwaysOnTop` from the window level. Tab list = the browser's open, tracked contents; active tab = the first visible one, else the first. `CreateWindowValueForExtension` / `CreateTabList` build Chromium's dicts (`ExtensionTabUtil::CreateTabObject` with per-extension scrubbing, index and active set). Window-changing calls (`SetBounds`, `Close`, fullscreen, options page) are no-ops: the app owns its windows.
  - `ui::BaseWindow` wrapper over `ArcBrowser.arc_window` (read lazily, so `setWindow:` needs no hook).
  - Focus: NSWindowDidBecomeKey / DidResignKey notifications map to the browser and call `NotifyWindowFocusChanged`, which drives `windows.onFocusChanged` (WindowsEventRouter's own Mac key-window notifier is fed by AppControllerMac, which the embedded engine skips). Resign reports "no window" only if no ArcBrowser window became key.
  - Tab events: `tabs.onCreated` (per-extension tab object through `will_dispatch_callback`) the first time a contents joins a browser; `tabs.onDetached` + `tabs.onAttached` when it moves to another browser; `tabs.onRemoved` (`windowId`, `isWindowClosing` = browser closing) once it is closed. Untracked and browserless contents get no window and no events.
- `engine/core/arc_extensions.mm`: `SetExtensionWindowForTab` (already called by the browser for every tab it takes) now also calls `arc::ExtensionWindowsTabAdded`, which registers the browser's window lazily.
- `tests/host/scenario_extensions.m`: the test extension listens to `tabs.onCreated`, then after its two `tabs.create` calls runs `windows.get(windowId, {populate:true})` and `windows.getAll({populate:true})` and reports them in a third tab URL (`?windows=`). New step `CheckExtensionWindows` (after `CheckExplicitWindow`): `windows.get` returns the ArcBrowser's session id, type and at least 2 tabs; `getAll` lists it; `tabs.onCreated` fired with that window id.

## Edits for the parent

1. `engine/BUILD.gn` sources:
   ```
       "core/arc_ext_windows.h",
       "core/arc_ext_windows.mm",
   ```
   Deps already present (`//chrome/browser/extensions`, `//chrome/browser`).
2. `engine/core/arc_browser.mm` (`#import "arc/core/arc_ext_windows.h"`):
   - end of `-initArcWithContext:type:windowIdentifier:` (inside the `if`, after `_sidePanel = ...`): `arc::ExtensionWindowsBrowserOpened(self);`
   - `-arc_webContentsDidClose:` after `[_webContents removeObject:webContents];`: `arc::ExtensionWindowsTabRemoved(self, webContents);`
   - `-arc_closeNow` after `[_webContents removeAllObjects];` (inside `if (!_closed)`): `arc::ExtensionWindowsBrowserClosed(self);`
   If `context.arc_profile` is not yet set at init time, `ExtensionWindowsBrowserOpened` returns early and the window is registered lazily on the first tab instead.
3. Chromium patch (the CHECK risk is nil; these are filters only). Chrome skips every window controller without a `BrowserWindowInterface` (meant for app windows) in `windows.getAll`, `windows.onCreated` / `onRemoved` / `onBoundsChanged`, and `windows.getLastFocused` only walks Chrome browsers. Without this patch `windows.get`, `getCurrent` (through `CurrentWindowForFunctionWithFilter`) and `onFocusChanged` already work; `getAll` (and so the new `getAll` check), `getLastFocused` and `windows.onCreated` / `onRemoved` do not. Exclusion of app windows is kept by type text "app". Apply to the tree, then: the `tabs_api.cc` hunks belong to patch 0077's file (`scripts/export_patches.sh` folds them into 0077), and `windows_event_router.cc` needs a new patch, e.g. `git diff chrome/browser/extensions/api/tabs/windows_event_router.cc > chromium-patches/0078-extensions-embedder-browsers-as-windows.patch`. Diff against the current tree (0077 applied), `patch -p1` from `src/`:

```diff
diff -ru a/chrome/browser/extensions/api/tabs/tabs_api.cc b/chrome/browser/extensions/api/tabs/tabs_api.cc
--- a/chrome/browser/extensions/api/tabs/tabs_api.cc	2026-10-25 09:42:33
+++ b/chrome/browser/extensions/api/tabs/tabs_api.cc	2026-10-25 09:42:57
@@ -968,16 +968,31 @@
         }
         return true;  // Continue iterating.
       });
+  // ArcCore browsers are window controllers without a Chrome browser.
+  WindowController* embedder_window = nullptr;
   if (!last_focused_browser) {
+    embedder_window =
+        WindowControllerList::GetInstance()->CurrentWindowForFunctionWithFilter(
+            this, extractor.type_filters());
+    if (embedder_window && !embedder_window->GetBrowserWindowInterface() &&
+        embedder_window->GetWindowTypeText() == "app") {
+      embedder_window = nullptr;
+    }
+  }
+  if (!last_focused_browser && !embedder_window) {
     return RespondNow(Error(tabs_constants::kNoLastFocusedWindowError));
   }
 
   WindowController::PopulateTabBehavior populate_tab_behavior =
       extractor.populate_tabs() ? WindowController::kPopulateTabs
                                 : WindowController::kDontPopulateTabs;
-  base::DictValue windows = ExtensionTabUtil::CreateWindowValueForExtension(
-      *last_focused_browser, extension(), populate_tab_behavior,
-      source_context_type());
+  base::DictValue windows =
+      last_focused_browser
+          ? ExtensionTabUtil::CreateWindowValueForExtension(
+                *last_focused_browser, extension(), populate_tab_behavior,
+                source_context_type())
+          : embedder_window->CreateWindowValueForExtension(
+                extension(), populate_tab_behavior, source_context_type());
   return RespondNow(WithArguments(std::move(windows)));
 }
 
@@ -993,14 +1008,21 @@
       extractor.populate_tabs() ? WindowController::kPopulateTabs
                                 : WindowController::kDontPopulateTabs;
   for (WindowController* controller : *WindowControllerList::GetInstance()) {
-    if (!controller->GetBrowserWindowInterface() ||
+    // ArcCore browsers have no BrowserWindowInterface but are tab windows.
+    bool embedder_tab_window = !controller->GetBrowserWindowInterface() &&
+                               controller->GetWindowTypeText() != "app";
+    if ((!controller->GetBrowserWindowInterface() && !embedder_tab_window) ||
         !windows_util::CanOperateOnWindow(this, controller,
                                           extractor.type_filters())) {
       continue;
     }
-    window_list.Append(ExtensionTabUtil::CreateWindowValueForExtension(
-        *controller->GetBrowserWindowInterface(), extension(),
-        populate_tab_behavior, source_context_type()));
+    window_list.Append(
+        embedder_tab_window
+            ? controller->CreateWindowValueForExtension(
+                  extension(), populate_tab_behavior, source_context_type())
+            : ExtensionTabUtil::CreateWindowValueForExtension(
+                  *controller->GetBrowserWindowInterface(), extension(),
+                  populate_tab_behavior, source_context_type()));
   }
 
   return RespondNow(WithArguments(std::move(window_list)));
diff -ru a/chrome/browser/extensions/api/tabs/windows_event_router.cc b/chrome/browser/extensions/api/tabs/windows_event_router.cc
--- a/chrome/browser/extensions/api/tabs/windows_event_router.cc	2026-10-25 09:42:33
+++ b/chrome/browser/extensions/api/tabs/windows_event_router.cc	2026-10-25 09:42:57
@@ -35,6 +35,14 @@
 
 namespace extensions {
 
+namespace {
+
+bool IsEmbedderTabWindow(WindowController* window_controller) {
+  return window_controller->GetWindowTypeText() != "app";
+}
+
+}  // namespace
+
 namespace windows = extensions::api::windows;
 
 namespace {
@@ -201,7 +209,9 @@
     return;
   }
   // Ignore any windows without an associated browser (e.g., AppWindows).
-  if (!window_controller->GetBrowserWindowInterface()) {
+  // ArcCore browsers have no BrowserWindowInterface but are tab windows.
+  if (!window_controller->GetBrowserWindowInterface() &&
+      !IsEmbedderTabWindow(window_controller)) {
     return;
   }
 
@@ -225,7 +235,9 @@
     return;
   }
   // Ignore any windows without an associated browser (e.g., AppWindows).
-  if (!window_controller->GetBrowserWindowInterface()) {
+  // ArcCore browsers have no BrowserWindowInterface but are tab windows.
+  if (!window_controller->GetBrowserWindowInterface() &&
+      !IsEmbedderTabWindow(window_controller)) {
     return;
   }
 
@@ -245,7 +257,9 @@
     return;
   }
   // Ignore any windows without an associated browser (e.g., AppWindows).
-  if (!window_controller->GetBrowserWindowInterface()) {
+  // ArcCore browsers have no BrowserWindowInterface but are tab windows.
+  if (!window_controller->GetBrowserWindowInterface() &&
+      !IsEmbedderTabWindow(window_controller)) {
     return;
   }
 
@@ -254,9 +268,8 @@
   constexpr WindowController::PopulateTabBehavior populate_behavior =
       WindowController::kDontPopulateTabs;
   constexpr mojom::ContextType context_type = mojom::ContextType::kUnspecified;
-  args.Append(ExtensionTabUtil::CreateWindowValueForExtension(
-      *window_controller->GetBrowserWindowInterface(), nullptr,
-      populate_behavior, context_type));
+  args.Append(window_controller->CreateWindowValueForExtension(
+      nullptr, populate_behavior, context_type));
   DispatchEvent(events::WINDOWS_ON_BOUNDS_CHANGED,
                 windows::OnBoundsChanged::kEventName, window_controller,
                 std::move(args));
```

## Host group

`extensions,toolbar_idle` (scenario_extensions.m `CheckExtensionWindows`); the `getAll` check needs the Chromium patch above.

## Not done / limits

- "Current window" without a focused window is `WindowControllerList`'s last-added controller, not the last-activated one (13.4 asks for activation order); fixing it needs another Chromium change (reorder or an activation timestamp in `CurrentWindowForFunctionWithFilter`). With a key ArcBrowser window the focused one wins, which covers the observed Little Arc case.
- `tabs.query`, `tabs.get`, `tabs.onUpdated`, `tabs.onActivated` on app selection, `tabs.move`, `windows.create/update/remove` still go through Chrome's tab strips and do not see engine tabs (only `activateTab:` sends `onActivated`, from arc_wc_input.mm). `index` is the position in the browser's tab list; `pinned` is false.
- `tabs.onRemoved` before a move cannot happen; a tab moved by `takeOwnershipOfWebContents:` reports detach/attach with `oldPosition` 0.
