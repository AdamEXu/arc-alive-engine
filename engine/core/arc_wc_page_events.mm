#import "arc/core/arc_wc_page_events.h"

#include <map>
#include <memory>
#include <string>
#include <utility>

#import "arc/api/ArcCore.h"
#include "arc/core/arc_engine.h"
#include "base/functional/bind.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/json/json_writer.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_multi_source_observation.h"
#include "base/strings/sys_string_conversions.h"
#include "base/supports_user_data.h"
#include "base/values.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "content/public/browser/document_user_data.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/render_widget_host_observer.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "third_party/blink/public/mojom/input/input_event_result.mojom-shared.h"

@interface ArcWebContents (EngineEmit)
- (void)arc_emit:(dispatch_block_t)callback;
@end

namespace {

// Listeners live in an isolated world, so the page cannot see or remove them.
// Events are queued in the renderer and fetched after each input event ack or
// selection change, which keeps the page's own event order and costs nothing
// while idle. Element ids are per document here and mapped to per-process ids
// in the browser.
constexpr char16_t kInstallScript[] =
    u"(() => {"
    u"if (globalThis.__arcAlivePageEvents) return 0;"
    u"const ids = new WeakMap(); let next = 0; let queue = []; let lastSel = '';"
    u"const textTypes = new Set(['text', 'search', 'url', 'email', 'tel',"
    u"  'password', 'number']);"
    u"const idOf = n => {"
    u"  if (n && n.nodeType !== 1) n = n.parentElement;"
    u"  if (!n) return 0;"
    u"  let v = ids.get(n);"
    u"  if (v === undefined) { v = ++next; ids.set(n, v); }"
    u"  return v; };"
    u"const target = e => (e.composedPath && e.composedPath()[0]) || e.target;"
    u"const editable = t => !!t && t.nodeType === 1 && (t.tagName === 'TEXTAREA'"
    u"  || t.isContentEditable || (t.tagName === 'INPUT' &&"
    u"  textTypes.has(String(t.type).toLowerCase())));"
    u"const push = (k, t, v) => {"
    u"  if (queue.length < 1000) queue.push([k, idOf(t), String(v ?? '')]); };"
    u"const checkSelection = () => {"
    u"  const s = getSelection(); const v = s ? s.toString() : '';"
    u"  if (v && v !== lastSel) push('selectionchange', s.anchorNode, v);"
    u"  lastSel = v; };"
    u"const o = {capture: true, passive: true};"
    u"addEventListener('click', e => push('click', target(e), ''), o);"
    u"addEventListener('input', e => { const t = target(e);"
    u"  if (editable(t)) push('input', t, t.isContentEditable ? t.innerText"
    u"                                                        : t.value); }, o);"
    u"addEventListener('keydown', e => { const t = target(e);"
    u"  if (!editable(t) && !e.isComposing) push('input', t, e.key); }, o);"
    u"document.addEventListener('selectionchange', checkSelection, o);"
    u"addEventListener('copy', e => push('copy', target(e),"
    u"  String(getSelection() || '')), o);"
    u"addEventListener('paste', e => push('paste', target(e),"
    u"  e.clipboardData ? e.clipboardData.getData('text/plain') : ''), o);"
    u"Object.defineProperty(globalThis, '__arcAlivePageEvents', {value: {"
    u"  take() { checkSelection(); const r = queue; queue = []; return r; }}});"
    u"return 0; })()";

constexpr char16_t kTakeScript[] =
    u"globalThis.__arcAlivePageEvents ? "
    u"globalThis.__arcAlivePageEvents.take() : null";

constexpr int kWorld = ISOLATED_WORLD_ID_CHROME_INTERNAL;

class ProcessElementIds : public base::SupportsUserData::Data {
 public:
  static int Next(content::RenderProcessHost* process) {
    auto* data = static_cast<ProcessElementIds*>(process->GetUserData(kKey));
    if (!data) {
      auto owned = std::make_unique<ProcessElementIds>();
      data = owned.get();
      process->SetUserData(kKey, std::move(owned));
    }
    return ++data->last_;
  }

 private:
  static constexpr char kKey[] = "arc-alive-element-ids";
  int last_ = 0;
};

class DocumentElementIds
    : public content::DocumentUserData<DocumentElementIds> {
 public:
  ~DocumentElementIds() override = default;

  int Map(int local) {
    if (local <= 0) {
      return 0;
    }
    auto it = ids_.find(local);
    if (it != ids_.end()) {
      return it->second;
    }
    int id = ProcessElementIds::Next(render_frame_host().GetProcess());
    ids_[local] = id;
    return id;
  }

 private:
  explicit DocumentElementIds(content::RenderFrameHost* rfh)
      : content::DocumentUserData<DocumentElementIds>(rfh) {}
  friend class content::DocumentUserData<DocumentElementIds>;
  DOCUMENT_USER_DATA_KEY_DECL();

  std::map<int, int> ids_;
};

DOCUMENT_USER_DATA_KEY_IMPL(DocumentElementIds);

bool CanRunScript(content::RenderFrameHost* rfh) {
  return rfh && rfh->IsRenderFrameLive() &&
         rfh->IsActive() && !rfh->IsErrorDocument() &&
         !rfh->GetLastCommittedURL().is_empty();
}

bool TriggersFetch(blink::WebInputEvent::Type type) {
  switch (type) {
    case blink::WebInputEvent::Type::kRawKeyDown:
    case blink::WebInputEvent::Type::kKeyDown:
    case blink::WebInputEvent::Type::kKeyUp:
    case blink::WebInputEvent::Type::kChar:
    case blink::WebInputEvent::Type::kMouseUp:
      return true;
    default:
      return false;
  }
}

class PageEventReporter
    : public content::WebContentsObserver,
      public content::WebContentsUserData<PageEventReporter>,
      public content::RenderWidgetHost::InputEventObserver,
      public content::RenderWidgetHostObserver {
 public:
  ~PageEventReporter() override = default;

  void set_owner(ArcWebContents* owner) { owner_ = owner; }
  void FetchSoon() { FetchNowAndLater(); }

  // content::WebContentsObserver:
  void RenderFrameCreated(content::RenderFrameHost* rfh) override {
    ObserveWidget(rfh->GetRenderWidgetHost());
  }
  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->HasCommitted() && !handle->IsSameDocument()) {
      Install(handle->GetRenderFrameHost());
    }
  }
  void OnTextSelectionChanged(content::RenderFrameHost* rfh,
                              std::u16string_view selected_text) override {
    FetchNowAndLater();
  }

  // content::RenderWidgetHost::InputEventObserver:
  void OnInputEventAck(const content::RenderWidgetHost& host,
                       blink::mojom::InputEventResultSource source,
                       blink::mojom::InputEventResultState state,
                       const blink::WebInputEvent& event) override {
    if (TriggersFetch(event.GetType())) {
      FetchNowAndLater();
    }
  }

  // content::RenderWidgetHostObserver:
  void RenderWidgetHostDestroyed(content::RenderWidgetHost* host) override {
    input_observations_.RemoveObservation(host);
    host_observations_.RemoveObservation(host);
  }

 private:
  explicit PageEventReporter(content::WebContents* contents)
      : content::WebContentsObserver(contents),
        content::WebContentsUserData<PageEventReporter>(*contents) {
    contents->ForEachRenderFrameHost([this](content::RenderFrameHost* rfh) {
      ObserveWidget(rfh->GetRenderWidgetHost());
      Install(rfh);
    });
  }
  friend class content::WebContentsUserData<PageEventReporter>;
  WEB_CONTENTS_USER_DATA_KEY_DECL();

  void ObserveWidget(content::RenderWidgetHost* host) {
    if (!host || input_observations_.IsObservingSource(host)) {
      return;
    }
    input_observations_.AddObservation(host);
    host_observations_.AddObservation(host);
  }

  void Install(content::RenderFrameHost* rfh) {
    if (CanRunScript(rfh)) {
      rfh->ExecuteJavaScriptInIsolatedWorld(kInstallScript, base::DoNothing(),
                                            kWorld);
    }
  }

  // Non-blocking events (mouse up) are acked before the renderer's main
  // thread dispatches them, and selectionchange fires on a later task, so
  // a second round runs shortly after.
  void FetchNowAndLater() {
    Fetch();
    if (later_scheduled_) {
      return;
    }
    later_scheduled_ = true;
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE,
        base::BindOnce(&PageEventReporter::FetchLater,
                       weak_factory_.GetWeakPtr()),
        base::Milliseconds(150));
  }

  void FetchLater() {
    later_scheduled_ = false;
    Fetch();
  }

  // One round of fetches at a time; requests during a round fetch again once
  // it is done, so bursts of input cost at most two rounds.
  void Fetch() {
    if (arc::IsShuttingDown()) {
      return;
    }
    if (pending_ > 0) {
      refetch_ = true;
      return;
    }
    web_contents()->GetPrimaryMainFrame()->ForEachRenderFrameHost(
        [this](content::RenderFrameHost* rfh) {
          if (!CanRunScript(rfh)) {
            return;
          }
          ++pending_;
          rfh->ExecuteJavaScriptInIsolatedWorld(
              kTakeScript,
              base::BindOnce(&PageEventReporter::OnEvents,
                             weak_factory_.GetWeakPtr(), rfh->GetGlobalId()),
              kWorld);
        });
  }

  void OnEvents(content::GlobalRenderFrameHostId frame_id, base::Value value) {
    content::RenderFrameHost* rfh = content::RenderFrameHost::FromID(frame_id);
    if (rfh && value.is_list()) {
      DocumentElementIds* ids =
          DocumentElementIds::GetOrCreateForCurrentDocument(rfh);
      for (const base::Value& item : value.GetList()) {
        Report(item, ids);
      }
    }
    if (--pending_ == 0 && refetch_) {
      refetch_ = false;
      Fetch();
    }
  }

  void Report(const base::Value& item, DocumentElementIds* ids) {
    const base::ListValue* fields = item.GetIfList();
    if (!fields || fields->size() != 3 || !(*fields)[0].is_string() ||
        !(*fields)[1].is_int() || !(*fields)[2].is_string()) {
      return;
    }
    base::DictValue event;
    const std::string& kind = (*fields)[0].GetString();
    event.Set("id", ids->Map((*fields)[1].GetInt()));
    if (kind != "click") {
      event.Set("value", (*fields)[2].GetString());
    }
    base::DictValue wrapper;
    wrapper.Set(kind, std::move(event));
    std::string json;
    base::JSONWriter::Write(wrapper, &json);
    NSString* inputEvent = base::SysUTF8ToNSString(json);
    ArcWebContents* owner = owner_;
    [owner arc_emit:^{
      owner.inputEvent = inputEvent;
    }];
  }

  __weak ArcWebContents* owner_;
  int pending_ = 0;
  bool refetch_ = false;
  bool later_scheduled_ = false;
  base::ScopedMultiSourceObservation<content::RenderWidgetHost,
                                     content::RenderWidgetHost::InputEventObserver>
      input_observations_{this};
  base::ScopedMultiSourceObservation<content::RenderWidgetHost,
                                     content::RenderWidgetHostObserver>
      host_observations_{this};
  base::WeakPtrFactory<PageEventReporter> weak_factory_{this};
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(PageEventReporter);

}  // namespace

namespace arc {

void AttachPageEventReporter(content::WebContents* contents,
                             ArcWebContents* owner) {
  if (!contents) {
    return;
  }
  PageEventReporter::CreateForWebContents(contents);
  PageEventReporter::FromWebContents(contents)->set_owner(owner);
}

void FetchPageEvents(content::WebContents* contents) {
  if (PageEventReporter* reporter =
          contents ? PageEventReporter::FromWebContents(contents) : nullptr) {
    reporter->FetchSoon();
  }
}

}  // namespace arc
