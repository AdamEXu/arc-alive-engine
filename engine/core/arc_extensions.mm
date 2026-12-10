#import "arc/core/arc_extensions.h"

#include <objc/runtime.h>

#include <memory>
#include <string>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_ext_windows.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_navigation_values.h"
#import "arc/core/arc_stub_support.h"
#include "components/input/native_web_keyboard_event.h"
#include "ui/events/keycodes/keyboard_codes.h"
#include "base/files/file_path.h"
#include "base/functional/callback_helpers.h"
#include "base/task/current_thread.h"
#include "base/memory/raw_ptr.h"
#include "base/one_shot_event.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_observation.h"
#include "base/strings/strcat.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/values.h"
#include "chrome/browser/extensions/api/omnibox/omnibox_api.h"
#include "chrome/browser/extensions/commands/command_service.h"
#include "chrome/browser/extensions/context_menu_matcher.h"
#include "chrome/browser/extensions/menu_manager.h"
#include "chrome/browser/extensions/error_console/error_console.h"
#include "chrome/browser/extensions/extension_action_dispatcher.h"
#include "chrome/browser/extensions/extension_action_runner.h"
#include "chrome/browser/extensions/extension_util.h"
#include "base/strings/escape.h"
#include "content/public/browser/context_menu_params.h"
#include "extensions/common/api/extension_action/action_info.h"
#include "ui/menus/simple_menu_model.h"
#include "chrome/browser/extensions/webstore_install_with_prompt.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_observer.h"
#include "chrome/browser/ui/extensions/extension_popup_types.h"
#include "chrome/browser/ui/toolbar/toolbar_actions_model.h"
#include "chrome/common/extensions/api/omnibox/omnibox_handler.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "chrome/grit/generated_resources.h"
#include "components/sessions/content/session_tab_helper.h"
#include "components/strings/grit/components_strings.h"
#include "components/url_formatter/url_formatter.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/page_navigator.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/common/isolated_world_ids.h"
#include "extensions/browser/disable_reason.h"
#include "extensions/browser/event_router.h"
#include "extensions/browser/extension_action.h"
#include "extensions/browser/extension_action_manager.h"
#include "extensions/browser/extension_error.h"
#include "extensions/browser/unloaded_extension_reason.h"
#include "extensions/browser/extension_host.h"
#include "extensions/browser/extension_registrar.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_registry_observer.h"
#include "extensions/browser/extension_system.h"
#include "extensions/browser/management_policy.h"
#include "extensions/browser/permissions_manager.h"
#include "extensions/browser/permissions/site_permissions_helper.h"
#include "extensions/browser/process_manager.h"
#include "extensions/browser/ui_util.h"
#include "extensions/browser/uninstall_reason.h"
#include "extensions/browser/unpacked_installer.h"
#include "extensions/browser/webstore_install_result.h"
#include "extensions/common/extension.h"
#include "extensions/common/extension_set.h"
#include "extensions/common/manifest.h"
#include "extensions/common/manifest_constants.h"
#include "extensions/common/api/extension_action/action_info.h"
#include "extensions/common/manifest_handlers/icons_handler.h"
#include "extensions/common/manifest_handlers/manifest_url_handlers.h"
#include "extensions/common/manifest_handlers/options_page_info.h"
#include "extensions/common/permissions/permission_message.h"
#include "extensions/common/permissions/permission_set.h"
#include "extensions/common/permissions/permissions_data.h"
#include "extensions/grit/extensions_browser_resources.h"
#include "net/base/apple/url_conversions.h"
#include "ui/base/l10n/l10n_util.h"
#include "ui/base/resource/resource_bundle.h"
#include "ui/base/window_open_disposition.h"
#include "ui/gfx/image/image.h"

using extensions::Extension;
using extensions::ExtensionAction;

namespace {

// Chromium's webstore_install::Result numbering; the app only tells 0
// (success) from non-zero (runtime-observations.md 10.19).
NSUInteger InstallResult(extensions::webstore_install::Result result) {
  return static_cast<NSUInteger>(result);
}

std::string ExtensionIdFrom(id value) {
  if ([value isKindOfClass:[NSString class]]) {
    return base::SysNSStringToUTF8(value);
  }
  if ([value respondsToSelector:@selector(id)]) {
    id inner = [value performSelector:@selector(id)];
    if ([inner isKindOfClass:[NSString class]]) {
      return base::SysNSStringToUTF8(inner);
    }
  }
  return std::string();
}

NSString* StringFromValue(id value) {
  if ([value isKindOfClass:[NSString class]]) {
    return value;
  }
  if ([value isKindOfClass:[NSURL class]]) {
    return [value isFileURL] ? [value path] : [value absoluteString];
  }
  return nil;
}

NSImage* DefaultExtensionIcon() {
  return ui::ResourceBundle::GetSharedInstance()
      .GetNativeImageNamed(IDR_EXTENSION_DEFAULT_ICON)
      .ToNSImage();
}

NSImage* ExtensionIcon(const Extension* extension) {
  for (ExtensionIconSet::Match match :
       {ExtensionIconSet::Match::kBigger, ExtensionIconSet::Match::kSmaller}) {
    extensions::ExtensionResource resource =
        extensions::IconsInfo::GetIconResource(extension, 128, match);
    if (resource.empty()) {
      continue;
    }
    base::FilePath path = extension->path().Append(resource.relative_path());
    NSImage* image = [[NSImage alloc]
        initWithContentsOfFile:base::SysUTF8ToNSString(path.value())];
    if (image) {
      return image;
    }
  }
  return DefaultExtensionIcon();
}

// The tab the app is most plausibly showing in `browser`.
content::WebContents* ActiveWebContents(ArcBrowser* browser) {
  content::WebContents* fallback = nullptr;
  for (ArcWebContents* contents in browser.arc_webContentsList.reverseObjectEnumerator) {
    content::WebContents* web_contents = contents.arc_webContents;
    if (!web_contents) {
      continue;
    }
    if (contents.visibility == 2) {
      return web_contents;
    }
    if (!fallback) {
      fallback = web_contents;
    }
  }
  return fallback;
}

int TabIdFor(content::WebContents* web_contents) {
  if (!web_contents) {
    return ExtensionAction::kDefaultTabId;
  }
  SessionID id = sessions::SessionTabHelper::IdForTab(web_contents);
  return id.is_valid() ? id.id() : ExtensionAction::kDefaultTabId;
}

NSArray<ArcBrowser*>* BrowsersForProfile(Profile* profile) {
  NSMutableArray<ArcBrowser*>* browsers = [NSMutableArray array];
  for (ArcBrowser* browser in [ArcBrowserApplication arc_current].arc_openBrowsers) {
    if (browser.context.arc_profile == profile) {
      [browsers addObject:browser];
    }
  }
  return browsers;
}

ArcBrowser* AnyBrowserForProfile(Profile* profile) {
  for (ArcBrowser* browser in [ArcBrowserApplication arc_current].arc_openBrowsers) {
    if (browser.context.arc_profile &&
        browser.context.arc_profile->GetOriginalProfile() ==
            profile->GetOriginalProfile()) {
      return browser;
    }
  }
  return nil;
}

}  // namespace

@interface ArcExtensionInfo ()
- (instancetype)initArcWithExtension:(const Extension*)extension
                             profile:(Profile*)profile;
@end

@interface ArcExtensionToolbarAction ()
- (instancetype)initArcWithExtension:(const Extension*)extension
                             browser:(ArcBrowser*)browser;
@end

@interface ArcExtensionCommand ()
- (instancetype)initArcWithExtensionId:(NSString*)extensionId
                               command:(const ui::Command&)command;
@end

@interface ArcExtensionRuntimeError ()
- (instancetype)initArcWithError:(const extensions::ExtensionError*)error;
@end

@interface ArcExtensionRuntimeErrorStackFrame ()
- (instancetype)initArcWithFrame:(const extensions::StackFrame&)frame;
@end

@interface ArcBrowserContextExtensions ()
- (void)arc_didEnable:(const std::string&)extensionId;
- (void)arc_didDisable:(const std::string&)extensionId;
- (void)arc_didInstall:(const std::string&)extensionId;
- (void)arc_didUninstall:(const std::string&)extensionId;
- (void)arc_didAddError:(const extensions::ExtensionError*)error;
- (void)arc_toolbarActionsChanged;
- (void)arc_toolbarActionUpdated:(const std::string&)extensionId;
- (void)arc_pinnedActionsChanged;
- (void)arc_extensionSystemReady;
- (void)arc_announceToolbar;
- (BOOL)arc_hasUnannouncedBrowser;
@end

namespace arc {

// Observes one profile's extension system for its ArcBrowserContextExtensions.
class ExtensionsBridge : public extensions::ExtensionRegistryObserver,
                         public ToolbarActionsModel::Observer,
                         public extensions::ErrorConsole::Observer,
                         public ProfileObserver {
 public:
  ExtensionsBridge(Profile* profile, ArcBrowserContextExtensions* owner)
      : profile_(profile), owner_(owner) {
    profile_observation_.Observe(profile);
    registry_observation_.Observe(
        extensions::ExtensionRegistry::Get(profile->GetOriginalProfile()));
    if (ToolbarActionsModel* model = ToolbarActionsModel::Get(profile)) {
      toolbar_observation_.Observe(model);
    }
    if (extensions::ErrorConsole* console =
            extensions::ErrorConsole::Get(profile->GetOriginalProfile())) {
      error_observation_.Observe(console);
    }
    extensions::ExtensionSystem::Get(profile->GetOriginalProfile())
        ->ready()
        .Post(FROM_HERE, base::BindOnce(&ExtensionsBridge::OnSystemReady,
                                        weak_factory_.GetWeakPtr()));
  }
  ExtensionsBridge(const ExtensionsBridge&) = delete;
  ExtensionsBridge& operator=(const ExtensionsBridge&) = delete;
  ~ExtensionsBridge() override = default;

  Profile* profile() const { return profile_; }
  bool alive() const { return profile_ != nullptr; }

  // extensions::ExtensionRegistryObserver:
  void OnExtensionEnabled(content::BrowserContext* browser_context,
                          const Extension* extension) override {
    [Owner() arc_didEnable:extension->id()];
  }
  void OnExtensionUnloaded(content::BrowserContext* browser_context,
                           const Extension* extension,
                           extensions::UnloadedExtensionReason reason) override {
    if (reason == extensions::UnloadedExtensionReason::DISABLE) {
      [Owner() arc_didDisable:extension->id()];
    }
  }
  void OnExtensionInstalled(content::BrowserContext* browser_context,
                            const Extension* extension,
                            bool is_update) override {
    if (!is_update) {
      [Owner() arc_didInstall:extension->id()];
    }
  }
  void OnExtensionUninstalled(content::BrowserContext* browser_context,
                              const Extension* extension,
                              extensions::UninstallReason reason) override {
    [Owner() arc_didUninstall:extension->id()];
  }
  void OnShutdown(extensions::ExtensionRegistry* registry) override {
    registry_observation_.Reset();
  }

  // ToolbarActionsModel::Observer:
  void OnToolbarActionAdded(const ToolbarActionsModel::ActionId& id) override {
    [Owner() arc_toolbarActionsChanged];
  }
  void OnToolbarActionRemoved(const ToolbarActionsModel::ActionId& id) override {
    [Owner() arc_toolbarActionsChanged];
  }
  void OnToolbarActionUpdated(const ToolbarActionsModel::ActionId& id) override {
    [Owner() arc_toolbarActionUpdated:id];
  }
  void OnToolbarModelInitialized() override {
    [Owner() arc_toolbarActionsChanged];
  }
  void OnToolbarPinnedActionsChanged() override {
    [Owner() arc_pinnedActionsChanged];
  }
  void OnToolbarActionsModelShutdown() override {
    toolbar_observation_.Reset();
  }

  // extensions::ErrorConsole::Observer:
  void OnErrorAdded(const extensions::ExtensionError* error) override {
    [Owner() arc_didAddError:error];
  }
  void OnErrorConsoleDestroyed() override { error_observation_.Reset(); }

  // ProfileObserver:
  void OnProfileWillBeDestroyed(Profile* profile) override {
    toolbar_observation_.Reset();
    error_observation_.Reset();
    registry_observation_.Reset();
    profile_observation_.Reset();
    profile_ = nullptr;
  }

 private:
  ArcBrowserContextExtensions* Owner() const {
    return arc::IsShuttingDown() ? nil : owner_;
  }

  void OnSystemReady() {
    KeepDeveloperModeForUnpackedExtensions();
    [Owner() arc_extensionSystemReady];
  }

  // Developer mode is on where an unpacked extension is installed (see
  // installExtensionFromUnpackedPath:). Chromium 158 keeps that pref in
  // Secure Preferences and older versions in Preferences, so a profile that a
  // newer engine has opened can come back with it off and its unpacked
  // extensions disabled.
  void KeepDeveloperModeForUnpackedExtensions() {
    Profile* original = profile_->GetOriginalProfile();
    if (original->GetPrefs()->GetBoolean(prefs::kExtensionsUIDeveloperMode)) {
      return;
    }
    for (const auto& extension :
         extensions::ExtensionRegistry::Get(original)
             ->GenerateInstalledExtensionsSet()) {
      if (extension->location() ==
          extensions::mojom::ManifestLocation::kUnpacked) {
        extensions::util::SetDeveloperModeForProfile(original, true);
        return;
      }
    }
  }

  raw_ptr<Profile> profile_;
  __weak ArcBrowserContextExtensions* owner_;
  base::ScopedObservation<Profile, ProfileObserver> profile_observation_{this};
  base::ScopedObservation<extensions::ExtensionRegistry,
                          extensions::ExtensionRegistryObserver>
      registry_observation_{this};
  base::ScopedObservation<ToolbarActionsModel, ToolbarActionsModel::Observer>
      toolbar_observation_{this};
  base::ScopedObservation<extensions::ErrorConsole,
                          extensions::ErrorConsole::Observer>
      error_observation_{this};
  base::WeakPtrFactory<ExtensionsBridge> weak_factory_{this};
};

// A Web Store install whose consent comes from the app instead of Chrome's
// install dialog.
class ArcWebstoreInstaller : public extensions::WebstoreInstallWithPrompt {
 public:
  ArcWebstoreInstaller(const std::string& id,
                       Profile* profile,
                       BOOL unattended,
                       ArcBrowserContext* context,
                       Callback callback)
      : WebstoreInstallWithPrompt(id, profile, gfx::NativeWindow(),
                                  std::move(callback)),
        unattended_(unattended),
        context_(context) {
    set_show_post_install_ui(false);
  }

 protected:
  ~ArcWebstoreInstaller() override = default;

  std::unique_ptr<extensions::InstallPromptData> CreateInstallPrompt()
      const override {
    return nullptr;
  }

  void OnManifestParsed() override {
    ArcBrowserContext* context = context_;
    // WebstoreStandaloneInstaller::id() hides the Objective-C `id` here.
    NSObject<ArcBrowserContextDelegate>* delegate = context.arc_delegate;
    SEL prompt = @selector(browserContext:
                  extensionPermissionPrompt:extensionInfo:withMessages:completion:);
    scoped_refptr<const Extension> display = GetLocalizedExtensionForDisplay();
    if (unattended_ || !display || ![delegate respondsToSelector:prompt]) {
      ProceedWithInstallPrompt();
      return;
    }
    NSMutableArray<NSString*>* messages = [NSMutableArray array];
    for (const extensions::PermissionMessage& message :
         display->permissions_data()->GetPermissionMessages()) {
      [messages addObject:base::SysUTF16ToNSString(message.message())];
    }
    ArcExtensionInfo* info =
        [[ArcExtensionInfo alloc] initArcWithExtension:display.get()
                                               profile:profile()];
    scoped_refptr<ArcWebstoreInstaller> self_ref(this);
    [delegate browserContext:context
        extensionPermissionPrompt:nil
                    extensionInfo:info
                     withMessages:messages
                       completion:^(BOOL accepted) {
                         if (accepted) {
                           self_ref->ProceedWithInstallPrompt();
                         } else {
                           self_ref->CompleteInstall(
                               extensions::webstore_install::USER_CANCELLED,
                               "The user declined the installation");
                         }
                       }];
  }

 private:
  BOOL unattended_;
  __weak ArcBrowserContext* context_;
};

}  // namespace arc

@implementation ArcBrowserContextExtensions {
  __weak id<ArcBrowserContextExtensionsDelegate> _delegate;
  std::unique_ptr<arc::ExtensionsBridge> _bridge;
  BOOL _readyNotified;
  BOOL _toolbarChangePending;
  NSMutableSet<NSString*>* _pendingActionUpdates;
}

- (Profile*)arc_profile {
  Profile* profile = self.owner.arc_profile;
  if (profile && !_bridge) {
    _bridge = std::make_unique<arc::ExtensionsBridge>(profile, self);
  }
  return profile;
}

- (Profile*)arc_originalProfile {
  Profile* profile = [self arc_profile];
  return profile ? profile->GetOriginalProfile() : nullptr;
}

- (void)setDelegate:(id<ArcBrowserContextExtensionsDelegate>)delegate {
  _delegate = delegate;
  Profile* profile = [self arc_originalProfile];
  if (profile && extensions::ExtensionSystem::Get(profile)->is_ready()) {
    __weak ArcBrowserContextExtensions* weakSelf = self;
    ArcPostToMain(^{
      [weakSelf arc_extensionSystemReady];
    });
  }
}

- (BOOL)isExtensionSystemReady {
  Profile* profile = [self arc_originalProfile];
  return profile && extensions::ExtensionSystem::Get(profile)->is_ready();
}

- (NSArray<ArcExtensionInfo*>*)listExtensions {
  Profile* profile = [self arc_originalProfile];
  if (!profile) {
    return @[];
  }
  // The app lists extensions right after creating a browser and stock then
  // announces the toolbar once (runtime-observations.md 7.3, 7.6). The app
  // also lists extensions in answer to every toolbar update, so a listing
  // must never announce to a browser again (integration report 002, 1).
  if ([self arc_hasUnannouncedBrowser]) {
    __weak ArcBrowserContextExtensions* weakSelf = self;
    ArcPostToMain(^{
      [weakSelf arc_announceToolbar];
    });
  }
  NSMutableArray<ArcExtensionInfo*>* result = [NSMutableArray array];
  for (const auto& extension :
       extensions::ExtensionRegistry::Get(profile)
           ->GenerateInstalledExtensionsSet()) {
    if (!extensions::ui_util::ShouldDisplayInExtensionSettings(*extension)) {
      continue;
    }
    [result addObject:[[ArcExtensionInfo alloc]
                          initArcWithExtension:extension.get()
                                       profile:profile]];
  }
  return result;
}

- (ArcExtensionInfo*)getExtensionInfo:(NSString*)extensionInfo {
  Profile* profile = [self arc_originalProfile];
  std::string extension_id = ExtensionIdFrom(extensionInfo);
  if (!profile || extension_id.empty()) {
    return nil;
  }
  const Extension* extension =
      extensions::ExtensionRegistry::Get(profile)->GetInstalledExtension(
          extension_id);
  return extension ? [[ArcExtensionInfo alloc] initArcWithExtension:extension
                                                            profile:profile]
                   : nil;
}

- (void)enableExtension:(id)extension {
  Profile* profile = [self arc_originalProfile];
  std::string extension_id = ExtensionIdFrom(extension);
  if (profile && !extension_id.empty()) {
    extensions::ExtensionRegistrar::Get(profile)->EnableExtension(extension_id);
  }
}

- (void)disableExtension:(id)extension {
  Profile* profile = [self arc_originalProfile];
  std::string extension_id = ExtensionIdFrom(extension);
  if (profile && !extension_id.empty()) {
    extensions::ExtensionRegistrar::Get(profile)->DisableExtension(
        extension_id, {extensions::disable_reason::DISABLE_USER_ACTION});
  }
}

- (void)reloadExtension:(id)reloadExtension {
  Profile* profile = [self arc_originalProfile];
  std::string extension_id = ExtensionIdFrom(reloadExtension);
  if (profile && !extension_id.empty()) {
    extensions::ExtensionRegistrar::Get(profile)->ReloadExtension(extension_id);
  }
}

- (void)uninstallExtension:(id)uninstallExtension {
  Profile* profile = [self arc_originalProfile];
  std::string extension_id = ExtensionIdFrom(uninstallExtension);
  if (!profile || extension_id.empty() ||
      !extensions::ExtensionRegistry::Get(profile)->GetInstalledExtension(
          extension_id)) {
    return;
  }
  std::u16string error;
  if (!extensions::ExtensionRegistrar::Get(profile)->UninstallExtension(
          extension_id, extensions::UNINSTALL_REASON_USER_INITIATED, &error)) {
    [self arc_didFail:extension_id
        internalError:base::SysUTF16ToNSString(error)];
  }
}

- (void)installExtensionFromUnpackedPath:(id)unpackedPath
                              completion:(void (^)(NSString*, NSUInteger))completion {
  void (^callback)(NSString*, NSUInteger) = [completion copy];
  Profile* profile = [self arc_originalProfile];
  NSString* path = StringFromValue(unpackedPath);
  if (!profile || !path.length) {
    ArcPostCompletion(callback, ^{
      callback(@"", InstallResult(extensions::webstore_install::OTHER_ERROR));
    });
    return;
  }
  // Chromium keeps unpacked extensions disabled outside developer mode. Stock
  // profiles have it on only where an unpacked extension is installed
  // (runtime-observations.md 10.19), so it is turned on here and nowhere else.
  if (!profile->GetPrefs()->GetBoolean(prefs::kExtensionsUIDeveloperMode)) {
    extensions::util::SetDeveloperModeForProfile(profile, true);
  }
  scoped_refptr<extensions::UnpackedInstaller> installer =
      extensions::UnpackedInstaller::Create(profile);
  installer->set_be_noisy_on_failure(false);
  __weak ArcBrowserContextExtensions* weakSelf = self;
  installer->set_completion_callback(base::BindOnce(
      ^(const Extension* extension, const base::FilePath& file_path,
        const std::u16string& error) {
        NSString* extensionId =
            extension ? base::SysUTF8ToNSString(extension->id()) : @"";
        if (!extension) {
          [weakSelf arc_didFailLoadUnpacked:base::SysUTF8ToNSString(
                                                file_path.value())
                              manifestError:base::SysUTF16ToNSString(error)];
        }
        NSUInteger result =
            InstallResult(extension ? extensions::webstore_install::SUCCESS
                                    : extensions::webstore_install::INVALID_MANIFEST);
        ArcPostCompletion(callback, ^{
          callback(extensionId, result);
        });
      }));
  installer->Load(base::FilePath(base::SysNSStringToUTF8(path)));
}

- (void)installExtensionFromWebstore:(id)webstore
                          unattended:(BOOL)unattended
                          completion:(void (^)(NSString*, NSUInteger))completion {
  void (^callback)(NSString*, NSUInteger) = [completion copy];
  [self installExtensionFromWebstoreWithDetails:webstore
                                     unattended:unattended
                                     completion:^(NSString* extensionId,
                                                  NSUInteger result, NSInteger detail1,
                                                  NSInteger detail2, NSInteger detail3,
                                                  NSInteger detail4) {
                                       callback(extensionId, result);
                                     }];
}

// The four detail integers are install diagnostics the engine does not
// collect (spec/arccore-interface.md row 5); they are 0 until Q144 settles
// their meaning.
- (void)installExtensionFromWebstoreWithDetails:(NSString*)webstore
                                     unattended:(BOOL)unattended
                                     completion:(void (^)(NSString*, NSUInteger,
                                                          NSInteger, NSInteger,
                                                          NSInteger, NSInteger))completion {
  void (^callback)(NSString*, NSUInteger, NSInteger, NSInteger, NSInteger,
                   NSInteger) = [completion copy];
  Profile* profile = [self arc_originalProfile];
  std::string extension_id = ExtensionIdFrom(webstore);
  NSString* extensionId = base::SysUTF8ToNSString(extension_id);
  if (!profile || extension_id.empty()) {
    ArcPostCompletion(callback, ^{
      callback(extensionId, InstallResult(extensions::webstore_install::INVALID_ID),
               0, 0, 0, 0);
    });
    return;
  }
  auto installer = base::MakeRefCounted<arc::ArcWebstoreInstaller>(
      extension_id, profile, unattended, self.owner,
      base::BindOnce(^(bool success, const std::string& error,
                       extensions::webstore_install::Result result) {
        ArcPostCompletion(callback, ^{
          callback(extensionId, InstallResult(result), 0, 0, 0, 0);
        });
      }));
  installer->BeginInstall();
}

- (id)getAllExtensionCommands {
  Profile* profile = [self arc_originalProfile];
  NSMutableArray<ArcExtensionCommand*>* result = [NSMutableArray array];
  if (!profile) {
    return result;
  }
  extensions::CommandService* service = extensions::CommandService::Get(profile);
  for (const auto& extension :
       extensions::ExtensionRegistry::Get(profile)->enabled_extensions()) {
    NSString* extensionId = base::SysUTF8ToNSString(extension->id());
    ui::CommandMap commands;
    if (service->GetNamedCommands(extension->id(),
                                  extensions::CommandService::ACTIVE,
                                  extensions::CommandService::ANY_SCOPE,
                                  &commands)) {
      for (const auto& [name, command] : commands) {
        [result addObject:[[ArcExtensionCommand alloc]
                              initArcWithExtensionId:extensionId
                                             command:command]];
      }
    }
    const extensions::ActionInfo* action_info =
        extensions::ActionInfo::GetExtensionActionInfo(extension.get());
    extensions::Command action_command;
    if (action_info &&
        service->GetExtensionActionCommand(
            extension->id(), action_info->type,
            extensions::CommandService::ACTIVE, &action_command, nullptr) &&
        action_command.accelerator().key_code() != ui::VKEY_UNKNOWN) {
      [result addObject:[[ArcExtensionCommand alloc]
                            initArcWithExtensionId:extensionId
                                           command:action_command]];
    }
  }
  return result;
}

- (void)executeExtensionCommand:(id)extensionCommand commandName:(id)commandName {
  Profile* profile = [self arc_originalProfile];
  std::string extension_id = ExtensionIdFrom(extensionCommand);
  NSString* name = StringFromValue(commandName);
  if (!profile || extension_id.empty() || !name.length) {
    return;
  }
  std::string command = base::SysNSStringToUTF8(name);
  if (command == "_execute_action" || command == "_execute_browser_action" ||
      command == "_execute_page_action") {
    if (ArcBrowser* browser = AnyBrowserForProfile(self.owner.arc_profile)) {
      arc::BrowserExecuteExtensionAction(browser, base::SysUTF8ToNSString(extension_id));
    }
    return;
  }
  base::ListValue args;
  args.Append(command);
  auto event = std::make_unique<extensions::Event>(
      extensions::events::COMMANDS_ON_COMMAND, "commands.onCommand",
      base::MakeRefCounted<extensions::EventArgs>(std::move(args)), profile);
  event->user_gesture = extensions::EventRouter::UserGestureState::kEnabled;
  extensions::EventRouter::Get(profile)->DispatchEventToExtension(
      extension_id, std::move(event));
}

- (id)getPinnedExtensionOrder {
  Profile* profile = [self arc_profile];
  ToolbarActionsModel* model = profile ? ToolbarActionsModel::Get(profile) : nullptr;
  NSMutableArray<NSString*>* result = [NSMutableArray array];
  if (model) {
    for (const auto& action_id : model->pinned_action_ids()) {
      [result addObject:base::SysUTF8ToNSString(action_id)];
    }
  }
  return result;
}

- (void)setPinnedExtensionOrder:(id)pinnedExtensionOrder {
  Profile* profile = [self arc_profile];
  ToolbarActionsModel* model = profile ? ToolbarActionsModel::Get(profile) : nullptr;
  if (!model || ![pinnedExtensionOrder isKindOfClass:[NSArray class]]) {
    return;
  }
  std::vector<std::string> wanted;
  for (id item in pinnedExtensionOrder) {
    std::string action_id = ExtensionIdFrom(item);
    if (!action_id.empty() && model->HasAction(action_id)) {
      wanted.push_back(action_id);
    }
  }
  std::vector<std::string> current = model->pinned_action_ids();
  for (const std::string& action_id : current) {
    if (std::find(wanted.begin(), wanted.end(), action_id) == wanted.end()) {
      model->SetActionVisibility(action_id, false);
    }
  }
  for (size_t i = 0; i < wanted.size(); ++i) {
    if (!model->IsActionPinned(wanted[i])) {
      model->SetActionVisibility(wanted[i], true);
    }
    model->MovePinnedAction(wanted[i], i);
  }
}

// MV2 background pages only; extension service workers are not reachable this
// way. Extension pages are not open to RenderFrameHost::ExecuteJavaScript.
- (BOOL)runJSInExtensionBackgroundPage:(id)extensionBackgroundPage
                               js_code:(id)js_code {
  Profile* profile = [self arc_originalProfile];
  std::string extension_id = ExtensionIdFrom(extensionBackgroundPage);
  NSString* code = StringFromValue(js_code);
  if (!profile || extension_id.empty() || !code) {
    return NO;
  }
  extensions::ExtensionHost* host =
      extensions::ProcessManager::Get(profile)->GetBackgroundHostForExtension(
          extension_id);
  if (!host || !host->host_contents()) {
    return NO;
  }
  host->host_contents()->GetPrimaryMainFrame()->ExecuteJavaScriptForTests(
      base::SysNSStringToUTF16(code), base::NullCallback(),
      content::ISOLATED_WORLD_ID_GLOBAL);
  return YES;
}

- (NSUInteger)hash {
  return self.owner.hash;
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  if (![other isKindOfClass:[ArcBrowserContextExtensions class]]) {
    return NO;
  }
  ArcBrowserContext* owner = self.owner;
  return owner && [owner isEqual:((ArcBrowserContextExtensions*)other).owner];
}

- (id<ArcBrowserContextExtensionsDelegate>)arc_delegateIfAllowed {
  return arc::IsShuttingDown() ? nil : _delegate;
}

- (void)arc_didEnable:(const std::string&)extensionId {
  id<ArcBrowserContextExtensionsDelegate> delegate = [self arc_delegateIfAllowed];
  if ([delegate respondsToSelector:@selector(browserContext:didEnableExtension:)]) {
    [delegate browserContext:self.owner
          didEnableExtension:base::SysUTF8ToNSString(extensionId)];
  }
}

- (void)arc_didDisable:(const std::string&)extensionId {
  id<ArcBrowserContextExtensionsDelegate> delegate = [self arc_delegateIfAllowed];
  if ([delegate respondsToSelector:@selector(browserContext:didDisableExtension:)]) {
    [delegate browserContext:self.owner
         didDisableExtension:base::SysUTF8ToNSString(extensionId)];
  }
}

- (void)arc_didInstall:(const std::string&)extensionId {
  id<ArcBrowserContextExtensionsDelegate> delegate = [self arc_delegateIfAllowed];
  if ([delegate respondsToSelector:@selector(browserContext:didInstallExtension:)]) {
    [delegate browserContext:self.owner
         didInstallExtension:base::SysUTF8ToNSString(extensionId)];
  }
}

- (void)arc_didUninstall:(const std::string&)extensionId {
  id<ArcBrowserContextExtensionsDelegate> delegate = [self arc_delegateIfAllowed];
  if ([delegate respondsToSelector:@selector(browserContext:didUninstallExtension:)]) {
    [delegate browserContext:self.owner
       didUninstallExtension:base::SysUTF8ToNSString(extensionId)];
  }
}

- (void)arc_didFailLoadUnpacked:(NSString*)path manifestError:(NSString*)error {
  id<ArcBrowserContextExtensionsDelegate> delegate = [self arc_delegateIfAllowed];
  if ([delegate respondsToSelector:@selector(browserContext:
                                       didFailLoadUnpacked:withManifestError:)]) {
    [delegate browserContext:self.owner
         didFailLoadUnpacked:path ?: @""
           withManifestError:error ?: @""];
  }
}

- (void)arc_didFail:(const std::string&)extensionId
      internalError:(NSString*)error {
  id<ArcBrowserContextExtensionsDelegate> delegate = [self arc_delegateIfAllowed];
  if ([delegate respondsToSelector:@selector(browserContext:
                                                    didFail:withInternalError:)]) {
    [delegate browserContext:self.owner
                     didFail:base::SysUTF8ToNSString(extensionId)
           withInternalError:error ?: @""];
  }
}

- (void)arc_didAddError:(const extensions::ExtensionError*)error {
  id<ArcBrowserContextExtensionsDelegate> delegate = [self arc_delegateIfAllowed];
  NSString* extensionId = base::SysUTF8ToNSString(error->extension_id());
  NSString* message = base::SysUTF16ToNSString(error->message());
  switch (error->type()) {
    case extensions::ExtensionError::Type::kRuntimeError:
      if ([delegate respondsToSelector:@selector(browserContext:
                                                        didFail:withRuntimeError:)]) {
        [delegate browserContext:self.owner
                         didFail:extensionId
                withRuntimeError:[[ArcExtensionRuntimeError alloc]
                                     initArcWithError:error]];
      }
      break;
    case extensions::ExtensionError::Type::kManifestError:
      if ([delegate respondsToSelector:@selector(browserContext:
                                                        didFail:withManifestError:)]) {
        [delegate browserContext:self.owner
                         didFail:extensionId
               withManifestError:message];
      }
      break;
    case extensions::ExtensionError::Type::kInternalError:
    case extensions::ExtensionError::Type::kNumErrorTypes:
      [self arc_didFail:error->extension_id() internalError:message];
      break;
  }
}

- (void)arc_extensionSystemReady {
  id<ArcBrowserContextExtensionsDelegate> delegate = [self arc_delegateIfAllowed];
  if (_readyNotified || !delegate) {
    return;
  }
  _readyNotified = YES;
  if ([delegate respondsToSelector:@selector(browserContextDidExtensionSystemReady:)]) {
    [delegate browserContextDidExtensionSystemReady:self.owner];
  }
}

- (void)arc_pinnedActionsChanged {
  id<ArcBrowserContextExtensionsDelegate> delegate = [self arc_delegateIfAllowed];
  if ([delegate respondsToSelector:@selector(browserContext:
                                       didChangePinnedExtensionOrder:)]) {
    [delegate browserContext:self.owner
        didChangePinnedExtensionOrder:[self getPinnedExtensionOrder]];
  }
  [self arc_toolbarActionsChanged];
}

// What the app sees of a browser's toolbar; updates whose actions read the
// same are not sent.
NSString* ToolbarSignature(NSArray<ArcExtensionToolbarAction*>* actions) {
  NSMutableArray<NSString*>* parts = [NSMutableArray array];
  for (ArcExtensionToolbarAction* action in actions) {
    [parts addObject:[NSString stringWithFormat:@"%@|%@|%d|%@", action.id,
                                                action.pinnedPosition,
                                                action.enabled,
                                                action.accessibleName]];
  }
  return [parts componentsJoinedByString:@"\n"];
}

NSMapTable<ArcBrowser*, NSString*>* SentToolbars() {
  static NSMapTable<ArcBrowser*, NSString*>* sent =
      [NSMapTable weakToStrongObjectsMapTable];
  return sent;
}

- (BOOL)arc_hasUnannouncedBrowser {
  Profile* profile = self.owner.arc_profile;
  if (!profile) {
    return NO;
  }
  for (ArcBrowser* browser in BrowsersForProfile(profile)) {
    if (![SentToolbars() objectForKey:browser]) {
      return YES;
    }
  }
  return NO;
}

// Model notifications come in bursts (one per action, several per load);
// they are folded into one update per browser per main loop turn.
- (void)arc_toolbarActionsChanged {
  if (_toolbarChangePending) {
    return;
  }
  _toolbarChangePending = YES;
  __weak ArcBrowserContextExtensions* weakSelf = self;
  ArcPostToMain(^{
    ArcBrowserContextExtensions* strongSelf = weakSelf;
    if (strongSelf) {
      strongSelf->_toolbarChangePending = NO;
      [strongSelf arc_sendToolbarIfChanged];
    }
  });
}

- (void)arc_sendToolbarIfChanged {
  Profile* profile = self.owner.arc_profile;
  if (!profile || arc::IsShuttingDown()) {
    return;
  }
  for (ArcBrowser* browser in BrowsersForProfile(profile)) {
    NSArray<ArcExtensionToolbarAction*>* actions =
        arc::ToolbarActionsForBrowser(browser);
    NSString* signature = ToolbarSignature(actions);
    NSString* sent = [SentToolbars() objectForKey:browser];
    if (!sent || [sent isEqualToString:signature]) {
      // Browsers that were never announced get the full announcement on
      // their first listing instead.
      continue;
    }
    [SentToolbars() setObject:signature forKey:browser];
    id<ArcBrowserDelegate> delegate = browser.arc_delegate;
    if ([delegate respondsToSelector:@selector(browser:
                                         didUpdateExtensionToolbarActions:)]) {
      [delegate browser:browser didUpdateExtensionToolbarActions:actions];
    }
  }
}

- (void)arc_announceToolbar {
  Profile* profile = self.owner.arc_profile;
  if (!profile || arc::IsShuttingDown()) {
    return;
  }
  for (ArcBrowser* browser in BrowsersForProfile(profile)) {
    if ([SentToolbars() objectForKey:browser]) {
      continue;
    }
    NSArray<ArcExtensionToolbarAction*>* actions =
        arc::ToolbarActionsForBrowser(browser);
    [SentToolbars() setObject:ToolbarSignature(actions) forKey:browser];
    id<ArcBrowserDelegate> delegate = browser.arc_delegate;
    if ([delegate respondsToSelector:@selector(browser:
                                         didUpdateExtensionToolbarAction:)]) {
      for (ArcExtensionToolbarAction* action in actions) {
        [delegate browser:browser didUpdateExtensionToolbarAction:action];
      }
    }
    if ([delegate respondsToSelector:@selector(browser:
                                         didUpdateExtensionToolbarActions:)]) {
      [delegate browser:browser didUpdateExtensionToolbarActions:actions];
    }
  }
}

- (void)arc_toolbarActionUpdated:(const std::string&)extensionId {
  NSString* identifier = base::SysUTF8ToNSString(extensionId);
  if ([_pendingActionUpdates containsObject:identifier]) {
    return;
  }
  if (!_pendingActionUpdates) {
    _pendingActionUpdates = [NSMutableSet set];
  }
  [_pendingActionUpdates addObject:identifier];
  __weak ArcBrowserContextExtensions* weakSelf = self;
  ArcPostToMain(^{
    ArcBrowserContextExtensions* strongSelf = weakSelf;
    if (strongSelf) {
      [strongSelf->_pendingActionUpdates removeObject:identifier];
      [strongSelf arc_sendActionUpdate:base::SysNSStringToUTF8(identifier)];
    }
  });
}

- (void)arc_sendActionUpdate:(const std::string&)extensionId {
  Profile* profile = self.owner.arc_profile;
  if (!profile || arc::IsShuttingDown()) {
    return;
  }
  const Extension* extension =
      extensions::ExtensionRegistry::Get(profile)->enabled_extensions().GetByID(
          extensionId);
  if (!extension) {
    return;
  }
  for (ArcBrowser* browser in BrowsersForProfile(profile)) {
    if (![SentToolbars() objectForKey:browser]) {
      continue;
    }
    id<ArcBrowserDelegate> delegate = browser.arc_delegate;
    if ([delegate respondsToSelector:@selector(browser:
                                         didUpdateExtensionToolbarAction:)]) {
      [delegate browser:browser
          didUpdateExtensionToolbarAction:[[ArcExtensionToolbarAction alloc]
                                              initArcWithExtension:extension
                                                           browser:browser]];
    }
  }
  // An action's state is part of the toolbar the app lists.
  [self arc_sendToolbarIfChanged];
}

#include "arc/gen/stubs/ArcBrowserContextExtensions.inc"

@end

@implementation ArcExtensionInfo

@synthesize permissions = _permissions;

- (instancetype)initArcWithExtension:(const Extension*)extension
                             profile:(Profile*)profile {
  if ((self = [super init])) {
    _name = base::SysUTF8ToNSString(extension->name());
    _id = base::SysUTF8ToNSString(extension->id());
    const std::string* description = extension->manifest()->FindStringPath(
        extensions::manifest_keys::kDescription);
    _description = description ? base::SysUTF8ToNSString(*description) : @"";
    _url = net::NSURLWithGURL(extension->url());
    NSMutableArray<NSString*>* permissions = [NSMutableArray array];
    const extensions::PermissionSet& active =
        extension->permissions_data()->active_permissions();
    for (const std::string& api : active.GetAPIsAsStrings()) {
      [permissions addObject:base::SysUTF8ToNSString(api)];
    }
    for (const URLPattern& pattern : active.explicit_hosts()) {
      [permissions addObject:base::SysUTF8ToNSString(pattern.GetAsString())];
    }
    _permissions = permissions;
    _icon = ExtensionIcon(extension);
    _enabled = profile && extensions::ExtensionRegistry::Get(profile)
                              ->enabled_extensions()
                              .Contains(extension->id());
    _hasAction = extensions::ActionInfo::GetExtensionActionInfo(extension) != nullptr;
    _version = base::SysUTF8ToNSString(extension->VersionString());
    _omniboxKeyword =
        base::SysUTF8ToNSString(extensions::OmniboxInfo::GetKeyword(extension));
    _fromWebstore = extension->from_webstore();
  }
  return self;
}

- (NSArray*)permissions {
  return _permissions ?: @[];
}

#include "arc/gen/stubs/ArcExtensionInfo.inc"

@end

@implementation ArcExtensionToolbarAction

- (instancetype)initArcWithExtension:(const Extension*)extension
                             browser:(ArcBrowser*)browser {
  if ((self = [super init])) {
    Profile* profile = browser.context.arc_profile;
    content::WebContents* web_contents = ActiveWebContents(browser);
    int tab_id = TabIdFor(web_contents);
    _id = base::SysUTF8ToNSString(extension->id());
    ExtensionAction* action =
        profile ? extensions::ExtensionActionManager::Get(profile)
                      ->GetExtensionAction(*extension)
                : nullptr;
    std::u16string name = base::UTF8ToUTF16(extension->name());
    std::u16string title =
        action ? base::UTF8ToUTF16(action->GetTitle(tab_id)) : std::u16string();
    std::u16string label = title.empty() ? name : title;
    if (web_contents && profile) {
      // Same composition as Chrome's toolbar button accessible name, which is
      // what the observed tooltip shows (runtime-observations.md 7.5).
      auto interaction =
          extensions::SitePermissionsHelper(profile).GetSiteInteraction(
              *extension, web_contents);
      int message_id = -1;
      switch (interaction) {
        case extensions::SitePermissionsHelper::SiteInteraction::kNone:
          break;
        case extensions::SitePermissionsHelper::SiteInteraction::kWithheld:
        case extensions::SitePermissionsHelper::SiteInteraction::kActiveTab:
          message_id = IDS_EXTENSIONS_WANTS_ACCESS_TO_SITE;
          break;
        case extensions::SitePermissionsHelper::SiteInteraction::kGranted:
          message_id = IDS_EXTENSIONS_HAS_ACCESS_TO_SITE;
          break;
      }
      if (message_id != -1) {
        label = base::StrCat({label, u"\n", l10n_util::GetStringUTF16(message_id)});
      }
    }
    _accessibleName = base::SysUTF16ToNSString(label);
    _tooltipText = _accessibleName;
    gfx::Image icon;
    if (action) {
      icon = action->GetExplicitlySetIcon(tab_id);
      if (icon.IsEmpty()) {
        icon = action->GetDeclarativeIcon(tab_id);
      }
      if (icon.IsEmpty()) {
        icon = action->GetDefaultIconImage();
      }
    }
    _icon = icon.IsEmpty() ? ExtensionIcon(extension) : icon.ToNSImage();
    _enabled = action ? action->GetIsVisible(tab_id) : NO;
    ToolbarActionsModel* model = profile ? ToolbarActionsModel::Get(profile) : nullptr;
    if (model) {
      const std::vector<std::string>& pinned = model->pinned_action_ids();
      auto it = std::find(pinned.begin(), pinned.end(), extension->id());
      if (it != pinned.end()) {
        _pinnedPosition = @(static_cast<NSInteger>(it - pinned.begin()));
      }
    }
  }
  return self;
}

#include "arc/gen/stubs/ArcExtensionToolbarAction.inc"

@end

@implementation ArcExtensionCommand

- (instancetype)initArcWithExtensionId:(NSString*)extensionId
                               command:(const ui::Command&)command {
  if ((self = [super init])) {
    _extensionId = [extensionId copy];
    _commandName = base::SysUTF8ToNSString(command.command_name());
    _commandDescription = base::SysUTF16ToNSString(command.description());
    _shortcut = command.accelerator().key_code() == ui::VKEY_UNKNOWN
                    ? @""
                    : base::SysUTF16ToNSString(
                          command.accelerator().GetShortcutText());
    _isGlobal = command.global();
  }
  return self;
}

#include "arc/gen/stubs/ArcExtensionCommand.inc"

@end

@implementation ArcExtensionRuntimeError

@synthesize stackTrace = _stackTrace;

- (instancetype)initArcWithError:(const extensions::ExtensionError*)error {
  if ((self = [super init])) {
    _extensionID = base::SysUTF8ToNSString(error->extension_id());
    _message = base::SysUTF16ToNSString(error->message());
    _source = base::SysUTF16ToNSString(error->source());
    _fromIncognito = error->from_incognito();
    _severity = error->level();
    NSMutableArray<ArcExtensionRuntimeErrorStackFrame*>* frames =
        [NSMutableArray array];
    if (error->type() == extensions::ExtensionError::Type::kRuntimeError) {
      const auto* runtime_error =
          static_cast<const extensions::RuntimeError*>(error);
      _contextURL = net::NSURLWithGURL(runtime_error->context_url());
      for (const extensions::StackFrame& frame : runtime_error->stack_trace()) {
        [frames addObject:[[ArcExtensionRuntimeErrorStackFrame alloc]
                              initArcWithFrame:frame]];
      }
    }
    _stackTrace = frames;
  }
  return self;
}

- (NSArray*)stackTrace {
  return _stackTrace ?: @[];
}

#include "arc/gen/stubs/ArcExtensionRuntimeError.inc"

@end

@implementation ArcExtensionRuntimeErrorStackFrame

- (instancetype)initArcWithFrame:(const extensions::StackFrame&)frame {
  if ((self = [super init])) {
    _lineNumber = frame.line_number;
    _columnNumber = frame.column_number;
    _source = base::SysUTF16ToNSString(frame.source);
    _function = base::SysUTF16ToNSString(frame.function);
  }
  return self;
}

#include "arc/gen/stubs/ArcExtensionRuntimeErrorStackFrame.inc"

@end

@class EngineExtensionPopup;

namespace {

class PopupObserver : public content::WebContentsObserver {
 public:
  PopupObserver(content::WebContents* contents, EngineExtensionPopup* popup)
      : content::WebContentsObserver(contents), popup_(popup) {
    // The app sizes and places its popup window from the reported size, so
    // the page has to lay out before, and whatever, its window's on-screen
    // state; a non-hidden capture keeps the renderer producing frames.
    keep_rendering_ = contents->IncrementCapturerCount(
        gfx::Size(), /*stay_hidden=*/false, /*stay_awake=*/false,
        /*is_activity=*/false);
    EnableAutoResize();
  }

  // Chrome's ExtensionPopup sizes itself to the page's preferred size within
  // these bounds; the app resizes its popup window on each reported size
  // (runtime-observations.md 10.19).
  void EnableAutoResize() {
    if (content::RenderWidgetHostView* view =
            web_contents()->GetRenderWidgetHostView()) {
      view->EnableAutoResize(extensions::kExtensionPopupMinSize,
                             extensions::kExtensionPopupMaxSize);
    }
  }

  void RenderViewReady() override { EnableAutoResize(); }
  void RenderFrameHostChanged(content::RenderFrameHost* old_host,
                              content::RenderFrameHost* new_host) override {
    if (new_host && new_host->IsInPrimaryMainFrame()) {
      EnableAutoResize();
    }
  }
  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame() && handle->HasCommitted()) {
      EnableAutoResize();
    }
  }
  void WebContentsDestroyed() override;

 private:
  base::ScopedClosureRunner keep_rendering_;
  __weak EngineExtensionPopup* popup_;
};

}  // namespace

@interface EngineExtensionPopup : NSObject {
 @public
  std::unique_ptr<PopupObserver> observer;
}
@property(nonatomic, strong) ArcWebContents* webContents;
@property(nonatomic, copy) NSString* extensionId;
@property(nonatomic, weak) ArcBrowser* browser;
@property(nonatomic) CGSize lastReportedSize;
- (void)didClose;
- (void)didAutoResize:(CGSize)size;
- (void)observeHostWindow;
@end

namespace {

NSMapTable<ArcBrowser*, EngineExtensionPopup*>* Popups() {
  static NSMapTable<ArcBrowser*, EngineExtensionPopup*>* popups =
      [NSMapTable weakToStrongObjectsMapTable];
  return popups;
}

void PopupObserver::WebContentsDestroyed() {
  keep_rendering_.RunAndReset();
  EngineExtensionPopup* popup = popup_;
  ArcPostToMain(^{
    [popup didClose];
  });
}

}  // namespace

@implementation EngineExtensionPopup

@synthesize webContents = _webContents;
@synthesize extensionId = _extensionId;
@synthesize browser = _browser;
@synthesize lastReportedSize = _lastReportedSize;

- (void)didAutoResize:(CGSize)size {
  if (CGSizeEqualToSize(size, _lastReportedSize)) {
    return;
  }
  _lastReportedSize = size;
  ArcBrowser* browser = _browser;
  id<ArcBrowserDelegate> delegate = browser.arc_delegate;
  if (!arc::IsShuttingDown() &&
      [delegate respondsToSelector:@selector(browser:
                                       didResizeExtensionPopup:size:)]) {
    [delegate browser:browser didResizeExtensionPopup:_extensionId size:size];
  }
}

// The app closes the popup's window itself for Cmd-W (closeCurrentItem:);
// the engine then reports the close (runtime-observations.md 18.2).
// TODO(arc-alive): spec-questions.md Q142 (which engine call, if any, the app
// makes when it closes the popup).
- (void)observeHostWindow {
  [NSNotificationCenter.defaultCenter
      addObserver:self
         selector:@selector(windowWillClose:)
             name:NSWindowWillCloseNotification
           object:nil];
}

- (void)windowWillClose:(NSNotification*)notification {
  ArcWebContents* contents = _webContents;
  NSWindow* window = contents.nativeView.window;
  if (!window || notification.object != window) {
    return;
  }
  [NSNotificationCenter.defaultCenter removeObserver:self];
  ArcPostToMain(^{
    [contents close];
  });
}

- (void)didClose {
  [NSNotificationCenter.defaultCenter removeObserver:self];
  ArcBrowser* browser = _browser;
  if ([Popups() objectForKey:browser] == self) {
    [Popups() removeObjectForKey:browser];
  }
  observer.reset();
  _webContents = nil;
  id<ArcBrowserDelegate> delegate = browser.arc_delegate;
  if (!arc::IsShuttingDown() &&
      [delegate respondsToSelector:@selector(browser:didCloseExtensionPopup:)]) {
    [delegate browser:browser didCloseExtensionPopup:_extensionId];
  }
}

@end

@interface EngineExtensionMenuTarget : NSObject
- (NSMenuItem*)addItemTo:(NSMenu*)menu
                   title:(NSString*)title
                  action:(dispatch_block_t)action;
@end

@implementation EngineExtensionMenuTarget {
  NSMutableArray<dispatch_block_t>* _actions;
}

- (NSMenuItem*)addItemTo:(NSMenu*)menu
                   title:(NSString*)title
                  action:(dispatch_block_t)action {
  if (!_actions) {
    _actions = [NSMutableArray array];
  }
  NSMenuItem* item = [menu addItemWithTitle:title
                                     action:action ? @selector(run:) : nil
                              keyEquivalent:@""];
  if (action) {
    item.target = self;
    item.tag = static_cast<NSInteger>(_actions.count);
    [_actions addObject:[action copy]];
  } else {
    item.enabled = NO;
  }
  return item;
}

- (void)run:(NSMenuItem*)item {
  if (item.tag < 0 || item.tag >= static_cast<NSInteger>(_actions.count) ||
      arc::IsShuttingDown()) {
    return;
  }
  dispatch_block_t action = _actions[static_cast<NSUInteger>(item.tag)];
  // Runs after the menu's tracking loop has ended.
  ArcPostToMain(action);
}

@end

namespace {

void OpenInNewTab(ArcBrowser* browser, const GURL& url) {
  content::WebContents* source = ActiveWebContents(browser);
  if (!source || !url.is_valid()) {
    return;
  }
  source->OpenURL(content::OpenURLParams(url, content::Referrer(),
                                         WindowOpenDisposition::kNewForegroundTab,
                                         ui::PAGE_TRANSITION_LINK,
                                         /*is_renderer_initiated=*/false),
                  {});
}

void ConfirmAndUninstall(Profile* profile, const std::string& extension_id) {
  const Extension* extension =
      extensions::ExtensionRegistry::Get(profile)->GetInstalledExtension(
          extension_id);
  if (!extension) {
    return;
  }
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = l10n_util::GetNSStringF(
      IDS_EXTENSION_PROMPT_UNINSTALL_TITLE, base::UTF8ToUTF16(extension->name()));
  alert.icon = ExtensionIcon(extension);
  [alert addButtonWithTitle:l10n_util::GetNSString(
                                IDS_EXTENSION_PROMPT_UNINSTALL_BUTTON)];
  [alert addButtonWithTitle:l10n_util::GetNSString(IDS_CANCEL)];
  NSModalResponse response;
  {
    base::CurrentThread::ScopedAllowApplicationTasksInNativeNestedLoop allow;
    response = [alert runModal];
  }
  if (response != NSAlertFirstButtonReturn || arc::IsShuttingDown()) {
    return;
  }
  extensions::ExtensionRegistrar::Get(profile)->UninstallExtension(
      extension_id, extensions::UNINSTALL_REASON_USER_INITIATED, nullptr);
}

void AddPageAccessItems(NSMenu* menu,
                        EngineExtensionMenuTarget* target,
                        Profile* profile,
                        const Extension* extension,
                        content::WebContents* web_contents) {
  using UserSiteAccess = extensions::PermissionsManager::UserSiteAccess;
  auto* permissions = extensions::PermissionsManager::Get(profile);
  const GURL& url = web_contents->GetLastCommittedURL();
  if (!permissions->CanAffectExtension(*extension) &&
      !permissions->HasActiveTabAndCanAccess(*extension, url)) {
    return;
  }
  if (!permissions->CanUserSelectSiteAccess(*extension, url,
                                            UserSiteAccess::kOnClick)) {
    [target addItemTo:menu
                title:l10n_util::GetNSString(
                          IDS_EXTENSIONS_CONTEXT_MENU_CANT_ACCESS_PAGE)
               action:nil];
    [menu addItem:[NSMenuItem separatorItem]];
    return;
  }
  NSMenu* submenu = [[NSMenu alloc] init];
  UserSiteAccess current = permissions->GetUserSiteAccess(*extension, url);
  std::u16string site = base::UTF8ToUTF16(url_formatter::StripWWW(std::string(url.host())));
  struct Choice {
    UserSiteAccess access;
    NSString* title;
  } choices[] = {
      {UserSiteAccess::kOnClick,
       l10n_util::GetNSString(
           IDS_EXTENSIONS_CONTEXT_MENU_PAGE_ACCESS_RUN_ON_CLICK)},
      {UserSiteAccess::kOnSite,
       l10n_util::GetNSStringF(
           IDS_EXTENSIONS_CONTEXT_MENU_PAGE_ACCESS_RUN_ON_SITE, site)},
      {UserSiteAccess::kOnAllSites,
       l10n_util::GetNSString(
           IDS_EXTENSIONS_CONTEXT_MENU_PAGE_ACCESS_RUN_ON_ALL_SITES)},
  };
  std::string extension_id = extension->id();
  base::WeakPtr<content::WebContents> weak_contents =
      web_contents->GetWeakPtr();
  url::Origin origin = web_contents->GetPrimaryMainFrame()->GetLastCommittedOrigin();
  for (const Choice& choice : choices) {
    bool selectable =
        permissions->CanUserSelectSiteAccess(*extension, url, choice.access);
    UserSiteAccess access = choice.access;
    dispatch_block_t action = nil;
    if (selectable) {
      action = ^{
        content::WebContents* contents = weak_contents.get();
        const Extension* live =
            contents ? extensions::ExtensionRegistry::Get(profile)
                           ->enabled_extensions()
                           .GetByID(extension_id)
                     : nullptr;
        if (live) {
          extensions::SitePermissionsHelper(profile).UpdateSiteAccess(
              *live, contents, access, origin);
        }
      };
    }
    NSMenuItem* item = [target addItemTo:submenu
                                   title:choice.title
                                  action:action];
    item.state = access == current ? NSControlStateValueOn
                                   : NSControlStateValueOff;
  }
  NSMenuItem* parent = [menu
      addItemWithTitle:l10n_util::GetNSString(
                           IDS_EXTENSIONS_CONTEXT_MENU_PAGE_ACCESS)
                action:nil
         keyEquivalent:@""];
  parent.submenu = submenu;
  [menu addItem:[NSMenuItem separatorItem]];
}

// The extension's chrome.contextMenus items for its action, as Chrome's
// ExtensionContextMenuModel appends them (runtime-observations.md 11.6).
class ActionMenuItems : public ui::SimpleMenuModel::Delegate {
 public:
  ActionMenuItems(Profile* profile,
                  const Extension* extension,
                  content::WebContents* web_contents)
      : model_(this), web_contents_(web_contents ? web_contents->GetWeakPtr()
                                                 : nullptr) {
    extensions::ExtensionAction* action =
        extensions::ExtensionActionManager::Get(profile)->GetExtensionAction(
            *extension);
    std::optional<extensions::ActionInfo::Type> type;
    if (action) {
      type = action->action_type();
    }
    matcher_ = std::make_unique<extensions::ContextMenuMatcher>(
        profile, this, &model_,
        base::BindRepeating(&ActionMenuItems::Matches, type));
    extensions::MenuManager* manager = extensions::MenuManager::Get(profile);
    if (manager &&
        manager->MenuItems(extensions::MenuItem::ExtensionKey(extension->id()))) {
      int index = 0;
      matcher_->AppendExtensionItems(
          extensions::MenuItem::ExtensionKey(extension->id()), std::u16string(),
          &index, /*is_action_menu=*/true);
    }
  }

  ui::SimpleMenuModel* model() { return &model_; }

  bool IsCommandIdChecked(int command_id) const override {
    return matcher_->IsCommandIdChecked(command_id);
  }
  bool IsCommandIdEnabled(int command_id) const override {
    return matcher_->IsCommandIdEnabled(command_id);
  }
  bool IsCommandIdVisible(int command_id) const override {
    return matcher_->IsCommandIdVisible(command_id);
  }
  void ExecuteCommand(int command_id, int event_flags) override {
    matcher_->ExecuteCommand(command_id, web_contents_.get(), nullptr,
                             content::ContextMenuParams());
  }

 private:
  static bool Matches(std::optional<extensions::ActionInfo::Type> type,
                      const extensions::MenuItem* item) {
    if (!type) {
      return false;
    }
    const extensions::MenuItem::ContextList& contexts = item->contexts();
    using Type = extensions::ActionInfo::Type;
    return contexts.Contains(extensions::MenuItem::ALL) ||
           (contexts.Contains(extensions::MenuItem::PAGE_ACTION) &&
            *type == Type::kPage) ||
           (contexts.Contains(extensions::MenuItem::BROWSER_ACTION) &&
            *type == Type::kBrowser) ||
           (contexts.Contains(extensions::MenuItem::ACTION) &&
            *type == Type::kAction);
  }

  ui::SimpleMenuModel model_;
  std::unique_ptr<extensions::ContextMenuMatcher> matcher_;
  base::WeakPtr<content::WebContents> web_contents_;
};

}  // namespace

@interface EngineActionMenuItemsHolder : NSObject
@end

@implementation EngineActionMenuItemsHolder {
 @public
  std::unique_ptr<ActionMenuItems> _items;
}
@end

namespace {

void AppendMenuModel(NSMenu* menu,
                     EngineExtensionMenuTarget* target,
                     ui::MenuModel* model,
                     ActionMenuItems* items) {
  for (size_t i = 0; i < model->GetItemCount(); ++i) {
    if (!model->IsVisibleAt(i)) {
      continue;
    }
    NSString* title = base::SysUTF16ToNSString(model->GetLabelAt(i));
    switch (model->GetTypeAt(i)) {
      case ui::MenuModel::TYPE_SEPARATOR:
        [menu addItem:[NSMenuItem separatorItem]];
        break;
      case ui::MenuModel::TYPE_SUBMENU: {
        NSMenuItem* item = [menu addItemWithTitle:title
                                           action:nil
                                    keyEquivalent:@""];
        NSMenu* submenu = [[NSMenu alloc] initWithTitle:title];
        submenu.autoenablesItems = NO;
        AppendMenuModel(submenu, target, model->GetSubmenuModelAt(i), items);
        item.submenu = submenu;
        break;
      }
      default: {
        int command_id = model->GetCommandIdAt(i);
        dispatch_block_t action = nil;
        if (model->IsEnabledAt(i)) {
          action = ^{
            items->ExecuteCommand(command_id, 0);
          };
        }
        NSMenuItem* item = [target addItemTo:menu title:title action:action];
        item.state = model->IsItemCheckedAt(i) ? NSControlStateValueOn
                                               : NSControlStateValueOff;
        break;
      }
    }
  }
}

NSMenu* BuildExtensionContextMenu(ArcBrowser* browser,
                                  Profile* profile,
                                  const Extension* extension) {
  NSMenu* menu = [[NSMenu alloc] init];
  menu.autoenablesItems = NO;
  EngineExtensionMenuTarget* target = [[EngineExtensionMenuTarget alloc] init];
  // NSMenuItem holds its target weakly.
  objc_setAssociatedObject(menu, @selector(run:), target,
                           OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  __weak ArcBrowser* weakBrowser = browser;
  std::string extension_id = extension->id();
  bool is_component =
      extensions::Manifest::IsComponentLocation(extension->location());

  GURL homepage = extensions::ManifestURL::GetHomepageURL(extension);
  dispatch_block_t open_homepage = nil;
  if (homepage.is_valid() && !is_component) {
    open_homepage = ^{
      OpenInNewTab(weakBrowser, homepage);
    };
  }
  [target addItemTo:menu
              title:base::SysUTF8ToNSString(extension->name())
             action:open_homepage];
  EngineActionMenuItemsHolder* holder = [[EngineActionMenuItemsHolder alloc] init];
  holder->_items = std::make_unique<ActionMenuItems>(
      profile, extension, ActiveWebContents(browser));
  objc_setAssociatedObject(menu, @selector(addItemTo:title:action:), holder,
                           OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  if (holder->_items->model()->GetItemCount()) {
    [menu addItem:[NSMenuItem separatorItem]];
    AppendMenuModel(menu, target, holder->_items->model(),
                    holder->_items.get());
  }
  [menu addItem:[NSMenuItem separatorItem]];

  if (content::WebContents* web_contents = ActiveWebContents(browser)) {
    AddPageAccessItems(menu, target, profile, extension, web_contents);
  }

  if (extensions::OptionsPageInfo::HasOptionsPage(extension)) {
    GURL options = extensions::OptionsPageInfo::GetOptionsPage(extension);
    [target addItemTo:menu
                title:l10n_util::GetNSString(IDS_EXTENSIONS_OPTIONS_MENU_ITEM)
               action:^{
                 OpenInNewTab(weakBrowser, options);
               }];
  }

  if (!is_component) {
    bool removable = extensions::ExtensionSystem::Get(profile)
                         ->management_policy()
                         ->UserMayModifySettings(extension, nullptr);
    NSString* remove = [l10n_util::GetNSString(
        IDS_EXTENSION_PROMPT_UNINSTALL_BUTTON) stringByAppendingString:@"\u2026"];
    dispatch_block_t uninstall = nil;
    if (removable) {
      uninstall = ^{
        ConfirmAndUninstall(profile, extension_id);
      };
    }
    [target addItemTo:menu
                title:removable ? remove
                                : l10n_util::GetNSString(
                                      IDS_EXTENSIONS_INSTALLED_BY_ADMIN)
               action:uninstall];
  }

  if (ToolbarActionsModel* model = ToolbarActionsModel::Get(profile);
      model && model->HasAction(extension_id)) {
    bool pinned = model->IsActionPinned(extension_id);
    [target addItemTo:menu
                title:l10n_util::GetNSString(
                          pinned ? IDS_EXTENSIONS_UNPIN_FROM_TOOLBAR
                                 : IDS_EXTENSIONS_PIN_TO_TOOLBAR)
               action:^{
                 if (ArcBrowser* strong = weakBrowser) {
                   arc::BrowserPinExtension(strong,
                                       base::SysUTF8ToNSString(extension_id),
                                       !pinned);
                 }
               }];
  }

  if (!is_component) {
    [menu addItem:[NSMenuItem separatorItem]];
    GURL manage(base::StrCat({"chrome://extensions/?id=", extension_id}));
    [target addItemTo:menu
                title:l10n_util::GetNSString(IDS_MANAGE_EXTENSION)
               action:^{
                 OpenInNewTab(weakBrowser, manage);
               }];
    GURL permissions(base::StrCat(
        {"chrome://settings/content/siteDetails?site=",
         base::EscapeQueryParamValue(extension->url().spec(), true)}));
    [target addItemTo:menu
                title:l10n_util::GetNSString(IDS_VIEW_WEB_PERMISSIONS)
               action:^{
                 OpenInNewTab(weakBrowser, permissions);
               }];
  }
  return menu;
}

}  // namespace

namespace arc {

NSArray<ArcExtensionToolbarAction*>* ToolbarActionsForBrowser(ArcBrowser* browser) {
  Profile* profile = browser.context.arc_profile;
  ToolbarActionsModel* model = profile ? ToolbarActionsModel::Get(profile) : nullptr;
  NSMutableArray<ArcExtensionToolbarAction*>* result = [NSMutableArray array];
  if (!model) {
    return result;
  }
  const extensions::ExtensionSet& enabled =
      extensions::ExtensionRegistry::Get(profile)->enabled_extensions();
  std::vector<std::string> ordered = model->pinned_action_ids();
  for (const auto& action_id : model->action_ids()) {
    if (std::find(ordered.begin(), ordered.end(), action_id) == ordered.end()) {
      ordered.push_back(action_id);
    }
  }
  for (const std::string& action_id : ordered) {
    if (const Extension* extension = enabled.GetByID(action_id)) {
      [result addObject:[[ArcExtensionToolbarAction alloc]
                            initArcWithExtension:extension
                                         browser:browser]];
    }
  }
  return result;
}

void BrowserExecuteExtensionAction(ArcBrowser* browser, id extensionId) {
  Profile* profile = browser.context.arc_profile;
  std::string extension_id = ExtensionIdFrom(extensionId);
  if (!profile || extension_id.empty()) {
    return;
  }
  const Extension* extension =
      extensions::ExtensionRegistry::Get(profile)->enabled_extensions().GetByID(
          extension_id);
  ExtensionAction* action =
      extension ? extensions::ExtensionActionManager::Get(profile)
                      ->GetExtensionAction(*extension)
                : nullptr;
  if (!action) {
    return;
  }
  EngineExtensionPopup* open = [Popups() objectForKey:browser];
  if (open) {
    BOOL same = [open.extensionId isEqualToString:base::SysUTF8ToNSString(extension_id)];
    [open.webContents close];
    if (same) {
      return;
    }
  }
  content::WebContents* web_contents = ActiveWebContents(browser);
  ExtensionAction::ShowAction show = ExtensionAction::ShowAction::kNone;
  if (extensions::ExtensionActionRunner* runner =
          web_contents
              ? extensions::ExtensionActionRunner::GetForWebContents(web_contents)
              : nullptr) {
    show = runner->RunAction(extension, /*grant_tab_permissions=*/true);
  } else {
    int tab_id = TabIdFor(web_contents);
    if (action->HasPopup(tab_id)) {
      show = ExtensionAction::ShowAction::kShowPopup;
    } else if (web_contents) {
      extensions::ExtensionActionDispatcher::Get(profile)
          ->DispatchExtensionActionClicked(*action, web_contents, extension);
    }
  }
  if (show != ExtensionAction::ShowAction::kShowPopup) {
    return;
  }
  GURL popup_url = action->GetPopupUrl(TabIdFor(web_contents));
  ArcWebContents* popup_contents =
      [browser.context arc_createNonTabWebContentsForBrowser:browser];
  content::WebContents* popup_web_contents = popup_contents.arc_webContents;
  if (!popup_web_contents) {
    return;
  }
  EngineExtensionPopup* popup = [[EngineExtensionPopup alloc] init];
  popup.webContents = popup_contents;
  popup.extensionId = base::SysUTF8ToNSString(extension_id);
  popup.browser = browser;
  popup->observer = std::make_unique<PopupObserver>(popup_web_contents, popup);
  [popup observeHostWindow];
  [Popups() setObject:popup forKey:browser];
  [popup_contents.navigationController load:net::NSURLWithGURL(popup_url)
                            initiatorOrigin:nil];
  id<ArcBrowserDelegate> delegate = browser.arc_delegate;
  if (!arc::IsShuttingDown() &&
      [delegate respondsToSelector:@selector(browser:
                                       didOpenExtensionPopup:webContents:)]) {
    [delegate browser:browser
        didOpenExtensionPopup:popup.extensionId
                  webContents:popup_contents];
  }
}

void BrowserPinExtension(ArcBrowser* browser, id extensionId, BOOL pinned) {
  Profile* profile = browser.context.arc_profile;
  ToolbarActionsModel* model = profile ? ToolbarActionsModel::Get(profile) : nullptr;
  std::string extension_id = ExtensionIdFrom(extensionId);
  if (model && !extension_id.empty() && model->HasAction(extension_id) &&
      model->IsActionPinned(extension_id) != static_cast<bool>(pinned)) {
    model->SetActionVisibility(extension_id, pinned);
  }
}

void BrowserMoveExtension(ArcBrowser* browser,
                          id extensionId,
                          NSUInteger targetIndex) {
  Profile* profile = browser.context.arc_profile;
  ToolbarActionsModel* model = profile ? ToolbarActionsModel::Get(profile) : nullptr;
  std::string extension_id = ExtensionIdFrom(extensionId);
  if (!model || extension_id.empty() || !model->IsActionPinned(extension_id)) {
    return;
  }
  size_t count = model->pinned_action_ids().size();
  model->MovePinnedAction(extension_id,
                          std::min(static_cast<size_t>(targetIndex), count - 1));
}

bool ExtensionPopupDidAutoResize(content::WebContents* contents,
                                 const gfx::Size& size) {
  for (EngineExtensionPopup* popup in Popups().objectEnumerator) {
    if (popup.webContents.arc_webContents != contents) {
      continue;
    }
    gfx::Size clamped = size;
    clamped.SetToMax(extensions::kExtensionPopupMinSize);
    clamped.SetToMin(extensions::kExtensionPopupMaxSize);
    [popup didAutoResize:CGSizeMake(clamped.width(), clamped.height())];
    return true;
  }
  return false;
}

bool ExtensionPopupHandleKeyboardEvent(
    content::WebContents* contents,
    const input::NativeWebKeyboardEvent& event) {
  if (event.GetType() != blink::WebInputEvent::Type::kRawKeyDown ||
      event.windows_key_code != ui::VKEY_ESCAPE) {
    return false;
  }
  for (EngineExtensionPopup* popup in Popups().objectEnumerator) {
    if (popup.webContents.arc_webContents == contents) {
      ArcWebContents* popupContents = popup.webContents;
      ArcPostToMain(^{
        [popupContents close];
      });
      return true;
    }
  }
  return false;
}

// runtime-observations.md 10.19 and 11.6: the engine shows the menu itself,
// at the pointer, and nothing is reported back. The items follow Chrome's
// ExtensionContextMenuModel, which needs a Chrome Browser and so is not used
// directly. TODO(arc-alive): spec-questions.md Q90 (side panel toggle and
// Inspect popup are not offered).
void BrowserShowExtensionContextMenu(ArcBrowser* browser, id extensionId) {
  Profile* profile = browser.context.arc_profile;
  std::string extension_id = ExtensionIdFrom(extensionId);
  if (!profile || extension_id.empty() || arc::IsShuttingDown()) {
    return;
  }
  const Extension* extension =
      extensions::ExtensionRegistry::Get(profile)->enabled_extensions().GetByID(
          extension_id);
  if (!extension) {
    return;
  }
  NSMenu* menu = BuildExtensionContextMenu(browser, profile, extension);
  base::CurrentThread::ScopedAllowApplicationTasksInNativeNestedLoop allow;
  [menu popUpMenuPositioningItem:nil
                      atLocation:[NSEvent mouseLocation]
                          inView:nil];
}

void BrowserTriggerExtensionOmniboxInput(ArcBrowser* browser,
                                         id extensionId,
                                         id inputText,
                                         NSInteger disposition) {
  std::string extension_id = ExtensionIdFrom(extensionId);
  NSString* text = StringFromValue(inputText);
  content::WebContents* web_contents = ActiveWebContents(browser);
  if (extension_id.empty() || !text || !web_contents) {
    return;
  }
  // Arc's disposition numbering (runtime-observations.md 10.5).
  if (disposition == kArcDispositionIgnore) {
    return;
  }
  WindowOpenDisposition open_disposition =
      ChromiumDispositionFromArc(ClampArcDisposition(disposition));
  extensions::ExtensionOmniboxEventRouter::OnInputEntered(
      web_contents, extension_id, base::SysNSStringToUTF8(text),
      open_disposition);
}

}  // namespace arc

namespace arc {

void SetExtensionWindowForTab(content::WebContents* contents,
                              ArcBrowser* browser) {
  auto* helper =
      contents ? sessions::SessionTabHelper::FromWebContents(contents) : nullptr;
  if (!helper || !browser.sessionId) {
    return;
  }
  SessionID window = SessionID::FromSerializedValue(
      static_cast<SessionID::id_type>(browser.sessionId.identifier));
  if (window.is_valid() &&
      sessions::SessionTabHelper::IdForWindowContainingTab(contents) != window) {
    helper->SetWindowID(window);
  }
  ExtensionWindowsTabAdded(browser,
                           [ArcWebContents arc_wrapperForWebContents:contents]);
}

// chromium-patches/0077.
using TabsCreateHook =
    std::optional<base::expected<content::WebContents*, std::string>> (*)(
        content::BrowserContext* context,
        const GURL& url,
        bool active,
        std::optional<int> window_id,
        content::WebContents* opener);
void SetTabsCreateHook(TabsCreateHook hook);

}  // namespace arc

namespace {

// The opener's browser, else the profile's browser whose window is key, main
// or visible, in that order, normal browsers first among equals. Stock put a
// service worker's tab into the just-opened Little Arc browser
// (runtime-observations.md 12.5), so every browser type takes part.
ArcBrowser* BrowserForNewExtensionTab(Profile* profile,
                                      content::WebContents* opener) {
  if (opener) {
    ArcBrowser* owner =
        [ArcWebContents arc_wrapperForWebContents:opener].arc_browser;
    if (owner && owner.context.arc_profile == profile) {
      return owner;
    }
  }
  ArcBrowser* best = nil;
  int best_rank = -1;
  for (ArcBrowser* browser in [ArcBrowserApplication arc_current]
           .arc_openBrowsers) {
    if (browser.context.arc_profile != profile) {
      continue;
    }
    NSWindow* window = browser.arc_window;
    int rank = (window.isKeyWindow ? 6
                : window.isMainWindow ? 4
                : window.isVisible ? 2
                                   : 0) +
               (browser.type == 0 ? 1 : 0);
    if (rank > best_rank) {
      best = browser;
      best_rank = rank;
    }
  }
  return best;
}

content::WebContents* OpenTabInBrowser(ArcBrowser* browser,
                                       const GURL& url,
                                       bool active) {
  ArcWebContents* contents =
      [browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  if (!contents.arc_webContents) {
    return nullptr;
  }
  arc::SetExtensionWindowForTab(contents.arc_webContents, browser);
  [contents.navigationController load:net::NSURLWithGURL(url)
                      initiatorOrigin:nil];
  id<ArcBrowserDelegate> delegate = browser.arc_delegate;
  if ([delegate respondsToSelector:@selector(browser:
                                       extensionGroupIdForTabWithSessionId:)]) {
    [delegate browser:browser
        extensionGroupIdForTabWithSessionId:contents.sessionId.identifier];
  }
  if ([delegate respondsToSelector:@selector(browser:
                                       didCreateNewWebContents:isActive:)]) {
    [delegate browser:browser didCreateNewWebContents:contents isActive:active];
  }
  return contents.arc_webContents;
}

ArcBrowser* BrowserWithWindowId(Profile* profile, int window_id) {
  for (ArcBrowser* browser in [ArcBrowserApplication arc_current]
           .arc_openBrowsers) {
    if (browser.context.arc_profile == profile &&
        browser.sessionId.identifier == window_id) {
      return browser;
    }
  }
  return nil;
}

std::optional<base::expected<content::WebContents*, std::string>>
CreateExtensionTab(content::BrowserContext* context,
                   const GURL& url,
                   bool active,
                   std::optional<int> window_id,
                   content::WebContents* opener) {
  Profile* profile = Profile::FromBrowserContext(context);
  ArcBrowser* browser = window_id
                            ? BrowserWithWindowId(profile, *window_id)
                            : BrowserForNewExtensionTab(profile, opener);
  if (arc::IsShuttingDown()) {
    return base::unexpected(std::string("No current window"));
  }
  if (!browser) {
    return base::unexpected(
        window_id ? base::StrCat({"No window with id: ",
                                  base::NumberToString(*window_id), "."})
                  : std::string("No current window"));
  }
  content::WebContents* contents = OpenTabInBrowser(browser, url, active);
  if (!contents) {
    return base::unexpected(std::string("No current window"));
  }
  return contents;
}

}  // namespace

namespace arc {

content::WebContents* OpenTabInAppWindow(Profile* profile,
                                         const GURL& url,
                                         bool active,
                                         content::WebContents* opener) {
  if (arc::IsShuttingDown()) {
    return nullptr;
  }
  ArcBrowser* browser = BrowserForNewExtensionTab(profile, opener);
  return browser ? OpenTabInBrowser(browser, url, active) : nullptr;
}

}  // namespace arc

@interface EngineTabsCreateHookInstaller : NSObject
@end

@implementation EngineTabsCreateHookInstaller

+ (void)load {
  arc::SetTabsCreateHook(&CreateExtensionTab);
}

@end
