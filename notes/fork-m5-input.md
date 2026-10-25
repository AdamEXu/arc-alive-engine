# Fork m5 input: Q108, Q91, Q92, Q93

Materials: spec/ (v5, runtime-observations.md 12.4), upstream Chromium 156 at /Volumes/T9/chromium/src, the repo. Compile-checked only (`scripts/compile_one.sh` for both engine files, `clang -fsyntax-only` for the host file). Nothing built or run.

## What changed (my files)

- New `engine/core/arc_wc_page_events.{h,mm}`: `arc::AttachPageEventReporter(contents, owner)`. A `WebContentsUserData` observer that
  - installs an isolated-world script (`ISOLATED_WORLD_ID_CHROME_INTERNAL`, global `__arcAlivePageEvents`, non-enumerable) into every committed cross-document navigation's frame (and into existing frames at attach). Capture-phase passive listeners on window: `click` (every DOM click, incl. the implicit submit click; right clicks produce none), `input` in text-like inputs (text, search, url, email, tel, password, number), textareas and contenteditable (value = whole value / `innerText`), `keydown` outside editables (value = `KeyboardEvent.key`, skipped while composing), document `selectionchange` (non-empty and changed only; value = selected text), `copy` (selection) and `paste` (`text/plain`). Events are queued in the renderer (cap 1000).
  - fetches the queue with a synchronous `ExecuteJavaScriptInIsolatedWorld` call (promise results are NOT awaited by that API: `LocalFrameMojoHandler::JavaScriptExecuteRequestInIsolatedWorld` passes `PromiseResultOption::kDoNotWait`, so no long-poll) on every frame of the primary page after each input event ack of raw key down, key down, char, key up and mouse up (from any frame widget, OOPIFs included) and after `OnTextSelectionChanged`. One round at a time; requests during a round cause one more round. No timers, so idle cost is zero; no console output or DevTools session.
  - maps each document's local element numbers to per-renderer-process ids (`RenderProcessHost` user data counter, `DocumentUserData` map), so one element keeps one id, ids are small, grow per process and do not reset on navigation.
  - sets `inputEvent` through the public setter inside `arc_emit:` (declared in a category, implemented in arc_web_contents.mm), JSON `{"<kind>":{"id":n,"value":"..."}}`; `click` carries `"value":""` (see questions).
- `engine/core/arc_wc_input.mm`:
  - Q92: `accessibilityTreeForTreeId:` returns `NSArray<ArcAccessibilityTreeNode*>*`: `@[root]`, `@[]` for an unknown frame or before the renderer sent the tree (still enables web-contents accessibility on first call).
  - Q91: `performAccessibilityAction:` also accepts `NSString` Chromium action names (`ui::MaybeParseAXEnum<ax::mojom::Action>`, e.g. `doDefault`, `focus`, `setValue`); unknown names return NO.
  - Q93: `activateTab:` (category `ArcWebContents (Input)`): NO plus an `ArcErrorDomain` error when the contents is closed or has no browser; otherwise focuses the page if its view is in a window and not hidden, and broadcasts `tabs.onActivated` `{tabId, windowId}` (SessionTabHelper tab id and window id, the window id being the ArcBrowser session id set by `SetExtensionWindowForTab`) when that window's activated tab changes. Returns YES. Visibility is not forced (it follows the host view, as everywhere else).
- New `tests/host/scenario_input.m`, host group `input`.

## Edits you must apply in files I do not own

### engine/BUILD.gn (sources of arc_core, next to `"core/arc_wc_input.mm",`)

```
    "core/arc_wc_page_events.h",
    "core/arc_wc_page_events.mm",
```

Deps already present for what it uses (content, chrome/common, extensions/browser are used by other engine files); add `//extensions/browser` only if the link complains.

### engine/core/arc_web_contents.mm

1. Include, with the other `arc/core` imports:

```
#import "arc/core/arc_wc_page_events.h"
```

2. `WebContentsBridge` constructor, after `ObserveHelpers();`:

```
    arc::AttachPageEventReporter(web_contents, owner);
```

3. `PageInputObserver`: delete the whole `OnInputEvent(...)` override (the per-key and per-mouse-down `arc_reportInput:` calls; the reporter replaces them) and make `OnInputEventAck` report every consumed keyboard event including `kChar`:

```
  void OnInputEventAck(const content::RenderWidgetHost& host,
                       blink::mojom::InputEventResultSource source,
                       blink::mojom::InputEventResultState state,
                       const blink::WebInputEvent& event) override {
    if (arc::IsShuttingDown() ||
        state != blink::mojom::InputEventResultState::kConsumed ||
        !blink::WebInputEvent::IsKeyboardEventType(event.GetType())) {
      return;
    }
    [owner_ arc_keyConsumed:static_cast<const blink::WebKeyboardEvent&>(event)];
  }
```

   The class comment becomes: `// Reports keys the page consumed to didConsumeKey: (runtime-observations.md 12.4).`

4. Delete `- (void)arc_reportInput:(const char*)kind value:(const std::string*)value;` (declaration near line 308), its implementation and the `_inputEventId` ivar.

5. In `arc_keyConsumed:` replace the `NSUInteger type = ...` lines and drop the `TODO(arc-alive): spec-questions.md Q108` line above the method:

```
  NSUInteger type = static_cast<NSUInteger>(event.GetType()) -
                    static_cast<NSUInteger>(blink::WebInputEvent::Type::kRawKeyDown);
```

   (Blink order: 0 raw key down, 1 key down, 2 key up, 3 char.) Key code (`native_key_code`, the NSEvent keyCode) and the NSEventModifierFlags mapping stay.

### tests/host/scenario_wc_core.m (would not compile with the new header)

Line ~891 in the accessibility step:

```
        root = [contents accessibilityTreeForTreeId:tree].firstObject;
```

The existing wc_core check `inputEvent reports the key press as {"input":{"id":n,"value":"x"}}` should still pass through the new path (key on the body, not a field). Its `didConsumeKey:` check reads only the key code.

### tests/host/run_all.sh

Add the group `input` to the default list (e.g. after `wc_core`).

## Host group `input` (checks)

On a local http.server page with a full-viewport button, fields, a contenteditable, a paragraph, a form and a link:
1. typing `x`, `y` in a field: two `input` events with values `x`, `xy`, same positive id; `didConsumeKey:` with key code 7 and type 3;
2. password field: value `s`, a different id;
3. body: `a` and `ArrowDown` give `input` with the DOM keys, id not the field's; no `didConsumeKey:` for the unhandled `a`;
4. two left clicks on the button (window `sendEvent:`): two `click` events, same id, not the field's;
5. programmatic selection of `hello world`: `selectionchange` with that text;
6. Return in a form field (raw key down, char `\r`, key up): the form submits (title Done) with exactly one `click`;
7. same-site navigation then a key in a field: still reported (ids before/after logged);
8. `accessibilityTreeForTreeId:` returns a one-element array with role `rootWebArea`, `@[]` for an unknown tree id, `noSuchAction` refused, `@"doDefault"` clicks the button;
9. `activateTab:` YES and no error for an open tab, NO with an error for a closed one.

Risks to watch in the first run: step 5 depends on the renderer sending `OnTextSelectionChanged` for a script selection while the page lacks focus (the host window is never key in this session); step 6 depends on the char `\r` from `sendKeyEvent:` triggering implicit submission. If either fails only for that reason, the engine part may still be right.

## TODO / limits

- Documents that never commit a navigation (about:blank iframes filled by script, `document.write` popups) get no listeners.
- A paste or copy started from the app's Edit menu (no input event) is reported at the next input event or selection change, not immediately.
- `tabs.onActivated` is the only tabs event sent by `activateTab:`; `tabs.onHighlighted` / `windows.onFocusChanged` are not. If the Q110 fork changes the extension window id scheme, `DispatchTabActivated` reads the id from `SessionTabHelper::IdForWindowContainingTab`, so it follows `SetExtensionWindowForTab`.

## Proposed spec questions

- `inputEvent` `click`: does stock's JSON carry a `value` key for clicks (and with what), or only `id`? arc-alive sends `"value":""` so a decoder with a required `value` works.
- `inputEvent` `copy` / `paste`: what is `value` (selected text, pasted text, empty)? arc-alive sends the selection for copy and the pasted plain text for paste.
- `inputEvent` `input` for non-text controls (checkbox, radio, range, select, date, color): does stock send anything when their value changes, or for keys pressed while they are focused? arc-alive sends the DOM key for keys on them and nothing for their DOM `input`.
- `inputEvent` across frames: are clicks and inputs inside iframes (same-site and cross-site) reported, with ids from which id space?
