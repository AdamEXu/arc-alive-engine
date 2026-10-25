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
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/devtools_agent_host_client.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"

namespace arc {
namespace {

using ImageCompletion = void (^)(NSImage*);

// Taller pages are cut off: a full capture of an endless page would need a
// bitmap of gigabytes.
constexpr double kMaxCaptureHeight = 16384;
constexpr base::TimeDelta kCaptureTimeout = base::Seconds(20);

// Captures through the DevTools protocol, as DevTools' "Capture full size
// screenshot" does: Page.getLayoutMetrics, then Page.captureScreenshot (with
// captureBeyondViewport for the full page). Unlike CopyFromSurface this also
// works while the contents is hidden or occluded, when the renderer produces
// no frames. Deletes itself when done.
class PageCapture : public content::DevToolsAgentHostClient {
 public:
  // A null `region` captures the whole document; otherwise `region` is in
  // points relative to the top left of the visible viewport.
  static void Start(content::WebContents* contents,
                    std::optional<CGRect> region,
                    ImageCompletion completion) {
    content::RenderWidgetHostView* view = contents->GetRenderWidgetHostView();
    float scale = view ? view->GetDeviceScaleFactor() : 1.0f;
    (new PageCapture(region, scale > 0 ? scale : 1.0f, completion))
        ->Begin(contents);
  }

  PageCapture(const PageCapture&) = delete;
  PageCapture& operator=(const PageCapture&) = delete;
  ~PageCapture() override = default;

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
  PageCapture(std::optional<CGRect> region,
              float device_scale,
              ImageCompletion completion)
      : region_(region),
        device_scale_(device_scale),
        completion_([completion copy]) {}

  void Begin(content::WebContents* contents) {
    host_ = content::DevToolsAgentHost::GetOrCreateFor(contents);
    if (!host_ || !host_->AttachClient(this)) {
      host_ = nullptr;
      Finish(nil);
      return;
    }
    timeout_.Start(FROM_HERE, kCaptureTimeout,
                   base::BindOnce(&PageCapture::Finish,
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
    auto find = [result](const char* path) -> double {
      std::optional<double> value =
          result ? result->FindDoubleByDottedPath(path) : std::nullopt;
      return value.value_or(0);
    };
    double css_width = find("cssContentSize.width");
    double css_height = find("cssContentSize.height");
    if (css_width <= 0 || css_height <= 0) {
      Finish(nil);
      return;
    }
    // contentSize is in physical pixels (CSS pixels times page zoom times
    // device scale); points are CSS pixels times page zoom.
    double content_width = find("contentSize.width");
    double zoom =
        content_width > 0 ? content_width / device_scale_ / css_width : 1.0;

    base::DictValue clip;
    if (region_) {
      CGRect viewport = CGRectMake(0, 0,
                                   find("cssVisualViewport.clientWidth") * zoom,
                                   find("cssVisualViewport.clientHeight") * zoom);
      CGRect bounds =
          CGRectIntersection(CGRectStandardize(*region_), viewport);
      if (CGRectIsNull(bounds) || CGRectIsEmpty(bounds)) {
        Finish(nil);
        return;
      }
      point_size_ = bounds.size;
      clip.Set("x", find("cssVisualViewport.pageX") + bounds.origin.x / zoom);
      clip.Set("y", find("cssVisualViewport.pageY") + bounds.origin.y / zoom);
      clip.Set("width", bounds.size.width / zoom);
      clip.Set("height", bounds.size.height / zoom);
    } else {
      double height = std::min(css_height, kMaxCaptureHeight / zoom);
      point_size_ = NSMakeSize(css_width * zoom, height * zoom);
      clip.Set("x", 0);
      clip.Set("y", 0);
      clip.Set("width", css_width);
      clip.Set("height", height);
    }
    clip.Set("scale", 1);
    base::DictValue params;
    params.Set("format", "png");
    params.Set("captureBeyondViewport", !region_.has_value());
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

  std::optional<CGRect> region_;
  float device_scale_;
  ImageCompletion completion_;
  scoped_refptr<content::DevToolsAgentHost> host_;
  int last_id_ = 0;
  int metrics_id_ = -1;
  int screenshot_id_ = -1;
  NSSize point_size_ = NSZeroSize;
  bool finished_ = false;
  base::OneShotTimer timeout_;
  base::WeakPtrFactory<PageCapture> weak_factory_{this};
};

}  // namespace
}  // namespace arc

// The selectors are declared on the class itself in the generated header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcWebContents (Capture)

- (void)captureFullPage:(void (^)(NSImage*))fullPage {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    ArcPostCompletion(fullPage, ^{
      fullPage(nil);
    });
    return;
  }
  arc::PageCapture::Start(contents, std::nullopt, fullPage);
}

// `region` is in points in the coordinate space of nativeView (origin at the
// top left of the page viewport); it is clipped to the viewport.
// TODO(arc-alive): spec-questions.md Q60.
- (void)captureRegion:(CGRect)region completion:(void (^)(NSImage*))completion {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    ArcPostCompletion(completion, ^{
      completion(nil);
    });
    return;
  }
  arc::PageCapture::Start(contents, region, completion);
}

@end
#pragma clang diagnostic pop
