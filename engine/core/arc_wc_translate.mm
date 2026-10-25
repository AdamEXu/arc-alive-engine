#import "arc/core/arc_wc_translate.h"

#include <string>
#include <vector>

#import "arc/core/arc_internal.h"
#import "arc/core/arc_wc_misc.h"
#include "base/i18n/case_conversion.h"
#include "base/no_destructor.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/translate/chrome_translate_client.h"
#include "chrome/browser/ui/browser_window.h"
#include "chrome/browser/ui/translate/translate_bubble_factory.h"
#include "components/language_detection/core/constants.h"
#include "components/translate/core/browser/language_state.h"
#include "components/translate/core/browser/translate_download_manager.h"
#include "components/translate/core/browser/translate_manager.h"
#include "components/translate/core/browser/translate_metrics_logger.h"
#include "components/translate/core/browser/translate_prefs.h"
#include "components/translate/core/browser/translate_step.h"
#include "components/translate/core/common/translate_errors.h"
#include "content/public/browser/web_contents.h"
#include "google_apis/google_api_keys.h"
#include "net/base/network_change_notifier.h"
#include "ui/base/l10n/l10n_util.h"

namespace arc {
namespace {

std::u16string DisplayName(const std::string& code,
                           const std::string& display_locale) {
  return l10n_util::GetDisplayNameForLocale(code, display_locale, true);
}

// Display names in the application locale, as didDetermineSourceLanguage:
// sends them (runtime-observations.md 10.16); "und" passes through.
NSString* LanguageName(const std::string& code) {
  if (code.empty() || code == language_detection::kUnknownLanguageCode) {
    return base::SysUTF8ToNSString(code);
  }
  return base::SysUTF16ToNSString(
      DisplayName(code, g_browser_process->GetApplicationLocale()));
}

// Accepts a language code or a display name in the application locale, in
// English or in the language itself. Returns an empty string otherwise.
std::string LanguageCodeFromArgument(id argument) {
  NSString* text = nil;
  if ([argument isKindOfClass:[NSString class]]) {
    text = argument;
  } else if ([argument isKindOfClass:[NSLocale class]]) {
    text = [(NSLocale*)argument languageCode];
  }
  text = [text stringByTrimmingCharactersInSet:NSCharacterSet
                                                   .whitespaceCharacterSet];
  if (!text.length) {
    return std::string();
  }
  std::string value = base::SysNSStringToUTF8(text);
  std::vector<std::string> codes;
  translate::TranslateDownloadManager::GetSupportedLanguages(true, &codes);
  for (const std::string& code : codes) {
    if (base::EqualsCaseInsensitiveASCII(code, value)) {
      return code;
    }
  }
  std::u16string name = base::SysNSStringToUTF16(text);
  std::string locale = g_browser_process->GetApplicationLocale();
  for (const std::string& display_locale :
       std::vector<std::string>{locale, "en", ""}) {
    for (const std::string& code : codes) {
      std::u16string candidate =
          DisplayName(code, display_locale.empty() ? code : display_locale);
      base::TrimString(candidate, u"‏", &candidate);
      if (base::i18n::ToLower(candidate) == base::i18n::ToLower(name)) {
        return code;
      }
    }
  }
  return std::string();
}

ChromeTranslateClient* TranslateClient(ArcWebContents* wrapper) {
  content::WebContents* contents = wrapper.arc_webContents;
  return contents ? ChromeTranslateClient::FromWebContents(contents) : nullptr;
}

class EngineTranslateBubbleFactory : public TranslateBubbleFactory {
 public:
  EngineTranslateBubbleFactory() = default;
  EngineTranslateBubbleFactory(const EngineTranslateBubbleFactory&) = delete;
  EngineTranslateBubbleFactory& operator=(const EngineTranslateBubbleFactory&) =
      delete;
  ~EngineTranslateBubbleFactory() override = default;

 protected:
  ShowTranslateBubbleResult ShowImplementation(
      BrowserWindow* window,
      content::WebContents* web_contents,
      translate::TranslateStep step,
      const std::string& source_language,
      const std::string& target_language,
      translate::TranslateErrors error_type) override {
    ArcWebContents* wrapper =
        web_contents ? [ArcWebContents arc_wrapperForWebContents:web_contents]
                     : nil;
    if (!wrapper) {
      return ShowTranslateBubbleResult::kBrowserWindowNotValid;
    }
    if (error_type != translate::TranslateErrors::NONE) {
      step = translate::TRANSLATE_STEP_TRANSLATE_ERROR;
    }
    NSString* source = LanguageName(source_language);
    NSString* target = LanguageName(target_language);
    int error = static_cast<int>(error_type);
    switch (step) {
      case translate::TRANSLATE_STEP_BEFORE_TRANSLATE: {
        if (!TranslateKeyConfigured()) {
          break;
        }
        PostToUIDelegate(wrapper, ^(ArcWebContents* contents,
                                    id<ArcWebContentsUIDelegate> delegate) {
          if ([delegate respondsToSelector:@selector
                        (webContents:showTranslateBubble:withTargetLanguage:)]) {
            [delegate webContents:contents
                showTranslateBubble:source
                 withTargetLanguage:target];
          }
        });
        break;
      }
      case translate::TRANSLATE_STEP_TRANSLATING: {
        PostToUIDelegate(wrapper, ^(ArcWebContents* contents,
                                    id<ArcWebContentsUIDelegate> delegate) {
          if ([delegate respondsToSelector:@selector
                        (webContentsShowTranslateInProgress:)]) {
            [delegate webContentsShowTranslateInProgress:contents];
          }
        });
        break;
      }
      case translate::TRANSLATE_STEP_AFTER_TRANSLATE: {
        PostToUIDelegate(wrapper, ^(ArcWebContents* contents,
                                    id<ArcWebContentsUIDelegate> delegate) {
          if ([delegate respondsToSelector:@selector
                        (webContents:showTranslateComplete:)]) {
            [delegate webContents:contents showTranslateComplete:target];
          }
          if ([delegate respondsToSelector:@selector
                        (webContents:onTranslateCompleteToLanguage:)]) {
            [delegate webContents:contents
                onTranslateCompleteToLanguage:target];
          }
        });
        break;
      }
      case translate::TRANSLATE_STEP_TRANSLATE_ERROR: {
        PostToUIDelegate(wrapper, ^(ArcWebContents* contents,
                                    id<ArcWebContentsUIDelegate> delegate) {
          if ([delegate respondsToSelector:@selector
                        (webContents:showTranslateError:)]) {
            [delegate webContents:contents showTranslateError:error];
          }
          if ([delegate respondsToSelector:@selector
                        (webContents:onTranslateError:)]) {
            [delegate webContents:contents onTranslateError:error];
          }
        });
        break;
      }
      case translate::TRANSLATE_STEP_AFTER_UNDO:
        break;
    }
    return ShowTranslateBubbleResult::kSuccess;
  }
};

}  // namespace

bool TranslateKeyConfigured() {
  return google_apis::HasAPIKeyConfigured();
}

void InstallTranslateUI() {
  static base::NoDestructor<EngineTranslateBubbleFactory> factory;
  TranslateBubbleFactory::SetFactory(factory.get());
}

}  // namespace arc

// The selectors are declared on the class itself in the generated header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcWebContents (Translate)

// The argument is a display name like the strings of
// supportedTranslateLanguages, or a language code; anything else translates
// to the language the engine would offer.
- (void)translateToTargetLanguage:(id)targetLanguage {
  arc::InstallTranslateUI();
  ChromeTranslateClient* client = arc::TranslateClient(self);
  translate::TranslateManager* manager =
      client ? client->GetTranslateManager() : nullptr;
  if (!manager) {
    return;
  }
  std::string target = arc::LanguageCodeFromArgument(targetLanguage);
  if (target.empty()) {
    target = translate::TranslateManager::GetTargetLanguage(
        client->GetTranslatePrefs().get(), nullptr);
  }
  std::string source = manager->GetLanguageState()->source_language();
  if (source.empty()) {
    source = language_detection::kUnknownLanguageCode;
  }
  // TranslatePage never finishes when Chromium refuses to translate (offline,
  // no API key), so that is reported as an error (runtime-observations.md
  // 11.4: error 2 without a key).
  if (!arc::TranslateKeyConfigured() || !manager->CanManuallyTranslate()) {
    TranslateBubbleFactory::Show(
        nullptr, self.arc_webContents, translate::TRANSLATE_STEP_TRANSLATE_ERROR,
        source, target,
        arc::TranslateKeyConfigured() && net::NetworkChangeNotifier::IsOffline()
            ? translate::TranslateErrors::NETWORK
            : translate::TranslateErrors::INITIALIZATION_ERROR,
        /*is_user_gesture=*/true);
    return;
  }
  manager->TranslatePage(source, target, /*triggered_from_menu=*/true,
                         translate::TranslationType::kManualUiInitialTranslation);
}

- (void)revertTranslation {
  ChromeTranslateClient* client = arc::TranslateClient(self);
  if (translate::TranslateManager* manager =
          client ? client->GetTranslateManager() : nullptr) {
    manager->RevertTranslation();
  }
}

@end
#pragma clang diagnostic pop
