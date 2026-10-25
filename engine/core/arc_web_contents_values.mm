#import "arc/api/ArcCore.h"

#include <string>

#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#import "arc/core/arc_web_contents_internal.h"
#include "base/strings/sys_string_conversions.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/web_contents.h"
#include "net/base/apple/url_conversions.h"
#include "url/gurl.h"

namespace {

NSURL* NSURLOrNil(const GURL& url) {
  return url.is_valid() && !url.is_empty() ? net::NSURLWithGURL(url) : nil;
}

ArcBackForwardListItem* ItemForEntry(content::NavigationEntry* entry) {
  if (!entry) {
    return nil;
  }
  return [[ArcBackForwardListItem alloc]
      initArcWithTitle:base::SysUTF16ToNSString(entry->GetTitleForDisplay())
                   url:NSURLOrNil(entry->GetVirtualURL())
              uniqueID:entry->GetUniqueID()];
}

}  // namespace

@implementation ArcFindResult

@synthesize numMatches = _numMatches;
@synthesize activeMatchOrdinal = _activeMatchOrdinal;

- (instancetype)initArcWithNumMatches:(NSInteger)numMatches
                   activeMatchOrdinal:(NSInteger)activeMatchOrdinal {
  if ((self = [super init])) {
    _numMatches = numMatches;
    _activeMatchOrdinal = activeMatchOrdinal;
  }
  return self;
}

#include "arc/gen/stubs/ArcFindResult.inc"

@end

@implementation ArcNavigationAction

@synthesize url = _url;
@synthesize referrer = _referrer;
@synthesize navigationType = _navigationType;
@synthesize navigationDisposition = _navigationDisposition;

- (instancetype)initArcWithURL:(NSURL*)url
                      referrer:(NSURL*)referrer
                navigationType:(NSUInteger)navigationType
                   disposition:(NSInteger)disposition {
  if ((self = [super init])) {
    _url = url;
    _referrer = referrer;
    _navigationType = navigationType;
    _navigationDisposition = disposition;
  }
  return self;
}

#include "arc/gen/stubs/ArcNavigationAction.inc"

@end

@implementation ArcBackForwardListItem {
  int _uniqueID;
}

@synthesize title = _title;
@synthesize url = _url;

- (instancetype)initArcWithTitle:(NSString*)title
                             url:(NSURL*)url
                        uniqueID:(int)uniqueID {
  if ((self = [super init])) {
    _title = [title copy];
    _url = url;
    _uniqueID = uniqueID;
  }
  return self;
}

- (int)arc_uniqueID {
  return _uniqueID;
}

- (BOOL)isValid {
  return _uniqueID != 0;
}

- (BOOL)isEqual:(id)other {
  return [other isKindOfClass:[ArcBackForwardListItem class]] &&
         ((ArcBackForwardListItem*)other)->_uniqueID == _uniqueID;
}

- (NSUInteger)hash {
  return static_cast<NSUInteger>(_uniqueID);
}

#include "arc/gen/stubs/ArcBackForwardListItem.inc"

@end

@implementation ArcBackForwardList

@synthesize backList = _backList;
@synthesize forwardList = _forwardList;
@synthesize backItem = _backItem;
@synthesize currentItem = _currentItem;
@synthesize forwardItem = _forwardItem;

- (instancetype)initArcWithWebContents:(content::WebContents*)contents {
  if ((self = [super init])) {
    NSMutableArray<ArcBackForwardListItem*>* back = [NSMutableArray array];
    NSMutableArray<ArcBackForwardListItem*>* forward = [NSMutableArray array];
    if (contents) {
      content::NavigationController& controller = contents->GetController();
      int current = controller.GetLastCommittedEntryIndex();
      for (int i = 0; i < controller.GetEntryCount(); ++i) {
        ArcBackForwardListItem* item =
            ItemForEntry(controller.GetEntryAtIndex(i));
        if (!item || controller.GetEntryAtIndex(i)->IsInitialEntry()) {
          continue;
        }
        if (i < current) {
          [back addObject:item];
        } else if (i > current) {
          [forward addObject:item];
        } else {
          _currentItem = item;
        }
      }
    }
    _backList = back;
    _forwardList = forward;
    _backItem = back.lastObject;
    _forwardItem = forward.firstObject;
  }
  return self;
}

- (instancetype)init {
  return [self initArcWithWebContents:nullptr];
}

#include "arc/gen/stubs/ArcBackForwardList.inc"

@end

@implementation ArcSecureContext

@synthesize state = _state;

- (instancetype)initArcWithState:(NSUInteger)state {
  if ((self = [super init])) {
    _state = state;
  }
  return self;
}

#include "arc/gen/stubs/ArcSecureContext.inc"

@end

@implementation ArcPermissionRequest

@synthesize type = _type;
@synthesize originUrl = _originUrl;
@synthesize additionalData = _additionalData;

- (instancetype)initArcWithType:(NSInteger)type
                      originUrl:(NSString*)originUrl
                 additionalData:(NSDictionary*)additionalData {
  if ((self = [super init])) {
    _type = type;
    _originUrl = [originUrl copy];
    _additionalData = additionalData ?: @{};
  }
  return self;
}

#include "arc/gen/stubs/ArcPermissionRequest.inc"

@end

@implementation ArcDisplayNameOrOrigin

@synthesize nameOrOrigin = _nameOrOrigin;
@synthesize isOrigin = _isOrigin;

- (instancetype)initArcWithNameOrOrigin:(NSString*)nameOrOrigin
                               isOrigin:(BOOL)isOrigin {
  if ((self = [super init])) {
    _nameOrOrigin = [nameOrOrigin copy];
    _isOrigin = isOrigin;
  }
  return self;
}

#include "arc/gen/stubs/ArcDisplayNameOrOrigin.inc"

@end

@implementation ArcContextMenuElementInfo

@synthesize x = _x;
@synthesize y = _y;
@synthesize topLevelURL = _topLevelURL;
@synthesize subFrameURL = _subFrameURL;
@synthesize linkURL = _linkURL;
@synthesize sourceAttributeURL = _sourceAttributeURL;
@synthesize selectionText = _selectionText;
@synthesize suggestedFilename = _suggestedFilename;
@synthesize misspelledWord = _misspelledWord;
@synthesize dictionarySuggestions = _dictionarySuggestions;
@synthesize inputType = _inputType;
@synthesize nodeType = _nodeType;
@synthesize isEditable = _isEditable;

// inputType carries blink::mojom::FormControlType + 1 (0 = not a form
// control) and nodeType blink::mojom::ContextMenuDataMediaType.
// TODO(arc-alive): spec-questions.md Q15.
- (instancetype)initArcWithParams:(const content::ContextMenuParams&)params {
  if ((self = [super init])) {
    _x = params.x;
    _y = params.y;
    _topLevelURL = NSURLOrNil(params.page_url);
    _subFrameURL = params.frame_url != params.page_url
                       ? NSURLOrNil(params.frame_url)
                       : nil;
    _linkURL = NSURLOrNil(params.link_url);
    _sourceAttributeURL = NSURLOrNil(params.src_url);
    _selectionText = base::SysUTF16ToNSString(params.selection_text);
    _suggestedFilename = base::SysUTF16ToNSString(params.suggested_filename);
    _misspelledWord = base::SysUTF16ToNSString(params.misspelled_word);
    NSMutableArray<NSString*>* suggestions = [NSMutableArray array];
    for (const std::u16string& suggestion : params.dictionary_suggestions) {
      [suggestions addObject:base::SysUTF16ToNSString(suggestion)];
    }
    _dictionarySuggestions = suggestions;
    _inputType = params.form_control_type
                     ? static_cast<NSInteger>(*params.form_control_type) + 1
                     : 0;
    _nodeType = static_cast<NSInteger>(params.media_type);
    _isEditable = params.is_editable;
  }
  return self;
}

#include "arc/gen/stubs/ArcContextMenuElementInfo.inc"

@end

@implementation ArcMenuItemModel {
  int _commandID;
  __weak id _delegate;
}

@synthesize type = _type;
@synthesize label = _label;
@synthesize isEnabled = _isEnabled;

- (instancetype)initArcWithType:(NSInteger)type
                          label:(NSString*)label
                      isEnabled:(BOOL)isEnabled
                      commandID:(int)commandID {
  if ((self = [super init])) {
    _type = type;
    _label = [label copy];
    _isEnabled = isEnabled;
    _commandID = commandID;
  }
  return self;
}

- (int)arc_commandID {
  return _commandID;
}

- (BOOL)isVisible {
  return YES;
}

- (NSString*)accessibleName {
  return [_label stringByReplacingOccurrencesOfString:@"&" withString:@""];
}

// TODO(arc-alive): spec-questions.md Q16 (the delegate protocol is not
// visible; it is stored and never called).
- (void)setDelegate:(id)delegate {
  _delegate = delegate;
}

#include "arc/gen/stubs/ArcMenuItemModel.inc"

@end

@implementation ArcMenuModel

@synthesize items = _items;

- (instancetype)initArcWithItems:(NSArray<ArcMenuItemModel*>*)items {
  if ((self = [super init])) {
    _items = [items copy] ?: @[];
  }
  return self;
}

- (void)menuWillShow {
}

- (void)menuWillClose {
}

#include "arc/gen/stubs/ArcMenuModel.inc"

@end

@implementation ArcErrorStatus

@synthesize processTerminationStatus = _processTerminationStatus;
@synthesize crashedErrorCode = _crashedErrorCode;

- (instancetype)initArcWithTerminationStatus:(NSInteger)status
                                    exitCode:(int)exitCode {
  if ((self = [super init])) {
    _processTerminationStatus = status;
    _crashedErrorCode = exitCode;
  }
  return self;
}

#include "arc/gen/stubs/ArcErrorStatus.inc"

@end

@implementation ArcWebContentsMediaSession {
  __weak id<ArcWebContentsMediaSessionDelegate> _delegate;
}

@synthesize owner = _owner;

- (void)setDelegate:(id<ArcWebContentsMediaSessionDelegate>)delegate {
  _delegate = delegate;
}

- (id<ArcWebContentsMediaSessionDelegate>)arc_delegate {
  return _delegate;
}

- (id)getMediaContentTypes:(NSError**)mediaContentTypes {
  return [NSIndexSet indexSet];
}

#include "arc/gen/stubs/ArcWebContentsMediaSession.inc"

@end

@implementation ArcWebContentsThumbnailsGenerator {
  NSHashTable* _observers;
}

@synthesize owner = _owner;

- (void)addObserver:(id<ArcWebContentsThumbnailsGeneratorObserver>)observer {
  if (!_observers) {
    _observers = [NSHashTable weakObjectsHashTable];
  }
  if (observer) {
    [_observers addObject:observer];
  }
}

- (void)removeObserver:
    (id<ArcWebContentsThumbnailsGeneratorObserver>)observer {
  if (observer) {
    [_observers removeObject:observer];
  }
}

- (BOOL)requestThumbnail:(NSError**)thumbnail {
  ArcWebContents* owner = _owner;
  if (!owner.arc_webContents) {
    if (thumbnail) {
      *thumbnail = [NSError
          errorWithDomain:ArcErrorDomain
                     code:1
                 userInfo:@{
                   NSLocalizedDescriptionKey : @"The web contents is closed"
                 }];
    }
    return NO;
  }
  [self arc_capture];
  return YES;
}

- (void)arc_deliverThumbnailIfObserved {
  if (_observers.count) {
    [self arc_capture];
  }
}

- (void)arc_capture {
  ArcWebContents* owner = _owner;
  __weak ArcWebContentsThumbnailsGenerator* weakSelf = self;
  [owner captureViewport:^(NSImage* image) {
    ArcWebContentsThumbnailsGenerator* strongSelf = weakSelf;
    ArcWebContents* contents = strongSelf.owner;
    if (!image || !contents) {
      return;
    }
    for (id<ArcWebContentsThumbnailsGeneratorObserver> observer in
         strongSelf->_observers.allObjects) {
      if ([observer respondsToSelector:@selector(webContents:
                                              thumbnailReady:)]) {
        [observer webContents:contents thumbnailReady:image];
      }
    }
  }];
}

- (BOOL)isEqual:(id)other {
  return [other isKindOfClass:[ArcWebContentsThumbnailsGenerator class]] &&
         ((ArcWebContentsThumbnailsGenerator*)other).owner == _owner;
}

- (NSUInteger)hash {
  return reinterpret_cast<NSUInteger>((__bridge void*)_owner);
}

#include "arc/gen/stubs/ArcWebContentsThumbnailsGenerator.inc"

@end

// TODO(arc-alive): spec-questions.md Q17 (ArcFreezingVoteType meaning; votes
// are recorded and cleared but do not freeze or unfreeze pages yet).
@implementation ArcFreezingVoteToken {
  __weak ArcWebContents* _owner;
  NSInteger _type;
  BOOL _cleared;
}

- (instancetype)initArcWithOwner:(ArcWebContents*)owner type:(NSInteger)type {
  if ((self = [super init])) {
    _owner = owner;
    _type = type;
  }
  return self;
}

- (void)clearVote {
  if (_cleared) {
    return;
  }
  _cleared = YES;
  [_owner arc_freezingVoteCleared:self];
}

#include "arc/gen/stubs/ArcFreezingVoteToken.inc"

@end
