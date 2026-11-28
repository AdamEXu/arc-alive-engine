#include "arc/core/arc_test_select_file.h"

#include <memory>
#include <string>
#include <string_view>
#include <utility>

#include "base/command_line.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/string_util.h"
#include "base/task/single_thread_task_runner.h"
#include "ui/shell_dialogs/select_file_dialog_factory.h"
#include "ui/shell_dialogs/select_file_dialog_mac.h"
#include "ui/shell_dialogs/select_file_policy.h"
#include "ui/shell_dialogs/selected_file_info.h"

namespace arc {
namespace {

constexpr char kTestSelectFileSwitch[] = "arc-alive-test-select-file";

enum class TestSelectFileAction {
  kReal,
  kCancel,
  kSelect,
};

struct TestSelectFileChoice {
  TestSelectFileAction action = TestSelectFileAction::kReal;
  base::FilePath path;
};

base::FilePath TestControlFilePath() {
  if (!base::CommandLine::InitializedForCurrentProcess()) {
    return base::FilePath();
  }
  return base::CommandLine::ForCurrentProcess()->GetSwitchValuePath(
      kTestSelectFileSwitch);
}

TestSelectFileChoice ReadTestSelectFileChoice() {
  base::FilePath control_path = TestControlFilePath();
  if (control_path.empty()) {
    return {};
  }
  std::string contents;
  if (!base::ReadFileToString(control_path, &contents)) {
    return {};
  }
  std::string_view action =
      base::TrimWhitespaceASCII(contents, base::TRIM_ALL);
  if (action.empty() || action == "real") {
    return {};
  }
  if (action == "cancel") {
    return {TestSelectFileAction::kCancel, base::FilePath()};
  }
  base::FilePath selected_path(action);
  if (selected_path.IsAbsolute()) {
    return {TestSelectFileAction::kSelect, selected_path};
  }
  LOG(ERROR) << "ArcCore: invalid " << kTestSelectFileSwitch
             << " control action; cancelling the file dialog";
  return {TestSelectFileAction::kCancel, base::FilePath()};
}

class TestSelectFileDialog final : public ui::SelectFileDialog {
 public:
  TestSelectFileDialog(TestSelectFileChoice choice,
                       Listener* listener,
                       std::unique_ptr<ui::SelectFilePolicy> policy)
      : ui::SelectFileDialog(listener, std::move(policy)),
        choice_(std::move(choice)) {}

  TestSelectFileDialog(const TestSelectFileDialog&) = delete;
  TestSelectFileDialog& operator=(const TestSelectFileDialog&) = delete;

  bool IsRunning(gfx::NativeWindow owning_window) const override {
    return running_ && owning_window_ == owning_window;
  }

  void ListenerDestroyed() override {
    listener_ = nullptr;
  }

 protected:
  ~TestSelectFileDialog() override = default;

  void SelectFileImpl(
      Type type,
      const std::u16string& title,
      const base::FilePath& default_path,
      const FileTypeInfo* file_types,
      int file_type_index,
      const base::FilePath::StringType& default_extension,
      gfx::NativeWindow owning_window,
      const GURL* caller) override {
    (void)type;
    (void)title;
    (void)default_path;
    (void)default_extension;
    (void)caller;
    running_ = true;
    owning_window_ = owning_window;
    has_multiple_file_type_choices_ =
        file_types ? file_types->extensions.size() > 1 : true;
    int selected_index = file_type_index ? file_type_index : 1;
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE,
        base::BindOnce(&TestSelectFileDialog::Complete,
                       weak_factory_.GetWeakPtr(), selected_index));
  }

  bool HasMultipleFileTypeChoicesImpl() override {
    return has_multiple_file_type_choices_;
  }

 private:
  void Complete(int selected_index) {
    running_ = false;
    ui::SelectFileDialog::Listener* listener = listener_;
    if (!listener) {
      return;
    }
    if (choice_.action == TestSelectFileAction::kCancel) {
      listener->FileSelectionCanceled();
      return;
    }
    listener->FileSelected(ui::SelectedFileInfo(choice_.path), selected_index);
  }

  TestSelectFileChoice choice_;
  bool running_ = false;
  gfx::NativeWindow owning_window_;
  bool has_multiple_file_type_choices_ = false;
  base::WeakPtrFactory<TestSelectFileDialog> weak_factory_{this};
};

class TestSelectFileDialogFactory final : public ui::SelectFileDialogFactory {
 public:
  ui::SelectFileDialog* Create(
      ui::SelectFileDialog::Listener* listener,
      std::unique_ptr<ui::SelectFilePolicy> policy) override {
    TestSelectFileChoice choice = ReadTestSelectFileChoice();
    if (choice.action == TestSelectFileAction::kReal) {
      return new ui::SelectFileDialogImpl(listener, std::move(policy));
    }
    return new TestSelectFileDialog(std::move(choice), listener,
                                    std::move(policy));
  }
};

}  // namespace

void InstallTestSelectFileDialogFactory() {
  if (!base::CommandLine::InitializedForCurrentProcess() ||
      !base::CommandLine::ForCurrentProcess()->HasSwitch(
          kTestSelectFileSwitch)) {
    return;
  }
  LOG(WARNING) << "ArcCore: test file dialog control installed from --"
               << kTestSelectFileSwitch;
  ui::SelectFileDialog::SetFactory(
      std::make_unique<TestSelectFileDialogFactory>());
}

}  // namespace arc
