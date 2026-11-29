#import "arc/core/arc_bundled_extensions.h"

#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/apple/bundle_locations.h"
#include "base/base64.h"
#include "base/command_line.h"
#include "base/files/file_enumerator.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/files/important_file_writer.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/logging.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/one_shot_event.h"
#include "base/scoped_observation.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/supports_user_data.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/values.h"
#include "base/version.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/toolbar/toolbar_actions_model.h"
#include "components/crx_file/id_util.h"
#include "crypto/hash.h"
#include "extensions/browser/crx_installer.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_registry_observer.h"
#include "extensions/browser/extension_system.h"
#include "extensions/browser/install/crx_install_error.h"
#include "extensions/common/extension.h"
#include "extensions/common/mojom/manifest.mojom-shared.h"
#include "third_party/zlib/google/zip.h"

namespace arc {
namespace {

constexpr char kBundledDirSwitch[] = "arc-alive-bundled-extensions-dir";
constexpr char kConfigFile[] = "bundled-extensions.json";
constexpr char kStateFile[] = "ArcAlive Bundled Extensions.json";
constexpr char kTempPrefix[] = "ArcAlive Bundled ";
constexpr char kInstalledVersionKey[] = "installed_version";
constexpr char kRemovedKey[] = "removed";
// Bundled extensions update only with the engine. Chromium's extension updater
// asks the Web Store about any extension without an update URL and skips data:
// URLs, so the installed manifest gets one.
constexpr char kNoUpdateURL[] = "data:,arc-alive-bundled";

struct KnownExtension {
  const char* name;
  const char* public_key;
  std::vector<std::string> other_copies;
};

// The key only fixes the extension id; its private half was never kept.
const KnownExtension& UBlockOrigin() {
  static const base::NoDestructor<KnownExtension> kUBlockOrigin(KnownExtension{
      "ublock-origin",
      "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAtKO36370An/Nf3k6ZxPqmiykuFf0s"
      "eyk+3biNEFkL2R4Nz+Lfnl/cGWPpd1uHv4SNLi1LNJ59lXNFCknaxlB+cO1MyWO0JYScf0LAt"
      "64kqY19Tj6ViVoUnl3//Q68CXYil4eVWe0XXNd0MK8ik5UIog1SKoEgaBydLVSSbyFuB7q2fW"
      "oSFMEJHJVE+QCHzkKZ8rrSkyC5tGuKY9HibGxYdHhu8u+hLbSi9iAv9BFNetR8JgARNaKalfY"
      "3TWC66jTazrmS3GXaTiUOCKKAD2aWErGwHawOugE794vbQDkQajJRCxFXqRJ17s655zCP4R1u"
      "DqKbrrV/C/9fOjcUfdyewIDAQAB",
      // A copy the user installed from the Chrome Web Store or from uBlock
      // Origin's GitHub releases keeps working with its own settings, so the
      // bundled one is not added next to it.
      {"cjpalhdlnbpafiamejdnhcphjbkeiagm", "fkgkibajhfbepljeaefdnfnegdcjomkh"},
  });
  return *kUBlockOrigin;
}

struct Bundled {
  std::string name;
  std::string id;
  std::string public_key;
  base::Version version;
  base::FilePath zip;
  std::string sha256;
  std::string root;
  std::vector<std::string> other_copies;
};

struct Loaded {
  std::vector<Bundled> bundled;
  base::DictValue state;
};

base::FilePath BundledDir() {
  const base::CommandLine* command_line =
      base::CommandLine::ForCurrentProcess();
  if (command_line->HasSwitch(kBundledDirSwitch)) {
    return command_line->GetSwitchValuePath(kBundledDirSwitch);
  }
  return base::apple::FrameworkBundlePath()
      .Append("Resources")
      .Append("bundled-extensions");
}

Loaded Load(const base::FilePath& dir, const base::FilePath& profile_path) {
  Loaded loaded;
  base::FileEnumerator stale(profile_path, false,
                             base::FileEnumerator::DIRECTORIES,
                             std::string(kTempPrefix) + "*");
  for (base::FilePath path = stale.Next(); !path.empty(); path = stale.Next()) {
    base::DeletePathRecursively(path);
  }

  std::string state_json;
  if (base::ReadFileToString(profile_path.Append(kStateFile), &state_json)) {
    if (std::optional<base::DictValue> state =
            base::JSONReader::ReadDict(state_json, base::JSON_PARSE_RFC)) {
      loaded.state = std::move(*state);
    }
  }

  std::string config_json;
  if (!base::ReadFileToString(dir.Append(kConfigFile), &config_json)) {
    return loaded;
  }
  std::optional<base::DictValue> config =
      base::JSONReader::ReadDict(config_json, base::JSON_PARSE_RFC);
  const base::ListValue* entries =
      config ? config->FindList("extensions") : nullptr;
  if (!entries) {
    LOG(ERROR) << "ArcCore: unreadable " << dir.Append(kConfigFile);
    return loaded;
  }
  for (const base::Value& value : *entries) {
    const base::DictValue* entry = value.GetIfDict();
    const std::string* name = entry ? entry->FindString("name") : nullptr;
    const std::string* version = entry ? entry->FindString("version") : nullptr;
    const std::string* file = entry ? entry->FindString("file") : nullptr;
    const std::string* sha256 = entry ? entry->FindString("sha256") : nullptr;
    const std::string* root = entry ? entry->FindString("root") : nullptr;
    if (!name || !version || !file || !sha256 || !root ||
        *name != UBlockOrigin().name || !base::Version(*version).IsValid() ||
        base::FilePath(*file).BaseName().value() != *file) {
      LOG(ERROR) << "ArcCore: skipping an invalid bundled extension entry";
      continue;
    }
    std::optional<std::vector<uint8_t>> key =
        base::Base64Decode(UBlockOrigin().public_key);
    if (!key) {
      continue;
    }
    Bundled bundled;
    bundled.name = *name;
    bundled.id = crx_file::id_util::GenerateId(*key);
    bundled.public_key = UBlockOrigin().public_key;
    bundled.version = base::Version(*version);
    bundled.zip = dir.Append(*file);
    bundled.sha256 = *sha256;
    bundled.root = *root;
    bundled.other_copies = UBlockOrigin().other_copies;
    loaded.bundled.push_back(std::move(bundled));
  }
  return loaded;
}

base::FilePath Unpack(const Bundled& bundled,
                      const base::FilePath& profile_path) {
  std::string zip;
  if (!base::ReadFileToString(bundled.zip, &zip)) {
    LOG(ERROR) << "ArcCore: missing bundled extension " << bundled.zip;
    return base::FilePath();
  }
  if (base::HexEncodeLower(crypto::hash::Sha256(zip)) != bundled.sha256) {
    LOG(ERROR) << "ArcCore: SHA-256 mismatch for " << bundled.zip;
    return base::FilePath();
  }
  base::FilePath temp;
  if (!base::CreateTemporaryDirInDir(profile_path, kTempPrefix, &temp)) {
    return base::FilePath();
  }
  base::FilePath root = temp.AppendASCII(bundled.root);
  base::FilePath manifest_path = root.AppendASCII("manifest.json");
  std::string manifest_json;
  std::optional<base::DictValue> manifest;
  if (zip::Unzip(bundled.zip, temp) &&
      base::ReadFileToString(manifest_path, &manifest_json)) {
    manifest = base::JSONReader::ReadDict(manifest_json, base::JSON_PARSE_RFC);
  }
  const std::string* version =
      manifest ? manifest->FindString("version") : nullptr;
  if (!version || base::Version(*version) != bundled.version) {
    LOG(ERROR) << "ArcCore: bundled extension " << bundled.name
               << " does not have version " << bundled.version.GetString();
    base::DeletePathRecursively(temp);
    return base::FilePath();
  }
  manifest->Remove("key");
  manifest->Set("update_url", kNoUpdateURL);
  std::optional<std::string> rewritten = base::WriteJson(*manifest);
  if (!rewritten || !base::WriteFile(manifest_path, *rewritten)) {
    base::DeletePathRecursively(temp);
    return base::FilePath();
  }
  return root;
}

class BundledExtensions : public base::SupportsUserData::Data,
                          public extensions::ExtensionRegistryObserver {
 public:
  explicit BundledExtensions(Profile* profile)
      : profile_(profile),
        profile_path_(profile->GetPath()),
        task_runner_(base::ThreadPool::CreateSequencedTaskRunner(
            {base::MayBlock(), base::TaskPriority::USER_VISIBLE,
             base::TaskShutdownBehavior::SKIP_ON_SHUTDOWN})) {
    registry_observation_.Observe(extensions::ExtensionRegistry::Get(profile));
    extensions::ExtensionSystem::Get(profile)->ready().Post(
        FROM_HERE, base::BindOnce(&BundledExtensions::OnSystemReady,
                                  weak_factory_.GetWeakPtr()));
  }
  BundledExtensions(const BundledExtensions&) = delete;
  BundledExtensions& operator=(const BundledExtensions&) = delete;
  ~BundledExtensions() override = default;

  static const void* UserDataKey() {
    static const int kKey = 0;
    return &kKey;
  }

  // extensions::ExtensionRegistryObserver:
  void OnExtensionUninstalled(content::BrowserContext* browser_context,
                              const extensions::Extension* extension,
                              extensions::UninstallReason reason) override {
    if (!loaded_) {
      return;
    }
    for (const Bundled& bundled : bundled_) {
      if (bundled.id == extension->id()) {
        state_.EnsureDict(bundled.id)->Set(kRemovedKey, true);
        SaveState();
      }
    }
  }
  void OnShutdown(extensions::ExtensionRegistry* registry) override {
    registry_observation_.Reset();
    profile_ = nullptr;
  }

 private:
  void OnSystemReady() {
    task_runner_->PostTaskAndReplyWithResult(
        FROM_HERE, base::BindOnce(&Load, BundledDir(), profile_path_),
        base::BindOnce(&BundledExtensions::OnLoaded,
                       weak_factory_.GetWeakPtr()));
  }

  void OnLoaded(Loaded loaded) {
    if (!profile_) {
      return;
    }
    loaded_ = true;
    bundled_ = std::move(loaded.bundled);
    state_ = std::move(loaded.state);
    for (const Bundled& bundled : bundled_) {
      Consider(bundled);
    }
  }

  void Consider(const Bundled& bundled) {
    auto* registry = extensions::ExtensionRegistry::Get(profile_);
    base::DictValue* entry = state_.EnsureDict(bundled.id);
    if (entry->FindBool(kRemovedKey).value_or(false)) {
      return;
    }
    const extensions::Extension* installed =
        registry->GetInstalledExtension(bundled.id);
    if (!installed) {
      if (entry->FindString(kInstalledVersionKey)) {
        entry->Set(kRemovedKey, true);
        SaveState();
        return;
      }
      for (const std::string& other : bundled.other_copies) {
        if (registry->GetInstalledExtension(other)) {
          LOG(WARNING) << "ArcCore: not installing bundled " << bundled.name
                       << " next to the installed copy " << other;
          return;
        }
      }
      Install(bundled, /*update=*/false);
      return;
    }
    if (installed->version() < bundled.version) {
      Install(bundled, /*update=*/true);
      return;
    }
    const std::string* recorded = entry->FindString(kInstalledVersionKey);
    if (!recorded || *recorded != installed->VersionString()) {
      entry->Set(kInstalledVersionKey, installed->VersionString());
      SaveState();
    }
  }

  void Install(const Bundled& bundled, bool update) {
    task_runner_->PostTaskAndReplyWithResult(
        FROM_HERE, base::BindOnce(&Unpack, bundled, profile_path_),
        base::BindOnce(&BundledExtensions::OnUnpacked,
                       weak_factory_.GetWeakPtr(), bundled, update));
  }

  void OnUnpacked(const Bundled& bundled,
                  bool update,
                  const base::FilePath& root) {
    if (root.empty()) {
      return;
    }
    base::FilePath temp = root.DirName();
    if (!profile_) {
      task_runner_->PostTask(
          FROM_HERE, base::BindOnce(base::IgnoreResult(&base::DeletePathRecursively), temp));
      return;
    }
    scoped_refptr<extensions::CrxInstaller> installer =
        extensions::CrxInstaller::CreateSilent(profile_);
    installer->set_install_source(extensions::mojom::ManifestLocation::kInternal);
    installer->set_creation_flags(
        extensions::Extension::WAS_INSTALLED_BY_DEFAULT);
    installer->set_expected_id(bundled.id);
    installer->set_expected_version(bundled.version,
                                    /*fail_install_if_unexpected=*/true);
    installer->set_install_immediately(true);
    installer->AddInstallerCallback(
        base::BindOnce(&BundledExtensions::OnInstalled,
                       weak_factory_.GetWeakPtr(), bundled, update, temp));
    if (update) {
      installer->UpdateExtensionFromUnpackedCrx(bundled.id, bundled.public_key,
                                                root);
    } else {
      installer->InstallUnpackedCrx(bundled.id, bundled.public_key, root);
    }
  }

  void OnInstalled(const Bundled& bundled,
                   bool update,
                   const base::FilePath& temp,
                   const std::optional<extensions::CrxInstallError>& error) {
    task_runner_->PostTask(
        FROM_HERE,
        base::BindOnce(base::IgnoreResult(&base::DeletePathRecursively), temp));
    if (error) {
      LOG(ERROR) << "ArcCore: installing bundled " << bundled.name << " "
                 << bundled.version.GetString()
                 << " failed: " << base::UTF16ToUTF8(error->message());
      return;
    }
    if (!profile_) {
      return;
    }
    state_.EnsureDict(bundled.id)
        ->Set(kInstalledVersionKey, bundled.version.GetString());
    SaveState();
    if (!update) {
      ToolbarActionsModel* model = ToolbarActionsModel::Get(profile_);
      if (model && model->actions_initialized() &&
          model->HasAction(bundled.id) && !model->IsActionPinned(bundled.id)) {
        model->SetActionVisibility(bundled.id, true);
      }
    }
  }

  void SaveState() {
    std::optional<std::string> json = base::WriteJsonWithOptions(
        state_, base::JSONWriter::OPTIONS_PRETTY_PRINT);
    if (!json) {
      return;
    }
    task_runner_->PostTask(
        FROM_HERE,
        base::BindOnce(
            [](const base::FilePath& path, const std::string& data) {
              base::ImportantFileWriter::WriteFileAtomically(path, data);
            },
            profile_path_.Append(kStateFile), std::move(*json)));
  }

  raw_ptr<Profile> profile_;
  const base::FilePath profile_path_;
  scoped_refptr<base::SequencedTaskRunner> task_runner_;
  bool loaded_ = false;
  std::vector<Bundled> bundled_;
  base::DictValue state_;
  base::ScopedObservation<extensions::ExtensionRegistry,
                          extensions::ExtensionRegistryObserver>
      registry_observation_{this};
  base::WeakPtrFactory<BundledExtensions> weak_factory_{this};
};

}  // namespace

void StartBundledExtensions(Profile* profile) {
  if (!profile || !profile->IsRegularProfile() ||
      profile->GetUserData(BundledExtensions::UserDataKey()) ||
      !extensions::ExtensionSystem::Get(profile)) {
    return;
  }
  profile->SetUserData(BundledExtensions::UserDataKey(),
                       std::make_unique<BundledExtensions>(profile));
}

}  // namespace arc
