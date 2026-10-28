#import "arc/core/arc_wc_keys.h"

#import <AppKit/AppKit.h>

#import "arc/core/arc_stub_support.h"
#include "components/input/native_web_keyboard_event.h"
#include "third_party/blink/public/common/input/web_input_event.h"

namespace arc {

namespace {

// Stock hands over Shift-Space and arrows but not typed characters or Esc
// (integration report 009, finding 2). AppKit marks arrows, function keys,
// Home/End and Page Up/Down with NSEventModifierFlagFunction.
// TODO(arc-alive): spec-questions.md Q144 (exact rule).
bool MayBeKeyEquivalent(NSEvent* event) {
  constexpr NSEventModifierFlags kFlags =
      NSEventModifierFlagCommand | NSEventModifierFlagControl |
      NSEventModifierFlagOption | NSEventModifierFlagShift |
      NSEventModifierFlagFunction;
  return (event.modifierFlags & kFlags) != 0;
}

}  // namespace

bool ForwardUnhandledKeyToMainMenu(const input::NativeWebKeyboardEvent& event) {
  if (event.skip_if_unhandled ||
      event.GetType() != blink::WebInputEvent::Type::kRawKeyDown) {
    return false;
  }
  NSEvent* ns_event = event.os_event.Get();
  if (!ns_event || ns_event.type != NSEventTypeKeyDown ||
      !MayBeKeyEquivalent(ns_event)) {
    return false;
  }
  ArcPostToMain(^{
    [NSApp.mainMenu performKeyEquivalent:ns_event];
  });
  return true;
}

}  // namespace arc
