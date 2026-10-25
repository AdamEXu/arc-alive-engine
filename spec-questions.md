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

## Q10. World and reason for `executeJavascript:reason:completion:`

Which JavaScript world does the stock engine run scripts in (page main world or an isolated world), with or without a user gesture, and what does `reason` change?

Current behavior: main world, no user gesture, `reason` ignored; result is the JSON form of the value (`@"null"` for undefined/null), BOOL YES on success.

## Q11. Text-field state properties

How do `undoableFieldActive`, `freeformTextFieldActive`, `passwordTextFieldActive` and `hasDirtyTextField` differ?

Current behavior: the first two follow "focused node is editable", the password one stays NO, and `hasDirtyTextField`/`hadFormOrUserEdits` turn YES on the first key event in an editable field and reset on each committed navigation.

## Q12. Dispositions and policy values for new windows

`ArcNavigationAction.navigationDisposition` was 6 for `window.open` and 1 for a normal load, `didCreateNewWebContent:...disposition:` carried 2, and `decidePolicyForNavigationAction:` returned 2 and 1. Are these `WindowOpenDisposition` values or an Arc enum, and what does each policy value mean?

Current behavior: dispositions are Chromium `WindowOpenDisposition` raw values, navigation type is the page transition core value (4 for script-opened windows), and policy 0 cancels while any other value allows.

## Q13. `ArcPermissionRequestType` and `ArcPermissionResponseType` values

Only geolocation (16) is known. What are the other request types, and what values does the completion return?

Current behavior: geolocation is 16, every other type is 1000 + `permissions::RequestType`; responses follow `permissions::PermissionAction` (0 grant, 1 deny, 2 dismiss, 3 ignore, 5 grant once); quiet reason is 0 or `QuietUiReason` + 1.

## Q14. `ArcSecureContext.state` values

0 was seen for http and 1 after a load. Which states exist?

Current behavior: the raw `security_state::SecurityLevel`.

## Q15. `ArcContextMenuElementInfo.inputType` / `nodeType`

Which values do these two properties carry?

Current behavior: `inputType` is `blink::mojom::FormControlType` + 1 (0 = none), `nodeType` is `ContextMenuDataMediaType`.

## Q16. Context menu model and item delegate

What does `-[ArcMenuItemModel setDelegate:]` expect, which items and types does the engine put in the model, and what should happen when `willShowContextMenu:` returns NO?

Current behavior: a small model (link, image, edit or navigation items; types 0 command, 2 separator), the delegate is stored and never called, and no native menu is shown in either case.

## Q17. `ArcFreezingVoteType`

What do votes 0 and 1 mean (allow freezing, prevent freezing)?

Current behavior: tokens are recorded and cleared, with no effect on page freezing.

## Q18. Unapplied `ArcWebContentsConfiguration` flags

What should `foreground`, `untracked`, `forceDisplayPDFInline`, `disallowAutoplay`, `forceAllowAutoplay` and `forcedViewSize` do?

Current behavior: accepted, no effect.

## Q19. Media session callbacks

When does the engine send `didChangeMediaSessionState:`, the camera/microphone states and available actions beyond what accompanies each provisional navigation?

Current behavior: media session state 3, camera 0 and microphone 0 with every provisional navigation start, and an empty `NSMutableIndexSet` of available actions at render-view-ready; nothing else is observed.

## Q20. DevTools display styles, inspect modes and panel names

Only `ArcDevToolsDisplayStyle` 3 (docked) was observed (runtime-observations.md 7.13). Which values stand for undocked or other dock sides, which `ArcDevToolsInspectMode` values exist (`webContentsDevTools:inspectModeDidChange:`), and which panel names should `-[ArcWebContentsDevTools currentPanel:error:]` deliver?

Current behavior: `webContentsDevTools:displayAs:` gets 3 when the front end is docked (always on open) and 0 when it undocks; `inspectModeDidChange:` gets 0 when the element picker ends; `currentPanel:error:` returns NO with an error.

## Q21. tryToCloseSkipBeforeUnloadHandlers:callback: result when a beforeunload handler cancels

Only 0 (closed) was observed (7.9). What value does the callback get when the user keeps the page open in a beforeunload dialog?

Current behavior: the browser stays open and every pending callback gets 1.

## Q22. ArcCookie sameSite and expirationDate encoding

Which `NSInteger` values does `ArcCookie.sameSite` use for unspecified, none, lax and strict, and is `expirationDate` seconds since 1970 (as in chrome.cookies)?

Current behavior: Chromium's `net::CookieSameSite` values (-1 unspecified, 0 none, 1 lax, 2 strict); `expirationDate` is seconds since the Unix epoch, 0 for session cookies; `hostOnly` YES drops the domain when setting.

## Q23. Restore selectors

How many closed tabs should be restorable through `canRestoreWebContentsWithSessionId:` / `restoreWebContentsWithSessionId:`, should they survive a relaunch, and what do `-[ArcBrowserApplication restoreBrowser:withSessionID:browserCreatedCallback:finishedCallback:]` and `-[ArcBrowser restoreForeignTab:]` do (neither was observed, 7.11)?

Current behavior: the last 25 tabs closed in this launch keep their navigation history and are restorable once, into the browser asked, answered with `browser:didRestoreWebContents:withSessionId:` carrying the closed tab's id; `restoreBrowser:` calls `finishedCallback` with nil asynchronously and never `browserCreatedCallback`; `restoreForeignTab:` returns nil.

## Q24. ArcContentSettingsType, ArcSiteSetting and ArcSiteSettingInfo.permissionType values

`getContentSettingForOrigin:withContentSettingType:` with 29 returned `permissionType` 28 and `siteSetting` 0 (7.5). Are these Chromium's `ContentSettingsType` and `ContentSetting` numbers, and in which Chromium version's numbering (156 added `GEOLOCATION_WITH_OPTIONS`, which shifts later values)? What is `permissionType`?

Current behavior: values are passed through as Chromium 156 `ContentSettingsType` / `ContentSetting` (0 default, 1 allow, 2 block, 3 ask, 4 session only); `siteSetting` 0 means the origin has no user rule of its own; `permissionType` equals the content settings type; types that are not content settings report 0 and are ignored when setting.

## Q25. iconTypes in the favicon methods

Is the `iconTypes` argument of `favicon:iconTypes:sizeInPixels:fallbackToHost:completion:`, `faviconTempFileForPage:...` and the `iconType` of `setFaviconData:...` a bit mask, and which bits mean what?

Current behavior: read as Chromium's former IconType mask (1 favicon, 2 touch icon, 4 precomposed touch icon, 8 web manifest icon), 0 means all; `setFaviconData:` uses the single type if exactly one bit is set, else favicon.

## Q26. ArcSearchEngine url template format and status

Does the app pass search URLs with `%s` or `{searchTerms}` to `init:keyword:url:faviconUrl:`, which form does it expect back from `getSearchEngines` / `getDefaultSearchEngine`, and what does `status` mean (stock showed 0 for prepopulated engines)?

Current behavior: `%s` is converted to `{searchTerms}` when adding; URLs are returned in Chromium's `{searchTerms}` form; `status` is always 0.

## Q27. Language strings in translate callbacks

`didDetermineSourceLanguage:` carried @"English". Are `targetLanguage` and the `supportedTranslateLanguages` entries display names too, or language codes, and in which locale?

Current behavior: display names in the browser's application locale for all three. An undetermined language arrives as @"und" and is passed through unchanged.

## Q30. ArcDownloadItem.currentState values

runtime-observations.md 7.6 shows 1 while a download is in progress and 2 once complete, but not the values for cancelled, interrupted or any "none" state.

Current behavior: Chromium's `DownloadItem::DownloadState` plus one (1 in progress, 2 complete, 3 cancelled, 4 interrupted; 0 when the download no longer exists).

## Q31. Status codes of deleteUrlsFromHistory:completion: and expireHistory:completion:

The `NSInteger` passed to both completions is not described.

Current behavior: 0 when the request was handed to the history service (for expiry, after it finished); 1 when there is no history service (off-the-record or unloaded profile).

## Q32. Argument of -[ArcBrowserContextHistory expireHistory:completion:]

Its class is not known (a URL list, a date, query options?).

Current behavior: `ArcHistoryQueryOptions` expires visits between `beginTime` and `endTime` (open ends allowed); an `NSDate` expires everything before it; an `NSArray`/`NSSet` of `NSURL` or URL strings expires all visits to those URLs; nil or anything else expires all history.

## Q33. Argument of -[ArcBrowserContextDownloads startDownload:error:]

Its class is not known.

Current behavior: an `NSURL` or a URL string is downloaded as a browser-initiated download with no initiator, frame or referrer; anything else fails with an `ArcErrorDomain` error.

## Q34. ArcHistoryQueryOptions.duplicateHandlingPolicy and matchingAlgorithm values

The app sets both but the values are not known.

Current behavior: Chromium's `QueryOptions` values (0 remove all duplicates, 1 per day, 2 keep all; `matchingAlgorithm` 1 = always prefix search, else default); out-of-range policies keep the default (remove all duplicates). `maxResults` 0 means unlimited.

## Q40. Autocomplete completion BOOL, superseded queries and match type strings

The completion of `autocomplete:cursorPosition:preventInlineAutocomplete:startFresh:keyword:error:completion:` takes `(ArcAutocompleteResult *, BOOL)`. Is the BOOL the "done" state, what happens to completions of a query superseded by the next keystroke, and is `matchType` Chromium's `AutocompleteMatchType::ToString` form (integration-reports/001.md shows `url-what-you-typed`, `search-what-you-typed`)?

Current behavior: the BOOL is YES once per query when the controller is done; superseded queries get no further calls; `matchType` uses Chromium's strings and `providerType` the provider name.

## Q41. Provider bits of createAutocompleteControllerWithProviders:

Which bits does the `providers` argument use?

Current behavior: Chromium's `AutocompleteProvider::Type` bits; 0 selects the default providers.

## Q42. ArcExtensionInstallResult values

Which values does the install completion deliver?

Current behavior: Chromium's `webstore_install::Result` numbering: 0 success, 1 other error, 5 invalid id, 8 invalid manifest, 10 user cancelled; failed unpacked installs report 8.

## Q43. Extension popup sizing

How is an extension popup's size reported to the app, and is `didResizeExtensionPopup:size:` (or similar) expected?

Current behavior: the popup is a hidden `ArcWebContents`; no resize callback is sent.

## Q44. showExtensionContextMenu: delivery

How does the engine deliver the extension context menu the app asks for with `-[ArcBrowser showExtensionContextMenu:]`?

Current behavior: not implemented.

## Q45. Developer mode for unpacked extensions

Chromium keeps unpacked extensions disabled unless the profile's developer-mode preference is on. Does stock turn it on, keep unpacked extensions enabled regardless, or reject unpacked installs without it?

Current behavior: the engine turns developer mode on for the profile before loading an unpacked extension.
