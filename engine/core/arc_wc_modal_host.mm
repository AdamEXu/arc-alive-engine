#import <Cocoa/Cocoa.h>

#import "arc/core/arc_wc_misc.h"

#include "base/functional/bind.h"
#include "base/memory/weak_ptr.h"
#include "base/observer_list.h"
#include "base/task/single_thread_task_runner.h"
#include "components/web_modal/web_contents_modal_dialog_host.h"
#include "components/web_modal/web_contents_modal_dialog_manager.h"
#include "components/web_modal/web_contents_modal_dialog_manager_delegate.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_user_data.h"
#include "ui/base/mojom/ui_base_types.mojom-shared.h"
#include "ui/gfx/mac/coordinate_conversion.h"
#include "ui/views/widget/widget.h"
#include "ui/views/widget/widget_delegate.h"

namespace arc {
namespace {

// Hosts Chrome's tab-modal dialogs (print preview and other constrained
// dialogs) over an engine tab's view. Chrome attaches and places them through
// a views host widget; the app's window is not one, so views makes them
// top-level windows, which are attached to the tab's window and centred at the
// top of the tab's view here once shown.
class ModalDialogHost
    : public web_modal::WebContentsModalDialogManagerDelegate,
      public web_modal::WebContentsModalDialogHost,
      public content::WebContentsUserData<ModalDialogHost> {
 public:
  ~ModalDialogHost() override {
    for (auto& observer : observers_) {
      observer.OnHostDestroying();
    }
  }

  // web_modal::WebContentsModalDialogManagerDelegate:
  void SetWebContentsBlocked(content::WebContents* web_contents,
                             bool blocked) override {
    SetDimmed(blocked);
    if (blocked) {
      // The dialog's size settles once its contents lays out.
      for (int delay_ms : {0, 300, 1000}) {
        base::SingleThreadTaskRunner::GetCurrentDefault()->PostDelayedTask(
            FROM_HERE,
            base::BindOnce(&ModalDialogHost::PlaceDialogs,
                           weak_factory_.GetWeakPtr()),
            base::Milliseconds(delay_ms));
      }
    }
  }
  web_modal::WebContentsModalDialogHost* GetWebContentsModalDialogHost(
      content::WebContents* web_contents) override {
    return this;
  }

  // web_modal::WebContentsModalDialogHost:
  gfx::NativeView GetHostView() const override {
    return const_cast<ModalDialogHost*>(this)->GetWebContents().GetNativeView();
  }
  gfx::Point GetDialogPosition(const gfx::Size& size) override {
    gfx::Size host = GetMaximumDialogSize();
    return gfx::Point(std::max(0, (host.width() - size.width()) / 2),
                      std::max(0, (host.height() - size.height()) / 2));
  }
  gfx::Size GetMaximumDialogSize() override {
    NSView* view = GetWebContents().GetNativeView().GetNativeNSView();
    return view ? gfx::Size(NSWidth(view.bounds), NSHeight(view.bounds))
                : gfx::Size();
  }
  void AddObserver(web_modal::ModalDialogHostObserver* observer) override {
    observers_.AddObserver(observer);
  }
  void RemoveObserver(web_modal::ModalDialogHostObserver* observer) override {
    observers_.RemoveObserver(observer);
  }

 private:
  explicit ModalDialogHost(content::WebContents* contents)
      : content::WebContentsUserData<ModalDialogHost>(*contents) {}
  friend class content::WebContentsUserData<ModalDialogHost>;

  // Stock dims the page under a tab-modal dialog (integration report 005).
  void SetDimmed(bool dimmed) {
    NSView* page = GetWebContents().GetNativeView().GetNativeNSView();
    NSView* view = page.window.contentView ?: page;
    if (!dimmed || !view) {
      [dim_view_ removeFromSuperview];
      dim_view_ = nil;
      return;
    }
    if (dim_view_.superview == view) {
      return;
    }
    dim_view_ = [[NSView alloc] initWithFrame:view.bounds];
    dim_view_.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    dim_view_.wantsLayer = YES;
    dim_view_.layer.backgroundColor =
        [NSColor colorWithWhite:0 alpha:0.3].CGColor;
    [view addSubview:dim_view_ positioned:NSWindowAbove relativeTo:nil];
  }

  // Centred over the window's content area, as stock places print preview.
  void PlaceDialogs() {
    NSView* view = GetWebContents().GetNativeView().GetNativeNSView();
    NSWindow* window = view.window;
    if (!window) {
      return;
    }
    NSView* content = window.contentView ?: view;
    gfx::Rect host = gfx::ScreenRectFromNSRect([window
        convertRectToScreen:[content convertRect:content.bounds toView:nil]]);
    for (NSWindow* candidate in NSApp.windows) {
      views::Widget* widget =
          views::Widget::GetWidgetForNativeWindow(gfx::NativeWindow(candidate));
      if (!widget || !widget->widget_delegate() ||
          widget->widget_delegate()->GetModalType() !=
              ui::mojom::ModalType::kChild ||
          (candidate.parentWindow && candidate.parentWindow != window)) {
        continue;
      }
      if (!candidate.parentWindow) {
        [window addChildWindow:candidate ordered:NSWindowAbove];
      }
      NSView* frame_view = candidate.contentView.superview ?: candidate.contentView;
      frame_view.wantsLayer = YES;
      frame_view.layer.cornerRadius = 10;
      frame_view.layer.masksToBounds = YES;
      candidate.opaque = NO;
      candidate.backgroundColor = NSColor.clearColor;
      candidate.hasShadow = YES;
      gfx::Size size = widget->GetWindowBoundsInScreen().size();
      size.SetToMin(host.size());
      widget->SetBounds(gfx::Rect(
          host.x() + std::max(0, (host.width() - size.width()) / 2),
          host.y() + std::max(0, (host.height() - size.height()) / 2),
          size.width(), size.height()));
    }
  }

  NSView* __strong dim_view_;
  base::ObserverList<web_modal::ModalDialogHostObserver> observers_;
  base::WeakPtrFactory<ModalDialogHost> weak_factory_{this};

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(ModalDialogHost);

}  // namespace

void AttachModalDialogHost(content::WebContents* contents) {
  auto* manager =
      web_modal::WebContentsModalDialogManager::FromWebContents(contents);
  if (!manager || manager->delegate()) {
    return;
  }
  ModalDialogHost::CreateForWebContents(contents);
  manager->SetDelegate(ModalDialogHost::FromWebContents(contents));
}

bool CanHostModalDialog(content::WebContents* contents) {
  auto* manager =
      web_modal::WebContentsModalDialogManager::FromWebContents(contents);
  NSView* view = contents->GetNativeView().GetNativeNSView();
  return manager && manager->delegate() && view.window != nil;
}

}  // namespace arc
