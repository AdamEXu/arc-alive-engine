#import "arc/core/arc_import_reader.h"

#import <AppKit/AppKit.h>
#include <CommonCrypto/CommonCrypto.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include <optional>
#include <set>
#include <utility>

#include "base/apple/foundation_util.h"
#include "base/command_line.h"
#include "base/files/file_util.h"
#include "base/files/scoped_temp_dir.h"
#include "base/json/json_reader.h"
#include "base/memory/raw_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/time/time.h"
#include "base/uuid.h"
#include "base/values.h"
#include "components/autofill/core/browser/field_types.h"
#include "components/password_manager/core/browser/import/csv_password_sequence.h"
#include "components/password_manager/core/browser/password_manager_util.h"
#include "components/user_data_importer/common/importer_data_types.h"
#include "crypto/sha2.h"
#include "sql/database.h"
#include "sql/statement.h"
#include "url/gurl.h"

namespace arc::import {

namespace {

constexpr char kTestRootSwitch[] = "arc-alive-import-root";
constexpr char kKeychainPrefixSwitch[] = "arc-alive-import-keychain-prefix";
constexpr char kSafariRunningMarker[] = "arc-alive-safari-running";

constexpr uint16_t AUTOFILL_FORM_DATA = kCategoryAutofill;
constexpr uint16_t COOKIES = kCategoryCookies;
constexpr uint16_t FAVORITES = kCategoryBookmarks;
constexpr uint16_t HISTORY = kCategoryHistory;
constexpr uint16_t PASSWORDS = kCategoryPasswords;

// runtime-observations.md 12.6 (Q99): Canary shares Chrome's Keychain item and
// is reported as Chrome.
const std::vector<Family>& FamilyTable() {
  static const base::NoDestructor<std::vector<Family>> families({
      {kSourceChrome, "Google Chrome", "Google/Chrome", "Chrome Safe Storage",
       "Chrome", "Google Chrome.app", false},
      {kSourceChrome, "Google Chrome Canary", "Google/Chrome Canary",
       "Chrome Safe Storage", "Chrome", "Google Chrome Canary.app", false},
      {kSourceEdge, "Microsoft Edge", "Microsoft Edge",
       "Microsoft Edge Safe Storage", "Microsoft Edge", "Microsoft Edge.app",
       false},
      {kSourceBrave, "Brave", "BraveSoftware/Brave-Browser",
       "Brave Safe Storage", "Brave", "Brave Browser.app", false},
      {kSourceVivaldi, "Vivaldi", "Vivaldi", "Vivaldi Safe Storage", "Vivaldi",
       "Vivaldi.app", false},
      {kSourceOpera, "Opera", "com.operasoftware.Opera", "Opera Safe Storage",
       "Opera", "Opera.app", true},
      {kSourceOperaGX, "Opera GX", "com.operasoftware.OperaGX",
       "Opera Safe Storage", "Opera", "Opera GX.app", true},
      {kSourceArc, "Arc", "Arc/User Data", "Arc Safe Storage", "Arc",
       "Arc.app", false},
  });
  return *families;
}

base::FilePath TestRoot() {
  return base::CommandLine::ForCurrentProcess()->GetSwitchValuePath(
      kTestRootSwitch);
}

base::FilePath ApplicationSupportDir() {
  if (HasTestRoot()) {
    return TestRoot();
  }
  NSString* path = NSSearchPathForDirectoriesInDomains(
                       NSApplicationSupportDirectory, NSUserDomainMask, YES)
                       .firstObject;
  return base::apple::NSStringToFilePath(path);
}

base::FilePath AppPath(const char* app_name) {
  if (HasTestRoot()) {
    return base::FilePath();
  }
  base::FilePath path = base::FilePath("/Applications").Append(app_name);
  return base::PathExists(path) ? path : base::FilePath();
}

base::Time FromWindowsMicros(int64_t micros) {
  return micros > 0 ? base::Time::FromDeltaSinceWindowsEpoch(
                          base::Microseconds(micros))
                    : base::Time();
}

uint16_t FamilyServices(const base::FilePath& dir) {
  uint16_t items = 0;
  if (base::PathExists(dir.Append("History"))) {
    items |= HISTORY;
  }
  if (base::PathExists(dir.Append("Bookmarks"))) {
    items |= FAVORITES;
  }
  if (base::PathExists(dir.Append("Network").Append("Cookies")) ||
      base::PathExists(dir.Append("Cookies"))) {
    items |= COOKIES;
  }
  if (base::PathExists(dir.Append("Login Data"))) {
    items |= PASSWORDS;
  }
  if (base::PathExists(dir.Append("Web Data"))) {
    items |= AUTOFILL_FORM_DATA | kCategoryPayments;
  }
  if (!ReadFamilyExtensions(dir).empty()) {
    items |= kCategoryExtensions;
  }
  return items;
}

// Opens a private copy of a database another browser may hold open.
class DatabaseCopy {
 public:
  bool Open(const base::FilePath& source, sql::Database::Tag tag) {
    if (!base::PathExists(source) || !dir_.CreateUniqueTempDir()) {
      return false;
    }
    base::FilePath copy = dir_.GetPath().Append(source.BaseName());
    if (!base::CopyFile(source, copy)) {
      return false;
    }
    for (const char* suffix : {"-wal", "-journal"}) {
      base::FilePath extra(source.value() + suffix);
      if (base::PathExists(extra)) {
        base::CopyFile(extra, base::FilePath(copy.value() + suffix));
      }
    }
    db_ = std::make_unique<sql::Database>(tag);
    return db_->Open(copy);
  }

  sql::Database& db() { return *db_; }

  std::string Column(const std::string& table,
                     const std::string& column,
                     const std::string& fallback) {
    return db_->DoesColumnExist(table, column) ? column : fallback;
  }

 private:
  base::ScopedTempDir dir_;
  std::unique_ptr<sql::Database> db_;
};

class SourceDecryptor {
 public:
  explicit SourceDecryptor(const Family* family) : family_(family) {}

  bool Available() {
    if (!looked_up_) {
      looked_up_ = true;
      LookUp();
    }
    return key_.has_value();
  }

  std::optional<std::string> Decrypt(const std::string& blob) {
    if (!base::StartsWith(blob, "v10")) {
      return blob;
    }
    if (!Available()) {
      return std::nullopt;
    }
    std::string out(blob.size(), '\0');
    size_t moved = 0;
    std::string iv(kCCBlockSizeAES128, ' ');
    std::string_view cipher = std::string_view(blob).substr(3);
    CCCryptorStatus crypt_status =
        CCCrypt(kCCDecrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding,
                key_->data(), key_->size(), iv.data(), cipher.data(),
                cipher.size(), out.data(), out.size(), &moved);
    if (crypt_status != kCCSuccess) {
      LOG(WARNING) << "ArcCore import: decryption failed: " << crypt_status;
      return std::nullopt;
    }
    out.resize(moved);
    return out;
  }

 private:
  void LookUp() {
    if (!family_) {
      return;
    }
    std::string service =
        base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(
            kKeychainPrefixSwitch) +
        family_->keychain_service;
    // Reading another application's item shows the system's Keychain access
    // prompt; this runs on a blocking sequence so the prompt never blocks
    // the main thread.
    NSDictionary* query = @{
      (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
      (__bridge id)kSecAttrService : base::SysUTF8ToNSString(service),
      (__bridge id)kSecAttrAccount :
          base::SysUTF8ToNSString(family_->keychain_account),
      (__bridge id)kSecReturnData : @YES,
      (__bridge id)kSecMatchLimit : (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = nullptr;
    OSStatus status =
        SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess || !result) {
      LOG(WARNING) << "ArcCore import: Keychain item \"" << service << "\" / "
                   << family_->keychain_account
                   << " not readable: " << status;
      return;
    }
    NSData* password = (__bridge_transfer NSData*)result;
    std::string key(kCCKeySizeAES128, '\0');
    static const char kSalt[] = "saltysalt";
    if (CCKeyDerivationPBKDF(
            kCCPBKDF2, static_cast<const char*>(password.bytes),
            password.length, reinterpret_cast<const uint8_t*>(kSalt),
            sizeof(kSalt) - 1, kCCPRFHmacAlgSHA1, 1003,
            reinterpret_cast<uint8_t*>(key.data()), key.size()) == kCCSuccess) {
      key_ = std::move(key);
    }
  }

  raw_ptr<const Family> family_;
  bool looked_up_ = false;
  std::optional<std::string> key_;
};

constexpr char kNoKeyError[] =
    "The source browser's Safe Storage key is not available.";

void ReadFamilyHistory(const base::FilePath& dir, ReadResult* result) {
  DatabaseCopy copy;
  if (!copy.Open(dir.Append("History"), "History")) {
    result->error = "Cannot open the source history.";
    return;
  }
  sql::Statement s(copy.db().GetUniqueStatement(
      "SELECT url, title, visit_count, typed_count, last_visit_time, hidden "
      "FROM urls WHERE visit_count > 0 OR typed_count > 0"));
  while (s.Step()) {
    GURL url(s.ColumnString(0));
    if (!url.is_valid()) {
      continue;
    }
    history::URLRow row(url);
    row.set_title(s.ColumnString16(1));
    row.set_visit_count(s.ColumnInt(2));
    row.set_typed_count(s.ColumnInt(3));
    row.set_last_visit(FromWindowsMicros(s.ColumnInt64(4)));
    row.set_hidden(s.ColumnBool(5));
    result->history.push_back(row);
  }
}

void AddChromiumBookmarks(const base::DictValue& node,
                          std::vector<std::u16string> path,
                          bool in_toolbar,
                          ReadResult* result) {
  const base::ListValue* children = node.FindList("children");
  if (!children) {
    return;
  }
  for (const base::Value& child_value : *children) {
    const base::DictValue* child = child_value.GetIfDict();
    if (!child) {
      continue;
    }
    const std::string* type = child->FindString("type");
    const std::string* name = child->FindString("name");
    std::u16string title = name ? base::UTF8ToUTF16(*name) : std::u16string();
    int64_t added = 0;
    if (const std::string* date = child->FindString("date_added")) {
      base::StringToInt64(*date, &added);
    }
    user_data_importer::ImportedBookmarkEntry entry;
    entry.in_toolbar = in_toolbar;
    entry.path = path;
    entry.title = title;
    entry.creation_time = FromWindowsMicros(added);
    if (type && *type == "url") {
      const std::string* url = child->FindString("url");
      entry.is_folder = false;
      entry.url = GURL(url ? *url : "");
      result->bookmarks.push_back(entry);
    } else if (type && *type == "folder") {
      const base::ListValue* grandchildren = child->FindList("children");
      if (!grandchildren || grandchildren->empty()) {
        entry.is_folder = true;
        result->bookmarks.push_back(entry);
        continue;
      }
      std::vector<std::u16string> child_path = path;
      child_path.push_back(title);
      AddChromiumBookmarks(*child, child_path, in_toolbar, result);
    }
  }
}

void ReadFamilyBookmarks(const base::FilePath& dir, ReadResult* result) {
  std::string contents;
  if (!base::ReadFileToString(dir.Append("Bookmarks"), &contents)) {
    result->error = "Cannot read the source bookmarks.";
    return;
  }
  std::optional<base::DictValue> json = base::JSONReader::ReadDict(
      contents, base::JSON_PARSE_CHROMIUM_EXTENSIONS);
  const base::DictValue* roots = json ? json->FindDict("roots") : nullptr;
  if (!roots) {
    result->error = "The source bookmarks are not readable.";
    return;
  }
  for (const char* root_name : {"bookmark_bar", "other", "synced"}) {
    const base::DictValue* root = roots->FindDict(root_name);
    if (!root) {
      continue;
    }
    bool toolbar = std::string_view(root_name) == "bookmark_bar";
    std::vector<std::u16string> path;
    if (std::string_view(root_name) != "other") {
      const std::string* name = root->FindString("name");
      path.push_back(base::UTF8ToUTF16(
          name ? *name : (toolbar ? "Bookmarks Bar" : "Mobile Bookmarks")));
    }
    AddChromiumBookmarks(*root, path, toolbar, result);
  }
}

void ReadFamilyCookies(const base::FilePath& dir,
                       const Family* family,
                       ReadResult* result) {
  base::FilePath path = dir.Append("Network").Append("Cookies");
  if (!base::PathExists(path)) {
    path = dir.Append("Cookies");
  }
  DatabaseCopy copy;
  if (!copy.Open(path, "Cookie")) {
    result->error = "Cannot open the source cookies.";
    return;
  }
  int version = 0;
  {
    sql::Statement meta(copy.db().GetUniqueStatement(
        "SELECT value FROM meta WHERE key = 'version'"));
    if (meta.Step()) {
      base::StringToInt(meta.ColumnString(0), &version);
    }
  }
  std::string query =
      "SELECT host_key, name, value, encrypted_value, path, creation_utc, "
      "expires_utc, last_access_utc, " +
      copy.Column("cookies", "last_update_utc", "0") +
      ", is_secure, is_httponly, samesite, priority, " +
      copy.Column("cookies", "source_scheme", "0") + ", " +
      copy.Column("cookies", "source_port", "-1") + ", " +
      copy.Column("cookies", "source_type", "0") + ", " +
      copy.Column("cookies", "top_frame_site_key", "''") + ", " +
      copy.Column("cookies", "is_persistent", "1") + " FROM cookies";
  sql::Statement s(copy.db().GetUniqueStatement(query));
  SourceDecryptor decryptor(family);
  size_t undecryptable = 0;
  while (s.Step()) {
    if (!s.ColumnString(16).empty() || !s.ColumnBool(17)) {
      continue;
    }
    std::string domain = s.ColumnString(0);
    std::string value = s.ColumnString(2);
    std::string encrypted = s.ColumnString(3);
    if (!encrypted.empty()) {
      std::optional<std::string> plain = decryptor.Decrypt(encrypted);
      if (!plain) {
        ++undecryptable;
        continue;
      }
      value = *plain;
      if (version >= 24) {
        std::string hash = crypto::SHA256HashString(domain);
        if (!base::StartsWith(value, hash)) {
          ++undecryptable;
          continue;
        }
        value = value.substr(hash.size());
      }
    }
    int same_site = s.ColumnInt(11);
    net::CookieSameSite site =
        same_site == 0   ? net::CookieSameSite::NO_RESTRICTION
        : same_site == 1 ? net::CookieSameSite::LAX_MODE
        : same_site == 2 ? net::CookieSameSite::STRICT_MODE
                         : net::CookieSameSite::UNSPECIFIED;
    int priority = s.ColumnInt(12);
    int scheme = s.ColumnInt(13);
    int source_type = s.ColumnInt(15);
    std::unique_ptr<net::CanonicalCookie> cookie =
        net::CanonicalCookie::FromStorage(
            s.ColumnString(1), value, domain, s.ColumnString(4),
            FromWindowsMicros(s.ColumnInt64(5)),
            FromWindowsMicros(s.ColumnInt64(6)),
            FromWindowsMicros(s.ColumnInt64(7)),
            FromWindowsMicros(s.ColumnInt64(8)), s.ColumnBool(9),
            s.ColumnBool(10), site,
            priority == 0   ? net::COOKIE_PRIORITY_LOW
            : priority == 2 ? net::COOKIE_PRIORITY_HIGH
                            : net::COOKIE_PRIORITY_MEDIUM,
            std::nullopt,
            scheme == 1   ? net::CookieSourceScheme::kNonSecure
            : scheme == 2 ? net::CookieSourceScheme::kSecure
                          : net::CookieSourceScheme::kUnset,
            s.ColumnInt(14),
            source_type == 1   ? net::CookieSourceType::kHTTP
            : source_type == 2 ? net::CookieSourceType::kScript
                               : net::CookieSourceType::kOther,
            net::CanonicalCookieFromStorageCallSite::kCookieManager);
    if (cookie) {
      result->cookies.push_back(std::move(cookie));
    }
  }
  if (undecryptable) {
    LOG(WARNING) << "ArcCore import: " << undecryptable
                 << " cookies not decrypted";
  }
  if (undecryptable && result->cookies.empty()) {
    result->error = kNoKeyError;
  }
}

void ReadFamilyPasswords(const base::FilePath& dir,
                         const Family* family,
                         ReadResult* result) {
  DatabaseCopy copy;
  if (!copy.Open(dir.Append("Login Data"), "Passwords")) {
    result->error = "Cannot open the source passwords.";
    return;
  }
  sql::Statement s(copy.db().GetUniqueStatement(
      "SELECT origin_url, action_url, username_element, username_value, "
      "password_element, password_value, signon_realm, date_created, scheme "
      "FROM logins WHERE blacklisted_by_user = 0"));
  SourceDecryptor decryptor(family);
  size_t undecryptable = 0;
  while (s.Step()) {
    GURL url(s.ColumnString(0));
    if (!url.is_valid()) {
      continue;
    }
    std::optional<std::string> password = decryptor.Decrypt(s.ColumnString(5));
    if (!password) {
      ++undecryptable;
      continue;
    }
    password_manager::PasswordForm form;
    form.url = url;
    form.action = GURL(s.ColumnString(1));
    form.username_element = s.ColumnString16(2);
    form.username_value = s.ColumnString16(3);
    form.password_element = s.ColumnString16(4);
    form.password_value =
        password_manager::PasswordString(base::UTF8ToUTF16(*password));
    form.signon_realm = s.ColumnString(6);
    form.date_created = FromWindowsMicros(s.ColumnInt64(7));
    if (form.date_created.is_null()) {
      form.date_created = base::Time::Now();
    }
    form.date_password_modified = form.date_created;
    int scheme = s.ColumnInt(8);
    form.scheme = scheme >= 0 && scheme <= 4
                      ? static_cast<password_manager::PasswordForm::Scheme>(
                            scheme)
                      : password_manager::PasswordForm::Scheme::kHtml;
    form.type = password_manager::PasswordForm::Type::kImported;
    form.in_store = password_manager::PasswordForm::Store::kProfileStore;
    result->passwords.push_back(std::move(form));
  }
  if (undecryptable) {
    LOG(WARNING) << "ArcCore import: " << undecryptable
                 << " passwords not decrypted";
  }
  if (undecryptable && result->passwords.empty()) {
    result->error = kNoKeyError;
  }
}

void ReadFamilyAutofill(const base::FilePath& dir,
                        const Family* family,
                        bool cards,
                        ReadResult* result) {
  DatabaseCopy copy;
  if (!copy.Open(dir.Append("Web Data"), "Web")) {
    result->error = "Cannot open the source autofill data.";
    return;
  }
  if (!cards && copy.db().DoesTableExist("autofill")) {
    sql::Statement s(copy.db().GetUniqueStatement(
        "SELECT name, value, date_created, date_last_used FROM autofill"));
    while (s.Step()) {
      std::u16string name = s.ColumnString16(0);
      std::u16string value = s.ColumnString16(1);
      if (name.empty() || value.empty()) {
        continue;
      }
      result->autocomplete.emplace_back(
          autofill::AutocompleteKey(name, value),
          base::Time::FromTimeT(s.ColumnInt64(2)),
          base::Time::FromTimeT(s.ColumnInt64(3)));
    }
  }
  if (cards && copy.db().DoesTableExist("credit_cards")) {
    std::string query =
        "SELECT name_on_card, expiration_month, expiration_year, "
        "card_number_encrypted, " +
        copy.Column("credit_cards", "nickname", "''") + " FROM credit_cards";
    sql::Statement s(copy.db().GetUniqueStatement(query));
    SourceDecryptor decryptor(family);
    while (s.Step()) {
      std::optional<std::string> number = decryptor.Decrypt(s.ColumnString(3));
      if (!number || number->empty()) {
        continue;
      }
      autofill::CreditCard card(base::Uuid::GenerateRandomV4().AsLowercaseString());
      card.SetRawInfo(autofill::CREDIT_CARD_NAME_FULL, s.ColumnString16(0));
      card.SetExpirationMonth(s.ColumnInt(1));
      card.SetExpirationYear(s.ColumnInt(2));
      card.SetNumber(base::UTF8ToUTF16(*number));
      card.SetNickname(s.ColumnString16(4));
      result->cards.push_back(std::move(card));
    }
  }
}

void AddSafariBookmarks(NSArray* children,
                        std::vector<std::u16string> path,
                        bool in_toolbar,
                        ReadResult* result) {
  for (NSDictionary* child in children) {
    if (![child isKindOfClass:[NSDictionary class]]) {
      continue;
    }
    NSString* type = child[@"WebBookmarkType"];
    user_data_importer::ImportedBookmarkEntry entry;
    entry.in_toolbar = in_toolbar;
    entry.path = path;
    if ([type isEqualToString:@"WebBookmarkTypeLeaf"]) {
      NSString* url = child[@"URLString"];
      NSString* title = child[@"URIDictionary"][@"title"];
      if (![url isKindOfClass:[NSString class]]) {
        continue;
      }
      entry.is_folder = false;
      entry.url = GURL(base::SysNSStringToUTF8(url));
      entry.title = base::SysNSStringToUTF16(
          [title isKindOfClass:[NSString class]] ? title : url);
      result->bookmarks.push_back(entry);
    } else if ([type isEqualToString:@"WebBookmarkTypeList"]) {
      NSString* title = child[@"Title"];
      NSArray* grandchildren = child[@"Children"];
      std::u16string name = base::SysNSStringToUTF16(
          [title isKindOfClass:[NSString class]] ? title : @"");
      if (![grandchildren isKindOfClass:[NSArray class]] ||
          grandchildren.count == 0) {
        entry.is_folder = true;
        entry.title = name;
        result->bookmarks.push_back(entry);
        continue;
      }
      std::vector<std::u16string> child_path = path;
      child_path.push_back(name);
      AddSafariBookmarks(grandchildren, child_path, in_toolbar, result);
    }
  }
}

void ReadSafariBookmarks(const base::FilePath& library, ReadResult* result) {
  NSDictionary* plist = [NSDictionary
      dictionaryWithContentsOfURL:base::apple::FilePathToNSURL(
                                      library.Append("Safari").Append(
                                          "Bookmarks.plist"))
                            error:nil];
  NSArray* roots = plist[@"Children"];
  if (![roots isKindOfClass:[NSArray class]]) {
    result->error = "Cannot read Safari's bookmarks.";
    return;
  }
  for (NSDictionary* root in roots) {
    if (![root isKindOfClass:[NSDictionary class]] ||
        ![root[@"WebBookmarkType"] isEqualToString:@"WebBookmarkTypeList"]) {
      continue;
    }
    NSString* title = root[@"Title"];
    NSArray* children = root[@"Children"];
    if ([title isEqualToString:@"com.apple.ReadingList"] ||
        ![children isKindOfClass:[NSArray class]]) {
      continue;
    }
    if ([title isEqualToString:@"BookmarksBar"]) {
      AddSafariBookmarks(children, {u"Favorites"}, true, result);
    } else if ([title isEqualToString:@"BookmarksMenu"]) {
      AddSafariBookmarks(children, {}, false, result);
    } else {
      AddSafariBookmarks(@[ root ], {}, false, result);
    }
  }
}

void ReadSafariHistory(const base::FilePath& library, ReadResult* result) {
  DatabaseCopy copy;
  if (!copy.Open(library.Append("Safari").Append("History.db"), "History")) {
    result->error = "Cannot open Safari's history.";
    return;
  }
  sql::Statement s(copy.db().GetUniqueStatement(
      "SELECT i.url, i.visit_count, MAX(v.visit_time), "
      "(SELECT title FROM history_visits t WHERE t.history_item = i.id "
      "AND t.title IS NOT NULL ORDER BY t.visit_time DESC LIMIT 1) "
      "FROM history_items i JOIN history_visits v ON v.history_item = i.id "
      "GROUP BY i.id"));
  while (s.Step()) {
    GURL url(s.ColumnString(0));
    if (!url.is_valid()) {
      continue;
    }
    history::URLRow row(url);
    row.set_visit_count(std::max(1, s.ColumnInt(1)));
    row.set_last_visit(base::Time::FromCFAbsoluteTime(s.ColumnDouble(2)));
    row.set_title(s.ColumnString16(3));
    result->history.push_back(row);
  }
}

}  // namespace

bool IsKnownSource(int source_id) {
  return source_id >= kSourceChrome && source_id <= kSourceSafariExport;
}

const std::vector<Family>& Families() {
  return FamilyTable();
}

const Family* FamilyForSource(int source_id) {
  if (source_id == kSourceEdgeLegacy) {
    source_id = kSourceEdge;
  }
  for (const Family& family : FamilyTable()) {
    if (family.source_id == source_id) {
      return &family;
    }
  }
  return nullptr;
}

DetectedProfile::DetectedProfile() = default;
DetectedProfile::DetectedProfile(const DetectedProfile&) = default;
DetectedProfile::~DetectedProfile() = default;

SourceExtension::SourceExtension() = default;
SourceExtension::SourceExtension(SourceExtension&&) = default;
SourceExtension& SourceExtension::operator=(SourceExtension&&) = default;
SourceExtension::~SourceExtension() = default;

// Chromium's extension preferences: location 1 is an installed .crx, 4 an
// unpacked directory; default and OEM installs come back by themselves, and
// themes and apps are left out.
std::vector<SourceExtension> ReadFamilyExtensions(const base::FilePath& dir) {
  constexpr int kInternal = 1;
  constexpr int kUnpacked = 4;
  std::vector<SourceExtension> extensions;
  std::set<std::string> seen;
  for (const char* file : {"Secure Preferences", "Preferences"}) {
    std::string text;
    if (!base::ReadFileToString(dir.Append(file), &text)) {
      continue;
    }
    std::optional<base::DictValue> prefs =
        base::JSONReader::ReadDict(text, base::JSON_PARSE_CHROMIUM_EXTENSIONS);
    const base::DictValue* settings =
        prefs ? prefs->FindDictByDottedPath("extensions.settings") : nullptr;
    if (!settings) {
      continue;
    }
    for (auto [id, value] : *settings) {
      if (!value.is_dict() || seen.count(id)) {
        continue;
      }
      const base::DictValue& entry = value.GetDict();
      int location = entry.FindInt("location").value_or(0);
      bool unpacked = location == kUnpacked;
      bool from_webstore = entry.FindBool("from_webstore").value_or(false);
      const std::string* relative = entry.FindString("path");
      if ((location != kInternal && !unpacked) ||
          (!unpacked && !from_webstore) ||
          entry.FindBool("was_installed_by_default").value_or(false) ||
          entry.FindBool("was_installed_by_oem").value_or(false) ||
          !relative || relative->empty()) {
        continue;
      }
      base::FilePath path = unpacked
                                ? base::FilePath(*relative)
                                : dir.Append("Extensions").Append(*relative);
      std::optional<base::DictValue> manifest;
      std::string manifest_text;
      if (base::ReadFileToString(path.Append("manifest.json"),
                                 &manifest_text)) {
        manifest = base::JSONReader::ReadDict(
            manifest_text, base::JSON_PARSE_CHROMIUM_EXTENSIONS);
      }
      if (!manifest) {
        if (const base::DictValue* stored = entry.FindDict("manifest")) {
          manifest = stored->Clone();
        }
      }
      if (!manifest || manifest->Find("theme") || manifest->Find("app")) {
        continue;
      }
      if (unpacked && !base::DirectoryExists(path)) {
        continue;
      }
      SourceExtension extension;
      extension.id = id;
      extension.path = path;
      extension.manifest = std::move(*manifest);
      extension.from_webstore = !unpacked;
      extension.unpacked = unpacked;
      const base::Value* reasons = entry.Find("disable_reasons");
      extension.disabled =
          (reasons && ((reasons->is_list() && !reasons->GetList().empty()) ||
                       (reasons->is_int() && reasons->GetInt() != 0))) ||
          entry.FindInt("state").value_or(1) == 0;
      seen.insert(id);
      extensions.push_back(std::move(extension));
    }
  }
  return extensions;
}

ReadResult::ReadResult() = default;
ReadResult::ReadResult(ReadResult&&) = default;
ReadResult& ReadResult::operator=(ReadResult&&) = default;
ReadResult::~ReadResult() = default;

bool HasTestRoot() {
  return base::CommandLine::ForCurrentProcess()->HasSwitch(kTestRootSwitch);
}

base::FilePath SafariLibraryDir() {
  if (HasTestRoot()) {
    return TestRoot();
  }
  NSString* path = NSSearchPathForDirectoriesInDomains(
                       NSLibraryDirectory, NSUserDomainMask, YES)
                       .firstObject;
  return base::apple::NSStringToFilePath(path);
}

bool SafariIsRunning() {
  if (HasTestRoot()) {
    return base::PathExists(
        TestRoot().Append("Safari").Append(kSafariRunningMarker));
  }
  return [NSRunningApplication
             runningApplicationsWithBundleIdentifier:@"com.apple.Safari"]
             .count > 0;
}

std::vector<DetectedProfile> DetectFamilyProfiles() {
  std::vector<DetectedProfile> profiles;
  base::FilePath support = ApplicationSupportDir();
  for (const Family& family : FamilyTable()) {
    base::FilePath root = support.Append(family.data_dir);
    if (!base::DirectoryExists(root)) {
      continue;
    }
    std::vector<std::pair<base::FilePath, std::string>> dirs;
    if (family.profile_is_root) {
      dirs.emplace_back(root, "Default");
    } else {
      std::string local_state;
      std::optional<base::DictValue> state;
      if (base::ReadFileToString(root.Append("Local State"), &local_state)) {
        state = base::JSONReader::ReadDict(local_state,
                                           base::JSON_PARSE_CHROMIUM_EXTENSIONS);
      }
      const base::DictValue* cache =
          state ? state->FindDictByDottedPath("profile.info_cache") : nullptr;
      if (cache) {
        for (auto [dir, info] : *cache) {
          const std::string* name =
              info.is_dict() ? info.GetDict().FindString("name") : nullptr;
          dirs.emplace_back(root.Append(dir), name ? *name : dir);
        }
      }
      if (dirs.empty()) {
        dirs.emplace_back(root.Append("Default"), "Default");
      }
    }
    for (const auto& [dir, name] : dirs) {
      uint16_t services = FamilyServices(dir);
      if (!services) {
        continue;
      }
      DetectedProfile profile;
      profile.source_id = family.source_id;
      profile.name = family.name;
      profile.profile_name = name;
      profile.source_path = dir;
      profile.app_path = AppPath(family.app_name);
      profile.services = services;
      profiles.push_back(profile);
    }
  }
  return profiles;
}

std::vector<DetectedProfile> DetectSafariProfiles(bool* present) {
  base::FilePath library = SafariLibraryDir();
  base::FilePath safari = library.Append("Safari");
  *present = HasTestRoot() ? base::DirectoryExists(safari)
                           : base::PathExists(base::FilePath(
                                 "/Applications/Safari.app")) ||
                                 base::DirectoryExists(safari);
  uint16_t services = 0;
  if (base::PathIsReadable(safari.Append("Bookmarks.plist"))) {
    services |= FAVORITES;
  }
  if (base::PathIsReadable(safari.Append("History.db"))) {
    services |= HISTORY;
  }
  if (!services) {
    return {};
  }
  DetectedProfile profile;
  profile.source_id = kSourceSafari;
  profile.name = "Safari";
  profile.profile_name = "Default";
  profile.source_path = safari;
  if (!HasTestRoot()) {
    profile.app_path = base::FilePath("/Applications/Safari.app");
  }
  profile.services = services;
  return {profile};
}

ReadResult ReadItem(const DetectedProfile& profile, uint16_t item) {
  ReadResult result;
  if (profile.source_id == kSourceSafari) {
    base::FilePath library = profile.source_path.DirName();
    if (item == HISTORY) {
      ReadSafariHistory(library, &result);
    } else if (item == FAVORITES) {
      ReadSafariBookmarks(library, &result);
    }
    return result;
  }
  const Family* family = FamilyForSource(profile.source_id);
  const base::FilePath& dir = profile.source_path;
  switch (item) {
    case HISTORY:
      ReadFamilyHistory(dir, &result);
      break;
    case FAVORITES:
      ReadFamilyBookmarks(dir, &result);
      break;
    case COOKIES:
      ReadFamilyCookies(dir, family, &result);
      break;
    case PASSWORDS:
      ReadFamilyPasswords(dir, family, &result);
      break;
    case AUTOFILL_FORM_DATA:
      ReadFamilyAutofill(dir, family, /*cards=*/false, &result);
      break;
    case kCategoryPayments:
      ReadFamilyAutofill(dir, family, /*cards=*/true, &result);
      break;
    case kCategoryExtensions:
      result.extensions = ReadFamilyExtensions(dir);
      break;
    default:
      break;
  }
  return result;
}

ReadResult ReadSafariPasswordsCSV(const base::FilePath& path) {
  ReadResult result;
  std::string contents;
  if (!base::ReadFileToString(path, &contents)) {
    result.error = "Cannot read the passwords file.";
    return result;
  }
  auto sequence_or = password_manager::CSVPasswordSequence::Create(contents);
  if (!sequence_or.has_value()) {
    result.error = "The passwords file is not a valid CSV export.";
    return result;
  }
  password_manager::CSVPasswordSequence sequence = std::move(*sequence_or);
  base::Time now = base::Time::Now();
  while (std::optional<password_manager::CSVPassword> next =
             sequence.NextPassword()) {
    const password_manager::CSVPassword& entry = *next;
    if (entry.GetParseStatus() != password_manager::CSVPassword::Status::kOK ||
        !entry.GetURL().has_value() || !entry.GetURL()->is_valid() ||
        !entry.GetURL()->SchemeIsHTTPOrHTTPS() || entry.GetPassword().empty()) {
      continue;
    }
    const GURL& url = entry.GetURL().value();
    password_manager::PasswordForm form;
    form.scheme = password_manager::PasswordForm::Scheme::kHtml;
    form.url = url;
    form.signon_realm = password_manager_util::GetSignonRealm(url);
    form.username_value = base::UTF8ToUTF16(entry.GetUsername());
    form.password_value = password_manager::PasswordString(
        base::UTF8ToUTF16(entry.GetPassword()));
    if (!entry.GetNote().empty()) {
      form.notes.emplace_back(base::UTF8ToUTF16(entry.GetNote()), now);
    }
    form.date_created = now;
    form.date_password_modified = now;
    form.type = password_manager::PasswordForm::Type::kImported;
    form.in_store = password_manager::PasswordForm::Store::kProfileStore;
    result.passwords.push_back(std::move(form));
  }
  return result;
}

}  // namespace arc::import
