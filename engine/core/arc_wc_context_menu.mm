#include "arc/core/arc_wc_context_menu.h"

#import <Cocoa/Cocoa.h>

#include <memory>
#include <optional>
#include <utility>
#include <vector>

#include "base/containers/flat_set.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "arc/core/arc_internal.h"
#include "arc/core/arc_navigation_values.h"
#include "chrome/browser/media/router/media_router_feature.h"
#include "chrome/browser/search_engines/template_url_service_factory.h"
#include "chrome/common/chrome_render_frame.mojom.h"
#include "components/lens/lens_metadata.mojom.h"
#include "components/search_engines/template_url.h"
#include "components/search_engines/template_url_service.h"
#include "components/web_modal/web_contents_modal_dialog_manager.h"
#include "mojo/public/cpp/bindings/associated_remote.h"
#include "third_party/blink/public/common/associated_interfaces/associated_interface_provider.h"
#include "ui/base/l10n/l10n_util.h"
#include "chrome/app/chrome_command_ids.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/reload_type.h"
#include "third_party/blink/public/common/context_menu_data/context_menu_data.h"
#include "chrome/grit/generated_resources.h"
#include "content/public/browser/page_navigator.h"
#include "chrome/browser/ui/cocoa/renderer_context_menu/render_view_context_menu_mac.h"
#include "chrome/browser/ui/tab_contents/chrome_web_contents_menu_helper.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/global_routing_id.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_user_data.h"
#include "ui/base/clipboard/clipboard.h"
#include "ui/base/clipboard/clipboard_format_type.h"
#include "ui/base/cocoa/menu_utils.h"
#include "ui/base/data_transfer_policy/data_transfer_endpoint.h"
#import "ui/menus/cocoa/menu_controller.h"

namespace arc {
namespace {

// Engine-only command id, outside Chromium's IDC ranges.
constexpr int kOpenLinkInLittleArc = 59900;
constexpr int kCaptureImage = 59901;

NSMenuItem* MenuItemForCommand(ui::MenuModel* model,
                               NSMenu* menu,
                               int command_id) {
  for (size_t i = 0; i < model->GetItemCount() &&
                     i < static_cast<size_t>(menu.numberOfItems);
       ++i) {
    NSMenuItem* item = [menu itemAtIndex:i];
    if (model->GetCommandIdAt(i) == command_id) {
      return item;
    }
    ui::MenuModel* submenu = model->GetSubmenuModelAt(i);
    if (submenu && item.hasSubmenu) {
      if (NSMenuItem* found =
              MenuItemForCommand(submenu, item.submenu, command_id)) {
        return found;
      }
    }
  }
  return nil;
}

// RenderViewContextMenuMacCocoa needs a views::Widget around the contents for
// its menu delegate; engine tabs live in the app's own windows.
class EngineContextMenu : public RenderViewContextMenuMac {
 public:
  EngineContextMenu(content::RenderFrameHost& render_frame_host,
                    const content::ContextMenuParams& params,
                    bool is_paste_enabled,
                    bool is_paste_and_match_style_enabled,
                    NSView* parent_view)
      : RenderViewContextMenuMac(render_frame_host,
                                 params,
                                 is_paste_enabled,
                                 is_paste_and_match_style_enabled),
        parent_view_(parent_view) {}

  ~EngineContextMenu() override { [menu_controller_ cancel]; }

  // Stock leaves out items that need a Chrome browser window or Google
  // services (runtime-observations.md 13.5). Open Link in Split View opens
  // with NEW_SPLIT_VIEW, Arc disposition 12 territory, which is a fatal error
  // in the app (10.5).
  // runtime-observations.md 15.1 and 15.2: Chromium's web image search
  // without its Chrome-browser-window condition, then the engine's Capture
  // Image..., after Copy Image Address.
  void AddImageItems() {
    std::optional<size_t> anchor = menu_model_.GetIndexOfCommandId(
        IDC_CONTENT_CONTEXT_COPYIMAGELOCATION);
    if (!params_.has_image_contents || !anchor) {
      return;
    }
    size_t at = *anchor + 1;
    if (const TemplateURL* provider = ImageSearchProvider()) {
      menu_model_.InsertItemAt(
          at++, IDC_CONTENT_CONTEXT_SEARCHWEBFORIMAGE,
          l10n_util::GetStringFUTF16(IDS_CONTENT_CONTEXT_SEARCHLENSFORIMAGE,
                                     provider->short_name()));
    }
    // TODO(arc-alive): localize; Chromium has no string for Capture Image.
    menu_model_.InsertItemAt(at, kCaptureImage, u"Capture Image\u2026");
  }

  const TemplateURL* ImageSearchProvider() const {
    TemplateURLService* service = TemplateURLServiceFactory::GetForProfile(
        Profile::FromBrowserContext(source_web_contents_->GetBrowserContext()));
    const TemplateURL* provider =
        service ? service->GetDefaultSearchProvider() : nullptr;
    return provider &&
                   provider->image_url_ref().IsValid(service->search_terms_data())
               ? provider
               : nullptr;
  }

  // Full-size bitmap of the clicked image, as Copy Image takes it.
  void CaptureImage() {
    content::RenderFrameHost* frame = GetRenderFrameHost();
    if (!frame) {
      return;
    }
    mojo::AssociatedRemote<chrome::mojom::ChromeRenderFrame> chrome_frame;
    frame->GetRemoteAssociatedInterfaces()->GetInterface(&chrome_frame);
    auto* raw = chrome_frame.get();
    raw->RequestImageForContextNode(
        /*image_min_area_pixels=*/0, gfx::Size(16384, 16384),
        chrome::mojom::ImageFormat::PNG, /*quality=*/100,
        base::BindOnce(
            [](mojo::AssociatedRemote<chrome::mojom::ChromeRenderFrame> keep,
               base::WeakPtr<content::WebContents> contents,
               const std::vector<uint8_t>& image_data,
               const gfx::Size& original_size,
               const gfx::Size& downscaled_size, const std::string& mime_type,
               std::vector<lens::mojom::LatencyLogPtr> log_data) {
              if (!contents || image_data.empty()) {
                return;
              }
              NSImage* image = [[NSImage alloc]
                  initWithData:[NSData dataWithBytes:image_data.data()
                                              length:image_data.size()]];
              if (!image) {
                return;
              }
              image.size = NSMakeSize(original_size.width(),
                                      original_size.height());
              ArcWebContents* wrapper =
                  [ArcWebContents arc_wrapperForWebContents:contents.get()];
              id<ArcWebContentsUIDelegate> ui = wrapper.arc_uiDelegate;
              if ([ui respondsToSelector:@selector(webContents:
                                                  didCaptureImage:)]) {
                [ui webContents:wrapper didCaptureImage:image];
              }
            },
            std::move(chrome_frame), source_web_contents_->GetWeakPtr()));
  }

  void RemoveUnsupportedItems() {
    static constexpr int kRemoved[] = {
        IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW,
        IDC_CONTENT_CONTEXT_OPENLINKINPROFILE,
        IDC_CONTENT_CONTEXT_OPENLINKBOOKMARKAPP,
        IDC_CONTENT_CONTEXT_OPENLINK_ISOLATED,
        IDC_CONTENT_CONTEXT_SEARCHLENSFORIMAGE,
        IDC_CONTENT_CONTEXT_SEARCHLENSFORVIDEOFRAME,
        IDC_CONTENT_CONTEXT_LENS_REGION_SEARCH,
        IDC_CONTENT_CONTEXT_LENS_OVERLAY,
        IDC_CONTENT_CONTEXT_OPEN_IN_READING_MODE,
        IDC_CONTENT_CONTEXT_GENERATE_QR_CODE,
        IDC_SEND_TAB_TO_SELF,
        IDC_CONTENT_CONTEXT_SEND_TAB_TO_SELF_DEVICE1,
        IDC_CONTENT_CONTEXT_SEND_TAB_TO_SELF_MANAGE_DEVICES,
        IDC_QRCODE_GENERATOR,
        IDC_NEW_SPLIT_TAB,
        IDC_CONTENT_CONTEXT_PARTIAL_TRANSLATE,
    };

    for (int command : kRemoved) {
      while (std::optional<size_t> index =
                 menu_model_.GetIndexOfCommandId(command)) {
        menu_model_.RemoveItemAt(*index);
      }
    }
    if (std::optional<size_t> new_window = menu_model_.GetIndexOfCommandId(
            IDC_CONTENT_CONTEXT_OPENLINKNEWWINDOW)) {
      menu_model_.InsertItemWithStringIdAt(
          *new_window + 1, IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW,
          IDS_CONTENT_CONTEXT_OPENLINKSPLITVIEW);
      // TODO(arc-alive): localize; Chromium has no string for Little Arc.
      menu_model_.InsertItemAt(*new_window + 2, kOpenLinkInLittleArc,
                               u"Open Link in Little Arc");
    }
    AddImageItems();
    // Stock lists Search Google for "..." right after Look Up (report 005).
    std::optional<size_t> search =
        menu_model_.GetIndexOfCommandId(IDC_CONTENT_CONTEXT_SEARCHWEBFOR);
    std::optional<size_t> look_up =
        menu_model_.GetIndexOfCommandId(IDC_CONTENT_CONTEXT_LOOK_UP);
    if (search && look_up && *search > *look_up + 1) {
      std::u16string label = menu_model_.GetLabelAt(*search);
      menu_model_.RemoveItemAt(*search);
      size_t at = *look_up + 1;
      if (at < menu_model_.GetItemCount() &&
          menu_model_.GetTypeAt(at) == ui::MenuModel::TYPE_SEPARATOR) {
        ++at;
      } else {
        menu_model_.InsertSeparatorAt(at++, ui::NORMAL_SEPARATOR);
      }
      menu_model_.InsertItemAt(at, IDC_CONTENT_CONTEXT_SEARCHWEBFOR, label);
    }
    for (size_t i = 0; i < menu_model_.GetItemCount();) {
      bool separator =
          menu_model_.GetTypeAt(i) == ui::MenuModel::TYPE_SEPARATOR;
      bool redundant =
          separator &&
          (i == 0 || i + 1 == menu_model_.GetItemCount() ||
           menu_model_.GetTypeAt(i - 1) == ui::MenuModel::TYPE_SEPARATOR);
      if (redundant) {
        menu_model_.RemoveItemAt(i);
      } else {
        ++i;
      }
    }
  }

  // Chromium's own split-view command needs a Chrome tab strip; stock opens
  // the link as page-opened contents in Arc's split view, disposition 9
  // (runtime-observations.md 13.5, integration report 004).
  bool IsCommandIdEnabled(int command_id) const override {
    if (command_id == IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW ||
        command_id == kOpenLinkInLittleArc) {
      return params_.link_url.is_valid() && params_.link_url.IsStandard();
    }
    if (command_id == kCaptureImage ||
        command_id == IDC_CONTENT_CONTEXT_SEARCHWEBFORIMAGE) {
      return params_.has_image_contents;
    }
    if (command_id == IDC_ROUTE_MEDIA) {
      auto* modal = web_modal::WebContentsModalDialogManager::FromWebContents(
          source_web_contents_);
      return media_router::MediaRouterEnabled(
                 source_web_contents_->GetBrowserContext()) &&
             (!modal || !modal->IsDialogActive());
    }
    // Chromium asks a Chrome browser window for these; stock enables them.
    if (command_id == IDC_RELOAD) {
      return !source_web_contents_->IsCrashed();
    }
    if (command_id == IDC_PRINT) {
      PrefService* prefs = Profile::FromBrowserContext(
                               source_web_contents_->GetBrowserContext())
                               ->GetPrefs();
      bool media_ok = params_.media_type ==
                          blink::mojom::ContextMenuDataMediaType::kNone ||
                      (params_.media_flags &
                       blink::ContextMenuData::kMediaCanPrint);
      return media_ok && prefs->GetBoolean(prefs::kPrintingEnabled) &&
             !source_web_contents_->IsCrashed();
    }
    return RenderViewContextMenuMac::IsCommandIdEnabled(command_id);
  }

  void ExecuteCommand(int command_id, int event_flags) override {
    if (command_id == IDC_RELOAD) {
      source_web_contents_->GetController().Reload(content::ReloadType::NORMAL,
                                                   /*check_for_repost=*/true);
      return;
    }
    if (command_id == kCaptureImage) {
      CaptureImage();
      return;
    }
    if (command_id != IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW &&
        command_id != kOpenLinkInLittleArc) {
      RenderViewContextMenuMac::ExecuteCommand(command_id, event_flags);
      return;
    }
    content::OpenURLParams params = GetOpenURLParamsWithExtraHeaders(
        params_.link_url, params_.frame_url, params_.frame_origin,
        WindowOpenDisposition::kNewSplitView, ui::PAGE_TRANSITION_LINK,
        /*extra_headers=*/std::string(),
        /*started_from_context_menu=*/true);
    arc::OpenURLWithArcDisposition(
        source_web_contents_, params,
        command_id == kOpenLinkInLittleArc ? arc::kArcDispositionLittleArc
                                           : arc::kArcDispositionSplitView);
  }

  void Show() override {
    NSView* view = parent_view_;
    if (!view.window) {
      return;
    }
    menu_controller_ = [[MenuControllerCocoa alloc] initWithModel:&menu_model_
                                                    isContextMenu:YES
                                                         delegate:nil];
    NSPoint position =
        NSMakePoint(params_.x, NSHeight(view.bounds) - params_.y);
    position = [view convertPoint:position toView:nil];
    NSEvent* event =
        ui::EventForPositioningContextMenuRelativeToWindow(position,
                                                           view.window);
    ui::ShowContextMenu(menu_controller_.menu, event, view,
                        /*allow_nested_tasks=*/true);
  }

 private:
  void CancelToolkitMenu() override { [menu_controller_ cancel]; }

  void UpdateToolkitMenuItem(int command_id,
                             bool enabled,
                             bool hidden,
                             const std::u16string& title) override {
    NSMenuItem* item =
        MenuItemForCommand(&menu_model_, menu_controller_.menu, command_id);
    if (!item) {
      return;
    }
    item.enabled = enabled;
    item.title = base::SysUTF16ToNSString(title);
    item.hidden = hidden;
  }

  MenuControllerCocoa* __strong menu_controller_;
  NSView* __weak parent_view_;
};

// Keeps the last menu alive after it closes, as Chrome's web contents view
// delegate does: its commands can still be running when the menu closes.
class ContextMenuHolder
    : public content::WebContentsUserData<ContextMenuHolder> {
 public:
  ~ContextMenuHolder() override = default;

  void Request(content::RenderFrameHost& render_frame_host,
               const content::ContextMenuParams& params) {
    content::WebContents* contents = &GetWebContents();
    std::optional<ui::DataTransferEndpoint> data_dst;
    if (params.page_url.is_valid()) {
      data_dst.emplace(
          params.page_url,
          ui::DataTransferEndpointOptions{
              .notify_if_restricted = false,
              .off_the_record =
                  contents->GetBrowserContext()->IsOffTheRecord(),
          });
    }
    content::ContextMenuParams full_params =
        AddContextMenuParamsPropertiesFromPreferences(contents, params);
    ui::Clipboard::GetForCurrentThread()->ReadAvailableTypes(
        ui::ClipboardBuffer::kCopyPaste, data_dst,
        base::BindOnce(&ContextMenuHolder::OnReadAvailableTypes,
                       weak_factory_.GetWeakPtr(),
                       render_frame_host.GetGlobalId(), std::move(full_params),
                       data_dst));
  }

 private:
  friend class content::WebContentsUserData<ContextMenuHolder>;
  explicit ContextMenuHolder(content::WebContents* contents)
      : content::WebContentsUserData<ContextMenuHolder>(*contents) {}

  void OnReadAvailableTypes(content::GlobalRenderFrameHostId frame_id,
                            content::ContextMenuParams params,
                            std::optional<ui::DataTransferEndpoint> data_dst,
                            std::vector<std::u16string> types) {
    bool paste_enabled = !types.empty();
    ui::Clipboard::GetForCurrentThread()->GetAllAvailableFormats(
        ui::ClipboardBuffer::kCopyPaste, std::move(data_dst),
        base::BindOnce(&ContextMenuHolder::OnFormats,
                       weak_factory_.GetWeakPtr(), frame_id, std::move(params),
                       paste_enabled));
  }

  void OnFormats(content::GlobalRenderFrameHostId frame_id,
                 content::ContextMenuParams params,
                 bool paste_enabled,
                 base::flat_set<ui::ClipboardFormatType> formats) {
    content::RenderFrameHost* frame =
        content::RenderFrameHost::FromID(frame_id);
    content::WebContents* contents = &GetWebContents();
    content::RenderWidgetHostView* view =
        contents->GetTopLevelRenderWidgetHostView();
    if (!frame || !view || contents->IsShowingContextMenu()) {
      return;
    }
    bool paste_and_match_style =
        formats.contains(ui::ClipboardFormatType::PlainTextType());
    menu_ = std::make_unique<EngineContextMenu>(
        *frame, params, paste_enabled, paste_and_match_style,
        view->GetNativeView().GetNativeNSView());
    menu_->Init();
    menu_->RemoveUnsupportedItems();
    const ui::SimpleMenuModel& model = menu_->menu_model();
    std::string labels;
    for (size_t i = 0; i < model.GetItemCount(); ++i) {
      if (model.GetTypeAt(i) != ui::MenuModel::TYPE_SEPARATOR) {
        labels += (labels.empty() ? "" : " | ") +
                  base::UTF16ToUTF8(model.GetLabelAt(i));
      }
    }
    LOG(INFO) << "ArcCore: showing the native context menu: " << labels;
    menu_->Show();
  }

  std::unique_ptr<EngineContextMenu> menu_;
  base::WeakPtrFactory<ContextMenuHolder> weak_factory_{this};

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(ContextMenuHolder);

}  // namespace

void ShowNativeContextMenu(content::RenderFrameHost& render_frame_host,
                           const content::ContextMenuParams& params) {
  content::WebContents* contents =
      content::WebContents::FromRenderFrameHost(&render_frame_host);
  if (!contents) {
    return;
  }
  ContextMenuHolder::CreateForWebContents(contents);
  ContextMenuHolder::FromWebContents(contents)->Request(render_frame_host,
                                                        params);
}

}  // namespace arc
