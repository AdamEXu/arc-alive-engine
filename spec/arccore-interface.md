# ArcCore.framework interface specification (Arc 1.170.0; additions through 1.174.3)

Target: `Arc.app` 1.170.0 (build 89123), `ArcCore.framework` 156.0.8078.48 (Chromium branch 8078), universal x86_64 + arm64. Releases 1.171.0 to 1.174.3 (up to `ArcCore.framework` 158.0.8127.89) add a few members, marked `/*since ...*/` and collected in "Releases after 1.170.0" below; a replacement must serve 1.174.3 and should serve every release from 1.170.0 on. This document describes the contract between the Swift app binary `Contents/MacOS/Arc` and `ArcCore.framework`, as needed to build a drop-in replacement framework on upstream Chromium. It contains interface declarations and behavior observed from the app side only. It intentionally contains nothing about how ArcCore implements anything.

## Summary

| Item | Count |
|---|---|
| Symbols exported by ArcCore | 259 (146 `_OBJC_CLASS_$_Arc*`, 105 `_OBJC_METACLASS_$_Arc*`, 8 C functions/data) |
| Symbols the app binds at link time from ArcCore | 67 (63 classes + `ArcErrorDomain`, `CallWithEHFrame`, `arcCategoryEnabledFlag`, `emitTraceEvent`) |
| `Arc*` classes used by the app | 115 of 146 (63 linked directly, 52 reached through return values / callbacks) |
| `Arc*` classes with no evidence of use | 31 (still exported; listed in their areas) |
| Public instance/class methods on `Arc*` classes (excluding properties) | 511 |
| Methods the app sends | 391 (244 with a selector unique to ArcCore, 147 whose selector name is shared with system classes so use is likely but not proven) |
| Public properties | 702, of which 423 are read or written by the app |
| Callback protocols implemented by the app and invoked by ArcCore | 26 protocols, 200 methods (5 of them are property getters on the two DevTools protocol shims); ArcCore references 199 of the 200 |
| Block-registration callbacks (app passes a long-lived block) | 3 (`setBreadcrumbCallback:`, `setDumpWithoutCrashingCallback:`, `setOnWebContentsCloseDebugLogCallback:`) plus per-call completion blocks |
| ArcCore enums known by name (from Swift metadata) | 23 (values known only for the AI enums) |
| ArcCore Obj-C protocols needed by NSApp | 2 (`CrAppProtocol`, `CrAppControlProtocol`, implemented by the app's `NSApplication` subclass) |

### Per-area size and complexity

"Wrapper" means the API maps closely onto one upstream Chromium concept and a replacement is mostly glue. "Custom" means Arc-specific behavior that upstream Chromium does not have.

| Area | Classes (used) | Methods used / total | Props used / total | Callbacks | Assessment |
|---|---|---|---|---|---|
| Application lifecycle | 7 (7) | 50 / 60 | 36 / 47 | 11 | Heavy integration. Embedding the browser process inside a host-owned `NSApplication`, feature toggles, profile management, termination protocol. Mostly Chromium concepts but the embedding itself is the hardest part. |
| Browser windows, side panel, tab groups, restore | 12 (7) | 32 / 36 | 23 / 55 | 23 | Medium. `Browser` + session restore wrapper; tab groups are delegated back to the app (custom). |
| Web contents | 18 (12) | 72 / 98 | 70 / 113 | 67 | Heavy. Large surface over `WebContents`/`WebContentsDelegate` (wrapper), plus custom pieces: KVO state, freezing votes, top-band colour sampling, pane hosting, stylesheet/colour-filter injection, chat/artifact bridges. |
| UI surfaces (menus, dialogs, permissions) | 14 (10) | 12 / 15 | 23 / 59 | 0 | Medium wrapper over Chromium's dialog/permission/infobar models, rendered by the app. |
| Navigation | 7 (6) | 14 / 15 | 16 / 21 | 9 | Thin wrapper (`NavigationController`, `WebContentsObserver`, `NavigationThrottle`). |
| Media / PiP | 4 (3) | 18 / 22 | 5 / 10 | 20 | Medium wrapper (`MediaSession`, PiP); auto-PiP rules are custom. |
| Profiles, prefs, search engines, cookies, Boosts | 8 (7) | 61 / 73 | 38 / 45 | 21 | Medium to heavy. Profile, prefs, TemplateURLService, bookmarks, favicons, content settings are wrappers; Effects (Boosts) and the artifact/chat/product channels are custom. |
| Autocomplete | 5 (3) | 0 / 5 (+1 on `ArcBrowser`) | 13 / 29 | 0 | Thin wrapper (`AutocompleteController`). |
| History | 8 (7) | 9 / 21 | 23 / 59 | 1 | Thin wrapper (`HistoryService`, `TopSites`, site engagement). |
| Downloads | 2 (2) | 19 / 21 | 0 / 1 | 5 | Medium wrapper (`DownloadManager`), filename decision delegated to app. |
| Extensions | 6 (5) | 18 / 19 | 20 / 36 | 10 | Medium to heavy: extension system with toolbar/popup UI hosted by the app. |
| Bookmarks and import | 4 (3) | 1 / 3 (+ several on context/app) | 21 / 25 | 7 | Medium wrapper (`ImporterHost`/external process importer). |
| Autofill / passwords | 4 (4) | 7 / 7 | 4 / 4 | 0 | Thin wrapper over password manager / autofill save prompts. |
| AI and content extraction | 21 (19) | 36 / 57 | 32 / 84 | 0 | Heavy custom. Arc ML service in a helper process, external libraries, command-bar ranking training. Candidate for stubbing. |
| Accessibility | 2 (1) | 0 / 2 (+5 on `ArcWebContents`) | 5 / 12 | 1 | Medium wrapper (`BrowserAccessibilityState`, AX tree snapshot). |
| DevTools, Boost IDE, tracing | 6 (6) | 34 / 35 | 5 / 5 | 16 | Medium. DevTools hosting and CDP client are wrappers; Boost IDE bridge is custom but tiny. |
| Notifications | 3 (3) | 4 / 4 | 30 / 30 | 0 (+2 `ArcNotificationCenter`) | Medium wrapper (`NotificationPlatformBridge` delegated to app). |
| URL loading / network | 5 (2) | 0 / 7 (+2 on app/context) | 11 / 15 | 5 | Thin wrapper (`SimpleURLLoader`). |
| Metrics, crash keys, performance | 10 (8) | 4 / 11 | 48 / 52 | 4 | Medium custom (histogram snapshotting into fixed fields, crash-key forwarding, battery saver). |

## How this was derived (and how far to trust it)

- Class, method, property, protocol and type-encoding data come from the Obj-C metadata of both binaries (arm64 slices), parsed with a small Mach-O reader and cross-checked against `ipsw class-dump`. Method type encodings in ArcCore carry only `@` for objects; full object types are available for properties and for the protocol methods (the app binary carries extended type encodings for every `Arc*` protocol it adopts).
- "Used by the app" means the selector appears in the app's `__objc_selrefs` and is reached from app code (a scan of `bl` calls into the app's `objc_msgSend` stubs). `[U]` marks selectors that exist only on ArcCore classes; `[U?]` marks selectors that the app sends but which also exist on system classes (for example `stop`, `close`, `title`), so the app may be sending them to something else. Treat `[U?]` on a used class as "implement it".
- Block parameter signatures marked `/*site*/` come from the block literals the app builds at the call site of that selector. Types marked `/*inf*/` are inferred from names, call-site context or the matching callback protocol; they are not in the metadata.
- Nullability is not encoded in Obj-C metadata. Where the app's Swift key paths show an Optional (for example `ArcWebContents.themeColor`, `rootBackgroundColor`, `favicon`, `backForwardList`, `ArcBrowser.browserCreateParams`), the replacement must allow nil. Everywhere else assume "nullable unless obviously a value type", because unannotated headers import into Swift as implicitly unwrapped and the app was compiled against those. See open-questions.md.
- Behavior notes come from the app side: call order inside Swift functions, strings and log messages next to call sites, which classes the app constructs, which blocks it passes. Nothing here describes ArcCore internals.

## Legend for the declarations below

```
[U]          app sends this selector (selector unique to ArcCore)
[U?]         app sends a selector with this name, but the name also exists on system classes
[-]          no evidence the app uses it (still exported; implement if cheap)
[U: get,set] property getter and/or setter used (a trailing ? has the same meaning as [U?])
[internal]   C++-typed member visible in metadata, not callable from Swift, not part of the contract
/*site*/     block type recovered from the app call site
/*inf*/      inferred type
```

All classes are plain `NSObject` subclasses with no adopted protocols (as compiled). The Swift side imports them through Clang, so selector names, arities and primitive types are binding: the app's `objc_msgSend` call sites hard-code them. Object parameter classes and nullability are not binding at the ABI level but are binding semantically.

## Cross-cutting rules

- Threading: assume every call from the app arrives on the main thread, and deliver every delegate method, completion block and KVO notification on the main thread. Chromium's browser UI thread on macOS is the main thread, the ADK wrappers are UI-side code, and the app ships its own main-thread checker. This cannot be proven statically for every call site (see open questions), but nothing in the app suggests it hops threads before calling ArcCore. Treat completion blocks as asynchronous: never call them re-entrantly from inside the method that received them.
- Completion blocks: call each completion exactly once. Several "update" blocks (`update:`, `partialResultCallback:`, `subscribe:...notification:`) are called zero or more times before the completion. Blocks passed to `set...Callback:` are retained for the process lifetime.
- Errors: methods that end in `error:` and return BOOL or an object follow Cocoa conventions (Swift imports them as `throws`). Errors should use domain `ArcErrorDomain`. Error codes are not visible statically.
- Identity: `isEqual:` and `hash` are overridden on most handle classes (`ArcBrowserContext`, `ArcWebContentsNavigationController`, `ArcSessionID`, ...). Two wrappers for the same underlying Chromium object must compare equal and hash equally; the Swift side stores them in sets and dictionaries.
- Value classes the app constructs (must keep the listed initializers and settable properties): `ArcBrowserApplicationConfiguration`, `ArcBrowserApplication`, `ArcWebContentsConfiguration`, `ArcURLLoadConfiguration`, `ArcHistoryQueryOptions`, `ArcSearchEngine`, `ArcCookie`, `ArcColor`, `ArcHSLAMatrix`, `ArcKeyEventData`, `ArcSessionID`, `ArcTabGroupResult`, `ArcTabGroupInfo`, `ArcTracingConfiguration`, `ArcCpuInfo`, and all AI model/input classes (`ArcAIServiceConfiguration`, `ArcAIInferenceConfiguration`, `ArcAIInferenceModel`, `ArcAIDistilBertClassifier`, `ArcNomicEmbedTextModel`, `ArcNomicEmbedTextItem`, `ArcCommandBarRankingModel`, `ArcCommandBarRankingInput`, `ArcCommandBarRankingCandidate`, `ArcCommandBarRankingExample`).
- Bridging: arrays returned to Swift are force-cast to `[ArcX]` (the app contains the "NSArray element failed to match the Swift Array Element type" trap for `ArcBackForwardListItem`, `ArcExtensionInfo`, `ArcCookie`, `ArcSearchEngine`, `ArcAdhocHistogramSample`, ...). Arrays must contain exactly the documented class, never `NSNull`.
- KVO: see the web contents area. Properties marked `// KVO-observed by app` must be KVO compliant. Observed at runtime 2026-10-24 (runtime-observations.md §7.4): the app registers 26 key paths per `ArcWebContents` with `.new | .initial`; the engine updates them through the public setters (automatic KVO), on the main thread, also when the value is unchanged.
- Delegate and observer lifetime, observed at runtime 2026-10-24 (runtime-observations.md §7.8, §7.12): ArcCore holds all observed delegates and observers unretained (no retain, no Obj-C weak reference); `ArcWebContents` wrappers are unique per tab and stay valid after `webContents:didCloseWithSessionID:` (the app still calls `navigationController`/`thumbnailsGenerator` on them); `ArcSessionID` and `ArcDownloadItem` wrappers are fresh objects per crossing.
- Threading exception, observed at runtime 2026-10-24 (runtime-observations.md §7.2): `-[ArcBrowserApplication tracingController]` and `-[ArcTracingController setDelegate:]` are called from a Swift concurrency thread.

## Releases after 1.170.0 (1.171.0 to 1.174.3)

Added in spec handoff v12 (2026-11-25). The Browser Company shipped nine more releases after 1.170.0; testers run 1.174.x, so a drop-in engine has to work under 1.174.3 (build 91540) and should work under every release from 1.170.0 on. Everything in this section comes from static analysis of the official release archives (Obj-C metadata of the app and the framework, the app's call sites into ArcCore, the app's delegate implementations, framework strings and the public C headers ArcCore ships in `Resources/arc/services/`). No engine code was read. Evidence: runtime-observations.md section 19. Open points: open-questions.md, "Spec-side questions (handoff v12)".

### Releases and bundled engine

| Arc | Build | ArcCore `CFBundleShortVersionString` (Chromium) | Compatibility version the app requires | Symbols the app binds from ArcCore |
|---|---:|---|---|---:|
| 1.170.0 | 89123 | 156.0.8078.48 | 8078.0.48 | 67 |
| 1.171.0 | 89666 | 156.0.8078.74 | 8078.0.74 | 67 |
| 1.172.0 | 90280 | 157.0.8103.39 | 8103.0.39 | 67 |
| 1.172.1 | 90370 | 157.0.8103.39 | 8103.0.39 | 67 |
| 1.172.2 | 90755 | 157.0.8103.51 | 8103.0.51 | 67 |
| 1.173.1 | 90936 | 157.0.8103.79 | 8103.0.79 | 67 |
| 1.174.0 | 91305 | 158.0.8127.37 | 8127.0.37 | 59 |
| 1.174.1 | 91404 | 158.0.8127.37 | 8127.0.37 | 59 |
| 1.174.2 | 91442 | 158.0.8127.37 | 8127.0.37 | 59 |
| 1.174.3 | 91540 | 158.0.8127.89 | 8127.0.89 | 59 |

`CFBundleVersion` is the last two components (for example `8127.89`). The framework's install name, bundle identifier, minimum macOS (13.0), bundle layout and `Libraries/` file list are unchanged across all ten. Linking consequences are in boot-and-process-model.md section 1.

### Interface changes

"Must" means a drop-in engine has to provide it under the listed releases: the app either binds the symbol at launch or sends the selector from its ADK wrapper without a `respondsToSelector:` check, so a missing method is an unrecognized-selector crash when that path runs. "Optional" means no release's app references it. Version tags in the class blocks below use `/*since 1.171.0*/` and so on.

| # | Since | Change | Mark |
|---|---|---|---|
| 1 | 1.171.0 | `-[ArcAIService loadCompactBertClassifier:configFilePath:maximumTokenCount:completion:]` | Must |
| 2 | 1.171.0 | `-[ArcAIService isCompactBertClassifierLoaded:]` | Must |
| 3 | 1.171.0 | `-[ArcAIService getCompactBertClassificationFor:completion:]` | Must |
| 4 | 1.171.0 | `-[ArcBrowserApplication stringFeatureValue:]` | Must |
| 5 | 1.171.0 | `-[ArcBrowserContextExtensions installExtensionFromWebstoreWithDetails:unattended:completion:]` (the older `installExtensionFromWebstore:unattended:completion:` is still used too) | Must |
| 6 | 1.171.0 | `ArcImportDelegate` lock-dialog callback replaced: the app implements `didImportLockDialogShow:completion:` and no longer implements `didImportLockDialogShow:withDialogBody:completion:` | Must (engine side: never send the old selector to a 1.171.0+ app) |
| 7 | 1.171.0 | New class `ArcImportLockDialogData` (`dialogTitle`, `dialogBody`, `confirmButtonCaption`) | Must only if the engine sends the callback of row 6; the app does not link the class or call its getters |
| 8 | 1.171.0 | `-[ArcLocalState addBrowserPolicyChangeCallback:error:]`, `-[ArcLocalState removeBrowserPolicyChangeCallback:error:]` | Optional (no release's app references them) |
| 9 | 1.173.1 | `-[ArcWebContents claimForBrowserUse:]` | Must |
| 10 | 1.173.1 | `-[ArcWebContents releaseFromBrowserUse:]` | Must |
| 11 | 1.174.0 | `-[ArcWebContents pasteText:completion:]` | Optional (exported by ArcCore 1.174.x, not referenced by the app) |
| 12 | 1.174.0 | The app stops binding 8 classes and sending 26 selectors of the command-bar ranking and nomic-embed APIs | Keep them: still bound by 1.170.0 to 1.173.1 (launch fails without them); unused by 1.174.x |

No method or property that existed in 1.170.0 changed its selector, arity or type encoding, no exported symbol was removed, and no other callback protocol the app implements changed. 1.172.0, 1.172.1, 1.172.2, 1.174.1, 1.174.2 and 1.174.3 have the same ArcCore interface as the release before them.

### Behavior of the additions

Threading and completion rules are the cross-cutting ones above: calls arrive on the main thread, deliver every completion exactly once, asynchronously, on the main thread.

**Compact-Bert classifier (rows 1 to 3).** A second on-device text classifier next to the DistilBert one, in the `ArcAIService (Extensions)` category, used through three Swift `async` wrappers (`loadCompactBertClassifier(_:)`, `isCompactBertClassifierLoaded()`, `classifyCompactBert(input:)`; the Swift type is `LocalCompactBertClassifier`).

```objc
@interface ArcAIService (Extensions) /*since 1.171.0*/
[U]    - (void)loadCompactBertClassifier:(NSString *)modelFilePath configFilePath:(NSString *)configFilePath maximumTokenCount:(int)maximumTokenCount completion:(void (^)(NSInteger status))completion;
[U]    - (void)isCompactBertClassifierLoaded:(void (^)(BOOL loaded, NSInteger status))completion;
[U]    - (void)getCompactBertClassificationFor:(NSString *)input completion:(void (^)(NSArray *classification, NSInteger status))completion;
@end
```

- Argument and block types are from the app's call sites; parameter names come from the C API header ArcCore ships (`ai_service.mojom-c_api.h` gains `AIService_LoadCompactBertClassifier(handle, model_file_path, config_file_path, maximum_token_count, callback)`, `AIService_IsCompactBertClassifierLoaded` and `AIService_GetCompactBertClassificationFor(handle, input, callback)`, with the same result types as the DistilBert calls: `AIServiceError`, `AIErrorOrLoaded`, `AIErrorOrClassification`).
- Both paths are file-system paths the app takes from `URL.path`; the app bundle ships no model files, so they point at downloaded files. `status` is an `AIServiceError` value, `classification` has the element type of `getClassificationFor:classifier:completion:`. The status values and the stub policy are those of the DistilBert methods (`loadClassifier:completion:`, `isClassifierLoaded:completion:`, `getClassificationFor:classifier:completion:`): a replacement without the ML service can answer `isCompactBertClassifierLoaded:` with NO and fail the other two with an error status. Whether the app tolerates that is open question Q145.

**`stringFeatureValue:` (row 4).**

```objc
[U]    - (NSString *)stringFeatureValue:(NSUInteger /*ArcFeature*/)feature; /*since 1.171.0*/
```

- The getter that pairs with `setStringFeatureValue:value:`. Synchronous. The app bridges the result with `String`'s unconditional bridge, so nil reaches Swift as `""` and is safe.
- Return the value most recently passed to `setStringFeatureValue:value:` for that raw value in this process (string flags 27 `chromium-enabled-features` and 28 `chromium-disabled-features`, runtime-observations.md 9.2), and nil for a value never set. The flag table that drives the setter did not change shape in 1.171.0 to 1.174.3.
- The only code that sends it is the `ADKApplication` method that wraps it; no call to that method was found statically, so which raw values the app asks for, and when, is open (Q143).

**Web Store install with details (row 5).**

```objc
[U]    - (void)installExtensionFromWebstoreWithDetails:(NSString * /*extension id, inf*/)extensionId unattended:(BOOL)unattended completion:(void (^)(NSString *extensionId, NSUInteger result, NSInteger detail1, NSInteger detail2, NSInteger detail3, NSInteger detail4))completion; /*since 1.171.0*/
```

- Same contract as `installExtensionFromWebstore:unattended:completion:` (first argument a Swift `String`, `result` an `ArcExtensionInstallResult`), with four extra integers in the completion. Both app call paths pass `unattended` YES, as all four call paths of the older method do. The block bridges a nil string to `""`.
- 1.171.0 also added five analytics attribute names next to each other in the app: `extensions.sandboxUnpackFailureReason`, `extensions.crxCopyInitialFailure`, `extensions.crxCopyInitialWin32Error`, `extensions.crxCopyFallbackResult`, `extensions.crxCopyFallbackWin32Error`. The four integers are most likely these install diagnostics (Chromium's sandboxed-unpacker failure reason and CRX file-copy results; the Win32 values cannot occur on macOS). Until Q144 is settled, pass 0 for each detail when the install succeeds or the value does not apply, and Chromium's unpacker failure reason in the first detail when unpacking fails. Confidence: low for the mapping.
- Both selectors are sent from the app's `BrowserContext` abstraction (one requirement each), so implement both.

**Import lock dialog (rows 6 and 7).**

```objc
@interface ArcImportLockDialogData : NSObject /*since 1.171.0; exported, not linked by the app*/
[-]            @property (nonatomic, readonly) NSString *dialogTitle;
[-]            @property (nonatomic, readonly) NSString *dialogBody;
[-]            @property (nonatomic, readonly) NSString *confirmButtonCaption;
@end
// ArcCore-internal: initWithImportLockDialogData: (takes a C++ struct of three UTF-16 strings), not part of the contract

@protocol ArcImportDelegate
- (void)didImportLockDialogShow:(ArcImportLockDialogData *)data completion:(void (^)(BOOL proceed))completion; // since 1.171.0; replaces the method below
- (void)didImportLockDialogShow:(NSString *)title withDialogBody:(NSString *)body completion:(void (^)(BOOL))completion; // 1.170.0 only
@end
```

- `ADK.ImportDelegate` in 1.171.0 to 1.174.3 implements only the new method. Like the 1.170.0 method (runtime-observations.md 12.6), it logs, ignores the data object and calls the completion with NO synchronously, inside the call. Sending the old selector to these apps raises an unrecognized-selector exception.
- Rule for an engine that serves 1.170.0 and later: when the import needs the source browser to quit, send `didImportLockDialogShow:completion:` if the delegate responds to it, otherwise `didImportLockDialogShow:withDialogBody:completion:` if it responds to that, otherwise behave as if the answer was NO. Treat NO as cancel for that profile, as before. Fill the data object with the title, body and confirm-button caption of Chromium's own import lock dialog (the old callback carried the first two); the app does not read them, so their wording is not checked.

**Browser-policy change callbacks (row 8).**

```objc
[-]    - (id)addBrowserPolicyChangeCallback:(id /*block, signature not in metadata*/)callback error:(NSError **)error; /*since 1.171.0*/
[-]    - (BOOL)removeBrowserPolicyChangeCallback:(id /*token returned above*/)token error:(NSError **)error; /*since 1.171.0*/
```

- Same shape as `addPrefChangeCallback:callback:error:` / `removePrefChangeCallback:error:`: register a block to run when the managed browser policies change (the values `getBrowserPolicy:error:` reports), get back a token, remove by token. No release's app sends either selector, and the framework's metadata does not record the block's parameters. Implement only if cheap; a stub can return a fresh token object and YES.

**Claim and release for browser use (rows 9 and 10).**

```objc
[U]    - (BOOL)claimForBrowserUse:(NSError **)error;   /*since 1.173.1*/
[U]    - (BOOL)releaseFromBrowserUse:(NSError **)error; /*since 1.173.1*/
```

- Each is wrapped by a Swift `throws` method of the app's `WebContentChromium` type (two requirements of its `WebContent` protocol). NO becomes a thrown Swift error (a nil error is tolerated and becomes a generic one); YES returns normally. Nothing else in the wrappers touches the contents.
- The stock framework holds three messages for this feature: "already claimed for browser use", "not claimed for browser use" and "browser use helper is not found". Read together with the BOOL-and-error shape, the contract is most likely a per-contents exclusive claim (confidence: medium): claim succeeds once, a second claim fails until a release, release fails when there is no claim, and either fails when the contents cannot be driven. "Browser use" is the agentic browsing feature (the app gained a `browserUseSafetyReport` analytics field in 1.174.x and has had `browse-for-me-enabled` / `browse-for-me-pip-enabled` flags since 1.170.0).
- What a claim changes in the contents (visibility and occlusion, throttling, freezing votes, input routing, lifetime while hidden or archived) is not visible statically, and no call site of the two protocol requirements was resolved, so when the app claims is open too (Q142). Minimum implementation: track a per-contents flag, return YES on claim when unclaimed and on release when claimed, otherwise NO with an `ArcErrorDomain` error, and drop the claim when the contents closes. Keep the contents' visibility and lifetime under the app's normal control.

**`pasteText:completion:` (row 11).**

```objc
[-]    - (void)pasteText:(NSString * /*inf*/)text completion:(id /*block, signature not in metadata*/)completion; /*since 1.174.0*/
```

- Exported, not referenced by 1.174.0 to 1.174.3. Optional.

**Ranking and nomic-embed APIs (row 12).** 1.174.0 and later bind 59 symbols from ArcCore (55 classes plus the four C symbols) instead of 67; the eight classes no longer bound are `ArcCommandBarRankingCandidate`, `ArcCommandBarRankingExample`, `ArcCommandBarRankingInput`, `ArcCommandBarRankingModel`, `ArcCommandBarRankingResult`, `ArcCommandBarRankingTensor`, `ArcNomicEmbedTextItem` and `ArcNomicEmbedTextModel`, and the app stops sending `loadCommandBarRanking:completion:`, `rankCommandBar:candidates:completion:`, `trainCommandBarRanking:completion:`, `evaluateCommandBarRanking:completion:`, `loadNomicEmbedText:completion:`, `nomicEmbed:completion:` and the property getters and initializers of those classes (26 selectors). ArcCore 1.174.x still exports all of them. An engine that also serves 1.170.0 to 1.173.1 must keep exporting the eight classes with their initializers.

## C-level symbols

| Symbol | Kind | Used by | Declaration (reconstructed) and notes |
|---|---|---|---|
| `ArcErrorDomain` | data (`NSString *const`) | app | `extern NSErrorDomain const ArcErrorDomain;` Read once through a Swift global accessor. |
| `CallWithEHFrame` | function | app | `void CallWithEHFrame(void (^block)(void));` The app's `NSApplication` subclass calls it from its event-dispatch overrides: it sets its own "handling send event" flag, calls `CallWithEHFrame` with a block that forwards to `super`, releases the block, then restores the flag. Same contract as Chromium's `base::apple::CallWithEHFrame`: run the block synchronously inside a frame that stops Obj-C exceptions from unwinding through it. |
| `arcCategoryEnabledFlag` | function | app | `const unsigned char *arcCategoryEnabledFlag(const char *category);` (argument passed through from the caller; return value is a pointer the app caches in a global and dereferences as a byte before every trace emission). Same shape as Chromium's `TRACE_EVENT_API_GET_CATEGORY_GROUP_ENABLED`: the pointed-to byte must stay valid for the process lifetime and become non-zero while the category is being traced. |
| `emitTraceEvent` | function | app | 7 arguments: a `char` phase code, an `NSString *` event name, an integer (0 at one call site), a pointer-sized value supplied by the caller, then three nullable `NSString *` values (argument names/values). Called only when the enabled byte is non-zero. Exact parameter meaning is an open question; it is Swift's bridge into Chromium `TRACE_EVENT*` macros. |
| `ChromeMain` | function | helper apps (not the app) | `int ChromeMain(int argc, const char **argv);` Standard Chromium entry point. The four "Aperitif" helpers link it directly; the four standard helpers `dlopen` `../../../../ArcCore` and `dlsym` it. See boot-and-process-model.md. |
| `ChromeAppModeStart_v8` | function | `Helpers/app_mode_loader` | Chromium app-shim entry point (`int ChromeAppModeStart_v8(const app_mode::ChromeAppModeInfo *)`). Not used by the app binary. |
| `ChromeWebAppShortcutCopierMain` | function | none found | Chromium web-app shortcut copier entry point. Exported only. |
| `SetLogMessageHandler` | function | none found | Exported only. Not referenced by the app or helpers. |

## Enums and option types

Swift metadata in the app names these imported (`__C`) types from ArcCore. Raw values are not present in the app binary except where noted; each is `NSInteger`/`NSUInteger`-backed (it appears as `q`/`Q` in type encodings). Parameter mapping is inferred from names and call sites.

| Type | Kind | Where it appears (inferred) |
|---|---|---|
| `ArcBrowserType` | enum | `getBrowserContext:type:`, `loadBrowserContext:type:completion:`, `createBrowserContext:...type:...`, `ArcBrowser.type`, `didCloseBrowser:...ofType:`. Browsers: 0 normal, 1 Little Arc, 2 engine-created. Contexts: 0 regular profile, 1 its off-the-record (incognito) context (runtime-observations.md 9.4) |
| `ArcSessionRestorationPolicy` | enum | `ArcBrowserApplicationConfiguration` `sessionRestorationPolicy:` |
| `ArcResultCode` | enum | probably the return of `-[ArcBrowserApplication initialize:]` |
| `ArcTerminateDecision` | enum | `tryToTerminate:` return and block argument (app asserts "Unknown ArcCore terminate decision" on unexpected values) |
| `ArcFeature` | enum | `isFeatureEnabled:`, `setFeatureEnabled:enabled:`, `setStringFeatureValue:value:`, `setIntFeatureValue:value:`. Raw values, the app flag behind each and startup values: runtime-observations.md 9.2 |
| `ArcWebContentsState` | enum | `ArcWebContents.state` |
| `ArcWebContentsVisibility` | enum | `ArcWebContents.visibility` |
| `ArcFreezingVoteType` | enum | `emitFreezingVote:`: 1 keep running, 0 freeze (runtime-observations.md 10.8) |
| `ArcNavigationDirection` | enum | navigation (exact member unknown) |
| `ArcPermissionRequestType` | enum | `ArcPermissionRequest.type` (app file `ADK/ArcPermissionRequestType+Utils.swift`, has an "Unhandled ArcPermissionRequestType" fallback). Arc's own numbering 0 to 27, asserts at 28 or more; table in runtime-observations.md 10.6 |
| `ArcPermissionResponseType` | enum | completion value of `webContents:willAskForPermission:withRequests:withQuietUIReason:completion:`. Chromium `PermissionAction` numbering; the app sends 0 Allow, 2 Not Now (dismiss), 3 at once when `quietUIReason` is non-zero (runtime-observations.md 11.5) |
| `ArcContentSettingsType` | enum | `getContentSettingForOrigin:withContentSettingType:`, `setContentSettingsForOrigin:withContentSettingTypes:...`. Arc's own numbering 0 to 36 (not Chromium's `ContentSettingsType`); table in runtime-observations.md 10.13 |
| `ArcSiteSetting` | enum | `...withSiteSetting:`, `ArcSiteSettingInfo`. 0 = no rule, 1 allow, 2 block (confirmed from app writes, 11.5); 3 ask presumably as Chromium `ContentSetting` |
| `ArcDevToolsDisplayStyle` | enum | `webContentsDevTools:displayAs:`. 3 docked right; probably 0 closed, 1 undocked, 2 left, 3 right, 4 bottom (the app's own position enum; unconfirmed, 11.5) |
| `ArcDevToolsInspectMode` | enum | `webContentsDevTools:inspectModeDidChange:` |
| `ArcExtensionInstallResult` | enum | second argument of the extension install completion blocks. App tests 0 = success only; `webstore_install::Result` numbering fits (10.19) |
| `ArcImportType` | enum | `ArcImportSource.type`, `ArcImportSourceProfile.type`. Same numbering as the source id: 2 Chrome, 3 Firefox, 4 Safari, 6 Edge, 7 Brave, 8 Vivaldi, 9 Opera, 10 Opera GX, 11 Arc (runtime-observations.md 12.6) |
| `ArcImportSourceID` | enum | import source identifiers: 2 Chrome, 3 Firefox, 4 Safari, 5/6 Edge (app sends 6), 7 Brave, 8 Vivaldi, 9 Opera, 10 Opera GX, 11 Arc, 12 Safari exported data (11.5) |
| `ArcImportSourceProfileLoadAccess` | enum | integer in the `loadImportSourceProfiles:completion:` block: 0 complete (array required), 1 restricted (nil = empty; Full Disk Access prompt), other = failure (11.5) |
| `ArcImportCategoryType` | option set (struct) | `import:withCategories:...`, `didImportCategoryStart:withCategory:`. 0x1 history, 0x2 bookmarks and favicons, 0x4 cookies, 0x8 passwords, 0x10 search engines, 0x20 home page, 0x40 autofill form data, 0x80 extensions, 0x100 payments, 0x200 recent history, 0x400 not recent history, 0x800 session commands (runtime-observations.md 12.6) |
| `ArcNavigationAction.navigationDisposition`, policy return, `didCreateNewWebContent:` disposition | integer | Arc's own disposition numbering 0 to 11 (fatal error at 12 or more); the policy return is a disposition, 0 = do not navigate; 9 split view, 10 Little Arc window (10.5, 14.2) |
| `ArcNavigationAction.navigationType` | integer | 0 to 4 (fatal error at 5 or more): link, form, back/forward, reload, other (10.5) |
| `ArcSecureContext.state` | integer | 0 none, 1 secure, 2 insecure; asserts at 3 or more (10.7); plain http on ordinary origins presumably 2 (11.2) |
| `ArcKeyEventData.eventType` | integer | 0 raw key down, 1 key down, 2 key up, 3 char; `domCode` / `key` are DOM `code` / `key` strings (11.2) |
| `ArcURLLoadConfiguration.method`, `.cachePolicy` | integer | method 0 GET, 1 HEAD, 2 POST, 3 PUT; cache policy 0 default, 1 bypass cache (11.4) |
| `getBrowserPolicy:` `browserPolicy` | integer | 0 to 8, nine Dia enterprise policies (table in 11.4); nil when unset |
| `ArcNotification.type`, `.priority` | integer | `message_center::NotificationType` 0 to 5; priority = message_center priority + 2 (0 min to 5 system) (11.6) |
| favicon `iconTypes` | bit mask | 1 favicon, 2 touch, 4 touch precomposed, 8 web manifest; the app passes 1 and 15 (11.5) |
| `pipFeatureStateChanged:` feature, `pipPlaybackStateChanged:` | integer | Arc's PiP feature enum 0 to 10 and playback state 0 to 2 (table in 11.3) |
| `ArcCookie.sameSite` | integer | `net::CookieSameSite` + 1: 0 unspecified, 1 none, 2 lax, 3 strict (10.11) |
| `ArcSearchEngine.status` | integer | Chromium active status: 0 unspecified, 1 active, 2 deactivated; app-added engines must report 1 (10.15) |
| `ArcDownloadItem.currentState` | integer | Chromium `DownloadState` + 1 (10.17) |
| media session state, camera, microphone, available actions | integer / index set | Chromium media session mojom values (10.8); `getMediaContentTypes:` holds `MediaAudioVideoState` values (11.3) |
| `ArcWebContents.tabTraits` | index set | 0 unknown, 1 media recording, 2 tab capturing, 3 audio playing, 4 audio muting, 5 to 9 device connections, 10 PiP playing, 11 desktop capturing, 12 VR, 13 WebRTC connected, Arc's own (11.3, 13.6); 1 to 12 are Chromium's tab alerts shifted by one |
| `ArcAdhocHistogramType` | enum | `ArcAdhocHistogramSample.type` |
| `ArcAIServiceType` | enum | AI service; values from the shipped header: Classification 0, Embedding 1, Inference 2, NomicEmbedText 3, CommandBarRanking 4 |
| `ArcAIServiceError` | enum | AI completion status; shipped header `AIServiceError`: IllegalState 0, InvalidParameter 1, NotImplemented 2, NotInitialized 3, AlreadyInitialized 4, InvalidLibraryPath 5, LibraryNotFound 6, LibraryMissingRequiredSymbols 7, CannotDownloadModel 8, ModelNotLoaded 9, OtherError 10 (the C API adds None = -1) |

The framework also ships two generated headers that are part of its public surface for the AI helper library contract: `Resources/arc/services/ai/public/mojom/ai_service.mojom-{bridge,c_api}.h` and `Resources/arc/services/content_conversion/public/mojom/content_conversion_service.mojom-{bridge,c_api}.h`. They define further enums (`AIEmbeddingSupportedModel`, `AIEmbeddingMethod`, `AIInferenceModelType`, `CommandBarRankingTrainingOutcome`, `CommandBarRankingTrainingFailureReason`, `ContentConversionError`, `LinkStyle`, `ConversionStrategy`, `UrlTransformKind`, `MetaTagSelectorKind`) and a C ABI used between ArcCore's AI helper process and an external library whose path the app supplies in `ArcAIServiceConfiguration.libraryPath`. A replacement that keeps the AI features must implement that C ABI side too; the headers are shipped, so they can be read directly.

## Protocols referenced but not visible

- `ArcWebContentsUserActivityDelegate` (type of `ArcWebContents.userActivityDelegate`, weak): the app never sets it.
- The protocol behind `-[ArcWebContents setActionsDelegate:]`: never called by the app.
- The observer protocol for `-[ArcBrowserContext addBookmarkModelObserver:]`: the app calls it, but no matching protocol metadata exists in the app, so the object passed is either a non-conforming `NSObject` that implements the methods informally or a Swift class whose conformance metadata was not emitted. Its method names must be recovered at runtime (open question).
- `-[ArcWebContents setGestureHandler:forGestures:]` and `-[ArcMenuItemModel setDelegate:]`: same situation (app sends them, protocol not visible).

## NSApplication requirements

The app's principal class is `Arc.BrowserApp` (Swift) whose superclass chain is `InstrumentedBrowserApp` then `SentryCrashExceptionApplication` then `NSApplication`. It is not ArcCore's `BrowserCrApplication`. It adopts ArcCore's `CrAppProtocol` (`- (BOOL)isHandlingSendEvent;`) and `CrAppControlProtocol` (`- (void)setHandlingSendEvent:(BOOL)handlingSendEvent;`) and overrides `sendEvent:`, `sendAction:to:from:` and `nextEventMatchingMask:untilDate:inMode:dequeue:`, wrapping dispatch in `CallWithEHFrame`. The replacement framework must accept an `NSApp` that is not its own `NSApplication` subclass, as long as it conforms to these two protocols, and must not swap `NSApp`'s class.

---

## Application lifecycle, features and process services

Classes: 7 (7 used by the app, 0 exported only). Callback protocols: 2.

### Behavior notes

- There is exactly one `ArcBrowserApplication` per process. The Swift wrapper (`ADK.ADKApplication`, source `ADK/ADK.swift`) builds it inside `initialize(applicationSupportFolderURL:arcCoreCommandLineArgsForTest:arcCoreLoggingConfig:machineID:applicationID:features:)`. Observed call order in that one function:
  1. `[[ArcBrowserApplicationConfiguration alloc] init:argc argv:... profilePath:<Application Support folder path> applicationID:... isProduction:... sessionRestorationPolicy:... shouldLoadAllProfilesAtStartup:... quitRunLoopOnTermination:... userDefaultsSuiteName:...]` (the app logs "application support path: " just before).
  2. `[[ArcBrowserApplication alloc] init:<ADKApplication>]` (observed at runtime 2026-10-24: `init:` receives the delegate object, not the configuration).
  3. `setNotificationCenter:` (the `ADKApplication` object, which conforms to `ArcNotificationCenter`).
  4. `setHistogramSamplesDelegate:`.
  5. `initialize:` with the configuration object (observed at runtime 2026-10-24; static analysis had guessed the delegate); returns `NSInteger` 0 on success.
  6. `+[ArcPerformanceController setArcPerformanceObserver:]`, `+[ArcCrashKeysReporter setArcCrashKeysObserver:]` (class methods, process-global observers).
  7. One `setFeatureEnabled:enabled:` call. Its arguments are constants (feature 0, NO); the first static pass linked a `MTLDevice.sparseTextureTier` check to this step, so whether the call is made may depend on the GPU. The rest of the feature set is applied after `run` has started the engine (runtime-observations.md 9.2).
  8. `isEncryptionAvailable`. If it returns NO the app logs "ARCCore encryption is not available on startup. Certain core features like cookies, password manager etc. may not work as expected." and then shows the fatal "Arc needs to close" alert (runtime-observations.md section 1), so this must already be answerable right after `initialize:` and must be YES for a usable app. Existing user data is encrypted with the key in the login-keychain generic password service `Arc Safe Storage`, account `Arc`; the same key also protects the tracked-preference hashes, so using any other key resets protected settings and loses cookies and passwords (runtime-observations.md 9.1).
  9. Sets `NSAppSleepDisabled` in `NSUserDefaults`, then calls `getNonDefaultFlags:` (async, `void (^)(NSArray *)`), then `setAccessibilityObserver:`.
- `run` (returns `NSInteger`) is called from a separate small ADK function. The app's own `main` creates `NSApplication` (principal class `Arc.BrowserApp`), loads `MainMenu.nib` and calls `-[NSApplication run]`. Whether `-[ArcBrowserApplication run]` blocks (owning the run loop) or returns after starting the engine is not decidable statically; see open questions. `didInitializeBrowserProcess`, `didConnectToNetworkProcess` and `didQuitRunLoop` on the delegate bracket the engine lifetime.
- The app treats `createBrowser:...`, `createPopupBrowser:...` and `restoreBrowser:...` as invalid before initialization (Swift-side fatal error "createBrowser called on uninitialized ADKApplication"). The replacement does not need to guard this, but must be fully usable once `initialize:` returned success.
- `tryToTerminate:` is called from the app's quit path (`tryToTerminate()`); it returns an immediate decision (`NSUInteger`, enum `ArcTerminateDecision`) and also takes a block `void (^)(NSUInteger)` that delivers a deferred decision (for example after beforeunload handlers ran). Three app call sites exist. Observed: returns 2 (later), then the block gets 1 (now) asynchronously; the app then lets AppKit terminate the process while `run` is still on the stack, and keeps calling engine getters until exit. Stock Arc leaves Chromium's clean-exit markers set and Local State and profile preferences committed (runtime-observations.md 9.7).
- Profiles are addressed by `directoryBasename` (an `NSString`, for example `Default`, `Profile 1`), plus an `ArcBrowserType` value. `availableBrowserContextAttributes` lists on-disk profiles without loading them (`directoryBasename`, `userVisibleName`, `userColor` with r/g/b/a). `getBrowserContext:type:` is a synchronous lookup of an already loaded profile and may return nil (app logs "Unable to load browser context for profile"). `loadBrowserContext:type:completion:` loads asynchronously and delivers `ArcBrowserContext *`. `createBrowserContext:isHidden:type:completion:error:` returns BOOL/NSError synchronously and delivers the new context asynchronously. `deleteBrowserContext:error:` is synchronous. The app keeps one hidden profile (`isHidden:YES`) for internal use.
- After `didReceiveGPUCrashNotification:withFallbackCount:` the app pulls `getGPULogMessages` (`severity`, `header`, `message`) for diagnostics.
- `getBrowserPolicy:error:` on `ArcLocalState` (reached through `localState`) is read from 5 call sites to evaluate enterprise policy values.
- Debug and support hooks the app installs: `setBreadcrumbCallback:` (`void (^)(ArcBreadcrumb *)`), `setDumpWithoutCrashingCallback:` and `setOnWebContentsCloseDebugLogCallback:` (both `void (^)(NSString *, NSInteger)`). These blocks are retained by ArcCore for the process lifetime and may be called at any time; the app forwards them to Sentry.
- `ArcNotificationCenter` routes web notifications to the app: ArcCore calls `display:` with an `ArcNotification` and `close:` with its id; the app reports user interaction back on the `ArcNotification` object (`didClick:input:`, `didClose:`). See the notifications area.

### Classes

#### `ArcBrowserApplication`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init:`

```objc
@interface ArcBrowserApplication : NSObject
[U: get?]      @property (nonatomic, strong) ArcLocalState *localState;
[U: get?]      @property (nonatomic, readonly) NSString *version;
[U: get]       @property (nonatomic, readonly) ArcTracingController *tracingController;
[-]            @property (nonatomic, readonly) ArcNetworkActivityMonitor *networkActivityMonitor;
[U]    - (NSArray<ArcBrowserContextAttributes *> * /*inf*/)availableBrowserContextAttributes;
[U]    - (void)availableImportSourceProfiles:(void (^)(NSArray *) /*site*/)importSourceProfiles;
[U]    - (void)availableImportSources:(void (^)(NSArray *) /*site*/)importSources;
[U]    - (void)beginImportSequence;
[U]    - (void)cancelUrlLoad:(ArcURLLoadCancellationToken * /*inf*/)urlLoad;
[U]    - (ArcAIService * /*inf*/)createAIService:(NSError ** /*inf*/)aIService;
[U]    - (ArcBrowser *)createBrowser:(ArcBrowserContext *)context withDelegate:(nullable id<ArcBrowserDelegate>)delegate forWindow:(NSString *)windowIdentifier; // observed at runtime 2026-10-24: delegate passed as nil (set later with setDelegate:), third argument is the window identifier string, not an NSWindow
[U]    - (BOOL)createBrowserContext:(NSString * /*userVisibleName*/ /*inf*/)browserContext isHidden:(BOOL)hidden type:(NSUInteger /*ArcBrowserType*/ /*inf*/)type completion:(void (^)(ArcBrowserContext *) /*site*/)completion error:(NSError ** /*inf*/)error;
[U]    - (nullable ArcBrowser *)createPopupBrowser:(ArcBrowserContext *)context withDelegate:(nullable id<ArcBrowserDelegate>)delegate; // observed at runtime 2026-10-24: used for Little Arc windows (type 1), delegate nil, returned nil once
[U]    - (NSArray<ArcBrowserApplicationDebugProperty *> * /*inf*/)debugProperties;
[U]    - (BOOL)deleteBrowserContext:(NSString * /*directoryBasename*/ /*inf*/)browserContext error:(NSError ** /*inf*/)error;
[U]    - (id)devToolsWebSocketDebugURL;
[U]    - (void)disableAccessibility;
[U]    - (void)enableAccessibilityForScreenReader;
[U]    - (void)endImportSequence;
[U]    - (void)ensureBasicAccessibilityEnabled;
[U]    - (id)frameForDisplayId:(NSInteger)displayId error:(NSError ** /*inf*/)error;
[U]    - (id)getBase64EncodedEncryptionKey;
[U]    - (ArcBrowserContext * /*inf*/)getBrowserContext:(NSString * /*directoryBasename*/ /*inf*/)browserContext type:(NSUInteger /*ArcBrowserType*/ /*inf*/)type;
[U]    - (id)getEnterpriseDeviceID;
[U]    - (NSArray<ArcGPULogMessage *> * /*inf*/)getGPULogMessages;
[U]    - (id)getHistogramsJSON;
[U]    - (void)getNonDefaultFlags:(void (^)(NSArray *) /*site*/)nonDefaultFlags;
[U?]   - (id)init;
[U?]   - (instancetype)init:(id<ArcBrowserApplicationDelegate>)delegate; // observed at runtime 2026-10-24: argument is ADK.ADKApplication, the delegate (static inference had it swapped with initialize:)
[U?]   - (NSInteger /*ArcResultCode, 0 = success*/)initialize:(ArcBrowserApplicationConfiguration *)configuration; // observed at runtime 2026-10-24
[U?]   - (BOOL)isEncryptionAvailable;
[U?]   - (BOOL)isFeatureEnabled:(NSUInteger /*ArcFeature*/ /*inf*/)featureEnabled;
[U]    - (void)loadBrowserContext:(NSString * /*directoryBasename*/ /*inf*/)browserContext type:(NSUInteger /*ArcBrowserType*/ /*inf*/)type completion:(void (^)(ArcBrowserContext *) /*site*/)completion;
[U]    - (void)loadImportSourceProfiles:(NSInteger)importSourceProfiles completion:(void (^)(NSArray *, NSInteger, NSError *) /*site*/)completion;
[U]    - (ArcURLLoadCancellationToken * /*inf*/)loadUrl:(ArcURLLoadConfiguration * /*inf*/)url withDelegate:(id<ArcURLLoadDelegate> /*inf*/)delegate;
[-]    - (void)quit;
[U]    - (void)restoreBrowser:(id)browser withSessionID:(ArcSessionID * /*inf*/)sessionID browserCreatedCallback:(void (^)(ArcBrowser *) /*site*/)browserCreatedCallback finishedCallback:(void (^)(ArcBrowser *) /*site*/)finishedCallback;
[U?]   - (NSInteger)run;
[U]    - (void)setAccessibilityObserver:(id<ArcAccessibilityObserver> /*inf*/)accessibilityObserver;
[-]    - (void)setAllFlagsToDefault:(id /*block: signature unknown*/)default_;
[U]    - (void)setArtifactAllowedScriptSources:(id)artifactAllowedScriptSources;
[U]    - (void)setBlockLists:(id)blockLists;
[U]    - (void)setBreadcrumbCallback:(void (^)(ArcBreadcrumb *) /*site*/)breadcrumbCallback;
[U]    - (void)setDumpWithoutCrashingCallback:(void (^)(NSString *, NSInteger) /*site*/)dumpWithoutCrashingCallback;
[U?]   - (void)setExcludedDomains:(id)excludedDomains;
[U]    - (void)setFeatureEnabled:(NSUInteger /*ArcFeature*/ /*inf*/)featureEnabled enabled:(BOOL)enabled;
[-]    - (void)setFreeMemoryTargetOnCriticalMemoryPressure:(NSUInteger)criticalMemoryPressure;
[U]    - (void)setHistogramSamplesDelegate:(id<ArcHistogramSamplesDelegate> /*inf*/)histogramSamplesDelegate;
[U]    - (void)setIntFeatureValue:(NSUInteger /*ArcFeature*/ /*inf*/)intFeatureValue value:(NSInteger)value;
[U?]   - (void)setNotificationCenter:(id<ArcNotificationCenter> /*inf*/)notificationCenter;
[U]    - (void)setOnWebContentsCloseDebugLogCallback:(void (^)(NSString *, NSInteger) /*site*/)webContentsCloseDebugLogCallback;
[U]    - (void)setStringFeatureValue:(NSUInteger /*ArcFeature*/ /*inf*/)stringFeatureValue value:(NSString * /*inf*/)value;
[U]    - (void)showTaskManager;
[U]    - (NSString *)stringFeatureValue:(NSUInteger /*ArcFeature*/)feature; /*since 1.171.0; see "Releases after 1.170.0"*/
[U]    - (NSUInteger /*ArcTerminateDecision*/)tryToTerminate:(void (^)(NSUInteger) /*site*/)terminate; // observed at runtime 2026-10-24: returned 2 (later), block then called asynchronously with 1 (now); values match NSApplicationTerminateReply
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browserApplication`, `browserApplicationDelegate`

#### `ArcBrowserApplicationConfiguration`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init:argv:profilePath:applicationID:isProduction:sessionRestorationPolicy:shouldLoadAllProfilesAtStartup:quitRunLoopOnTermination:userDefaultsSuiteName:`

```objc
@interface ArcBrowserApplicationConfiguration : NSObject
[-]            @property (nonatomic, readonly) NSUInteger applicationID;
[-]            @property (nonatomic, readonly) int argc;
[-]            @property (nonatomic, readonly) NSArray *argv;
[-]            @property (nonatomic, readonly) NSString *profilePath;
[-]            @property (nonatomic, readonly) BOOL isProduction;
[-]            @property (nonatomic, readonly) NSUInteger sessionRestorationPolicy;
[-]            @property (nonatomic, readonly) BOOL shouldLoadAllProfilesAtStartup;
[-]            @property (nonatomic, readonly) BOOL quitRunLoopOnTermination;
[-]            @property (nonatomic, readonly) NSString *userDefaultsSuiteName;
[U]    - (id)init:(int)init argv:(id)argv profilePath:(id)profilePath applicationID:(NSUInteger)applicationID isProduction:(BOOL)production sessionRestorationPolicy:(NSUInteger)sessionRestorationPolicy shouldLoadAllProfilesAtStartup:(BOOL)startup quitRunLoopOnTermination:(BOOL)termination userDefaultsSuiteName:(id)userDefaultsSuiteName;
@end
```
- Values the app passes (runtime-observations.md 7.3, 9.3): `argc`/`argv` the process's own arguments, unchanged; `profilePath` the Application Support folder (`~/Library/Application Support/Arc`); `applicationID` 0 (the engine adds `--bcny-app-id=<applicationID>` to its command line, seen on every helper); `isProduction` always YES; `sessionRestorationPolicy` 0; `userDefaultsSuiteName` nil in Arc (non-nil only in Dia builds started with `--user-data-dir`); `shouldLoadAllProfilesAtStartup` and `quitRunLoopOnTermination` not yet known.
- No effect of `isProduction` or `sessionRestorationPolicy` is observable from the app. With a nil suite name the only user-defaults domain in play is the app's standard one.

#### `ArcBrowserApplicationDebugProperty`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcBrowserApplicationDebugProperty : NSObject
[U: get?]      @property (nonatomic, readonly) NSString *name;
[U: get?]      @property (nonatomic, readonly) NSString *value;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `property`, `initWithDebugProperty:`

#### `ArcLocalState`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcLocalState : NSObject
[-]    - (id)addBrowserPolicyChangeCallback:(id /*block, signature not in metadata*/)callback error:(NSError **)error; /*since 1.171.0*/
[-]    - (BOOL)removeBrowserPolicyChangeCallback:(id)token error:(NSError **)error; /*since 1.171.0*/
[-]    - (id)addPrefChangeCallback:(id)prefChangeCallback callback:(id /*block: signature unknown*/)callback error:(NSError ** /*inf*/)error;
[-]    - (id)getBoolean:(id)boolean error:(NSError ** /*inf*/)error;
[U]    - (id)getBrowserPolicy:(NSUInteger)browserPolicy error:(NSError ** /*inf*/)error;
[-]    - (id)getDictionary:(id)dictionary error:(NSError ** /*inf*/)error;
[-]    - (id)getInteger:(id)integer error:(NSError ** /*inf*/)error;
[-]    - (id)getList:(id)list error:(NSError ** /*inf*/)error;
[-]    - (id)getString:(id)string error:(NSError ** /*inf*/)error;
[-]    - (BOOL)removePrefChangeCallback:(id)prefChangeCallback error:(NSError ** /*inf*/)error;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `localState`, `initWithLocalState:`

#### `ArcCpuInfo`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init`

```objc
@interface ArcCpuInfo : NSObject
[-]            @property (nonatomic, readonly) NSString *brand;
[U: get?]      @property (nonatomic, readonly) NSString *vendor;
[U: get?]      @property (nonatomic, readonly) NSString *architecture;
[U: get?]      @property (nonatomic, readonly) NSInteger type;
[U: get?]      @property (nonatomic, readonly) NSInteger family;
[U: get?]      @property (nonatomic, readonly) NSInteger model;
[U: get]       @property (nonatomic, readonly) NSInteger stepping;
[U: get]       @property (nonatomic, readonly) NSInteger extModel;
[U: get]       @property (nonatomic, readonly) NSInteger extFamily;
[U: get]       @property (nonatomic, readonly) NSUInteger armPartNumber;
[U: get]       @property (nonatomic, readonly) unsigned char armImplementer;
[U: get]       @property (nonatomic, readonly) unsigned char isHypervisorActive;
[U: get]       @property (nonatomic, readonly) unsigned char hasBMI2;
[U: get]       @property (nonatomic, readonly) unsigned char hasMMX;
[U: get]       @property (nonatomic, readonly) unsigned char hasSSE;
[U: get]       @property (nonatomic, readonly) unsigned char hasSSE2;
[U: get]       @property (nonatomic, readonly) unsigned char hasSSE3;
[U: get]       @property (nonatomic, readonly) unsigned char hasSSSE3;
[U: get]       @property (nonatomic, readonly) unsigned char hasSSE41;
[U: get]       @property (nonatomic, readonly) unsigned char hasSSE42;
[U: get]       @property (nonatomic, readonly) unsigned char hasPOPCNT;
[U: get]       @property (nonatomic, readonly) unsigned char hasAVX;
[U: get]       @property (nonatomic, readonly) unsigned char hasAVX2;
[U: get]       @property (nonatomic, readonly) unsigned char hasFMA3;
[U: get]       @property (nonatomic, readonly) unsigned char hasAESNI;
[U: get]       @property (nonatomic, readonly) unsigned char hasMTE;
[U: get]       @property (nonatomic, readonly) unsigned char hasBTI;
[U?]   - (id)init;
@end
```

#### `ArcGPULogMessage`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcGPULogMessage : NSObject
[U: get?]      @property (nonatomic, readonly) NSInteger severity;
[U: get?]      @property (nonatomic, readonly, copy) NSString *header;
[U: get?]      @property (nonatomic, readonly, copy) NSString *message;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `gpu_log_message`, `initWithGPULogMessage:`

#### `ArcErrorStatus`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcErrorStatus : NSObject
[U: get]       @property (nonatomic, readonly) NSInteger processTerminationStatus;
[U: get]       @property (nonatomic, readonly) int crashedErrorCode;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `error_status`, `initWithErrorStatus:`

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcBrowserApplicationDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.ADKApplication`

```objc
@protocol ArcBrowserApplicationDelegate
@required
- (void)didCreateNewBrowser:(ArcBrowser *)createNewBrowser; // ArcCore sends; app implements
- (void)didCloseBrowser:(NSString *)closeBrowser forBrowserContextID:(ArcBrowserContextID *)browserContextID ofType:(NSInteger)type withRestorationSessionID:(ArcSessionID *)restorationSessionID; // ArcCore sends; app implements
- (void)didConnectToNetworkProcess; // ArcCore sends; app implements
- (void)didInitializeBrowserProcess; // ArcCore sends; app implements
- (void)didReceiveGPUCrashNotification:(int)gPUCrashNotification withFallbackCount:(int)fallbackCount; // ArcCore sends; app implements
- (void)didReceiveGPUInfoUpdate:(BOOL)gPUInfoUpdate; // ArcCore sends; app implements. The app's implementation is empty; observed once per launch with NO, between didInitializeBrowserProcess and didConnectToNetworkProcess
- (void)didQuitRunLoop; // ArcCore sends; app implements. The app's implementation is empty; never observed
- (void)didChangeBrowserContextAttributes:(ArcBrowserContextAttributes *)browserContextAttributes; // ArcCore sends; app implements
- (void)didRequestDevToolsDebugging:(ArcDevToolsConnectionDialog *)devToolsDebugging; // ArcCore sends; app implements
@end
```

#### `@protocol ArcNotificationCenter` <NSObject>

- Implemented on the Swift side by: `ADK.ADKApplication`

```objc
@protocol ArcNotificationCenter
@required
- (void)display:(ArcNotification *)display; // ArcCore sends; app implements
- (void)close:(NSString *)close; // ArcCore sends; app implements
@end
```


---

## Browser windows, side panel, tab groups and session restore

Classes: 12 (7 used by the app, 5 exported only). Callback protocols: 2.

### Behavior notes

- `ArcBrowser` is Chromium's per-window browser object. The app creates one per Arc window with `createBrowser:withDelegate:forWindow:` (passing the hosting `NSWindow`) or `createPopupBrowser:withDelegate:`, and attaches/changes the window with `setWindow:`. The Swift class `ADK.ChromiumBrowser` is the delegate for both `ArcBrowserDelegate` and `ArcBrowserSidePanelDelegate`; it also reads `context`, `type`, `sessionId`, `sidePanel`, `browserCreateParams` and sets `sidePanel.delegate` right after creation.
- Browsers can also be created by ArcCore on its own (for example `window.open` popups or extension-created windows). The app learns about them through `-[ArcBrowserApplicationDelegate didCreateNewBrowser:]` and reads `browserCreateParams` (`initialBounds`, `initialOriginSpecified`, `pipSize`) to size the window. `didCloseBrowser:forBrowserContextID:ofType:withRestorationSessionID:` reports closes (first argument is the browser's identifier string).
- Tabs are created through `createWebContents:` (with an `ArcWebContentsConfiguration`) on either `ArcBrowser` or `ArcBrowserContext`; `takeOwnershipOfWebContents:` moves an existing web contents into a browser. `tryToCloseSkipBeforeUnloadHandlers:callback:` closes the browser asynchronously (`void (^)(NSInteger)`).
- Session restore: `-[ArcBrowserApplication restoreBrowser:withSessionID:browserCreatedCallback:finishedCallback:]` (both blocks `void (^)(ArcBrowser *)`), `canRestoreWebContentsWithSessionId:` / `restoreWebContentsWithSessionId:` (the app constructs `ArcSessionID` with `initWithID:` from a stored integer), `restoreForeignTab:`. Restored tabs come back as `browser:didRestoreWebContents:withSessionId:`.
- Tab groups belong to the app. For the Chrome extension `tabGroups` API ArcCore asks the delegate (`createTabGroupWithSessionIds:...`, `addTabsToGroupWithId:...`, `getAllTabGroupsWithCompletion:` and others). The app answers each by allocating `ArcTabGroupResult` / `ArcTabGroupInfo` with `init` and setting `success`, `error`, `groupId`, `extensionGroupId`, `title`, `color`, `collapsed`, `tabSessionIds`; with no delegate attached the app answers with an error ("No browser delegate"). So these value classes must be app-constructible and mutable.
- Cookies (`getAllCookies:` / `getAllCookies:completion:` deliver `NSArray<ArcCookie *>`; `setCookie:withCookie:` takes an app-built `ArcCookie`), autocomplete (`autocomplete:cursorPosition:preventInlineAutocomplete:startFresh:keyword:error:completion:`) and extension toolbar actions (`executeExtensionAction:`, `pinExtension:`, `moveExtension:targetIndex:`, `triggerExtensionOmniboxInput:inputText:disposition:`) are exposed on the browser because they need a window context.

### Classes

#### `ArcBrowser`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcBrowser : NSObject
[U: get?]      @property (nonatomic, readonly) NSInteger type;
[U: get?]      @property (nonatomic, readonly) ArcBrowserContext *context;
[U: get?,set?] @property (nonatomic, strong) NSString *windowIdentifier;
[U: get]       @property (nonatomic, readonly) ArcBrowserSidePanel *sidePanel;
[U: get]       @property (nonatomic, readonly) ArcBrowserCreateParams *browserCreateParams;
[U: get?]      @property (nonatomic, readonly) ArcSessionID *sessionId;
[U]    - (BOOL)autocomplete:(id)autocomplete cursorPosition:(int)cursorPosition preventInlineAutocomplete:(BOOL)preventInlineAutocomplete startFresh:(BOOL)fresh keyword:(id)keyword error:(NSError **)error completion:(void (^)(ArcAutocompleteResult *, BOOL) /*site*/)completion;
[U]    - (BOOL)canRestoreWebContentsWithSessionId:(ArcSessionID * /*inf*/)sessionId;
[U]    - (ArcWebContents * /*inf*/)createWebContents:(ArcWebContentsConfiguration * /*inf*/)webContents;
[U]    - (void)deleteAutocompleteMatch:(ArcAutocompleteMatch * /*inf*/)autocompleteMatch;
[U]    - (void)executeExtensionAction:(id)extensionAction;
[U?]   - (void)getAllCookies:(void (^)(NSArray *) /*site*/)allCookies;
[U]    - (void)getAllCookies:(id)allCookies completion:(void (^)(NSArray *) /*site*/)completion;
[U]    - (BOOL)isCastEnabled; // read whenever the app opens its command bar; NO until the browser has a live contents, then YES while the Media Router is enabled and no web-modal dialog shows (runtime-observations.md 15.3)
[U?]   - (BOOL)isEqual:(id)equal;
[U?]   - (BOOL)isInitialized;
[U]    - (BOOL)isJavaScriptFromAppleEventsAllowed;
[U]    - (void)moveExtension:(id)moveExtension targetIndex:(NSUInteger)targetIndex;
[U]    - (void)pinExtension:(id)pinExtension;
[U]    - (void)removeCookie:(id)cookie withName:(id)name;
[U]    - (id)restoreForeignTab:(id)foreignTab;
[U]    - (void)restoreWebContentsWithSessionId:(ArcSessionID * /*inf*/)sessionId;
[-]    - (void)saveCookiesToDisk;
[U]    - (void)setCookie:(id)cookie withCookie:(ArcCookie * /*inf*/)cookie_;
[U?]   - (void)setDelegate:(id<ArcBrowserDelegate> /*inf*/)delegate;
[U?]   - (void)setWindow:(NSWindow * /*inf*/)window;
[U]    - (void)showExtensionContextMenu:(NSString * /*inf: extension id*/)extensionContextMenu; // no reply; stock shows a native extension menu at the pointer (runtime-observations.md 10.19)
[U]    - (void)takeOwnershipOfWebContents:(ArcWebContents * /*inf*/)webContents;
[U]    - (void)toggleJavaScriptFromAppleEventsAllowed;
[U]    - (void)triggerExtensionOmniboxInput:(id)triggerExtensionOmniboxInput inputText:(id)inputText disposition:(NSInteger)disposition;
[U]    - (void)tryToCloseSkipBeforeUnloadHandlers:(BOOL)closeSkipBeforeUnloadHandlers callback:(void (^)(NSInteger) /*site*/)callback;
[U]    - (void)unpinExtension:(id)unpinExtension;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browserDelegate`, `nativeBrowser`, `initWithBrowser:`

#### `ArcBrowserCreateParams`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcBrowserCreateParams : NSObject
[-]            @property (nonatomic, readonly) NSString *userTitle;
[-]            @property (nonatomic, readonly) BOOL canResize;
[-]            @property (nonatomic, readonly) BOOL canMaximize;
[-]            @property (nonatomic, readonly) BOOL canFullscreen;
[U: get?]      @property (nonatomic, readonly) CGRect initialBounds;
[U: get]       @property (nonatomic, readonly) BOOL initialOriginSpecified;
[U: get]       @property (nonatomic, readonly) CGSize pipSize;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeCreateParams`, `initWithBrowserCreateParams:`

#### `ArcBrowserSidePanel`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcBrowserSidePanel : NSObject
[U: get?]      @property (nonatomic, readonly) NSString *title;
[U: get?]      @property (nonatomic, readonly) ArcWebContents *webContents;
[U]    - (void)didFinishClosing;
[-]    - (id)getEntryInfoForTabWithSessionId:(NSInteger)tabWithSessionId;
[-]    - (void)requestClose;
[U?]   - (void)setDelegate:(id<ArcBrowserSidePanelDelegate> /*inf*/)delegate;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `sidePanelDelegate`, `nativeSidePanel`, `initWithSidePanel:`

#### `ArcTabGroupInfo`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init`

```objc
@interface ArcTabGroupInfo : NSObject
[U: get?,set?] @property (nonatomic, copy) NSString *groupId;
[U: set]       @property (nonatomic) NSInteger extensionGroupId;
[U: get?,set?] @property (nonatomic, copy) NSString *title; // KVO-observed by app (observed at runtime 2026-10-24)
[U: get?,set?] @property (nonatomic) NSInteger color;
[U: get?,set?] @property (nonatomic) BOOL collapsed;
[U: set]       @property (nonatomic, copy) NSArray *tabSessionIds;
[U?]   - (id)init;
@end
```

#### `ArcTabGroupResult`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init`

```objc
@interface ArcTabGroupResult : NSObject
[U: get?,set?] @property (nonatomic) BOOL success;
[U: get?,set?] @property (nonatomic, copy) NSString *error;
[U: get?,set?] @property (nonatomic, copy) NSString *groupId;
[U: set]       @property (nonatomic) NSInteger extensionGroupId;
[U?]   - (id)init;
@end
```

#### `ArcSessionID`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `initWithID:`

```objc
@interface ArcSessionID : NSObject
[U: get?]      @property (nonatomic, readonly) NSInteger identifier;
[U?]   - (NSUInteger)hash;
[U?]   - (id)initWithID:(NSInteger)iD;
[U?]   - (BOOL)isEqual:(id)equal;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `sessionId`, `initWithSessionId:`

#### `ArcSessionTab`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcSessionTab : NSObject
[-]            @property (nonatomic, readonly) BOOL isPinned;
[-]            @property (nonatomic) int currentNavigationIndex;
[-]            @property (nonatomic, readonly) NSDate *lastActiveTime;
[-]            @property (nonatomic, strong) NSArray *navigations;
[U: get?]      @property (nonatomic, readonly, copy) NSString *groupId;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `session_tab`, `initWithSessionTab:`

#### `ArcBrowserSidePanelEntryInfo`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcBrowserSidePanelEntryInfo : NSObject
[-]            @property (nonatomic) BOOL hasActiveEntry;
[-]            @property (nonatomic, strong) NSString *extensionId;
[-]            @property (nonatomic, strong) ArcWebContents *cachedWebContents;
@end
```

#### `ArcTabGroupProperties`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcTabGroupProperties : NSObject
[U: get?,set?] @property (nonatomic, copy) NSString *title; // KVO-observed by app (observed at runtime 2026-10-24)
[U: get?,set?] @property (nonatomic, strong) NSNumber *color;
[U: get?,set?] @property (nonatomic, strong) NSNumber *collapsed;
[U?]   - (id)init;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `tab_group_properties`, `initWithTabGroupProperties:`

#### `ArcSessionWindow`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcSessionWindow : NSObject
[-]            @property (nonatomic, readonly) NSInteger windowType;
[U: get?]      @property (nonatomic, readonly) NSArray *tabs;
[-]            @property (nonatomic, readonly) int selectedTabIndex;
[-]            @property (nonatomic, readonly) NSDate *lastModified;
[-]            @property (nonatomic, readonly) NSInteger showState;
[-]            @property (nonatomic, readonly) NSArray *tabGroups;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeSessionWindow`, `initWithSessionWindow:`

#### `ArcSessionTabGroup`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcSessionTabGroup : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *groupId;
[U: get?]      @property (nonatomic, readonly, copy) NSString *title;
[U: get?]      @property (nonatomic, readonly) NSInteger color;
[-]            @property (nonatomic, readonly) BOOL isCollapsed;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeSessionTabGroup`, `initWithSessionTabGroup:`

#### `ArcSessionNavigation`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcSessionNavigation : NSObject
[-]            @property (nonatomic, readonly) NSURL *faviconURL;
[-]            @property (nonatomic, readonly) NSURL *virtualURL;
[-]            @property (nonatomic, readonly) NSURL *originalRequestURL;
[-]            @property (nonatomic, readonly) NSURL *referrerURL;
[U: get?]      @property (nonatomic, readonly, copy) NSString *title;
[-]            @property (nonatomic, readonly) BOOL hasPostData;
[U: get?]      @property (nonatomic, readonly) NSDate *timestamp;
[-]            @property (nonatomic, readonly) BOOL isOverridingUserAgent;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `session_navigation`, `initWithSessionNavigation:`

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcBrowserDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.ChromiumBrowser`

```objc
@protocol ArcBrowserDelegate
@required
- (void)browser:(ArcBrowser *)browser didOpenExtensionPopup:(NSString *)openExtensionPopup webContents:(ArcWebContents *)webContents; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser didResizeExtensionPopup:(NSString *)resizeExtensionPopup size:(CGSize)size; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser didCloseExtensionPopup:(NSString *)closeExtensionPopup; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser didUpdateExtensionToolbarAction:(ArcExtensionToolbarAction *)extensionToolbarAction; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser didUpdateExtensionToolbarActions:(NSArray *)extensionToolbarActions; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser didCreateNewWebContents:(ArcWebContents *)createNewWebContents isActive:(BOOL)active; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser didRestoreWebContents:(ArcWebContents *)restoreWebContents withSessionId:(ArcSessionID *)sessionId; // ArcCore sends; app implements. The only announcement of a restored contents: sent on the main thread after `restoreWebContentsWithSessionId:` has returned, with a contents not announced before and already loading its restored entry; the app attaches its delegates inside the call and never loads it (runtime-observations.md 14.1)
- (void)browser:(ArcBrowser *)browser didChangeFullscreenState:(BOOL)fullscreenState initiatedBy:(NSInteger)initiatedBy; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser didAskAbout:(NSString *)askAbout; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser didAskAboutImage:(NSURL *)askAboutImage; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser didRequestExtensionPermissions:(ArcExtensionInfo *)extensionPermissions completion:(void (^)(BOOL))completion; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser createTabGroupWithSessionIds:(NSArray *)sessionIds properties:(ArcTabGroupProperties *)properties completion:(void (^)(ArcTabGroupResult *))completion; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser addTabsToGroupWithId:(NSString *)groupWithId sessionIds:(NSArray *)sessionIds completion:(void (^)(ArcTabGroupResult *))completion; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser removeTabsFromGroupWithSessionIds:(NSArray *)groupWithSessionIds completion:(void (^)(ArcTabGroupResult *))completion; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser updateTabGroupWithId:(NSString *)id_ properties:(ArcTabGroupProperties *)properties completion:(void (^)(ArcTabGroupResult *))completion; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser moveTabGroupWithId:(NSString *)id_ toNewIndex:(NSInteger)newIndex completion:(void (^)(ArcTabGroupResult *))completion; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser getTabGroupWithId:(NSString *)id_ completion:(void (^)(ArcTabGroupInfo *))completion; // ArcCore sends; app implements
- (void)browser:(ArcBrowser *)browser getAllTabGroupsWithCompletion:(void (^)(NSArray *))completion; // ArcCore sends; app implements
- (NSInteger)browser:(ArcBrowser *)browser extensionGroupIdForTabWithSessionId:(NSInteger)tabWithSessionId; // ArcCore sends; app implements
@end
```

#### `@protocol ArcBrowserSidePanelDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.ChromiumBrowser`

```objc
@protocol ArcBrowserSidePanelDelegate
@required
- (void)sidePanel:(ArcBrowserSidePanel *)sidePanel didShow:(ArcWebContents *)show; // ArcCore sends; app implements
- (void)sidePanel:(ArcBrowserSidePanel *)sidePanel didUpdateTitle:(NSString *)title; // ArcCore sends; app implements
- (void)sidePanelWillClose:(ArcBrowserSidePanel *)sidePanelWillClose withAnimation:(BOOL)animation; // ArcCore sends; app implements
- (void)sidePanelWillUnhide:(ArcBrowserSidePanel *)sidePanelWillUnhide; // ArcCore sends; app implements
@end
```


---

## Web contents (tabs): core object, rendering, find, capture, scripting

Classes: 18 (12 used by the app, 6 exported only). Callback protocols: 3.

### Behavior notes

- An `ArcWebContents` wraps one Chromium WebContents (one tab, popup, side panel, devtools frontend or extension popup). The app never links the class symbol; it only receives instances (from `createWebContents:`, delegate callbacks and `clone`).
- Setup order seen in the Swift wrapper `ADK.WebContentChromium` (single init function): `setUIDelegate:`, `devTools.delegate =`, `mediaSession.delegate =`, `setTopBandColorDelegate:`, `navigationController addObserver:`, `boostIDE.delegate =`, with `setNavigationDelegate:` set nearby. Teardown (dealloc) calls `navigationController removeObserver:` and `thumbnailsGenerator removeObserver:`. The app keeps strong references to its delegate objects itself (the Swift wrapper owns both the `ArcWebContents` and the delegate), so holding delegates weakly in the replacement is safe and avoids retain cycles. The one delegate property visible in metadata, `userActivityDelegate`, is declared `weak`.
- The app also uses a second UI delegate class, `ADK.TablessWebContentsUIDelegate`, for web contents that are not tabs.
- View hosting: `nativeView` returns the `NSView` to embed; `createPaneHostView`, `attachToPaneHostView:` and `detachFromPaneHostView:` support moving a contents between host views (split view, peek, little Arc). `setSafeAreaInsets:left:bottom:right:` adjusts insets.
- State: the app builds Swift key paths to these readwrite properties and very likely observes them through KVO / Combine (`publisher(for:)`): `isLoading`, `loadProgress`, `canGoBack`, `canGoForward`, `favicon`, `themeColor`, `rootBackgroundColor`, `isReadyToDisplay`, `hasFocus`, `navigationID`, `zoomLevel`, `visibility`, `state`, `tabTraits`, `blockedResourceCount`, `backForwardList`, `undoableFieldActive`, `freeformTextFieldActive`, `passwordTextFieldActive`, `hadFormOrUserEdits`, `hasDirtyTextField`, `pendingRenderFrameViewportSize`. The replacement must post standard KVO change notifications for them on the main thread. `title`, `url` and `selectedText` are delivered the same way (setter selectors are present).
- Lifetime / freezing: `emitFreezingVote:` returns an `ArcFreezingVoteToken`; the app keeps the token and calls `clearVote` to release it. Many app call sites pair the two around devtools and background work. `discard`, `closeWithForegroundCommitTiming:` and `close` end a contents; `errorStatus` (`processTerminationStatus`, `crashedErrorCode`) is read when the page is unloaded or crashed (app strings: "Web content process crashed", "Web content has been discarded").
- Scripting: `executeJavascript:reason:completion:` (`void (^)(NSString *result, BOOL)`), `insertStylesheet:stylesheet:` / `removeStylesheet:`, `applyColorFilter:` (app-built `ArcHSLAMatrix`), `applyColorScheme:`.
- Find: `find:forward:matchCase:findMatch:completion:` delivers `ArcFindResult` (`numMatches`, `activeMatchOrdinal`); `stopFind`.
- Capture: `captureViewport:`, `captureFullPage:` and `captureRegion:completion:` deliver `NSImage *`; thumbnails are requested with `thumbnailsGenerator requestThumbnail:` and arrive through `ArcWebContentsThumbnailsGeneratorObserver`.
- Colour: `ArcWebContentsTopBandColorDelegate` gets sampled top-band colours (`ArcColor`, `shouldCrossfade`). `ArcColor` and `ArcColor4f` are plain RGBA value objects; the app constructs `ArcColor` with `initWithR:g:b:a:`.
- `ArcWebContentsUIDelegate` (65 methods) is the main inbound channel: new windows/tabs (`didCreateNewWebContent:targetURL:disposition:`), fullscreen and pointer lock, JavaScript dialogs (each with a completion block the app must call exactly once), permission prompts (`willAskForPermission:withRequests:withQuietUIReason:completion:` where the completion returns an `ArcPermissionResponseType`), external protocol, translate, hung renderer, process gone, context menus (return YES to suppress the default menu), autofill save prompts, PDF, WebUI dialogs and the Arc chat/artifact bridges.

### Classes

#### `ArcWebContents`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcWebContents : NSObject
[U]    - (BOOL)claimForBrowserUse:(NSError **)error; /*since 1.173.1*/
[U]    - (BOOL)releaseFromBrowserUse:(NSError **)error; /*since 1.173.1*/
[-]    - (void)pasteText:(NSString * /*inf*/)text completion:(id /*block, signature not in metadata*/)completion; /*since 1.174.0*/
[-]            @property (nonatomic, weak) id<ArcWebContentsUserActivityDelegate> userActivityDelegate;
[U: get]       @property (nonatomic, strong) ArcWebContentsPDFController *pdfController;
[U: get?]      @property (nonatomic, strong) ArcBackForwardList *backForwardList; // KVO-observed by app
[U: get?,set?] @property (nonatomic, copy) NSString *title; // KVO-observed by app (observed at runtime 2026-10-24)
[U: get?,set?] @property (nonatomic, strong) NSURL *url; // KVO-observed by app (observed at runtime 2026-10-24)
[U: get?]      @property (nonatomic, copy) NSString *selectedText; // KVO-observed by app (observed at runtime 2026-10-24)
[U: get?]      @property (nonatomic, strong) NSImage *favicon; // KVO-observed by app
[U: get?]      @property (nonatomic) BOOL isLoading; // KVO-observed by app
[U: get]       @property (nonatomic) double loadProgress; // KVO-observed by app
[U: get?]      @property (nonatomic) BOOL isReadyToDisplay; // KVO-observed by app
[U: get]       @property (nonatomic) int navigationID; // KVO-observed by app
[U: get]       @property (nonatomic) int blockedResourceCount; // KVO-observed by app
[U: get?]      @property (nonatomic) BOOL canGoBack; // KVO-observed by app
[U: get?]      @property (nonatomic) BOOL canGoForward; // KVO-observed by app
[U: get]       @property (nonatomic) BOOL undoableFieldActive; // KVO-observed by app
[U: get]       @property (nonatomic) BOOL freeformTextFieldActive; // KVO-observed by app
[U: get]       @property (nonatomic) BOOL passwordTextFieldActive; // KVO-observed by app
[U: get]       @property (nonatomic) BOOL hadFormOrUserEdits; // KVO-observed by app
[U: get]       @property (nonatomic) BOOL hasDirtyTextField; // KVO-observed by app
[U: get?]      @property (nonatomic) BOOL hasFocus; // KVO-observed by app
[U: get?]      @property (nonatomic, strong) NSString *inputEvent; // KVO-observed by app (observed at runtime 2026-10-24; JSON {"click":{"id":n}} or {"input"|"selectionchange"|"copy"|"paste":{"id":n,"value":"..."}}, id integer, value required (runtime-observations.md 13.1)
[U: get]       @property (nonatomic, strong) NSMutableIndexSet *tabTraits; // KVO-observed by app
[U: get?,set?] @property (nonatomic) NSInteger state; // KVO-observed by app
[U: get?]      @property (nonatomic) NSInteger visibility; // KVO-observed by app
[U: get?]      @property (nonatomic) float zoomLevel; // KVO-observed by app
[U: get?]      @property (nonatomic, strong) ArcColor *themeColor; // KVO-observed by app; set only when Chromium reports a theme color change (after first paint, value differs from last sent), nil when the new page has none; never reset per load (15.4)
[U: get]       @property (nonatomic, strong) ArcColor4f *rootBackgroundColor; // KVO-observed by app
[U: get]       @property (nonatomic) CGSize pendingRenderFrameViewportSize; // KVO-observed by app
[U: get?]      @property (nonatomic, readonly) BOOL isInitialized;
[U: get]       @property (nonatomic, readonly) ArcWebContentsAIAgent *aiAgent;
[U: get]       @property (nonatomic, readonly, /*dynamic*/) ArcWebContentsBoostIDE *boostIDE;
[U: get]       @property (nonatomic, readonly, /*dynamic*/) ArcWebContentsDevTools *devTools;
[U: get?]      @property (nonatomic, readonly, /*dynamic*/) ArcWebContentsMediaSession *mediaSession;
[U: get?]      @property (nonatomic, readonly, /*dynamic*/) ArcWebContentsNavigationController *navigationController;
[U: get]       @property (nonatomic, readonly, /*dynamic*/) ArcWebContentsThumbnailsGenerator *thumbnailsGenerator;
[U: get?]      @property (nonatomic, readonly, /*dynamic*/) ArcSessionID *sessionId;
[U: get]       @property (nonatomic, readonly) NSNumber *diagnosticId;
[U: get]       @property (nonatomic, readonly) BOOL willRunUnloadEvents;
[U: get]       @property (nonatomic, readonly, copy) NSString *rootFrameAccessibilityTreeId;
[U: get]       @property (nonatomic, readonly, copy) NSArray *supportedTranslateLanguages;
[U: get?]      @property (nonatomic, readonly) float deviceScaleFactor;
[U: get]       @property (nonatomic, readonly, copy) NSString *contentsMimeType;
[U: get?]      @property (nonatomic, readonly) float zoomFactor;
[U: get]       @property (nonatomic, readonly) BOOL isScaleFactorOne;
[U: get]       @property (nonatomic, readonly) BOOL isScrollOffsetAtTop;
[U: get,set]   @property (nonatomic) BOOL isBlockingJavascriptPopups;
[U: get]       @property (nonatomic, readonly) int javascriptPopupsDisplayedCount;
[U: get,set]   @property (nonatomic) BOOL disallowDownloads;
[U: get?]      @property (nonatomic, readonly) ArcErrorStatus *errorStatus;
[U]    - (NSArray<ArcAccessibilityTreeNode *> *)accessibilityTreeForTreeId:(id)treeId; // app bridges the result as [ArcAccessibilityTreeNode]; nil reads as empty (runtime-observations.md 12.4)
[U?]   - (BOOL)activateTab:(NSError ** /*inf*/)activateTab;
[U]    - (void)applyColorFilter:(ArcHSLAMatrix * /*inf*/)colorFilter;
[U]    - (void)applyColorScheme:(NSInteger /*inf*/)colorScheme;
[U]    - (void)attachToPaneHostView:(id)paneHostView;
[-]    - (BOOL)audible;
[-]    - (void)basicPrint;
[U]    - (void)bootstrapRendering;
[U]    - (void)bootstrapRenderingComplete;
[U?]   - (void)captureFullPage:(void (^)(NSImage *) /*site*/)fullPage;
[U]    - (void)captureRegion:(CGRect)region completion:(void (^)(NSImage *) /*site*/)completion;
[U]    - (void)captureViewport:(void (^)(NSImage *) /*site*/)viewport;
[U?]   - (BOOL)cast; // opens the engine's Cast dialog for this contents (same as the page menu's Cast...), YES only if this call created it (15.3)
[U]    - (BOOL)clearSiteDataAndReload:(NSError ** /*inf*/)clearSiteDataAndReload;
[U?]   - (ArcWebContents * /*inf*/)clone;
[U?]   - (void)close;
[U]    - (void)closeWithForegroundCommitTiming:(NSInteger)foregroundCommitTiming;
[U]    - (BOOL)consumeExternalProtocolLaunchPermission;
[U]    - (NSView * /*inf*/)createPaneHostView;
[U]    - (void)detachFromPaneHostView:(id)paneHostView;
[U?]   - (void)discard;
[U]    - (ArcFreezingVoteToken * /*inf*/)emitFreezingVote:(NSInteger /*ArcFreezingVoteType*/ /*inf*/)emitFreezingVote;
[-]    - (void)executeJavascript:(id)javascript completion:(id /*block: signature unknown*/)completion;
[U]    - (void)executeJavascript:(id)javascript reason:(id)reason completion:(void (^)(NSString *, BOOL) /*site*/)completion;
[U?]   - (void)exitFullscreen;
[U]    - (void)find:(id)find forward:(BOOL)forward matchCase:(BOOL)matchCase findMatch:(BOOL)match completion:(void (^)(ArcFindResult *) /*site*/)completion;
[-]    - (void)findTextWithDirectives:(id)directives completion:(id /*block: signature unknown*/)completion;
[-]    - (void)hasUnloadHandler:(id /*block: signature unknown*/)unloadHandler;
[U?]   - (NSUInteger)hash;
[U]    - (void)ignoreDisablePiPAttribute:(BOOL)ignoreDisablePiPAttribute;
[U]    - (void)insertStylesheet:(id)stylesheet stylesheet:(id)stylesheet_;
[U?]   - (BOOL)isEqual:(id)equal;
[U?]   - (BOOL)isFullscreen;
[-]    - (BOOL)muted;
[U]    - (NSView * /*inf*/)nativeView;
[U]    - (BOOL)performAccessibilityAction:(id)accessibilityAction treeId:(id)treeId nodeId:(int)nodeId;
[U?]   - (void)print;
[U]    - (void)removeColorFilter;
[U]    - (void)removeColorScheme;
[U]    - (void)removeStylesheet:(id)stylesheet;
[U]    - (void)resetZoomAndScaleFactors;
[U]    - (void)revertTranslation;
[U?]   - (void)save;
[U]    - (BOOL)sendKeyEvent:(ArcKeyEventData * /*inf*/)keyEvent treeId:(NSString * /*inf*/)treeId;
[U]    - (void)setAccessibilityOverrideActive:(BOOL)accessibilityOverrideActive;
[-]    - (void)setActionsDelegate:(id /*ArcWebContentsActionsDelegate, protocol not visible*/ /*inf*/)actionsDelegate;
[U]    - (void)setGestureHandler:(id)gestureHandler forGestures:(NSInteger)gestures;
[U?]   - (void)setMuted:(BOOL)muted;
[U?]   - (void)setNavigationDelegate:(id<ArcWebContentsNavigationDelegate> /*inf*/)navigationDelegate;
[U]    - (void)setSafeAreaInsets:(float)safeAreaInsets left:(float)left bottom:(float)bottom right:(float)right;
[U]    - (void)setTopBandColorDelegate:(id<ArcWebContentsTopBandColorDelegate> /*inf*/)topBandColorDelegate;
[U?]   - (void)setUIDelegate:(id<ArcWebContentsUIDelegate> /*inf*/)uIDelegate;
[U]    - (void)shareThisTab;
[-]    - (BOOL)shareable;
[U]    - (void)showBlockedPopups;
[U]    - (void)showCertificateDialog;
[U]    - (void)showCookiesDialog;
[U]    - (void)skipUserActivationForPiP:(BOOL)piP;
[U?]   - (void)stop;
[U]    - (void)stopFind;
[U]    - (void)stopSharingThisTab;
[U]    - (void)translateToTargetLanguage:(id)targetLanguage;
[U]    - (BOOL)typeText:(id)typeText inFrameWIthAccessibilityTreeId:(id)frameWIthAccessibilityTreeId;
[-]    - (void)viewSource;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `web_contents`, `web_contents_navigation_delegate_bridge`, `web_contents_ui_delegate_bridge`, `web_contents_gesture_handler_bridge`, `web_contents_actions_delegate_bridge`, `web_contents_top_band_color_delegate_bridge`, `userActivityObserver`, `webContentsObserver`, `initWithWebContents:`

#### `ArcWebContentsConfiguration`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init`

```objc
@interface ArcWebContentsConfiguration : NSObject
[U: set?]      @property (nonatomic) BOOL foreground;
[U: set]       @property (nonatomic) BOOL untracked;
[U: set]       @property (nonatomic) BOOL forceDisplayPDFInline;
[U: get,set]   @property (nonatomic) BOOL disallowDownloads;
[U: set]       @property (nonatomic) BOOL disallowAutoplay;
[U: set]       @property (nonatomic) BOOL forceAllowAutoplay;
[U: set]       @property (nonatomic) BOOL disallowContextMenus;
[U: set?]      @property (nonatomic) BOOL transparentBackground;
[U: set]       @property (nonatomic) BOOL initiallyMuted;
[U: set]       @property (nonatomic) BOOL initiallyHidden;
[U: set]       @property (nonatomic) CGSize forcedViewSize;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeWebContentsConfiguration`

#### `ArcWebContentsThumbnailsGenerator`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebContentsThumbnailsGenerator : NSObject
[-]            @property (nonatomic, weak) ArcWebContents *owner;
[U?]   - (void)addObserver:(id<ArcWebContentsThumbnailsGeneratorObserver> /*inf*/)observer;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[U?]   - (void)removeObserver:(id<ArcWebContentsThumbnailsGeneratorObserver> /*inf*/)observer;
[U]    - (BOOL)requestThumbnail:(NSError ** /*inf*/)thumbnail;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `observers`, `thumbnailsGenerator`, `init:forWebContents:`

#### `ArcWebContentsPDFController`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebContentsPDFController : NSObject
[U]    - (BOOL)availablePages:(void (^)(int) /*site*/)pages error:(NSError ** /*inf*/)error;
[U]    - (BOOL)getAvailableTextOn:(int)availableTextOn callback:(void (^)(NSString *) /*site*/)callback error:(NSError ** /*inf*/)error;
[-]    - (BOOL)getBookmarks:(id /*block: signature unknown*/)bookmarks error:(NSError ** /*inf*/)error;
[-]    - (BOOL)hasBookmarks:(id /*block: signature unknown*/)bookmarks error:(NSError ** /*inf*/)error;
[-]    - (BOOL)visiblePages:(id /*block: signature unknown*/)visiblePages error:(NSError ** /*inf*/)error;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `web_contents_pdf_controller`, `initWithWebContentsPDFController:`

#### `ArcFindResult`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcFindResult : NSObject
[U: get]       @property (nonatomic, readonly) NSInteger numMatches;
[U: get]       @property (nonatomic, readonly) NSInteger activeMatchOrdinal;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `initWithFindResult:`

#### `ArcFreezingVoteToken`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcFreezingVoteToken : NSObject
[U]    - (void)clearVote;
[-]    - (const void *)freezing_vote_token;
[-]    - (id)initWithFreezingVoteToken:(void *)freezingVoteToken;
@end
```

#### `ArcKeyEventData`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `initWithEventType:domCode:key:windowsVirtualKeyCode:`

```objc
@interface ArcKeyEventData : NSObject
[-]            @property (nonatomic, readonly) NSUInteger eventType;
[-]            @property (nonatomic, readonly, copy) NSString *domCode;
[U: get?]      @property (nonatomic, readonly, copy) NSString *key;
[-]            @property (nonatomic, readonly) int windowsVirtualKeyCode;
[U]    - (id)initWithEventType:(NSUInteger)eventType domCode:(id)domCode key:(id)key windowsVirtualKeyCode:(int)windowsVirtualKeyCode;
@end
```

#### `ArcColor`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `initWithR:g:b:a:`
- Some members come from ArcCore categories: `(Init)`

```objc
@interface ArcColor : NSObject
[U: get?]      @property (nonatomic, readonly) unsigned char r;
[U: get?]      @property (nonatomic, readonly) unsigned char g;
[U: get?]      @property (nonatomic, readonly) unsigned char b;
[U: get?]      @property (nonatomic, readonly) unsigned char a;
[U]    - (id)initWithR:(unsigned char)r g:(unsigned char)g b:(unsigned char)b a:(unsigned char)a;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `color`, `initWithColor:`

#### `ArcColor4f`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Init)`

```objc
@interface ArcColor4f : NSObject
[U: get?]      @property (nonatomic, readonly) float r;
[U: get?]      @property (nonatomic, readonly) float g;
[U: get?]      @property (nonatomic, readonly) float b;
[U: get?]      @property (nonatomic, readonly) float a;
[U]    - (id)initWithR:(float)r g:(float)g b:(float)b a:(float)a;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `color4f`, `initWithColor4f:`

#### `ArcHSLAMatrix`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `initWithMatrix:`

```objc
@interface ArcHSLAMatrix : NSObject
[-]            @property (nonatomic, readonly) float m0;
[-]            @property (nonatomic, readonly) float m1;
[-]            @property (nonatomic, readonly) float m2;
[-]            @property (nonatomic, readonly) float m3;
[-]            @property (nonatomic, readonly) float m4;
[-]            @property (nonatomic, readonly) float m5;
[-]            @property (nonatomic, readonly) float m6;
[-]            @property (nonatomic, readonly) float m7;
[-]            @property (nonatomic, readonly) float m8;
[-]            @property (nonatomic, readonly) float m9;
[-]            @property (nonatomic, readonly) float m10;
[-]            @property (nonatomic, readonly) float m11;
[-]            @property (nonatomic, readonly) float m12;
[-]            @property (nonatomic, readonly) float m13;
[-]            @property (nonatomic, readonly) float m14;
[-]            @property (nonatomic, readonly) float m15;
[-]            @property (nonatomic, readonly) float m16;
[-]            @property (nonatomic, readonly) float m17;
[-]            @property (nonatomic, readonly) float m18;
[-]            @property (nonatomic, readonly) float m19;
[U?]   - (id)initWithMatrix:(float[20])matrix;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `hslaMatrix`

#### `ArcImage`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcImage : NSObject
[-]            @property (nonatomic, readonly) NSImage *nsImage;
[-]            @property (nonatomic, readonly) BOOL isNull;
[-]            @property (nonatomic, readonly) NSInteger logicalWidth;
[-]            @property (nonatomic, readonly) NSInteger logicalHeight;
[-]    + (id)dangerouslyDecodeFromData:(id)data scale:(float)scale;
[U]    + (void)decodeFromData:(NSData * /*inf*/)data scale:(float)scale completion:(void (^)(ArcImageRep *) /*site*/)completion;
[-]    + (void)decodeFromData:(id)data scale:(float)scale desiredWidth:(NSInteger)desiredWidth desiredHeight:(NSInteger)desiredHeight maxDecodedBytes:(NSUInteger)maxDecodedBytes completion:(id /*block: signature unknown*/)completion;
[U?]   - (id)init;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `image`, `initWithArcImage:`

#### `ArcImageRep`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcImageRep : NSObject
[-]            @property (nonatomic, readonly) BOOL isNull;
[-]            @property (nonatomic, readonly) NSInteger pixelWidth;
[-]            @property (nonatomic, readonly) NSInteger pixelHeight;
[-]    + (id)createFromPixelDataBGRA8888:(NSInteger)pixelDataBGRA8888 height:(NSInteger)height scale:(double)scale rowBytes:(NSUInteger)rowBytes pixelData:(id)pixelData;
[-]    + (id)dangerouslyDecodeFromData:(id)data scale:(float)scale;
[U]    + (void)decodeFromData:(NSData * /*inf*/)data scale:(float)scale completion:(void (^)(ArcImageRep *) /*site*/)completion;
[-]    + (void)decodeFromData:(id)data scale:(float)scale desiredWidth:(NSInteger)desiredWidth desiredHeight:(NSInteger)desiredHeight maxDecodedBytes:(NSUInteger)maxDecodedBytes completion:(id /*block: signature unknown*/)completion;
[-]    - (id)copyPixelDataBGRA8888;
[-]    - (id)encodeToJPEGWithQuality:(float)jPEGWithQuality;
[-]    - (id)encodeToPNGWithMethod:(NSUInteger)pNGWithMethod;
[U?]   - (id)init;
[U]    - (NSImage * /*inf*/)toNSImage;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `imageRep`, `initWithArcImageRep:`

#### `ArcFindTextWithDirectiveResult`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcFindTextWithDirectiveResult : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *directive;
[-]            @property (nonatomic, readonly) BOOL result;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `find_text_with_directive_result`, `initWithFindTextWithDirectiveResult:`

#### `ArcOverscrollBehavior`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcOverscrollBehavior : NSObject
[-]            @property (nonatomic) NSInteger x;
[-]            @property (nonatomic) NSInteger y;
[U?]   - (id)init;
@end
```

#### `ArcOverscrollParams`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcOverscrollParams : NSObject
[-]            @property (nonatomic, strong) ArcOverscrollBehavior *overscrollBehavior;
[U?]   - (id)init;
@end
```

#### `ArcKeyboardAccelerator`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcKeyboardAccelerator : NSObject
[U: get?]      @property (nonatomic, readonly) NSUInteger key;
[-]            @property (nonatomic, readonly) NSUInteger modifiers;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `initWithAccelerator:`

#### `ArcMetaTagEntry`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcMetaTagEntry : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *key;
[U: get?]      @property (nonatomic, readonly, copy) NSString *value;
[-]    - (id)initWithKey:(id)key value:(id)value;
@end
```

#### `ArcMetaTagSelector`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcMetaTagSelector : NSObject
[-]            @property (nonatomic, readonly) NSInteger kind;
[U: get?]      @property (nonatomic, readonly, copy) NSString *value;
[-]    - (id)initWithKind:(NSInteger)kind value:(id)value;
@end
```

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcWebContentsUIDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.WebContentChromium`, `ADK.TablessWebContentsUIDelegate`

```objc
@protocol ArcWebContentsUIDelegate
@required
- (void)webContentsActivate:(ArcWebContents *)webContentsActivate; // ArcCore sends; app implements
- (void)webContentsSelect:(ArcWebContents *)webContentsSelect shouldActivate:(BOOL)activate; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didCloseWithSessionID:(ArcSessionID *)sessionID; // ArcCore sends; app implements. sessionID: the tab-restore id the app later passes to canRestore/restoreWebContentsWithSessionId: (a new id, not the tab's sessionId), or -1 when nothing is restorable (runtime-observations.md 12.1)
- (void)webContents:(ArcWebContents *)webContents didCreateNewWebContent:(ArcWebContents *)createNewWebContent targetURL:(NSURL *)targetURL disposition:(NSInteger)disposition; // ArcCore sends; app implements
- (void)webContentsDidRequestEnterFullscreen:(ArcWebContents *)webContentsDidRequestEnterFullscreen withDisplayId:(NSInteger)displayId requestingOrigin:(NSString *)requestingOrigin; // ArcCore sends; app implements
- (void)webContentsDidRequestExitFullscreen:(ArcWebContents *)webContentsDidRequestExitFullscreen; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangePointerLock:(BOOL)pointerLock requestingOrigin:(NSString *)requestingOrigin; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeStatusText:(NSString *)statusText; // ArcCore sends; app implements
- (BOOL)webContents:(ArcWebContents *)webContents willShowContextMenu:(ArcMenuModel *)showContextMenu withElement:(ArcContextMenuElementInfo *)element; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didSubmitAddressEntry:(ArcAddressEntrySaveRequest *)submitAddressEntry; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didSubmitCredentials:(ArcLoginCredentialsSaveRequest *)submitCredentials; // ArcCore sends; app implements
- (void)webContentsClosingImminent:(ArcWebContents *)webContentsClosingImminent withSessionID:(ArcSessionID *)sessionID; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didSubmitCreditCardInfo:(ArcCreditCardInfoSaveRequest *)submitCreditCardInfo; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents willRunJavaScriptAlertPanel:(NSString *)runJavaScriptAlertPanel withMessage:(NSString *)message completion:(void (^)(void))completion; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents willRunJavaScriptConfirmPanel:(NSString *)runJavaScriptConfirmPanel withMessage:(NSString *)message completion:(void (^)(BOOL))completion; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents willRunJavaScriptTextInputPanel:(NSString *)runJavaScriptTextInputPanel withMessage:(NSString *)message withDefaultText:(NSString *)defaultText completion:(void (^)(NSString *))completion; // ArcCore sends; app implements
- (void)webContentsWillCloseJavaScriptPanel:(ArcWebContents *)webContentsWillCloseJavaScriptPanel; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents finalizeDiscardRequest:(BOOL)finalizeDiscardRequest; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents runJavaScriptApplicationModalBeforeUnloadPanel:(NSString *)runJavaScriptApplicationModalBeforeUnloadPanel withMessage:(NSString *)message withPrimaryButtonLabel:(NSString *)primaryButtonLabel completion:(void (^)(BOOL))completion; // ArcCore sends; app implements
- (void)webContentsCloseJavaScriptApplicationModalBeforeUnloadPanel:(ArcWebContents *)webContentsCloseJavaScriptApplicationModalBeforeUnloadPanel; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeVisibleSecurityState:(ArcSecureContext *)visibleSecurityState; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents willAskForPermission:(ArcDisplayNameOrOrigin *)permission withRequests:(NSArray *)requests withQuietUIReason:(NSUInteger)quietUIReason completion:(void (^)(NSUInteger))completion; // ArcCore sends; app implements
- (void)webContentsClosePermission:(ArcWebContents *)webContentsClosePermission; // ArcCore sends; app implements
- (BOOL)webContents:(ArcWebContents *)webContents canExternallyNavigate:(NSUInteger)canExternallyNavigate; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents willExternallyNavigate:(NSUInteger)externallyNavigate; // ArcCore sends; app implements
- (BOOL)webContentsWantsOverscrollSwipeEvents:(ArcWebContents *)webContentsWantsOverscrollSwipeEvents; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents askForExtensionInstallationConsent:(ArcExtensionInfo *)extensionInstallationConsent completion:(void (^)(BOOL))completion; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents askForExtensionUninstallationConsent:(ArcExtensionInfo *)extensionUninstallationConsent completion:(void (^)(BOOL))completion; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeAudibleState:(BOOL)audibleState; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeMuteState:(BOOL)muteState; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents showWebUIDialog:(ArcWebDialog *)webUIDialog; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didCloseWebUIDialog:(ArcWebDialog *)closeWebUIDialog; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didCaptureImage:(NSImage *)captureImage; // ArcCore sends; app implements. Sent once on the main thread when the user chooses the engine's Capture Image... item on an image, with that image; the app shows its captured-image view (15.2)
- (void)webContents:(ArcWebContents *)webContents showsAuxiliaryWindow:(NSWindow *)showsAuxiliaryWindow; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents showExternalProtocolDialog:(ArcExternalProtocolDialog *)externalProtocolDialog; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents showWebLoginDialog:(ArcWebLoginDialog *)webLoginDialog; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didAutoFillWebLoginDialog:(ArcLoginCredentials *)autoFillWebLoginDialog; // ArcCore sends; app implements
- (void)webContentsDidCloseWebLoginDialog:(ArcWebContents *)webContentsDidCloseWebLoginDialog; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents hasBlockedPopupWindowsChanged:(BOOL)blockedPopupWindowsChanged; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didConsumeKey:(int)consumeKey withModifierFlags:(int)modifierFlags underlyingEventType:(NSUInteger)underlyingEventType; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents showTranslateBubble:(NSString *)translateBubble withTargetLanguage:(NSString *)targetLanguage; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents showTranslateError:(int)translateError; // ArcCore sends; app implements
- (void)webContentsShowTranslateInProgress:(ArcWebContents *)progress; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents showTranslateComplete:(NSString *)translateComplete; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didDetermineSourceLanguage:(NSString *)determineSourceLanguage isTranslateEnabled:(BOOL)translateEnabled targetLanguage:(NSString *)targetLanguage isTranslationPending:(BOOL)translationPending; // ArcCore sends; app implements. Only for a determined language, never for `und` (15.5)
- (void)webContents:(ArcWebContents *)webContents onTranslateCompleteToLanguage:(NSString *)language; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents onTranslateError:(int)translateError; // ArcCore sends; app implements
- (BOOL)webContents:(ArcWebContents *)webContents showHungRendererDialog:(ArcHungRendererDialog *)hungRendererDialog; // ArcCore sends; app implements
- (void)webContentsHideHungRendererDialog:(ArcWebContents *)webContentsHideHungRendererDialog; // ArcCore sends; app implements
- (void)webContentsProcessGone:(ArcWebContents *)webContentsProcessGone; // ArcCore sends; app implements
- (void)webContentsRenderViewReady:(ArcWebContents *)webContentsRenderViewReady; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents onHighCPUUsageWhileInBackground:(double)background intervalDurationSeconds:(unsigned int)intervalDurationSeconds; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents onShareThisTabStateChanged:(BOOL)shareThisTabStateChanged; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents onCopyLinkToContextMenu:(NSString *)contextMenu; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents showDevToolsToolbox:(ArcWebContents *)devToolsToolbox; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents updateDevToolsToolbox:(CGRect)devToolsToolbox; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didFinishPDFRendering:(ArcWebContentsPDFController *)pDFRendering; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didShowWebUI:(NSURL *)showWebUI; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didDestroyWebUI:(NSURL *)destroyWebUI newURL:(NSURL *)newURL; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents willShowConfirmInfobar:(ArcConfirmInfobar *)showConfirmInfobar; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents willCloseConfirmInfobar:(ArcConfirmInfobar *)closeConfirmInfobar; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents promptForArtifactLinkPermissionToURL:(NSURL *)artifactLinkPermissionToURL willNavigate:(BOOL)navigate forSessionID:(NSString *)sessionID folderName:(NSString *)folderName completion:(void (^)(BOOL))completion; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents onFrameToChatAssociationRequestForChatId:(NSString *)chatAssociationRequestForChatId frameId:(int)frameId updateCallback:(void (^)(NSString *))callback completion:(void (^)(NSError *))completion; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents onFrameToChatDisassociationRequestForChatId:(NSString *)chatDisassociationRequestForChatId frameId:(int)frameId completion:(void (^)(NSError *))completion; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents onSendChatDataToFrameForChatId:(NSString *)frameForChatId frameId:(int)frameId data:(NSString *)data completion:(void (^)(NSError *))completion; // ArcCore sends; app implements
@end
```

#### `@protocol ArcWebContentsTopBandColorDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.WebContentChromium`

```objc
@protocol ArcWebContentsTopBandColorDelegate
@required
- (void)webContents:(ArcWebContents *)webContents didSampleTopBandColor:(ArcColor *)sampleTopBandColor shouldCrossfade:(BOOL)crossfade; // ArcCore sends; app implements
@end
```

#### `@protocol ArcWebContentsThumbnailsGeneratorObserver` <NSObject>

- Implemented on the Swift side by: `ADK.WebContentChromium`

```objc
@protocol ArcWebContentsThumbnailsGeneratorObserver
@required
- (void)webContents:(ArcWebContents *)webContents thumbnailReady:(NSImage *)thumbnailReady; // ArcCore sends; app implements
@end
```


---

## Web-contents UI surfaces: context menus, forms, dialogs, infobars, permissions, site settings

Classes: 14 (10 used by the app, 4 exported only). Callback protocols: 0.

### Behavior notes

- These are value or handle objects handed to the app inside `ArcWebContentsUIDelegate` callbacks. The app reads their properties and answers interactive ones on the object itself: `ArcWebLoginDialog accept:with:` (username, password strings) / `cancel` / `close`; `ArcExternalProtocolDialog accept:` (BOOL, probably "remember") / `cancel` / `close`; `ArcConfirmInfobar accept` (text from `messageText`); `ArcDevToolsConnectionDialog accept` / `deny` / `disable`. ArcCore must keep each handle alive until it is answered or closed, and tolerate the app answering late or never (closing the tab).
- `ArcHungRendererDialog` is passed to `webContents:showHungRendererDialog:` (the app returns BOOL "handled"); the app does not call its `wait` / `crashProcess` in this build.
- `ArcMenuModel` describes a Chromium context menu (`items` of `ArcMenuItemModel`: `type`, `label`, `icon`, `isEnabled`, `isVisible`, `accessibleName`). The app calls `menuWillShow` / `menuWillClose` on the model. It does not call `-[ArcMenuItemModel activated]`; returning YES from `webContents:willShowContextMenu:withElement:` lets the app show its own menu built from `ArcContextMenuElementInfo` (14 properties, including `x`, `y`); on NO (what stock's app answers for page menus) the engine shows Chromium's native context menu and must notify the contents when it closes (runtime-observations.md 12.2).
- `ArcPermissionRequest` carries a `type` (enum `ArcPermissionRequestType`); `ArcDisplayNameOrOrigin` (`nameOrOrigin`, `isOrigin`, `originUrl`) names the requester.
- `ArcSiteSettingInfo` is read by the site control centre and Picture-in-Picture features (`siteSetting`, enum `ArcSiteSetting`); writes go through `ArcBrowserContext setContentSettingsForOrigin:...` / `setPermissionsForOrigin:...`.
- `ArcSecureContext.state` (from `webContents:didChangeVisibleSecurityState:`) drives the connection-security UI. `ArcWebLoginDialog` exposes `authority` and `isURLPotentiallyTrustworthy` for the HTTP auth sheet ("Your connection to this site is private / not private").

### Classes

#### `ArcContextMenuElementInfo`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcContextMenuElementInfo : NSObject
[-]            @property (nonatomic, readonly) int x;
[-]            @property (nonatomic, readonly) int y;
[-]            @property (nonatomic, readonly) NSURL *topLevelURL;
[-]            @property (nonatomic, readonly) NSURL *subFrameURL;
[-]            @property (nonatomic, readonly) NSURL *linkURL;
[-]            @property (nonatomic, readonly) NSURL *sourceAttributeURL;
[-]            @property (nonatomic, readonly, copy) NSString *selectionText;
[-]            @property (nonatomic, readonly, copy) NSString *suggestedFilename;
[-]            @property (nonatomic, readonly, copy) NSString *misspelledWord;
[-]            @property (nonatomic, readonly, copy) NSArray *dictionarySuggestions;
[-]            @property (nonatomic, readonly) NSInteger inputType;
[-]            @property (nonatomic, readonly) NSInteger nodeType;
[U: get?]      @property (nonatomic, readonly) BOOL isEditable;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `context_menu_element_info`, `initWithContextMenuElementInfo:`

#### `ArcMenuModel`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcMenuModel : NSObject
[U: get?]      @property (nonatomic, readonly) NSArray *items;
[U]    - (void)menuWillClose;
[U]    - (void)menuWillShow;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `menu_model`, `initWithMenuModel:`

#### `ArcMenuItemModel`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcMenuItemModel : NSObject
[U: get?]      @property (nonatomic, readonly) NSInteger type;
[U: get?]      @property (nonatomic, readonly, copy) NSString *label;
[-]            @property (nonatomic, readonly) NSInteger logicalType;
[-]            @property (nonatomic, readonly) BOOL hasAccelerator;
[-]            @property (nonatomic, readonly) ArcKeyboardAccelerator *accelerator;
[-]            @property (nonatomic, readonly) BOOL isChecked;
[U: get?]      @property (nonatomic, readonly) NSImage *icon;
[U: get?]      @property (nonatomic, readonly) BOOL isEnabled;
[U: get?]      @property (nonatomic, readonly) BOOL isVisible;
[-]            @property (nonatomic, readonly) BOOL isAlerted;
[-]            @property (nonatomic, readonly) BOOL isNewFeature;
[U: get]       @property (nonatomic, readonly, copy) NSString *accessibleName;
[-]            @property (nonatomic, readonly) ArcMenuModel *submenuModel;
[-]    - (void)activated;
[U?]   - (void)setDelegate:(id)delegate;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `menu_item_model`, `menu_item_model_delegate_bridge`, `initWithMenuItemModel:`

#### `ArcConfirmInfobar`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcConfirmInfobar : NSObject
[U?]   - (void)accept;
[U?]   - (id)messageText;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `confirm_infobar`, `initWithConfirmInfobar:`

#### `ArcExternalProtocolDialog`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcExternalProtocolDialog : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *programName;
[U: get?]      @property (nonatomic, readonly, copy) NSString *origin;
[U?]   - (void)accept:(BOOL)accept;
[U?]   - (void)cancel;
[U?]   - (void)close;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `external_protocol_dialog`, `initWithExternalProtocolDialog:`

#### `ArcWebDialog`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebDialog : NSObject
[-]            @property (nonatomic, readonly) NSString *accessibleTitle;
[U: get?]      @property (nonatomic, readonly) CGSize preferredSize;
[-]            @property (nonatomic, readonly) CGSize minimumSize;
[U: get?]      @property (nonatomic, readonly) NSString *title;
[U: get?]      @property (nonatomic, readonly) ArcWebContents *webContents;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `dialog`, `initWithWebDialog:`

#### `ArcWebLoginDialog`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebLoginDialog : NSObject
[-]            @property (nonatomic, readonly) BOOL isProxyLogin;
[U: get]       @property (nonatomic, readonly) BOOL isURLPotentiallyTrustworthy;
[U: get?]      @property (nonatomic, readonly) NSString *authority;
[U]    - (void)accept:(id)accept with:(id)with;
[U?]   - (void)cancel;
[U?]   - (void)close;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `dialog`, `initWithWebLoginDialog:`

#### `ArcPermissionRequest`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcPermissionRequest : NSObject
[U: get?]      @property (nonatomic, readonly) NSInteger type;
[U: get]       @property (nonatomic, readonly, copy) NSString *originUrl;
[U: get?]      @property (nonatomic, readonly) NSDictionary *additionalData;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `permission_request`, `initWithPermissionRequest:`

#### `ArcSiteSettingInfo`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcSiteSettingInfo : NSObject
[U: get]       @property (nonatomic, strong) NSString *originUrl;
[-]            @property (nonatomic, readonly) NSInteger permissionType;
[U: get]       @property (nonatomic) NSUInteger contentSettingsType;
[U: get]       @property (nonatomic) NSUInteger siteSetting;
[U?]   - (id)init;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `info`, `initWithSiteSettingInfo:`

#### `ArcDisplayNameOrOrigin`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcDisplayNameOrOrigin : NSObject
[U: get]       @property (nonatomic, readonly, copy) NSString *nameOrOrigin;
[U: get]       @property (nonatomic, readonly) BOOL isOrigin;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `display_name_or_origin`, `initWithDisplayNameOrOrigin:`

#### `ArcFormControlInfo`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcFormControlInfo : NSObject
[-]            @property (nonatomic, readonly) NSInteger controlType;
[-]            @property (nonatomic, readonly, copy) NSString *fieldName;
[-]            @property (nonatomic, readonly, copy) NSString *fieldValue;
[U: get?]      @property (nonatomic, readonly, copy) NSString *placeholder;
[-]            @property (nonatomic, readonly) BOOL isChecked;
[U: get?]      @property (nonatomic, readonly) BOOL isRequired;
[-]            @property (nonatomic, readonly) BOOL isRedacted;
[-]            @property (nonatomic, readonly) NSArray *selectOptions;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `form_control_info`, `initWithFormControlInfo:`

#### `ArcSelectOption`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcSelectOption : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *value;
[-]            @property (nonatomic, readonly, copy) NSString *text;
[U: get?]      @property (nonatomic, readonly) BOOL isSelected;
[U: get?]      @property (nonatomic, readonly) BOOL isDisabled;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `select_option`, `initWithSelectOption:`

#### `ArcHungRendererDialog`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcHungRendererDialog : NSObject
[-]    - (void)crashProcess;
[-]    - (void)wait;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `dialog`, `initWithHungRendererDialog:`

#### `ArcSecureContext`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcSecureContext : NSObject
[U: get?]      @property (nonatomic, readonly) NSUInteger state;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `context`, `initWithSecureContext:`


---

## Navigation, back/forward list and URL utilities

Classes: 7 (6 used by the app, 1 exported only). Callback protocols: 2.

### Behavior notes

- Navigation is started with `-[ArcWebContentsNavigationController load:initiatorOrigin:]`, `goBack`, `goForward`, `goToBackForwardListItem:`, `reload`, `reloadWithoutCache`; these return an `ArcNavigation` (or nil).
- `ArcWebContentsNavigationDelegate` has a single synchronous policy method: `webContents:decidePolicyForNavigationAction:` returns an `NSInteger` policy for an `ArcNavigationAction` (`url`, `referrer`, `navigationType`, `navigationDisposition`). The app's implementation reads all four fields and returns immediately on the calling thread; when no delegate is set it allows the navigation. The replacement must call it synchronously before committing.
- `ArcWebContentsNavigationObserver` reports the WebKit-like lifecycle: `didStartProvisionalNavigation:`, `didCommitNavigation:`, `didFinishNavigation:`, `didFailNavigation:`, `didFailProvisionalNavigation:withError:`, `didStartInPageNavigation:`, `didFinishInPageNavigation:`. `didReceiveServerRedirectForProvisionalNavigation:` is implemented by the app but never referenced by ArcCore 1.170.0, so it is optional to emit. `ArcNavigation.didRedirectToOtherTab` is read through key paths.
- The back/forward list (`ArcBackForwardList`, `ArcBackForwardListItem` with `title`, `url`) is bridged to Swift arrays (`[ArcBackForwardListItem]`).
- `ArcURLUtilities` class methods are pure helpers (`formatHostForDisplay:`, `effectiveTopLevelDomainFromHost:includePrivateRegistries:`), thin wrappers over Chromium's URL formatter and registry-controlled-domain logic. `effectiveTopLevelDomainFromHost:` returns the public suffix itself (`co.uk`), not eTLD+1, and `@""` or nil when the host has none (runtime-observations.md 11.4).

### Classes

#### `ArcWebContentsNavigationController`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebContentsNavigationController : NSObject
[-]            @property (nonatomic, weak) ArcWebContents *owner;
[U?]   - (void)addObserver:(id<ArcWebContentsNavigationObserver> /*inf*/)observer;
[U?]   - (id)goBack;
[U?]   - (id)goForward;
[U?]   - (id)goToBackForwardListItem:(ArcBackForwardListItem * /*inf*/)backForwardListItem;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[U]    - (id)load:(id)load initiatorOrigin:(id)initiatorOrigin; // loads as a typed address-bar navigation: transition 1 (PAGE_TRANSITION_TYPED) with FROM_ADDRESS_BAR, typedWithHttpScheme NO (runtime-observations.md 12.3)
[-]    - (id)load:(id)load initiatorOrigin:(id)initiatorOrigin transition:(NSInteger)transition fromAddressBar:(BOOL)addressBar typedWithHttpScheme:(BOOL)httpScheme;
[U?]   - (id)reload;
[U]    - (id)reloadWithoutCache;
[U?]   - (void)removeObserver:(id<ArcWebContentsNavigationObserver> /*inf*/)observer;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `observers`, `nativeController`, `init:forWebContents:`

#### `ArcNavigation`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcNavigation : NSObject
[U: get?]      @property (nonatomic, readonly) NSString *url;
[U: get]       @property (nonatomic, readonly) BOOL didRedirectToOtherTab;
[U: get?]      @property (nonatomic, readonly) NSInteger responseStatusCode;
[U: get?]      @property (nonatomic, readonly) NSDictionary *responseHeaders;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeNavigation`, `init:`

#### `ArcNavigationAction`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcNavigationAction : NSObject
[U: get?]      @property (nonatomic, readonly) NSURL *url;
[U: get?]      @property (nonatomic, readonly) NSURL *referrer;
[U: get?]      @property (nonatomic, readonly) NSUInteger navigationType;
[U: get]       @property (nonatomic, readonly) NSInteger navigationDisposition;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeNavigationAction`, `initWithNavigationAction:`

#### `ArcBackForwardList`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcBackForwardList : NSObject
[U: get?]      @property (nonatomic, readonly) NSArray *backList;
[U: get?]      @property (nonatomic, readonly) NSArray *forwardList;
[U: get?]      @property (nonatomic, readonly) ArcBackForwardListItem *backItem;
[U: get?]      @property (nonatomic, readonly) ArcBackForwardListItem *currentItem;
[U: get?]      @property (nonatomic, readonly) ArcBackForwardListItem *forwardItem;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeBackForwardList`, `initWithBackForwardList:`

#### `ArcBackForwardListItem`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcBackForwardListItem : NSObject
[U: get?]      @property (nonatomic, readonly) NSString *title;
[U: get?]      @property (nonatomic, readonly) NSURL *url;
[U: get?]      @property (nonatomic, readonly) BOOL isValid;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeBackForwardListItem`, `initWithBackForwardListItem:`

#### `ArcURLUtilities`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcURLUtilities : NSObject
[U]    + (NSString * /*inf*/)effectiveTopLevelDomainFromHost:(NSString * /*inf*/)host includePrivateRegistries:(BOOL)includePrivateRegistries;
[U]    + (NSString * /*inf*/)formatHostForDisplay:(NSString * /*inf*/)display;
@end
```

#### `ArcRedirectEntry`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcRedirectEntry : NSObject
[U: get?]      @property (nonatomic, readonly) NSURL *url;
[U: get?]      @property (nonatomic, readonly, copy) NSString *title;
[-]            @property (nonatomic, readonly) BOOL hidden;
[-]            @property (nonatomic, readonly) NSInteger redirectType;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `redirect_entry`, `initWithRedirectEntry:`

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcWebContentsNavigationDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.WebContentChromium`

```objc
@protocol ArcWebContentsNavigationDelegate
@required
- (NSInteger)webContents:(ArcWebContents *)webContents decidePolicyForNavigationAction:(ArcNavigationAction *)navigationAction; // ArcCore sends; app implements
@end
```

#### `@protocol ArcWebContentsNavigationObserver` <NSObject>

- Implemented on the Swift side by: `ADK.WebContentChromium`

```objc
@protocol ArcWebContentsNavigationObserver
@required
- (void)webContents:(ArcWebContents *)webContents didStartProvisionalNavigation:(ArcNavigation *)provisionalNavigation; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didCommitNavigation:(ArcNavigation *)commitNavigation; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didFinishNavigation:(ArcNavigation *)navigation; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didReceiveServerRedirectForProvisionalNavigation:(ArcNavigation *)provisionalNavigation; // NOT referenced by ArcCore; app implements
- (void)webContents:(ArcWebContents *)webContents didFailNavigation:(ArcNavigation *)navigation; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didFailProvisionalNavigation:(ArcNavigation *)provisionalNavigation withError:(NSError *)error; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didStartInPageNavigation:(ArcNavigation *)pageNavigation; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didFinishInPageNavigation:(ArcNavigation *)pageNavigation; // ArcCore sends; app implements
@end
```


---

## Media session, picture-in-picture, capture indicators

Classes: 4 (3 used by the app, 1 exported only). Callback protocols: 1.

### Behavior notes

- `ArcWebContents.mediaSession` exposes Media Session controls (`play:`, `pause:`, `playNextTrack:`, `playPreviousTrack:`, `seekTo:error:`, `setVolume:error:`, `toggleMicrophone:`, `toggleCamera:`, `hangUp:`), each returning BOOL with an `NSError **` (Swift `throws`). The app's media controls view calls them directly.
- Picture-in-Picture: `requestPictureInPicture:`, `exitPictureInPicture:error:`, `notifyAutoPipTabActivationChanged:error:` (auto-PiP when switching away from a call tab such as Google Meet), plus `skipUserActivationForPiP:` and `ignoreDisablePiPAttribute:` on `ArcWebContents`. `ArcWebContentsMediaSessionPiPController` exposes `sourceElementBounds`.
- `ArcWebContentsMediaSessionDelegate` (20 methods) streams state: playback state, available actions (`NSIndexSet`), `ArcMediaPosition`, artwork, camera/microphone/screen-share state, volume and PiP button clicks.

### Classes

#### `ArcWebContentsMediaSession`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebContentsMediaSession : NSObject
[-]            @property (nonatomic, weak) ArcWebContents *owner;
[U: get?,set?] @property (nonatomic, strong) ArcMediaPosition *position;
[U: get?]      @property (nonatomic, strong) ArcWebContentsMediaSessionPiPController *pipController;
[U]    - (BOOL)exitPictureInPicture:(BOOL)picture error:(NSError ** /*inf*/)error;
[U]    - (id)getMediaContentTypes:(NSError ** /*inf*/)mediaContentTypes;
[U]    - (BOOL)hangUp:(NSError ** /*inf*/)hangUp;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[U]    - (BOOL)notifyAutoPipTabActivationChanged:(BOOL)notifyAutoPipTabActivationChanged error:(NSError ** /*inf*/)error;
[U?]   - (BOOL)pause:(NSError ** /*inf*/)pause;
[U?]   - (BOOL)play:(NSError ** /*inf*/)play;
[U]    - (BOOL)playNextTrack:(NSError ** /*inf*/)playNextTrack;
[U]    - (BOOL)playPreviousTrack:(NSError ** /*inf*/)playPreviousTrack;
[-]    - (BOOL)raise:(NSError ** /*inf*/)raise;
[U]    - (BOOL)requestPictureInPicture:(NSError ** /*inf*/)picture;
[-]    - (BOOL)scrubTo:(NSInteger)scrubTo error:(NSError ** /*inf*/)error;
[U]    - (BOOL)seekTo:(NSInteger)seekTo error:(NSError ** /*inf*/)error;
[U?]   - (void)setDelegate:(id<ArcWebContentsMediaSessionDelegate> /*inf*/)delegate;
[-]    - (BOOL)setMute:(BOOL)mute error:(NSError ** /*inf*/)error;
[U]    - (BOOL)setVolume:(double)volume error:(NSError ** /*inf*/)error;
[-]    - (BOOL)skipAd:(NSError ** /*inf*/)skipAd;
[U]    - (BOOL)toggleCamera:(NSError ** /*inf*/)toggleCamera;
[U]    - (BOOL)toggleMicrophone:(NSError ** /*inf*/)toggleMicrophone;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `bridge`, `nativeMediaSession`, `init:forWebContents:`

#### `ArcWebContentsMediaSessionPiPController`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebContentsMediaSessionPiPController : NSObject
[U]    - (CGRect)sourceElementBounds;
[U?]   - (id)videoView;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativePiPController`, `initWithPiPController:`

#### `ArcMediaPosition`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcMediaPosition : NSObject
[U: get?]      @property (nonatomic, readonly) double playbackRate;
[U: get?]      @property (nonatomic, readonly) double duration;
[U: get?]      @property (nonatomic, readonly) double currentTime;
[-]            @property (nonatomic, readonly) BOOL endOfMedia;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `media_position`, `initWithMediaPosition:`

#### `ArcMediaImage`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcMediaImage : NSObject
[-]            @property (nonatomic, readonly) NSString *src;
[U: get?]      @property (nonatomic, readonly) NSString *type;
[-]            @property (nonatomic, readonly) CGSize *sizes;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeMediaImage`, `initWithMediaImage:`

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcWebContentsMediaSessionDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.WebContentChromium`

```objc
@protocol ArcWebContentsMediaSessionDelegate
@required
- (void)webContentsDidClickPipBackToTabButton:(ArcWebContents *)tabButton; // ArcCore sends; app implements
- (void)webContentsDidClickPipCloseButton:(ArcWebContents *)webContentsDidClickPipCloseButton; // ArcCore sends; app implements
- (void)webContentsDidClickPipSettingsButton:(ArcWebContents *)webContentsDidClickPipSettingsButton; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeVolume:(double)volume; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeMediaSessionState:(NSUInteger)mediaSessionState; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeAvailableMediaActions:(NSIndexSet *)availableMediaActions; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeMediaPosition:(ArcMediaPosition *)mediaPosition; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeCameraState:(NSUInteger)cameraState; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents didChangeMicrophoneState:(NSUInteger)microphoneState; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents pipControllerCreated:(ArcWebContentsMediaSessionPiPController *)pipControllerCreated; // ArcCore sends; app implements
- (void)webContentsPiPControllerDestroyed:(ArcWebContents *)webContentsPiPControllerDestroyed; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents pipVideoResolutionChanged:(CGSize)pipVideoResolutionChanged; // ArcCore sends; app implements
- (void)webContentsShowPiP:(ArcWebContents *)webContentsShowPiP; // ArcCore sends; app implements
- (void)webContentsHidePiP:(ArcWebContents *)webContentsHidePiP; // ArcCore sends; app implements
- (void)webContentsClosePiP:(ArcWebContents *)webContentsClosePiP; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents pipPlaybackStateChanged:(NSUInteger)pipPlaybackStateChanged; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents pipFeatureStateChanged:(NSUInteger)pipFeatureStateChanged turnedOn:(BOOL)turnedOn; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents pipMediaPositionChanged:(ArcMediaPosition *)pipMediaPositionChanged; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents pipSourceTitleChanged:(NSString *)pipSourceTitleChanged; // ArcCore sends; app implements
- (void)webContents:(ArcWebContents *)webContents pipFaviconImagesChanged:(NSArray *)pipFaviconImagesChanged; // ArcCore sends; app implements
@end
```


---

## Profiles (browser contexts), preferences, search engines, cookies, effects

Classes: 8 (7 used by the app, 1 exported only). Callback protocols: 2.

### Behavior notes

- `ArcBrowserContext` is one Chromium profile. Sub-objects are reached through readonly properties (`preferences`, `history`, `downloads`, `effects`, `extensions`, `metrics`, `pageContentExtraction`) The ADK wrapper re-reads the property on every call (for example `preferences` then `getDefaultSearchEngine`), so a fresh object per call would work, but returning the same object is advisable.
- Identity: `id` (`ArcBrowserContextID`: `directoryBasename`, `isIncognito`) is used as the key in almost every Swift bridge callback; `userVisibleName` is settable (`setProfileUserVisibleName(for:name:completion:)`), and `ArcBrowserApplicationDelegate didChangeBrowserContextAttributes:` reports changes.
- `ArcBrowserContextDelegate` (on `ADK.BrowserContextDelegateBridge`) covers session-restore progress (`didStart/Finish/SkipRestoringSession:`), devtools windows, extension permission prompts, the Arc artifact sandbox (`shouldAllowArtifactNavigationToURL:...`, `allowedArtifactImageSourcesForSessionID:...`, both synchronous), and several app-provided data channels (`chatDataStream*`, `productConnection*`, `featureFlagsSubscribe:`, optional `diaResourceRequestedForType:...`). The channel methods hand the app `update` and `completion` blocks that the app calls later, possibly many times for `update`.
- Preferences: plain getters and setters for password saving, credit card saving, download path, search suggestions, notification permission prompts, keyword-search-space triggering; search engine CRUD with app-constructed `ArcSearchEngine` (`init:keyword:url:faviconUrl:`, 16 call sites seed defaults such as Google, Drive, Gmail); `setUserColor:`. Observers registered with `addObserver:` get `ArcBrowserContextPreferencesObserver` callbacks.
- Effects (`ArcBrowserContextEffects`) are Arc Boosts: register/unregister user scripts, stylesheets, colour filters (`float[20]` matrix), colour schemes and zoom factors per host pattern. ArcCore must apply them to matching pages, including ones loaded later.
- Bookmarks: synchronous tree API (`getBookmarksTree`, add/rename/edit/move/remove, `isBookmarked:`) returning `ArcBookmarkTreeNode` trees, plus `addBookmarkModelObserver:` for change notifications (the observer protocol is not visible in either binary; see open questions).
- Also on the profile: favicons (`favicon:completion:` and variants returning `NSImage *` or a temp file `NSURL *`; `setFaviconData:...`), localStorage access for an origin (`getLocalStorage:key:completion:`, `setLocalStorage:key:value:completion:`), cookies (`deleteAllCookies:`), content settings and permissions per origin, ad-block debug info, import, out-of-band URL loading.

### Classes

#### `ArcBrowserContext`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcBrowserContext : NSObject
[U: get?]      @property (nonatomic, readonly) ArcBrowserContextPreferences *preferences;
[U: get?]      @property (nonatomic, readonly) ArcBrowserContextHistory *history;
[U: get?]      @property (nonatomic, readonly) ArcBrowserContextDownloads *downloads;
[U: get?]      @property (nonatomic, readonly) ArcBrowserContextEffects *effects;
[U: get]       @property (nonatomic, readonly) ArcBrowserContextPageContentExtraction *pageContentExtraction;
[U: get?]      @property (nonatomic, readonly) ArcMetrics *metrics;
[U: get?]      @property (nonatomic, readonly) ArcBrowserContextExtensions *extensions;
[U: get?]      @property (nonatomic, readonly) ArcBrowserContextID *id;
[U: get?,set]  @property (nonatomic, copy) NSString *userVisibleName;
[U]    - (BOOL)addBookmark:(id)bookmark withUrl:(id)url withParent:(id)parent withIndexInParent:(NSInteger)parent_ withUuid:(id)uuid;
[U]    - (BOOL)addBookmarkFolder:(id)bookmarkFolder withParent:(id)parent withIndexInParent:(NSInteger)parent_ withUuid:(id)uuid;
[U]    - (void)addBookmarkModelObserver:(id)bookmarkModelObserver;
[U]    - (void)cancelUrlLoad:(ArcURLLoadCancellationToken * /*inf*/)urlLoad;
[-]    - (void)chatClosed:(id)chatClosed withReason:(id)reason;
[U]    - (void)clearBookmarks;
[U]    - (ArcBrowserContextAutocomplete * /*inf*/)createAutocompleteControllerWithProviders:(NSUInteger)providers;
[U]    - (ArcWebContents * /*inf*/)createWebContents:(ArcWebContentsConfiguration * /*inf*/)webContents;
[U]    - (void)deleteAllCookies:(void (^)(NSUInteger) /*site*/)allCookies;
[U]    - (BOOL)editBookmark:(id)editBookmark withNewURL:(id)newURL;
[U]    - (void)favicon:(id)favicon completion:(void (^)(NSImage *) /*site*/)completion;
[U]    - (void)favicon:(id)favicon iconTypes:(NSInteger)iconTypes sizeInPixels:(NSInteger)pixels fallbackToHost:(BOOL)host completion:(void (^)(NSImage *) /*site*/)completion;
[U]    - (void)faviconTempFileForPage:(id)page iconTypes:(NSInteger)iconTypes sizeInPixels:(NSInteger)pixels fallbackToHost:(BOOL)host completion:(void (^)(NSURL *) /*site*/)completion;
[U]    - (void)getAdBlockDebugInfo:(id)adBlockDebugInfo completion:(void (^)(NSString *) /*site*/)completion;
[U?]   - (void)getAllCookies:(void (^)(NSArray *) /*site*/)allCookies;
[U]    - (void)getAllCookies:(id)allCookies completion:(void (^)(NSArray *) /*site*/)completion;
[U]    - (ArcBookmarkTreeNode * /*inf*/)getBookmarksTree;
[U]    - (id)getChangedContentSettingsForOrigin:(id)origin;
[-]    - (id)getChangedPermissionsForOrigin:(id)origin;
[U]    - (id)getContentSettingForOrigin:(id)origin withContentSettingType:(NSUInteger /*ArcContentSettingsType*/ /*inf*/)contentSettingType;
[U]    - (void)getImportedBookmarksTree:(void (^)(ArcBookmarkTreeNode *) /*site*/)importedBookmarksTree;
[U]    - (void)getLocalStorage:(id)localStorage key:(id)key completion:(void (^)(NSString *) /*site*/)completion;
[U?]   - (NSUInteger)hash;
[U]    - (BOOL)import:(ArcImportSourceProfile * /*inf*/)import withCategories:(NSInteger /*ArcImportCategoryType options*/ /*inf*/)categories withAllowedExtensions:(id)allowedExtensions withBookmarkImportTargets:(ArcBookmarkImportTargets * /*inf*/)bookmarkImportTargets skipExistingCookies:(BOOL)skipExistingCookies withDelegate:(id<ArcImportDelegate> /*inf*/)delegate error:(NSError ** /*inf*/)error;
[U]    - (void)importPasswords:(id)importPasswords;
[U]    - (BOOL)isBookmarked:(id)bookmarked;
[U?]   - (BOOL)isEqual:(id)equal;
[U]    - (ArcURLLoadCancellationToken * /*inf*/)loadUrl:(ArcURLLoadConfiguration * /*inf*/)url withDelegate:(id<ArcURLLoadDelegate> /*inf*/)delegate;
[U]    - (BOOL)moveBookmark:(id)moveBookmark newParent:(id)newParent atIndex:(NSInteger)index;
[-]    - (void)productConnectionClosed:(id)productConnectionClosed withReason:(id)reason;
[U]    - (BOOL)removeBookmark:(id)bookmark withParent:(id)parent;
[U]    - (void)removeBookmarkModelObserver:(id)bookmarkModelObserver;
[U]    - (BOOL)renameBookmark:(id)renameBookmark withTitle:(id)title;
[U]    - (void)setContentSettingsForOrigin:(id)origin withContentSettingTypes:(id)contentSettingTypes withSiteSetting:(NSUInteger /*ArcSiteSetting*/ /*inf*/)siteSetting;
[U?]   - (void)setDelegate:(id<ArcBrowserContextDelegate> /*inf*/)delegate;
[-]    - (void)setFavicon:(id)favicon forPage:(id)page iconURL:(id)iconURL iconType:(NSInteger)iconType completion:(id /*block: signature unknown*/)completion;
[U]    - (void)setFaviconData:(id)faviconData forPage:(id)page iconURL:(id)iconURL iconType:(NSInteger)iconType completion:(void (^)(BOOL) /*site*/)completion;
[U]    - (void)setLocalStorage:(id)localStorage key:(id)key value:(id)value completion:(void (^)(BOOL) /*site*/)completion;
[U]    - (void)setPermissionsForOrigin:(id)origin withPermissionTypes:(id)permissionTypes withSiteSetting:(NSUInteger /*ArcSiteSetting*/ /*inf*/)siteSetting;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browser_context`, `contextDelegate`, `bookmarkObservers`, `initWithBrowserContext:`

#### `ArcBrowserContextID`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcBrowserContextID : NSObject
[U: get]       @property (nonatomic, readonly) NSString *directoryBasename;
[U: get?]      @property (nonatomic, readonly) BOOL isIncognito;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `id`, `initWithBrowserContextID:`

#### `ArcBrowserContextAttributes`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcBrowserContextAttributes : NSObject
[U: get]       @property (nonatomic, readonly, copy) NSString *directoryBasename;
[U: get?]      @property (nonatomic, readonly, copy) NSString *userVisibleName;
[U: get]       @property (nonatomic, readonly) ArcColor *userColor;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browser_context_attributes`, `initWithBrowserContextAttributes:`

#### `ArcBrowserContextPreferences`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcBrowserContextPreferences : NSObject
[-]            @property (nonatomic, weak) ArcBrowserContext *owner;
[U: get,set]   @property (nonatomic) BOOL promptForDownloadPath;
[U: get,set]   @property (nonatomic, strong, /*dynamic*/) NSURL *downloadFilePath;
[-]            @property (nonatomic, readonly, /*dynamic*/) NSURL *historyDatabaseFilePath;
[U: get,set]   @property (nonatomic) BOOL searchSuggestEnabled;
[U: get]       @property (nonatomic, readonly) BOOL canEnablePasswordSaving;
[U: get,set]   @property (nonatomic) BOOL passwordSavingEnabled;
[U: get,set]   @property (nonatomic) BOOL notificationPermissionRequestsEnabled;
[U: get]       @property (nonatomic, readonly) BOOL canEnableCreditCardsSaving;
[U: get,set]   @property (nonatomic) BOOL creditCardsSavingEnabled;
[-]            @property (nonatomic, readonly, copy) NSArray *autoOpenFileExtensions;
[U: get,set]   @property (nonatomic) BOOL keywordSearchSpaceTriggeringEnabled;
[U?]   - (void)addObserver:(id<ArcBrowserContextPreferencesObserver> /*inf*/)observer;
[U]    - (BOOL)addSearchEngine:(ArcSearchEngine * /*inf*/)searchEngine error:(NSError ** /*inf*/)error;
[-]    - (BOOL)canAutoOpenFile:(id)canAutoOpenFile;
[-]    - (id)classifyPasteAndGoInput:(id)classifyPasteAndGoInput maxDisplayCharacters:(NSUInteger)maxDisplayCharacters;
[-]    - (void)clearAutoOpenFiles;
[U]    - (ArcSearchEngine * /*inf*/)getDefaultSearchEngine;
[U]    - (NSArray<ArcSearchEngine *> * /*inf*/)getSearchEngines;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[U?]   - (void)removeObserver:(id<ArcBrowserContextPreferencesObserver> /*inf*/)observer;
[U]    - (BOOL)removeSearchEngine:(ArcSearchEngine * /*inf*/)searchEngine error:(NSError ** /*inf*/)error;
[-]    - (BOOL)setAutoOpenFile:(id)autoOpenFile autoOpen:(BOOL)autoOpen error:(NSError ** /*inf*/)error;
[U]    - (BOOL)setDefaultSearchEngine:(ArcSearchEngine * /*inf*/)defaultSearchEngine;
[-]    - (BOOL)setIsActiveSearchEngine:(id)isActiveSearchEngine isActive:(BOOL)active error:(NSError ** /*inf*/)error;
[U]    - (void)setUserColor:(ArcColor * /*inf*/)userColor;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browser_context_preferences`, `browser_context_preferences_observer_bridges`, `initWithBrowserContextPreferences:`, `initWithBrowserContextPreferences:forBrowserContext:`

#### `ArcSearchEngine`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init:keyword:url:faviconUrl:`
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcSearchEngine : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *name;
[U: get?]      @property (nonatomic, readonly, copy) NSString *keyword;
[U: get?]      @property (nonatomic, readonly, copy) NSString *url;
[U: get]       @property (nonatomic, readonly, copy) NSString *faviconUrl;
[U: get?]      @property (nonatomic, readonly) NSInteger status;
[U: get]       @property (nonatomic, readonly) BOOL isPrepopulated;
[U?]   - (NSUInteger)hash;
[U]    - (id)init:(id)init keyword:(id)keyword url:(id)url faviconUrl:(id)faviconUrl;
[U?]   - (BOOL)isEqual:(id)equal;
[-]    - (void *)mutableSearchEngineTemplateURL;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `search_engine_template_url`, `initWithSearchEngineTemplateURL:`

#### `ArcCookie`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init`

```objc
@interface ArcCookie : NSObject
[U: get?,set?] @property (nonatomic, copy) NSString *name;
[U: get?,set?] @property (nonatomic, copy) NSString *value;
[U: get?,set?] @property (nonatomic, copy) NSString *domain;
[U: get?,set?] @property (nonatomic, copy) NSString *path;
[-]            @property (nonatomic) BOOL hostOnly;
[U: set?]      @property (nonatomic) BOOL httpOnly;
[U: get?,set?] @property (nonatomic) BOOL secure;
[U: get?,set?] @property (nonatomic) BOOL session;
[U: get?,set?] @property (nonatomic) double expirationDate;
[U: get?,set?] @property (nonatomic) NSInteger sameSite;
[U?]   - (id)init;
[-]    - (void *)mutableCookie;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `cookie`, `initWithCookie:`

#### `ArcBrowserContextEffects`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcBrowserContextEffects : NSObject
[-]            @property (nonatomic, weak) ArcBrowserContext *owner;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[U]    - (void)registerColorFilter:(float[20])registerColorFilter forHostPattern:(id)hostPattern;
[U]    - (void)registerColorScheme:(NSInteger)registerColorScheme forHostPattern:(id)hostPattern;
[U]    - (void)registerScript:(id)registerScript withIdentifier:(id)identifier forHostPattern:(id)hostPattern;
[U]    - (void)registerStylesheet:(id)registerStylesheet withIdentifier:(id)identifier forHostPattern:(id)hostPattern;
[U]    - (void)registerZoomFactor:(float)registerZoomFactor forHostPattern:(id)hostPattern;
[U]    - (void)unregisterColorFilter:(id)unregisterColorFilter;
[U]    - (void)unregisterColorScheme:(id)unregisterColorScheme;
[U]    - (void)unregisterScript:(id)unregisterScript;
[U]    - (void)unregisterStylesheet:(id)unregisterStylesheet;
[U]    - (void)unregisterZoomFactor:(id)unregisterZoomFactor;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browser_context_effects`, `initWithBrowserContextEffects:`, `initWithBrowserContextEffects:forBrowserContext:`

#### `ArcReference`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcReference : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *referenceText;
[-]            @property (nonatomic, readonly) NSInteger minimumCharacterCount;
[-]    - (id)initWithReferenceText:(id)referenceText minimumCharacterCount:(NSInteger)minimumCharacterCount;
@end
```

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcBrowserContextDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.BrowserContextDelegateBridge`

```objc
@protocol ArcBrowserContextDelegate
@required
- (void)browserContext:(ArcBrowserContext *)browserContext showDevTools:(ArcBrowserContextDevTools *)devTools for:(NSString *)for_; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext didCloseDevTools:(NSString *)closeDevTools; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext devToolsNeedsConfirmation:(NSString *)devToolsNeedsConfirmation withMessage:(NSString *)message completion:(void (^)(BOOL))completion; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext extensionPermissionPrompt:(NSWindow *)extensionPermissionPrompt extensionInfo:(ArcExtensionInfo *)extensionInfo withMessages:(NSArray *)messages completion:(void (^)(BOOL))completion; // ArcCore sends; app implements
- (void)didStartRestoringSession:(ArcBrowserContext *)restoringSession; // ArcCore sends; app implements
- (void)didFinishRestoringSession:(ArcBrowserContext *)restoringSession; // ArcCore sends; app implements
- (void)didSkipRestoringSession:(ArcBrowserContext *)skipRestoringSession; // ArcCore sends; app implements
- (BOOL)browserContext:(ArcBrowserContext *)browserContext shouldAllowArtifactNavigationToURL:(NSURL *)uRL forSessionID:(NSString *)sessionID folderName:(NSString *)folderName; // ArcCore sends; app implements
- (NSArray *)browserContext:(ArcBrowserContext *)browserContext allowedArtifactImageSourcesForSessionID:(NSString *)sessionID folderName:(NSString *)folderName; // ArcCore sends; app implements
- (void)didDestroy:(ArcBrowserContext *)destroy; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext chatDataStreamOpenRequestedForChatId:(NSString *)chatId update:(void (^)(NSString *))update completion:(void (^)(NSError *))completion; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext chatDataStreamCloseRequestedForChatId:(NSString *)chatId completion:(void (^)(NSError *))completion; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext sendChatDataToChatId:(NSString *)chatId data:(NSString *)data completion:(void (^)(NSError *))completion; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext productConnectionOpenRequestedForID:(NSString *)iD target:(NSData *)target update:(void (^)(NSData *))update completion:(void (^)(NSError *))completion; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext productConnectionCloseRequestedForID:(NSString *)iD completion:(void (^)(NSError *))completion; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext productConnectionReceivedMessageForID:(NSString *)iD payload:(NSData *)payload completion:(void (^)(NSError *))completion; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext featureFlagsSubscribe:(void (^)(NSString *))featureFlagsSubscribe; // ArcCore sends; app implements
@optional
- (void)browserContext:(ArcBrowserContext *)browserContext diaResourceRequestedForType:(NSString *)type resourceID:(NSString *)resourceID completion:(void (^)(NSData *))completion; // ArcCore sends; app implements
@end
```

#### `@protocol ArcBrowserContextPreferencesObserver` <NSObject>

- Implemented on the Swift side by: `ADK.BrowserContextDelegateBridge`

```objc
@protocol ArcBrowserContextPreferencesObserver
@required
- (void)browserContextPreferencesDidUpdate:(ArcBrowserContext *)browserContextPreferencesDidUpdate; // ArcCore sends; app implements
- (void)browserContextPreferencesDidUpdateSearchEngines:(ArcBrowserContext *)browserContextPreferencesDidUpdateSearchEngines; // ArcCore sends; app implements
- (void)browserContextPreferences:(ArcBrowserContext *)browserContextPreferences didAddSearchEngine:(ArcSearchEngine *)addSearchEngine by:(NSInteger)by_; // ArcCore sends; app implements
@end
```


---

## Autocomplete (omnibox)

Classes: 5 (3 used by the app, 2 exported only). Callback protocols: 0.

### Behavior notes

- The app drives Chromium's omnibox autocomplete through `-[ArcBrowser autocomplete:cursorPosition:preventInlineAutocomplete:startFresh:keyword:error:completion:]`. The completion is `void (^)(ArcAutocompleteResult *, BOOL)`, called repeatedly as providers return; the BOOL most likely means "done". Starting a new query supersedes the previous one.
- `ArcAutocompleteResult` has `combinedMatches` and `perProviderMatches`; each `ArcAutocompleteMatch` exposes `contents`, `description`, `matchType`, `destinationUrlSpec`, `relevance`, `deletable`, `isFromPrevious` and `additionalData` (`ArcAutocompleteMatchAdditionalData` key/value pairs). Deleting a suggestion calls `-[ArcBrowser deleteAutocompleteMatch:]`.
- `ArcBrowserContext createAutocompleteControllerWithProviders:` is also called (returns an `ArcBrowserContextAutocomplete`), but the app does not call that controller's own `autocomplete:...` method in this build.

### Classes

#### `ArcAutocompleteResult`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcAutocompleteResult : NSObject
[U: get]       @property (nonatomic, readonly) NSArray *combinedMatches;
[U: get]       @property (nonatomic, readonly) NSDictionary *perProviderMatches;
[-]    - (id)init:(id)init perProviderMatches:(id)perProviderMatches;
@end
```

#### `ArcAutocompleteMatch`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcAutocompleteMatch : NSObject
[-]            @property (nonatomic, readonly) NSURL *destinationUrl;
[U: get]       @property (nonatomic, readonly, copy) NSString *destinationUrlSpec;
[-]            @property (nonatomic, readonly) NSURL *imageUrl;
[-]            @property (nonatomic, readonly, copy) NSString *imageUrlSpec;
[U: get?]      @property (nonatomic, readonly) int relevance;
[U: get?]      @property (nonatomic, readonly, copy) NSString *contents;
[U: get?]      @property (nonatomic, readonly, copy) NSString *matchType;
[-]            @property (nonatomic, readonly, copy) NSString *providerType;
[-]            @property (nonatomic, readonly, copy) NSString *inlineAutocompleteText;
[U: get?]      @property (nonatomic, readonly, copy) NSString *description;
[U: get?]      @property (nonatomic, readonly) NSArray *additionalData;
[-]            @property (nonatomic, readonly) BOOL hasTabMatch;
[-]            @property (nonatomic, readonly) BOOL allowedToBeDefaultMatch;
[U: get?]      @property (nonatomic, readonly) BOOL deletable;
[-]            @property (nonatomic, readonly) BOOL swapContentsAndDescription;
[U: get]       @property (nonatomic, readonly) BOOL isFromPrevious;
[-]            @property (nonatomic, readonly) BOOL isFromKeyword;
[U: get?]      @property (nonatomic, readonly, copy) NSString *keyword;
[-]            @property (nonatomic, readonly, copy) NSString *fillIntoEdit;
[-]            @property (nonatomic, readonly, copy) NSString *fillIntoEditAdditionalText;
[-]            @property (nonatomic, readonly, copy) NSString *transition;
[-]            @property (nonatomic, readonly) NSArray *duplicates;
[-]            @property (nonatomic, readonly) ArcAutocompleteMatch *associatedKeyword;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `autocomplete_match`, `initWithAutocompleteMatch:`

#### `ArcAutocompleteMatchAdditionalData`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcAutocompleteMatchAdditionalData : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *key;
[U: get?]      @property (nonatomic, readonly, copy) NSString *value;
[-]    - (id)init:(id)init value:(id)value;
[-]    - (void *)mutableAutocompleteMatchAdditionalData;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `autocomplete_match_additional_data`, `initWithAutocompleteMatchAdditionalData:`

#### `ArcBrowserContextAutocomplete`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcBrowserContextAutocomplete : NSObject
[-]    - (void)autocomplete:(id)autocomplete cursorPosition:(NSInteger)cursorPosition preventInlineAutocomplete:(BOOL)preventInlineAutocomplete completion:(id /*block: signature unknown*/)completion;
[U?]   - (void)stop;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `initWithAutocompleteController:`

#### `ArcPasteAndGoClassification`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcPasteAndGoClassification : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *menuTitle;
[-]            @property (nonatomic, readonly) NSURL *destinationURL;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `paste_and_go_classification`, `initWithPasteAndGoClassification:`


---

## History, visits, most visited, site engagement

Classes: 8 (7 used by the app, 1 exported only). Callback protocols: 1.

### Behavior notes

- `searchHistory:completion:` takes an app-built `ArcHistoryQueryOptions` (`searchText`, `beginTime`, `endTime`, `maxResults`, `duplicateHandlingPolicy`) and delivers `NSArray<ArcHistoryItem *>` (`historyID`, `url`, `title`, `visitCount`, `typedCount`, `lastVisitTime`). It is used by recent-pages previews, the command bar and import.
- `getTopSitesFromHistory:` delivers `NSArray<ArcMostVisitedURL *>`; `addUrlToHistory:title:`; `deleteUrlsFromHistory:completion:` and `expireHistory:completion:` report an `NSInteger` status.
- `ArcBrowserContextHistoryDelegate browserContext:didDeleteHistory:` delivers `ArcHistoryDeletion` (`isFromExpiration`, `isAllHistory`, `deletedItems`), which the app uses to purge its own caches.
- `ArcMetrics getAllSiteEngagementDetails` (`url`, `score`) feeds command-bar ranking.

### Classes

#### `ArcBrowserContextHistory`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcBrowserContextHistory : NSObject
[-]            @property (nonatomic, weak) ArcBrowserContext *owner;
[U]    - (void)addUrlToHistory:(id)history title:(id)title;
[-]    - (void)addVisit:(id)visit completion:(id /*block: signature unknown*/)completion;
[-]    - (void)addVisits:(id)visits completion:(id /*block: signature unknown*/)completion;
[-]    - (void)deleteByOriginatorVisitIDs:(id)originatorVisitIDs originatorCacheGuid:(id)originatorCacheGuid startTime:(id)time endTime:(id)endTime completion:(id /*block: signature unknown*/)completion;
[-]    - (void)deleteByTimeRangeStart:(id)timeRangeStart end:(id)end completion:(id /*block: signature unknown*/)completion;
[-]    - (void)deleteByURL:(id)uRL endTime:(id)endTime completion:(id /*block: signature unknown*/)completion;
[U]    - (void)deleteUrlsFromHistory:(id)history completion:(void (^)(NSInteger) /*site*/)completion;
[U]    - (void)expireHistory:(NSSet<NSURL *> *)expireHistory completion:(void (^)(NSInteger) /*site*/)completion; // empty set = all history; status 0 success (runtime-observations.md 10.17)
[-]    - (void)expireHistoryBetween:(id)expireHistoryBetween forBeginTime:(id)beginTime forEndTime:(id)endTime completion:(id /*block: signature unknown*/)completion;
[-]    - (void)getLocalCacheGUID:(id /*block: signature unknown*/)localCacheGUID;
[U]    - (void)getTopSitesFromHistory:(void (^)(NSArray *) /*site*/)history;
[-]    - (void)getVisitsForURL:(id)uRL completion:(id /*block: signature unknown*/)completion;
[-]    - (void)getVisitsSince:(id)visitsSince completion:(id /*block: signature unknown*/)completion;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[U]    - (void)searchHistory:(ArcHistoryQueryOptions * /*inf*/)searchHistory completion:(void (^)(NSArray *) /*site*/)completion;
[U?]   - (void)setDelegate:(id<ArcBrowserContextHistoryDelegate> /*inf*/)delegate;
[-]    - (void)setVisitObserver:(id)visitObserver;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browser_context_history`, `historyDelegate`, `visitObserverBridge`, `initWithBrowserContextHistory:`, `initWithBrowserContextHistory:forBrowserContext:`

#### `ArcHistoryItem`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcHistoryItem : NSObject
[U: get]       @property (nonatomic, readonly, copy) NSString *historyID;
[U: get?]      @property (nonatomic, readonly) NSURL *url;
[-]            @property (nonatomic, readonly, copy) NSString *urlSpec;
[U: get?]      @property (nonatomic, readonly, copy) NSString *title;
[U: get?]      @property (nonatomic, readonly) int visitCount;
[U: get?]      @property (nonatomic, readonly) int typedCount;
[U: get?]      @property (nonatomic, readonly) NSDate *lastVisitTime;
[-]            @property (nonatomic, readonly) NSDate *visitTime;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `history_item`, `initWithHistoryItem:`

#### `ArcHistoryQueryOptions`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init`

```objc
@interface ArcHistoryQueryOptions : NSObject
[U: set?]      @property (nonatomic, strong) NSString *searchText;
[U: get?,set?] @property (nonatomic, strong) NSDate *beginTime;
[U: set?]      @property (nonatomic, strong) NSDate *endTime;
[U: set?]      @property (nonatomic) int maxResults;
[U: set]       @property (nonatomic) NSInteger duplicateHandlingPolicy;
[U: set]       @property (nonatomic) NSInteger matchingAlgorithm;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `options`

#### `ArcHistoryDeletion`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcHistoryDeletion : NSObject
[U: get]       @property (nonatomic, readonly) BOOL isAllHistory;
[U: get]       @property (nonatomic, readonly) BOOL isFromExpiration;
[-]            @property (nonatomic, readonly) BOOL hasTimeRange;
[-]            @property (nonatomic, readonly) NSDate *timeRangeStart;
[-]            @property (nonatomic, readonly) NSDate *timeRangeEnd;
[U: get?]      @property (nonatomic, readonly) NSArray *deletedItems;
[-]            @property (nonatomic, readonly, copy) NSSet *faviconUrls;
[-]            @property (nonatomic, readonly, copy) NSSet *restrictUrls;
[-]            @property (nonatomic, readonly, copy) NSArray *deletedVisitIds;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `history_deletion`, `initWithHistoryDeletion:`

#### `ArcAnnotatedVisit`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcAnnotatedVisit : NSObject
[U: get?,set?] @property (nonatomic, strong) NSURL *url; // KVO-observed by app (observed at runtime 2026-10-24)
[U: get?,set?] @property (nonatomic, strong) NSString *title;
[-]            @property (nonatomic, strong) NSDate *visitTime;
[-]            @property (nonatomic) double visitDuration;
[-]            @property (nonatomic) NSInteger transition;
[-]            @property (nonatomic, copy) NSArray *redirectChain;
[-]            @property (nonatomic) BOOL isRedirectChainStartIncomplete;
[-]            @property (nonatomic) BOOL isRedirectChainEndIncomplete;
[-]            @property (nonatomic) NSInteger referringVisitId;
[-]            @property (nonatomic) NSInteger openerVisitId;
[-]            @property (nonatomic) int windowId;
[-]            @property (nonatomic) int tabId;
[-]            @property (nonatomic) NSInteger taskId;
[-]            @property (nonatomic) NSInteger rootTaskId;
[-]            @property (nonatomic) NSInteger parentTaskId;
[-]            @property (nonatomic) int httpResponseCode;
[-]            @property (nonatomic) NSInteger browserType;
[-]            @property (nonatomic, strong) NSString *pageLanguage;
[-]            @property (nonatomic) NSInteger passwordState;
[-]            @property (nonatomic) BOOL hasUrlKeyedImage;
[-]            @property (nonatomic, copy) NSArray *categories;
[-]            @property (nonatomic, copy) NSArray *relatedSearches;
[U: get]       @property (nonatomic, strong) NSURL *faviconUrl;
[-]            @property (nonatomic, strong) NSURL *referrerUrl;
[-]            @property (nonatomic) NSInteger clusterId;
[U: get?,set?] @property (nonatomic, getter=isHidden) BOOL hidden;
[-]            @property (nonatomic, strong) NSString *originatorCacheGuid;
[-]            @property (nonatomic) NSInteger originatorVisitId;
[U?]   - (id)init;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `visit`, `initWithAnnotatedVisit:`, `toAnnotatedVisit`

#### `ArcMostVisitedURL`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcMostVisitedURL : NSObject
[U: get?]      @property (nonatomic, readonly) NSURL *url;
[-]            @property (nonatomic, readonly, copy) NSString *urlSpec;
[U: get?]      @property (nonatomic, readonly, copy) NSString *title;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `most_visited_site`, `initWithMostVisitedSite:`

#### `ArcSiteEngagementDetails`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcSiteEngagementDetails : NSObject
[U: get?]      @property (nonatomic, readonly) NSURL *url;
[U: get?]      @property (nonatomic, readonly) double score;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `site_engagement_details`, `initWithSiteEngagementDetails:`

#### `ArcVisitCategory`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcVisitCategory : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *categoryId;
[-]            @property (nonatomic, readonly) int weight;
[-]    - (id)initCategoryId:(id)categoryId weight:(int)weight;
[-]    - (void *)mutableVisitCategory;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `visit_category`, `initWithVisitCategory:`

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcBrowserContextHistoryDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.BrowserContextHistoryDelegateBridge`

```objc
@protocol ArcBrowserContextHistoryDelegate
@required
- (void)browserContext:(ArcBrowserContext *)browserContext didDeleteHistory:(ArcHistoryDeletion *)deleteHistory; // ArcCore sends; app implements
@end
```


---

## Downloads

Classes: 2 (2 used by the app, 0 exported only). Callback protocols: 1.

### Behavior notes

- `ArcBrowserContextDownloadsDelegate` (on `ADK.BrowserContextDownloadDelegateBridge`) is the only download source of truth: `downloadManagerInitializedWithItems:` once per profile at startup (persisted items), then `onDownloadCreated:`, `onDownloadUpdated:` (frequent progress updates) and `onDownloadRemoved:`.
- `onDeterminingFilename:defaultFilename:completionTimeout:completion:` asks the app to pick the target path; the app must call `completion` with a path (or nil) before `completionTimeout` seconds; if it does not, the replacement should proceed with the default filename.
- `ArcDownloadItem` is a live handle: getters (`id`, `sourceURL`, `targetPath`, `completedBytes`, `totalBytes`, `currentSpeed`, `remainingTimeInSeconds`, `currentState`, `isPaused`, `startTime`, `webContents`) and actions (`pause`, `resume`, `cancel:`, `remove`). The app keys downloads by `id`; whether ArcCore reuses the same object across updates is not visible statically, so returning a stable object per download is the safe choice.
- `startDownload:error:` starts a download from the app.

### Classes

#### `ArcBrowserContextDownloads`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcBrowserContextDownloads : NSObject
[-]            @property (nonatomic, weak) ArcBrowserContext *owner;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[U?]   - (void)setDelegate:(id<ArcBrowserContextDownloadsDelegate> /*inf*/)delegate;
[U]    - (void)startDownload:(NSURL *)download error:(NSError ** /*inf*/)error;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browser_context_downloads`, `downloadsDelegate`, `initWithBrowserContextDownloads:`, `initWithBrowserContextDownloads:forBrowserContext:`

#### `ArcDownloadItem`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcDownloadItem : NSObject
[-]    - (BOOL)canResume;
[U?]   - (void)cancel:(BOOL)cancel;
[U?]   - (NSInteger)completedBytes;
[U?]   - (NSInteger)currentSpeed;
[U?]   - (NSInteger)currentState;
[U?]   - (id)id;
[-]    - (BOOL)isDone;
[U?]   - (BOOL)isPaused;
[U?]   - (void)pause;
[U?]   - (NSInteger)remainingTimeInSeconds;
[U?]   - (void)remove;
[U?]   - (void)resume;
[U?]   - (NSString *)sourceURL; // observed at runtime 2026-10-24: NSString
[U?]   - (id)startTime;
[U?]   - (NSString *)targetPath; // observed at runtime 2026-10-24: NSString, @"" until the filename is chosen
[U?]   - (NSInteger)totalBytes;
[U?]   - (id)webContents;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `download_item`, `initWithDownloadItem:`

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcBrowserContextDownloadsDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.BrowserContextDownloadDelegateBridge`

```objc
@protocol ArcBrowserContextDownloadsDelegate
@required
- (void)browserContext:(ArcBrowserContext *)browserContext downloadManagerInitializedWithItems:(NSArray *)items; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext onDownloadCreated:(ArcDownloadItem *)downloadCreated; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext onDownloadUpdated:(ArcDownloadItem *)downloadUpdated; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext onDownloadRemoved:(ArcDownloadItem *)downloadRemoved; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext onDeterminingFilename:(ArcDownloadItem *)determiningFilename defaultFilename:(NSString *)defaultFilename completionTimeout:(double)completionTimeout completion:(void (^)(NSString *))completion; // ArcCore sends; app implements
@end
```


---

## Extensions

Classes: 6 (5 used by the app, 1 exported only). Callback protocols: 1.

### Behavior notes

- The ADK wrapper calls `ArcBrowserContextExtensions` for listing (`listExtensions`, `getExtensionInfo:`), install from the Chrome Web Store (`installExtensionFromWebstore:unattended:completion:`, completion `void (^)(NSString *extensionId, NSUInteger result)`, result is `ArcExtensionInstallResult`), install unpacked (`installExtensionFromUnpackedPath:completion:`), enable/disable/reload/uninstall, keyboard commands (`getAllExtensionCommands`, `executeExtensionCommand:commandName:`), pinned toolbar order and `runJSInExtensionBackgroundPage:js_code:`.
- `isExtensionSystemReady` is polled, and `browserContextDidExtensionSystemReady:` signals readiness; the app defers extension UI until then.
- `ArcBrowserContextExtensionsDelegate` (on `ADKClientLive.BrowserExtensionsLifeCycleManager`) gets install/uninstall/enable/disable notifications and manifest/runtime errors (`ArcExtensionRuntimeError`).
- Toolbar actions and popups go through `ArcBrowserDelegate` (`didUpdateExtensionToolbarAction(s):`, `didOpenExtensionPopup:webContents:`, `didResizeExtensionPopup:size:`, `didCloseExtensionPopup:`). The popup is a normal `ArcWebContents` that the app hosts in its own window (`nativeView`). The engine sends open, then resize with the popup's auto-sized content size in points (again whenever it changes), then close; the app sizes its window from the resize call (runtime-observations.md 10.19). A failed unpacked load also sends `browserContext:didFailLoadUnpacked:withManifestError:`.

### Classes

#### `ArcBrowserContextExtensions`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcBrowserContextExtensions : NSObject
[-]            @property (nonatomic, weak) ArcBrowserContext *owner;
[U?]   - (void)disableExtension:(id)extension;
[U?]   - (void)enableExtension:(id)extension;
[U]    - (void)executeExtensionCommand:(id)extensionCommand commandName:(id)commandName;
[U]    - (id)getAllExtensionCommands;
[U]    - (ArcExtensionInfo * /*inf*/)getExtensionInfo:(NSString * /*extension id*/ /*inf*/)extensionInfo;
[U]    - (id)getPinnedExtensionOrder;
[U?]   - (NSUInteger)hash;
[U]    - (void)installExtensionFromUnpackedPath:(id)unpackedPath completion:(void (^)(NSString *, NSUInteger) /*site*/)completion;
[U]    - (void)installExtensionFromWebstore:(id)webstore unattended:(BOOL)unattended completion:(void (^)(NSString *, NSUInteger) /*site*/)completion;
[U]    - (void)installExtensionFromWebstoreWithDetails:(NSString * /*inf*/)extensionId unattended:(BOOL)unattended completion:(void (^)(NSString *, NSUInteger, NSInteger, NSInteger, NSInteger, NSInteger) /*site*/)completion; /*since 1.171.0*/
[U?]   - (BOOL)isEqual:(id)equal;
[U]    - (BOOL)isExtensionSystemReady;
[U]    - (NSArray<ArcExtensionInfo *> * /*inf*/)listExtensions;
[U]    - (void)reloadExtension:(id)reloadExtension;
[U]    - (BOOL)runJSInExtensionBackgroundPage:(id)extensionBackgroundPage js_code:(id)js_code;
[U?]   - (void)setDelegate:(id<ArcBrowserContextExtensionsDelegate> /*inf*/)delegate;
[U]    - (void)setPinnedExtensionOrder:(id)pinnedExtensionOrder;
[U?]   - (void)uninstallExtension:(id)uninstallExtension;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `extensionsDelegate`, `browserContextExtensions`, `initWithBrowserContextExtensions:forBrowserContext:`

#### `ArcExtensionInfo`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcExtensionInfo : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *name;
[U: get?]      @property (nonatomic, readonly, copy) NSString *id;
[U: get?]      @property (nonatomic, readonly, copy) NSString *description;
[U: get?]      @property (nonatomic, readonly) NSURL *url;
[U: get?]      @property (nonatomic, readonly, copy) NSArray *permissions;
[U: get?]      @property (nonatomic, readonly) NSImage *icon;
[-]            @property (nonatomic, readonly) double rating;
[-]            @property (nonatomic, readonly) NSInteger numRatings;
[U: get?]      @property (nonatomic, readonly) BOOL enabled;
[U: get?]      @property (nonatomic, readonly) BOOL hasAction;
[U: get?]      @property (nonatomic, readonly, copy) NSString *version;
[-]            @property (nonatomic, readonly, copy) NSString *omniboxKeyword;
[U: get]       @property (nonatomic, readonly) BOOL fromWebstore;
[U?]   - (id)init;
[-]    - (void *)mutableExtensionInfo;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `extension_info`, `initWithExtensionInfo:`

#### `ArcExtensionCommand`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcExtensionCommand : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *extensionId;
[-]            @property (nonatomic, readonly, copy) NSString *commandName;
[-]            @property (nonatomic, readonly, copy) NSString *commandDescription;
[-]            @property (nonatomic, readonly, copy) NSString *shortcut;
[-]            @property (nonatomic, readonly) BOOL isGlobal;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `extension_command`, `initWithExtensionCommand:`

#### `ArcExtensionToolbarAction`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcExtensionToolbarAction : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *id;
[U: get]       @property (nonatomic, readonly, copy) NSString *accessibleName;
[U: get?]      @property (nonatomic, readonly, copy) NSString *tooltipText;
[U: get?]      @property (nonatomic, readonly) NSImage *icon;
[U: get?]      @property (nonatomic, readonly) BOOL enabled;
[U: get]       @property (nonatomic, readonly) NSNumber *pinnedPosition;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `extension_toolbar_action`, `initWithExtensionToolbarAction:`

#### `ArcExtensionRuntimeError`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcExtensionRuntimeError : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *extensionID;
[-]            @property (nonatomic, readonly) NSURL *contextURL;
[U: get?]      @property (nonatomic, readonly, copy) NSString *message;
[U: get?]      @property (nonatomic, readonly, copy) NSString *source;
[-]            @property (nonatomic, readonly) BOOL fromIncognito;
[U: get?]      @property (nonatomic, readonly) NSInteger severity;
[-]            @property (nonatomic, readonly) NSArray *stackTrace;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `extension_runtime_error`, `initWithExtensionRuntimeError:`

#### `ArcExtensionRuntimeErrorStackFrame`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcExtensionRuntimeErrorStackFrame : NSObject
[U: get?]      @property (nonatomic, readonly) unsigned int lineNumber;
[U: get?]      @property (nonatomic, readonly) unsigned int columnNumber;
[U: get?]      @property (nonatomic, readonly, copy) NSString *source;
[U: get?]      @property (nonatomic, readonly, copy) NSString *function;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `extension_runtime_error_stack_frame`, `initWithExtensionRuntimeErrorStackFrame:`

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcBrowserContextExtensionsDelegate` <NSObject>

- Implemented on the Swift side by: `ADKClientLive.BrowserExtensionsLifeCycleManager`

```objc
@protocol ArcBrowserContextExtensionsDelegate
@required
- (void)browserContext:(ArcBrowserContext *)browserContext didEnableExtension:(NSString *)enableExtension; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext didDisableExtension:(NSString *)disableExtension; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext didInstallExtension:(NSString *)installExtension; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext didUninstallExtension:(NSString *)uninstallExtension; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext didFailLoadUnpacked:(NSString *)loadUnpacked withManifestError:(NSString *)manifestError; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext didFail:(NSString *)fail withRuntimeError:(ArcExtensionRuntimeError *)runtimeError; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext didFail:(NSString *)fail withManifestError:(NSString *)manifestError; // ArcCore sends; app implements
- (void)browserContext:(ArcBrowserContext *)browserContext didFail:(NSString *)fail withInternalError:(NSString *)internalError; // ArcCore sends; app implements
@optional
- (void)browserContext:(ArcBrowserContext *)browserContext didChangePinnedExtensionOrder:(NSArray *)pinnedExtensionOrder; // ArcCore sends; app implements
- (void)browserContextDidExtensionSystemReady:(ArcBrowserContext *)browserContextDidExtensionSystemReady; // ArcCore sends; app implements
@end
```


---

## Bookmarks and browser data import

Classes: 4 (3 used by the app, 1 exported only). Callback protocols: 1.

### Behavior notes

- Flow seen in `ADK/ImportingController.swift` and `ADK/Browser+Import.swift`: `beginImportSequence`, `availableImportSources:` (`NSArray<ArcImportSource *>`), `loadImportSourceProfiles:completion:` (`void (^)(NSArray<ArcImportSourceProfile *> *, NSInteger, NSError *)`, the integer looks like `ArcImportSourceProfileLoadAccess`), `ArcImportSourceProfile availableExtensions:`, then `-[ArcBrowserContext import:withCategories:withAllowedExtensions:withBookmarkImportTargets:skipExistingCookies:withDelegate:error:]`, then `endImportSequence`.
- Progress comes back on `ArcImportDelegate`: `didImportInitialize:`, `didImportStart:`, per-category start/end (category is an `ArcImportCategoryType` option value), `didImportEnd:withError:`, `didImportSessionWindows:` (open tabs from the source browser) and `didImportLockDialogShow:withDialogBody:completion:` (asks the user to quit the source browser).
- Imported bookmarks are fetched with `getImportedBookmarksTree:` (`void (^)(ArcBookmarkTreeNode *)`); passwords with `importPasswords:`.

### Classes

#### `ArcBookmarkTreeNode`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcBookmarkTreeNode : NSObject
[-]            @property (nonatomic, readonly) NSInteger nodeType;
[U: get?]      @property (nonatomic, readonly) BOOL isFolder;
[U: get?]      @property (nonatomic, readonly) BOOL isUrl;
[U: get?]      @property (nonatomic, readonly) NSString *nodeID;
[U: get?]      @property (nonatomic, readonly) NSString *uuid;
[U: get]       @property (nonatomic, readonly) NSString *parentNodeID;
[U: get?]      @property (nonatomic, readonly) int index;
[U: get?]      @property (nonatomic, readonly) NSURL *url;
[U: get?]      @property (nonatomic, readonly) NSString *title;
[U: get]       @property (nonatomic, readonly) NSURL *faviconUrl;
[U: get?]      @property (nonatomic, readonly) NSDate *dateAdded;
[-]            @property (nonatomic, readonly) NSDate *dateFolderModified;
[U: get?]      @property (nonatomic, readonly) BOOL isValid;
[U: get]       @property (nonatomic, readonly) NSArray *liveChildren;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `node`, `initWithBookmarkTreeNode:`

#### `ArcImportSource`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcImportSource : NSObject
[U: get?]      @property (nonatomic, readonly) NSInteger sourceID;
[U: get?]      @property (nonatomic, readonly) NSInteger type;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `initWithImportSource:`

#### `ArcImportSourceProfile`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcImportSourceProfile : NSObject
[U: get?]      @property (nonatomic, readonly) NSString *name;
[U: get?]      @property (nonatomic, readonly) NSString *profileName;
[U: get?]      @property (nonatomic, readonly) NSInteger type;
[U: get?]      @property (nonatomic, readonly) NSString *sourcePath;
[U: get?]      @property (nonatomic, readonly) NSString *appPath;
[U: get?]      @property (nonatomic, readonly) NSInteger supportedCategories;
[U: get?]      @property (nonatomic, readonly) NSInteger constraints;
[U]    - (void)availableExtensions:(void (^)(NSArray *) /*site*/)extensions;
[-]    - (id)initWithSafariExportedData:(id)safariExportedData profileName:(id)profileName name:(id)name categories:(NSInteger)categories;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `profile`, `initWithImportSourceProfile:`

#### `ArcImportLockDialogData`

- Superclass: `NSObject`
- Status: **since 1.171.0; exported, not linked by the app; passed to `didImportLockDialogShow:completion:`**

```objc
@interface ArcImportLockDialogData : NSObject
[-]            @property (nonatomic, readonly) NSString *dialogTitle;
[-]            @property (nonatomic, readonly) NSString *dialogBody;
[-]            @property (nonatomic, readonly) NSString *confirmButtonCaption;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `initWithImportLockDialogData:`

#### `ArcBookmarkImportTargets`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcBookmarkImportTargets : NSObject
[-]            @property (nonatomic, strong) ArcBookmarkTreeNode *targetNodeForBookmarkBarBookmarks;
[-]            @property (nonatomic, strong) ArcBookmarkTreeNode *targetNodeForOtherBookmarks;
[-]    - (id)initWithBookmarkBarBookmarksTargetNode:(id)bookmarkBarBookmarksTargetNode withOtherBookmarksTargetNode:(id)otherBookmarksTargetNode;
@end
```

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcImportDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.ImportDelegate`

```objc
@protocol ArcImportDelegate
@required
- (void)didImportInitialize:(ArcImportSourceProfile *)importInitialize; // ArcCore sends; app implements
- (void)didImportStart:(ArcImportSourceProfile *)importStart; // ArcCore sends; app implements
- (void)didImportCategoryStart:(ArcImportSourceProfile *)importCategoryStart withCategory:(NSInteger)category; // ArcCore sends; app implements
- (void)didImportCategoryEnd:(ArcImportSourceProfile *)importCategoryEnd withCategory:(NSInteger)category withError:(NSError *)error; // ArcCore sends; app implements
- (void)didImportEnd:(ArcImportSourceProfile *)importEnd withError:(NSError *)error; // ArcCore sends; app implements
- (void)didImportLockDialogShow:(NSString *)importLockDialogShow withDialogBody:(NSString *)dialogBody completion:(void (^)(BOOL))completion; // ArcCore sends; app implements; 1.170.0 only
- (void)didImportLockDialogShow:(ArcImportLockDialogData *)data completion:(void (^)(BOOL))completion; // ArcCore sends; app implements; since 1.171.0, replaces the method above (see "Releases after 1.170.0")
- (void)didImportSessionWindows:(NSArray *)importSessionWindows; // ArcCore sends; app implements
@end
```


---

## Autofill and password saving

Classes: 4 (4 used by the app, 0 exported only). Callback protocols: 0.

### Behavior notes

- These are inbound only. `ArcWebContentsUIDelegate` delivers `didSubmitCredentials:` (`ArcLoginCredentialsSaveRequest`), `didSubmitAddressEntry:` and `didSubmitCreditCardInfo:` after form submission; the app shows its own save prompt and answers on the request object with `save`, `cancel` or (credentials only) `neverAskAgain`; `isUpdate` distinguishes updating a stored password. `didAutoFillWebLoginDialog:` passes `ArcLoginCredentials` (`url`, `username`, `password`).

### Classes

#### `ArcLoginCredentials`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcLoginCredentials : NSObject
[U: get?]      @property (nonatomic, readonly) NSURL *url;
[U: get?]      @property (nonatomic, readonly, copy) NSString *username;
[U: get?]      @property (nonatomic, readonly, copy) NSString *password;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `login_credentials`, `initWithLoginCredentials:`

#### `ArcLoginCredentialsSaveRequest`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcLoginCredentialsSaveRequest : NSObject
[U: get?]      @property (nonatomic, readonly) BOOL isUpdate;
[U?]   - (void)cancel;
[U]    - (void)neverAskAgain;
[U?]   - (void)save;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `login_credentials_save_request`, `initWithLoginCredentialsSaveRequest:`

#### `ArcAddressEntrySaveRequest`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcAddressEntrySaveRequest : NSObject
[U?]   - (void)cancel;
[U?]   - (void)save;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `address_entry_save_request`, `initWithAddressEntrySaveRequest:`

#### `ArcCreditCardInfoSaveRequest`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcCreditCardInfoSaveRequest : NSObject
[U?]   - (void)cancel;
[U?]   - (void)save;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `credit_card_info_save_request`, `initWithCreditCardInfoSaveRequest:`


---

## AI, on-device ML, page content extraction and conversion

Classes: 21 (19 used by the app, 2 exported only). Callback protocols: 0.

### Behavior notes

- `-[ArcBrowserApplication createAIService:]` returns an `ArcAIService` (or nil with an error). The service runs model inference in a helper process; enum values for service type and errors match the shipped header `Resources/arc/services/ai/public/mojom/ai_service.mojom-bridge.h` (see Enums section).
- Sequence used by the app: `initialize:callback:` with an app-built `ArcAIServiceConfiguration` (`init:displayName:libraryPath:libraryVersion:appEnvironment:fullAppVersion:maxRetries:timeout:error:`); `setUser:email:callback:`; optional `enableDataDogTracing:callback:`; then model loads (`loadInferenceModel:`, `loadClassifier:`, `loadNomicEmbedText:`, `loadCommandBarRanking:`, each `void (^)(NSInteger status)`), then requests: `streamInference:configuration:model:partialResultCallback:completion:` (partial `NSString` chunks, final status; returns an `unsigned short`, probably a request id), `getClassificationFor:classifier:completion:` (`NSArray`, status), `nomicEmbed:completion:` (two arrays, status), `rankCommandBar:candidates:completion:`, `evaluateCommandBarRanking:completion:`, `trainCommandBarRanking:completion:`. The app builds all model and input objects itself with their designated initializers.
- `ArcContentConversionService` (HTML to Markdown, shipped header `content_conversion_service.mojom-*.h`) is reached but the app only calls `setUser:email:callback:` on it in this build.
- Page content extraction: `-[ArcBrowserContextPageContentExtraction getExtractedContentForWebContents:completion:]` delivers `ArcExtractedPageContent` (`url`, `title`; the `rootNode` tree of `ArcContentNode` and `extractionTime` are not read by the app) for "ask about page" style features.
- `ArcWebContentsAIAgent` (`sendTextInput:`, `sendKeyPress:`) lets an agent type into the page.
- These services are heavy custom Arc logic (ML runtimes loaded from app-supplied library paths). A replacement can stub them (return errors / `isAvailable` NO) if the app tolerates it; whether it does is an open question.

### Classes

#### `ArcAIService`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcAIService : NSObject
[U?]   - (void)crash;
[-]    - (void)embeddingsFor:(id)embeddingsFor method:(NSInteger)method model:(NSInteger)model completion:(id /*block: signature unknown*/)completion;
[U]    - (void)enableDataDogTracing:(char)dataDogTracing callback:(void (^)(NSInteger) /*site*/)callback;
[U]    - (void)evaluateCommandBarRanking:(NSArray<ArcCommandBarRankingExample *> * /*inf*/)evaluateCommandBarRanking completion:(void (^)(ArcCommandBarRankingEvaluation *, NSInteger) /*site*/)completion;
[U]    - (void)getClassificationFor:(id)classificationFor classifier:(id)classifier completion:(void (^)(NSArray *, NSInteger) /*site*/)completion;
[U]    - (void)initialize:(ArcAIServiceConfiguration * /*inf*/)initialize callback:(void (^)(NSInteger) /*site*/)callback;
[U]    - (void)loadCompactBertClassifier:(NSString *)modelFilePath configFilePath:(NSString *)configFilePath maximumTokenCount:(int)maximumTokenCount completion:(void (^)(NSInteger) /*site*/)completion; /*since 1.171.0*/
[U]    - (void)isCompactBertClassifierLoaded:(void (^)(BOOL, NSInteger) /*site*/)completion; /*since 1.171.0*/
[U]    - (void)getCompactBertClassificationFor:(NSString *)input completion:(void (^)(NSArray *, NSInteger) /*site*/)completion; /*since 1.171.0*/
[U?]   - (BOOL)isAvailable;
[U]    - (void)isClassifierLoaded:(id)classifierLoaded completion:(void (^)(BOOL, NSInteger) /*site*/)completion;
[U]    - (void)loadClassifier:(ArcAIDistilBertClassifier * /*inf*/)classifier completion:(void (^)(NSInteger) /*site*/)completion;
[U]    - (void)loadCommandBarRanking:(ArcCommandBarRankingModel * /*inf*/)commandBarRanking completion:(void (^)(NSInteger) /*site*/)completion;
[U]    - (void)loadInferenceModel:(ArcAIInferenceModel * /*inf*/)inferenceModel completion:(void (^)(NSInteger) /*site*/)completion;
[U]    - (void)loadNomicEmbedText:(ArcNomicEmbedTextModel * /*inf*/)nomicEmbedText completion:(void (^)(NSInteger) /*site*/)completion;
[U]    - (void)nomicEmbed:(ArcNomicEmbedTextItem * /*or NSArray*/ /*inf*/)nomicEmbed completion:(void (^)(NSArray *, NSArray *, NSInteger) /*site*/)completion;
[U]    - (void)rankCommandBar:(ArcCommandBarRankingInput * /*inf*/)rankCommandBar candidates:(NSArray<ArcCommandBarRankingCandidate *> * /*inf*/)candidates completion:(void (^)(NSArray *, NSInteger) /*site*/)completion;
[U]    - (void)setUser:(id)user email:(id)email callback:(void (^)(NSInteger) /*site*/)callback;
[U]    - (unsigned short)streamInference:(NSString * /*prompt*/ /*inf*/)streamInference configuration:(ArcAIInferenceConfiguration * /*inf*/)configuration model:(ArcAIInferenceModel * /*inf*/)model partialResultCallback:(void (^)(NSString *) /*site*/)partialResultCallback completion:(void (^)(NSInteger) /*site*/)completion;
[U]    - (void)trainCommandBarRanking:(NSArray<ArcCommandBarRankingExample *> * /*inf*/)trainCommandBarRanking completion:(void (^)(ArcCommandBarRankingTrainingResult *, NSInteger) /*site*/)completion;
[U?]   - (void)type:(void (^)(NSInteger, NSInteger) /*site*/)type;
[-]    - (void)updateFeatureFlags:(id)featureFlags completion:(id /*block: signature unknown*/)completion;
[U]    - (void)waitForDebuggerToAttach:(int)debuggerToAttach;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `ai_service`, `initWithAIService:`

#### `ArcAIServiceConfiguration`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init:displayName:libraryPath:libraryVersion:appEnvironment:fullAppVersion:maxRetries:timeout:error:`

```objc
@interface ArcAIServiceConfiguration : NSObject
[U: get?]      @property (nonatomic, readonly) NSInteger type;
[U: get?]      @property (nonatomic, readonly) NSString *displayName;
[-]            @property (nonatomic, readonly) NSString *libraryPath;
[-]            @property (nonatomic, readonly) NSString *libraryVersion;
[-]            @property (nonatomic, readonly) NSString *appEnvironment;
[-]            @property (nonatomic, readonly) NSString *fullAppVersion;
[-]            @property (nonatomic, readonly) int maxRetries;
[U: get?]      @property (nonatomic, readonly) double timeout;
[U]    - (id)init:(NSInteger)init displayName:(id)name libraryPath:(id)libraryPath libraryVersion:(id)libraryVersion appEnvironment:(id)appEnvironment fullAppVersion:(id)fullAppVersion maxRetries:(int)maxRetries timeout:(double)timeout error:(NSError ** /*inf*/)error;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeAIServiceConfig`

#### `ArcAIDistilBertClassifier`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init:loraConfigJSON:configFilePath:classifierHeadFilePath:numClasses:`

```objc
@interface ArcAIDistilBertClassifier : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *modelFilePath;
[-]            @property (nonatomic, readonly, copy) NSString *loraConfigJSON;
[-]            @property (nonatomic, readonly, copy) NSString *configFilePath;
[-]            @property (nonatomic, readonly, copy) NSString *classifierHeadFilePath;
[-]            @property (nonatomic, readonly) int numClasses;
[U]    - (id)init:(id)init loraConfigJSON:(id)loraConfigJSON configFilePath:(id)configFilePath classifierHeadFilePath:(id)classifierHeadFilePath numClasses:(int)numClasses;
[-]    - (void *)mutableAIDistilBertClassifier;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `ai_distil_bert_classifier`, `initWithAIDistilBertClassifier:`

#### `ArcAIInferenceConfiguration`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init:streamAfterEveryNTokens:`

```objc
@interface ArcAIInferenceConfiguration : NSObject
[-]            @property (nonatomic, readonly) int maxTokens;
[-]            @property (nonatomic, readonly) int streamAfterEveryNTokens;
[U]    - (id)init:(int)init streamAfterEveryNTokens:(int)streamAfterEveryNTokens;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `ai_inference_configuration`, `mutableAIInferenceConfiguration`, `initWithAIInferenceConfiguration:`

#### `ArcAIInferenceModel`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init:directory:`

```objc
@interface ArcAIInferenceModel : NSObject
[-]            @property (nonatomic, readonly) NSInteger modelType;
[-]            @property (nonatomic, readonly, copy) NSString *directory;
[U]    - (id)init:(NSInteger)init directory:(id)directory;
[-]    - (void *)mutableAIInferenceModel;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `ai_inference_model`, `initWithAIInferenceModel:`

#### `ArcNomicEmbedTextModel`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app** (1.170.0 to 1.173.1; not bound or used by 1.174.0 and later, still required for the earlier releases); app instantiates it with `init:version:`

```objc
@interface ArcNomicEmbedTextModel : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *directory;
[U: get?]      @property (nonatomic, readonly) int version;
[U]    - (id)init:(id)init version:(int)version;
[-]    - (void *)mutableNomicEmbedTextModel;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nomic_embed_text_model`, `initWithNomicEmbedTextModel:`

#### `ArcNomicEmbedTextItem`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app** (1.170.0 to 1.173.1; not bound or used by 1.174.0 and later, still required for the earlier releases); app instantiates it with `init:task:`

```objc
@interface ArcNomicEmbedTextItem : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *text;
[U: get?]      @property (nonatomic, readonly, copy) NSString *task;
[U]    - (id)init:(id)init task:(id)task;
[-]    - (void *)mutableNomicEmbedTextItem;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nomic_embed_text_item`, `initWithNomicEmbedTextItem:`

#### `ArcCommandBarRankingModel`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app** (1.170.0 to 1.173.1; not bound or used by 1.174.0 and later, still required for the earlier releases); app instantiates it with `init:version:`

```objc
@interface ArcCommandBarRankingModel : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *directory;
[U: get?]      @property (nonatomic, readonly) int version;
[U]    - (id)init:(id)init version:(int)version;
[-]    - (void *)mutableCommandBarRankingModel;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `command_bar_ranking_model`, `initWithCommandBarRankingModel:`

#### `ArcCommandBarRankingInput`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app** (1.170.0 to 1.173.1; not bound or used by 1.174.0 and later, still required for the earlier releases); app instantiates it with `init:`

```objc
@interface ArcCommandBarRankingInput : NSObject
[-]            @property (nonatomic, readonly, copy) NSArray *queryEmbedding;
[U?]   - (id)init:(id)init;
[-]    - (void *)mutableCommandBarRankingInput;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `command_bar_ranking_input`, `initWithCommandBarRankingInput:`

#### `ArcCommandBarRankingCandidate`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app** (1.170.0 to 1.173.1; not bound or used by 1.174.0 and later, still required for the earlier releases); app instantiates it with `init:archetype:destination:title:url:lastNavSeconds:freqEver:typedCount:siteEngagement:isExactURLMatch:isBaseDomainMatch:isTitlePrefix:titleEmbedding:`

```objc
@interface ArcCommandBarRankingCandidate : NSObject
[U: get]       @property (nonatomic, readonly, copy) NSString *candidateID;
[-]            @property (nonatomic, readonly, copy) NSString *archetype;
[-]            @property (nonatomic, readonly, copy) NSString *destination;
[U: get?]      @property (nonatomic, readonly, copy) NSString *title;
[U: get?]      @property (nonatomic, readonly, copy) NSString *url;
[-]            @property (nonatomic, readonly) int lastNavSeconds;
[-]            @property (nonatomic, readonly) int freqEver;
[U: get?]      @property (nonatomic, readonly) int typedCount;
[-]            @property (nonatomic, readonly) float siteEngagement;
[-]            @property (nonatomic, readonly) BOOL isExactURLMatch;
[-]            @property (nonatomic, readonly) BOOL isBaseDomainMatch;
[-]            @property (nonatomic, readonly) BOOL isTitlePrefix;
[-]            @property (nonatomic, readonly, copy) NSArray *titleEmbedding;
[U]    - (id)init:(id)init archetype:(id)archetype destination:(id)destination title:(id)title url:(id)url lastNavSeconds:(int)lastNavSeconds freqEver:(int)freqEver typedCount:(int)typedCount siteEngagement:(float)siteEngagement isExactURLMatch:(BOOL)exactURLMatch isBaseDomainMatch:(BOOL)baseDomainMatch isTitlePrefix:(BOOL)titlePrefix titleEmbedding:(id)titleEmbedding;
[-]    - (void *)mutableCommandBarRankingCandidate;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `command_bar_ranking_candidate`, `initWithCommandBarRankingCandidate:`

#### `ArcCommandBarRankingExample`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app** (1.170.0 to 1.173.1; not bound or used by 1.174.0 and later, still required for the earlier releases); app instantiates it with `init:candidates:selectedIndex:`
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcCommandBarRankingExample : NSObject
[-]            @property (nonatomic, readonly, /*dynamic*/) ArcCommandBarRankingInput *input;
[-]            @property (nonatomic, readonly, /*dynamic*/) NSArray *candidates;
[-]            @property (nonatomic, readonly) int selectedIndex;
[U]    - (id)init:(id)init candidates:(id)candidates selectedIndex:(int)selectedIndex;
[-]    - (void *)mutableCommandBarRankingExample;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `command_bar_ranking_example`, `initWithCommandBarRankingExample:`

#### `ArcCommandBarRankingResult`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app** (1.170.0 to 1.173.1; not bound or used by 1.174.0 and later, still required for the earlier releases)

```objc
@interface ArcCommandBarRankingResult : NSObject
[U: get]       @property (nonatomic, readonly, copy) NSString *candidateID;
[U: get?]      @property (nonatomic, readonly) float score;
[-]    - (id)init:(id)init score:(float)score;
[-]    - (void *)mutableCommandBarRankingResult;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `command_bar_ranking_result`, `initWithCommandBarRankingResult:`

#### `ArcCommandBarRankingTensor`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app** (1.170.0 to 1.173.1; not bound or used by 1.174.0 and later, still required for the earlier releases)

```objc
@interface ArcCommandBarRankingTensor : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *name;
[U: get?]      @property (nonatomic, readonly, copy) NSArray *shape;
[U: get?]      @property (nonatomic, readonly, copy) NSArray *data;
[-]    - (id)init:(id)init shape:(id)shape data:(id)data;
[-]    - (void *)mutableCommandBarRankingTensor;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `command_bar_ranking_tensor`, `initWithCommandBarRankingTensor:`

#### `ArcCommandBarRankingEvaluation`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcCommandBarRankingEvaluation : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSDictionary *metrics;
[U: get]       @property (nonatomic, readonly) int numExamplesEvaluated;
[U: get]       @property (nonatomic, readonly) int evaluationDurationMs;
[-]    - (id)init:(id)init numExamplesEvaluated:(int)numExamplesEvaluated evaluationDurationMs:(int)evaluationDurationMs;
[-]    - (void *)mutableCommandBarRankingEvaluation;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `command_bar_ranking_evaluation`, `initWithCommandBarRankingEvaluation:`

#### `ArcCommandBarRankingTrainingResult`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcCommandBarRankingTrainingResult : NSObject
[U: get?]      @property (nonatomic, readonly) NSInteger outcome;
[U: get?]      @property (nonatomic, readonly) NSInteger failureReason;
[U: get?]      @property (nonatomic, readonly, /*dynamic*/) NSArray *delta;
[U: get?]      @property (nonatomic, readonly, copy) NSString *modelName;
[U: get?]      @property (nonatomic, readonly) int modelVersion;
[U: get?]      @property (nonatomic, readonly) int numSamples;
[U: get]       @property (nonatomic, readonly, copy) NSArray *lossesPerEpoch;
[U: get]       @property (nonatomic, readonly) float gradientNormMean;
[U: get]       @property (nonatomic, readonly) float gradientNormMax;
[U: get]       @property (nonatomic, readonly) float deltaNorm;
[U: get]       @property (nonatomic, readonly) float deltaToWeightRatio;
[U: get]       @property (nonatomic, readonly) int trainingDurationMs;
[-]    - (id)init:(NSInteger)init failureReason:(NSInteger)failureReason delta:(id)delta modelName:(id)modelName modelVersion:(int)modelVersion numSamples:(int)numSamples lossesPerEpoch:(id)lossesPerEpoch gradientNormMean:(float)gradientNormMean gradientNormMax:(float)gradientNormMax deltaNorm:(float)deltaNorm deltaToWeightRatio:(float)weightRatio trainingDurationMs:(int)trainingDurationMs;
[-]    - (void *)mutableCommandBarRankingTrainingResult;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `command_bar_ranking_training_result`, `initWithCommandBarRankingTrainingResult:`

#### `ArcWebContentsAIAgent`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebContentsAIAgent : NSObject
[U]    - (void)sendKeyPress:(NSInteger)keyPress;
[U]    - (void)sendTextInput:(id)textInput;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `web_contents_ai_agent`, `initWithWebContentsAIAgent:`

#### `ArcBrowserContextPageContentExtraction`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcBrowserContextPageContentExtraction : NSObject
[-]            @property (nonatomic, weak) ArcBrowserContext *owner;
[U]    - (void)getExtractedContentForWebContents:(ArcWebContents * /*inf*/)webContents completion:(void (^)(ArcExtractedPageContent *) /*site*/)completion;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browser_context_page_content_extraction`, `initWithBrowserContextPageContentExtraction:`, `initWithBrowserContextPageContentExtraction:forBrowserContext:`

#### `ArcExtractedPageContent`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcExtractedPageContent : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *url;
[U: get?]      @property (nonatomic, readonly, copy) NSString *title;
[-]            @property (nonatomic, readonly) ArcContentNode *rootNode;
[-]            @property (nonatomic, readonly) double extractionTime;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `extracted_page_content`, `initWithExtractedPageContent:`

#### `ArcContentConversionService`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcContentConversionService : NSObject
[-]    - (void)convertHtmlToMarkdown:(id)markdown url:(id)url linkStyle:(NSInteger)linkStyle strategy:(NSInteger)strategy urlTransform:(NSInteger)urlTransform skipNoscript:(BOOL)skipNoscript passThroughInputElements:(BOOL)passThroughInputElements metaTagsToCapture:(id)capture deduplicateMetaTagContent:(BOOL)deduplicateMetaTagContent completion:(id /*block: signature unknown*/)completion;
[U?]   - (id)init;
[-]    - (void)initializeWithLibraryPath:(id)libraryPath displayName:(id)name libraryVersion:(id)libraryVersion appEnvironment:(id)appEnvironment fullAppVersion:(id)fullAppVersion callback:(id /*block: signature unknown*/)callback;
[U?]   - (BOOL)isAvailable;
[U]    - (void)setUser:(id)user email:(id)email callback:(void (^)(NSInteger) /*site*/)callback;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `initWithImpl:`

#### `ArcContentNode`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcContentNode : NSObject
[U: get?]      @property (nonatomic, readonly) NSInteger type;
[U: get?]      @property (nonatomic, readonly) NSArray *children;
[-]            @property (nonatomic, readonly, copy) NSString *textContent;
[-]            @property (nonatomic, readonly) BOOL hasEmphasis;
[-]            @property (nonatomic, readonly) NSInteger textSize;
[U: get?]      @property (nonatomic, readonly, copy) NSString *textColor;
[-]            @property (nonatomic, readonly, copy) NSString *linkURL;
[-]            @property (nonatomic, readonly, copy) NSString *imageAlt;
[-]            @property (nonatomic, readonly, copy) NSString *iframeOrigin;
[-]            @property (nonatomic, readonly, copy) NSString *formName;
[-]            @property (nonatomic, readonly, copy) NSString *formActionURL;
[-]            @property (nonatomic, readonly, copy) NSString *tableName;
[-]            @property (nonatomic, readonly) ArcFormControlInfo *formControlInfo;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `content_node`, `initWithContentNode:`

#### `ArcHtmlToMarkdownResult`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcHtmlToMarkdownResult : NSObject
[-]            @property (nonatomic, readonly, copy) NSString *body;
[U: get?]      @property (nonatomic, readonly, copy) NSString *title;
[-]            @property (nonatomic, readonly, copy) NSArray *references;
[-]            @property (nonatomic, readonly, copy) NSArray *selectorsApplied;
[-]            @property (nonatomic, readonly) double selectorsContentPct;
[-]            @property (nonatomic, readonly, copy) NSArray *metaTags;
[-]    - (id)initWithBody:(id)body title:(id)title references:(id)references selectorsApplied:(id)selectorsApplied selectorsContentPct:(double)selectorsContentPct metaTags:(id)metaTags;
@end
```


---

## Accessibility

Classes: 2 (1 used by the app, 1 exported only). Callback protocols: 1.

### Behavior notes

- The app toggles Chromium accessibility modes globally: `enableAccessibilityForScreenReader`, `ensureBasicAccessibilityEnabled`, `disableAccessibility`. `ArcAccessibilityObserver accessibilityModeChanged:` reports the resulting mode string.
- Per-contents tree access for automation: `rootFrameAccessibilityTreeId`, `accessibilityTreeForTreeId:` (returns an `NSArray` of `ArcAccessibilityTreeNode`, presumably the root with nested children: `role`, `name`, `value`, `description`, `children`), `performAccessibilityAction:treeId:nodeId:`, `typeText:inFrameWIthAccessibilityTreeId:` (sic, capital I and W), `sendKeyEvent:treeId:` with an app-built `ArcKeyEventData` (`initWithEventType:domCode:key:windowsVirtualKeyCode:`).

### Classes

#### `ArcAccessibilityTreeNode`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcAccessibilityTreeNode : NSObject
[-]            @property (nonatomic, readonly) int nodeId;
[-]            @property (nonatomic, readonly, copy) NSString *role;
[U: get?]      @property (nonatomic, readonly, copy) NSString *name;
[U: get?]      @property (nonatomic, readonly, copy) NSString *value;
[U: get?]      @property (nonatomic, readonly, copy) NSString *description;
[-]            @property (nonatomic, readonly) BOOL isClickable;
[U: get?]      @property (nonatomic, readonly) BOOL isEditable;
[-]            @property (nonatomic, readonly) BOOL isFocusable;
[-]            @property (nonatomic, readonly, copy) NSString *childTreeId;
[U: get?]      @property (nonatomic, readonly, copy) NSArray *children;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `accessibility_tree_node`, `initWithAccessibilityTreeNode:`

#### `ArcAccessibilityActionData`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcAccessibilityActionData : NSObject
[U: get?]      @property (nonatomic, readonly) NSUInteger action;
[U: get?]      @property (nonatomic, readonly) NSString *value;
[-]    - (id)initWithAction:(NSUInteger)action;
[-]    - (id)initWithAction:(NSUInteger)action value:(id)value;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `actionData`

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcAccessibilityObserver` <NSObject>

- Implemented on the Swift side by: `ADK.AccessibilityObserver`

```objc
@protocol ArcAccessibilityObserver
@required
- (void)accessibilityModeChanged:(NSString *)accessibilityModeChanged; // ArcCore sends; app implements
@end
```


---

## DevTools, Boost IDE and tracing

Classes: 6 (6 used by the app, 0 exported only). Callback protocols: 5.

### Behavior notes

- `ArcWebContents.devTools` controls DevTools for that contents (`open`, `close`, `openInspectView`, `openConsoleView`, `openNetworkView`, `currentPanel:error:`). DevTools UI is hosted by the app: ArcCore asks via `ArcBrowserContextDelegate browserContext:showDevTools:for:` and `ArcWebContentsUIDelegate webContents:showDevToolsToolbox:` / `updateDevToolsToolbox:`, and the app embeds the devtools `ArcWebContents.nativeView` itself.
- The app also speaks the Chrome DevTools Protocol in-process: it wraps commands and events in its own objects conforming to `ArcDevToolsProtocolCommand` (`domain`, `name`, `params` JSON string) and `ArcDevToolsProtocolEvent` (`domain`, `name`), then calls `execute:completion:error:` (completion `void (^)(NSString *resultJSON, NSError *)`), `subscribe:autoEnable:notification:` (returns a subscription handle; callback `void (^)(NSNumber *, NSString *paramsJSON, NSError *)`; used for `Network.requestWillBeSent`, `Network.responseReceived` and others) and `unsubscribe:`. Raw connections: `openProtocolConnection:error:`, `sendProtocolMessage:connectionID:error:`, `closeProtocolConnection:`. These map directly onto Chromium's DevToolsAgentHost client API.
- `devToolsWebSocketDebugURL` and `didRequestDevToolsDebugging:` (`ArcDevToolsConnectionDialog`) cover remote debugging.
- Boost IDE: a Boost editor page talks to the app through `ArcWebContentsBoostIDE` (`sendResponse:jsonString:`, `sendErrorResponse:jsonString:`, `sendEvent:jsonString:`) and `ArcWebContentsBoostIDEDelegate` (`didRequestExecuteCommand:jsonString:`). JSON strings in both directions.
- Tracing: `ArcBrowserApplication.tracingController` with an app-built `ArcTracingConfiguration` (`filePath` such as `trace_log.perfetto-trace.gz`, `tracingDuration`, `privacyFilteringEnabled`), `start:`, `stop`, `abort`, `isTracing`; results come back on `ArcTracingControllerDelegate`.

### Classes

#### `ArcBrowserContextDevTools`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**
- Some members come from ArcCore categories: `(Extensions)`

```objc
@interface ArcBrowserContextDevTools : NSObject
[U?]   - (void)close;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[U?]   - (id)webContents;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browser_context_dev_tools`, `initWithBrowserContextDevTools:`

#### `ArcWebContentsDevTools`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebContentsDevTools : NSObject
[U: get]       @property (nonatomic, readonly) ArcWebContents *toolboxWebContents;
[U?]   - (void)close;
[U]    - (void)closeProtocolConnection:(id)protocolConnection;
[U]    - (BOOL)currentPanel:(void (^)(NSString *, NSError *) /*site*/)currentPanel error:(NSError ** /*inf*/)error; // name is a Chromium DevTools panel id; the app compares with @"console" and @"network" (runtime-observations.md 10.10)
[U]    - (BOOL)execute:(id<ArcDevToolsProtocolCommand> /*inf*/)execute completion:(void (^)(NSString *, NSError *) /*site*/)completion error:(NSError ** /*inf*/)error;
[U?]   - (NSUInteger)hash;
[-]    - (void)inspectElementAt:(CGPoint)inspectElementAt;
[U?]   - (BOOL)isEqual:(id)equal;
[U?]   - (void)open;
[U]    - (void)openConsoleView;
[U]    - (void)openInspectView;
[U]    - (void)openNetworkView;
[U]    - (id)openProtocolConnection:(void (^)(NSString *, NSError *) /*site*/)protocolConnection error:(NSError ** /*inf*/)error;
[U]    - (BOOL)sendProtocolMessage:(id)protocolMessage connectionID:(id)connectionID error:(NSError ** /*inf*/)error;
[U?]   - (void)setDelegate:(id<ArcWebContentsDevToolsDelegate> /*inf*/)delegate;
[U]    - (id)subscribe:(id<ArcDevToolsProtocolEvent> /*inf*/)subscribe autoEnable:(BOOL)autoEnable notification:(void (^)(NSNumber *, NSString *, NSError *) /*site*/)notification;
[U?]   - (BOOL)unsubscribe:(id)unsubscribe;
[U?]   - (id)webContents;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeDevTools`, `bridge`, `init:`

#### `ArcDevToolsConnectionDialog`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcDevToolsConnectionDialog : NSObject
[U?]   - (void)accept;
[U?]   - (void)deny;
[U?]   - (void)disable;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `dialog`, `initWithDevToolsConnectionDialog:`

#### `ArcWebContentsBoostIDE`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcWebContentsBoostIDE : NSObject
[U]    - (void)sendErrorResponse:(id)errorResponse jsonString:(id)jsonString;
[U]    - (void)sendEvent:(id)event jsonString:(id)jsonString;
[U]    - (void)sendResponse:(id)response jsonString:(id)jsonString;
[U?]   - (void)setDelegate:(id<ArcWebContentsBoostIDEDelegate> /*inf*/)delegate;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `nativeBoostIDE`, `boostIDEDelegateBridge`, `initWithBoostIDE:`

#### `ArcTracingController`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcTracingController : NSObject
[U: get]       @property (nonatomic, readonly) BOOL isTracing;
[U?]   - (BOOL)abort;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[U?]   - (void)setDelegate:(id<ArcTracingControllerDelegate> /*inf*/)delegate;
[U?]   - (BOOL)start:(ArcTracingConfiguration * /*inf*/)start;
[U?]   - (BOOL)stop;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `tracingController`, `bridge`, `init:`

#### `ArcTracingConfiguration`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**; app instantiates it with `init`

```objc
@interface ArcTracingConfiguration : NSObject
[U: set?]      @property (nonatomic, strong) NSString *filePath;
[U: set]       @property (nonatomic) double tracingDuration;
[U: set]       @property (nonatomic) BOOL privacyFilteringEnabled;
[U?]   - (id)init;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `tracingConfiguration`

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcWebContentsDevToolsDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.WebContentChromium`

```objc
@protocol ArcWebContentsDevToolsDelegate
@required
- (void)webContentsDevTools:(ArcWebContentsDevTools *)webContentsDevTools displayAs:(NSUInteger)as; // ArcCore sends; app implements
- (void)webContentsDevToolsDidClose:(ArcWebContentsDevTools *)webContentsDevToolsDidClose; // ArcCore sends; app implements
- (void)webContentsDevToolsNeedsFocus:(ArcWebContentsDevTools *)webContentsDevToolsNeedsFocus; // ArcCore sends; app implements
- (void)webContentsDevTools:(ArcWebContentsDevTools *)webContentsDevTools needsConfirmation:(NSString *)needsConfirmation completion:(void (^)(BOOL))completion; // ArcCore sends; app implements
- (void)webContentsDevTools:(ArcWebContentsDevTools *)webContentsDevTools inspectModeDidChange:(NSUInteger)inspectModeDidChange; // ArcCore sends; app implements
@end
```

#### `@protocol ArcWebContentsBoostIDEDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.WebContentChromium`

```objc
@protocol ArcWebContentsBoostIDEDelegate
@required
- (void)boostIDEDidOpen:(ArcWebContentsBoostIDE *)boostIDEDidOpen; // ArcCore sends; app implements
- (void)boostIDEWillClose:(ArcWebContentsBoostIDE *)boostIDEWillClose; // ArcCore sends; app implements
- (void)boostIDE:(ArcWebContentsBoostIDE *)boostIDE didRequestExecuteCommand:(NSString *)executeCommand jsonString:(NSString *)jsonString; // ArcCore sends; app implements
@end
```

#### `@protocol ArcDevToolsProtocolCommand`

- Implemented on the Swift side by: `ADK.(CommandShim in _20D2BB56A1E5673B080299A2FAA53E4D)`

```objc
@protocol ArcDevToolsProtocolCommand
@property (nonatomic, readonly) NSString *domain; // ArcCore reads it: yes
@property (nonatomic, readonly) NSString *name; // ArcCore reads it: yes
@property (nonatomic, readonly) NSString *params; // ArcCore reads it: yes
@required
- (NSString *)domain; // ArcCore sends; app implements
- (NSString *)name; // ArcCore sends; app implements
- (NSString *)params; // ArcCore sends; app implements
@end
```

#### `@protocol ArcDevToolsProtocolEvent`

- Implemented on the Swift side by: `ADK.(EventShim in _CC9CAABBB99C9291EF1375D1E90F27BC)`

```objc
@protocol ArcDevToolsProtocolEvent
@property (nonatomic, readonly) NSString *domain; // ArcCore reads it: yes
@property (nonatomic, readonly) NSString *name; // ArcCore reads it: yes
@required
- (NSString *)domain; // ArcCore sends; app implements
- (NSString *)name; // ArcCore sends; app implements
@end
```

#### `@protocol ArcTracingControllerDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.TracingControllerChromium`

```objc
@protocol ArcTracingControllerDelegate
@required
- (void)tracingControllerDidStartTracing:(ArcTracingController *)tracingControllerDidStartTracing; // ArcCore sends; app implements
- (void)tracingController:(ArcTracingController *)tracingController didCompleteTracing:(NSString *)completeTracing; // ArcCore sends; app implements
- (void)tracingControllerDidAbortTracing:(ArcTracingController *)tracingControllerDidAbortTracing; // ArcCore sends; app implements
@end
```


---

## Web notifications

Classes: 3 (3 used by the app, 0 exported only). Callback protocols: 0.

### Behavior notes

- ArcCore does not show web notifications itself. It calls `-[ArcNotificationCenter display:]` (implemented by `ADKApplication`) with an `ArcNotification` (25 readonly properties: `id`, `type`, `title`, `message`, `contextMessage`, `origin`, `documentURL`, `icon`/`iconURL`/`image`/`smallImage`, `buttons` (`ArcNotificationButton`: `title`, `icon`, `placeholder`, `isTextInput`), `items`, `priority`, `progress`, `renotify`, `permanent`, `browserContext`, `browserContextLocalID`, `browserContextQualifiedID`, `showSettingsButton`, ...). The app posts a `UNNotification` and later reports `didClick:input:` (button index, reply text) or `didClose:` (BOOL argument) on the same object, so ArcCore must keep the object alive until `close:` is sent.

### Classes

#### `ArcNotification`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcNotification : NSObject
[U: get?]      @property (nonatomic, strong) NSURL *iconURL;
[U: get?]      @property (nonatomic, readonly) NSInteger type;
[U: get?]      @property (nonatomic, readonly) NSString *title;
[U: get?]      @property (nonatomic, readonly) NSString *id;
[U: get]       @property (nonatomic, readonly) NSString *browserContextLocalID;
[U: get]       @property (nonatomic, readonly) NSString *browserContextQualifiedID;
[U: get?]      @property (nonatomic, readonly) NSString *message;
[U: get]       @property (nonatomic, readonly) NSString *contextMessage;
[U: get?]      @property (nonatomic, readonly) NSURL *origin;
[U: get?]      @property (nonatomic, readonly) NSURL *documentURL;
[U: get?]      @property (nonatomic, readonly) NSInteger priority;
[U: get?]      @property (nonatomic, readonly) int progress;
[U: get?]      @property (nonatomic, readonly) NSString *progressStatus;
[U: get]       @property (nonatomic, readonly) BOOL renotify;
[U: get]       @property (nonatomic, readonly) BOOL permanent;
[U: get?]      @property (nonatomic, readonly) NSArray *items;
[U: get?]      @property (nonatomic, readonly) NSImage *icon;
[U: get?]      @property (nonatomic, readonly) NSImage *image;
[U: get?]      @property (nonatomic, readonly) NSImage *smallImage;
[U: get?]      @property (nonatomic, readonly) NSArray *buttons;
[U: get]       @property (nonatomic, readonly) BOOL showSnoozeButton;
[U: get]       @property (nonatomic, readonly) BOOL showSettingsButton;
[U: get?]      @property (nonatomic, readonly) NSString *category;
[U: get]       @property (nonatomic, readonly) ArcBrowserContext *browserContext;
[U]    - (void)didClick:(int)click input:(id)input;
[U]    - (void)didClickSettings;
[U]    - (void)didClose:(BOOL)close;
[U?]   - (void)didReceiveResponse:(id)response;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `notification`, `initWithNotification:`

#### `ArcNotificationButton`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcNotificationButton : NSObject
[U: get?,set?] @property (nonatomic, strong) NSString *title;
[U: get?,set?] @property (nonatomic, strong) NSImage *icon;
[U: get?]      @property (nonatomic, strong) NSString *placeholder;
[U: get]       @property (nonatomic) BOOL isTextInput;
@end
```

#### `ArcNotificationItem`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcNotificationItem : NSObject
[U: get?,set?] @property (nonatomic, strong) NSString *title;
[U: get?,set?] @property (nonatomic, strong) NSString *message;
@end
```


---

## Out-of-band URL loading and network monitoring

Classes: 5 (2 used by the app, 3 exported only). Callback protocols: 1.

### Behavior notes

- Out-of-band HTTP through the Chromium network stack (honours profile cookies and proxy): the app builds `ArcURLLoadConfiguration` (`url`, `method`, `headers`, `cachePolicy`, `timeout`, `streamResponseData`, `followRedirects`, `blockLocalRequest`, payload as data, file URL or string with content type), calls `loadUrl:withDelegate:` on `ArcBrowserApplication` (system network context) or on an `ArcBrowserContext`, keeps the returned `ArcURLLoadCancellationToken` and may call `cancelUrlLoad:` with it.
- `ArcURLLoadDelegate` callbacks are keyed by a request id string: `didReceiveHeaders:withFinalURL:withCode:withHeaders:`, `didReceiveData:withData:` (many times when streaming), `didProgress:withProgress:`, then exactly one of `didFinish:` or `didFail:withError:` (Chromium net error code). The app has two adopters (buffered and streaming).
- `ArcNetworkActivityMonitor` and `ArcNetworkLoggingConfiguration` are exported but unused.

### Classes

#### `ArcURLLoadConfiguration`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcURLLoadConfiguration : NSObject
[U: get?,set?] @property (nonatomic, strong) NSURL *url; // KVO-observed by app (observed at runtime 2026-10-24)
[U: get?,set?] @property (nonatomic) NSUInteger method;
[U: get?,set?] @property (nonatomic, strong) NSDictionary *headers;
[-]            @property (nonatomic, strong) NSString *payload;
[U: set?]      @property (nonatomic, strong) NSData *payloadData;
[U: set]       @property (nonatomic, strong) NSURL *payloadFileURL;
[U: set?]      @property (nonatomic, strong) NSString *payloadContentType;
[U: set]       @property (nonatomic) BOOL followRedirects;
[U: set]       @property (nonatomic) BOOL streamResponseData;
[U: get?,set?] @property (nonatomic) double timeout;
[U: get?,set?] @property (nonatomic) NSUInteger cachePolicy;
[U: set]       @property (nonatomic) BOOL blockLocalRequest;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `config`, `initWithConfig:`

#### `ArcURLLoadCancellationToken`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcURLLoadCancellationToken : NSObject
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `token`, `initWithToken:`

#### `ArcNetworkActivityMonitor`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcNetworkActivityMonitor : NSObject
[-]            @property (nonatomic, readonly) BOOL isLogging;
[U?]   - (NSUInteger)hash;
[U?]   - (BOOL)isEqual:(id)equal;
[-]    - (BOOL)startLogging:(id)logging with:(id)with error:(NSError ** /*inf*/)error;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `networkActivityMonitor`, `init:`

#### `ArcNetworkLoggingConfiguration`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcNetworkLoggingConfiguration : NSObject
[U: set?]      @property (nonatomic, copy) NSString *filePath;
[-]            @property (nonatomic) double loggingDurationInSeconds;
[U?]   - (id)init;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `network_logging_configuration`, `initWithNetworkLoggingConfiguration:`

#### `ArcSpake2Context`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcSpake2Context : NSObject
[-]    - (id)generateMessageWithPassword:(id)password error:(NSError ** /*inf*/)error;
[-]    - (id)initWithRole:(NSInteger)role myName:(id)myName theirName:(id)theirName;
[-]    - (id)processMessage:(id)processMessage error:(NSError ** /*inf*/)error;
@end
```

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcURLLoadDelegate` <NSObject>

- Implemented on the Swift side by: `URLLoaderClient.URLLoaderClientImpl.DataDelegate`, `URLLoaderClient.URLLoaderClientImpl.StreamDelegate`

```objc
@protocol ArcURLLoadDelegate
@required
- (void)didProgress:(NSString *)progress withProgress:(int)progress_; // ArcCore sends; app implements
- (void)didReceiveHeaders:(NSString *)headers withFinalURL:(NSString *)finalURL withCode:(int)code withHeaders:(NSDictionary *)headers_; // ArcCore sends; app implements
- (void)didReceiveData:(NSString *)data withData:(NSData *)data_; // ArcCore sends; app implements
- (void)didFinish:(NSString *)finish; // ArcCore sends; app implements
- (void)didFail:(NSString *)fail withError:(int)error; // ArcCore sends; app implements
@end
```


---

## Metrics, histograms, memory, performance and crash reporting

Classes: 10 (8 used by the app, 2 exported only). Callback protocols: 3.

### Behavior notes

- Periodic and ad-hoc metrics: ArcCore pushes `ArcHistogramSamples` (37 named memory/CPU fields, 36 read by the app, such as `totalRendererMemoryFootprintMb`, each an `ArcHistogramSample` with `value`, `browserIsVisible`, `browserInSession`, `browserIsPlayingAudio`) and `ArcAdhocHistogramSamples` to `ArcHistogramSamplesDelegate`. The app forwards them to its analytics backend.
- `getHistogramsJSON` dumps all histograms for diagnostics. `ArcCpuInfo` (app calls `init`) reports CPU identification fields for crash context.
- `+[ArcCrashKeysReporter setArcCrashKeysObserver:]`: ArcCore reports Chromium crash keys (`onCrashKeyEmitted:value:`) so the app can attach them to Sentry events. `ArcBreadcrumb` objects flow through `setBreadcrumbCallback:`.
- `+[ArcPerformanceController setArcPerformanceObserver:]` gets `onBatterySaverModeChanged:`; `simulateLowBatteryStateForDuration:` is a debug hook.
- The C functions `arcCategoryEnabledFlag` and `emitTraceEvent` let Swift code emit Chromium trace events (see C symbols).

### Classes

#### `ArcMetrics`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcMetrics : NSObject
[U]    - (NSArray<ArcSiteEngagementDetails *> * /*inf*/)getAllSiteEngagementDetails;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `browser_context_metrics`, `initWithBrowserContextMetrics:`

#### `ArcHistogramSamples`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcHistogramSamples : NSObject
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *browserMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *totalMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *gpuMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *rendererMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *totalRendererMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *totalSharedMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *totalPrivateSwapFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *totalResidentSetMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *totalGpuMappedMemoryMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *totalTileMemoryMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *networkServiceMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *extensionMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *aiServiceMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *audioServiceMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *utilityMemoryFootprintMb;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *memoryPressureWindowDurationCriticalToModerate;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *memoryPressureWindowDurationCriticalToNone;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *memoryPressureWindowDurationModerateToCritical;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *memoryPressureWindowDurationModerateToNone;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageTotalCpuPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageTotalCpuWhileInBackgroundPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageBrowserCpuPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageAIServiceCpuPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageGpuProcessCpuPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageNetworkProcessCpuPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageExtensionEventProcessCpuPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageExtensionPersistentProcessCpuPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageRendererProcessCpuPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageTotalCpuDuringFullscreenVideoPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageTotalCpuWithInteractionPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageTotalCpuWithNavigationPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *averageTotalCpuWhenIdleForegroundPercent;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *idleWakeupsTotal;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *idleWakeupsTotalWhileInBackground;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *batteryDischargeRate;
[-]            @property (nonatomic, readonly) ArcHistogramSample *batteryDischargeRateNavigation;
[U: get]       @property (nonatomic, readonly) ArcHistogramSample *batteryDischargeRateWhileInBackground;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `initWithPeriodicHistogramSample:`

#### `ArcHistogramSample`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcHistogramSample : NSObject
[U: get?]      @property (nonatomic, readonly) NSNumber *value;
[U: get]       @property (nonatomic, readonly) BOOL browserIsVisible;
[U: get]       @property (nonatomic, readonly) BOOL browserInSession;
[U: get]       @property (nonatomic, readonly) BOOL browserIsPlayingAudio;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `initWithHistogramSample:`

#### `ArcAdhocHistogramSamples`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcAdhocHistogramSamples : NSObject
[U: get?]      @property (nonatomic, readonly) NSMutableArray *samples;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `initWithAdhocHistogramSample:`

#### `ArcAdhocHistogramSample`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcAdhocHistogramSample : NSObject
[U: get?,set?] @property (nonatomic) NSUInteger type;
[U: get?,set?] @property (nonatomic) int value;
[-]    - (id)initWithType:(NSUInteger)type value:(int)value;
@end
```

#### `ArcPerformanceController`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcPerformanceController : NSObject
[-]    + (BOOL)isBatterySaverModeActive;
[-]    + (BOOL)isBatterySaverModeTemporarilyDisabled;
[U]    + (void)setArcPerformanceObserver:(id<ArcPerformanceObserver> /*inf*/)arcPerformanceObserver;
[-]    + (void)setHighEfficiencyModeEnabled:(BOOL)highEfficiencyModeEnabled;
[U]    + (void)simulateLowBatteryStateForDuration:(unsigned int)duration;
[-]    + (void)temporarilyDisableBatterySaverMode:(BOOL)temporarilyDisableBatterySaverMode;
@end
```

#### `ArcCrashKeysReporter`

- Superclass: `NSObject`
- Status: **used, class symbol linked by the app**

```objc
@interface ArcCrashKeysReporter : NSObject
[U]    + (void)setArcCrashKeysObserver:(id<ArcCrashKeysObserver> /*inf*/)arcCrashKeysObserver;
@end
```

#### `ArcBreadcrumb`

- Superclass: `NSObject`
- Status: **used, instances reach the app via other APIs (class symbol not linked)**

```objc
@interface ArcBreadcrumb : NSObject
[U: get?]      @property (nonatomic, readonly, copy) NSString *category;
[U: get?]      @property (nonatomic, readonly, copy) NSString *message;
[U: get?]      @property (nonatomic, readonly, copy) NSDictionary *data;
[U: get?]      @property (nonatomic, readonly, copy) NSString *fileId;
[U: get?]      @property (nonatomic, readonly) NSNumber *line;
@end
```
- ArcCore-internal members (C++ typed, not callable from Swift, not part of the contract): `breadcrumb`, `initWithBreadcrumb:`

#### `ArcMemoryDumpProvider`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcMemoryDumpProvider : NSObject
[-]    - (id)initWithName:(id)name dataProvider:(id /*block: signature unknown*/)dataProvider;
@end
```

#### `ArcMemoryDumpMetric`

- Superclass: `NSObject`
- Status: **exported only, no evidence of use by the app**

```objc
@interface ArcMemoryDumpMetric : NSObject
[U: get?]      @property (nonatomic, readonly) NSString *name;
[-]            @property (nonatomic, readonly) NSString *units;
[U: get?]      @property (nonatomic, readonly) NSUInteger value;
[-]    - (id)initWithName:(id)name units:(id)units value:(NSUInteger)value;
@end
```

### Callback protocols (implemented by the app, invoked by ArcCore)

#### `@protocol ArcHistogramSamplesDelegate` <NSObject>

- Implemented on the Swift side by: `ADK.HistogramSamplesDelegateBridge`

```objc
@protocol ArcHistogramSamplesDelegate
@required
- (void)periodicHistogramSamplesAvailable:(ArcHistogramSamples *)periodicHistogramSamplesAvailable; // ArcCore sends; app implements
- (void)adhocHistogramSamplesAvailable:(ArcAdhocHistogramSamples *)adhocHistogramSamplesAvailable; // ArcCore sends; app implements
@end
```

#### `@protocol ArcPerformanceObserver` <NSObject>

- Implemented on the Swift side by: `ADK.PerformanceObserverBridge`

```objc
@protocol ArcPerformanceObserver
@required
- (void)onBatterySaverModeChanged:(BOOL)batterySaverModeChanged; // ArcCore sends; app implements
@end
```

#### `@protocol ArcCrashKeysObserver` <NSObject>

- Implemented on the Swift side by: `ADK.CrashKeysObserverBridge`

```objc
@protocol ArcCrashKeysObserver
@required
- (void)onCrashKeyEmitted:(NSString *)crashKeyEmitted value:(NSString *)value; // ArcCore sends; app implements; empty values are sent as @"", clears are not (runtime-observations.md 13.2)
@end
```
