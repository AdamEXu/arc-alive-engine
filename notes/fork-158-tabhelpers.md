# 158 port: tab helpers for engine WebContents

## Problem

156 attached Chrome's per-tab helpers with `TabHelpers::AttachTabHelpers`
(friend added by chromium-patches/0006). 158 deleted `chrome/browser/ui/tab_helpers.{h,cc}`;
every helper is now created in `tabs::TabFeatures::Init(TabInterface&, Profile*)`,
which CHECKs a BrowserWindowInterface and also builds window features
(side panel, lens, page actions, glic, ...). About half of the 156 helpers are
no longer WebContentsUserData: they are TabFeatures members created through
`GetUserDataFactory().CreateInstance<X>(tab, tab, ...)`, register in the tab's
`UnownedUserDataHost`, and their `X::FromWebContents` is
`From(TabInterface::MaybeGetFromContents(contents))`.

## Design

- Chromium: `TabFeatures::InitForEmbedder(TabInterface&, Profile*)`, one
  self-contained function at the end of `tab_features.cc` plus a declaration
  next to `Init` in `public/tab_features.h`. It creates exactly the desktop-mac
  part of the 156 `AttachTabHelpers` list (enable_browser_autofill = true),
  using the 158 constructors and the existing TabFeatures members. Gating
  follows 158 `Init` where it changed (e.g. password reuse client and
  SafeBrowsingTabObserver need a ContentAutofillClient; SearchTabHelper needs
  `search::IsInstantExtendedAPIEnabled()`).
- Engine: `engine/core/arc_embedder_tab.{h,mm}`. `arc::EmbedderTab::Create(contents)`
  returns an object implementing `tabs::TabInterface` + `WebContentsObserver`
  that owns a `ui::UnownedUserDataHost` and a `tabs::TabFeatures`, registers
  `TabLookupFromWebContents`, then calls `InitForEmbedder`.
  - `GetBrowserWindowInterface()` = nullptr, `IsInNormalWindow()` = false,
    not pinned/blocked/split/grouped, no parent collection.
  - `IsActivated()/IsVisible()/IsSelected()` follow `contents->GetVisibility() != HIDDEN`,
    with the activate/deactivate/visible/hidden callback lists notified from
    `OnVisibilityChanged` (file choosers, Web Share and SearchTabHelper read
    activation; returning false would cancel file pickers).
  - Modal UI: `CanShowModalUI()` is true unless a `ShowModalUI()` scope is
    alive, same as TabModel (print preview refuses when it is false).
  - Discard/detach/insert/pinned/group/blocked registrations return empty
    subscriptions (engine never discards or moves tabs).
  - `Close()` = `contents->ClosePage()`, so the engine's close path runs.
  - `SetSessionId` (session id to tab handle map) is not called, to keep
    extension tab-id lookups as in 156.
- Lifetime: `ArcWebContents` holds `std::unique_ptr<arc::EmbedderTab> _embedderTab`
  (only for engine-owned contents, as before). `arc_destroyWebContents` resets
  it before the bridge and before `_ownedWebContents`. The destructor resets
  TabFeatures first (so `GetTabFeatures()` is null while helpers die, as with
  TabModel::DestroyTabFeatures), then removes the TabLookup.

## Registration decision: register

Registering `TabLookupFromWebContents` is required. Without it every converted
helper's `FromWebContents` returns null (CoreTabHelper, ManagePasswordsUIController,
TabDialogs, SearchTabHelper, RecentlyAudibleHelper, VrTabHelper,
AutoPictureInPictureTabHelper, NetErrorTabHelper, SearchEngineTabHelper, ...),
which both breaks engine call sites (arc_wc_media.mm auto-PiP, audible, VR) and
Chrome-internal lookups, and helpers that use `TabInterface::GetFromContents`
would crash. Helpers created by `InitForEmbedder` were audited for use of
the tab beyond `GetUnownedUserDataHost()`: only SearchTabHelper
(activation callbacks) and ManagePasswordsUIController (WillDetach, plus
`GetTabFeatures()` null-checked and `FindBrowserWithTab`, null-safe) do,
and both are fine with this implementation.

Cost: Chrome code that calls `MaybeGetFromContents` now gets a tab where 156
got null, and some of it dereferences `GetBrowserWindowInterface()` without a
null check. Audit of the ~350 call sites found these unguarded derefs
(the rest null-check the BWI, or only reach it from browser-window UI):

| site | trigger | effect |
|---|---|---|
| `chrome/browser/ui/webid/identity_dialog_controller.cc:658` | FedCM (Google sign-in prompts) | null deref |
| `chrome/browser/ui/autofill/payments/chrome_payments_autofill_client.cc:1277` (`IsTabModalPopup`) | card autofill / BNPL flows | null deref |
| `chrome/browser/ui/autofill/payments/save_card_bubble_controller_impl.cc:902`, `iban_bubble_controller_impl.cc:555` | save card / IBAN bubble, unless 0051 intercepts first | CHECK |
| `chrome/browser/ui/views/payments/payment_handler_modal_dialog_manager_delegate.cc:86` | Payment Handler dialogs | null deref |
| `chrome/browser/ui/webui/settings/settings_clear_browsing_data_handler.cc:326`, `settings_utils.cc:47,73` | chrome://settings in an engine tab | CHECK |
| `chrome/browser/performance_manager/mechanisms/page_loader.cc:64` | split tabs only | unreachable (GetSplit is nullopt) |
| actor/glic/lens/dictation sites | glic/actor features | off for engine profiles |

Recommended follow-up (not done here, keeps 0006 to two files): a separate
small patch adding `!tab->GetBrowserWindowInterface()` guards at the first four
rows, returning what the null-tab path returns. FedCM is the most likely to be
hit in normal browsing.

## Files changed

Chromium (for 0006; replaces `chrome/browser/ui/tab_helpers.h` in its file list):
- `chrome/browser/ui/tabs/public/tab_features.h`
- `chrome/browser/ui/tabs/tab_features.cc`

arc-alive:
- `engine/core/arc_embedder_tab.h`, `engine/core/arc_embedder_tab.mm` (new)
- `engine/BUILD.gn`: sources above; deps `//chrome/browser/ui/tabs:tabs_public`,
  `//components/tabs:public`, `//components/split_tabs`, `//ui/base/unowned_user_data`
- `engine/core/arc_web_contents.mm`: `ArcTabHelpersAdoption::Adopt` returns the
  tab; `_embedderTab` ivar; reset in `arc_destroyWebContents`; popup-blocker
  `RemoveUserData` removed (helper is no longer created); dropped
  `tab_helpers.h` and `popup_blocker_tab_helper.h` includes.
- `engine/core/arc_wc_media.mm`: `StopObservingHelpers` only calls
  `VrTabHelper::RemoveObserver` if the helper is still the contents' helper,
  since VrTabHelper now dies with the engine tab before `WebContentsDestroyed`.

## Helpers deliberately omitted

- `PopupBlockerTabHelper`: 156 engine removed it right after attaching
  (integration report 003, finding 3); `MaybeBlockPopup` allows popups when it
  is absent. `arc_wc_misc.mm` ShowBlockedPopups stays a no-op as before.
- Android/ChromeOS-only entries (AppBannerManagerAndroid, ContextMenuHelper,
  sensitive content, facilitated payments, RequestDesktopSite, Dlp,
  BootTimesRecorder, task_manager tags).
- Everything else in 158 `Init` (it was in 156 TabFeatures or is new, and engine
  tabs never had it): page actions, side panels, lens, glic, TabDialogManager,
  TabUIHelper, sad tab, AppBannerManagerDesktop, ExternalProtocolObserver,
  StorageAccessAPITabHelper, sync router, `webui::InitEmbeddingContext`, etc.
  Note `TabFeatures::tab_dialog_manager()` is therefore null for engine tabs;
  callers that use it through `GetFromContents` crashed in 156 too.

## Engine FromWebContents call sites

All resolve: WebContentsUserData ones (ZoomController, FindTabHelper,
WebContentsModalDialogManager, ChromeTranslateClient, HistoryTabHelper,
SessionTabHelper, PermissionRequestManager, ContentInfoBarManager,
ContentFaviconDriver, TabModalDialogManager) are created by `InitForEmbedder`
directly; TabInterface-scoped ones (VrTabHelper, RecentlyAudibleHelper,
AutoPictureInPictureTabHelper, PopupBlockerTabHelper which is intentionally
null) go through the registered lookup. `HistoryTabHelper::SetIsEmbedderTab`
(0007) still applies.

## Compile checks

- `arc_embedder_tab.mm`, `arc_wc_media.mm`: compile clean (`scripts/compile_one.sh`).
- `arc_web_contents.mm`: no errors in edited lines; remaining errors are
  unrelated 158 breaks (`WindowOpenDisposition` names in arc_navigation_values.h,
  `FindTabHelper::HandleFindReply`, an `override` at line 743).
- `tab_features.cc` (OfficialPGO command, object to /tmp): no errors in
  tab_features.cc; 9 errors all in headers whose generated mojom/proto inputs
  the running official build has not regenerated yet (wallet,
  facilitated_payments, glic selection). Recheck once the build has produced
  them.

## Remaining risk

- The BWI-null crash sites above.
- Any other Chrome path that treated "no TabInterface" as "not a tab" now sees
  a tab with no window; behavior differences are mostly benign (e.g.
  `IsWebApp(nullptr)` is false, FindBrowserWithTab returns null).
- Untested at runtime: helper creation order in `InitForEmbedder` follows 156
  except where 158 constructors need a dependency first; a startup run in the
  VM should confirm no CHECKs fire on first navigation.

## Follow-up: guards for tabs without a BrowserWindowInterface (patch 0080)

Each site now handles `GetBrowserWindowInterface() == nullptr` the way the
null-tab path did in 156 (one `arc-alive:` comment per site):

- `chrome/browser/ui/webid/identity_dialog_controller.cc`: FedCM shows no UI.
- `chrome/browser/ui/autofill/payments/chrome_payments_autofill_client.cc`:
  `IsTabModalPopup()` returns false. This file is also touched by 0051.
- `chrome/browser/ui/autofill/payments/save_card_bubble_controller_impl.cc`,
  `iban_bubble_controller_impl.cc`: the bubble handler is null instead of CHECK.
- `chrome/browser/ui/views/payments/payment_handler_modal_dialog_manager_delegate.cc`:
  no dialog host.
- `chrome/browser/ui/webui/settings/settings_utils.cc` (2 sites) and
  `settings_clear_browsing_data_handler.cc` (toast and BrowserView custom
  event): skip.
- `chrome/browser/ui/webui/downloads/downloads_dom_handler.cc`: skip the
  BrowserView event before `GetBrowserViewForBrowser`, which dereferences
  its argument.
- `chrome/browser/ui/webui/history_clusters/history_clusters_handler.cc`
  (chrome://history Journeys; HistoryUI passes `TabInterface::GetFromContents`):
  `OpenHistoryUrl` falls back to `WebContents::OpenURL` so the engine delegate
  opens the link, and `OpenVisitUrlsInTabGroup` bails out.

These were checked and found safe: chrome://extensions and developerPrivate
(`FindBrowserWithTab`, which handles null), chrome://flags (the infobar manager
handles null), chrome://version and chrome://inspect (no tab lookups), the
browsing history handler and other settings handlers (`FindBrowserWithTab`),
and `site_settings_handler` (`ForEachTabInterface` only walks browser tab
strips). The side-panel context menu in history_clusters_handler is only
reached from the side panel.

All 9 objects compile clean with the OfficialPGO commands, objects written to /tmp.
