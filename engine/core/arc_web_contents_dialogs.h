#ifndef ARC_CORE_ARC_WEB_CONTENTS_DIALOGS_H_
#define ARC_CORE_ARC_WEB_CONTENTS_DIALOGS_H_

#include <map>
#include <string>
#include <vector>

#include "base/functional/callback.h"
#include "content/public/browser/javascript_dialog_manager.h"

namespace arc {

// Routes JavaScript dialogs of engine web contents to the app's UI delegate.
class JavaScriptDialogManager : public content::JavaScriptDialogManager {
 public:
  static JavaScriptDialogManager* GetInstance();

  JavaScriptDialogManager();
  JavaScriptDialogManager(const JavaScriptDialogManager&) = delete;
  JavaScriptDialogManager& operator=(const JavaScriptDialogManager&) = delete;
  ~JavaScriptDialogManager() override;

  // content::JavaScriptDialogManager:
  void RunJavaScriptDialog(content::WebContents* web_contents,
                           content::RenderFrameHost* render_frame_host,
                           content::JavaScriptDialogType dialog_type,
                           const std::u16string& message_text,
                           const std::u16string& default_prompt_text,
                           DialogClosedCallback callback,
                           bool* did_suppress_message) override;
  void RunBeforeUnloadDialog(content::WebContents* web_contents,
                             content::RenderFrameHost* render_frame_host,
                             bool is_reload,
                             DialogClosedCallback callback) override;
  bool HandleJavaScriptDialog(content::WebContents* web_contents,
                              bool accept,
                              const std::u16string* prompt_override) override;
  void CancelDialogs(content::WebContents* web_contents,
                     bool reset_state) override;

  void WebContentsDestroyed(content::WebContents* web_contents);

 private:
  struct PendingDialog {
    int id;
    DialogClosedCallback callback;
    bool before_unload;
  };

  void Finish(content::WebContents* web_contents,
              int id,
              bool success,
              const std::u16string& input);
  void NotifyClosed(content::WebContents* web_contents, bool before_unload);

  int next_dialog_id_ = 0;
  std::map<content::WebContents*, std::vector<PendingDialog>> pending_;
};

}  // namespace arc

#endif  // ARC_CORE_ARC_WEB_CONTENTS_DIALOGS_H_
