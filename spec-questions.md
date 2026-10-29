# Spec questions (implementation side)

Questions the implementation could not settle from `spec/`. Each is referenced
by a `TODO(arc-alive): spec-questions.md Qn` in the code, which implements the
behavior described under "Current behavior" until the spec answers.

## Q1. Keychain item for cookie and password encryption

`isEncryptionAvailable` and Chromium's cookie/password encryption read a
"Safe Storage" keychain item. The spec (boot-and-process-model.md section 5,
open-questions.md 6) says existing users' data depends on the exact item but
does not give its service and account names or access group.

Current behavior: Chromium's defaults for an unbranded build (service
`Chromium Safe Storage`, account `Chromium`); the item is created if missing.
`--use-mock-keychain` makes `isEncryptionAvailable` return YES.

**Answered (spec handoff v2, runtime-observations.md 9.1):** service `Arc Safe Storage`, account `Arc`, login keychain, no access group. Implemented by `chromium-patches/0005` (Chromium's unbranded defaults renamed); an unreadable item makes `isEncryptionAvailable` NO, with no fallback key. `--use-mock-keychain` stays an explicit opt-in and logs a warning.

## Q2. ArcFeature integer values

runtime-observations.md section 3 lists the raw values the app sets at startup
but not what each one controls.

Current behavior: `setFeatureEnabled:enabled:`, `setIntFeatureValue:value:` and
`setStringFeatureValue:value:` store the values; `isFeatureEnabled:` returns the
stored BOOL (NO if never set). No Chromium feature is changed.

**Answered in part (v2, 9.2):** 2 = the app names downloads (consulted by the downloads area), 4/27/28 = Chromium features; the rest are names only. Values arrive after Chromium's FeatureList is fixed, so the Chromium-facing ones are read from the app's user defaults at startup (`chromiumEnabledFeatures`, `chromiumDisabledFeatures`, `disableSkiaGraphite`); see Q8.

## Q3. ArcBrowserApplicationConfiguration fields

What should the engine do with `applicationID`, `isProduction`,
`sessionRestorationPolicy` (values other than 0), `shouldLoadAllProfilesAtStartup`
and `userDefaultsSuiteName` (which suite, and what the engine stores there)?
open-questions.md 17 asks the `userDefaultsSuiteName` part too.

Current behavior: stored on the configuration object, otherwise ignored.

**Answered (v2, 9.3):** `applicationID` becomes `--bcny-app-id=<id>` on the engine command line and is copied to every child (`chromium-patches/0005`); `isProduction` and `sessionRestorationPolicy` have no observable effect and are only stored; `userDefaultsSuiteName` selects the defaults domain the engine reads (nil = standard domain); `shouldLoadAllProfilesAtStartup` loads every profile in Local State before `didInitializeBrowserProcess`.

## Q4. `type` argument for browser contexts

`getBrowserContext:type:`, `loadBrowserContext:type:completion:` and
`createBrowserContext:isHidden:type:completion:error:` take an `ArcBrowserType`.
Only 0 was observed for contexts. Do other values select an off-the-record
profile, or something else?

Current behavior: every value returns the regular (on-the-record) profile.

**Answered (v2, 9.4):** for contexts, 0 is the regular profile and 1 its primary off-the-record profile (`ArcBrowserContextID.isIncognito` YES). Implemented for `getBrowserContext:type:` and `loadBrowserContext:type:completion:`.

## Q5. Meaning of `didReceiveGPUInfoUpdate:`

The BOOL argument was NO at startup (runtime-observations.md 7.6). What does it
report, and when should the engine send it again?

Current behavior: sent once with NO after `didInitializeBrowserProcess`.

**Answered (v2, 9.5):** the app ignores it; sent once with NO as before.

## Q6. Switches ArcCore adds to the engine command line

open-questions.md 16 leaves open which switches ArcCore appends to the app's
argv. The engine must not open Chromium's own startup window or first-run UI.

Current behavior: appends `--user-data-dir=<profilePath>/User Data` (unless
given), `--no-startup-window`, `--no-first-run` and the internal
`--arc-embedded` marker. Chromium's first-run tasks (sentinel file, import
offers) therefore never run.

**Answered (v2, 9.6):** the engine adds `--user-data-dir=<profilePath>/User Data` and `--bcny-app-id=<applicationID>`; browser-only switches are up to the implementation as long as the `First Run` sentinel and the profile are left alone. `--no-startup-window`, `--no-first-run` and the internal `--arc-embedded` stay.

## Q7. Termination sequence

runtime-observations.md 7.10 shows `tryToTerminate:` returning 2 and the block
receiving 1, after which the app exits while `run` is still on the stack. Is the
engine expected to run beforeunload handlers, close renderers and shut Chromium
down before calling the block? What changes when `quitRunLoopOnTermination` is
YES?

Current behavior: tabs are marked `state` 2, pending Local State and profile
preference writes are flushed, then the block gets 1 asynchronously. No
Chromium shutdown runs; `quitRunLoopOnTermination` is ignored.

**Answered in part (v2, 9.7):** `tryToTerminate:` returns 2, starts Chromium's shutdown (unload-free renderers fast-shut down, `profile.exit_type = "Normal"` in every loaded profile, `exited_cleanly = true` in Local State, all committed to disk) and then calls the block with 1. No delegate callback is sent after that, objects stay usable, and `run` returns only when `quitRunLoopOnTermination` is YES (the main loop is then ended after the block). Still open: whether beforeunload handlers run at quit (not run).

## Q8. When do ArcFeature values that configure Chromium take effect?

The app sets every `ArcFeature` after `initialize:` (runtime-observations.md
3, 9.2), when Chromium's `FeatureList` and the GPU process configuration are
already fixed. 4 (`skia-graphite-disabled`), 27/28 (Chromium feature lists) and
29 (`disable-compositor-recycling`) cannot change the running engine. Does the
stock engine persist them for the next launch, read the matching user-defaults
keys (`disableSkiaGraphite`, `chromiumEnabledFeatures`,
`chromiumDisabledFeatures`, `disableCompositorRecycling`) at startup, or apply
them some other way? Is the defaults value of `chromiumEnabledFeatures` a
comma-separated string or an array?

Current behavior: at `initialize:` the engine reads `chromiumEnabledFeatures`
and `chromiumDisabledFeatures` (string, comma-separated, or array of strings)
and `disableSkiaGraphite` (BOOL) from the configured defaults domain and adds
them to `--enable-features` / `--disable-features`. Values set through the
`ArcFeature` setters are stored and answered by `isFeatureEnabled:`; 2 is
read by the downloads area.

**Answered (v3, 10.1):** the engine reads `chromiumEnabledFeatures`/`chromiumDisabledFeatures` (string, array tolerated) and the BOOL keys from the defaults domain while building the FeatureList. Each listed feature becomes forced trial `ArcFeatureOverrideStudy_<Feature>` with group Enable/Disable. `BackForwardCache` is disabled unless `backForwardCacheEnabled` is YES (`disableBackForwardCache` YES forces it off). `disableSkiaGraphite`, `enableCertificateTransparency` and `autoPictureInPictureOnWindowOccluded` map to SkiaGraphite, CertificateTransparencyAskBeforeEnabling and AutoPictureInPictureOnWindowOccluded. ArcFeature setter values after `initialize:` are only stored. Implemented in arc_engine.mm; the remaining keys are Q66.

## Q9. Chromium feature state behind stock profiles' keyword database

A test profile written by a build with a different feature configuration
(Chromium's field-trial testing config) made `TemplateURLPrepopulateData::Resolver`
hit a fatal `DUMP_WILL_BE_NOTREACHED` at startup: the keyword database's
`prepopulated_engines_migration_state` had bits the running build's features
did not set. Existing Arc profiles were written by the stock engine with its
own feature and field-trial state. Which prepopulated-engine migration bits do
stock 1.170.0 profiles carry (the keyword table metadata in
`Default/Web Data`), and which Chromium features or field trials does stock
enable at startup?

Current behavior: Chromium 156 default feature states (field-trial testing
config disabled); a profile with extra migration bits stops the process at
startup in this (non-official) build.

**Answered (v3, 10.2):** stock's fixed overrides (plus `UkmSamplingRate` Sampled_NoSeed_Stable, `_default_sampling` 1000000) are applied at startup, with no variations seed and no field-trial testing config (`disable_fieldtrial_testing_config` plus `--disable-field-trial-config`). A stock keyword table (version 158, Builtin Keyword Version 100033, country 21843, starter pack 13, migration state 0) loads in Chromium 156 without DUMP and without rewriting rows. Verified with `tests/stock_profile/run.sh`.

## Q10. World and reason for `executeJavascript:reason:completion:`

Which JavaScript world does the stock engine run scripts in (page main world or an isolated world), with or without a user gesture, and what does `reason` change?

Current behavior: main world, no user gesture, `reason` ignored; result is the JSON form of the value (`@"null"` for undefined/null), BOOL YES on success.

**Answered (v3, 10.3):** reason is diagnostic; scripts share the page's main world, no user gesture; implemented as before, TODO removed.

## Q11. Text-field state properties

How do `undoableFieldActive`, `freeformTextFieldActive`, `passwordTextFieldActive` and `hasDirtyTextField` differ?

Current behavior: the first two follow "focused node is editable", the password one stays NO, and `hasDirtyTextField`/`hadFormOrUserEdits` turn YES on the first key event in an editable field and reset on each committed navigation.

**Answered (v3, 10.4):** password field tracked from the focused element; hasDirtyTextField is NO again when the field is emptied (value empty or default) or a form is submitted; hadFormOrUserEdits stays YES until a new document.

## Q12. Dispositions and policy values for new windows

`ArcNavigationAction.navigationDisposition` was 6 for `window.open` and 1 for a normal load, `didCreateNewWebContent:...disposition:` carried 2, and `decidePolicyForNavigationAction:` returned 2 and 1. Are these `WindowOpenDisposition` values or an Arc enum, and what does each policy value mean?

Current behavior: dispositions are Chromium `WindowOpenDisposition` raw values, navigation type is the page transition core value (4 for script-opened windows), and policy 0 cancels while any other value allows.

**Answered (v3, 10.5):** Arc dispositions 0-11 and types 0-4 via arc_navigation_values.h; the policy return is the disposition to open with (0 cancels), honored for same-tab, window.open and OpenURL navigations; window.open is announced as 6.

## Q13. `ArcPermissionRequestType` and `ArcPermissionResponseType` values

Only geolocation (16) is known. What are the other request types, and what values does the completion return?

Current behavior: geolocation is 16, every other type is 1000 + `permissions::RequestType`; responses follow `permissions::PermissionAction` (0 grant, 1 deny, 2 dismiss, 3 ignore, 5 grant once); quiet reason is 0 or `QuietUiReason` + 1.

**Answered (v3, 10.6):** request types map explicitly onto Arc's 0-27 table (geolocation 9, notifications 16); response values remain open as Q49.

## Q14. `ArcSecureContext.state` values

0 was seen for http and 1 after a load. Which states exist?

Current behavior: the raw `security_state::SecurityLevel`.

**Answered (v3, 10.7):** 0 none, 1 secure, 2 dangerous or (on HTTPS) warning; plain http stays 0 (see Q48).

## Q15. `ArcContextMenuElementInfo.inputType` / `nodeType`

Which values do these two properties carry?

Current behavior: `inputType` is `blink::mojom::FormControlType` + 1 (0 = none), `nodeType` is `ContextMenuDataMediaType`.

**Answered (v3, 10.8):** the app reads neither; values unchanged, TODO removed.

## Q16. Context menu model and item delegate

What does `-[ArcMenuItemModel setDelegate:]` expect, which items and types does the engine put in the model, and what should happen when `willShowContextMenu:` returns NO?

Current behavior: a small model (link, image, edit or navigation items; types 0 command, 2 separator), the delegate is stored and never called, and no native menu is shown in either case.

**Answered (v3, 10.9):** YES shows Chromium's native context menu, NO or no handler shows none; separator type 3. **Superseded by Q114 (v5).**

## Q17. `ArcFreezingVoteType`

What do votes 0 and 1 mean (allow freezing, prevent freezing)?

Current behavior: tokens are recorded and cleared, with no effect on page freezing.

**Answered (v3, 10.8):** vote 1 keeps running, vote 0 freezes hidden tabs unless a vote 1 is held; clearing re-evaluates.

## Q18. Unapplied `ArcWebContentsConfiguration` flags

What should `foreground`, `untracked`, `forceDisplayPDFInline`, `disallowAutoplay`, `forceAllowAutoplay` and `forcedViewSize` do?

Current behavior: accepted, no effect.

**Answered (v3, 10.8):** forcedViewSize {0,0} not forced, otherwise the page view has that size; disallowDownloads applied; remaining flags in Q47.

## Q19. Media session callbacks

When does the engine send `didChangeMediaSessionState:`, the camera/microphone states and available actions beyond what accompanies each provisional navigation?

Current behavior: media session state 3, camera 0 and microphone 0 with every provisional navigation start, and an empty `NSMutableIndexSet` of available actions at render-view-ready; nothing else is observed.

**Answered (v3, 10.8):** media session values are Chromium's mojom numbers (state 0..3, camera 1 on, microphone 2 unmuted, actions as an index set of `MediaSessionAction`). They are sent once when a new renderer's main frame is created (before `webContentsRenderViewReady:`) and then on each change, no longer with every provisional navigation. Implemented in `engine/core/arc_wc_media.mm`.

## Q20. DevTools display styles, inspect modes and panel names

Only `ArcDevToolsDisplayStyle` 3 (docked) was observed (runtime-observations.md 7.13). Which values stand for undocked or other dock sides, which `ArcDevToolsInspectMode` values exist (`webContentsDevTools:inspectModeDidChange:`), and which panel names should `-[ArcWebContentsDevTools currentPanel:error:]` deliver?

Current behavior: `webContentsDevTools:displayAs:` gets 3 when the front end is docked (always on open) and 0 when it undocks; `inspectModeDidChange:` gets 0 when the element picker ends; `currentPanel:error:` returns NO with an error.

**Answered (v3, 10.10):** `currentPanel:error:` delivers the shown DevTools panel id (`console`, `network`, ...) asynchronously through its completion; 3 is docked right. The values for undocked, bottom, left and `ArcDevToolsInspectMode` remain open (Q86).

## Q21. tryToCloseSkipBeforeUnloadHandlers:callback: result when a beforeunload handler cancels

Only 0 (closed) was observed (7.9). What value does the callback get when the user keeps the page open in a beforeunload dialog?

Current behavior: the browser stays open and every pending callback gets 1.

**Answered (v3, 10.8):** the app only checks for 0 (closed); the engine sends 1 when a beforeunload handler keeps the page open.

## Q22. ArcCookie sameSite and expirationDate encoding

Which `NSInteger` values does `ArcCookie.sameSite` use for unspecified, none, lax and strict, and is `expirationDate` seconds since 1970 (as in chrome.cookies)?

Current behavior: Chromium's `net::CookieSameSite` values (-1 unspecified, 0 none, 1 lax, 2 strict); `expirationDate` is seconds since the Unix epoch, 0 for session cookies; `hostOnly` YES drops the domain when setting.

**Answered (v3, 10.11):** `sameSite` is `net::CookieSameSite` + 1 (0 unspecified, 1 none, 2 lax, 3 strict) both ways, out-of-range input from the app is unspecified; `expirationDate` is seconds since 1970, 0 for session cookies.

## Q23. Restore selectors

How many closed tabs should be restorable through `canRestoreWebContentsWithSessionId:` / `restoreWebContentsWithSessionId:`, should they survive a relaunch, and what do `-[ArcBrowserApplication restoreBrowser:withSessionID:browserCreatedCallback:finishedCallback:]` and `-[ArcBrowser restoreForeignTab:]` do (neither was observed, 7.11)?

Current behavior: the last 25 tabs closed in this launch keep their navigation history and are restorable once, into the browser asked, answered with `browser:didRestoreWebContents:withSessionId:` carrying the closed tab's id; `restoreBrowser:` calls `finishedCallback` with nil asynchronously and never `browserCreatedCallback`; `restoreForeignTab:` returns nil.

**Answered (v3, 10.12):** up to 25 closed tabs (Chromium's cap) are restorable within the launch (`ArcSessionID`s are per launch); `restoreBrowser:...` belongs to the session-restore path the app leaves off; `restoreForeignTab:` returning nil is harmless.

## Q24. ArcContentSettingsType, ArcSiteSetting and ArcSiteSettingInfo.permissionType values

`getContentSettingForOrigin:withContentSettingType:` with 29 returned `permissionType` 28 and `siteSetting` 0 (7.5). Are these Chromium's `ContentSettingsType` and `ContentSetting` numbers, and in which Chromium version's numbering (156 added `GEOLOCATION_WITH_OPTIONS`, which shifts later values)? What is `permissionType`?

Current behavior: values are passed through as Chromium 156 `ContentSettingsType` / `ContentSetting` (0 default, 1 allow, 2 block, 3 ask, 4 session only); `siteSetting` 0 means the origin has no user rule of its own; `permissionType` equals the content settings type; types that are not content settings report 0 and are ignored when setting.

**Answered (v3, 10.13):** `ArcContentSettingsType` is Arc's own 0-36 table, mapped explicitly to Chromium 156 types in both directions (unmapped Chromium types are never exposed, 37+ gives nil); `ArcSiteSetting` 0 = no rule, otherwise Chromium `ContentSetting` 1 allow, 2 block, 3 ask; `permissionType` carries the Arc type. `setPermissionsForOrigin:` reads `ArcPermissionRequestType` values (new Q76).

## Q25. iconTypes in the favicon methods

Is the `iconTypes` argument of `favicon:iconTypes:sizeInPixels:fallbackToHost:completion:`, `faviconTempFileForPage:...` and the `iconType` of `setFaviconData:...` a bit mask, and which bits mean what?

Current behavior: read as Chromium's former IconType mask (1 favicon, 2 touch icon, 4 precomposed touch icon, 8 web manifest icon), 0 means all; `setFaviconData:` uses the single type if exactly one bit is set, else favicon.

**Unsettled (v3, 10.14):** behavior kept (bit mask over IconType order, 0 = all); refined as Q77.

## Q26. ArcSearchEngine url template format and status

Does the app pass search URLs with `%s` or `{searchTerms}` to `init:keyword:url:faviconUrl:`, which form does it expect back from `getSearchEngines` / `getDefaultSearchEngine`, and what does `status` mean (stock showed 0 for prepopulated engines)?

Current behavior: `%s` is converted to `{searchTerms}` when adding; URLs are returned in Chromium's `{searchTerms}` form; `status` is always 0.

**Answered (v3, 10.15):** `%s` stored as `{searchTerms}`; returned URLs are expanded through `ReplaceSearchTerms` with the literal `{searchTerms}`, giving `%7BsearchTerms%7D`; `status` is `TemplateURLData::ActiveStatus`, app-added engines are stored active (1), prepopulated report their real status.

## Q27. Language strings in translate callbacks

`didDetermineSourceLanguage:` carried @"English". Are `targetLanguage` and the `supportedTranslateLanguages` entries display names too, or language codes, and in which locale?

Current behavior: display names in the browser's application locale for all three. An undetermined language arrives as @"und" and is passed through unchanged.

**Answered (v3, 10.16):** targetLanguage @"" (and isTranslateEnabled NO) when translation is not offered; supported languages stay display names in the app locale.

## Q30. ArcDownloadItem.currentState values

runtime-observations.md 7.6 shows 1 while a download is in progress and 2 once complete, but not the values for cancelled, interrupted or any "none" state.

Current behavior: Chromium's `DownloadItem::DownloadState` plus one (1 in progress, 2 complete, 3 cancelled, 4 interrupted; 0 when the download no longer exists).

**Answered (v3, 10.17):** `currentState` is Chromium `DownloadState` + 1; implemented as before.

## Q31. Status codes of deleteUrlsFromHistory:completion: and expireHistory:completion:

The `NSInteger` passed to both completions is not described.

Current behavior: 0 when the request was handed to the history service (for expiry, after it finished); 1 when there is no history service (off-the-record or unloaded profile).

**Answered (v3, 10.17):** `deleteUrlsFromHistory:` status is ignored by the app; `expireHistory:` 0 success, 1 when there is no history service.

## Q32. Argument of -[ArcBrowserContextHistory expireHistory:completion:]

Its class is not known (a URL list, a date, query options?).

Current behavior: `ArcHistoryQueryOptions` expires visits between `beginTime` and `endTime` (open ends allowed); an `NSDate` expires everything before it; an `NSArray`/`NSSet` of `NSURL` or URL strings expires all visits to those URLs; nil or anything else expires all history.

**Answered (v3, 10.17):** `NSSet<NSURL *>`; empty set or nil expires all history, a non-empty set expires all visits to those URLs (a set with no valid URL expires nothing).

## Q33. Argument of -[ArcBrowserContextDownloads startDownload:error:]

Its class is not known.

Current behavior: an `NSURL` or a URL string is downloaded as a browser-initiated download with no initiator, frame or referrer; anything else fails with an `ArcErrorDomain` error.

**Answered (v3, 10.17):** `startDownload:error:` takes an `NSURL` (URL strings still accepted).

## Q34. ArcHistoryQueryOptions.duplicateHandlingPolicy and matchingAlgorithm values

The app sets both but the values are not known.

Current behavior: Chromium's `QueryOptions` values (0 remove all duplicates, 1 per day, 2 keep all; `matchingAlgorithm` 1 = always prefix search, else default); out-of-range policies keep the default (remove all duplicates). `maxResults` 0 means unlimited.

**Answered (v3, 10.17):** the app sends 0/0, Chromium's default policy and algorithm; implemented as before.

## Q40. Autocomplete completion BOOL, superseded queries and match type strings

The completion of `autocomplete:cursorPosition:preventInlineAutocomplete:startFresh:keyword:error:completion:` takes `(ArcAutocompleteResult *, BOOL)`. Is the BOOL the "done" state, what happens to completions of a query superseded by the next keystroke, and is `matchType` Chromium's `AutocompleteMatchType::ToString` form (integration-reports/001.md shows `url-what-you-typed`, `search-what-you-typed`)?

Current behavior: the BOOL is YES once per query when the controller is done; superseded queries get no further calls; `matchType` uses Chromium's strings and `providerType` the provider name.

**Answered (v3, 10.18):** the completion runs once synchronously inside `autocomplete:...` with the first result, later asynchronously; YES = done; a superseded query gets no further calls; `matchType` is `AutocompleteMatchType::ToString`.

## Q41. Provider bits of createAutocompleteControllerWithProviders:

Which bits does the `providers` argument use?

Current behavior: Chromium's `AutocompleteProvider::Type` bits; 0 selects the default providers.

**Answered (v3, 10.18):** Chromium `AutocompleteProvider::Type` bits, 0 for the defaults.

## Q42. ArcExtensionInstallResult values

Which values does the install completion deliver?

Current behavior: Chromium's `webstore_install::Result` numbering: 0 success, 1 other error, 5 invalid id, 8 invalid manifest, 10 user cancelled; failed unpacked installs report 8.

**Answered (v3, 10.19):** the app only tells 0 from non-zero (`webstore_install::Result` numbering kept); a failed unpacked load also sends `browserContext:didFailLoadUnpacked:withManifestError:`.

## Q43. Extension popup sizing

How is an extension popup's size reported to the app, and is `didResizeExtensionPopup:size:` (or similar) expected?

Current behavior: the popup is a hidden `ArcWebContents`; no resize callback is sent.

**Answered (v3, 10.19):** `browser:didOpenExtensionPopup:webContents:`, then `browser:didResizeExtensionPopup:size:` with the auto-sized content size in points (again on each change), then `browser:didCloseExtensionPopup:`.

## Q44. showExtensionContextMenu: delivery

How does the engine deliver the extension context menu the app asks for with `-[ArcBrowser showExtensionContextMenu:]`?

Current behavior: not implemented.

**Answered (v3, 10.19):** the argument is the extension id; the engine shows a native extension context menu at the pointer itself, with no reply.

## Q45. Developer mode for unpacked extensions

Chromium keeps unpacked extensions disabled unless the profile's developer-mode preference is on. Does stock turn it on, keep unpacked extensions enabled regardless, or reject unpacked installs without it?

Current behavior: the engine turns developer mode on for the profile before loading an unpacked extension.

**Answered (v3, 10.19):** developer mode is turned on only for the profile, and only before an unpacked load, matching stock profiles.

## Q46. Disposition of target=_blank link clicks

Chromium creates new windows both for `window.open` and for links with `target=_blank` (both reach `AddNewContents` with `NEW_FOREGROUND_TAB`). Stock announced `window.open` with 6 (10.5). Does a plain `target=_blank` link click carry 6 too, or 2 (new foreground tab)?

Current behavior: `NEW_FOREGROUND_TAB` and `NEW_POPUP` from `AddNewContents` are 6; `NEW_BACKGROUND_TAB` (modifier clicks) 3.

**Answered (spec handoff v4, runtime-observations.md 11.2): Chromium dispositions map one to one (2 foreground tab, 3 background tab, 4 PiP, 5 window, 6 popup, 8 off the record); `target=_blank` and featureless `window.open` are 2, `window.open` with features 6. Implemented in `arc_navigation_values.h`.

## Q47. Remaining ArcWebContentsConfiguration flags

What do `foreground`, `untracked` and `forceDisplayPDFInline` change in the engine (for example, does `untracked` keep a contents out of history, session restore or tab lists)? Should `disallowAutoplay` / `forceAllowAutoplay` set Chromium's per-page autoplay policy, and does stock apply them to every document of the contents? The spec's 10.8 field list also names `setupForDarkMode`, but it is missing from the interface listing of `ArcWebContentsConfiguration`. Is it a property the app sets, and what does it do?

Current behavior: accepted, no effect. Chromium recomputes `autoplay_policy` after each navigation in `ChromeContentBrowserClient`, so a sticky per-contents policy would need a Chromium patch.

**Answered (spec handoff v4, runtime-observations.md 11.2): `setupForDarkMode` is not an interface member (arc-alive never had it). `untracked` contents stay out of history and closed-tab restore; the autoplay flags are a sticky per-contents autoplay policy reapplied before every main-frame load; `foreground` and `forceDisplayPDFInline` are stored only.

## Q48. Secure state for http pages on ordinary origins

Stock reported 0 for http, but the 12 observations may all have been `127.0.0.1` (potentially trustworthy, Chromium level NONE). Chromium 156 rates plain http on other origins `WARNING`. Does stock send 0 or 2 for, say, `http://example.com/`?

Current behavior: 0 (`WARNING` counts as 2 only on cryptographic schemes).

**Answered (spec handoff v4, runtime-observations.md 11.2): 0 `NONE`, 1 `SECURE`, 2 `WARNING` or `DANGEROUS` on any scheme, so plain http on ordinary hosts is 2 (`127.0.0.1` and `localhost` stay 0, as Chromium rates them `NONE`). Implemented.

## Q49. ArcPermissionResponseType values

10.6 says the response values were not found. Which value means grant, deny, dismiss, grant once?

Current behavior: `permissions::PermissionAction` numbering (0 granted, 1 denied, 2 dismissed, 3 ignored, 5 granted once).

**Answered (spec handoff v4, runtime-observations.md 11.5): Chromium `PermissionAction` numbering; the app sends 0, 2 and 3. Matches; TODO closed.

## Q50. `getMediaContentTypes:` contents

Stock returns an `NSIndexSet` (empty on a plain page, 7.5). What does it hold while media plays? arc-alive returns `media::MediaContentType` values: 0 (persistent) while the session is controllable, 1 (transient) while it is active but not controllable, empty when inactive. Is it `MediaContentType`, `MediaAudioVideoState` (1 audio only, 2 audio and video), or something else, and for which players?

**Answered (spec handoff v4, runtime-observations.md 11.3): `MediaAudioVideoState` values per player (1 audio, 2 audio and video, 3 video), empty when none. Implemented.

## Q51. Camera and microphone without page-reported state

The mojom camera/microphone states are only set by pages that call `navigator.mediaSession.setCameraActive` / `setMicrophoneActive`. arc-alive also reports camera 1 / microphone 2 when the state is unknown (0) but Chrome's capture indicator shows the tab capturing video / audio (plain `getUserMedia`). Does stock do this, or report 0 until the page sets a state? Is screen sharing reported anywhere?

**Answered (spec handoff v4, runtime-observations.md 11.3): camera and microphone only from page Media Session state, else 0; capture, screen sharing, audio, mute, devices, PiP and VR go through `tabTraits` (Arc's table). Trait 13 is not produced (Q94).

## Q52. Volume

What range does `setVolume:error:` take (arc-alive assumes 0.0 to 1.0, clamped), what does it change (arc-alive sets `volume` on every media element of the page), and when does stock send `didChangeVolume:` (arc-alive: only after `setVolume:error:`, with the clamped value)?

**Answered (spec handoff v4, runtime-observations.md 11.3): 0.0 to 1.0, clamped, applied as Chromium's per-player volume multiplier (`chromium-patches/0061`); element volume is untouched; `didChangeVolume:` after each set.

## Q53. Seek units

What unit do `seekTo:error:` and `scrubTo:error:` take (`NSInteger`)? arc-alive assumes seconds, matching `ArcMediaPosition` (which reports seconds as doubles). Are `ArcMediaPosition.duration` / `currentTime` in seconds?

**Answered (spec handoff v4, runtime-observations.md 11.3): seconds. Matches; TODO closed.

## Q54. PiP window semantics

- (a) When does stock send `webContentsHidePiP:` as opposed to `webContentsClosePiP:`? arc-alive sends hide then close when a PiP session ends, and creates a new PiP controller (`pipControllerCreated:`) per session.
- (b) The meaning of the BOOL of `exitPictureInPicture:error:` (arc-alive: pause the video).
- (c) The numbering of `pipFeatureStateChanged:turnedOn:` (arc-alive: the `MediaSessionAction` of the PiP control whose availability changed, turnedOn = available).
- (d) Which controls the engine draws inside `videoView` and what its buttons do besides the callbacks (arc-alive: back to tab, close, and settings during auto-PiP; they only notify).

**Answered (spec handoff v4, runtime-observations.md 11.3): one controller per contents, reused; Show on start, Hide on every exit, Close only on contents destruction, then `webContentsPiPControllerDestroyed:`; the BOOL pauses when leaving and is a no-op without a session; Arc's 0 to 10 feature enum and 0 to 2 playback state; bare `videoView` without engine-drawn controls. Implemented.

## Q55. Auto-PiP and PiP flags

- `notifyAutoPipTabActivationChanged:error:` now feeds Chromium's `AutoPictureInPictureTabHelper`. What are stock's own auto-PiP rules, and how do the defaults keys `useChromiumAutoPiP`, `useChromiumAutoPiPForGMeetOnly` and `autoPictureInPictureOnWindowOccluded` (10.1) change them?
- Do `ignoreDisablePiPAttribute:` and `skipUserActivationForPiP:` apply to page-initiated `requestPictureInPicture()` (which needs a Blink change) or only to engine-initiated entry?
- Is Document Picture-in-Picture reported to the app at all?

**Answered (spec handoff v4, runtime-observations.md 11.3): no engine auto-PiP unless `useChromiumAutoPiP` / `useChromiumAutoPiPForGMeetOnly`; `ignoreDisablePiPAttribute:` applies to engine-initiated entry only (Q96); `skipUserActivationForPiP:` stored without effect (Q95); Document PiP is announced as an engine-created browser of type 3 with `pipSize`. Implemented.

## Q56. Translate completion and error callbacks

The UI delegate has `showTranslateComplete:` / `onTranslateCompleteToLanguage:` and `showTranslateError:` / `onTranslateError:`. Does stock send both of each pair, and when (bubble UI vs. event)? What are the error ints (Chromium's `translate::TranslateErrors`: 1 network, 2 initialization, 3 unknown language, 4 unsupported language, 5 identical languages, 6 translation error, 7 timeout, 8 unexpected script error, 9 bad origin, 10 script load error)? What is the first argument of `showTranslateBubble:withTargetLanguage:` (assumed: source language display name), and is it sent automatically when a foreign page loads? Is anything sent after `revertTranslation`? Current behavior: both of each pair, raw TranslateErrors values, source display name, bubble sent whenever Chromium would offer translation, nothing after revert.

**Answered (spec handoff v4, runtime-observations.md 11.4): both callbacks of each pair, `show...` first, raw `TranslateErrors`, the bubble's first argument is the source language display string, nothing after revert. Implemented; the translate scenario checks the order.

## Q57. `insertStylesheet:stylesheet:` argument order and lifetime

Which argument is the identifier and which the CSS (the identifier is presumably what `removeStylesheet:` takes)? Does the stylesheet apply only to the current document, or also to later documents of the same contents until removed? Main frame only or all frames? Current behavior: (identifier, CSS), swapped if only the first looks like CSS; kept until removed, re-applied on each new main-frame document; main frame only.

**Answered (spec handoff v4, runtime-observations.md 11.2): stylesheets persist per contents until removed and the same identifier replaces; argument order and frames open, main frame kept. Matches.

## Q58. `ArcExternalProtocolDialog.origin` and `programName` format

Is `origin` a serialized origin (`https://example.com`), a display form, or a host? What is it for browser-initiated launches? Is `programName` the handler application name? Current behavior: `FormatOriginForSecurityDisplay` (scheme shown, default port omitted), @"" when there is no or an opaque initiator; programName from LaunchServices.

**Answered (spec handoff v4, runtime-observations.md 11.2): the app shows the host of `origin` and `programName` as is; `accept:YES` is Always Open. Matches.

## Q59. What does `-[ArcWebContents consumeExternalProtocolLaunchPermission]` mean and when does the app call it?

Current behavior: consumes the transient user activation of the focused (else main) frame and returns whether there was one.

**Answered (spec handoff v4, runtime-observations.md 11.2): returns and clears Chromium's external-protocol anti-flood launch permission (`chromium-patches/0070`), shared with page launches and re-armed by user interaction. Implemented.

## Q60. `captureRegion:completion:` coordinates

Is `region` in points of the `nativeView` (top-left origin, viewport-relative), in page (document) coordinates, or in device pixels? What `NSImage.size` does the app expect from the capture methods (points or pixels)? Current behavior: viewport points, top-left origin, clipped to the viewport; image sizes in points with device-scale bitmaps (full page and region).

**Answered (spec handoff v4, runtime-observations.md 11.2): viewport points, top-left origin, image size in points with a backing-scale bitmap. Matches (low confidence); TODO closed.

## Q61. `setSafeAreaInsets:left:bottom:right:`

What does the app use it for (CSS `env(safe-area-inset-*)` for content under a toolbar, or view layout insets)? Chromium supports safe-area insets from the embedder only on Android. Current behavior: stored, no effect.

**Answered (spec handoff v4, runtime-observations.md 11.2): unused in normal browsing; stored without effect. Matches.

## Q62. `sendKeyEvent:treeId:` and `ArcKeyEventData.eventType` values (key down, key up, raw key down, char?), and whether `domCode` / `key` are DOM `code` / `key` strings

Current behavior: stub.

**Answered (spec handoff v4, runtime-observations.md 11.2): `eventType` 0 raw key down, 1 key down, 2 key up, 3 char; DOM `code` / `key`; Windows VK; `treeId` the frame's accessibility tree id (invalid ids return NO). Implemented, with `rootFrameAccessibilityTreeId`, `accessibilityTreeForTreeId:`, `performAccessibilityAction:treeId:nodeId:` and `setAccessibilityOverrideActive:` (Q91, Q92).

## Q63. Does stock `print` show print preview or the system print panel, and does `save` show a save panel or save somewhere directly?

Current behavior: system print panel; Chrome's save-page flow with a save panel on the contents' window.

**Answered (spec handoff v4, runtime-observations.md 11.2): `print` shows Chromium's print preview attached to the tab's window (system print panel only for a tab outside any window); `save` uses the save panel. Implemented.

## Q64. Does stock ask the app with `showExternalProtocolDialog:` for a scheme no application handles (Chromium only logs a console error), and for `mailto:` (Chromium launches without asking)?

Current behavior: Chromium's rules, no dialog in either case.

**Answered (spec handoff v4, runtime-observations.md 11.2): Chromium's rules, no dialog for unhandled schemes or `mailto:`. Matches.

## Q65. Google API key for translate

Translation needs a Google API key in the build (`google_api_key` / `google_default_client_id` in build/args.gn, or the `GOOGLE_API_KEY` environment variable); without one Chromium never offers or performs translation. Does stock ship with its own key, and should arc-alive ship one, let users provide one, or treat translation as unavailable?

Current behavior: unavailable, with error 2 on `translateToTargetLanguage:`.

**Answered (spec handoff v4, runtime-observations.md 11.4): arc-alive ships no vendor key. With no key (`GOOGLE_API_KEY` environment variable or the defaults key `arcAliveGoogleAPIKey`, see README) translate is disabled: `isTranslateEnabled:NO targetLanguage:@""`, no bubble, and a stray `translateToTargetLanguage:` gets `showTranslateError:2` then `onTranslateError:2`. Implemented.

## Q66. Remaining Chromium-facing defaults keys

10.1 lists `disableCompositorRecycling`, `useMetalByDefault`, `useChromiumAutoPiP`, `useChromiumAutoPiPForGMeetOnly`, `macCoalescedResizing`, `enablePageContentExtraction`, `enableTopBandColorSampling`, `enableDetailedUserActivityEvents` and `homeSurfaceExtensionEnabled` as keys shared by app and engine. Upstream Chromium 156 has no feature or switch with these meanings: compositor recycling and coalesced resizing are not Chromium features, and Metal is ANGLE's default on mac. What does the stock engine change for each when it is YES or NO? In particular, does `enablePageContentExtraction` NO turn off `AnnotatedPageContentExtraction`, which stock enables by default? Current behavior: not applied.

**Answered (spec handoff v4, runtime-observations.md 11.4): the three app-unused keys are no-ops; `AnnotatedPageContentExtraction` stays on by default; effects of the others remain open (TODO kept).

## Q67. `getNonDefaultFlags:` contents

Stock delivered an empty array in s5. Is it always empty, or does it list the profile's `chrome://flags` entries (`browser.enabled_labs_experiments`, for example `canvas-draw-element@1`)? If it lists them, in which format (flag name, `name@index`, or something else) and with which element class? Current behavior: always an empty array.

**Answered (spec handoff v4, runtime-observations.md 11.4): `NSArray<NSString *>`, logged only; empty is safe. Matches; TODO closed.

## Q68. `ArcURLLoadConfiguration` enums

What are the raw values of `method` and `cachePolicy`, and what does `didProgress:withProgress:` report (percent, bytes, or something else)? Also: which error code does stock send for a `blockLocalRequest` refusal, and does it send any callback after `cancelUrlLoad:`? Current behavior: method 0 GET, 1 POST, 2 PUT, 3 DELETE, 4 HEAD, 5 PATCH. cachePolicy 0 normal, 1 bypass cache, 2 skip validation, 3 cache only. Progress is a percent when the content length is known. Local refusals get `ERR_ACCESS_DENIED` (-10). Nothing is sent after cancel.

**Answered (spec handoff v4, runtime-observations.md 11.4): method 0 GET, 1 HEAD, 2 POST, 3 PUT; cache 0 default, 1 bypass cache; `didProgress:withProgress:` is no longer sent; `cancelUrlLoad:` after failure is a silent no-op. Implemented.

## Q69. `setExcludedDomains:`

What are the domains excluded from (ad blocker, Boosts, history, something else), what is the element type, and when does the app pass a non-empty list? Current behavior: stored, no effect.

**Answered (spec handoff v4, runtime-observations.md 11.4): the native ad blocker's host exclusions (`NSArray<NSString *>`), stored; the match rule stays open because arc-alive has no native blocker (TODO narrowed).

## Q70. `effectiveTopLevelDomainFromHost:includePrivateRegistries:`

Does it return the registrable domain (eTLD+1, `example.co.uk` for `a.b.example.co.uk`) or the public suffix itself (`co.uk`)? What does it return for IP addresses, single-label hosts and hosts that are a registry (empty string or the host)? Current behavior: eTLD+1; the host unchanged when there is none.

**Answered (spec handoff v4, runtime-observations.md 11.4): returns the public suffix itself in the host's case, `@""` for IP addresses, single-label hosts and registries. Implemented.

## Q71. `getBase64EncodedEncryptionKey`

When does the app call it, and what does it expect? Options: base64 of the Safe Storage password, of the derived AES key, or of something else entirely. Is nil acceptable? This exposes the key that protects cookies, passwords and tracked preferences, so arc-alive will not guess. Current behavior: the generated stub (logs, returns nil).

**Answered (spec handoff v4, runtime-observations.md 11.4): returns nil, implemented explicitly.

## Q72. `-[ArcLocalState getBrowserPolicy:error:]`

What are the raw values of the `browserPolicy` argument (which enterprise policies), what object class is returned, and what does stock return when the policy is not set (nil with an error, nil without one, or NSNull)? Current behavior: the generated stub (nil with an `ArcErrorDomain` error).

**Answered (spec handoff v4, runtime-observations.md 11.4): raw 0 to 8 map to the nine Dia policies; the managed (forced) preference value of the table's class is returned, else nil. On an unmanaged Mac every value is nil. Implemented (`ArcLocalState` is hand-written).

## Q73. Import enums and semantics

Raw values of `ArcImportType`, `ArcImportSourceID`, `ArcImportCategoryType` bits and `ArcImportSourceProfileLoadAccess`. Which sources stock offers on macOS (Chrome, Edge, Brave, Safari, Firefox, ...). We ask because Chromium's mac importer reads only Safari and Firefox, so Chrome-family sources would need an engine-own importer. Also:
- the argument and effect of `importPasswords:`;
- how `withAllowedExtensions:` and `withBookmarkImportTargets:` are used, and whether bookmarks are written into the profile's BookmarkModel or only returned through `getImportedBookmarksTree:`;
- what `skipExistingCookies` does;
- when `didImportLockDialogShow:withDialogBody:completion:` and `didImportSessionWindows:` are sent.

Current behavior: Chromium importer numbering, imports written to the profile and also kept for `getImportedBookmarksTree:`, headless (no lock dialog), `importPasswords:` a no-op.

**Answered (spec handoff v4, runtime-observations.md 11.5): source ids 2 to 12 (5 accepted as Edge; 12 not offered, Q102). The engine's own Chromium-family importer covers history, bookmarks, cookies, passwords and autofill/cards, decrypting with the source's Safe Storage item; the Safari importer covers bookmarks and history, with load access 1 when Safari's data is unreadable; Firefox uses Chromium's importer. The lock dialog is sent while Firefox holds its profile lock or Safari runs. `importPasswords:` imports a Safari `Passwords.csv`. Open parts: Q99 to Q102.

## Q74. Tracked-preference seed of the stock engine

Unbranded Chromium uses an empty seed for the legacy MACs and encrypted hashes in `Secure Preferences` (`CreateProfilePrefStoreManager`). Does stock use the empty seed? If it is Google-branded or has its own `pref_hash_seed.bin`, every protected preference of an existing profile fails validation in arc-alive even with the right Safe Storage key. A check: the stock `Secure Preferences` `protection.super_mac` of a profile equals HMAC-SHA256 with key "" over IOPlatformUUID + "" + the JSON of `protection.macs`; `tools/make_stock_profile.py verify` checks exactly that.

**Answered (spec handoff v4, runtime-observations.md 11.1): the seed stays empty (unbranded upstream; `tests/stock_profile/check_seed.py`). `tests/stock_profile/run.sh` validates every protected preference with the correct Keychain key; `WRONG_KEY=1 tests/stock_profile/run.sh` shows the upstream reset with a wrong key (the encrypted hash takes priority over the legacy MAC).

## Q76. Element type of `setPermissionsForOrigin:withPermissionTypes:withSiteSetting:`

The collection's class and the numbering of its elements were never observed (open-questions.md 2 lists `withPermissionTypes:` as open). Are they `ArcPermissionRequestType` (0-27, 10.6) or `ArcContentSettingsType` (0-36) values, in an NSArray or NSSet, and is `siteSetting` the same `ArcSiteSetting` as for content settings? Current behavior: NSArray/NSSet/NSIndexSet/NSNumber of `ArcPermissionRequestType`, mapped as Chromium's `RequestTypeToContentSettingsType` (plus multiple downloads -> automatic downloads, file system access -> file system write guard); 0 resets, 1-3 allow/block/ask.

**Answered (spec handoff v4, runtime-observations.md 11.5): `NSIndexSet`, `NSURL` origin, never called by the app; `ArcSiteSetting` 1 allow, 2 block. Matches; TODO closed.

## Q77. Favicon `iconTypes` / `iconType` values (refines Q25)

Chromium 156's `favicon_base::IconType` is a plain enum (0 invalid, 1 favicon, 2 touch icon, 3 touch precomposed, 4 web manifest), not a mask. Which integers does the app pass to `favicon:iconTypes:sizeInPixels:fallbackToHost:completion:`, `faviconTempFileForPage:...` and `setFaviconData:...:iconType:` (log the integer at a call site or read the constant loaded before the call), and is it a single type, a mask of `1 << type`, or Arc's own numbering? Current behavior: a mask over IconType order (1 favicon, 2 touch, 4 precomposed, 8 manifest), 0 = all, so single values 1 and 2 coincide with the plain enum but 3 and 4 are misread.

**Answered (spec handoff v4, runtime-observations.md 11.5): bit mask 1/2/4/8; the app passes 1 and 15. Matches.

## Q78. Bookmark model observer methods

`addBookmarkModelObserver:`'s object has no protocol metadata (arccore-interface.md, open-questions.md 10). Which selectors does ArcCore send to it (names and argument classes: the context, `ArcBookmarkTreeNode`, ids?), and does the app rely on per-node callbacks or a single "changed" notification, and on a "loaded" one? Current behavior: `bookmarkModelLoaded` and `bookmarkModelChanged` with no arguments, sent only if the observer responds, changes coalesced per main-loop turn and held back during extensive changes (import).

**Answered (spec handoff v4, runtime-observations.md 11.6): the observer gets Chromium-named callbacks, each only when it `respondsToSelector:`; `bookmarkModelChanged` removed. Implemented.

## Q79. Argument classes of the bookmark methods

All are `id`. For `addBookmark:withUrl:withParent:withIndexInParent:withUuid:` and the other bookmark methods: is the first argument a title `NSString`, is `withParent:` / the node argument an `ArcBookmarkTreeNode`, a UUID string, an `NSUUID` or a `nodeID`; is the URL an `NSURL`; what does a nil parent mean; what index means "append"; and what does `withParent:` of `removeBookmark:withParent:` add? Current behavior: title NSString; URL NSURL or NSString; nodes as `ArcBookmarkTreeNode`, UUID (NSUUID/string) or node id (NSNumber/decimal string); nil parent = bookmarks bar; negative or too large index appends; `removeBookmark:` fails if `parent` names another node than the bookmark's parent.

**Answered (spec handoff v4, runtime-observations.md 11.6): `NSString` titles, `NSURL`, `NSString` uuid or nil, `ArcBookmarkTreeNode` nodes, `NSInteger` indexes; lenient behavior kept for nil parent and append index.

## Q80. `ArcContentSettingsType` 1 (second geolocation entry)

Chromium 156 keeps `GEOLOCATION_WITH_OPTIONS` in the permission settings registry, not as a content setting, so `HostContentSettingsMap::GetContentSetting` cannot read it. Does the app read or write type 1 (and expect a value), or should 1 alias plain geolocation? Current behavior: type 1 maps to `GEOLOCATION_WITH_OPTIONS`, reports siteSetting 0, writes are ignored.

**Answered (spec handoff v4, runtime-observations.md 11.5): type 1 aliases geolocation for reads and writes and is never listed separately. Implemented.

## Q86. DevTools dock side and inspect mode values

10.10 gives 3 = docked right and says the app models bottom, left and undocked. Which `ArcDevToolsDisplayStyle` values are bottom, left and undocked, and which `ArcDevToolsInspectMode` values does `webContentsDevTools:inspectModeDidChange:` take? Current behavior: 3 when the front end docks (always on open), 0 when it undocks, inspect mode 0 when the element picker ends.

**Answered (spec handoff v4, runtime-observations.md 11.5, unconfirmed): undocked is now 1, docked right 3; TODO kept until confirmed at runtime.

## Q87. ArcNotification field semantics

- Is `type` Chromium's `NotificationHandler::Type` (0 persistent / service worker, 1 page, 2 extension) or `message_center::NotificationType`?
- What are the formats of `browserContextLocalID` and `browserContextQualifiedID`?
- Is `permanent` requireInteraction (`never_timeout`)?
- What does `category` hold?
- Is `priority` message_center's -2...2?
- Is `title` raw, or prefixed with the progress percentage as Chrome's macOS code does?
- Does `contextMessage` carry the origin attribution when the page gives none?
- Does the app set `iconURL` itself (it is the only readwrite property)?

Current behavior: Handler type; profile directory basename and basename plus `|incognito`; `never_timeout`; empty category; message_center priority; raw title; context message or the formatted origin; `iconURL` nil until the app sets it.

**Answered (spec handoff v4, runtime-observations.md 11.6): `type` = message_center type, `priority` = message_center priority + 2, raw title and `contextMessage`; the engine registers a `UNNotificationCategory` for buttons, reply fields and settings and names it in `category` (`@""` without actions); `iconURL` is a PNG of the page icon written off the main thread. Implemented (Q97, Q98).

## Q88. ArcNotification responses

- Which `didClick:` value means a click on the notification body (rather than a button), and which class is `input`?
- Which class does `didReceiveResponse:` take?
- Does `didClose:`'s BOOL mean "closed by the user"?

Current behavior: a negative index is a body click, 0... are action buttons, an `NSString` input is the reply. `didReceiveResponse:` accepts a `UNNotificationResponse` (default action = click, dismiss = close, a number in the action identifier = button index, `UNTextInputNotificationResponse.userText` = reply) or an `NSDictionary` with `operation` (Chromium `NotificationOperation`), `buttonIndex` and `reply`. `didClose:` passes its BOOL as `by_user`.

**Answered (spec handoff v4, runtime-observations.md 11.6): `didReceiveResponse:` takes `UNNotificationResponse`: dismiss, settings, default action (body click) and the engine's button identifiers with text input; the body-click index stays open (TODO kept).

## Q89. Save prompt requests

The request classes carry no username, origin or card details. Does the app read anything else from them or from the web contents when it shows its prompt? Does stock send `didSubmitCredentials:` for sites the user chose "never" for, and does `neverAskAgain` on an update request mean "nope" (keep the old password)? Is the credit card request also sent for server (upload) saves? Current behavior: blocklisted sites get no request (Chrome keeps its icon-only state); `neverAskAgain` on an update is "nope"; only local card saves are routed.

**Answered (spec handoff v4, runtime-observations.md 11.6): the app reads only `url` and `isUpdate`; the engine suppresses prompts for never-save sites. Matches; TODO closed.

## Q90. Extension context menu contents

Which items does stock's native menu show, in which order, and does it include the extension's `chrome.contextMenus` items for the `action` context, "Inspect popup" in developer mode, and side panel toggles? Current behavior: name, site access submenu, Options, Remove..., Pin/Unpin, Manage Extension; no `contextMenus` items, inspect or side panel entries.

**Answered (spec handoff v4, runtime-observations.md 11.6, low confidence): the menu now includes the extension's `chrome.contextMenus` action items and View web permissions; side panel toggle and Inspect popup are not offered yet (TODO kept).

## Q91. `performAccessibilityAction:treeId:nodeId:` action argument

The first argument is typed `id`; `ArcAccessibilityActionData` (exported only) has an `NSUInteger action` and a `value`. Which object does the app pass, and is `action` Chromium's `ax::mojom::Action` numbering?

Current behavior: an `NSNumber` or `ArcAccessibilityActionData` read as `ax::mojom::Action`, with `value` as the action's value; anything else returns NO.

**Answered (spec handoff v5, runtime-observations.md 12.4):** accept `ArcAccessibilityActionData`, `NSNumber` and `NSString` Chromium action names; YES once dispatched.

## Q92. Accessibility state for `accessibilityTreeForTreeId:`

Does the app turn accessibility on (`ensureBasicAccessibilityEnabled`, `setAccessibilityOverrideActive:YES`) before asking for a tree, and does stock return a tree synchronously when accessibility was off?

Current behavior: the tree comes from Chromium's accessibility tree when it exists; otherwise the first call turns on web-contents-only accessibility for that contents and returns nil until the renderer has sent the tree.

**Answered (v5, 12.4):** an `NSArray<ArcAccessibilityTreeNode *>` (the root, children nested), empty until the renderer has sent the tree; `setAccessibilityOverrideActive:` is the per-contents switch.

## Q93. `activateTab:`

What does `activateTab:` (`[U?]`, `NSError **`) do and when does the app call it: tell the engine the app made this tab active (extensions' `tabs.onActivated`, focus), or ask the engine to activate it?

Current behavior: stub (logs, returns NO).

**Answered (v5, 12.4):** an app request to make the contents Chromium's foreground, focused tab (shown, focused, activated for extensions); YES unless closed or browserless.

## Q94. Tab trait 13 (WebRTC connected)

Chromium has no tab alert for an open WebRTC peer connection. When does stock set 13: any `RTCPeerConnection` in the tab, only a connected one, only one sending media; is it cleared on close or on navigation?

Current behavior: never set.

**Answered (v5, 12.5):** while the page uses WebRTC in Chromium's performance manager sense (`PageNode::UsesWebRTC`); implemented in arc_wc_media.mm.

## Q95. `skipUserActivationForPiP:` effect

Engine-initiated entry through `requestPictureInPicture:` never needs a user activation in Chromium. Does stock use the flag to let the page's own `video.requestPictureInPicture()` / `documentPictureInPicture.requestWindow()` succeed without activation, or does it mean something else?

Current behavior: stored without effect.

**Answered (v5, 12.5):** never used by stock; stored without effect.

## Q96. `ignoreDisablePiPAttribute:YES` and Blink

Blink exits PiP right after entry for a video with `disablePictureInPicture` (`PictureInPictureControllerImpl::OnEnteredPictureInPicture`). Does stock keep such a video in PiP (a renderer change), and is the flag ever non-zero in practice?

Current behavior: with NO, engine-initiated entry is refused up front; with YES the window opens and Blink closes it again.

**Answered (v5, 12.5):** always 0 on stock; YES now refuses up front like NO, so no window flashes open.

## Q97. Notification context id formats

`browserContextLocalID` is the profile directory basename and `browserContextQualifiedID` that plus `|incognito` off the record. Is there a stock format the app compares against, for example when matching a system notification response back to a profile after relaunch?

Current behavior: as described.

**Answered (v5, 12.5):** not parsed by the app; formats kept.

## Q98. Notification icon versus favicon

The engine writes the page-provided notification `icon` to `iconURL` and leaves it nil when the page gave none. Does stock put the site's favicon there instead, or as a fallback?

Current behavior: page icon only.

**Answered (v5, 12.5):** page icon only; the favicon fallback is the app's. Unchanged.

## Q99. Keychain items and directories of Chromium-family import sources

The engine reads `Chrome Safe Storage`/`Chrome`, `Microsoft Edge Safe Storage`/`Microsoft Edge`, `Brave Safe Storage`/`Brave`, `Vivaldi Safe Storage`/`Vivaldi`, `Opera Safe Storage`/`Opera` (also for Opera GX) and `Arc Safe Storage`/`Arc`, from each browser's standard data directory. Which items and directories does stock use, especially for Opera GX, and does it read them directly with the system's Keychain prompt?

Current behavior: as described; a denied prompt ends the cookie, password and card categories with an error.

**Answered (v5, 12.6):** table confirmed; Chrome Canary's directory added, reported as Chrome (type 2).

## Q100. `ArcImportType` values and `ArcImportCategoryType` bits

Current behavior: the source id as `type`, Chromium's `ImportItem` bits as categories (1 history, 2 bookmarks, 4 cookies, 8 passwords, 64 autofill and cards). Which values does stock use for an "everything" and a bookmarks-only import, and for each source's `type`?

**Answered (v5, 12.6):** `type` is the source id; Arc's category bits 0x1 to 0x800 (cards 0x100, extensions 0x80) are mapped to Chromium's importer items; Chromium-family profiles report 0x1CF, Safari 0x3. The engine's own Arc profiles are listed as type 11.

## Q101. Import extensions and session windows

What does `availableExtensions:` deliver (element class), how does the app apply `allowedExtensions` (install from the Web Store by id?), and when is `didImportSessionWindows:` sent, with which element class?

Current behavior: `@[]`, ignored, never sent.

**Answered (v5, 12.6):** `availableExtensions:` lists `ArcExtensionInfo`; with 0x80 and nil `allowedExtensions` every importable extension is installed through the normal extension callbacks; `didImportSessionWindows:` is never sent.

## Q102. Import source 12 (Safari exported data)

How does the app hand a Safari export to the engine: `initWithSafariExportedData:profileName:name:categories:` with a zip path or a directory, and which categories?

Current behavior: not offered; the initializer is a stub.

**Answered (v5, 12.6):** not used by the app; stays not offered.

## Q103. `for:` argument of `browserContext:showDevTools:for:` and `didCloseDevTools:`

What string does stock send, what does the app do with it, and which targets (service workers, extension background pages, Inspect popup, chrome://inspect) reach this path?

Current behavior: the DevTools agent host id, the same string in both calls.

**Answered (v5, 12.6):** opaque per-window key; the agent host id is kept.

## Q104. `ArcDevToolsConnectionDialog disable`

Does disable turn remote debugging off for good, or only deny and send the user to a settings page as Chrome's "Disable" button does?

Current behavior: clears `devtools.remote_debugging.user-enabled`, then denies.

**Answered (v5, 12.6):** `disable` denies only and leaves the preference alone.

## Q105. `ArcTracingConfiguration.filePath`

Absolute or relative, and is the `.gz` file gzip of a Perfetto proto trace or JSON?

Current behavior: relative paths and nil go under `NSTemporaryDirectory()` (nil becomes `trace_log.perfetto-trace.gz`); proto trace, gzip when the name ends in `.gz`.

**Answered (v5, 12.7):** matches (absolute path, gzip Perfetto proto written before `didCompleteTracing:`).

## Q106. `cast`, `shareThisTab`, `stopSharingThisTab`

When does the app call them, what does the BOOL from `cast` mean, and when is `webContents:onShareThisTabStateChanged:` sent?

Current behavior: `cast` returns NO; the other two are no-ops; the callback is never sent.

**Answered (v5, 12.7):** matches while the engine offers no tab-capture switching; `cast` stays NO.

## Q107. `frameForDisplayId:error:`

What class is returned, in which coordinate space, and is `displayId` a `CGDirectDisplayID`?

Current behavior: `NSValue` of the `NSScreen` frame in Cocoa coordinates; nil plus an error for an unknown id.

**Answered (v5, 12.7):** matches (`NSValue` of the `NSScreen` frame for a `CGDirectDisplayID`).

## Q108. `didConsumeKey:withModifierFlags:underlyingEventType:` and `inputEvent`

When does stock send `didConsumeKey:` (every key, keys the page handled, or keys the engine handled for the app), and what are its values (macOS key code or Windows VK; `NSEventModifierFlags` or Blink modifiers; `NSEventType`)? What does the `id` in `inputEvent` count, and which events produce one? (Integration report 003, finding 1.)

Current behavior: `{"click":{"id":n}}` per left mouse down and `{"input":{"id":n,"value":<DOM key>}}` per key down, one counter per contents; `didConsumeKey:` for keys the page consumed, with the macOS key code, `NSEventModifierFlags` and `NSEventTypeKeyDown` / `KeyUp`.

**Answered (v5, 12.4):** DOM-level `click` / `input` / `selectionchange` / `copy` / `paste` with the target element's id and whole field values; `didConsumeKey:` for consumed keys only with `NSEvent.keyCode`, `NSEventModifierFlags` and Blink's keyboard type counted from raw key down.

## Q109. Crash keys stock sends

Report 003 says stock sends `onCrashKeyEmitted:value:` at startup and on navigations. Which key names and value formats, and is a key re-sent when its value is unchanged?

Current behavior: every set Crashpad string annotation, once per change, at observer registration, at startup and after committed main-frame navigations.

**Answered (v5, 12.7):** no replay at registration; each key once per change; no clears. Keys set to an empty value are not sent (Q119).

## Q110. `windowId` for engine browsers in the extension APIs

Which window ids do `chrome.windows` / `chrome.tabs` report for engine browsers in stock (`ArcBrowser.sessionId`?), and does stock honor an explicit `windowId`, `index` or `pinned` in `chrome.tabs.create`?

Current behavior: ignored; the tab goes to the opener's browser, else the key, main or a visible normal browser, announced with `browser:didCreateNewWebContents:isActive:` YES.

**Answered (v5, 12.5):** the target is the explicit `windowId`'s browser (the browser's session id), else the current one; announced after `browser:extensionGroupIdForTabWithSessionId:` with `isActive` from `active`. Extension window APIs and tab events for engine browsers are Q115.

## Q111. Fields that decide the typed-load arguments

For a typed URL the app calls `load:initiatorOrigin:transition:fromAddressBar:typedWithHttpScheme:` with (URL, nil, 1, YES, NO) on stock and (URL, nil, 0, NO, NO) on arc-alive (report 003), although arc-alive's default match has `matchType` url-what-you-typed, the same destination and `transition` "typed". Stock's match differed in relevance (1413), `deletable` YES and history `additionalData`. Which `ArcAutocompleteMatch` / `ArcAutocompleteResult` fields, or app state (for example Return before the first completion), make the app choose 1 / YES?

Current behavior: unchanged.

**Answered (v5, 12.3):** `load:initiatorOrigin:` loads as typed from the address bar (transition 1, `FROM_ADDRESS_BAR`, `typedWithHttpScheme` NO), so history counts typed visits; `perProviderMatches` lists only providers with matches.

## Q112. CPU histogram sample semantics

Units and interval of the `average...CpuPercent` samples (one core or all cores, averaged over which window), how stock splits extension processes into event and persistent ones, what "idle wakeups" counts, and when the AI service, fullscreen video, interaction, navigation, idle foreground and battery samples are filled.

Current behavior: CPU and wakeups from `ProcessMetrics` per process type, percent of one core, averaged over the sampling interval; memory footprint samples nil; the other samples nil.

**Answered (v5, 12.7):** one CPU delivery every 120 s (percent of one core x 100, child kinds 0, one scenario total), memory in separate deliveries (MB, per process then totals). Unexercised scenario mappings are Q117.

## Q113. Session id passed to restore after archiving

Which `ArcSessionID` does the app pass to `canRestoreWebContentsWithSessionId:` / `restoreWebContentsWithSessionId:` after archiving a tab: the -1 from `didCloseWithSessionID:`, the tab's `sessionId`, or another stored integer? (Report 003, finding 4.)

Current behavior: positive ids match exactly; -1, 0 or nil means the most recently closed tab of the browser's context. Both calls log the id.

**Answered (v5, 12.1):** `didCloseWithSessionID:` carries a fresh positive restore id from the session id space (-1 when nothing is restorable, including popups the page closed); only that exact id restores, and the restored contents' `sessionId` is that id.

## Q114. Right-click event path in stock

For a right click on a page in stock, which view receives `rightMouseDown:` (Chromium's `RenderWidgetHostViewCocoa`, or an app view that forwards it), and does the app intercept right clicks before AppKit dispatch (local event monitor, `sendEvent:` override)? (Report 003, finding 2: no `willShowContextMenu:` arrives.)

Current behavior: Chromium's path; every renderer context-menu request is logged ("ArcCore: context menu requested"), so the next integration run can tell "never requested" from "suppressed".

**Answered (v5, 12.2, supersedes Q16):** on NO the engine pops up Chromium's own `RenderViewContextMenu` as an `NSMenu` at the click and tells the contents when it closes; on YES it shows nothing. `selectedText` is set before the callback.

## Q115. Extension window APIs and tab events for engine browsers

Does stock report Arc windows (main and Little Arc) to extensions through `chrome.windows.getAll` / `getCurrent`, with which `type` and `focused` values, and do `tabs.onCreated` / `onActivated` / `onRemoved` fire for app-created tabs?

Current behavior: `tabs.Tab.windowId` is the browser's session id and `activateTab:` sends `tabs.onActivated`; `chrome.windows.*` sees no engine browsers and no other tab events fire for engine tabs.

**Answered (spec handoff v6, runtime-observations.md 13.4):** every `ArcBrowser` is an extension window (id = session id, normal or popup, focus and bounds from its `NSWindow`); `windows.get` / `getAll` / `getCurrent` / `getLastFocused`, `windows.onCreated` / `onRemoved` / `onFocusChanged` and `tabs.onCreated` / `onAttached` / `onDetached` / `onRemoved` work for browser-owned tabs (`chromium-patches/0077`, `0079`). Still open: last-activated order without a focused window, and `tabs.query` / `get` / `onUpdated` over engine tabs.

## Q116. Chrome Canary import profiles

What name does stock give a Chrome Canary profile, and can Chrome and Canary profiles both appear under `type` 2?

Current behavior: Canary profiles are listed as type 2 with Chrome's Keychain item and their Local State names.

**Answered (v6, 13.3):** type 2, matches.

## Q117. CPU usage-scenario totals outside navigation intervals

Which scenario total does stock fill for an idle visible foreground, typing without navigation, fullscreen video, audio only, camera capture and all windows hidden (`WhileInBackground` plus `idleWakeupsTotalWhileInBackground`)?

Current behavior: Chromium's `GetLongIntervalScenario` order from the state at the end of the interval; at most one total per delivery.

**Answered (v6, 13.2):** Chromium's long-interval scenario mapped onto the five getters, as implemented.

## Q118. Memory sample deliveries

How many memory deliveries does stock send per dump, is `rendererMemoryFootprintMb` one delivery per renderer or one aggregate, and does stock fill `totalPrivateSwapFootprintMb`, `aiServiceMemoryFootprintMb` or the `memoryPressureWindowDuration*` samples?

Current behavior: one delivery per process (private footprint in MB), then one with the totals; the others nil.

**Answered (v6, 13.2):** per-process deliveries with at most one value per field (a repeated field starts a new one), the last batch with the totals about 5 s later; swap, AI service, audio service and pressure windows nil.

## Q119. Crash keys with empty values

12.7 says empty strings are sent as set, but Crashpad's annotation list cannot tell an empty value from a cleared key. Which keys did stock send with an empty value?

Current behavior: keys set to an empty value are not sent.

**Answered (v6, 13.2):** crash keys are observed at the set call (`chromium-patches/0078`), empty values sent as `@""`, clears never sent.

## Q120. Arc's own profiles as an import source

When the engine lists Arc's own profiles as import source 11, does stock leave out the import target profile or profiles already loaded?

Current behavior: every profile of the engine's user-data-dir is listed.

**Answered (v6, 13.3):** matches.

## Q121. Imported unpacked and disabled extensions

Does stock reinstall unpacked extensions from a source profile, and are extensions disabled in the source installed, and if so installed disabled?

Current behavior: unpacked extensions whose folder still exists are installed (developer mode on); disabled ones are installed enabled.

**Answered (v6, 13.3, suggested):** Web Store extensions from the store, unpacked ones skipped, source-disabled ones disabled after install.

## Q122. `value` in `inputEvent` click JSON

Does stock's `click` JSON carry a `value` key, and with what?

Current behavior: `{"click":{"id":n,"value":""}}`.

**Answered (v6, 13.1):** `{"click":{"id":n}}` without `value`.

## Q123. `inputEvent` copy and paste values

What is `value` for `copy` and `paste`: the selected text, the pasted text, empty?

Current behavior: the selection for copy, the pasted plain text for paste.

**Answered (v6, 13.1):** matches.

## Q124. `inputEvent` for non-text controls

Does stock send anything when a checkbox, radio, range, select, date or color control changes, or for keys pressed while one is focused?

Current behavior: the DOM key for key presses on them, nothing for their DOM `input` events.

**Answered (v6, 13.1):** matches.

## Q125. `inputEvent` inside iframes

Are clicks and input inside same-site and cross-site iframes reported, and from which id space?

Current behavior: reported for every frame of the primary page, ids per renderer process.

**Answered (v6, 13.1):** matches.

## Q126. Items of the native page context menu

Stock's menu for a page body was Back, Forward, Reload, Save As..., Print..., Cast..., Translate to English, View Page Source, Inspect (12.2). Chromium's `RenderViewContextMenu` adds Chrome-window items in some contexts (for example Open Link in New Window, Open Link in Incognito Window, Search with Google Lens, Send to Your Devices, QR code). Which items does stock show for links, images, selections and editable fields, and do commands that open contents (Open Link in New Tab) reach the app as `didCreateNewWebContent:` with disposition 3?

Current behavior: Chromium's menu as built without a Chrome browser window; opening commands go through the contents' delegate as for page-opened contents.

**Answered (v6, 13.5):** the native menu drops Chromium's Open Link in Split View (its NEW_SPLIT_VIEW command needs a Chrome tab strip) and offers an engine item that opens the link with Arc's split-view disposition 9, as stock's menu has it (report 004); it drops Lens, QR code, send to devices, reading mode and profile/app items; opening commands arrive as page-opened contents (3, 5, 8); every action disposition is clamped to 0...11.

## Q127. Tab trait 13 after `close()`

12.5 says trait 13 clears on `close()` of the last peer connection. In Chromium 156 the page's `UsesWebRTC` stays set after both ends of a connected pair and their data channels are closed, and clears only when the document goes away. Did stock clear 13 right after `close()` with the page still open?

Current behavior: Chromium's performance manager state, so 13 clears when the document goes away.

**Answered (v6, 13.6, suggested):** 13 while a peer connection of the tab is connected, from content's peer connection tracking; cleared on the last close, failure or frame teardown.

## Q128. Utility process memory samples

With per-process memory deliveries in dump order, does stock send one `utilityMemoryFootprintMb` per dump or one per utility process (a second utility process would start an extra delivery before the renderers)?

Current behavior: one per utility process, each repeat starting a new delivery.

**Answered (spec handoff v7, runtime-observations.md 14.3):** matches (one generic utility sample per process under the batching rule).

## Q129. Announcement of a restored tab

Integration report 004 (finding 2): on stock the contents passed to `browser:didRestoreWebContents:withSessionId:` is an object the app already observes, announced before the callback; on arc-alive the tab stays white. Which call announces it first on stock (`browser:didCreateNewWebContents:isActive:`, a UI delegate callback, something else), with which arguments, and does the app attach or load the restored contents itself or expect the engine to have done so?

Current behavior: a new contents (initially hidden) is created, its history restored and loaded, its `url` and `title` taken from the restored entry, then announced only with `didRestoreWebContents:`.

**Answered (v7, 14.1):** only `browser:didRestoreWebContents:withSessionId:`, once, on the same browser's delegate, after the restore call returns; the app attaches inside the callback and never loads. arc-alive matches (host test); the restored contents loads its entry on its own and carries its url and title at the callback.

## Q130. Open Link in Little Arc

Stock's link menu (report 004) has Open Link in Split View and Open Link in Little Arc. Which disposition does stock send for each (split view presumably 9), and is the Little Arc item the engine's or an app item added through the model?

Current behavior: Open Link in Split View opens as page-opened contents with disposition 9; there is no Little Arc item.

**Answered (v7, 14.2):** both items are the engine's; Split View sends 9, Little Arc 10, in stock's order. Implemented (the Little Arc label is English only).

## Q131. Stock framework build size

Report 004 measures main-process RSS 57 MB above stock at startup and 150 MB after a soak, and helpers 17 MB each above stock; in the host most of the RSS difference is mapped framework pages (footprint is about 75 MB, RSS about 195 MB). What are the segment sizes of stock's `ArcCore` binary (`__TEXT`, `__DATA_CONST`, `__LINKEDIT`, symbol count), and is it an official (LTO, order file) build?

Current behavior: a non-official release build, 241 MB `__TEXT`; local symbols are stripped at packaging (`__LINKEDIT` 175 MB to 3.5 MB).

**Answered (v7, 14.4):** official build, stripped, about 216 MB arm64 `__TEXT`, no order file. arc-alive builds an official configuration with `build/args.official.gn` (ThinLTO, no PGO profile).

## Q132. Image menu items and Cast in the native menu

Report 005: stock's image menu has Capture Image... and Search Google for Image, and its page menu enables Cast... (with `isCastEnabled` YES from about 25 s after launch). Chromium builds image search only with a Chrome browser window, and has no Capture Image item. What do Capture Image... and Search Google for Image do on stock (disposition, new contents or app callback, which URL), and what does stock's Cast... item call, and what turns `isCastEnabled` YES?

Current behavior: neither image item is offered; Cast... is shown disabled; `isCastEnabled` is NO.

**Answered (spec handoff v8, runtime-observations.md 15.1 to 15.3):** Search ... for Image is Chromium's web image search on the default engine (new foreground tab, disposition 2), Capture Image... sends the full-size image to `webContents:didCaptureImage:`, `isCastEnabled` is YES once the browser holds a live contents and the Cast items open Chromium's Cast dialog. Implemented.

## Q133. WebRTC mDNS and the Local Network prompt

In the test VM the only local-network activity by arc-alive's processes is a helper (the network service) binding UDP 5353 when a page creates a WebRTC peer connection: Chromium's mDNS host-candidate obfuscation (`WebRtcHideLocalIpsWithMdns`), which on macOS 15 triggers the Local Network prompt once per code signature. Media Router discovery does not start without a Cast interaction. Does stock's engine keep that feature on (its network service binding 5353 on WebRTC pages), or disable it among its fixed feature overrides?

Current behavior: Chromium's default (on); the prompt can appear on the first WebRTC page per signature.

**Answered (spec handoff v9, runtime-observations.md 16.1):** stock keeps it on and opens UDP 5353 at the first WebRTC page, never at launch; matches (checked by the idle group).

## Q134. Notification permission left unanswered

Report 007: with the notification prompt left open and the test moving on, the page's `requestPermission()` resolved "default" on arc-alive and never on stock. Which app calls arrive in that sequence on both engines (a `willAskForPermission:` completion with which value, `webContentsClosePermission:`, a tab switch or navigation), so the engine can tell a dismissal from an abandoned prompt?

Current behavior: a completion value other than 0, 1, 3 and 5 dismisses the request (`Dismiss`), which resolves "default".

**Answered (v9, 16.2):** a hidden tab's prompt closes and is asked again when shown; a completion after the engine's close is not a decision. Implemented.

## Q135. Inline completion of a typed history URL

Report 007, finding 6: after a relaunch, typing `127.0.0.1:8765/pa` makes arc-alive inline-complete `page2.html` and rank an open-tab "Error response" match first, while stock completes nothing inline and lists the typed text first. Which `ArcAutocompleteResult` stock returns for that input (default match type, `inlineAutocompleteText`, `allowedToBeDefaultMatch`, relevance of the first three matches, `hasTabMatch`), and with which `preventInlineAutocomplete` value the app calls?

Current behavior: Chromium's controller with the app's `preventInlineAutocomplete`; typed visits count since Q111.

**Answered (v9, 16.3):** matches; report 007's stock result was a test artifact.

## Q142. Closing an extension popup with Cmd-W

Report 008 and runtime-observations.md 18.2: with the popup window key, Cmd-W reaches Archive Tab (`closeCurrentItem:`), the app closes the popup, and the engine then sends `browser:didCloseExtensionPopup:`. Which engine call, if any, does the app make to close it (`-[ArcWebContents close]`, releasing the popup's `ArcWebContents`, only closing or ordering out its `BrowserExtensionWindow`, or something else), and does stock also close the popup when its window resigns key (a click into the main window)?

Current behavior: the engine closes the popup's contents when the window that hosts its `nativeView` closes (`NSWindowWillCloseNotification`), then sends `browser:didCloseExtensionPopup:`; `close` from the app works as before. Losing key does not close it.

## Q143. Page links to `arc://`

Runtime-observations.md 18.4: a page link to `arc://version` does nothing and sends no navigation callback, while `window.open("arc://version")` creates contents whose target is `about:blank#blocked`. Is the link dropped before the engine reports a start for every frame (main frame and subframes, with and without a user gesture), and does the same hold for other URLs a web page may not request (for example `chrome-extension://<id>/` without web-accessible resources, `file://`)?

Current behavior: renderer-initiated navigations to `arc://` in any frame are dropped silently (no start); other blocked URLs keep Chromium's `about:blank#blocked` navigation.

## Q144. Which unconsumed keys does the engine hand to the main menu?

Integration report 009, finding 2: stock hands Shift-Space and the arrow keys a page did not consume to `-[NSMenu performKeyEquivalent:]`, but not characters typed into a text field or Esc while a page loads. What is the rule: a modifier (Command, Control, Option, Shift) or a function key, the absence of inserted text, the key-down's edit commands, or something else? Is a Shift-letter typed into a field handed over?

Current behavior: a key-down the page did not consume is handed over when it carries Command, Control, Option or Shift, or AppKit's function-key flag (arrows, F-keys, Home/End, Page Up/Down); typed characters without a modifier and Esc are not.

## Q145. `ArcBrowserContextEffects` host patterns, values and timing

The spec gives only the selectors. Open points:

1. The form of `hostPattern` (a host, `*.host`, a match pattern such as `https://*.example.com/*`, a registrable domain), whether a plain host also matches its subdomains, and which schemes are covered. Is the argument of `unregisterColorFilter:`, `unregisterColorScheme:` and `unregisterZoomFactor:` the host pattern, and that of `unregisterScript:` / `unregisterStylesheet:` the identifier?
2. Scripts: main world or an isolated world, run at document start, DOMContentLoaded or load, main frame only or all frames, and does registering run the script in pages that are already open?
3. The 20 floats of `registerColorFilter:` and `ArcHSLAMatrix`: a row-major 4x5 matrix in HSLA space as in Skia's `SkColorFilters::HSLAMatrix` (H, S, L, A in 0..1), applied by the compositor to the whole page?
4. `registerColorScheme:` / `applyColorScheme:` values (0 system, 1 light, 2 dark?) and whether they set `prefers-color-scheme`, force a dark rendering, or both.
5. `registerZoomFactor:`: a per-tab zoom that never reaches Chromium's per-host zoom preferences, or the per-host zoom itself? Does a later user zoom on a boosted page replace it?
6. When a tab has its own `applyColorFilter:` / `applyColorScheme:` and its host also has a registered one, which wins?

Current behavior: patterns `*` (http and https), a host matching itself and its subdomains, `*.host`, or `scheme://host/path` with `*` wildcards; unregister by pattern or identifier as above. Stylesheets are adopted sheets applied to the main document of every matching page and removed live; scripts run once per matching main document at DOMContentLoaded in their own isolated world and are not run in already open pages. The colour filter is applied in the page as an SVG filter on the root element: hue offset (m4) as a hue rotation, saturation (m6, m9) as a saturation factor, lightness (m12, m14) and alpha (m18, m19) as linear transfers; the other terms are ignored. Colour scheme 1 forces light and 2 dark through the contents' colour mode (`prefers-color-scheme`), other values follow the system. Zoom is a temporary zoom on the page's frame, not stored per host. The tab's own filter and scheme win over registered ones.

## Q146. The Boost IDE page protocol

`ArcWebContentsBoostIDE` and `ArcWebContentsBoostIDEDelegate` carry JSON strings between a Boost editor page and the app, but the page side is not in the spec. Which page is the editor (a page in Arc's bundle, a remote URL, and what does `--custom-boost-ide` take), how does the page send a command (a global function, `postMessage`, a custom scheme) and how does it receive `sendResponse:` / `sendErrorResponse:` / `sendEvent:` (callback, event name, payload shape)? When exactly does stock send `boostIDEDidOpen:` and `boostIDEWillClose:`?

Current behavior: only pages whose URL starts with the `--custom-boost-ide` value get the bridge (none without the switch). The page calls `arcBoostIDEExecuteCommand(JSON.stringify({command, json}))`, which reaches `boostIDE:didRequestExecuteCommand:jsonString:`; the three send methods dispatch an `arcboostide` event on `window` with `detail` `{type: "response" | "error" | "event", name, json}`. `boostIDEDidOpen:` follows the commit of such a page, `boostIDEWillClose:` comes when the tab leaves it or closes.

## Q147. Chromium session files, native windows and sign-in

Owner report on the 159 base: Settings > "You and Google" offered "Sign in to Chromium", which opened a Chromium-native browser window and made Chromium write its own `Sessions/` files. Runtime-observations.md 10.12 says stock profiles keep `Sessions/Tabs_*` (tab entries only). Open points:

1. Does stock's engine ever write `Sessions/Session_*` or `Sessions/Apps_*` (Chromium's window and tab state for its own browsers), or only `Tabs_*`?
2. Is Chromium account sign-in (and with it DICE web sign-in interception, the sign-in WebUI pages, the profile picker) off in stock? The owner sees only a "Your <product>" row under "You and Google" and no sign-in card, no Sync or Google services row and no import row.
3. When Chromium's own code would open a browser window (session or tab-restore window entries, a settings link from a page without a browser, app windows), does stock open the pages in the app's window, drop them, or do nothing?

Current behavior: Chromium's `SessionService` and `AppSessionService` are not created, so no `Session_*` or `Apps_*` files are written; `Tabs_*` is unchanged. Sign-in is off (`signin.allowed` false at every start, so no DICE and no sign-in promos), the sign-in messages of Settings do nothing, the sign-in, sync and profile picker pages fail like an unknown host, and Settings' "You and Google" lists only the profile row. A Chromium browser that Chromium code creates anyway is never shown; once the creating task is done its pages open as new tabs of the app's frontmost window (as `chrome.tabs.create` does) and it is closed. Navigations that would need a Chromium browser go to the source tab's delegate, or to the frontmost app window when there is no source tab.

## Q148. Product name and logo in Chromium's pages

Owner report: internal pages said "Chromium" ("Make Chromium your own", "About Chromium") and showed Chromium's logo. What does stock show in Settings, About and the version page: the app's name (`CFBundleDisplayName`/`CFBundleName`) everywhere Chromium names the product, and the app's icon as the logo? Does the version page's company and copyright come from the app (its `NSHumanReadableCopyright`)?

Current behavior: every localized string that names Chromium as the product names the host app instead (read from the main bundle at runtime; "Chromium" stays where it names the open source project or its authors); `chrome://theme/current-channel-logo` is the host app's icon at the requested scale, and toolbars no longer switch to Chromium's dark logo; the version page takes its company and copyright from the host app's `NSHumanReadableCopyright` when it has one.
