#import "arc/api/ArcCore.h"

#include <algorithm>
#include <optional>
#include <string>
#include <utility>

#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/base64.h"
#include "base/containers/span.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/weak_ptr.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "components/viz/common/frame_sinks/copy_output_result.h"
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/devtools_agent_host_client.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"
#include "skia/ext/skia_utils_mac.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/geometry/size.h"

namespace arc {
namespace {

using ImageCompletion = void (^)(NSImage*);

// Taller pages are cut off: a full capture of an endless page would need a
// bitmap of gigabytes.
constexpr double kMaxCaptureHeight = 16384;
constexpr base::TimeDelta kCaptureTimeout = base::Seconds(20);

// Captures the whole document through the DevTools protocol, as DevTools'
// "Capture full size screenshot" does: Page.getLayoutMetrics for the content
// size, then Page.captureScreenshot with captureBeyondViewport. Deletes
// itself when done.
class FullPageCapture : public content::DevToolsAgentHostClient {
 public:
  static void Start(content::WebContents* contents, ImageCompletion completion) {
    (new FullPageCapture(completion))->Begin(contents);
  }

  FullPageCapture(const FullPageCapture&) = delete;
  FullPageCapture& operator=(const FullPageCapture&) = delete;
  ~FullPageCapture() override = default;

  // content::DevToolsAgentHostClient:
  void DispatchProtocolMessage(content::DevToolsAgentHost* agent_host,
                               base::span<const uint8_t> message) override {
    if (finished_) {
      return;
    }
    std::optional<base::DictValue> reply = base::JSONReader::ReadDict(
        std::string(message.begin(), message.end()), base::JSON_PARSE_RFC);
    std::optional<int> id = reply ? reply->FindInt("id") : std::nullopt;
    if (!id) {
      return;
    }
    const base::DictValue* result = reply->FindDict("result");
    if (*id == metrics_id_) {
      OnLayoutMetrics(result);
    } else if (*id == screenshot_id_) {
      OnScreenshot(result);
    }
  }

  void AgentHostClosed(content::DevToolsAgentHost* agent_host) override {
    host_ = nullptr;
    Finish(nil);
  }

 private:
  explicit FullPageCapture(ImageCompletion completion)
      : completion_([completion copy]) {}

  void Begin(content::WebContents* contents) {
    host_ = content::DevToolsAgentHost::GetOrCreateFor(contents);
    if (!host_ || !host_->AttachClient(this)) {
      host_ = nullptr;
      Finish(nil);
      return;
    }
    timeout_.Start(FROM_HERE, kCaptureTimeout,
                   base::BindOnce(&FullPageCapture::Finish,
                                  weak_factory_.GetWeakPtr(), nil));
    metrics_id_ = Send("Page.getLayoutMetrics", base::DictValue());
  }

  int Send(const std::string& method, base::DictValue params) {
    int id = ++last_id_;
    base::DictValue command;
    command.Set("id", id);
    command.Set("method", method);
    command.Set("params", std::move(params));
    std::optional<std::string> json = base::WriteJson(command);
    if (host_ && json) {
      host_->DispatchProtocolMessage(this, base::as_byte_span(*json));
    }
    return id;
  }

  void OnLayoutMetrics(const base::DictValue* result) {
    std::optional<double> width =
        result ? result->FindDoubleByDottedPath("cssContentSize.width")
               : std::nullopt;
    std::optional<double> height =
        result ? result->FindDoubleByDottedPath("cssContentSize.height")
               : std::nullopt;
    if (!width || !height || *width <= 0 || *height <= 0) {
      Finish(nil);
      return;
    }
    // contentSize is in DIPs (points), cssContentSize in CSS pixels; they
    // differ by the page zoom.
    std::optional<double> dip_width =
        result->FindDoubleByDottedPath("contentSize.width");
    double zoom = dip_width && *dip_width > 0 ? *dip_width / *width : 1.0;
    double css_height = std::min(*height, kMaxCaptureHeight / zoom);
    point_size_ = NSMakeSize(*width * zoom, css_height * zoom);

    base::DictValue clip;
    clip.Set("x", 0);
    clip.Set("y", 0);
    clip.Set("width", *width);
    clip.Set("height", css_height);
    clip.Set("scale", 1);
    base::DictValue params;
    params.Set("format", "png");
    params.Set("captureBeyondViewport", true);
    params.Set("fromSurface", true);
    params.Set("clip", std::move(clip));
    screenshot_id_ = Send("Page.captureScreenshot", std::move(params));
  }

  void OnScreenshot(const base::DictValue* result) {
    const std::string* data = result ? result->FindString("data") : nullptr;
    std::string png;
    if (!data || !base::Base64Decode(*data, &png)) {
      Finish(nil);
      return;
    }
    NSImage* image = [[NSImage alloc]
        initWithData:[NSData dataWithBytes:png.data() length:png.size()]];
    image.size = point_size_;
    Finish(image);
  }

  void Finish(NSImage* image) {
    if (finished_) {
      return;
    }
    finished_ = true;
    timeout_.Stop();
    if (host_) {
      host_->DetachClient(this);
      host_ = nullptr;
    }
    ImageCompletion completion = completion_;
    ArcPostCompletion(completion, ^{
      completion(image);
    });
    // The agent host may still be dispatching to this client.
    base::SequencedTaskRunner::GetCurrentDefault()->DeleteSoon(FROM_HERE,
                                                               this);
  }

  ImageCompletion completion_;
  scoped_refptr<content::DevToolsAgentHost> host_;
  int last_id_ = 0;
  int metrics_id_ = -1;
  int screenshot_id_ = -1;
  NSSize point_size_ = NSZeroSize;
  bool finished_ = false;
  base::OneShotTimer timeout_;
  base::WeakPtrFactory<FullPageCapture> weak_factory_{this};
};

}  // namespace
}  // namespace arc

// The selectors are declared on the class itself in the generated header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcWebContents (Capture)

- (void)captureFullPage:(void (^)(NSImage*))fullPage {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || !contents->GetRenderWidgetHostView()) {
    ArcPostCompletion(fullPage, ^{
      fullPage(nil);
    });
    return;
  }
  arc::FullPageCapture::Start(contents, fullPage);
}

// `region` is in points in the coordinate space of nativeView (origin at the
// top left of the page viewport); it is clipped to the viewport.
// TODO(arc-alive): spec-questions.md Q60.
- (void)captureRegion:(CGRect)region completion:(void (^)(NSImage*))completion {
  void (^callback)(NSImage*) = [completion copy];
  content::WebContents* contents = self.arc_webContents;
  content::RenderWidgetHostView* view =
      contents ? contents->GetRenderWidgetHostView() : nullptr;
  CGRect bounds = CGRectZero;
  if (view) {
    gfx::Size size = view->GetViewBounds().size();
    bounds = CGRectIntersection(
        CGRectStandardize(region),
        CGRectMake(0, 0, size.width(), size.height()));
  }
  if (!view || CGRectIsEmpty(bounds) || CGRectIsNull(bounds)) {
    ArcPostCompletion(callback, ^{
      callback(nil);
    });
    return;
  }
  gfx::Rect source(static_cast<int>(CGRectGetMinX(bounds)),
                   static_cast<int>(CGRectGetMinY(bounds)),
                   static_cast<int>(CGRectGetWidth(bounds)),
                   static_cast<int>(CGRectGetHeight(bounds)));
  NSSize pointSize = NSMakeSize(source.width(), source.height());
  view->CopyFromSurface(
      source, gfx::Size(), base::Seconds(5),
      base::BindOnce(^(const content::CopyFromSurfaceResult& result) {
        NSImage* image =
            result.has_value() ? skia::SkBitmapToNSImage(result->bitmap) : nil;
        image.size = pointSize;
        ArcPostCompletion(callback, ^{
          callback(image);
        });
      }));
}

@end
#pragma clang diagnostic pop
