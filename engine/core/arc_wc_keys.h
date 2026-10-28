#ifndef ARC_CORE_ARC_WC_KEYS_H_
#define ARC_CORE_ARC_WC_KEYS_H_

namespace input {
struct NativeWebKeyboardEvent;
}  // namespace input

namespace arc {

// Offers a key-down the page did not consume to the app's main menu, after
// the current event finishes dispatching (spec-questions.md Q137-Q139).
// Returns whether the event was passed on.
bool ForwardUnhandledKeyToMainMenu(const input::NativeWebKeyboardEvent& event);

}  // namespace arc

#endif  // ARC_CORE_ARC_WC_KEYS_H_
