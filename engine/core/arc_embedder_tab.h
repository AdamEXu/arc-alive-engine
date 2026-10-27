#ifndef ARC_CORE_ARC_EMBEDDER_TAB_H_
#define ARC_CORE_ARC_EMBEDDER_TAB_H_

#include <memory>

namespace content {
class WebContents;
}  // namespace content

namespace arc {

// The tabs::TabInterface of an engine-owned WebContents, which owns Chrome's
// per-tab helpers (tabs::TabFeatures::InitForEmbedder, chromium-patches/0006).
// Must be destroyed before the WebContents.
class EmbedderTab {
 public:
  virtual ~EmbedderTab() = default;

  // Returns null if `contents` is already a tab.
  static std::unique_ptr<EmbedderTab> Create(content::WebContents* contents);
};

}  // namespace arc

#endif  // ARC_CORE_ARC_EMBEDDER_TAB_H_
