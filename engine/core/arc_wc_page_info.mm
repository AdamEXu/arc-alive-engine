#import "arc/api/ArcCore.h"

#import <SecurityInterface/SFCertificatePanel.h>

#include <string>
#include <vector>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#import "arc/core/arc_web_contents_internal.h"
#include "chrome/browser/media/router/media_router_feature.h"
#include "components/media_router/browser/media_router_dialog_controller.h"
#include "components/media_router/browser/media_router_metrics.h"
#include "base/apple/bridging.h"
#include "base/apple/scoped_cftyperef.h"
#include "base/functional/bind.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/ui/views/site_data/page_specific_site_data_dialog_controller.h"
#include "components/pdf/browser/pdf_document_helper.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/ssl_status.h"
#include "content/public/browser/web_contents.h"
#include "net/cert/x509_certificate.h"
#include "net/cert/x509_util_apple.h"
#include "pdf/mojom/pdf.mojom.h"
#include "ui/gfx/native_ui_types.h"

namespace {

NSError* PDFError(NSString* message) {
  return [NSError errorWithDomain:ArcErrorDomain
                             code:-1
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}

SFCertificatePanel* g_certificate_panel = nil;

}  // namespace

@interface EngineCertificatePanelDelegate : NSObject
@end

@implementation EngineCertificatePanelDelegate
- (void)certificateSheetDidEnd:(NSWindow*)sheet
                    returnCode:(NSInteger)returnCode
                   contextInfo:(void*)contextInfo {
  g_certificate_panel = nil;
}
@end

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcWebContents (PageInfo)

// The page's certificate chain in the system certificate sheet on the tab's
// window.
- (void)showCertificateDialog {
  content::WebContents* contents = self.arc_webContents;
  content::NavigationEntry* entry =
      contents ? contents->GetController().GetVisibleEntry() : nullptr;
  net::X509Certificate* certificate =
      entry ? entry->GetSSL().certificate.get() : nullptr;
  NSWindow* window =
      contents ? contents->GetTopLevelNativeWindow().GetNativeNSWindow() : nil;
  if (!certificate || !window || g_certificate_panel) {
    LOG(WARNING) << "ArcCore: showCertificateDialog: "
                 << (!certificate ? "no certificate"
                                  : !window ? "no window" : "already shown");
    return;
  }
  base::apple::ScopedCFTypeRef<CFMutableArrayRef> chain =
      net::x509_util::CreateSecCertificateArrayForX509Certificate(certificate);
  if (!chain) {
    return;
  }
  static EngineCertificatePanelDelegate* delegate =
      [[EngineCertificatePanelDelegate alloc] init];
  g_certificate_panel = [[SFCertificatePanel alloc] init];
  [g_certificate_panel
      beginSheetForWindow:window
            modalDelegate:delegate
           didEndSelector:@selector(certificateSheetDidEnd:
                                                 returnCode:contextInfo:)
              contextInfo:nullptr
             certificates:base::apple::CFToNSPtrCast(chain.get())
                showGroup:YES];
}

// Chrome's "Cookies and site data" dialog for the page. Engine tabs have no
// tab-modal host, so it opens as a window of its own.
- (void)showCookiesDialog {
  if (content::WebContents* contents = self.arc_webContents) {
    PageSpecificSiteDataDialogController::CreateAndShowForWebContents(contents);
  }
}

// The engine offers no tab-capture switching, so onShareThisTabStateChanged:
// is never sent (runtime-observations.md 12.7).
// Opens Chromium's Cast dialog for this contents (runtime-observations.md
// 15.3); YES when the call created it.
- (BOOL)cast {
  content::WebContents* contents = self.arc_webContents;
  if (!contents || !media_router::MediaRouterEnabled(contents->GetBrowserContext())) {
    return NO;
  }
  auto* controller =
      media_router::MediaRouterDialogController::GetOrCreateForWebContents(
          contents);
  return controller &&
         controller->ShowMediaRouterDialog(
             media_router::MediaRouterDialogActivationLocation::PAGE);
}

- (void)shareThisTab {
}

- (void)stopSharingThisTab {
}

@end
#pragma clang diagnostic pop

@implementation ArcWebContentsPDFController {
  __weak ArcWebContents* _owner;
}

- (instancetype)initArcWithOwner:(ArcWebContents*)owner {
  if ((self = [super init])) {
    _owner = owner;
  }
  return self;
}

- (pdf::PDFDocumentHelper*)arc_helperWithError:(NSError**)error {
  content::WebContents* contents = _owner.arc_webContents;
  pdf::PDFDocumentHelper* helper =
      contents ? pdf::PDFDocumentHelper::MaybeGetForFullPagePdf(*contents)
               : nullptr;
  if (!helper && error) {
    *error = PDFError(@"the page is not a PDF document");
  }
  return helper;
}

- (BOOL)availablePages:(void (^)(int))pages error:(NSError**)error {
  pdf::PDFDocumentHelper* helper = [self arc_helperWithError:error];
  if (!helper) {
    return NO;
  }
  void (^callback)(int) = [pages copy];
  __weak ArcWebContentsPDFController* weakSelf = self;
  helper->RegisterForDocumentLoadComplete(base::BindOnce(^{
    pdf::PDFDocumentHelper* loaded = [weakSelf arc_helperWithError:nil];
    if (!loaded) {
      return;
    }
    loaded->GetPdfBytes(
        0, base::BindOnce(^(pdf::mojom::PdfListener::GetPdfBytesStatus status,
                            const std::vector<uint8_t>& bytes,
                            uint32_t page_count) {
          if (callback && !arc::IsShuttingDown()) {
            callback(static_cast<int>(page_count));
          }
        }));
  }));
  return YES;
}

- (BOOL)getAvailableTextOn:(int)availableTextOn
                  callback:(void (^)(NSString*))callback
                     error:(NSError**)error {
  pdf::PDFDocumentHelper* helper = [self arc_helperWithError:error];
  if (!helper) {
    return NO;
  }
  if (availableTextOn < 0) {
    if (error) {
      *error = PDFError(@"no such page");
    }
    return NO;
  }
  void (^completion)(NSString*) = [callback copy];
  int page = availableTextOn;
  __weak ArcWebContentsPDFController* weakSelf = self;
  helper->RegisterForDocumentLoadComplete(base::BindOnce(^{
    pdf::PDFDocumentHelper* loaded = [weakSelf arc_helperWithError:nil];
    if (!loaded) {
      return;
    }
    loaded->GetPageText(page, base::BindOnce(^(const std::u16string& text) {
                          if (completion && !arc::IsShuttingDown()) {
                            completion(base::SysUTF16ToNSString(text));
                          }
                        }));
  }));
  return YES;
}

#include "arc/gen/stubs/ArcWebContentsPDFController.inc"

@end
