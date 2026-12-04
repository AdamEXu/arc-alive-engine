#import "arc/api/ArcCore.h"

#include <map>
#include <optional>
#include <memory>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/containers/span.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/string_view_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/values.h"
#include "chrome/browser/devtools/devtools_ui_bindings.h"
#include "chrome/browser/ui/webui/devtools/devtools_ui.h"
#include "chrome/browser/profiles/profile.h"
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/devtools_agent_host_client.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "ui/base/page_transition_types.h"
#include "ui/gfx/geometry/rect.h"
#include "url/gurl.h"
#include "url/url_constants.h"

@interface ArcWebContentsDevTools ()
- (void)arc_frontendDocked:(BOOL)docked;
- (void)arc_frontendRequestedClose;
- (void)arc_frontendLoaded;
- (void)arc_frontendNeedsFocus;
- (void)arc_inspectModeEnded;
- (void)arc_dispatchProtocolMessage:(NSString*)message
                         connection:(NSNumber*)connection;
@end

namespace {

constexpr char kFrontendURL[] = "devtools://devtools/bundled/devtools_app.html";
// ArcDevToolsDisplayStyle: probably 0 closed, 1 undocked, 2 left, 3 right,
// 4 bottom (runtime-observations.md 11.5; only 3 was observed).
// TODO(arc-alive): spec-questions.md Q86 (unconfirmed numbering).
constexpr NSUInteger kDisplayDockedRight = 3;
constexpr NSUInteger kDisplayUndocked = 1;
// TODO(arc-alive): spec-questions.md Q86 (ArcDevToolsInspectMode values; 0 is
// reported when the element picker ends).
constexpr NSUInteger kInspectModeNone = 0;

// Panel ids as the front end names them (`console`, `network`, ...). Drawer
// panels also register in UI.panels, so read the main tab strip instead.
constexpr char16_t kCurrentPanelScript[] =
    u"(() => {"
    u" const main = document.querySelector('.main-tabbed-pane');"
    u" const selected = main && main.shadowRoot &&"
    u"     main.shadowRoot.querySelector('.tabbed-pane-header-tab.selected');"
    u" return selected && selected.id.startsWith('tab-') ?"
    u"     selected.id.substring(4) : ''; })()";

NSError* DevToolsError(NSString* message) {
  return [NSError errorWithDomain:ArcErrorDomain
                             code:-1
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}

std::string ToUTF8(id value) {
  return [value isKindOfClass:[NSString class]]
             ? base::SysNSStringToUTF8(value)
             : std::string();
}

// Owned by DevToolsUIBindings once installed; forwards to the wrapper.
class FrontendDelegate : public DevToolsUIBindings::Delegate {
 public:
  FrontendDelegate(ArcWebContentsDevTools* owner,
                   content::WebContents* inspected)
      : owner_(owner), inspected_(inspected->GetWeakPtr()) {}
  ~FrontendDelegate() override = default;

  content::WebContents* GetInspectedWebContents() override {
    return inspected_.get();
  }
  void ActivateWindow() override { [Owner() arc_frontendNeedsFocus]; }
  void CloseWindow() override { [Owner() arc_frontendRequestedClose]; }
  void Inspect(scoped_refptr<content::DevToolsAgentHost> host) override {}
  void SetInspectedPageBounds(const gfx::Rect& rect) override {}
  void InspectElementCompleted() override { [Owner() arc_inspectModeEnded]; }
  void SetIsDocked(bool is_docked) override {
    [Owner() arc_frontendDocked:is_docked];
  }
  void OpenInNewTab(const std::string& url,
                    const std::optional<std::string>& initiator_id) override {}
  void OpenSearchResultsInNewTab(const std::string& query) override {}
  void SetWhitelistedShortcuts(const std::string& message) override {}
  void SetEyeDropperActive(bool active) override {}
  void OpenNodeFrontend() override {}
  void InspectedContentsClosing() override {
    [Owner() arc_frontendRequestedClose];
  }
  void OnLoadCompleted() override { [Owner() arc_frontendLoaded]; }
  void ReadyForTest() override {}
  void ConnectionReady() override {}
  void SetOpenNewWindowForPopups(bool value) override {}
  infobars::ContentInfoBarManager* GetInfoBarManager() override {
    return nullptr;
  }
  void RenderProcessGone(bool crashed) override {}
  void ShowCertificateViewer(const std::string& cert_chain) override {}
  int GetDockStateForLogging() override { return 0; }
  int GetOpenedByForLogging() override { return 0; }
  int GetClosedByForLogging() override { return 0; }

 private:
  ArcWebContentsDevTools* Owner() const {
    return arc::IsShuttingDown() ? nil : owner_;
  }

  __weak ArcWebContentsDevTools* owner_;
  base::WeakPtr<content::WebContents> inspected_;
};

// A CDP client on the inspected page's frame target. `connection` is nil for
// the shared client behind execute: and subscribe:.
class ProtocolClient : public content::DevToolsAgentHostClient {
 public:
  ProtocolClient(ArcWebContentsDevTools* owner, NSNumber* connection)
      : owner_(owner), connection_(connection) {}
  ~ProtocolClient() override { Detach(); }

  bool Attach(content::WebContents* contents) {
    if (host_) {
      return true;
    }
    if (!contents) {
      return false;
    }
    host_ = content::DevToolsAgentHost::GetOrCreateFor(contents);
    if (!host_ || !host_->AttachClient(this)) {
      host_ = nullptr;
      return false;
    }
    return true;
  }

  void Detach() {
    if (host_) {
      host_->DetachClient(this);
      host_ = nullptr;
    }
  }

  bool Send(const std::string& message) {
    if (!host_) {
      return false;
    }
    host_->DispatchProtocolMessage(this, base::as_byte_span(message));
    return true;
  }

  void DispatchProtocolMessage(content::DevToolsAgentHost* agent_host,
                               base::span<const uint8_t> message) override {
    if (arc::IsShuttingDown()) {
      return;
    }
    NSString* text =
        base::SysUTF8ToNSString(std::string(base::as_string_view(message)));
    [owner_ arc_dispatchProtocolMessage:text connection:connection_];
  }

  void AgentHostClosed(content::DevToolsAgentHost* agent_host) override {
    host_ = nullptr;
  }

  bool MayAttachToURL(const GURL& url, bool is_webui) override { return true; }

 private:
  __weak ArcWebContentsDevTools* owner_;
  NSNumber* connection_;
  scoped_refptr<content::DevToolsAgentHost> host_;
};

}  // namespace

@implementation ArcWebContentsDevTools {
  __weak ArcWebContents* _owner;
  __weak id<ArcWebContentsDevToolsDelegate> _delegate;
  std::unique_ptr<content::WebContents> _frontendContents;
  raw_ptr<DevToolsUIBindings> _bindings;
  ArcWebContents* _frontend;
  BOOL _frontendLoaded;
  NSMutableArray<dispatch_block_t>* _pendingFrontendCalls;
  NSString* _lastRequestedPanel;

  std::unique_ptr<ProtocolClient> _client;
  int _nextCommandId;
  NSMutableDictionary<NSNumber*, void (^)(NSString*, NSError*)>* _commands;
  NSInteger _nextSubscriptionId;
  NSMutableDictionary<NSNumber*, NSDictionary*>* _subscriptions;
  std::map<NSInteger, std::unique_ptr<ProtocolClient>> _connections;
  NSMutableDictionary<NSNumber*, void (^)(NSString*, NSError*)>*
      _connectionCallbacks;
  NSInteger _nextConnectionId;
}

@synthesize toolboxWebContents = _toolboxWebContents;

- (instancetype)initArcWithOwner:(ArcWebContents*)owner {
  if ((self = [super init])) {
    _owner = owner;
    _pendingFrontendCalls = [NSMutableArray array];
    _commands = [NSMutableDictionary dictionary];
    _subscriptions = [NSMutableDictionary dictionary];
    _connectionCallbacks = [NSMutableDictionary dictionary];
  }
  return self;
}

- (void)dealloc {
  _connections.clear();
  _client.reset();
  _bindings = nullptr;
  _frontendContents.reset();
}

- (void)setDelegate:(id<ArcWebContentsDevToolsDelegate>)delegate {
  _delegate = delegate;
}

- (id)webContents {
  return _frontend;
}

- (BOOL)isEqual:(id)other {
  return self == other;
}

- (NSUInteger)hash {
  return reinterpret_cast<NSUInteger>(self);
}

// The front end is Chrome's bundled DevTools app driven by
// DevToolsUIBindings; the host embeds its nativeView (docked).
- (BOOL)arc_openWithPanel:(NSString*)panel {
  content::WebContents* inspected = _owner.arc_webContents;
  if (!inspected) {
    [_owner arc_logIgnoredRequest:@selector(open)];
    return NO;
  }
  if (panel.length) {
    _lastRequestedPanel = [panel copy];
  }
  if (_frontendContents) {
    return YES;
  }
  // A tab that never committed a document (created without a load, or whose
  // only navigation became a download) has no live frame, so the front end
  // would stay empty (integration report 003); give it its about:blank.
  if (!inspected->GetPrimaryMainFrame()->IsRenderFrameLive() &&
      !inspected->GetController().GetPendingEntry() &&
      (inspected->GetLastCommittedURL().is_empty() ||
       inspected->GetLastCommittedURL().IsAboutBlank())) {
    inspected->GetController().LoadURL(GURL(url::kAboutBlankURL),
                                       content::Referrer(),
                                       ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
                                       std::string());
  }
  Profile* profile = Profile::FromBrowserContext(inspected->GetBrowserContext());
  // No can_dock: a docking front end lays itself out around a placeholder for
  // the inspected page and draws its panels in the remaining third, but the
  // app gives the front end only the DevTools pane (integration report 002,
  // finding 6). The app docks the pane itself (displayAs: 3 below).
  std::string url = std::string(kFrontendURL) +
                    "?remoteBase=" + DevToolsUI::GetRemoteBaseURL().spec() +
                    "&targetType=tab";
  if (panel.length) {
    url += "&panel=" + base::SysNSStringToUTF8(panel);
  }
  _frontendContents = content::WebContents::Create(
      content::WebContents::CreateParams(profile));
  _frontendContents->GetController().LoadURL(
      GURL(url), content::Referrer(), ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
      std::string());
  _bindings = DevToolsUIBindings::ForWebContents(_frontendContents.get());
  if (!_bindings) {
    _frontendContents.reset();
    return NO;
  }
  _bindings->SetDelegate(new FrontendDelegate(self, inspected));
  _bindings->AttachTo(content::DevToolsAgentHost::GetOrCreateForTab(inspected));
  _frontend = [ArcWebContents
      arc_wrapperForUnownedWebContents:_frontendContents.get()];
  _frontendLoaded = NO;
  // Stock reports the display after the open call returned; reported from
  // inside it, the app's JavaScript Console toggle closed the pane again
  // (integration report 009, finding 1).
  __weak ArcWebContentsDevTools* weakSelf = self;
  content::WebContents* opened = _frontendContents.get();
  ArcPostToMain(^{
    ArcWebContentsDevTools* strongSelf = weakSelf;
    if (strongSelf && strongSelf->_frontendContents.get() == opened) {
      [strongSelf arc_frontendDocked:YES];
    }
  });
  return YES;
}

- (void)arc_callFrontend:(NSString*)method argument:(NSString*)argument {
  std::string name = base::SysNSStringToUTF8(method);
  std::string arg = argument ? base::SysNSStringToUTF8(argument) : std::string();
  __weak ArcWebContentsDevTools* weakSelf = self;
  dispatch_block_t call = ^{
    ArcWebContentsDevTools* strongSelf = weakSelf;
    if (!strongSelf || !strongSelf->_bindings) {
      return;
    }
    if (arg.empty()) {
      strongSelf->_bindings->CallClientMethod("DevToolsAPI", name);
    } else {
      strongSelf->_bindings->CallClientMethod("DevToolsAPI", name,
                                              base::Value(arg));
    }
  };
  if (_frontendLoaded) {
    call();
  } else {
    [_pendingFrontendCalls addObject:call];
  }
}

- (void)open {
  [self arc_openWithPanel:nil];
}

- (void)openConsoleView {
  BOOL existed = _frontendContents != nullptr;
  if ([self arc_openWithPanel:@"console"] && existed) {
    [self arc_callFrontend:@"showPanel" argument:@"console"];
  }
}

- (void)openNetworkView {
  BOOL existed = _frontendContents != nullptr;
  if ([self arc_openWithPanel:@"network"] && existed) {
    [self arc_callFrontend:@"showPanel" argument:@"network"];
  }
}

- (void)openInspectView {
  BOOL existed = _frontendContents != nullptr;
  if ([self arc_openWithPanel:@"elements"]) {
    if (existed) {
      [self arc_callFrontend:@"showPanel" argument:@"elements"];
    }
    [self arc_callFrontend:@"enterInspectElementMode" argument:nil];
  }
}

- (void)inspectElementAt:(CGPoint)inspectElementAt {
  if (![self arc_openWithPanel:@"elements"]) {
    return;
  }
  if (content::WebContents* inspected = _owner.arc_webContents) {
    content::DevToolsAgentHost::GetOrCreateFor(inspected)->InspectElement(
        inspected->GetPrimaryMainFrame(), inspectElementAt.x,
        inspectElementAt.y);
  }
}

// runtime-observations.md 10.10: the panel id arrives through the completion.
- (BOOL)currentPanel:(void (^)(NSString*, NSError*))currentPanel
               error:(NSError**)error {
  if (!_frontendContents) {
    if (error) {
      *error = DevToolsError(@"DevTools is not open");
    }
    return NO;
  }
  void (^completion)(NSString*, NSError*) = [currentPanel copy];
  if (!completion) {
    return YES;
  }
  __weak ArcWebContentsDevTools* weakSelf = self;
  dispatch_block_t query = ^{
    ArcWebContentsDevTools* strongSelf = weakSelf;
    content::WebContents* frontend =
        strongSelf ? strongSelf->_frontendContents.get() : nullptr;
    if (!frontend) {
      ArcPostCompletion(completion, ^{
        completion(nil, DevToolsError(@"DevTools was closed"));
      });
      return;
    }
    NSString* requested = strongSelf->_lastRequestedPanel;
    frontend->GetPrimaryMainFrame()->ExecuteJavaScript(
        kCurrentPanelScript, base::BindOnce(^(base::Value value) {
          NSString* name = value.is_string()
                               ? base::SysUTF8ToNSString(value.GetString())
                               : @"";
          if (!name.length) {
            name = requested;
          }
          if (arc::IsShuttingDown()) {
            return;
          }
          if (name.length) {
            completion(name, nil);
          } else {
            completion(nil, DevToolsError(@"no DevTools panel is shown"));
          }
        }));
  };
  if (_frontendLoaded) {
    ArcPostToMain(query);
  } else {
    [_pendingFrontendCalls addObject:query];
  }
  return YES;
}

- (void)close {
  if (!_frontendContents) {
    return;
  }
  [self arc_tearDownFrontend];
  id<ArcWebContentsDevToolsDelegate> delegate = _delegate;
  if (!arc::IsShuttingDown() &&
      [delegate respondsToSelector:@selector(webContentsDevToolsDidClose:)]) {
    [delegate webContentsDevToolsDidClose:self];
  }
}

- (void)arc_tearDownFrontend {
  [_pendingFrontendCalls removeAllObjects];
  _lastRequestedPanel = nil;
  if (_bindings) {
    _bindings->Detach();
    _bindings = nullptr;
  }
  _frontendLoaded = NO;
  _frontend = nil;
  std::unique_ptr<content::WebContents> contents = std::move(_frontendContents);
  contents.reset();
}

- (void)arc_frontendDocked:(BOOL)docked {
  id<ArcWebContentsDevToolsDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector(webContentsDevTools:displayAs:)]) {
    [delegate webContentsDevTools:self
                        displayAs:docked ? kDisplayDockedRight : kDisplayUndocked];
  }
}

- (void)arc_frontendRequestedClose {
  // The bindings may be mid-call; tear down from a fresh task.
  __weak ArcWebContentsDevTools* weakSelf = self;
  ArcPostToMain(^{
    [weakSelf close];
  });
}

- (void)arc_frontendLoaded {
  _frontendLoaded = YES;
  NSArray<dispatch_block_t>* calls = [_pendingFrontendCalls copy];
  [_pendingFrontendCalls removeAllObjects];
  for (dispatch_block_t call in calls) {
    call();
  }
}

- (void)arc_frontendNeedsFocus {
  id<ArcWebContentsDevToolsDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector(webContentsDevToolsNeedsFocus:)]) {
    [delegate webContentsDevToolsNeedsFocus:self];
  }
}

- (void)arc_inspectModeEnded {
  id<ArcWebContentsDevToolsDelegate> delegate = _delegate;
  if ([delegate respondsToSelector:@selector(webContentsDevTools:
                                            inspectModeDidChange:)]) {
    [delegate webContentsDevTools:self inspectModeDidChange:kInspectModeNone];
  }
}

// Chrome DevTools Protocol client.

- (BOOL)arc_ensureClient {
  if (!_client) {
    _client = std::make_unique<ProtocolClient>(self, nil);
  }
  return _client->Attach(_owner.arc_webContents);
}

// Commands the browser process answers itself (Target.*, Browser.*) reply
// synchronously from inside Send(), so the completion is registered first.
- (int)arc_sendMethod:(const std::string&)method
               params:(NSString*)params
           completion:(void (^)(NSString*, NSError*))completion {
  base::DictValue command;
  int command_id = ++_nextCommandId;
  if (completion) {
    _commands[@(command_id)] = completion;
  }
  command.Set("id", command_id);
  command.Set("method", method);
  if (params.length) {
    std::optional<base::Value> parsed =
        base::JSONReader::Read(base::SysNSStringToUTF8(params),
                               base::JSON_PARSE_CHROMIUM_EXTENSIONS);
    if (parsed && parsed->is_dict()) {
      command.Set("params", std::move(*parsed));
    }
  }
  std::string json;
  base::JSONWriter::Write(command, &json);
  if (_client->Send(json)) {
    return command_id;
  }
  [_commands removeObjectForKey:@(command_id)];
  return 0;
}

- (BOOL)execute:(id<ArcDevToolsProtocolCommand>)execute
     completion:(void (^)(NSString*, NSError*))completion
          error:(NSError**)error {
  NSString* domain = execute.domain;
  NSString* name = execute.name;
  if (!domain.length || !name.length || ![self arc_ensureClient]) {
    if (error) {
      *error = DevToolsError(@"cannot send DevTools protocol command");
    }
    return NO;
  }
  void (^callback)(NSString*, NSError*) = [completion copy];
  void (^deferred)(NSString*, NSError*) = ^(NSString* result, NSError* failure) {
    if (callback) {
      ArcPostToMain(^{
        if (!arc::IsShuttingDown()) {
          callback(result, failure);
        }
      });
    }
  };
  int command_id = [self arc_sendMethod:ToUTF8(domain) + "." + ToUTF8(name)
                                 params:execute.params
                             completion:deferred];
  if (!command_id) {
    if (error) {
      *error = DevToolsError(@"cannot send DevTools protocol command");
    }
    return NO;
  }
  return YES;
}

- (id)subscribe:(id<ArcDevToolsProtocolEvent>)subscribe
       autoEnable:(BOOL)autoEnable
     notification:(void (^)(NSNumber*, NSString*, NSError*))notification {
  NSString* domain = subscribe.domain;
  NSString* name = subscribe.name;
  if (!domain.length || !name.length || ![self arc_ensureClient]) {
    return nil;
  }
  if (autoEnable) {
    [self arc_sendMethod:ToUTF8(domain) + ".enable" params:nil completion:nil];
  }
  void (^block)(NSNumber*, NSString*, NSError*) = [notification copy];
  if (!block) {
    block = ^(NSNumber*, NSString*, NSError*) {
    };
  }
  NSNumber* subscription = @(++_nextSubscriptionId);
  _subscriptions[subscription] = @{
    @"method" : [NSString stringWithFormat:@"%@.%@", domain, name],
    @"block" : block,
  };
  return subscription;
}

- (BOOL)unsubscribe:(id)unsubscribe {
  if (![unsubscribe isKindOfClass:[NSNumber class]] ||
      !_subscriptions[unsubscribe]) {
    return NO;
  }
  [_subscriptions removeObjectForKey:unsubscribe];
  return YES;
}

- (id)openProtocolConnection:(void (^)(NSString*, NSError*))protocolConnection
                       error:(NSError**)error {
  NSNumber* connection = @(++_nextConnectionId);
  auto client = std::make_unique<ProtocolClient>(self, connection);
  if (!client->Attach(_owner.arc_webContents)) {
    if (error) {
      *error = DevToolsError(@"cannot attach to the page");
    }
    return nil;
  }
  _connections[connection.integerValue] = std::move(client);
  _connectionCallbacks[connection] = [protocolConnection copy];
  return connection;
}

- (BOOL)sendProtocolMessage:(id)protocolMessage
               connectionID:(id)connectionID
                      error:(NSError**)error {
  auto it = [connectionID isKindOfClass:[NSNumber class]]
                ? _connections.find([connectionID integerValue])
                : _connections.end();
  if (it == _connections.end() || ![protocolMessage isKindOfClass:[NSString class]] ||
      !it->second->Send(base::SysNSStringToUTF8(protocolMessage))) {
    if (error) {
      *error = DevToolsError(@"no such DevTools protocol connection");
    }
    return NO;
  }
  return YES;
}

- (void)closeProtocolConnection:(id)protocolConnection {
  if (![protocolConnection isKindOfClass:[NSNumber class]]) {
    return;
  }
  _connections.erase([protocolConnection integerValue]);
  [_connectionCallbacks removeObjectForKey:protocolConnection];
}

- (void)arc_dispatchProtocolMessage:(NSString*)message
                         connection:(NSNumber*)connection {
  if (connection) {
    void (^callback)(NSString*, NSError*) = _connectionCallbacks[connection];
    if (callback) {
      callback(message, nil);
    }
    return;
  }
  std::optional<base::Value> parsed =
      base::JSONReader::Read(base::SysNSStringToUTF8(message),
                             base::JSON_PARSE_CHROMIUM_EXTENSIONS);
  if (!parsed || !parsed->is_dict()) {
    return;
  }
  const base::DictValue& dict = parsed->GetDict();
  if (std::optional<int> command_id = dict.FindInt("id")) {
    void (^completion)(NSString*, NSError*) = _commands[@(*command_id)];
    if (!completion) {
      return;
    }
    [_commands removeObjectForKey:@(*command_id)];
    if (const base::DictValue* failure = dict.FindDict("error")) {
      const std::string* text = failure->FindString("message");
      completion(nil, DevToolsError(text ? base::SysUTF8ToNSString(*text)
                                         : @"DevTools protocol error"));
      return;
    }
    std::string result = "{}";
    if (const base::Value* value = dict.Find("result")) {
      base::JSONWriter::Write(*value, &result);
    }
    completion(base::SysUTF8ToNSString(result), nil);
    return;
  }
  const std::string* method = dict.FindString("method");
  if (!method) {
    return;
  }
  NSString* methodName = base::SysUTF8ToNSString(*method);
  std::string params = "{}";
  if (const base::Value* value = dict.Find("params")) {
    base::JSONWriter::Write(*value, &params);
  }
  NSString* paramsJSON = base::SysUTF8ToNSString(params);
  for (NSNumber* subscription in [_subscriptions.allKeys copy]) {
    NSDictionary* entry = _subscriptions[subscription];
    if ([entry[@"method"] isEqualToString:methodName]) {
      void (^block)(NSNumber*, NSString*, NSError*) = entry[@"block"];
      block(subscription, paramsJSON, nil);
    }
  }
}

#include "arc/gen/stubs/ArcWebContentsDevTools.inc"

@end
