#import "arc/api/ArcCore.h"

#include <cstdint>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/containers/span.h"
#include "base/functional/bind.h"
#include "base/functional/callback.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/profiles/profile.h"
#include "components/services/storage/public/mojom/local_storage_control.mojom.h"
#include "content/public/browser/storage_partition.h"
#include "mojo/public/cpp/bindings/remote.h"
#include "net/base/apple/url_conversions.h"
#include "third_party/blink/public/common/storage_key/storage_key.h"
#include "third_party/blink/public/mojom/dom_storage/storage_area.mojom.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace {

// Blink's localStorage byte format for keys and values (CachedStorageArea,
// kLocalStorageDetectFormat): one format byte, 1 for Latin-1 then one byte per
// character, 0 for UTF-16 in host byte order.
constexpr uint8_t kFormatUTF16 = 0;
constexpr uint8_t kFormatLatin1 = 1;

std::vector<uint8_t> EncodeString(NSString* string) {
  NSUInteger length = string.length;
  std::vector<unichar> characters(length);
  [string getCharacters:characters.data() range:NSMakeRange(0, length)];
  bool latin1 = true;
  for (unichar c : characters) {
    if (c > 0xFF) {
      latin1 = false;
      break;
    }
  }
  std::vector<uint8_t> result;
  if (latin1) {
    result.reserve(length + 1);
    result.push_back(kFormatLatin1);
    for (unichar c : characters) {
      result.push_back(static_cast<uint8_t>(c));
    }
    return result;
  }
  result.reserve(length * sizeof(unichar) + 1);
  result.push_back(kFormatUTF16);
  base::span<const uint8_t> bytes = base::as_byte_span(characters);
  result.insert(result.end(), bytes.begin(), bytes.end());
  return result;
}

NSString* DecodeString(const std::vector<uint8_t>& bytes) {
  if (bytes.empty()) {
    return @"";
  }
  base::span<const uint8_t> payload = base::span(bytes).subspan(1u);
  switch (bytes[0]) {
    case kFormatLatin1:
      return [[NSString alloc] initWithBytes:payload.data()
                                      length:payload.size()
                                    encoding:NSISOLatin1StringEncoding];
    case kFormatUTF16:
      if (payload.size() % sizeof(unichar) != 0) {
        return nil;
      }
      return [[NSString alloc]
          initWithCharacters:reinterpret_cast<const unichar*>(payload.data())
                      length:payload.size() / sizeof(unichar)];
    default:
      return nil;
  }
}

NSString* StringArgument(id value) {
  if ([value isKindOfClass:[NSString class]]) {
    return value;
  }
  if ([value isKindOfClass:[NSNumber class]]) {
    return [value stringValue];
  }
  return nil;
}

std::optional<url::Origin> OriginFromArgument(id value) {
  GURL url;
  if ([value isKindOfClass:[NSURL class]]) {
    url = net::GURLWithNSURL(value);
  } else if ([value isKindOfClass:[NSString class]]) {
    url = GURL(base::SysNSStringToUTF8(value));
  }
  if (!url.is_valid()) {
    return std::nullopt;
  }
  url::Origin origin = url::Origin::Create(url);
  if (origin.opaque()) {
    return std::nullopt;
  }
  return origin;
}

// Owns the StorageArea remote for one request and deletes itself after
// answering, also when the storage service drops the pipe.
template <typename Result>
class StorageAreaRequest {
 public:
  using Done = base::OnceCallback<void(Result)>;

  static StorageAreaRequest* Start(storage::mojom::LocalStorageControl* control,
                                   const url::Origin& origin,
                                   Result fallback,
                                   Done done) {
    auto* request = new StorageAreaRequest(std::move(fallback), std::move(done));
    control->BindStorageArea(blink::StorageKey::CreateFirstParty(origin),
                             request->area_.BindNewPipeAndPassReceiver());
    request->area_.set_disconnect_handler(base::BindOnce(
        &StorageAreaRequest::Finish, base::Unretained(request),
        std::optional<Result>()));
    return request;
  }

  blink::mojom::StorageArea* area() { return area_.get(); }

  void Finish(std::optional<Result> result) {
    std::move(done_).Run(result ? std::move(*result) : std::move(fallback_));
    delete this;
  }

 private:
  StorageAreaRequest(Result fallback, Done done)
      : fallback_(std::move(fallback)), done_(std::move(done)) {}

  mojo::Remote<blink::mojom::StorageArea> area_;
  Result fallback_;
  Done done_;
};

storage::mojom::LocalStorageControl* LocalStorageControl(
    ArcBrowserContext* context) {
  Profile* profile = context.arc_profile;
  return profile ? profile->GetDefaultStoragePartition()->GetLocalStorageControl()
                 : nullptr;
}

}  // namespace

// The selectors are declared on the class itself in the generated header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcBrowserContext (LocalStorage)

- (void)getLocalStorage:(id)localStorage
                    key:(id)key
             completion:(void (^)(NSString*))completion {
  void (^callback)(NSString*) = [completion copy];
  storage::mojom::LocalStorageControl* control = LocalStorageControl(self);
  std::optional<url::Origin> origin = OriginFromArgument(localStorage);
  NSString* keyString = StringArgument(key);
  if (!control || !origin || !keyString) {
    ArcPostCompletion(callback, ^{
      callback(nil);
    });
    return;
  }
  using Request = StorageAreaRequest<NSString*>;
  Request* request = Request::Start(
      control, *origin, nil, base::BindOnce(^(NSString* value) {
        ArcPostCompletion(callback, ^{
          callback(value);
        });
      }));
  std::vector<uint8_t> wantedKey = EncodeString(keyString);
  request->area()->GetAll(
      mojo::NullRemote(),
      base::BindOnce(
          [](Request* request, std::vector<uint8_t> wantedKey,
             std::vector<blink::mojom::KeyValuePtr> data) {
            NSString* value = nil;
            for (const blink::mojom::KeyValuePtr& entry : data) {
              if (entry->key == wantedKey) {
                value = DecodeString(entry->value);
                break;
              }
            }
            request->Finish(value);
          },
          base::Unretained(request), std::move(wantedKey)));
}

// A nil value removes the key.
- (void)setLocalStorage:(id)localStorage
                    key:(id)key
                  value:(id)value
             completion:(void (^)(BOOL))completion {
  void (^callback)(BOOL) = [completion copy];
  storage::mojom::LocalStorageControl* control = LocalStorageControl(self);
  std::optional<url::Origin> origin = OriginFromArgument(localStorage);
  NSString* keyString = StringArgument(key);
  NSString* valueString = StringArgument(value);
  if (!control || !origin || !keyString || (value && !valueString)) {
    ArcPostCompletion(callback, ^{
      callback(NO);
    });
    return;
  }
  using Request = StorageAreaRequest<bool>;
  Request* request = Request::Start(
      control, *origin, false, base::BindOnce(^(bool success) {
        ArcPostCompletion(callback, ^{
          callback(success);
        });
      }));
  if (!valueString) {
    request->area()->Delete(
        EncodeString(keyString), std::nullopt, nullptr,
        base::BindOnce(&Request::Finish, base::Unretained(request), true));
    return;
  }
  request->area()->Put(
      EncodeString(keyString), EncodeString(valueString), std::nullopt,
      nullptr,
      base::BindOnce(
          [](Request* request, bool success) { request->Finish(success); },
          base::Unretained(request)));
}

@end
#pragma clang diagnostic pop
