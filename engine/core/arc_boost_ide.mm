#import "arc/api/ArcCore.h"

#include <memory>
#include <optional>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/command_line.h"
#include "base/containers/span.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/scoped_refptr.h"
#include "base/strings/string_util.h"
#include "base/strings/string_view_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/values.h"
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/devtools_agent_host_client.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "url/gurl.h"

@interface ArcWebContentsBoostIDE ()
- (void)arc_bridgeOpened;
- (void)arc_bridgeClosing;
- (void)arc_commandRequested:(NSString*)command json:(NSString*)json;
@end

namespace {

// The Boost editor page calls arcBoostIDEExecuteCommand(JSON.stringify(
// {command, json})) and listens for `arcboostide` events on window whose
// detail is {type: 'response' | 'error' | 'event', name, json}. Only pages
// under the --custom-boost-ide URL get the bridge.
// TODO(arc-alive): spec-questions.md Q146 (page-side protocol, default page).
constexpr char kBindingName[] = "arcBoostIDEExecuteCommand";
constexpr char kEventName[] = "arcboostide";
constexpr char kCustomBoostIDESwitch[] = "custom-boost-ide";

std::string IDEPrefix() {
  return base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(
      kCustomBoostIDESwitch);
}

bool IsIDEURL(const GURL& url) {
  std::string prefix = IDEPrefix();
  return !prefix.empty() && url.is_valid() &&
         base::StartsWith(url.spec(), prefix);
}

std::string ToUTF8(id value) {
  if ([value isKindOfClass:[NSString class]]) {
    return base::SysNSStringToUTF8(value);
  }
  return value ? base::SysNSStringToUTF8([value description]) : std::string();
}

// A CDP session on the editor's main frame: the binding carries commands from
// the page, Runtime.evaluate delivers answers and events into the main world.
class BoostIDEBridge : public content::WebContentsObserver,
                       public content::DevToolsAgentHostClient {
 public:
  BoostIDEBridge(content::WebContents* contents, ArcWebContentsBoostIDE* owner)
      : content::WebContentsObserver(contents), owner_(owner) {
    Update(contents->GetPrimaryMainFrame()->GetLastCommittedURL());
  }
  ~BoostIDEBridge() override { Deactivate(/*notify=*/false); }

  void Deliver(const char* type, id name, id json) {
    if (!host_ || !open_) {
      return;
    }
    base::DictValue detail;
    detail.Set("type", type);
    detail.Set("name", ToUTF8(name));
    detail.Set("json", ToUTF8(json));
    std::string detail_json;
    base::JSONWriter::Write(detail, &detail_json);
    Send("Runtime.evaluate",
         base::DictValue().Set(
             "expression", std::string("window.dispatchEvent(new CustomEvent('") +
                               kEventName + "', {detail: " + detail_json +
                               "}));"));
  }

  // content::WebContentsObserver:
  void DidStartNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame() && !handle->IsSameDocument() &&
        IsIDEURL(handle->GetURL())) {
      Attach();
    }
  }

  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame() && handle->HasCommitted() &&
        !handle->IsSameDocument()) {
      Update(handle->GetURL());
    }
  }

  void WebContentsDestroyed() override { Deactivate(/*notify=*/true); }

  // content::DevToolsAgentHostClient:
  void DispatchProtocolMessage(content::DevToolsAgentHost* agent_host,
                               base::span<const uint8_t> message) override {
    std::optional<base::Value> value =
        base::JSONReader::Read(base::as_string_view(message),
                               base::JSON_PARSE_RFC);
    if (!value || !value->is_dict() || !open_ || arc::IsShuttingDown()) {
      return;
    }
    const base::DictValue& dict = value->GetDict();
    const std::string* method = dict.FindString("method");
    const base::DictValue* params = dict.FindDict("params");
    if (!method || *method != "Runtime.bindingCalled" || !params) {
      return;
    }
    const std::string* name = params->FindString("name");
    const std::string* payload = params->FindString("payload");
    if (!name || *name != kBindingName || !payload) {
      return;
    }
    std::optional<base::Value> request = base::JSONReader::Read(*payload, base::JSON_PARSE_RFC);
    const base::DictValue* fields = request ? request->GetIfDict() : nullptr;
    const std::string* command = fields ? fields->FindString("command") : nullptr;
    if (!command) {
      return;
    }
    std::string json;
    if (const std::string* text = fields->FindString("json")) {
      json = *text;
    } else if (const base::Value* object = fields->Find("json")) {
      base::JSONWriter::Write(*object, &json);
    }
    [owner_ arc_commandRequested:base::SysUTF8ToNSString(*command)
                            json:base::SysUTF8ToNSString(json)];
  }

  void AgentHostClosed(content::DevToolsAgentHost* agent_host) override {
    host_ = nullptr;
    if (open_) {
      open_ = false;
      [owner_ arc_bridgeClosing];
    }
  }

  bool MayAttachToURL(const GURL& url, bool is_webui) override { return true; }

 private:
  void Attach() {
    if (host_) {
      return;
    }
    host_ = content::DevToolsAgentHost::GetOrCreateFor(web_contents());
    if (!host_ || !host_->AttachClient(this)) {
      host_ = nullptr;
      return;
    }
    Send("Runtime.enable", base::DictValue());
    Send("Runtime.addBinding", base::DictValue().Set("name", kBindingName));
  }

  void Update(const GURL& url) {
    if (!IsIDEURL(url)) {
      Deactivate(/*notify=*/true);
      return;
    }
    Attach();
    if (host_ && !open_) {
      open_ = true;
      [owner_ arc_bridgeOpened];
    }
  }

  void Deactivate(bool notify) {
    if (open_) {
      open_ = false;
      if (notify) {
        [owner_ arc_bridgeClosing];
      }
    }
    if (host_) {
      scoped_refptr<content::DevToolsAgentHost> host = std::move(host_);
      host->DetachClient(this);
    }
  }

  void Send(const char* method, base::DictValue params) {
    if (!host_) {
      return;
    }
    base::DictValue message;
    message.Set("id", ++last_id_);
    message.Set("method", method);
    message.Set("params", std::move(params));
    std::string text;
    base::JSONWriter::Write(message, &text);
    host_->DispatchProtocolMessage(this, base::as_byte_span(text));
  }

  __weak ArcWebContentsBoostIDE* owner_;
  scoped_refptr<content::DevToolsAgentHost> host_;
  bool open_ = false;
  int last_id_ = 0;
};

}  // namespace

@implementation ArcWebContentsBoostIDE {
  __weak ArcWebContents* _owner;
  __weak id<ArcWebContentsBoostIDEDelegate> _delegate;
  std::unique_ptr<BoostIDEBridge> _bridge;
}

- (instancetype)initArcWithOwner:(ArcWebContents*)owner {
  if ((self = [super init])) {
    _owner = owner;
    if (!IDEPrefix().empty()) {
      if (content::WebContents* contents = owner.arc_webContents) {
        _bridge = std::make_unique<BoostIDEBridge>(contents, self);
      }
    }
  }
  return self;
}

- (void)dealloc {
  _bridge.reset();
}

- (void)setDelegate:(id<ArcWebContentsBoostIDEDelegate>)delegate {
  _delegate = delegate;
}

- (void)sendResponse:(id)response jsonString:(id)jsonString {
  if (_bridge) {
    _bridge->Deliver("response", response, jsonString);
  }
}

- (void)sendErrorResponse:(id)errorResponse jsonString:(id)jsonString {
  if (_bridge) {
    _bridge->Deliver("error", errorResponse, jsonString);
  }
}

- (void)sendEvent:(id)event jsonString:(id)jsonString {
  if (_bridge) {
    _bridge->Deliver("event", event, jsonString);
  }
}

- (void)arc_bridgeOpened {
  __weak ArcWebContentsBoostIDE* weakSelf = self;
  ArcPostToMain(^{
    ArcWebContentsBoostIDE* strongSelf = weakSelf;
    id<ArcWebContentsBoostIDEDelegate> delegate =
        strongSelf ? strongSelf->_delegate : nil;
    if (!arc::IsShuttingDown() &&
        [delegate respondsToSelector:@selector(boostIDEDidOpen:)]) {
      [delegate boostIDEDidOpen:strongSelf];
    }
  });
}

// Synchronous: the page is still there while the app hears about it.
- (void)arc_bridgeClosing {
  id<ArcWebContentsBoostIDEDelegate> delegate = _delegate;
  if (!arc::IsShuttingDown() &&
      [delegate respondsToSelector:@selector(boostIDEWillClose:)]) {
    [delegate boostIDEWillClose:self];
  }
}

- (void)arc_commandRequested:(NSString*)command json:(NSString*)json {
  __weak ArcWebContentsBoostIDE* weakSelf = self;
  ArcPostToMain(^{
    ArcWebContentsBoostIDE* strongSelf = weakSelf;
    id<ArcWebContentsBoostIDEDelegate> delegate =
        strongSelf ? strongSelf->_delegate : nil;
    if (!arc::IsShuttingDown() &&
        [delegate respondsToSelector:@selector(boostIDE:
                                         didRequestExecuteCommand:jsonString:)]) {
      [delegate boostIDE:strongSelf
          didRequestExecuteCommand:command
                        jsonString:json];
    }
  });
}

#include "arc/gen/stubs/ArcWebContentsBoostIDE.inc"

@end
