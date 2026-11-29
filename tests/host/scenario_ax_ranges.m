// Native accessibility text queries with stale input: text markers, marker
// ranges and NSRanges captured before the page shortens its text are passed
// back to the parameterized attributes of the web area. Covers the crash in
// AXPosition word boundary code (chromium-patches/0093): the host and the
// renderer stay alive and every call returns nil or a sane value.

#import "host.h"

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSString* const kAXRangesPage =
    @"<!doctype html><html><head><meta charset=utf-8><title>AXRanges</title>"
    @"</head><body>"
    @"<p id=a>alpha bravo charlie delta echo foxtrot golf hotel india juliet "
    @"kilo lima mike november oscar papa quebec romeo sierra tango</p>"
    @"<p id=b></p>"
    @"<script>"
    @"const a = document.getElementById('a');"
    @"const b = document.getElementById('b');"
    @"const longA = a.firstChild.data;"
    @"const longB = '\\uD83D\\uDE00 smile \\uD83D\\uDE00 wide grin '"
    @"  + '\\uD83D\\uDC4D\\uD83C\\uDFFD thumbs \\u00E9\\u0301 end';"
    @"b.textContent = longB;"
    @"window.shorten = () => {"
    @"  a.firstChild.data = 'al'; b.textContent = '\\uD83D\\uDE00'; return 'short';"
    @"};"
    @"window.restore = () => {"
    @"  a.firstChild.data = longA; b.textContent = longB; return 'long';"
    @"};"
    @"let timer = 0, flip = false;"
    @"window.toggle = (on) => {"
    @"  clearInterval(timer);"
    @"  if (on) timer = setInterval(() => {"
    @"    flip = !flip; flip ? shorten() : restore();"
    @"    if (flip) b.remove(); else document.body.insertBefore(b, a.nextSibling);"
    @"  }, 25);"
    @"  return 'toggled';"
    @"};"
    @"</script></body></html>";

static NSArray<NSString*>* AXRMarkerAttributes(void) {
  return @[
    @"AXLeftWordTextMarkerRangeForTextMarker",
    @"AXRightWordTextMarkerRangeForTextMarker",
    @"AXNextWordEndTextMarkerForTextMarker",
    @"AXPreviousWordStartTextMarkerForTextMarker",
    @"AXLineTextMarkerRangeForTextMarker",
    @"AXLeftLineTextMarkerRangeForTextMarker",
    @"AXRightLineTextMarkerRangeForTextMarker",
    @"AXNextLineEndTextMarkerForTextMarker",
    @"AXPreviousLineStartTextMarkerForTextMarker",
    @"AXParagraphTextMarkerRangeForTextMarker",
    @"AXNextParagraphEndTextMarkerForTextMarker",
    @"AXPreviousParagraphStartTextMarkerForTextMarker",
    @"AXSentenceTextMarkerRangeForTextMarker",
    @"AXNextSentenceEndTextMarkerForTextMarker",
    @"AXPreviousSentenceStartTextMarkerForTextMarker",
    @"AXStyleTextMarkerRangeForTextMarker",
    @"AXNextTextMarkerForTextMarker",
    @"AXPreviousTextMarkerForTextMarker",
    @"AXLineForTextMarker",
    @"AXUIElementForTextMarker",
  ];
}

static NSArray<NSString*>* AXRMarkerRangeAttributes(void) {
  return @[
    @"AXStringForTextMarkerRange",
    @"AXBoundsForTextMarkerRange",
    @"AXLengthForTextMarkerRange",
    @"AXAttributedStringForTextMarkerRangeWithOptions",
  ];
}

static NSArray<NSString*>* AXRNSRangeAttributes(void) {
  return @[
    NSAccessibilityStringForRangeParameterizedAttribute,
    NSAccessibilityBoundsForRangeParameterizedAttribute,
    NSAccessibilityAttributedStringForRangeParameterizedAttribute,
    NSAccessibilityRTFForRangeParameterizedAttribute,
  ];
}

@interface AXRangesProbe : NSObject
@property(nonatomic) NSInteger processGone;
@property(nonatomic) NSInteger calls;
@property(nonatomic) NSInteger insane;
@property(nonatomic) NSInteger exceptions;
@property(nonatomic) NSUInteger maxLength;
@property(nonatomic, strong) NSMutableArray* staleMarkers;
@property(nonatomic, strong) NSMutableArray* staleRanges;
@property(nonatomic, strong) NSMutableArray* staleElements;
@end

@implementation AXRangesProbe

- (instancetype)init {
  if ((self = [super init])) {
    _staleMarkers = [NSMutableArray array];
    _staleRanges = [NSMutableArray array];
    _staleElements = [NSMutableArray array];
    _maxLength = 4096;
  }
  return self;
}

- (void)webContentsProcessGone:(ArcWebContents*)webContents {
  self.processGone++;
}

- (BOOL)isSane:(id)value {
  if (!value) {
    return YES;
  }
  if ([value isKindOfClass:[NSString class]]) {
    return [value length] <= self.maxLength;
  }
  if ([value isKindOfClass:[NSAttributedString class]]) {
    return [value length] <= self.maxLength;
  }
  if ([value isKindOfClass:[NSData class]]) {
    return [value length] <= self.maxLength * 64;
  }
  if ([value isKindOfClass:[NSNumber class]]) {
    double number = [value doubleValue];
    return isfinite(number) && fabs(number) <= self.maxLength * 16;
  }
  if ([value isKindOfClass:[NSValue class]] &&
      strcmp([value objCType], @encode(NSRect)) == 0) {
    NSRect rect = [value rectValue];
    return isfinite(rect.origin.x) && isfinite(rect.origin.y) &&
           isfinite(rect.size.width) && isfinite(rect.size.height) &&
           rect.size.width >= 0 && rect.size.height >= 0;
  }
  return YES;
}

- (id)query:(id)element attribute:(NSString*)attribute parameter:(id)parameter {
  self.calls++;
  id value = nil;
  @try {
    value = [element accessibilityAttributeValue:attribute
                                    forParameter:parameter];
  } @catch (NSException* exception) {
    self.exceptions++;
    HostLog(@"ax_ranges: %@ raised %@", attribute, exception.reason);
    return nil;
  }
  if (![self isSane:value]) {
    self.insane++;
    HostLog(@"ax_ranges: %@ returned %@", attribute, value);
  }
  return value;
}

- (id)attribute:(id)element name:(NSString*)name {
  @try {
    return [element accessibilityAttributeValue:name];
  } @catch (NSException* exception) {
    return nil;
  }
}

- (NSArray*)markersOf:(id)element {
  NSMutableArray* markers = [NSMutableArray array];
  id start = [self attribute:element name:@"AXStartTextMarker"];
  id end = [self attribute:element name:@"AXEndTextMarker"];
  if (start) {
    [markers addObject:start];
  }
  id marker = end;
  for (int i = 0; marker && i < 8; ++i) {
    [markers addObject:marker];
    marker = [self query:element
               attribute:@"AXPreviousTextMarkerForTextMarker"
               parameter:marker];
  }
  marker = start;
  for (int i = 0; marker && i < 4; ++i) {
    marker = [self query:element
               attribute:@"AXNextTextMarkerForTextMarker"
               parameter:marker];
    if (marker) {
      [markers addObject:marker];
    }
  }
  return markers;
}

- (void)probe:(id)webArea
      elements:(NSArray*)elements
       markers:(NSArray*)markers
        ranges:(NSArray*)ranges {
  for (id marker in markers) {
    for (NSString* name in AXRMarkerAttributes()) {
      [self query:webArea attribute:name parameter:marker];
    }
  }
  NSMutableArray* allRanges = [ranges mutableCopy];
  for (NSUInteger i = 0; i + 1 < markers.count; i += 2) {
    id range = [self query:webArea
                 attribute:@"AXTextMarkerRangeForUnorderedTextMarkers"
                 parameter:@[ markers[i], markers[markers.count - 1 - i] ]];
    if (range) {
      [allRanges addObject:range];
    }
  }
  for (id element in elements) {
    id range = [self query:webArea
                 attribute:@"AXTextMarkerRangeForUIElement"
                 parameter:element];
    if (range) {
      [allRanges addObject:range];
    }
  }
  for (id range in allRanges) {
    for (NSString* name in AXRMarkerRangeAttributes()) {
      [self query:webArea attribute:name parameter:range];
    }
  }
  NSArray<NSValue*>* nsRanges = @[
    [NSValue valueWithRange:NSMakeRange(0, 400)],
    [NSValue valueWithRange:NSMakeRange(60, 40)],
    [NSValue valueWithRange:NSMakeRange(120, 1)],
    [NSValue valueWithRange:NSMakeRange(1, 0)],
    [NSValue valueWithRange:NSMakeRange(100000, 5)],
    [NSValue valueWithRange:NSMakeRange(NSNotFound, 1)],
  ];
  NSMutableArray* rangeTargets = [elements mutableCopy];
  [rangeTargets addObject:webArea];
  for (id element in rangeTargets) {
    for (NSValue* range in nsRanges) {
      for (NSString* name in AXRNSRangeAttributes()) {
        [self query:element attribute:name parameter:range];
      }
    }
  }
}

@end

static id AXRFind(id root, BOOL (^match)(id element)) {
  NSMutableArray* queue = [NSMutableArray arrayWithObject:root];
  NSUInteger visited = 0;
  while (queue.count && visited < 4000) {
    id element = queue.firstObject;
    [queue removeObjectAtIndex:0];
    ++visited;
    if (match(element)) {
      return element;
    }
    NSArray* children = nil;
    @try {
      children = [element isKindOfClass:[NSView class]]
                     ? [element accessibilityChildren]
                     : [element accessibilityAttributeValue:
                                    NSAccessibilityChildrenAttribute];
    } @catch (NSException* exception) {
      children = nil;
    }
    if ([children isKindOfClass:[NSArray class]]) {
      [queue addObjectsFromArray:children];
    }
  }
  return nil;
}

static BOOL AXRHasRole(id element, NSString* role) {
  @try {
    return [[element accessibilityAttributeValue:NSAccessibilityRoleAttribute]
        isEqual:role];
  } @catch (NSException* exception) {
    return NO;
  }
}

static id AXRStaticText(id webArea, NSString* prefix) {
  if (!webArea) {
    return nil;
  }
  return AXRFind(webArea, ^BOOL(id element) {
    if (!AXRHasRole(element, NSAccessibilityStaticTextRole)) {
      return NO;
    }
    id value = [element accessibilityAttributeValue:NSAccessibilityValueAttribute];
    return [value isKindOfClass:[NSString class]] && [value hasPrefix:prefix];
  });
}

static NSView* AXRWidgetView(NSView* view) {
  if ([NSStringFromClass(view.class) isEqualToString:@"RenderWidgetHostViewCocoa"]) {
    return view;
  }
  for (NSView* child in view.subviews) {
    NSView* found = AXRWidgetView(child);
    if (found) {
      return found;
    }
  }
  return nil;
}

static id AXRWebArea(ArcWebContents* contents) {
  NSView* widget = AXRWidgetView(contents.nativeView);
  return widget ? AXRFind(widget, ^BOOL(id element) {
    return AXRHasRole(element, @"AXWebArea");
  })
                : nil;
}

HOST_SCENARIO(ax_ranges) {
  ArcWebContents* contents = host.webContents;
  AXRangesProbe* probe = [[AXRangesProbe alloc] init];
  [contents setUIDelegate:(id<ArcWebContentsUIDelegate>)probe];
  [host.application enableAccessibilityForScreenReader];

  NSString* base64 =
      [[kAXRangesPage dataUsingEncoding:NSUTF8StringEncoding]
          base64EncodedStringWithOptions:0];
  NSURL* url = [NSURL
      URLWithString:[@"data:text/html;base64," stringByAppendingString:base64]];
  [contents.navigationController load:url initiatorOrigin:nil];

  __block id webArea = nil;
  __block id textA = nil;
  __block id textB = nil;
  HostWaitUntil(
      20,
      ^BOOL {
        if (![contents.title isEqualToString:@"AXRanges"] || contents.isLoading) {
          return NO;
        }
        webArea = AXRWebArea(contents);
        textA = AXRStaticText(webArea, @"alpha bravo");
        textB = AXRStaticText(webArea, @"\U0001F600 smile");
        return webArea && textA && textB;
      },
      ^(BOOL found) {
        HostExpect(found, @"web area and both static texts are exposed under "
                          @"the contents view (%@ %@ %@, title %@, widget %@)",
                   webArea, textA, textB, contents.title,
                   AXRWidgetView(contents.nativeView));
        if (!found) {
          [contents setUIDelegate:nil];
          done();
          return;
        }
        NSArray* fresh = @[ textA, textB ];
        [probe.staleElements addObjectsFromArray:fresh];
        for (id element in fresh) {
          [probe.staleMarkers addObjectsFromArray:[probe markersOf:element]];
          id range = [probe query:webArea
                        attribute:@"AXTextMarkerRangeForUIElement"
                        parameter:element];
          if (range) {
            [probe.staleRanges addObject:range];
          }
        }
        [probe.staleMarkers addObjectsFromArray:[probe markersOf:webArea]];
        HostExpect(probe.staleMarkers.count >= 10 && probe.staleRanges.count == 2,
                   @"text markers and marker ranges are available before the "
                   @"text changes (%lu markers, %lu ranges)",
                   (unsigned long)probe.staleMarkers.count,
                   (unsigned long)probe.staleRanges.count);
        [probe probe:webArea
            elements:fresh
             markers:probe.staleMarkers
              ranges:probe.staleRanges];
        NSInteger freshInsane = probe.insane;
        HostExpect(freshInsane == 0, @"queries on the unchanged page are sane "
                                     @"(%ld calls)",
                   (long)probe.calls);

        HostEval(contents, @"shorten()", ^(NSString* shortened) {
          [probe probe:webArea
              elements:probe.staleElements
               markers:probe.staleMarkers
                ranges:probe.staleRanges];
          HostWaitUntil(
              5,
              ^BOOL {
                id value = [textA accessibilityAttributeValue:
                                      NSAccessibilityValueAttribute];
                id current = AXRStaticText(AXRWebArea(contents), @"al");
                return [value isEqual:@"al"] ||
                       [[current accessibilityAttributeValue:
                                     NSAccessibilityValueAttribute]
                           isEqual:@"al"];
              },
              ^(BOOL updated) {
                HostExpect([shortened isEqual:@"short"] && updated,
                           @"the static text shortens in the native tree");
                [probe probe:webArea
                    elements:probe.staleElements
                     markers:probe.staleMarkers
                      ranges:probe.staleRanges];
                HostExpect(probe.insane == 0 && probe.processGone == 0,
                           @"stale markers, ranges and NSRanges past the end "
                           @"give nil or sane values after the text shrank "
                           @"(%ld calls, %ld exceptions)",
                           (long)probe.calls, (long)probe.exceptions);

                HostEval(contents, @"toggle(true)", ^(NSString* toggled) {
                  NSDate* until = [NSDate dateWithTimeIntervalSinceNow:4];
                  __block NSInteger rounds = 0;
                  HostWaitUntil(
                      6,
                      ^BOOL {
                        id area = AXRWebArea(contents) ?: webArea;
                        NSMutableArray* elements =
                            [probe.staleElements mutableCopy];
                        NSMutableArray* markers =
                            [probe.staleMarkers mutableCopy];
                        for (NSString* prefix in @[ @"al", @"\U0001F600" ]) {
                          id element = AXRStaticText(area, prefix);
                          if (element) {
                            [elements addObject:element];
                            [markers addObjectsFromArray:[probe markersOf:element]];
                          }
                        }
                        [probe probe:area
                            elements:elements
                             markers:markers
                              ranges:probe.staleRanges];
                        ++rounds;
                        return [until timeIntervalSinceNow] <= 0;
                      },
                      ^(BOOL finished) {
                        HostEval(contents, @"toggle(false)", ^(NSString* off) {
                          HostEval(contents, @"document.title", ^(NSString* title) {
                            HostExpect([toggled isEqual:@"toggled"] && rounds >= 10,
                                       @"queries run while the text keeps "
                                       @"changing (%ld rounds)",
                                       (long)rounds);
                            HostExpect(probe.insane == 0,
                                       @"every query while the text changes "
                                       @"gives nil or a sane value (%ld calls, "
                                       @"%ld exceptions)",
                                       (long)probe.calls, (long)probe.exceptions);
                            HostExpect([title isEqual:@"AXRanges"] &&
                                           probe.processGone == 0,
                                       @"the renderer survives the stale "
                                       @"accessibility queries (%@, gone %ld)",
                                       title, (long)probe.processGone);
                            [contents setUIDelegate:nil];
                            done();
                          });
                        });
                      });
                });
              });
        });
      });
}
