#import <AppKit/AppKit.h>

#include <string>
#include <string_view>

#include "arc/core/arc_engine_hooks.h"
#include "base/apple/foundation_util.h"
#include "base/memory/ref_counted_memory.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile_attributes_entry.h"
#include "chrome/browser/profiles/profile_attributes_storage.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "url/gurl.h"

namespace ui {
void SetLocalizedStringRewriter(
    std::u16string (*rewriter)(const std::u16string&));
}  // namespace ui

namespace arc {
using ProductLogoProvider = scoped_refptr<base::RefCountedMemory> (*)(float);
void SetProductLogoProvider(ProductLogoProvider provider);
using HostVendorProvider = bool (*)(std::u16string* company,
                                    std::u16string* copyright);
void SetHostVendorProvider(HostVendorProvider provider);
}  // namespace arc

namespace {

constexpr std::u16string_view kChromium = u"Chromium";

// Chromium names the open source project, not the product, in these.
constexpr std::u16string_view kProjectSuffixes[] = {
    u" Authors", u" authors", u" project", u" Project", u" open source",
    u" OS",
};

const std::u16string* g_product_name = nullptr;

NSString* InfoString(NSString* key) {
  NSBundle* bundle = NSBundle.mainBundle;
  id value = [bundle objectForInfoDictionaryKey:key];
  return [value isKindOfClass:[NSString class]] && [value length] ? value : nil;
}

NSString* HostProductName() {
  return InfoString(@"CFBundleDisplayName") ?: InfoString(@"CFBundleName");
}

bool IsWordChar(char16_t c) {
  return base::IsAsciiAlpha(c) || base::IsAsciiDigit(c) || c == u'_';
}

std::u16string_view SkipClosingHtmlTags(std::u16string_view text) {
  while (text.starts_with(u"</")) {
    size_t end = text.find(u'>');
    if (end == std::u16string_view::npos) {
      return text;
    }
    text.remove_prefix(end + 1);
  }
  return text;
}

bool NamesProject(std::u16string_view rest) {
  rest = SkipClosingHtmlTags(rest);
  for (std::u16string_view suffix : kProjectSuffixes) {
    if (rest.starts_with(suffix)) {
      return true;
    }
  }
  return false;
}

// TODO(arc-alive): spec-questions.md Q148.
std::u16string RewriteProductName(const std::u16string& text) {
  if (!g_product_name || text.find(kChromium) == std::u16string::npos ||
      GURL(text).is_valid()) {
    return text;
  }
  std::u16string out;
  out.reserve(text.size());
  size_t pos = 0;
  while (true) {
    size_t hit = text.find(kChromium, pos);
    if (hit == std::u16string::npos) {
      out.append(text, pos, std::u16string::npos);
      break;
    }
    size_t end = hit + kChromium.size();
    std::u16string_view rest = std::u16string_view(text).substr(end);
    bool word = (hit == 0 || !IsWordChar(text[hit - 1])) &&
                (rest.empty() || !IsWordChar(rest.front()));
    out.append(text, pos, hit - pos);
    out.append(word && !NamesProject(rest) ? std::u16string_view(*g_product_name)
                                           : kChromium);
    pos = end;
  }
  return out;
}

scoped_refptr<base::RefCountedMemory> HostIconPNG(float scale) {
  if (!NSThread.isMainThread || scale <= 0 || scale > 8) {
    return nullptr;
  }
  NSImage* icon = NSApp.applicationIconImage;
  if (!icon) {
    return nullptr;
  }
  NSInteger pixels = static_cast<NSInteger>(32 * scale + 0.5);
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc]
      initWithBitmapDataPlanes:nullptr
                    pixelsWide:pixels
                    pixelsHigh:pixels
                 bitsPerSample:8
               samplesPerPixel:4
                      hasAlpha:YES
                      isPlanar:NO
                colorSpaceName:NSDeviceRGBColorSpace
                   bytesPerRow:0
                  bitsPerPixel:0];
  if (!rep) {
    return nullptr;
  }
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext =
      [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
  NSGraphicsContext.currentContext.imageInterpolation =
      NSImageInterpolationHigh;
  [icon drawInRect:NSMakeRect(0, 0, pixels, pixels)
          fromRect:NSZeroRect
         operation:NSCompositingOperationCopy
          fraction:1.0];
  [NSGraphicsContext restoreGraphicsState];
  NSData* png = [rep representationUsingType:NSBitmapImageFileTypePNG
                                  properties:@{}];
  if (!png.length) {
    return nullptr;
  }
  return base::MakeRefCounted<base::RefCountedBytes>(
      base::apple::NSDataToSpan(png));
}

// "Copyright © 2020-2026 Example Inc. All rights reserved." gives the company
// "Example Inc".
bool HostVendor(std::u16string* company, std::u16string* copyright) {
  NSString* notice = InfoString(@"NSHumanReadableCopyright");
  if (!notice) {
    return false;
  }
  NSString* name = [notice
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  NSRegularExpression* prefix = [NSRegularExpression
      regularExpressionWithPattern:
          @"^(copyright\\s*)?(\\(c\\)|©)?\\s*([0-9]{4}(\\s*[-–]\\s*[0-9]{4})?)?[,\\s]*"
                           options:NSRegularExpressionCaseInsensitive
                             error:nil];
  name = [prefix stringByReplacingMatchesInString:name
                                          options:0
                                            range:NSMakeRange(0, name.length)
                                     withTemplate:@""];
  NSRange reserved = [name rangeOfString:@"all rights reserved"
                                 options:NSCaseInsensitiveSearch];
  if (reserved.location != NSNotFound) {
    name = [name substringToIndex:reserved.location];
  }
  name = [name stringByTrimmingCharactersInSet:
                   [NSCharacterSet characterSetWithCharactersInString:@" .,"]];
  if (!name.length) {
    return false;
  }
  *company = base::SysNSStringToUTF16(name);
  *copyright = base::SysNSStringToUTF16(notice);
  return true;
}

}  // namespace

namespace arc {

// A profile that still carries Chromium's placeholder name from before the
// engine named the product after the host gets the host's placeholder.
void RenameChromiumDefaultProfileNames() {
  if (!g_product_name || !g_browser_process->profile_manager()) {
    return;
  }
  for (ProfileAttributesEntry* entry : g_browser_process->profile_manager()
                                           ->GetProfileAttributesStorage()
                                           .GetAllProfilesAttributes()) {
    std::u16string name = entry->GetLocalProfileName();
    std::u16string renamed = RewriteProductName(name);
    if (entry->IsUsingDefaultName() && renamed != name) {
      entry->SetLocalProfileName(renamed, /*is_default_name=*/true);
    }
  }
}

}  // namespace arc

@interface EngineBrandingInstaller : NSObject
@end

@implementation EngineBrandingInstaller

+ (void)load {
  for (NSString* argument in NSProcessInfo.processInfo.arguments) {
    if ([argument hasPrefix:@"--type="]) {
      return;
    }
  }
  if (NSString* name = HostProductName()) {
    g_product_name = new std::u16string(base::SysNSStringToUTF16(name));
    ui::SetLocalizedStringRewriter(&RewriteProductName);
  }
  arc::SetProductLogoProvider(&HostIconPNG);
  arc::SetHostVendorProvider(&HostVendor);
}

@end
