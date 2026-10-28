#import "arc/core/arc_effects.h"

#include <algorithm>
#include <array>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#import "arc/api/ArcCore.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/compiler_specific.h"
#include "base/functional/callback_helpers.h"
#include "base/json/string_escape.h"
#include "base/memory/raw_ptr.h"
#include "base/no_destructor.h"
#include "base/observer_list.h"
#include "base/scoped_observation.h"
#include "base/strings/pattern.h"
#include "base/strings/string_util.h"
#include "base/strings/stringprintf.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/supports_user_data.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "content/public/browser/global_routing_id.h"
#include "content/public/browser/host_zoom_map.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "net/base/apple/url_conversions.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "ui/color/color_provider_manager.h"
#include "ui/color/color_provider_source.h"
#include "ui/color/color_provider_utils.h"
#include "ui/native_theme/native_theme.h"
#include "ui/native_theme/native_theme_observer.h"
#include "url/gurl.h"

namespace arc {
namespace {

// Boost scripts run like extension content scripts: in an isolated world,
// once the main document has been parsed. Content caps embedder world ids at
// ISOLATED_WORLD_ID_MAX and extensions take the ids above Chrome's, so the
// engine's internal world is the only one free of collisions.
// TODO(arc-alive): spec-questions.md Q145 (world and timing).
constexpr int32_t kBoostScriptWorldId = ISOLATED_WORLD_ID_CHROME_INTERNAL;

using Matrix = std::array<float, 20>;

// ArcColorScheme as far as the spec allows: 1 light, 2 dark, anything else
// follows the system. TODO(arc-alive): spec-questions.md Q145.
std::optional<ui::ColorProviderKey::ColorMode> ColorModeFor(NSInteger scheme) {
  switch (scheme) {
    case 1:
      return ui::ColorProviderKey::ColorMode::kLight;
    case 2:
      return ui::ColorProviderKey::ColorMode::kDark;
    default:
      return std::nullopt;
  }
}

std::string PatternString(id pattern) {
  if ([pattern isKindOfClass:[NSString class]]) {
    return base::SysNSStringToUTF8(pattern);
  }
  if ([pattern isKindOfClass:[NSURL class]]) {
    return base::SysNSStringToUTF8([pattern absoluteString]);
  }
  return pattern ? base::SysNSStringToUTF8([pattern description])
                 : std::string();
}

bool HostMatches(std::string pattern, const std::string& host) {
  pattern = base::ToLowerASCII(pattern);
  if (pattern == "*") {
    return true;
  }
  if (base::StartsWith(pattern, "*.")) {
    pattern.erase(0, 2);
  }
  if (pattern.empty()) {
    return false;
  }
  return host == pattern || base::EndsWith(host, "." + pattern);
}

bool IsIdentity(const Matrix& m) {
  for (size_t i = 0; i < m.size(); ++i) {
    if (m[i] != (i % 6 == 0 ? 1.0f : 0.0f)) {
      return false;
    }
  }
  return true;
}

// The matrix is row-major 4x5 over HSLA (Skia's HSLAMatrix layout). Pages can
// only be filtered in RGB, so the diagonal and offsets map onto a hue
// rotation, a saturation factor and linear lightness and alpha; the other
// terms are ignored. TODO(arc-alive): spec-questions.md Q145.
std::string ColorFilterScript(const std::optional<Matrix>& matrix) {
  std::string values = "null";
  if (matrix && !IsIdentity(*matrix)) {
    const Matrix& m = *matrix;
    float saturation = std::max(0.0f, m[6] + 2 * m[9]);
    values = base::StringPrintf(
        "{hue:%g,saturation:%g,slope:%g,intercept:%g,alphaSlope:%g,"
        "alphaIntercept:%g}",
        m[4] * 360.0f, saturation, m[12], m[14], m[18], m[19]);
  }
  return "(function(v) {"
         "  const id = '__arcAliveEffectsColorFilter';"
         "  const ns = 'http://www.w3.org/2000/svg';"
         "  let sheet = document.__arcAliveEffectFilterSheet;"
         "  let svg = document.getElementById(id + 'Svg');"
         "  if (!v) {"
         "    if (svg) svg.remove();"
         "    if (sheet) {"
         "      document.adoptedStyleSheets ="
         "          document.adoptedStyleSheets.filter(s => s !== sheet);"
         "      document.__arcAliveEffectFilterSheet = null;"
         "    }"
         "    return;"
         "  }"
         "  if (!svg) {"
         "    svg = document.createElementNS(ns, 'svg');"
         "    svg.id = id + 'Svg';"
         "    svg.setAttribute('aria-hidden', 'true');"
         "    svg.setAttribute('style', 'position:absolute;width:0;height:0;"
         "overflow:hidden;pointer-events:none');"
         "    const filter = document.createElementNS(ns, 'filter');"
         "    filter.id = id;"
         "    filter.setAttribute('color-interpolation-filters', 'sRGB');"
         "    const hue = document.createElementNS(ns, 'feColorMatrix');"
         "    hue.setAttribute('type', 'hueRotate');"
         "    const sat = document.createElementNS(ns, 'feColorMatrix');"
         "    sat.setAttribute('type', 'saturate');"
         "    const transfer = document.createElementNS(ns,"
         "        'feComponentTransfer');"
         "    for (const c of ['R', 'G', 'B', 'A']) {"
         "      const f = document.createElementNS(ns, 'feFunc' + c);"
         "      f.setAttribute('type', 'linear');"
         "      transfer.appendChild(f);"
         "    }"
         "    filter.append(hue, sat, transfer);"
         "    svg.appendChild(filter);"
         "  }"
         "  if (!svg.isConnected) document.documentElement.appendChild(svg);"
         "  const [hue, sat, transfer] = svg.firstChild.children;"
         "  hue.setAttribute('values', String(v.hue));"
         "  sat.setAttribute('values', String(v.saturation));"
         "  for (const f of transfer.children) {"
         "    const alpha = f.localName === 'feFuncA';"
         "    f.setAttribute('slope', String(alpha ? v.alphaSlope : v.slope));"
         "    f.setAttribute('intercept',"
         "        String(alpha ? v.alphaIntercept : v.intercept));"
         "  }"
         "  if (!sheet) {"
         "    sheet = new CSSStyleSheet();"
         "    sheet.replaceSync('html { filter: url(#' + id + ') !important; }');"
         "    document.__arcAliveEffectFilterSheet = sheet;"
         "    document.adoptedStyleSheets ="
         "        [...document.adoptedStyleSheets, sheet];"
         "  }"
         "})(" +
         values + ");";
}

std::string StylesheetScript(const std::string& identifier,
                             const std::string* css) {
  return "(function(id, css) {"
         "  const sheets = document.__arcAliveEffectSheets ||"
         "      (document.__arcAliveEffectSheets = new Map());"
         "  let sheet = sheets.get(id);"
         "  if (css === null) {"
         "    if (sheet) {"
         "      document.adoptedStyleSheets ="
         "          document.adoptedStyleSheets.filter(s => s !== sheet);"
         "      sheets.delete(id);"
         "    }"
         "    return;"
         "  }"
         "  if (!sheet) {"
         "    sheet = new CSSStyleSheet();"
         "    sheets.set(id, sheet);"
         "    document.adoptedStyleSheets ="
         "        [...document.adoptedStyleSheets, sheet];"
         "  }"
         "  sheet.replaceSync(css);"
         "})(" +
         base::GetQuotedJSONString(identifier) + ", " +
         (css ? base::GetQuotedJSONString(*css) : std::string("null")) + ");";
}

class WebContentsEffects;

struct Injection {
  std::string identifier;
  std::string pattern;
  std::string source;
};

// One per profile: what ArcBrowserContextEffects registered. Lives as long as
// the profile, so it outlives every engine contents of the profile.
class EffectsRegistry : public base::SupportsUserData::Data {
 public:
  ~EffectsRegistry() override;

  static EffectsRegistry* Get(Profile* profile) {
    if (!profile) {
      return nullptr;
    }
    auto* registry =
        static_cast<EffectsRegistry*>(profile->GetUserData(UserDataKey()));
    if (!registry) {
      auto owned = std::make_unique<EffectsRegistry>();
      registry = owned.get();
      profile->SetUserData(UserDataKey(), std::move(owned));
    }
    return registry;
  }

  void AddContents(WebContentsEffects* contents) { contents_.insert(contents); }
  void RemoveContents(WebContentsEffects* contents) {
    contents_.erase(contents);
  }

  void SetInjection(std::vector<Injection>& list, Injection injection) {
    for (Injection& entry : list) {
      if (entry.identifier == injection.identifier) {
        entry = std::move(injection);
        return;
      }
    }
    list.push_back(std::move(injection));
  }

  void RemoveInjection(std::vector<Injection>& list,
                       const std::string& identifier) {
    std::erase_if(list, [&](const Injection& entry) {
      return entry.identifier == identifier;
    });
  }

  template <typename T>
  static const T* Lookup(const std::vector<std::pair<std::string, T>>& list,
                         const GURL& url) {
    const T* found = nullptr;
    for (const auto& [pattern, value] : list) {
      if (EffectsHostPatternMatches(pattern, url)) {
        found = &value;
      }
    }
    return found;
  }

  template <typename T>
  static void Set(std::vector<std::pair<std::string, T>>& list,
                  const std::string& pattern,
                  T value) {
    for (auto& entry : list) {
      if (entry.first == pattern) {
        entry.second = std::move(value);
        return;
      }
    }
    list.emplace_back(pattern, std::move(value));
  }

  template <typename T>
  static void Remove(std::vector<std::pair<std::string, T>>& list,
                     const std::string& pattern) {
    std::erase_if(list,
                  [&](const auto& entry) { return entry.first == pattern; });
  }

  void Changed();

  std::vector<Injection> scripts;
  std::vector<Injection> stylesheets;
  std::vector<std::pair<std::string, Matrix>> color_filters;
  std::vector<std::pair<std::string, NSInteger>> color_schemes;
  std::vector<std::pair<std::string, float>> zoom_factors;

 private:
  static const void* UserDataKey() {
    static const int key = 0;
    return &key;
  }

  std::set<raw_ptr<WebContentsEffects>> contents_;
};

// Forces light or dark for one contents; otherwise the same key as the
// contents' default source (the web native theme).
class ForcedColorModeSource : public ui::ColorProviderSource,
                              public ui::NativeThemeObserver {
 public:
  explicit ForcedColorModeSource(ui::ColorProviderKey::ColorMode mode)
      : mode_(mode) {
    observation_.Observe(ui::NativeTheme::GetInstanceForWeb());
  }

  void SetMode(ui::ColorProviderKey::ColorMode mode) {
    if (mode_ != mode) {
      mode_ = mode;
      NotifyColorProviderChanged();
    }
  }

  const ui::ColorProvider* GetColorProvider() const override {
    return ui::ColorProviderManager::Get().GetColorProviderFor(
        GetColorProviderKey());
  }

  ui::RendererColorMap GetRendererColorMap(
      ui::ColorProviderKey::ColorMode color_mode,
      ui::ColorProviderKey::ForcedColors forced_colors) const override {
    ui::ColorProviderKey key = GetColorProviderKey();
    key.color_mode = color_mode;
    key.forced_colors = forced_colors;
    return ui::CreateRendererColorMap(
        *ui::ColorProviderManager::Get().GetColorProviderFor(key));
  }

  void OnNativeThemeUpdated(ui::NativeTheme* theme) override {
    NotifyColorProviderChanged();
  }

 protected:
  ui::ColorProviderKey GetColorProviderKey() const override {
    ui::ColorProviderKey key =
        ui::NativeTheme::GetInstanceForWeb()->GetColorProviderKey(nullptr);
    key.color_mode = mode_;
    return key;
  }

 private:
  ui::ColorProviderKey::ColorMode mode_;
  base::ScopedObservation<ui::NativeTheme, ui::NativeThemeObserver>
      observation_{this};
};

class WebContentsEffects
    : public content::WebContentsObserver,
      public content::WebContentsUserData<WebContentsEffects> {
 public:
  WebContentsEffects(const WebContentsEffects&) = delete;
  WebContentsEffects& operator=(const WebContentsEffects&) = delete;
  ~WebContentsEffects() override {
    if (registry_) {
      registry_->RemoveContents(this);
    }
    if (color_source_ && web_contents()) {
      web_contents()->SetColorProviderSource(nullptr);
    }
  }

  static WebContentsEffects* Get(content::WebContents* contents) {
    CreateForWebContents(contents);
    return FromWebContents(contents);
  }

  void SetTabColorFilter(std::optional<Matrix> matrix) {
    tab_color_filter_ = std::move(matrix);
    SyncDocument();
  }

  void SetTabColorScheme(std::optional<NSInteger> scheme) {
    tab_color_scheme_ = scheme;
    SyncColorScheme();
  }

  void RegistryChanged() {
    SyncDocument();
    SyncColorScheme();
    SyncZoom();
  }

  void RegistryGone() { registry_ = nullptr; }

  // content::WebContentsObserver:
  void PrimaryMainDocumentElementAvailable() override {
    applied_sheets_.clear();
    filter_applied_ = false;
    SyncDocument();
  }

  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (!handle->IsInPrimaryMainFrame() || !handle->HasCommitted() ||
        handle->IsSameDocument()) {
      return;
    }
    applied_sheets_.clear();
    filter_applied_ = false;
    SyncDocument();
    SyncColorScheme();
    SyncZoom();
  }

  void DOMContentLoaded(content::RenderFrameHost* frame) override {
    if (!registry_ || frame != web_contents()->GetPrimaryMainFrame()) {
      return;
    }
    GURL url = frame->GetLastCommittedURL();
    for (const Injection& script : registry_->scripts) {
      if (EffectsHostPatternMatches(script.pattern, url)) {
        frame->ExecuteJavaScriptInIsolatedWorld(
            base::UTF8ToUTF16(script.source), base::DoNothing(),
            kBoostScriptWorldId);
      }
    }
  }

 private:
  friend class content::WebContentsUserData<WebContentsEffects>;

  explicit WebContentsEffects(content::WebContents* contents)
      : content::WebContentsObserver(contents),
        content::WebContentsUserData<WebContentsEffects>(*contents),
        registry_(EffectsRegistry::Get(
            Profile::FromBrowserContext(contents->GetBrowserContext()))) {
    if (registry_) {
      registry_->AddContents(this);
    }
  }

  GURL CurrentURL() const {
    return web_contents()->GetPrimaryMainFrame()->GetLastCommittedURL();
  }

  void Run(const std::string& script) {
    content::RenderFrameHost* frame = web_contents()->GetPrimaryMainFrame();
    if (frame && frame->IsRenderFrameLive()) {
      frame->ExecuteJavaScriptInIsolatedWorld(base::UTF8ToUTF16(script),
                                              base::DoNothing(),
                                              ISOLATED_WORLD_ID_CHROME_INTERNAL);
    }
  }

  void SyncDocument() {
    GURL url = CurrentURL();
    std::set<std::string> wanted;
    if (registry_) {
      for (const Injection& sheet : registry_->stylesheets) {
        if (EffectsHostPatternMatches(sheet.pattern, url)) {
          wanted.insert(sheet.identifier);
          Run(StylesheetScript(sheet.identifier, &sheet.source));
        }
      }
    }
    for (const std::string& identifier : applied_sheets_) {
      if (!wanted.contains(identifier)) {
        Run(StylesheetScript(identifier, nullptr));
      }
    }
    applied_sheets_ = std::move(wanted);

    std::optional<Matrix> filter = tab_color_filter_;
    if (!filter && registry_) {
      if (const Matrix* found =
              EffectsRegistry::Lookup(registry_->color_filters, url)) {
        filter = *found;
      }
    }
    if (filter || filter_applied_) {
      Run(ColorFilterScript(filter));
      filter_applied_ = filter.has_value();
    }
  }

  void SyncColorScheme() {
    std::optional<ui::ColorProviderKey::ColorMode> mode;
    if (tab_color_scheme_) {
      mode = ColorModeFor(*tab_color_scheme_);
    } else if (registry_) {
      if (const NSInteger* found =
              EffectsRegistry::Lookup(registry_->color_schemes, CurrentURL())) {
        mode = ColorModeFor(*found);
      }
    }
    if (!mode) {
      if (color_source_) {
        web_contents()->SetColorProviderSource(nullptr);
        color_source_.reset();
      }
      return;
    }
    if (color_source_) {
      color_source_->SetMode(*mode);
      return;
    }
    color_source_ = std::make_unique<ForcedColorModeSource>(*mode);
    web_contents()->SetColorProviderSource(color_source_.get());
  }

  // A temporary level on the page's frame, like an isolated zoom: it never
  // reaches the profile's per-host zoom preferences.
  void SyncZoom() {
    content::RenderFrameHost* frame = web_contents()->GetPrimaryMainFrame();
    if (!frame) {
      return;
    }
    content::HostZoomMap* zoom_map =
        content::HostZoomMap::GetForWebContents(web_contents());
    const float* factor =
        registry_ ? EffectsRegistry::Lookup(registry_->zoom_factors,
                                            CurrentURL())
                  : nullptr;
    content::GlobalRenderFrameHostId id = frame->GetGlobalId();
    if (zoomed_frame_ && *zoomed_frame_ != id) {
      if (content::RenderFrameHost::FromID(*zoomed_frame_)) {
        zoom_map->ClearTemporaryZoomLevel(*zoomed_frame_);
      }
      zoomed_frame_.reset();
    }
    if (factor && *factor > 0) {
      zoom_map->SetTemporaryZoomLevel(id, blink::ZoomFactorToZoomLevel(*factor));
      zoomed_frame_ = id;
    } else if (zoomed_frame_) {
      zoom_map->ClearTemporaryZoomLevel(id);
      zoomed_frame_.reset();
    }
  }

  raw_ptr<EffectsRegistry> registry_;
  std::optional<Matrix> tab_color_filter_;
  std::optional<NSInteger> tab_color_scheme_;
  std::set<std::string> applied_sheets_;
  bool filter_applied_ = false;
  std::unique_ptr<ForcedColorModeSource> color_source_;
  std::optional<content::GlobalRenderFrameHostId> zoomed_frame_;

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(WebContentsEffects);

EffectsRegistry::~EffectsRegistry() {
  for (WebContentsEffects* entry : contents_) {
    entry->RegistryGone();
  }
}

void EffectsRegistry::Changed() {
  std::vector<raw_ptr<WebContentsEffects>> contents(contents_.begin(),
                                                    contents_.end());
  for (WebContentsEffects* entry : contents) {
    if (contents_.contains(entry)) {
      entry->RegistryChanged();
    }
  }
}

std::optional<Matrix> MatrixFrom(ArcHSLAMatrix* matrix) {
  if (![matrix isKindOfClass:[ArcHSLAMatrix class]]) {
    return std::nullopt;
  }
  Matrix m;
  for (size_t i = 0; i < m.size(); ++i) {
    m[i] = [[matrix valueForKey:[NSString stringWithFormat:@"m%zu", i]]
        floatValue];
  }
  return m;
}

WebContentsEffects* EffectsFor(ArcWebContents* wrapper) {
  content::WebContents* contents = wrapper.arc_webContents;
  return contents ? WebContentsEffects::Get(contents) : nullptr;
}

}  // namespace

bool EffectsHostPatternMatches(const std::string& pattern, const GURL& url) {
  if (!url.is_valid() || !url.has_host() || pattern.empty()) {
    return false;
  }
  if (pattern == "*" || pattern == "<all_urls>") {
    return url.SchemeIsHTTPOrHTTPS();
  }
  size_t scheme_end = pattern.find("://");
  if (scheme_end == std::string::npos) {
    return url.SchemeIsHTTPOrHTTPS() && HostMatches(pattern, url.GetHost());
  }
  std::string scheme = pattern.substr(0, scheme_end);
  std::string rest = pattern.substr(scheme_end + 3);
  size_t path_start = rest.find('/');
  std::string host = rest.substr(0, path_start);
  std::string path =
      path_start == std::string::npos ? "/*" : rest.substr(path_start);
  if (scheme == "*") {
    if (!url.SchemeIsHTTPOrHTTPS()) {
      return false;
    }
  } else if (!url.SchemeIs(scheme)) {
    return false;
  }
  if (!HostMatches(host, url.GetHost())) {
    return false;
  }
  return base::MatchPattern(url.PathForRequest(), path);
}

void AttachEffects(content::WebContents* contents) {
  if (contents) {
    WebContentsEffects::Get(contents);
  }
}

}  // namespace arc

@implementation ArcBrowserContextEffects

@synthesize owner = _owner;

- (arc::EffectsRegistry*)arc_registry {
  return arc::EffectsRegistry::Get(_owner.arc_profile);
}

- (void)registerScript:(id)registerScript
        withIdentifier:(id)identifier
        forHostPattern:(id)hostPattern {
  arc::EffectsRegistry* registry = [self arc_registry];
  if (!registry) {
    return;
  }
  registry->SetInjection(registry->scripts,
                         {arc::PatternString(identifier),
                          arc::PatternString(hostPattern),
                          arc::PatternString(registerScript)});
}

- (void)unregisterScript:(id)unregisterScript {
  if (arc::EffectsRegistry* registry = [self arc_registry]) {
    registry->RemoveInjection(registry->scripts,
                              arc::PatternString(unregisterScript));
  }
}

- (void)registerStylesheet:(id)registerStylesheet
            withIdentifier:(id)identifier
            forHostPattern:(id)hostPattern {
  arc::EffectsRegistry* registry = [self arc_registry];
  if (!registry) {
    return;
  }
  registry->SetInjection(registry->stylesheets,
                         {arc::PatternString(identifier),
                          arc::PatternString(hostPattern),
                          arc::PatternString(registerStylesheet)});
  registry->Changed();
}

- (void)unregisterStylesheet:(id)unregisterStylesheet {
  if (arc::EffectsRegistry* registry = [self arc_registry]) {
    registry->RemoveInjection(registry->stylesheets,
                              arc::PatternString(unregisterStylesheet));
    registry->Changed();
  }
}

- (void)registerColorFilter:(float*)registerColorFilter
             forHostPattern:(id)hostPattern {
  arc::EffectsRegistry* registry = [self arc_registry];
  if (!registry || !registerColorFilter) {
    return;
  }
  arc::Matrix matrix;
  for (size_t i = 0; i < matrix.size(); ++i) {
    matrix[i] = UNSAFE_BUFFERS(registerColorFilter[i]);
  }
  arc::EffectsRegistry::Set(registry->color_filters,
                            arc::PatternString(hostPattern), matrix);
  registry->Changed();
}

- (void)unregisterColorFilter:(id)unregisterColorFilter {
  if (arc::EffectsRegistry* registry = [self arc_registry]) {
    arc::EffectsRegistry::Remove(registry->color_filters,
                                 arc::PatternString(unregisterColorFilter));
    registry->Changed();
  }
}

- (void)registerColorScheme:(NSInteger)registerColorScheme
             forHostPattern:(id)hostPattern {
  if (arc::EffectsRegistry* registry = [self arc_registry]) {
    arc::EffectsRegistry::Set(registry->color_schemes,
                              arc::PatternString(hostPattern),
                              registerColorScheme);
    registry->Changed();
  }
}

- (void)unregisterColorScheme:(id)unregisterColorScheme {
  if (arc::EffectsRegistry* registry = [self arc_registry]) {
    arc::EffectsRegistry::Remove(registry->color_schemes,
                                 arc::PatternString(unregisterColorScheme));
    registry->Changed();
  }
}

- (void)registerZoomFactor:(float)registerZoomFactor
            forHostPattern:(id)hostPattern {
  if (arc::EffectsRegistry* registry = [self arc_registry]) {
    arc::EffectsRegistry::Set(registry->zoom_factors,
                              arc::PatternString(hostPattern),
                              registerZoomFactor);
    registry->Changed();
  }
}

- (void)unregisterZoomFactor:(id)unregisterZoomFactor {
  if (arc::EffectsRegistry* registry = [self arc_registry]) {
    arc::EffectsRegistry::Remove(registry->zoom_factors,
                                 arc::PatternString(unregisterZoomFactor));
    registry->Changed();
  }
}

- (BOOL)isEqual:(id)other {
  return self == other;
}

- (NSUInteger)hash {
  return reinterpret_cast<NSUInteger>(self);
}

#include "arc/gen/stubs/ArcBrowserContextEffects.inc"

@end

// The selectors are declared on the class itself in the generated header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcWebContents (Effects)

- (void)applyColorFilter:(ArcHSLAMatrix*)colorFilter {
  if (arc::WebContentsEffects* effects = arc::EffectsFor(self)) {
    effects->SetTabColorFilter(arc::MatrixFrom(colorFilter));
  }
}

- (void)removeColorFilter {
  if (arc::WebContentsEffects* effects = arc::EffectsFor(self)) {
    effects->SetTabColorFilter(std::nullopt);
  }
}

- (void)applyColorScheme:(NSInteger)colorScheme {
  if (arc::WebContentsEffects* effects = arc::EffectsFor(self)) {
    effects->SetTabColorScheme(colorScheme);
  }
}

- (void)removeColorScheme {
  if (arc::WebContentsEffects* effects = arc::EffectsFor(self)) {
    effects->SetTabColorScheme(std::nullopt);
  }
}

@end
#pragma clang diagnostic pop
