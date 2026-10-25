#ifndef ARC_CORE_ARC_IMPORT_READER_H_
#define ARC_CORE_ARC_IMPORT_READER_H_

#include <stdint.h>

#include <memory>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "components/autofill/core/browser/data_model/payments/credit_card.h"
#include "components/autofill/core/browser/webdata/autocomplete/autocomplete_entry.h"
#include "components/history/core/browser/url_row.h"
#include "components/password_manager/core/browser/password_form.h"
#include "components/user_data_importer/common/imported_bookmark_entry.h"
#include "net/cookies/canonical_cookie.h"

// Blocking readers behind the engine's own importers (Chromium-family
// browsers and Safari). Everything here runs on a MayBlock sequence.
namespace arc::import {

enum SourceID : int {
  kSourceChrome = 2,
  kSourceFirefox = 3,
  kSourceSafari = 4,
  kSourceEdgeLegacy = 5,
  kSourceEdge = 6,
  kSourceBrave = 7,
  kSourceVivaldi = 8,
  kSourceOpera = 9,
  kSourceOperaGX = 10,
  kSourceArc = 11,
  kSourceSafariExport = 12,
};

bool IsKnownSource(int source_id);

struct Family {
  int source_id;
  const char* name;
  const char* data_dir;
  const char* keychain_service;
  const char* keychain_account;
  const char* app_name;
  bool profile_is_root;
};

const Family* FamilyForSource(int source_id);
const std::vector<Family>& Families();

struct DetectedProfile {
  DetectedProfile();
  DetectedProfile(const DetectedProfile&);
  ~DetectedProfile();

  int source_id = 0;
  std::string name;
  std::string profile_name;
  base::FilePath source_path;
  base::FilePath app_path;
  uint16_t services = 0;
};

// Test overrides (switches): --arc-alive-import-root=<dir> replaces
// ~/Library/Application Support for Chromium-family data, ~/Library for
// Safari, and hides Firefox; --arc-alive-import-keychain-prefix=<p> prefixes
// every source Keychain service name.
bool HasTestRoot();
base::FilePath SafariLibraryDir();
bool SafariIsRunning();

// Chromium-family profiles of every installed source, except the running
// engine's own user-data-dir.
std::vector<DetectedProfile> DetectFamilyProfiles(
    const base::FilePath& own_user_data_dir);

// The Safari profile, or none when Safari's data cannot be read (no Full Disk
// Access); `present` tells whether Safari exists at all.
std::vector<DetectedProfile> DetectSafariProfiles(bool* present);

struct ReadResult {
  ReadResult();
  ReadResult(ReadResult&&);
  ReadResult& operator=(ReadResult&&);
  ~ReadResult();

  std::string error;
  history::URLRows history;
  std::vector<user_data_importer::ImportedBookmarkEntry> bookmarks;
  std::vector<std::unique_ptr<net::CanonicalCookie>> cookies;
  std::vector<password_manager::PasswordForm> passwords;
  std::vector<autofill::AutocompleteEntry> autocomplete;
  std::vector<autofill::CreditCard> cards;
};

// `item` is one user_data_importer::ImportItem bit.
ReadResult ReadItem(const DetectedProfile& profile, uint16_t item);

ReadResult ReadSafariPasswordsCSV(const base::FilePath& path);

}  // namespace arc::import

#endif  // ARC_CORE_ARC_IMPORT_READER_H_
