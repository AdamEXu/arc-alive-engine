#import "arc/api/ArcCore.h"

#include <utility>

#import "arc/core/arc_web_contents_internal.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/common/result_codes.h"

// Handed to webContents:showHungRendererDialog: while a renderer of the web
// contents does not answer input. The app does not call wait or crashProcess
// in this build (arccore-interface.md, UI surfaces); they follow Chromium's
// hung renderer dialog: wait restarts the hang monitor, crashProcess ends the
// renderer process.
@implementation ArcHungRendererDialog {
  int _processId;
  base::RepeatingClosure _restarter;
  BOOL _pending;
}

- (instancetype)initArcWithProcessId:(int)processId
                           restarter:(base::RepeatingClosure)restarter {
  if ((self = [super init])) {
    _processId = processId;
    _restarter = std::move(restarter);
    _pending = YES;
  }
  return self;
}

- (BOOL)arc_isPending {
  return _pending;
}

- (void)arc_invalidate {
  _pending = NO;
  _restarter.Reset();
}

- (void)wait {
  if (!_pending) {
    return;
  }
  base::RepeatingClosure restarter = std::move(_restarter);
  [self arc_invalidate];
  if (restarter) {
    restarter.Run();
  }
}

- (void)crashProcess {
  if (!_pending) {
    return;
  }
  [self arc_invalidate];
  if (content::RenderProcessHost* process =
          content::RenderProcessHost::FromID(_processId)) {
    process->Shutdown(content::RESULT_CODE_HUNG);
  }
}

#include "arc/gen/stubs/ArcHungRendererDialog.inc"

@end
