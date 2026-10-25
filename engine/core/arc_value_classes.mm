#import "arc/api/ArcCore.h"

#include <array>

#include "base/compiler_specific.h"

@implementation ArcColor

@synthesize r = _r;
@synthesize g = _g;
@synthesize b = _b;
@synthesize a = _a;

- (id)initWithR:(unsigned char)r
              g:(unsigned char)g
              b:(unsigned char)b
              a:(unsigned char)a {
  if ((self = [super init])) {
    _r = r;
    _g = g;
    _b = b;
    _a = a;
  }
  return self;
}

- (BOOL)isEqual:(id)other {
  if (![other isKindOfClass:[ArcColor class]]) {
    return NO;
  }
  ArcColor* color = other;
  return color.r == _r && color.g == _g && color.b == _b && color.a == _a;
}

- (NSUInteger)hash {
  return (NSUInteger)_r << 24 | (NSUInteger)_g << 16 | (NSUInteger)_b << 8 |
         _a;
}

#include "arc/gen/stubs/ArcColor.inc"

@end

@implementation ArcColor4f

@synthesize r = _r;
@synthesize g = _g;
@synthesize b = _b;
@synthesize a = _a;

- (id)initWithR:(float)r g:(float)g b:(float)b a:(float)a {
  if ((self = [super init])) {
    _r = r;
    _g = g;
    _b = b;
    _a = a;
  }
  return self;
}

- (BOOL)isEqual:(id)other {
  if (![other isKindOfClass:[ArcColor4f class]]) {
    return NO;
  }
  ArcColor4f* color = other;
  return color.r == _r && color.g == _g && color.b == _b && color.a == _a;
}

- (NSUInteger)hash {
  return [@[ @(_r), @(_g), @(_b), @(_a) ] hash];
}

#include "arc/gen/stubs/ArcColor4f.inc"

@end

@implementation ArcHSLAMatrix {
  std::array<float, 20> _m;
}

- (id)initWithMatrix:(float*)matrix {
  if ((self = [super init])) {
    for (size_t i = 0; i < _m.size(); ++i) {
      _m[i] = matrix ? UNSAFE_BUFFERS(matrix[i]) : (i % 6 == 0 ? 1 : 0);
    }
  }
  return self;
}

- (float)m0 { return _m[0]; }
- (float)m1 { return _m[1]; }
- (float)m2 { return _m[2]; }
- (float)m3 { return _m[3]; }
- (float)m4 { return _m[4]; }
- (float)m5 { return _m[5]; }
- (float)m6 { return _m[6]; }
- (float)m7 { return _m[7]; }
- (float)m8 { return _m[8]; }
- (float)m9 { return _m[9]; }
- (float)m10 { return _m[10]; }
- (float)m11 { return _m[11]; }
- (float)m12 { return _m[12]; }
- (float)m13 { return _m[13]; }
- (float)m14 { return _m[14]; }
- (float)m15 { return _m[15]; }
- (float)m16 { return _m[16]; }
- (float)m17 { return _m[17]; }
- (float)m18 { return _m[18]; }
- (float)m19 { return _m[19]; }

#include "arc/gen/stubs/ArcHSLAMatrix.inc"

@end
