#import "arc/core/arc_extensions.h"

#include <memory>
#include <string>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/files/file_path.h"
#include "base/memory/raw_ptr.h"
#include "base/one_shot_event.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_observation.h"
#include "base/strings/strcat.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/values.h"
#include "chrome/browser/extensions/api/omnibox/omnibox_api.h"
#include "chrome/browser/extensions/commands/command_service.h"
#include "chrome/browser/extensions/error_console/error_console.h"
#include "chrome/browser/extensions/extension_action_dispatcher.h"
#include "chrome/browser/extensions/extension_action_runner.h"
#include "chrome/browser/extensions/extension_util.h"
#include "chrome/browser/extensions/webstore_install_with_prompt.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_observer.h"
#include "chrome/browser/ui/toolbar/toolbar_actions_model.h"
#include "chrome/common/extensions/api/omnibox/omnibox_handler.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "chrome/grit/generated_resources.h"
#include "components/sessions/content/session_tab_helper.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/common/isolated_world_ids.h"
#include "extensions/browser/disable_reason.h"
#include "extensions/browser/event_router.h"
#include "extensions/browser/extension_action.h"
#include "extensions/browser/extension_action_manager.h"
#include "extensions/browser/extension_error.h"
#include "extensions/browser/extension_host.h"
#include "extensions/browser/extension_registrar.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_registry_observer.h"
#include "extensions/browser/extension_system.h"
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

// TODO(arc-alive): spec-questions.md Q42 (ArcExtensionInstallResult values are
// taken to be Chromium's webstore_install::Result: 0 success, 1 other error,
// 8 invalid manifest, 10 user cancelled, ...).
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

  void OnSystemReady() { [Owner() arc_extensionSystemReady]; }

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
  // announces the toolbar (runtime-observations.md 7.3, 7.6).
  __weak ArcBrowserContextExtensions* weakSelf = self;
  ArcPostToMain(^{
    [weakSelf arc_announceToolbar];
  });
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
  // Chromium keeps unpacked extensions disabled outside developer mode; the
  // app's own "load unpacked" request is taken as turning it on.
  // TODO(arc-alive): spec-questions.md Q45.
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
  Profile* profile = [self arc_originalProfile];
  std::string extension_id = ExtensionIdFrom(webstore);
  NSString* extensionId = base::SysUTF8ToNSString(extension_id);
  if (!profile || extension_id.empty()) {
    ArcPostCompletion(callback, ^{
      callback(extensionId, InstallResult(extensions::webstore_install::INVALID_ID));
    });
    return;
  }
  auto installer = base::MakeRefCounted<arc::ArcWebstoreInstaller>(
      extension_id, profile, unattended, self.owner,
      base::BindOnce(^(bool success, const std::string& error,
                       extensions::webstore_install::Result result) {
        ArcPostCompletion(callback, ^{
          callback(extensionId, InstallResult(result));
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
      std::move(args), profile);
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

- (void)arc_toolbarActionsChanged {
  Profile* profile = self.owner.arc_profile;
  if (!profile || arc::IsShuttingDown()) {
    return;
  }
  for (ArcBrowser* browser in BrowsersForProfile(profile)) {
    id<ArcBrowserDelegate> delegate = browser.arc_delegate;
    if ([delegate respondsToSelector:@selector(browser:
                                         didUpdateExtensionToolbarActions:)]) {
      [delegate browser:browser
          didUpdateExtensionToolbarActions:arc::ToolbarActionsForBrowser(browser)];
    }
  }
}

- (void)arc_announceToolbar {
  Profile* profile = self.owner.arc_profile;
  if (!profile || arc::IsShuttingDown()) {
    return;
  }
  for (ArcBrowser* browser in BrowsersForProfile(profile)) {
    id<ArcBrowserDelegate> delegate = browser.arc_delegate;
    NSArray<ArcExtensionToolbarAction*>* actions =
        arc::ToolbarActionsForBrowser(browser);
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
    id<ArcBrowserDelegate> delegate = browser.arc_delegate;
    if ([delegate respondsToSelector:@selector(browser:
                                         didUpdateExtensionToolbarAction:)]) {
      [delegate browser:browser
          didUpdateExtensionToolbarAction:[[ArcExtensionToolbarAction alloc]
                                              initArcWithExtension:extension
                                                           browser:browser]];
    }
  }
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
      : content::WebContentsObserver(contents), popup_(popup) {}

  void WebContentsDestroyed() override;

 private:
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
- (void)didClose;
@end

namespace {

NSMapTable<ArcBrowser*, EngineExtensionPopup*>* Popups() {
  static NSMapTable<ArcBrowser*, EngineExtensionPopup*>* popups =
      [NSMapTable weakToStrongObjectsMapTable];
  return popups;
}

void PopupObserver::WebContentsDestroyed() {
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

- (void)didClose {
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
      [browser.context arc_createWebContents:nil browser:browser];
  content::WebContents* popup_web_contents = popup_contents.arc_webContents;
  if (!popup_web_contents) {
    return;
  }
  EngineExtensionPopup* popup = [[EngineExtensionPopup alloc] init];
  popup.webContents = popup_contents;
  popup.extensionId = base::SysUTF8ToNSString(extension_id);
  popup.browser = browser;
  popup->observer = std::make_unique<PopupObserver>(popup_web_contents, popup);
  [Popups() setObject:popup forKey:browser];
  [popup_contents.navigationController load:net::NSURLWithGURL(popup_url)
                            initiatorOrigin:nil];
  // TODO(arc-alive): spec-questions.md Q43 (popup sizing: no
  // browser:didResizeExtensionPopup:size: is sent yet).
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

void BrowserShowExtensionContextMenu(ArcBrowser* browser, id extensionId) {
  // TODO(arc-alive): spec-questions.md Q44 (how the context menu reaches the
  // app; Chrome's ExtensionContextMenuModel needs a Chrome Browser).
  ArcStubLog(browser, @selector(showExtensionContextMenu:));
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
  WindowOpenDisposition open_disposition =
      disposition >= static_cast<NSInteger>(WindowOpenDisposition::CURRENT_TAB) &&
              disposition <= static_cast<NSInteger>(WindowOpenDisposition::MAX_VALUE)
          ? static_cast<WindowOpenDisposition>(disposition)
          : WindowOpenDisposition::CURRENT_TAB;
  extensions::ExtensionOmniboxEventRouter::OnInputEntered(
      web_contents, extension_id, base::SysNSStringToUTF8(text),
      open_disposition);
}

}  // namespace arc
