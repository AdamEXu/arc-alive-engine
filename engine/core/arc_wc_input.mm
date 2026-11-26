#include <map>
#include <memory>
#include <string>

#import "arc/api/ArcCore.h"
#import "arc/core/arc_internal.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/time/time.h"
#include "base/unguessable_token.h"
#include "base/json/values_util.h"
#include "base/no_destructor.h"
#include "base/values.h"
#include "components/sessions/content/session_tab_helper.h"
#include "extensions/browser/event_router.h"
#include "extensions/browser/extension_event_histogram_value.h"
#include "components/input/native_web_keyboard_event.h"
#include "content/public/browser/browser_accessibility_state.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/scoped_accessibility_mode.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_user_data.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "ui/accessibility/ax_action_data.h"
#include "ui/accessibility/ax_action_handler_base.h"
#include "ui/accessibility/ax_action_handler_registry.h"
#include "ui/accessibility/ax_enum_util.h"
#include "ui/accessibility/ax_mode.h"
#include "ui/accessibility/ax_node.h"
#include "ui/accessibility/ax_tree_id.h"
#include "ui/accessibility/ax_tree_manager.h"
#include "ui/events/keycodes/dom/dom_code.h"
#include "ui/events/keycodes/dom/dom_key.h"
#include "ui/events/keycodes/dom/keycode_converter.h"

namespace arc {
void ActivateInputRouterForProgrammaticInput(content::RenderWidgetHost* host);
}  // namespace arc

namespace {

class AccessibilityModeHolder
    : public content::WebContentsUserData<AccessibilityModeHolder> {
 public:
  ~AccessibilityModeHolder() override = default;

  void SetOverride(bool active) {
    override_mode_ = active ? CreateMode(ui::kAXModeComplete) : nullptr;
  }
  void EnsureTree() {
    if (!override_mode_ && !on_demand_mode_) {
      on_demand_mode_ = CreateMode(ui::kAXModeBasic);
    }
  }

 private:
  explicit AccessibilityModeHolder(content::WebContents* contents)
      : content::WebContentsUserData<AccessibilityModeHolder>(*contents) {}
  friend class content::WebContentsUserData<AccessibilityModeHolder>;

  std::unique_ptr<content::ScopedAccessibilityMode> CreateMode(ui::AXMode mode) {
    return content::BrowserAccessibilityState::GetInstance()
        ->CreateScopedModeForWebContents(&GetWebContents(), mode);
  }

  std::unique_ptr<content::ScopedAccessibilityMode> override_mode_;
  std::unique_ptr<content::ScopedAccessibilityMode> on_demand_mode_;

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(AccessibilityModeHolder);

constexpr int kMaxTreeNodes = 20000;

NSString* StringAttribute(const ui::AXNode* node,
                          ax::mojom::StringAttribute attribute) {
  return base::SysUTF8ToNSString(node->GetStringAttribute(attribute));
}

// A frame of `contents` named by its accessibility tree id; nil or an empty
// id means the focused frame, else the main frame.
content::RenderFrameHost* FrameForTreeId(content::WebContents* contents,
                                         id treeId) {
  if (![treeId isKindOfClass:[NSString class]] || [treeId length] == 0) {
    content::RenderFrameHost* focused = contents->GetFocusedFrame();
    return focused ? focused : contents->GetPrimaryMainFrame();
  }
  std::optional<base::UnguessableToken> token =
      base::ValueToUnguessableToken(base::Value(base::SysNSStringToUTF8(treeId)));
  if (!token) {
    return nullptr;
  }
  content::RenderFrameHost* frame = content::RenderFrameHost::FromAXTreeID(
      ui::AXTreeID::FromToken(*token));
  if (!frame || content::WebContents::FromRenderFrameHost(frame) != contents) {
    return nullptr;
  }
  return frame;
}

blink::WebInputEvent::Type KeyEventType(NSUInteger arcType) {
  switch (arcType) {
    case 0:
      return blink::WebInputEvent::Type::kRawKeyDown;
    case 1:
      return blink::WebInputEvent::Type::kKeyDown;
    case 2:
      return blink::WebInputEvent::Type::kKeyUp;
    case 3:
      return blink::WebInputEvent::Type::kChar;
    default:
      return blink::WebInputEvent::Type::kUndefined;
  }
}

std::optional<ax::mojom::Action> ActionFromArgument(id argument, id* value) {
  NSInteger action = -1;
  if ([argument isKindOfClass:[NSNumber class]]) {
    action = [argument integerValue];
  } else if ([argument isKindOfClass:[NSString class]]) {
    std::optional<ax::mojom::Action> parsed =
        ui::MaybeParseAXEnum<ax::mojom::Action>([argument UTF8String]);
    action = parsed ? static_cast<NSInteger>(*parsed) : -1;
  } else if ([argument isKindOfClass:[ArcAccessibilityActionData class]]) {
    ArcAccessibilityActionData* data = argument;
    action = static_cast<NSInteger>(data.action);
    *value = data.value;
  }
  if (action <= static_cast<NSInteger>(ax::mojom::Action::kNone) ||
      action > static_cast<NSInteger>(ax::mojom::Action::kMaxValue)) {
    return std::nullopt;
  }
  return static_cast<ax::mojom::Action>(action);
}

std::map<int, int>& ActivatedTabPerWindow() {
  static base::NoDestructor<std::map<int, int>> tabs;
  return *tabs;
}

void DispatchTabActivated(content::WebContents* contents) {
  SessionID tab = sessions::SessionTabHelper::IdForTab(contents);
  SessionID window =
      sessions::SessionTabHelper::IdForWindowContainingTab(contents);
  if (!tab.is_valid() || !window.is_valid()) {
    return;
  }
  auto [it, inserted] = ActivatedTabPerWindow().emplace(window.id(), tab.id());
  if (!inserted) {
    if (it->second == tab.id()) {
      return;
    }
    it->second = tab.id();
  }
  extensions::EventRouter* router =
      extensions::EventRouter::Get(contents->GetBrowserContext());
  if (!router) {
    return;
  }
  base::DictValue info;
  info.Set("tabId", tab.id());
  info.Set("windowId", window.id());
  base::ListValue args;
  args.Append(std::move(info));
  router->BroadcastEvent(std::make_unique<extensions::Event>(
      extensions::events::TABS_ON_ACTIVATED, "tabs.onActivated",
      base::MakeRefCounted<extensions::EventArgs>(std::move(args)),
      contents->GetBrowserContext()));
}

}  // namespace

@interface ArcAccessibilityTreeNode ()
- (instancetype)initArcWithNode:(const ui::AXNode*)node budget:(int*)budget;
@end

@implementation ArcKeyEventData

@synthesize eventType = _eventType;
@synthesize domCode = _domCode;
@synthesize key = _key;
@synthesize windowsVirtualKeyCode = _windowsVirtualKeyCode;

- (id)initWithEventType:(NSUInteger)eventType
                domCode:(id)domCode
                    key:(id)key
  windowsVirtualKeyCode:(int)windowsVirtualKeyCode {
  if ((self = [super init])) {
    _eventType = eventType;
    _domCode = [domCode isKindOfClass:[NSString class]] ? [domCode copy] : @"";
    _key = [key isKindOfClass:[NSString class]] ? [key copy] : @"";
    _windowsVirtualKeyCode = windowsVirtualKeyCode;
  }
  return self;
}

#include "arc/gen/stubs/ArcKeyEventData.inc"

@end

@implementation ArcAccessibilityTreeNode

@synthesize nodeId = _nodeId;
@synthesize role = _role;
@synthesize name = _name;
@synthesize value = _value;
@synthesize description = _description;
@synthesize isClickable = _isClickable;
@synthesize isEditable = _isEditable;
@synthesize isFocusable = _isFocusable;
@synthesize childTreeId = _childTreeId;
@synthesize children = _children;

- (instancetype)initArcWithNode:(const ui::AXNode*)node budget:(int*)budget {
  if ((self = [super init])) {
    _nodeId = node->id();
    _role = base::SysUTF8ToNSString(ui::ToString(node->GetRole()));
    _name = StringAttribute(node, ax::mojom::StringAttribute::kName);
    _value = StringAttribute(node, ax::mojom::StringAttribute::kValue);
    _description =
        StringAttribute(node, ax::mojom::StringAttribute::kDescription);
    _isClickable = node->data().IsClickable();
    _isEditable = node->HasState(ax::mojom::State::kEditable);
    _isFocusable = node->HasState(ax::mojom::State::kFocusable);
    _childTreeId =
        StringAttribute(node, ax::mojom::StringAttribute::kChildTreeId);
    NSMutableArray* children = [NSMutableArray array];
    for (const ui::AXNode* child : node->GetAllChildren()) {
      if (--*budget < 0) {
        break;
      }
      [children addObject:[[ArcAccessibilityTreeNode alloc]
                              initArcWithNode:child
                                       budget:budget]];
    }
    _children = children;
  }
  return self;
}

- (NSArray*)children {
  return _children ?: @[];
}

#include "arc/gen/stubs/ArcAccessibilityTreeNode.inc"

@end

// The selectors are declared on the class itself in the generated header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcWebContents (Input)

// runtime-observations.md 11.2: Blink's key event types, DOM code and key
// strings and a Windows virtual key code, sent to the widget of the frame
// with that accessibility tree id.
- (BOOL)sendKeyEvent:(ArcKeyEventData*)keyEvent treeId:(NSString*)treeId {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || ![keyEvent isKindOfClass:[ArcKeyEventData class]]) {
    return NO;
  }
  blink::WebInputEvent::Type type = KeyEventType(keyEvent.eventType);
  content::RenderFrameHost* frame = FrameForTreeId(contents, treeId);
  if (type == blink::WebInputEvent::Type::kUndefined || !frame ||
      !frame->IsRenderFrameLive()) {
    return NO;
  }
  BOOL escape = [keyEvent.domCode isEqualToString:@"Escape"] ||
      [keyEvent.key isEqualToString:@"Escape"] ||
      keyEvent.windowsVirtualKeyCode == 27;
  if (escape && self.isFullscreen &&
      (type == blink::WebInputEvent::Type::kRawKeyDown ||
       type == blink::WebInputEvent::Type::kKeyDown ||
       type == blink::WebInputEvent::Type::kKeyUp)) {
    if (type != blink::WebInputEvent::Type::kKeyUp) {
      [self exitFullscreen];
    }
    return YES;
  }
  content::RenderWidgetHost* widget = frame->GetRenderWidgetHost();
  if (!widget) {
    return NO;
  }
  input::NativeWebKeyboardEvent event(
      type, blink::WebInputEvent::kNoModifiers, base::TimeTicks::Now());
  ui::DomCode code =
      ui::KeycodeConverter::CodeStringToDomCode(base::SysNSStringToUTF8(keyEvent.domCode));
  event.dom_code = static_cast<int>(code);
  event.dom_key = ui::KeycodeConverter::KeyStringToDomKey(
      base::SysNSStringToUTF8(keyEvent.key));
  event.native_key_code = ui::KeycodeConverter::DomCodeToNativeKeycode(code);
  event.windows_key_code = keyEvent.windowsVirtualKeyCode;
  std::u16string text = base::SysNSStringToUTF16(keyEvent.key);
  if ((type == blink::WebInputEvent::Type::kChar ||
       type == blink::WebInputEvent::Type::kKeyDown) &&
      text.size() == 1) {
    event.text[0] = text[0];
    event.unmodified_text[0] = text[0];
  }
  // Blink drops key events for a page without focus; automation types into
  // the page whether or not it is the window's first responder. Chromium keeps
  // a newly committed widget's input router inactive while paint holding shows
  // the previous page, but this API targets the committed document.
  arc::ActivateInputRouterForProgrammaticInput(widget);
  widget->Focus();
  widget->ForwardKeyboardEvent(event);
  return YES;
}

// runtime-observations.md 12.4: an array holding the root, children nested.
// The tree exists only while accessibility is on for the contents; the first
// call turns it on and returns an empty array until the renderer has sent it.
- (NSArray<ArcAccessibilityTreeNode*>*)accessibilityTreeForTreeId:(id)treeId {
  content::WebContents* contents = self.arc_webContents;
  content::RenderFrameHost* frame =
      contents ? FrameForTreeId(contents, treeId) : nullptr;
  if (!frame) {
    return @[];
  }
  AccessibilityModeHolder::CreateForWebContents(contents);
  AccessibilityModeHolder::FromWebContents(contents)->EnsureTree();
  ui::AXTreeManager* manager = ui::AXTreeManager::FromID(frame->GetAXTreeID());
  ui::AXNode* root = manager ? manager->GetRoot() : nullptr;
  if (!root) {
    return @[];
  }
  int budget = kMaxTreeNodes;
  return @[ [[ArcAccessibilityTreeNode alloc] initArcWithNode:root
                                                       budget:&budget] ];
}

// runtime-observations.md 12.4: an ArcAccessibilityActionData, an NSNumber
// (ax::mojom::Action) or a Chromium action name such as "doDefault".
- (BOOL)performAccessibilityAction:(id)accessibilityAction
                            treeId:(id)treeId
                            nodeId:(int)nodeId {
  content::WebContents* contents = self.arc_webContents;
  content::RenderFrameHost* frame =
      contents ? FrameForTreeId(contents, treeId) : nullptr;
  id value = nil;
  std::optional<ax::mojom::Action> action =
      ActionFromArgument(accessibilityAction, &value);
  if (!frame || !action) {
    return NO;
  }
  ui::AXActionHandlerBase* handler =
      ui::AXActionHandlerRegistry::GetInstance()->GetActionHandler(
          frame->GetAXTreeID());
  if (!handler) {
    return NO;
  }
  ui::AXActionData data;
  data.action = *action;
  data.target_tree_id = frame->GetAXTreeID();
  data.target_node_id = nodeId;
  if ([value isKindOfClass:[NSString class]]) {
    data.value = base::SysNSStringToUTF8(value);
  }
  handler->PerformAction(data);
  return YES;
}

// runtime-observations.md 12.4 (Q93): the app asks for this contents to be
// Chromium's foreground, focused tab; it selects the tab in its own UI.
- (BOOL)activateTab:(NSError**)error {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || self.arc_isClosed || !self.arc_browser) {
    if (error) {
      *error = [NSError
          errorWithDomain:ArcErrorDomain
                     code:0
                 userInfo:@{
                   NSLocalizedDescriptionKey :
                       contents && !self.arc_isClosed ? @"No browser"
                                                      : @"Contents closed"
                 }];
    }
    return NO;
  }
  NSView* view = contents->GetNativeView().GetNativeNSView();
  if (view.window && !view.isHiddenOrHasHiddenAncestor) {
    contents->Focus();
  }
  DispatchTabActivated(contents);
  return YES;
}

- (void)setAccessibilityOverrideActive:(BOOL)accessibilityOverrideActive {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return;
  }
  AccessibilityModeHolder::CreateForWebContents(contents);
  AccessibilityModeHolder::FromWebContents(contents)->SetOverride(
      accessibilityOverrideActive);
}

@end
#pragma clang diagnostic pop
