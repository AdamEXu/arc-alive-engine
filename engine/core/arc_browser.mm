#import "arc/api/ArcCore.h"

#import "arc/core/arc_autocomplete.h"
#import "arc/core/arc_extensions.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "components/sessions/core/session_id.h"

@implementation ArcBrowser {
  __weak id<ArcBrowserDelegate> _delegate;
  __weak NSWindow* _window;
  // Web contents created through this browser; closed with it.
  NSMutableArray<ArcWebContents*>* _webContents;
  BOOL _closed;
}

@synthesize sidePanel = _sidePanel;

- (instancetype)initArcWithContext:(ArcBrowserContext*)context
                               type:(NSInteger)type
                   windowIdentifier:(NSString*)windowIdentifier {
  if ((self = [super init])) {
    _context = context;
    _type = type;
    _windowIdentifier = [windowIdentifier copy];
    _sessionId = [[ArcSessionID alloc] initArcWithSessionID:SessionID::NewUnique()];
    _webContents = [NSMutableArray array];
  }
  return self;
}

- (ArcBrowserSidePanel*)sidePanel {
  if (!_sidePanel) {
    _sidePanel = [[ArcBrowserSidePanel alloc] init];
  }
  return _sidePanel;
}

- (BOOL)isInitialized {
  return !_closed;
}

- (void)setDelegate:(id<ArcBrowserDelegate>)delegate {
  _delegate = delegate;
}

- (void)setWindow:(NSWindow*)window {
  _window = window;
}

- (id<ArcBrowserDelegate>)arc_delegate {
  return _delegate;
}

- (NSWindow*)arc_window {
  return _window;
}

- (NSArray<ArcWebContents*>*)arc_webContentsList {
  return [_webContents copy];
}

- (ArcWebContents*)createWebContents:(ArcWebContentsConfiguration*)webContents {
  if (_closed) {
    return nil;
  }
  ArcWebContents* contents = [_context arc_createWebContents:webContents
                                                     browser:self];
  if (contents) {
    [_webContents addObject:contents];
  }
  return contents;
}

- (void)takeOwnershipOfWebContents:(ArcWebContents*)webContents {
  if (webContents && ![_webContents containsObject:webContents]) {
    [_webContents addObject:webContents];
  }
}

- (void)arc_webContentsDidClose:(ArcWebContents*)webContents {
  [_webContents removeObject:webContents];
}

// TODO(arc-alive): browser windows area. Beforeunload handlers are skipped
// regardless of the flag; tabs are closed and the callback receives 0.
- (void)tryToCloseSkipBeforeUnloadHandlers:(BOOL)closeSkipBeforeUnloadHandlers
                                  callback:(void (^)(NSInteger))callback {
  void (^completion)(NSInteger) = [callback copy];
  if (!_closed) {
    _closed = YES;
    [[ArcBrowserApplication arc_current] arc_didCloseBrowser:self];
    for (ArcWebContents* contents in [_webContents copy]) {
      [contents arc_closeNotifyingDelegate];
    }
    [_webContents removeAllObjects];
  }
  ArcPostCompletion(completion, ^{
    completion(0);
  });
}

- (BOOL)autocomplete:(id)autocomplete
               cursorPosition:(int)cursorPosition
    preventInlineAutocomplete:(BOOL)preventInlineAutocomplete
                   startFresh:(BOOL)fresh
                      keyword:(id)keyword
                        error:(NSError**)error
                   completion:(void (^)(ArcAutocompleteResult*, BOOL))completion {
  return arc::BrowserAutocomplete(self, autocomplete, cursorPosition,
                                  preventInlineAutocomplete, fresh, keyword,
                                  error, completion);
}

- (void)deleteAutocompleteMatch:(ArcAutocompleteMatch*)autocompleteMatch {
  arc::BrowserDeleteAutocompleteMatch(self, autocompleteMatch);
}

- (void)executeExtensionAction:(id)extensionAction {
  arc::BrowserExecuteExtensionAction(self, extensionAction);
}

- (void)pinExtension:(id)pinExtension {
  arc::BrowserPinExtension(self, pinExtension, YES);
}

- (void)unpinExtension:(id)unpinExtension {
  arc::BrowserPinExtension(self, unpinExtension, NO);
}

- (void)moveExtension:(id)moveExtension targetIndex:(NSUInteger)targetIndex {
  arc::BrowserMoveExtension(self, moveExtension, targetIndex);
}

- (void)showExtensionContextMenu:(id)extensionContextMenu {
  arc::BrowserShowExtensionContextMenu(self, extensionContextMenu);
}

- (void)triggerExtensionOmniboxInput:(id)triggerExtensionOmniboxInput
                           inputText:(id)inputText
                         disposition:(NSInteger)disposition {
  arc::BrowserTriggerExtensionOmniboxInput(self, triggerExtensionOmniboxInput,
                                           inputText, disposition);
}

#include "arc/gen/stubs/ArcBrowser.inc"

@end
