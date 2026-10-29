#ifndef ARC_CORE_ARC_ENGINE_HOOKS_H_
#define ARC_CORE_ARC_ENGINE_HOOKS_H_

namespace arc {

// arc_web_login.mm: HTTP auth prompts of engine tabs go to the app.
void InstallWebLoginHandlerFactory();

// arc_context_devtools.mm: DevTools windows and remote debugging prompts go
// to the app; engine tabs are DevTools "page" targets.
void InstallContextDevToolsHooks();

// arc_branding.mm: profiles named with Chromium's placeholder take the host's.
void RenameChromiumDefaultProfileNames();

}  // namespace arc

#endif  // ARC_CORE_ARC_ENGINE_HOOKS_H_
