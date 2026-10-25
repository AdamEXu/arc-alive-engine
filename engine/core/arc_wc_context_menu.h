#ifndef ARC_CORE_ARC_WC_CONTEXT_MENU_H_
#define ARC_CORE_ARC_WC_CONTEXT_MENU_H_

namespace content {
struct ContextMenuParams;
class RenderFrameHost;
}  // namespace content

namespace arc {

// Pops up Chromium's own page context menu (RenderViewContextMenu) for a
// request the app did not handle (runtime-observations.md 12.2). Closing it
// notifies the contents, so later requests are not dropped.
void ShowNativeContextMenu(content::RenderFrameHost& render_frame_host,
                           const content::ContextMenuParams& params);

}  // namespace arc

#endif  // ARC_CORE_ARC_WC_CONTEXT_MENU_H_
