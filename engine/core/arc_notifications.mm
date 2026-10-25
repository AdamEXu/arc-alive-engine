// Web notifications go to the app's ArcNotificationCenter instead of the
// Alerts helper (spec: "Web notifications"); the app reports user actions on
// the ArcNotification object.

#import "arc/api/ArcCore.h"

#import <UserNotifications/UserNotifications.h>

#include <algorithm>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/hash/sha1.h"
#include "base/strings/string_number_conversions.h"
#include "base/task/thread_pool.h"
#include "base/uuid.h"
#include "base/strings/strcat.h"
#include "base/memory/ref_counted_memory.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "chrome/browser/notifications/notification_common.h"
#include "chrome/browser/notifications/notification_display_service_impl.h"
#include "chrome/browser/notifications/notification_handler.h"
#include "chrome/browser/notifications/notification_platform_bridge.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/themes/theme_service.h"
#include "chrome/browser/themes/theme_service_factory.h"
#include "chrome/common/notifications/notification_constants.h"
#include "chrome/common/notifications/notification_operation.h"
#include "chrome/grit/generated_resources.h"
#include "content/public/browser/page_navigator.h"
#include "content/public/browser/web_contents.h"
#include "net/base/apple/url_conversions.h"
#include "ui/base/l10n/l10n_util.h"
#include "ui/base/models/image_model.h"
#include "ui/base/window_open_disposition.h"
#include "ui/gfx/image/image.h"
#include "ui/gfx/image/image_skia.h"
#include "ui/gfx/image/image_util.h"
#include "ui/message_center/public/cpp/notification.h"
#include "url/origin.h"

using EmbedderNotificationPlatformBridgeFactory =
    std::unique_ptr<NotificationPlatformBridge> (*)();
// chromium-patches/0050.
void SetEmbedderNotificationPlatformBridgeFactory(
    EmbedderNotificationPlatformBridgeFactory factory);

@interface ArcNotificationButton ()
- (instancetype)initArcWithButton:(const message_center::ButtonInfo&)button;
@end

@interface ArcNotificationItem ()
- (instancetype)initArcWithItem:(const message_center::NotificationItem&)item;
@end

@interface ArcNotification ()
- (instancetype)initArcWithNotification:
                    (const message_center::Notification&)notification
                                   type:(NotificationHandler::Type)type
                                profile:(Profile*)profile
                               metadata:(const NotificationCommon::Metadata*)
                                            metadata;
@property(nonatomic, readonly) NSString* arc_key;
@end

namespace {

NSString* NotificationProfileKey(Profile* profile) {
  return [NSString
      stringWithFormat:@"%s|%d",
                       NotificationPlatformBridge::GetProfileId(profile).c_str(),
                       profile->IsOffTheRecord() ? 1 : 0];
}

NSString* NotificationKey(NSString* profileKey, NSString* notificationId) {
  return [NSString stringWithFormat:@"%@|%@", profileKey, notificationId];
}

// Notifications handed to the app, kept alive until close: is sent or the
// app reports them closed.
NSMutableDictionary<NSString*, ArcNotification*>* Displayed() {
  static NSMutableDictionary<NSString*, ArcNotification*>* displayed =
      [NSMutableDictionary dictionary];
  return displayed;
}

NSImage* NSImageFrom(const gfx::Image& image) {
  return image.IsEmpty() ? nil : image.ToNSImage();
}

NSString* const kButtonActionPrefix = @"net.arc-alive.notification.button.";
NSString* const kSettingsActionIdentifier =
    @"net.arc-alive.notification.settings";
NSString* const kCategoryPrefix = @"net.arc-alive.notification.category.";
constexpr NSUInteger kMaxCategories = 64;

// The app copies `category` into its UNNotificationRequest and registers no
// categories itself, so buttons exist only for categories registered here
// (runtime-observations.md 11.6). Identical button sets share a category.
NSString* RegisterCategory(const message_center::Notification& notification) {
  NSMutableArray<UNNotificationAction*>* actions = [NSMutableArray array];
  std::string descriptor;
  for (size_t i = 0; i < notification.buttons().size(); ++i) {
    const message_center::ButtonInfo& button = notification.buttons()[i];
    NSString* identifier = [kButtonActionPrefix
        stringByAppendingString:[NSString stringWithFormat:@"%zu", i]];
    NSString* title = base::SysUTF16ToNSString(button.title);
    if (button.placeholder) {
      [actions addObject:[UNTextInputNotificationAction
                             actionWithIdentifier:identifier
                                            title:title
                                          options:UNNotificationActionOptionNone
                             textInputButtonTitle:title
                             textInputPlaceholder:base::SysUTF16ToNSString(
                                                      *button.placeholder)]];
    } else {
      [actions addObject:[UNNotificationAction
                             actionWithIdentifier:identifier
                                            title:title
                                          options:UNNotificationActionOptionNone]];
    }
    descriptor += (button.placeholder ? "t:" : "b:") +
                  base::UTF16ToUTF8(button.title) + "\n" +
                  base::UTF16ToUTF8(button.placeholder.value_or(u"")) + "\n";
  }
  if (notification.should_show_settings_button()) {
    [actions addObject:[UNNotificationAction
                           actionWithIdentifier:kSettingsActionIdentifier
                                          title:l10n_util::GetNSString(
                                                    IDS_NOTIFICATION_BUTTON_SETTINGS)
                                        options:UNNotificationActionOptionNone]];
    descriptor += "settings";
  }
  if (!actions.count) {
    return @"";
  }
  NSString* identifier = [kCategoryPrefix
      stringByAppendingString:base::SysUTF8ToNSString(base::HexEncode(
                                  base::SHA1HashString(descriptor)))];
  static NSMutableDictionary<NSString*, UNNotificationCategory*>* registered =
      [NSMutableDictionary dictionary];
  static NSMutableArray<NSString*>* order = [NSMutableArray array];
  if (registered[identifier]) {
    [order removeObject:identifier];
    [order addObject:identifier];
    return identifier;
  }
  registered[identifier] = [UNNotificationCategory
      categoryWithIdentifier:identifier
                     actions:actions
           intentIdentifiers:@[]
                     options:UNNotificationCategoryOptionCustomDismissAction];
  [order addObject:identifier];
  while (order.count > kMaxCategories) {
    [registered removeObjectForKey:order.firstObject];
    [order removeObjectAtIndex:0];
  }
  @try {
    [UNUserNotificationCenter.currentNotificationCenter
        setNotificationCategories:[NSSet setWithArray:registered.allValues]];
  } @catch (NSException* exception) {
    LOG(WARNING) << "notification categories not registered: "
                 << base::SysNSStringToUTF8(exception.reason ?: @"");
  }
  return identifier;
}

base::FilePath IconDirectory() {
  return base::FilePath(base::SysNSStringToUTF8(NSTemporaryDirectory()))
      .Append("net.arc-alive.notification-icons");
}

std::optional<base::FilePath> WriteIcon(std::vector<uint8_t> png) {
  base::FilePath directory = IconDirectory();
  if (!base::CreateDirectory(directory)) {
    return std::nullopt;
  }
  base::FilePath path = directory.Append(
      base::Uuid::GenerateRandomV4().AsLowercaseString() + ".png");
  if (!base::WriteFile(path, png)) {
    return std::nullopt;
  }
  return path;
}

void DeleteIcon(NSURL* url) {
  if (!url.isFileURL) {
    return;
  }
  base::FilePath path(base::SysNSStringToUTF8(url.path));
  if (!IconDirectory().IsParent(path)) {
    return;
  }
  base::ThreadPool::PostTask(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::BEST_EFFORT},
      base::GetDeleteFileCallback(path));
}

void Deliver(ArcNotification* notification) {
  id<ArcNotificationCenter> center =
      [ArcBrowserApplication arc_current].arc_notificationCenter;
  if (!center || arc::IsShuttingDown() ||
      Displayed()[notification.arc_key] != notification) {
    return;
  }
  [center display:notification];
}

class EngineNotificationPlatformBridge : public NotificationPlatformBridge {
 public:
  EngineNotificationPlatformBridge() = default;
  EngineNotificationPlatformBridge(const EngineNotificationPlatformBridge&) =
      delete;
  EngineNotificationPlatformBridge& operator=(
      const EngineNotificationPlatformBridge&) = delete;
  ~EngineNotificationPlatformBridge() override = default;

  void Display(NotificationHandler::Type notification_type,
               Profile* profile,
               const message_center::Notification& notification,
               std::unique_ptr<NotificationCommon::Metadata> metadata) override {
    id<ArcNotificationCenter> center =
        [ArcBrowserApplication arc_current].arc_notificationCenter;
    if (!center || arc::IsShuttingDown()) {
      return;
    }
    ArcNotification* arcNotification =
        [[ArcNotification alloc] initArcWithNotification:notification
                                                    type:notification_type
                                                 profile:profile
                                                metadata:metadata.get()];
    if (ArcNotification* previous = Displayed()[arcNotification.arc_key]) {
      DeleteIcon(previous.iconURL);
    }
    Displayed()[arcNotification.arc_key] = arcNotification;
    std::optional<std::vector<uint8_t>> png;
    if (arcNotification.icon) {
      scoped_refptr<base::RefCountedMemory> bytes =
          gfx::Image(arcNotification.icon).As1xPNGBytes();
      if (bytes) {
        png.emplace(bytes->begin(), bytes->end());
      }
    }
    if (!png || png->empty()) {
      Deliver(arcNotification);
      return;
    }
    // The app attaches the file at iconURL; it is written off the main
    // thread before display:.
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(&WriteIcon, std::move(*png)),
        base::BindOnce(
            [](ArcNotification* target, std::optional<base::FilePath> path) {
              if (path) {
                target.iconURL = [NSURL
                    fileURLWithPath:base::SysUTF8ToNSString(path->value())];
              }
              Deliver(target);
            },
            arcNotification));
  }

  void Close(Profile* profile, const std::string& notification_id) override {
    NSString* identifier = base::SysUTF8ToNSString(notification_id);
    NSString* key = NotificationKey(NotificationProfileKey(profile), identifier);
    ArcNotification* displayed = Displayed()[key];
    if (!displayed) {
      return;
    }
    DeleteIcon(displayed.iconURL);
    [Displayed() removeObjectForKey:key];
    id<ArcNotificationCenter> center =
        [ArcBrowserApplication arc_current].arc_notificationCenter;
    if (!arc::IsShuttingDown()) {
      [center close:identifier];
    }
  }

  void GetDisplayed(Profile* profile,
                    GetDisplayedNotificationsCallback callback) const override {
    std::move(callback).Run(IdsFor(profile, nullptr),
                            /*supports_synchronization=*/true);
  }

  void GetDisplayedForOrigin(
      Profile* profile,
      const GURL& origin,
      GetDisplayedNotificationsCallback callback) const override {
    std::move(callback).Run(IdsFor(profile, &origin),
                            /*supports_synchronization=*/true);
  }

  void SetReadyCallback(NotificationBridgeReadyCallback callback) override {
    std::move(callback).Run(true);
  }

  void DisplayServiceShutDown(Profile* profile) override {
    NSString* prefix = [NotificationProfileKey(profile) stringByAppendingString:@"|"];
    for (NSString* key in Displayed().allKeys) {
      if ([key hasPrefix:prefix]) {
        [Displayed() removeObjectForKey:key];
      }
    }
  }

 private:
  static std::set<std::string> IdsFor(Profile* profile, const GURL* origin) {
    std::set<std::string> ids;
    NSString* prefix = [NotificationProfileKey(profile) stringByAppendingString:@"|"];
    for (NSString* key in Displayed()) {
      if (![key hasPrefix:prefix]) {
        continue;
      }
      ArcNotification* notification = Displayed()[key];
      if (origin && !url::Origin::Create(net::GURLWithNSURL(notification.origin))
                         .IsSameOriginWith(url::Origin::Create(*origin))) {
        continue;
      }
      ids.insert(base::SysNSStringToUTF8(notification.id));
    }
    return ids;
  }
};

}  // namespace

@interface EngineNotificationBridgeInstaller : NSObject
@end

@implementation EngineNotificationBridgeInstaller

// The bridge is created lazily by the first profile's notification service,
// which can happen during startup; installing at image load is early enough
// and needs no call from the boot path.
+ (void)load {
  SetEmbedderNotificationPlatformBridgeFactory(
      []() -> std::unique_ptr<NotificationPlatformBridge> {
        return std::make_unique<EngineNotificationPlatformBridge>();
      });
}

@end

@implementation ArcNotification {
  NotificationHandler::Type _handlerType;
  std::string _notificationId;
  GURL _originURL;
  bool _isSuspicious;
  __weak ArcBrowserContext* _context;
  NSString* _key;
  BOOL _finished;
}

@synthesize iconURL = _iconURL;
@synthesize progressStatus = _progressStatus;

- (instancetype)initArcWithNotification:
                    (const message_center::Notification&)notification
                                   type:(NotificationHandler::Type)type
                                profile:(Profile*)profile
                               metadata:(const NotificationCommon::Metadata*)
                                            metadata {
  if ((self = [super init])) {
    _handlerType = type;
    _notificationId = notification.id();
    _originURL = notification.origin_url();
    _isSuspicious = false;
    _context = [ArcBrowserContext arc_contextForProfile:profile];
    _id = base::SysUTF8ToNSString(notification.id());
    _key = NotificationKey(NotificationProfileKey(profile), _id);
    // TODO(arc-alive): spec-questions.md Q97 (context id formats).
    _type = static_cast<NSInteger>(notification.type());
    _browserContextLocalID =
        base::SysUTF8ToNSString(profile->GetBaseName().value());
    _browserContextQualifiedID = [NSString
        stringWithFormat:@"%@%@", _browserContextLocalID,
                         profile->IsOffTheRecord() ? @"|incognito" : @""];
    _title = base::SysUTF16ToNSString(notification.title());
    _message = base::SysUTF16ToNSString(notification.message());
    _contextMessage = base::SysUTF16ToNSString(notification.context_message());
    _origin = net::NSURLWithGURL(_originURL);
    GURL document_url = _originURL;
    if (const auto* persistent =
            PersistentNotificationMetadata::From(metadata)) {
      _isSuspicious = persistent->is_suspicious;
      if (persistent->service_worker_scope.is_valid()) {
        document_url = persistent->service_worker_scope;
      }
    } else if (const auto* page =
                   NonPersistentNotificationMetadata::From(metadata)) {
      if (page->document_url.is_valid()) {
        document_url = page->document_url;
      }
    }
    _documentURL = net::NSURLWithGURL(document_url);
    _priority = std::clamp(notification.priority() + 2, 0, 5);
    _progress = notification.progress();
    _progressStatus = base::SysUTF16ToNSString(notification.progress_status());
    _renotify = notification.renotify();
    _permanent = notification.never_timeout();
    NSMutableArray<ArcNotificationItem*>* items = [NSMutableArray array];
    for (const message_center::NotificationItem& item : notification.items()) {
      [items addObject:[[ArcNotificationItem alloc] initArcWithItem:item]];
    }
    _items = items;
    NSMutableArray<ArcNotificationButton*>* buttons = [NSMutableArray array];
    for (const message_center::ButtonInfo& button : notification.buttons()) {
      [buttons addObject:[[ArcNotificationButton alloc] initArcWithButton:button]];
    }
    _buttons = buttons;
    ui::ImageModel icon = notification.icon();
    if (!icon.IsEmpty()) {
      ThemeService* theme = ThemeServiceFactory::GetForProfile(profile);
      gfx::Image image(icon.Rasterize(theme ? theme->GetColorProvider()
                                            : nullptr));
      _icon = NSImageFrom(image);
    }
    _image = NSImageFrom(notification.image());
    _smallImage = NSImageFrom(notification.small_image());
    _showSnoozeButton = notification.should_show_snooze_button();
    _showSettingsButton = notification.should_show_settings_button();
    _category = RegisterCategory(notification);
  }
  return self;
}

- (NSString*)arc_key {
  return _key;
}

- (ArcBrowserContext*)browserContext {
  return _context;
}

- (NSString*)progressStatus {
  return _progressStatus ?: @"";
}

- (void)arc_process:(NotificationOperation)operation
        actionIndex:(std::optional<int>)actionIndex
              reply:(std::optional<std::u16string>)reply
             byUser:(std::optional<bool>)byUser {
  Profile* profile = _context.arc_profile;
  if (!profile || arc::IsShuttingDown()) {
    return;
  }
  NotificationDisplayServiceImpl* service =
      NotificationDisplayServiceImpl::GetForProfile(profile);
  if (!service) {
    return;
  }
  service->ProcessNotificationOperation(
      operation, _handlerType, _originURL, _notificationId, actionIndex, reply,
      byUser, _isSuspicious, base::DoNothing());
}

- (void)arc_forget {
  if (Displayed()[_key] == self) {
    DeleteIcon(_iconURL);
    [Displayed() removeObjectForKey:_key];
  }
}

// A negative index is a click on the body, 0... the buttons.
// TODO(arc-alive): spec-questions.md Q88 (stock's body-click index).
- (void)didClick:(int)click input:(id)input {
  std::optional<int> actionIndex;
  if (click > kNotificationInvalidButtonIndex) {
    actionIndex = click;
  }
  std::optional<std::u16string> reply;
  if ([input isKindOfClass:[NSString class]]) {
    reply = base::SysNSStringToUTF16(input);
  }
  [self arc_process:NotificationOperation::kClick
        actionIndex:actionIndex
              reply:reply
             byUser:std::nullopt];
}

// Chrome's own settings operation opens a tabbed Chrome Browser
// (NotificationCommon::OpenNotificationSettings), which the engine has none
// of; the site's settings open in a tab of one of the app's browsers instead.
- (void)didClickSettings {
  Profile* profile = _context.arc_profile;
  if (!profile || arc::IsShuttingDown()) {
    return;
  }
  GURL settings(base::StrCat(
      {"chrome://settings/content/siteDetails?site=",
       url::Origin::Create(_originURL).Serialize()}));
  for (ArcBrowser* browser in [ArcBrowserApplication arc_current]
           .arc_openBrowsers) {
    if (browser.context.arc_profile != profile) {
      continue;
    }
    for (ArcWebContents* tab in browser.arc_webContentsList) {
      if (content::WebContents* contents = tab.arc_webContents) {
        contents->OpenURL(
            content::OpenURLParams(settings, content::Referrer(),
                                   WindowOpenDisposition::NEW_FOREGROUND_TAB,
                                   ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
                                   /*is_renderer_initiated=*/false),
            {});
        return;
      }
    }
  }
}

- (void)didClose:(BOOL)close {
  if (_finished) {
    return;
  }
  _finished = YES;
  [self arc_forget];
  [self arc_process:NotificationOperation::kClose
        actionIndex:std::nullopt
              reply:std::nullopt
             byUser:static_cast<bool>(close)];
}

// The system's UNNotificationResponse for a request whose category came from
// RegisterCategory (runtime-observations.md 11.6).
- (void)didReceiveResponse:(id)response {
  if (![response isKindOfClass:[UNNotificationResponse class]]) {
    return;
  }
  NSString* action = [(UNNotificationResponse*)response actionIdentifier];
  if ([action isEqualToString:UNNotificationDismissActionIdentifier]) {
    [self didClose:YES];
    return;
  }
  if ([action isEqualToString:kSettingsActionIdentifier]) {
    [self didClickSettings];
    return;
  }
  NSString* reply = nil;
  if ([response isKindOfClass:[UNTextInputNotificationResponse class]]) {
    reply = [(UNTextInputNotificationResponse*)response userText];
  }
  int index = kNotificationInvalidButtonIndex;
  if ([action hasPrefix:kButtonActionPrefix]) {
    int value = 0;
    if (base::StringToInt(base::SysNSStringToUTF8([action
                              substringFromIndex:kButtonActionPrefix.length]),
                          &value) &&
        value >= 0 && static_cast<size_t>(value) < _buttons.count) {
      index = value;
    } else {
      return;
    }
  } else if (![action isEqualToString:UNNotificationDefaultActionIdentifier]) {
    return;
  }
  [self didClick:index input:reply];
}

#include "arc/gen/stubs/ArcNotification.inc"

@end

@implementation ArcNotificationButton

- (instancetype)initArcWithButton:(const message_center::ButtonInfo&)button {
  if ((self = [super init])) {
    _title = base::SysUTF16ToNSString(button.title);
    _icon = NSImageFrom(button.icon);
    if (button.placeholder) {
      _placeholder = base::SysUTF16ToNSString(*button.placeholder);
    }
    _isTextInput = button.placeholder.has_value();
  }
  return self;
}

#include "arc/gen/stubs/ArcNotificationButton.inc"

@end

@implementation ArcNotificationItem

- (instancetype)initArcWithItem:(const message_center::NotificationItem&)item {
  if ((self = [super init])) {
    _title = base::SysUTF16ToNSString(item.title());
    _message = base::SysUTF16ToNSString(item.message());
  }
  return self;
}

#include "arc/gen/stubs/ArcNotificationItem.inc"

@end
