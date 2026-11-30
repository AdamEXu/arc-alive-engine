#import "arc/core/arc_bundled_extensions.h"

#include <algorithm>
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
#include "base/functional/callback_helpers.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/logging.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/one_shot_event.h"
#include "base/scoped_observation.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/strcat.h"
#include "base/strings/utf_string_conversions.h"
#include "base/supports_user_data.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/types/expected.h"
#include "base/values.h"
#include "base/version.h"
#include "chrome/browser/extensions/api/developer_private/developer_private_api.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/toolbar/toolbar_actions_model.h"
#include "chrome/common/extensions/api/developer_private.h"
#include "components/crx_file/id_util.h"
#include "components/value_store/value_store.h"
#include "crypto/hash.h"
#include "extensions/browser/api/storage/settings_namespace.h"
#include "extensions/browser/api/storage/storage_frontend.h"
#include "extensions/browser/crx_installer.h"
#include "extensions/browser/disable_reason.h"
#include "extensions/browser/extension_prefs.h"
#include "extensions/browser/extension_registrar.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_registry_observer.h"
#include "extensions/browser/extension_system.h"
#include "extensions/browser/install/crx_install_error.h"
#include "extensions/browser/management_policy.h"
#include "extensions/browser/uninstall_reason.h"
#include "extensions/common/extension.h"
#include "extensions/common/manifest.h"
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
constexpr char kSkippedKey[] = "skipped";
constexpr char kUBlockLiteKey[] = "ublock_lite";
constexpr char kUBlockLiteId[] = "ddkjiahejlhfcafbddmgiahcphecmpfh";
constexpr char kMigrationKey[] = "migration";
constexpr char kStatusKey[] = "status";
constexpr char kFromKey[] = "from";
constexpr char kEnabledKey[] = "enabled";
constexpr char kStarted[] = "started";
constexpr char kInstalled[] = "installed";
constexpr char kTestOtherCopiesSwitch[] = "arc-alive-test-other-ublock-ids";
constexpr char kTestWebStoreCopiesSwitch[] = "arc-alive-test-webstore-ublock-ids";
constexpr char kTestMV2DisableSwitch[] = "arc-alive-test-mv2-disable-ids";
constexpr char kTestFailMigrationSwitch[] = "arc-alive-test-fail-ublock-migration";
// Bundled extensions update only with the engine. Chromium's extension updater
// asks the Web Store about any extension without an update URL and skips data:
// URLs, so the installed manifest gets one.
constexpr char kNoUpdateURL[] = "data:,arc-alive-bundled";

struct KnownExtension {
  const char* name;
  const char* public_key;
  std::vector<std::string> other_copies;
  std::vector<std::string> migrate_from;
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
      // uBlock Origin's GitHub release CRX, Edge Add-ons. Copies under any
      // other id are recognized by IsUBlockOrigin().
      {"fkgkibajhfbepljeaefdnfnegdcjomkh", "odfafepnkmbhccpbejgmiehpchacaeak"},
      // The Chrome Web Store copy can no longer update, so it is replaced.
      {"cjpalhdlnbpafiamejdnhcphjbkeiagm"},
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
  std::vector<std::string> migrate_from;
};

struct Loaded {
  std::vector<Bundled> bundled;
  base::DictValue state;
  std::optional<std::string> command_line_copy;
};

bool IsUBlockOriginManifest(const std::string& name,
                            const base::DictValue& manifest) {
  if (name != "uBlock Origin") {
    return false;
  }
  const std::string* author = manifest.FindString("author");
  if (!author || !base::StartsWith(*author, "Raymond Hill")) {
    return false;
  }
  for (const char* action : {"browser_action", "action"}) {
    const std::string* title =
        manifest.FindStringByDottedPath(base::StrCat({action, ".default_title"}));
    if (title && *title == "uBlock Origin") {
      return true;
    }
  }
  return false;
}

bool IsUBlockOrigin(const extensions::Extension& extension) {
  return IsUBlockOriginManifest(extension.name(),
                                extension.manifest()->available_values());
}

// --load-extension copies may still be loading when the bundled copy is
// considered, so their manifests are read directly.
std::optional<std::string> FindCommandLineCopy() {
  const base::CommandLine* command_line =
      base::CommandLine::ForCurrentProcess();
  if (!command_line->HasSwitch("load-extension")) {
    return std::nullopt;
  }
  for (const std::string& path : base::SplitString(
           command_line->GetSwitchValueNative("load-extension"), ",",
           base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY)) {
    std::string json;
    if (!base::ReadFileToString(
            base::FilePath(path).Append("manifest.json"), &json)) {
      continue;
    }
    std::optional<base::DictValue> manifest =
        base::JSONReader::ReadDict(json, base::JSON_PARSE_RFC);
    const std::string* name = manifest ? manifest->FindString("name") : nullptr;
    if (name && IsUBlockOriginManifest(*name, *manifest)) {
      return base::StrCat(
          {"uBlock Origin is loaded from the command line from ", path});
    }
  }
  return std::nullopt;
}

bool IsMigrationStatus(const base::DictValue* migration, const char* status) {
  const std::string* value =
      migration ? migration->FindString(kStatusKey) : nullptr;
  return value && *value == status;
}

std::string DescribeCopy(const extensions::Extension& extension,
                         bool known_id = true) {
  return base::StrCat({"uBlock Origin ", extension.VersionString(),
                       " is already installed as ", extension.id(),
                       known_id ? " (store id)" : " (matched by manifest)"});
}

std::vector<std::string> IdsWithTestSwitch(std::vector<std::string> ids,
                                           const char* test_switch) {
  const base::CommandLine* command_line =
      base::CommandLine::ForCurrentProcess();
  if (command_line->HasSwitch(test_switch)) {
    for (const std::string& id :
         base::SplitString(command_line->GetSwitchValueASCII(test_switch), ",",
                           base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY)) {
      ids.push_back(id);
    }
  }
  return ids;
}

std::vector<std::string> MigrateFromIds(const Bundled& bundled) {
  return IdsWithTestSwitch(bundled.migrate_from, kTestWebStoreCopiesSwitch);
}

const extensions::Extension* FindMigratableCopy(
    const extensions::ExtensionRegistry& registry,
    const Bundled& bundled) {
  for (const std::string& id : MigrateFromIds(bundled)) {
    if (const extensions::Extension* extension =
            registry.GetInstalledExtension(id)) {
      return extension;
    }
  }
  return nullptr;
}

bool IsRunnable(const extensions::ExtensionRegistry& registry,
                const std::string& id) {
  return registry.enabled_extensions().Contains(id) ||
         registry.terminated_extensions().Contains(id);
}

// Store copies count enabled or disabled; a copy matched only by its manifest
// counts only while it is on.
std::optional<std::string> FindOtherCopy(
    const extensions::ExtensionRegistry& registry,
    const Bundled& bundled) {
  std::vector<std::string> ids =
      IdsWithTestSwitch(bundled.other_copies, kTestOtherCopiesSwitch);
  std::vector<std::string> migratable = MigrateFromIds(bundled);
  for (const auto& extension : registry.GenerateInstalledExtensionsSet()) {
    if (extension->id() == bundled.id ||
        std::ranges::contains(migratable, extension->id())) {
      continue;
    }
    if (std::ranges::contains(ids, extension->id())) {
      return DescribeCopy(*extension, /*known_id=*/true);
    }
    if (IsUBlockOrigin(*extension) && IsRunnable(registry, extension->id())) {
      return DescribeCopy(*extension, /*known_id=*/false);
    }
  }
  return std::nullopt;
}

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

  loaded.command_line_copy = FindCommandLineCopy();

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
    bundled.migrate_from = UBlockOrigin().migrate_from;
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

using StoreResult = base::expected<base::DictValue, std::string>;
using StoreWork = base::OnceCallback<StoreResult(value_store::ValueStore*)>;

void RunWithStore(Profile* profile,
                  scoped_refptr<const extensions::Extension> extension,
                  extensions::settings_namespace::Namespace settings_namespace,
                  StoreWork work,
                  base::OnceCallback<void(StoreResult)> reply) {
  extensions::StorageFrontend::Get(profile)->RunWithStorage(
      std::move(extension), settings_namespace,
      base::BindOnce(
          [](StoreWork work, scoped_refptr<base::SequencedTaskRunner> runner,
             base::OnceCallback<void(StoreResult)> reply,
             value_store::ValueStore* store) {
            runner->PostTask(FROM_HERE,
                             base::BindOnce(std::move(reply),
                                            std::move(work).Run(store)));
          },
          std::move(work), base::SequencedTaskRunner::GetCurrentDefault(),
          std::move(reply)));
}

StoreResult ReadStore(value_store::ValueStore* store) {
  value_store::ValueStore::ReadResult result = store->Get();
  if (!result.status().ok()) {
    return base::unexpected("reading failed: " + result.status().message);
  }
  return result.PassSettings();
}

StoreResult ClearStore(value_store::ValueStore* store) {
  value_store::ValueStore::WriteResult result = store->Clear();
  if (!result.status().ok()) {
    return base::unexpected("clearing failed: " + result.status().message);
  }
  return base::DictValue();
}

StoreResult WriteStore(base::DictValue values,
                       bool simulate_failure,
                       value_store::ValueStore* store) {
  if (StoreResult cleared = ClearStore(store); !cleared.has_value()) {
    return cleared;
  }
  constexpr value_store::ValueStore::WriteOptions kOptions =
      value_store::ValueStore::IGNORE_QUOTA |
      value_store::ValueStore::NO_GENERATE_CHANGES;
  if (simulate_failure) {
    base::DictValue half;
    size_t count = 0;
    for (const auto [key, value] : values) {
      if (count++ % 2 == 0) {
        half.Set(key, value.Clone());
      }
    }
    store->Set(kOptions, half);
    return base::unexpected(base::StrCat(
        {"simulated failure after writing ", base::NumberToString(half.size()),
         " of ", base::NumberToString(values.size()), " keys"}));
  }
  value_store::ValueStore::WriteResult written = store->Set(kOptions, values);
  if (!written.status().ok()) {
    return base::unexpected("writing failed: " + written.status().message);
  }
  StoreResult copy = ReadStore(store);
  if (!copy.has_value()) {
    return copy;
  }
  if (*copy != values) {
    return base::unexpected(base::StrCat(
        {"the copy differs from the original (", base::NumberToString(copy->size()),
         " of ", base::NumberToString(values.size()), " keys)"}));
  }
  return base::DictValue();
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
    command_line_copy_ = std::move(loaded.command_line_copy);
    auto* registry = extensions::ExtensionRegistry::Get(profile_);
    for (const std::string& id : IdsWithTestSwitch({}, kTestMV2DisableSwitch)) {
      if (registry->enabled_extensions().Contains(id)) {
        extensions::ExtensionRegistrar::Get(profile_)->DisableExtension(
            id, {extensions::disable_reason::DISABLE_UNSUPPORTED_MANIFEST_VERSION});
      }
    }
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
      const base::DictValue* migration = entry->FindDict(kMigrationKey);
      if (IsMigrationStatus(migration, kStarted)) {
        FailMigration(bundled, "interrupted before the bundled copy was installed");
        return;
      }
      std::optional<std::string> other = FindOtherCopy(*registry, bundled);
      if (!other) {
        other = command_line_copy_;
      }
      const extensions::Extension* migratable =
          FindMigratableCopy(*registry, bundled);
      if (migratable && !other && !migration &&
          !extensions::ExtensionSystem::Get(profile_)
               ->management_policy()
               ->MustRemainInstalled(migratable, nullptr)) {
        Migrate(bundled, migratable);
        return;
      }
      if (entry->FindString(kSkippedKey)) {
        return;
      }
      if (!other && migratable) {
        other = DescribeCopy(*migratable);
      }
      if (other) {
        LOG(WARNING) << "ArcCore: not installing bundled " << bundled.name
                     << ": " << *other;
        entry->Set(kSkippedKey, *other);
        SaveState();
        return;
      }
      Install(bundled, /*update=*/false);
      return;
    }
    if (const base::DictValue* migration = entry->FindDict(kMigrationKey);
        IsMigrationStatus(migration, kInstalled) ||
        IsMigrationStatus(migration, kStarted)) {
      CompleteMigration(bundled);
    }
    if (entry->FindString(kSkippedKey)) {
      return;
    }
    MarkReviewed(bundled.id);
    HandleUBlockLite(bundled,
                     registry->enabled_extensions().Contains(bundled.id));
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

  // Safety Check flags every extension that does not update from the Web
  // Store as off-store. Recording the off-store warning as already reviewed,
  // as its Keep button does, clears only that level for this id: malware,
  // policy and unwanted-software findings still show.
  void MarkReviewed(const std::string& id) {
    namespace developer = extensions::api::developer_private;
    auto* prefs = extensions::ExtensionPrefs::Get(profile_);
    int acknowledged = 0;
    prefs->ReadPrefAsInteger(
        id, extensions::kPrefAcknowledgeSafetyCheckWarningReason, &acknowledged);
    if (acknowledged ==
        static_cast<int>(developer::SafetyCheckWarningReason::kNone)) {
      prefs->SetIntegerPref(
          id, extensions::kPrefAcknowledgeSafetyCheckWarningReason,
          static_cast<int>(developer::SafetyCheckWarningReason::kOffstore));
    }
  }

  // Decided once per profile, the first time the bundled copy is present.
  void HandleUBlockLite(const Bundled& bundled, bool bundled_enabled) {
    base::DictValue* entry = state_.EnsureDict(bundled.id);
    if (entry->FindString(kUBlockLiteKey)) {
      return;
    }
    auto* registry = extensions::ExtensionRegistry::Get(profile_);
    const char* outcome = "not installed";
    if (registry->GetInstalledExtension(kUBlockLiteId)) {
      if (!registry->enabled_extensions().Contains(kUBlockLiteId)) {
        outcome = "already off";
      } else if (!bundled_enabled) {
        outcome = "left on";
      } else {
        extensions::ExtensionRegistrar::Get(profile_)->DisableExtension(
            kUBlockLiteId, {extensions::disable_reason::DISABLE_USER_ACTION});
        outcome = "disabled";
      }
    }
    entry->Set(kUBlockLiteKey, outcome);
    SaveState();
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
    if (!profile_) {
      return;
    }
    const base::DictValue* migration =
        state_.EnsureDict(bundled.id)->FindDict(kMigrationKey);
    bool migrating = !update && IsMigrationStatus(migration, kStarted);
    if (error) {
      std::string message = base::UTF16ToUTF8(error->message());
      LOG(ERROR) << "ArcCore: installing bundled " << bundled.name << " "
                 << bundled.version.GetString() << " failed: " << message;
      if (migrating) {
        FailMigration(bundled, "installing the bundled copy failed: " + message);
      }
      return;
    }
    state_.EnsureDict(bundled.id)
        ->Set(kInstalledVersionKey, bundled.version.GetString());
    SaveState();
    MarkReviewed(bundled.id);
    if (migrating) {
      state_.EnsureDict(bundled.id)
          ->EnsureDict(kMigrationKey)
          ->Set(kStatusKey, kInstalled);
      SaveState();
      CompleteMigration(bundled);
      return;
    }
    if (!update) {
      HandleUBlockLite(bundled, /*bundled_enabled=*/true);
      ToolbarActionsModel* model = ToolbarActionsModel::Get(profile_);
      if (model && model->actions_initialized() &&
          model->HasAction(bundled.id) && !model->IsActionPinned(bundled.id)) {
        model->SetActionVisibility(bundled.id, true);
      }
    }
  }

  // Everything uBlock Origin keeps (settings, filter list selection, My
  // filters, My rules, trusted sites, per-site switches, hidden settings and
  // its cached lists) is in chrome.storage.local; its IndexedDB and Cache API
  // stores only mirror the cache. storage.sync holds its cloud backups. Both
  // are copied through the extension storage backend before the bundled copy
  // first starts, so uBlock Origin sees what an in-place update would leave.
  void Migrate(const Bundled& bundled, const extensions::Extension* from) {
    auto* prefs = extensions::ExtensionPrefs::Get(profile_);
    base::ListValue reasons;
    for (extensions::disable_reason::DisableReason reason :
         prefs->GetDisableReasons(from->id())) {
      reasons.Append(static_cast<int>(reason));
    }
    bool user_disabled = prefs->HasDisableReason(
        from->id(), extensions::disable_reason::DISABLE_USER_ACTION);
    base::DictValue record;
    record.Set(kStatusKey, kStarted);
    record.Set(kFromKey, from->id());
    record.Set("from_version", from->VersionString());
    record.Set("from_disable_reasons", std::move(reasons));
    record.Set("from_pinned", std::ranges::contains(prefs->GetPinnedExtensions(),
                                                    from->id()));
    record.Set(kEnabledKey, !user_disabled);
    base::DictValue* entry = state_.EnsureDict(bundled.id);
    entry->Remove(kSkippedKey);
    entry->Set(kMigrationKey, std::move(record));
    SaveState();
    LOG(WARNING) << "ArcCore: replacing uBlock Origin " << from->id()
                 << " with the bundled copy";
    std::vector<extensions::settings_namespace::Namespace> namespaces = {
        extensions::settings_namespace::LOCAL};
    if (extensions::StorageFrontend::Get(profile_)->IsStorageEnabled(
            extensions::settings_namespace::SYNC)) {
      namespaces.push_back(extensions::settings_namespace::SYNC);
    }
    CopyNextStore(bundled, base::WrapRefCounted(from), std::move(namespaces));
  }

  void CopyNextStore(
      const Bundled& bundled,
      scoped_refptr<const extensions::Extension> from,
      std::vector<extensions::settings_namespace::Namespace> namespaces) {
    if (!profile_) {
      return;
    }
    if (namespaces.empty()) {
      Install(bundled, /*update=*/false);
      return;
    }
    extensions::settings_namespace::Namespace settings_namespace =
        namespaces.front();
    RunWithStore(profile_, from, settings_namespace, base::BindOnce(&ReadStore),
                 base::BindOnce(&BundledExtensions::OnStoreRead,
                                weak_factory_.GetWeakPtr(), bundled, from,
                                std::move(namespaces)));
  }

  void OnStoreRead(
      const Bundled& bundled,
      scoped_refptr<const extensions::Extension> from,
      std::vector<extensions::settings_namespace::Namespace> namespaces,
      StoreResult values) {
    if (!profile_) {
      return;
    }
    extensions::settings_namespace::Namespace settings_namespace =
        namespaces.front();
    if (!values.has_value()) {
      FailMigration(bundled, ToString(settings_namespace) + " storage " +
                                 values.error());
      return;
    }
    scoped_refptr<const extensions::Extension> stand_in = StandIn(bundled);
    if (!stand_in) {
      FailMigration(bundled, "no stand-in extension for the bundled id");
      return;
    }
    size_t count = values->size();
    bool simulate_failure =
        settings_namespace == extensions::settings_namespace::LOCAL &&
        base::CommandLine::ForCurrentProcess()->HasSwitch(
            kTestFailMigrationSwitch);
    RunWithStore(profile_, stand_in, settings_namespace,
                 base::BindOnce(&WriteStore, std::move(*values), simulate_failure),
                 base::BindOnce(&BundledExtensions::OnStoreWritten,
                                weak_factory_.GetWeakPtr(), bundled, from,
                                std::move(namespaces), count));
  }

  void OnStoreWritten(
      const Bundled& bundled,
      scoped_refptr<const extensions::Extension> from,
      std::vector<extensions::settings_namespace::Namespace> namespaces,
      size_t count,
      StoreResult written) {
    if (!profile_) {
      return;
    }
    std::string name = ToString(namespaces.front());
    if (!written.has_value()) {
      FailMigration(bundled, name + " storage " + written.error());
      return;
    }
    state_.EnsureDict(bundled.id)
        ->EnsureDict(kMigrationKey)
        ->Set("copied_" + name, static_cast<int>(count));
    SaveState();
    namespaces.erase(namespaces.begin());
    CopyNextStore(bundled, std::move(from), std::move(namespaces));
  }

  static std::string ToString(
      extensions::settings_namespace::Namespace settings_namespace) {
    return extensions::settings_namespace::ToString(settings_namespace);
  }

  // The storage backend is keyed by extension id; a manifest-only extension
  // under the bundled id reaches the store the bundled copy will use.
  scoped_refptr<const extensions::Extension> StandIn(const Bundled& bundled) {
    base::DictValue manifest;
    manifest.Set("name", "uBlock Origin");
    manifest.Set("version", bundled.version.GetString());
    manifest.Set("manifest_version", 2);
    std::u16string error;
    return extensions::Extension::Create(
        profile_path_, extensions::mojom::ManifestLocation::kInternal, manifest,
        extensions::Extension::NO_FLAGS, bundled.id, &error);
  }

  // The old copy has not been touched at this point; the bundled copy is not
  // installed and is skipped from now on, as when no migration exists.
  void FailMigration(const Bundled& bundled, const std::string& reason) {
    LOG(ERROR) << "ArcCore: migrating uBlock Origin to the bundled copy failed: "
               << reason;
    base::DictValue* entry = state_.EnsureDict(bundled.id);
    base::DictValue* migration = entry->EnsureDict(kMigrationKey);
    migration->Set(kStatusKey, "failed");
    migration->Set("error", reason);
    const std::string* from = migration->FindString(kFromKey);
    entry->Set(kSkippedKey,
               base::StrCat({"uBlock Origin is already installed as ",
                             from ? *from : "", " (store id); migration failed: ",
                             reason}));
    SaveState();
    if (scoped_refptr<const extensions::Extension> stand_in = StandIn(bundled)) {
      for (auto settings_namespace : {extensions::settings_namespace::LOCAL,
                                      extensions::settings_namespace::SYNC}) {
        if (extensions::StorageFrontend::Get(profile_)->IsStorageEnabled(
                settings_namespace)) {
          RunWithStore(profile_, stand_in, settings_namespace,
                       base::BindOnce(&ClearStore), base::DoNothing());
        }
      }
    }
  }

  void CompleteMigration(const Bundled& bundled) {
    base::DictValue* migration =
        state_.EnsureDict(bundled.id)->EnsureDict(kMigrationKey);
    const std::string* from_id = migration->FindString(kFromKey);
    if (!from_id) {
      return;
    }
    const std::string from = *from_id;
    auto* registry = extensions::ExtensionRegistry::Get(profile_);
    if (!registry->GetInstalledExtension(bundled.id)) {
      migration->Set(kStatusKey, "failed");
      migration->Set("error", "the bundled copy is not installed");
      SaveState();
      return;
    }
    bool enabled = migration->FindBool(kEnabledKey).value_or(true);
    if (!enabled) {
      extensions::ExtensionRegistrar::Get(profile_)->DisableExtension(
          bundled.id, {extensions::disable_reason::DISABLE_USER_ACTION});
    }
    auto* prefs = extensions::ExtensionPrefs::Get(profile_);
    extensions::ExtensionIdList pinned = prefs->GetPinnedExtensions();
    if (std::ranges::contains(pinned, from)) {
      std::erase(pinned, bundled.id);
      std::ranges::replace(pinned, from, bundled.id);
      prefs->SetPinnedExtensions(pinned);
    }
    if (registry->GetInstalledExtension(from)) {
      std::u16string error;
      if (!extensions::ExtensionRegistrar::Get(profile_)->UninstallExtension(
              from, extensions::UNINSTALL_REASON_INTERNAL_MANAGEMENT, &error)) {
        migration->Set("uninstall_error", base::UTF16ToUTF8(error));
      }
    }
    migration->Set(kStatusKey, "done");
    SaveState();
    HandleUBlockLite(bundled, enabled);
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
  std::optional<std::string> command_line_copy_;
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
