// Web notifications go to the app's ArcNotificationCenter instead of the
// Alerts helper (spec: "Web notifications"); the app reports user actions on
// the ArcNotification object.

#import "arc/api/ArcCore.h"

#include <memory>
#include <optional>
#include <set>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/strings/strcat.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/notifications/notification_common.h"
#include "chrome/browser/notifications/notification_display_service_impl.h"
#include "chrome/browser/notifications/notification_handler.h"
#include "chrome/browser/notifications/notification_platform_bridge.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/themes/theme_service.h"
#include "chrome/browser/themes/theme_service_factory.h"
#include "chrome/common/notifications/notification_constants.h"
#include "chrome/common/notifications/notification_operation.h"
#include "components/url_formatter/elide_url.h"
#include "content/public/browser/page_navigator.h"
#include "content/public/browser/web_contents.h"
#include "net/base/apple/url_conversions.h"
#include "ui/base/models/image_model.h"
#include "ui/base/window_open_disposition.h"
#include "ui/gfx/image/image.h"
#include "ui/gfx/image/image_skia.h"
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

// Chrome shows the origin as the subtitle of web notifications that carry no
// context message of their own (notification_utils.cc, macOS).
std::u16string ContextMessage(const message_center::Notification& notification,
                              NotificationHandler::Type type) {
  if (!notification.context_message().empty() ||
      type == NotificationHandler::Type::EXTENSION ||
      !notification.origin_url().is_valid()) {
    return notification.context_message();
  }
  return url_formatter::FormatOriginForSecurityDisplay(
      url::Origin::Create(notification.origin_url()),
      url_formatter::SchemeDisplay::OMIT_HTTP_AND_HTTPS);
}

// The values of UNNotificationDefaultActionIdentifier and
// UNNotificationDismissActionIdentifier.
NSString* const kDefaultActionIdentifier =
    @"com.apple.UNNotificationDefaultActionIdentifier";
NSString* const kDismissActionIdentifier =
    @"com.apple.UNNotificationDismissActionIdentifier";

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
    Displayed()[arcNotification.arc_key] = arcNotification;
    [center display:arcNotification];
  }

  void Close(Profile* profile, const std::string& notification_id) override {
    NSString* identifier = base::SysUTF8ToNSString(notification_id);
    NSString* key = NotificationKey(NotificationProfileKey(profile), identifier);
    if (!Displayed()[key]) {
      return;
    }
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
    // TODO(arc-alive): spec-questions.md Q87 (type is taken to be Chromium's
    // NotificationHandler::Type, which routes the app's response; the local
    // and qualified context ids, permanent and category are inferred).
    _type = static_cast<NSInteger>(type);
    _browserContextLocalID =
        base::SysUTF8ToNSString(profile->GetBaseName().value());
    _browserContextQualifiedID = [NSString
        stringWithFormat:@"%@%@", _browserContextLocalID,
                         profile->IsOffTheRecord() ? @"|incognito" : @""];
    _title = base::SysUTF16ToNSString(notification.title());
    _message = base::SysUTF16ToNSString(notification.message());
    _contextMessage =
        base::SysUTF16ToNSString(ContextMessage(notification, type));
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
    _priority = notification.priority();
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
    _category = @"";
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
    [Displayed() removeObjectForKey:_key];
  }
}

// TODO(arc-alive): spec-questions.md Q88 (a negative index is taken to be a
// click on the notification body, 0... the action buttons).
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

// TODO(arc-alive): spec-questions.md Q88 (the argument's class is not known;
// a UNNotificationResponse or a dictionary with "operation", "buttonIndex"
// and "reply" is accepted).
- (void)didReceiveResponse:(id)response {
  // A UNNotificationResponse, read without linking UserNotifications.
  if ([response respondsToSelector:@selector(actionIdentifier)]) {
    NSString* action = [response valueForKey:@"actionIdentifier"];
    if ([action isEqualToString:kDismissActionIdentifier]) {
      [self didClose:YES];
      return;
    }
    id reply = [response respondsToSelector:@selector(userText)]
                   ? [response valueForKey:@"userText"]
                   : nil;
    int index = kNotificationInvalidButtonIndex;
    if ([action isKindOfClass:[NSString class]] &&
        ![action isEqualToString:kDefaultActionIdentifier]) {
      NSScanner* scanner = [NSScanner scannerWithString:action];
      [scanner scanUpToCharactersFromSet:NSCharacterSet.decimalDigitCharacterSet
                              intoString:nil];
      [scanner scanInt:&index];
    }
    [self didClick:index input:reply];
    return;
  }
  if (![response isKindOfClass:[NSDictionary class]]) {
    return;
  }
  NSDictionary* dictionary = response;
  NSNumber* operation = dictionary[@"operation"];
  NSNumber* buttonIndex = dictionary[@"buttonIndex"];
  switch (static_cast<NotificationOperation>(operation.intValue)) {
    case NotificationOperation::kClose:
      [self didClose:YES];
      break;
    case NotificationOperation::kSettings:
      [self didClickSettings];
      break;
    default:
      [self didClick:buttonIndex ? buttonIndex.intValue
                                 : kNotificationInvalidButtonIndex
               input:dictionary[@"reply"]];
      break;
  }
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
