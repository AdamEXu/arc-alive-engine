#import "arc/core/arc_wc_external_protocol.h"

#include <optional>
#include <string>

#import "arc/core/arc_internal.h"
#import "arc/core/arc_wc_misc.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "base/types/optional_util.h"
#include "chrome/browser/external_protocol/external_protocol_handler.h"
#include "chrome/browser/profiles/profile.h"
#include "components/url_formatter/elide_url.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/weak_document_ptr.h"
#include "content/public/browser/web_contents.h"
#include "url/gurl.h"
#include "url/origin.h"

// Defined in chrome/browser/ui/views/external_protocol_dialog.cc
// (chromium-patches/0020); the declarations must match.
namespace arc {
using ExternalProtocolDialogHook =
    bool (*)(const GURL& url,
             content::WebContents* web_contents,
             const std::u16string& program_name,
             const std::optional<url::Origin>& initiating_origin,
             const content::WeakDocumentPtr& initiator_document);
void SetExternalProtocolDialogHook(ExternalProtocolDialogHook hook);
}  // namespace arc

@interface ArcExternalProtocolDialog ()
- (instancetype)initArcWithURL:(const GURL&)url
                   webContents:(content::WebContents*)webContents
                   programName:(const std::u16string&)programName
              initiatingOrigin:(const std::optional<url::Origin>&)origin
             initiatorDocument:(const content::WeakDocumentPtr&)document;
@end

@implementation ArcExternalProtocolDialog {
  GURL _url;
  base::WeakPtr<content::WebContents> _webContents;
  std::optional<url::Origin> _initiatingOrigin;
  content::WeakDocumentPtr _initiatorDocument;
  BOOL _answered;
}

@synthesize programName = _programName;
@synthesize origin = _origin;

// `origin` is the initiating origin as Chromium's own prompt shows it, @""
// for browser-initiated or opaque initiators.
// TODO(arc-alive): spec-questions.md Q58 (origin format).
- (instancetype)initArcWithURL:(const GURL&)url
                   webContents:(content::WebContents*)webContents
                   programName:(const std::u16string&)programName
              initiatingOrigin:(const std::optional<url::Origin>&)origin
             initiatorDocument:(const content::WeakDocumentPtr&)document {
  if ((self = [super init])) {
    _url = url;
    _webContents = webContents->GetWeakPtr();
    _initiatingOrigin = origin;
    _initiatorDocument = document;
    _programName = base::SysUTF16ToNSString(programName);
    _origin = origin && !origin->opaque()
                  ? base::SysUTF16ToNSString(
                        url_formatter::FormatOriginForSecurityDisplay(*origin))
                  : @"";
  }
  return self;
}

// `accept` is "remember for this origin", which Chromium's prompt offers only
// for potentially trustworthy initiators; it is ignored for the others.
- (void)accept:(BOOL)accept {
  if (_answered) {
    return;
  }
  _answered = YES;
  ExternalProtocolHandler::RecordHandleStateMetrics(
      accept, ExternalProtocolHandler::DONT_BLOCK);
  content::WebContents* contents = _webContents.get();
  if (!contents) {
    return;
  }
  if (accept && ExternalProtocolHandler::MayRememberAllowDecisionsForThisOrigin(
                    base::OptionalToPtr(_initiatingOrigin))) {
    ExternalProtocolHandler::SetBlockState(
        _url.GetScheme(), *_initiatingOrigin,
        ExternalProtocolHandler::DONT_BLOCK,
        Profile::FromBrowserContext(contents->GetBrowserContext()));
  }
  ExternalProtocolHandler::LaunchUrlWithoutSecurityCheck(_url, contents,
                                                         _initiatorDocument);
}

- (void)cancel {
  if (_answered) {
    return;
  }
  _answered = YES;
  ExternalProtocolHandler::RecordHandleStateMetrics(
      false, ExternalProtocolHandler::BLOCK);
}

- (void)close {
  [self cancel];
}

#include "arc/gen/stubs/ArcExternalProtocolDialog.inc"

@end

namespace arc {
namespace {

bool ShowExternalProtocolDialog(
    const GURL& url,
    content::WebContents* web_contents,
    const std::u16string& program_name,
    const std::optional<url::Origin>& initiating_origin,
    const content::WeakDocumentPtr& initiator_document) {
  ArcWebContents* wrapper =
      [ArcWebContents arc_wrapperForWebContents:web_contents];
  if (!wrapper) {
    return false;
  }
  ArcExternalProtocolDialog* dialog =
      [[ArcExternalProtocolDialog alloc] initArcWithURL:url
                                            webContents:web_contents
                                            programName:program_name
                                       initiatingOrigin:initiating_origin
                                      initiatorDocument:initiator_document];
  // With no UI delegate answering, the request is dropped like a dismissed
  // prompt; the app keeps the dialog alive until it answers.
  PostToUIDelegate(wrapper, ^(ArcWebContents* contents,
                              id<ArcWebContentsUIDelegate> delegate) {
    if ([delegate respondsToSelector:@selector(webContents:
                                         showExternalProtocolDialog:)]) {
      [delegate webContents:contents showExternalProtocolDialog:dialog];
    }
  });
  return true;
}

}  // namespace

void InstallExternalProtocolPrompt() {
  SetExternalProtocolDialogHook(&ShowExternalProtocolDialog);
}

}  // namespace arc

// The selectors are declared on the class itself in the generated header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcWebContents (ExternalProtocol)

// Consumes the transient user activation of the focused frame (the main frame
// without focus), which is what lets a page launch an external application.
// TODO(arc-alive): spec-questions.md Q59.
- (BOOL)consumeExternalProtocolLaunchPermission {
  content::WebContents* contents = self.arc_webContents;
  if (!contents) {
    return NO;
  }
  content::RenderFrameHost* frame = contents->GetFocusedFrame();
  if (!frame) {
    frame = contents->GetPrimaryMainFrame();
  }
  return frame && frame->ConsumeTransientUserActivation();
}

@end
#pragma clang diagnostic pop
