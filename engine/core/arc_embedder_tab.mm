#import "arc/core/arc_embedder_tab.h"

#include <optional>

#include "base/callback_list.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/tabs/public/tab_features.h"
#include "components/split_tabs/split_tab_id.h"
#include "components/tab_groups/tab_group_id.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "ui/base/unowned_user_data/unowned_user_data_host.h"

namespace arc {

namespace {

// Registered as the contents' tab (TabLookupFromWebContents) because most
// helpers are now reached through TabInterface::MaybeGetFromContents. There
// is no BrowserWindowInterface; activation follows the contents' visibility.
class EmbedderTabImpl final : public EmbedderTab,
                              public tabs::TabInterface,
                              public content::WebContentsObserver {
 public:
  explicit EmbedderTabImpl(content::WebContents* contents)
      : content::WebContentsObserver(contents),
        contents_(contents),
        visible_(contents->GetVisibility() != content::Visibility::HIDDEN) {
    tabs::TabLookupFromWebContents::CreateForWebContents(contents, this);
    features_ = std::make_unique<tabs::TabFeatures>();
    features_->InitForEmbedder(
        *this, Profile::FromBrowserContext(contents->GetBrowserContext()));
  }

  EmbedderTabImpl(const EmbedderTabImpl&) = delete;
  EmbedderTabImpl& operator=(const EmbedderTabImpl&) = delete;

  ~EmbedderTabImpl() override {
    // Helpers look the tab up while they are destroyed, and must see
    // GetTabFeatures() return null by then, as with tabs::TabModel.
    features_.reset();
    contents_->RemoveUserData(tabs::TabLookupFromWebContents::UserDataKey());
  }

  // tabs::TabInterface:
  base::WeakPtr<tabs::TabInterface> GetWeakPtr() override {
    return weak_factory_.GetWeakPtr();
  }
  content::WebContents* GetContents() const override { return contents_; }
  void LoadIfNeeded() override { contents_->GetController().LoadIfNecessary(); }
  std::u16string GetTitle() const override { return contents_->GetTitle(); }
  GURL GetURL() const override { return contents_->GetLastCommittedURL(); }
  base::Time GetLastActiveTime() const override {
    return contents_->GetLastActiveTime();
  }
  Profile* GetProfile() const override {
    return Profile::FromBrowserContext(contents_->GetBrowserContext());
  }
  void Close() override { contents_->ClosePage(); }
  base::CallbackListSubscription RegisterWillDiscardContents(
      WillDiscardContentsCallback callback) override {
    return {};
  }
  bool IsActivated() const override { return visible_; }
  base::CallbackListSubscription RegisterDidActivate(
      DidActivateCallback callback) override {
    return did_activate_.Add(std::move(callback));
  }
  base::CallbackListSubscription RegisterWillDeactivate(
      WillDeactivateCallback callback) override {
    return will_deactivate_.Add(std::move(callback));
  }
  bool IsVisible() const override { return visible_; }
  bool IsSelected() const override { return visible_; }
  base::CallbackListSubscription RegisterDidBecomeVisible(
      DidBecomeVisibleCallback callback) override {
    return did_become_visible_.Add(std::move(callback));
  }
  base::CallbackListSubscription RegisterWillBecomeHidden(
      WillBecomeHiddenCallback callback) override {
    return will_become_hidden_.Add(std::move(callback));
  }
  base::CallbackListSubscription RegisterWillDetach(
      WillDetach callback) override {
    return {};
  }
  base::CallbackListSubscription RegisterDidInsert(
      DidInsertCallback callback) override {
    return {};
  }
  base::CallbackListSubscription RegisterPinnedStateChanged(
      PinnedStateChangedCallback callback) override {
    return {};
  }
  base::CallbackListSubscription RegisterGroupChanged(
      GroupChangedCallback callback) override {
    return {};
  }
  base::CallbackListSubscription RegisterSplitChanged(
      SplitChangedCallback callback) override {
    return {};
  }
  base::CallbackListSubscription RegisterBlockedStateChanged(
      BlockedStateChangedCallback callback) override {
    return {};
  }
  bool CanShowModalUI() const override { return !showing_modal_ui_; }
  std::unique_ptr<tabs::ScopedTabModalUI> ShowModalUI() override {
    return std::make_unique<ScopedModalUI>(this);
  }
  base::CallbackListSubscription RegisterModalUIChanged(
      TabInterfaceCallback callback) override {
    return modal_ui_changed_.Add(std::move(callback));
  }
  bool IsInNormalWindow() const override { return false; }
  BrowserWindowInterface* GetBrowserWindowInterface() override {
    return nullptr;
  }
  const BrowserWindowInterface* GetBrowserWindowInterface() const override {
    return nullptr;
  }
  tabs::TabFeatures* GetTabFeatures() override { return features_.get(); }
  const tabs::TabFeatures* GetTabFeatures() const override {
    return features_.get();
  }
  bool IsPinned() const override { return false; }
  bool IsBlocked() const override { return false; }
  bool IsSplit() const override { return false; }
  std::optional<tab_groups::TabGroupId> GetGroup() const override {
    return std::nullopt;
  }
  std::optional<split_tabs::SplitTabId> GetSplit() const override {
    return std::nullopt;
  }
  tabs::TabCollection* GetParentCollection(
      base::PassKey<tabs::TabCollection>) const override {
    return nullptr;
  }
  const tabs::TabCollection* GetParentCollection() const override {
    return nullptr;
  }
  void OnReparented(tabs::TabCollection* parent,
                    base::PassKey<tabs::TabCollection>) override {}
  void OnAncestorChanged(base::PassKey<tabs::TabCollection>) override {}
  ui::UnownedUserDataHost& GetUnownedUserDataHost() override {
    return unowned_user_data_host_;
  }
  const ui::UnownedUserDataHost& GetUnownedUserDataHost() const override {
    return unowned_user_data_host_;
  }

  // content::WebContentsObserver:
  void OnVisibilityChanged(content::Visibility visibility) override {
    const bool visible = visibility != content::Visibility::HIDDEN;
    if (visible == visible_) {
      return;
    }
    if (visible) {
      visible_ = true;
      did_become_visible_.Notify(this);
      did_activate_.Notify(this);
    } else {
      will_deactivate_.Notify(this);
      will_become_hidden_.Notify(this);
      visible_ = false;
    }
  }

 private:
  class ScopedModalUI : public tabs::ScopedTabModalUI {
   public:
    explicit ScopedModalUI(EmbedderTabImpl* tab)
        : tab_(tab->weak_factory_.GetWeakPtr()) {
      tab->SetShowingModalUI(true);
    }
    ~ScopedModalUI() override {
      if (tab_) {
        tab_->SetShowingModalUI(false);
      }
    }

   private:
    base::WeakPtr<EmbedderTabImpl> tab_;
  };

  void SetShowingModalUI(bool showing) {
    showing_modal_ui_ = showing;
    modal_ui_changed_.Notify(this);
  }

  using TabCallbackList = base::RepeatingCallbackList<void(TabInterface*)>;

  const raw_ptr<content::WebContents> contents_;
  bool visible_;
  bool showing_modal_ui_ = false;
  TabCallbackList did_activate_;
  TabCallbackList will_deactivate_;
  TabCallbackList did_become_visible_;
  TabCallbackList will_become_hidden_;
  TabCallbackList modal_ui_changed_;
  ui::UnownedUserDataHost unowned_user_data_host_;
  std::unique_ptr<tabs::TabFeatures> features_;
  base::WeakPtrFactory<EmbedderTabImpl> weak_factory_{this};
};

}  // namespace

// static
std::unique_ptr<EmbedderTab> EmbedderTab::Create(
    content::WebContents* contents) {
  if (!contents || tabs::TabInterface::MaybeGetFromContents(contents)) {
    return nullptr;
  }
  return std::make_unique<EmbedderTabImpl>(contents);
}

}  // namespace arc
