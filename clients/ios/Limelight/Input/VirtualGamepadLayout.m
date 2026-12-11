//
//  VirtualGamepadLayout.m
//  Moonlight
//

#import "VirtualGamepadLayout.h"
#import <math.h>

NSString *const kVirtualGamepadLayoutUserDefaultsKey = @"SideLantern.VirtualGamepadLayout.v1";
NSNotificationName const VirtualGamepadLayoutDidChangeNotification = @"SideLantern.VirtualGamepadLayoutDidChangeNotification";

const NSInteger kVirtualGamepadLayoutSchemaVersion = 1;
const CGFloat kVirtualGamepadMinScale = 0.6;
const CGFloat kVirtualGamepadMaxScale = 1.8;
const CGFloat kVirtualGamepadDefaultScale = 1.0;
const CGFloat kVirtualGamepadMinOpacity = 0.15;
const CGFloat kVirtualGamepadMaxOpacity = 1.0;
const CGFloat kVirtualGamepadDefaultOpacity = 0.85;

NSString *const kVirtualGamepadElementDpad = @"dpad";
NSString *const kVirtualGamepadElementA = @"a";
NSString *const kVirtualGamepadElementB = @"b";
NSString *const kVirtualGamepadElementX = @"x";
NSString *const kVirtualGamepadElementY = @"y";
NSString *const kVirtualGamepadElementLS = @"ls";
NSString *const kVirtualGamepadElementRS = @"rs";
NSString *const kVirtualGamepadElementL1 = @"l1";
NSString *const kVirtualGamepadElementR1 = @"r1";
NSString *const kVirtualGamepadElementL2 = @"l2";
NSString *const kVirtualGamepadElementR2 = @"r2";
NSString *const kVirtualGamepadElementL3 = @"l3";
NSString *const kVirtualGamepadElementR3 = @"r3";
NSString *const kVirtualGamepadElementStart = @"start";
NSString *const kVirtualGamepadElementSelect = @"select";
NSString *const kVirtualGamepadElementGuide = @"guide";

static const CGFloat kVirtualGamepadMaxBaseUnit = 460.0;

static CGFloat ClampFinite(CGFloat value, CGFloat minValue, CGFloat maxValue, CGFloat fallback) {
    if (!isfinite((double)value)) {
        return fallback;
    }
    if (value < minValue) return minValue;
    if (value > maxValue) return maxValue;
    return value;
}

static CGFloat ParseFiniteFloat(id _Nullable raw, CGFloat minValue, CGFloat maxValue, CGFloat fallback) {
    if (![raw isKindOfClass:NSNumber.class]) {
        return fallback;
    }
    // Reject booleans parsed from JSON (CFBoolean is bridged to NSNumber)
    if (CFGetTypeID((__bridge CFTypeRef)raw) == CFBooleanGetTypeID()) {
        return fallback;
    }
    return ClampFinite([(NSNumber *)raw doubleValue], minValue, maxValue, fallback);
}

static BOOL ParseBool(id _Nullable raw, BOOL fallback) {
    if (![raw isKindOfClass:NSNumber.class]) {
        return fallback;
    }
    return [(NSNumber *)raw boolValue];
}

static VirtualGamepadElementLayout *MakeElem(CGFloat cx, CGFloat cy, CGFloat scale, BOOL visible) {
    return [[VirtualGamepadElementLayout alloc] initWithCX:cx cy:cy scale:scale opacity:nil visible:visible];
}

#pragma mark - VirtualGamepadElementLayout

@implementation VirtualGamepadElementLayout

- (instancetype)initWithCX:(CGFloat)cx
                        cy:(CGFloat)cy
                     scale:(CGFloat)scale
                   opacity:(nullable NSNumber *)opacity
                   visible:(BOOL)visible {
    self = [super init];
    if (self) {
        _cx = ClampFinite(cx, 0.0, 1.0, 0.5);
        _cy = ClampFinite(cy, 0.0, 1.0, 0.5);
        _scale = ClampFinite(scale, kVirtualGamepadMinScale, kVirtualGamepadMaxScale, kVirtualGamepadDefaultScale);
        self.opacity = opacity;
        _visible = visible;
    }
    return self;
}

- (void)setCx:(CGFloat)cx {
    _cx = ClampFinite(cx, 0.0, 1.0, 0.5);
}

- (void)setCy:(CGFloat)cy {
    _cy = ClampFinite(cy, 0.0, 1.0, 0.5);
}

- (void)setScale:(CGFloat)scale {
    _scale = ClampFinite(scale, kVirtualGamepadMinScale, kVirtualGamepadMaxScale, kVirtualGamepadDefaultScale);
}

- (void)setOpacity:(nullable NSNumber *)opacity {
    if (opacity == nil || (id)opacity == [NSNull null] || ![opacity isKindOfClass:NSNumber.class]) {
        _opacity = nil;
        return;
    }
    if (CFGetTypeID((__bridge CFTypeRef)opacity) == CFBooleanGetTypeID()) {
        _opacity = nil;
        return;
    }
    CGFloat val = [opacity doubleValue];
    if (!isfinite((double)val)) {
        _opacity = nil;
        return;
    }
    _opacity = @(ClampFinite(val, kVirtualGamepadMinOpacity, kVirtualGamepadMaxOpacity, kVirtualGamepadDefaultOpacity));
}

- (CGFloat)effectiveOpacityWithGlobalOpacity:(CGFloat)globalOpacity {
    CGFloat clampedGlobal = ClampFinite(globalOpacity, kVirtualGamepadMinOpacity, kVirtualGamepadMaxOpacity, kVirtualGamepadDefaultOpacity);
    if (_opacity != nil) {
        return ClampFinite(_opacity.doubleValue, kVirtualGamepadMinOpacity, kVirtualGamepadMaxOpacity, clampedGlobal);
    }
    return clampedGlobal;
}

- (id)copyWithZone:(nullable NSZone *)zone {
    return [[VirtualGamepadElementLayout allocWithZone:zone] initWithCX:_cx
                                                                     cy:_cy
                                                                  scale:_scale
                                                                opacity:_opacity
                                                                visible:_visible];
}

static long Quantize4(CGFloat v) {
    return llround((double)v * 10000.0);
}

static long Quantize3(CGFloat v) {
    return llround((double)v * 1000.0);
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:VirtualGamepadElementLayout.class]) return NO;
    VirtualGamepadElementLayout *other = (VirtualGamepadElementLayout *)object;
    BOOL opacityMatch = (_opacity == nil && other->_opacity == nil) ||
        (_opacity != nil && other->_opacity != nil && Quantize3(_opacity.doubleValue) == Quantize3(other->_opacity.doubleValue));
    return Quantize4(_cx) == Quantize4(other->_cx) &&
        Quantize4(_cy) == Quantize4(other->_cy) &&
        Quantize3(_scale) == Quantize3(other->_scale) &&
        _visible == other->_visible &&
        opacityMatch;
}

- (NSUInteger)hash {
    NSUInteger h = (NSUInteger)Quantize4(_cx);
    h = h * 31u + (NSUInteger)Quantize4(_cy);
    h = h * 31u + (NSUInteger)Quantize3(_scale);
    h = h * 31u + (_visible ? 1231u : 1237u);
    h = h * 31u + (_opacity != nil ? (NSUInteger)(Quantize3(_opacity.doubleValue) + 1) : 0u);
    return h;
}

- (NSDictionary<NSString *, id> *)toJSONDictionary {
    NSMutableDictionary<NSString *, id> *dict = [NSMutableDictionary dictionaryWithCapacity:5];
    dict[@"cx"] = @(round(_cx * 10000.0) / 10000.0);
    dict[@"cy"] = @(round(_cy * 10000.0) / 10000.0);
    dict[@"scale"] = @(round(_scale * 1000.0) / 1000.0);
    dict[@"visible"] = @(_visible);
    if (_opacity != nil) {
        dict[@"opacity"] = @(round(_opacity.doubleValue * 1000.0) / 1000.0);
    } else {
        dict[@"opacity"] = [NSNull null];
    }
    return [dict copy];
}

+ (instancetype)fromJSONDictionary:(nullable NSDictionary *)dict
                          fallback:(VirtualGamepadElementLayout *)fallback {
    if (![dict isKindOfClass:NSDictionary.class]) {
        return [fallback copy];
    }
    CGFloat cx = ParseFiniteFloat(dict[@"cx"], 0.0, 1.0, fallback.cx);
    CGFloat cy = ParseFiniteFloat(dict[@"cy"], 0.0, 1.0, fallback.cy);
    CGFloat scale = ParseFiniteFloat(dict[@"scale"], kVirtualGamepadMinScale, kVirtualGamepadMaxScale, fallback.scale);
    BOOL visible = ParseBool(dict[@"visible"], fallback.visible);
    NSNumber *opacity = nil;
    id rawOpacity = dict[@"opacity"];
    if (rawOpacity != nil && rawOpacity != [NSNull null]) {
        if ([rawOpacity isKindOfClass:NSNumber.class] &&
            CFGetTypeID((__bridge CFTypeRef)rawOpacity) != CFBooleanGetTypeID()) {
            double val = [(NSNumber *)rawOpacity doubleValue];
            if (isfinite(val)) {
                opacity = @(ClampFinite(val, kVirtualGamepadMinOpacity, kVirtualGamepadMaxOpacity, kVirtualGamepadDefaultOpacity));
            }
        }
    }
    return [[VirtualGamepadElementLayout alloc] initWithCX:cx cy:cy scale:scale opacity:opacity visible:visible];
}

@end

#pragma mark - VirtualGamepadProfile

@implementation VirtualGamepadProfile

- (instancetype)initWithGlobalOpacity:(CGFloat)globalOpacity
                     presetIdentifier:(NSString *)presetIdentifier
                             elements:(NSDictionary<NSString *, VirtualGamepadElementLayout *> *)elements {
    self = [super init];
    if (self) {
        _globalOpacity = ClampFinite(globalOpacity, kVirtualGamepadMinOpacity, kVirtualGamepadMaxOpacity, kVirtualGamepadDefaultOpacity);
        _presetIdentifier = presetIdentifier.length > 0 ? [presetIdentifier copy] : @"default";
        _elements = [NSMutableDictionary dictionaryWithCapacity:elements.count];
        for (NSString *key in elements) {
            VirtualGamepadElementLayout *elem = elements[key];
            if ([elem isKindOfClass:VirtualGamepadElementLayout.class]) {
                _elements[key] = [elem copy];
            }
        }
    }
    return self;
}

- (void)setGlobalOpacity:(CGFloat)globalOpacity {
    _globalOpacity = ClampFinite(globalOpacity, kVirtualGamepadMinOpacity, kVirtualGamepadMaxOpacity, kVirtualGamepadDefaultOpacity);
}

- (nullable VirtualGamepadElementLayout *)elementForKey:(NSString *)key {
    if (key.length == 0) return nil;
    return _elements[key];
}

- (void)setElement:(VirtualGamepadElementLayout *)element forKey:(NSString *)key {
    if (key.length == 0 || element == nil) return;
    _elements[key] = [element copy];
}

- (id)copyWithZone:(nullable NSZone *)zone {
    return [[VirtualGamepadProfile allocWithZone:zone] initWithGlobalOpacity:_globalOpacity
                                                            presetIdentifier:_presetIdentifier
                                                                    elements:_elements];
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:VirtualGamepadProfile.class]) return NO;
    VirtualGamepadProfile *other = (VirtualGamepadProfile *)object;
    return Quantize3(_globalOpacity) == Quantize3(other->_globalOpacity) &&
        [_presetIdentifier isEqualToString:other->_presetIdentifier] &&
        [_elements isEqualToDictionary:other->_elements];
}

- (NSUInteger)hash {
    NSUInteger h = (NSUInteger)Quantize3(_globalOpacity);
    h = h * 31u + _presetIdentifier.hash;
    NSUInteger elementsHash = _elements.count;
    for (NSString *key in _elements) {
        elementsHash ^= (key.hash * 31u + _elements[key].hash);
    }
    h = h * 31u + elementsHash;
    return h;
}

- (NSDictionary<NSString *, id> *)toJSONDictionary {
    NSMutableDictionary<NSString *, id> *elementsJSON = [NSMutableDictionary dictionaryWithCapacity:_elements.count];
    for (NSString *key in [VirtualGamepadLayout allElementKeys]) {
        VirtualGamepadElementLayout *elem = _elements[key];
        if (elem != nil) {
            elementsJSON[key] = [elem toJSONDictionary];
        }
    }
    return @{
        @"globalOpacity": @(round(_globalOpacity * 1000.0) / 1000.0),
        @"preset": _presetIdentifier ?: @"custom",
        @"elements": elementsJSON,
    };
}

+ (instancetype)fromJSONDictionary:(nullable NSDictionary *)dict
                          fallback:(VirtualGamepadProfile *)fallback {
    if (![dict isKindOfClass:NSDictionary.class]) {
        return [fallback copy];
    }
    CGFloat globalOpacity = ParseFiniteFloat(dict[@"globalOpacity"],
                                             kVirtualGamepadMinOpacity,
                                             kVirtualGamepadMaxOpacity,
                                             fallback.globalOpacity);
    NSString *presetId = [dict[@"preset"] isKindOfClass:NSString.class] && ((NSString *)dict[@"preset"]).length > 0
        ? dict[@"preset"]
        : fallback.presetIdentifier;

    NSDictionary *rawElements = [dict[@"elements"] isKindOfClass:NSDictionary.class] ? dict[@"elements"] : nil;
    NSMutableDictionary<NSString *, VirtualGamepadElementLayout *> *parsed = [NSMutableDictionary dictionary];
    for (NSString *key in [VirtualGamepadLayout allElementKeys]) {
        VirtualGamepadElementLayout *fallbackElem = fallback.elements[key] ?: MakeElem(0.5, 0.5, 1.0, NO);
        NSDictionary *rawElem = [rawElements[key] isKindOfClass:NSDictionary.class] ? rawElements[key] : nil;
        parsed[key] = [VirtualGamepadElementLayout fromJSONDictionary:rawElem fallback:fallbackElem];
    }
    return [[VirtualGamepadProfile alloc] initWithGlobalOpacity:globalOpacity
                                               presetIdentifier:presetId
                                                       elements:parsed];
}

@end

#pragma mark - VirtualGamepadLayout

@implementation VirtualGamepadLayout

+ (NSArray<NSString *> *)allElementKeys {
    static NSArray<NSString *> *keys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @[
            kVirtualGamepadElementDpad,
            kVirtualGamepadElementA,
            kVirtualGamepadElementB,
            kVirtualGamepadElementX,
            kVirtualGamepadElementY,
            kVirtualGamepadElementLS,
            kVirtualGamepadElementRS,
            kVirtualGamepadElementL1,
            kVirtualGamepadElementR1,
            kVirtualGamepadElementL2,
            kVirtualGamepadElementR2,
            kVirtualGamepadElementL3,
            kVirtualGamepadElementR3,
            kVirtualGamepadElementStart,
            kVirtualGamepadElementSelect,
            kVirtualGamepadElementGuide,
        ];
    });
    return keys;
}

+ (NSArray<NSString *> *)abxyElementKeys {
    static NSArray<NSString *> *keys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @[
            kVirtualGamepadElementA,
            kVirtualGamepadElementB,
            kVirtualGamepadElementX,
            kVirtualGamepadElementY,
        ];
    });
    return keys;
}

+ (NSString *)presetIdentifierForPreset:(VirtualGamepadPreset)preset {
    switch (preset) {
        case VirtualGamepadPresetDefault:   return @"default";
        case VirtualGamepadPresetCompact:   return @"compact";
        case VirtualGamepadPresetFPSAction: return @"fps_action";
        case VirtualGamepadPresetMinimal:   return @"minimal";
    }
    return @"default";
}

+ (VirtualGamepadOrientation)orientationForSize:(CGSize)size {
    if (size.width <= 0.0 || size.height <= 0.0) {
        return VirtualGamepadOrientationLandscape;
    }
    return (size.width >= size.height) ? VirtualGamepadOrientationLandscape : VirtualGamepadOrientationPortrait;
}

+ (VirtualGamepadProfile *)landscapePreset:(VirtualGamepadPreset)preset {
    switch (preset) {
        case VirtualGamepadPresetDefault: {
            return [[VirtualGamepadProfile alloc] initWithGlobalOpacity:kVirtualGamepadDefaultOpacity
                                                       presetIdentifier:@"default"
                                                               elements:@{
                kVirtualGamepadElementDpad:   MakeElem(0.13, 0.58, 1.0, YES),
                kVirtualGamepadElementA:      MakeElem(0.87, 0.70, 1.0, YES),
                kVirtualGamepadElementB:      MakeElem(0.94, 0.58, 1.0, YES),
                kVirtualGamepadElementX:      MakeElem(0.80, 0.58, 1.0, YES),
                kVirtualGamepadElementY:      MakeElem(0.87, 0.46, 1.0, YES),
                kVirtualGamepadElementLS:     MakeElem(0.30, 0.76, 1.0, YES),
                kVirtualGamepadElementRS:     MakeElem(0.70, 0.76, 1.0, YES),
                kVirtualGamepadElementL1:     MakeElem(0.10, 0.29, 1.0, YES),
                kVirtualGamepadElementR1:     MakeElem(0.90, 0.29, 1.0, YES),
                kVirtualGamepadElementL2:     MakeElem(0.10, 0.12, 1.0, YES),
                kVirtualGamepadElementR2:     MakeElem(0.90, 0.12, 1.0, YES),
                kVirtualGamepadElementL3:     MakeElem(0.24, 0.38, 1.0, NO),
                kVirtualGamepadElementR3:     MakeElem(0.76, 0.38, 1.0, NO),
                kVirtualGamepadElementSelect: MakeElem(0.42, 0.92, 1.0, YES),
                kVirtualGamepadElementStart:  MakeElem(0.58, 0.92, 1.0, YES),
                kVirtualGamepadElementGuide:  MakeElem(0.50, 0.76, 1.0, NO),
            }];
        }
        case VirtualGamepadPresetCompact: {
            return [[VirtualGamepadProfile alloc] initWithGlobalOpacity:0.72
                                                       presetIdentifier:@"compact"
                                                               elements:@{
                kVirtualGamepadElementDpad:   MakeElem(0.11, 0.65, 0.84, YES),
                kVirtualGamepadElementA:      MakeElem(0.89, 0.76, 0.84, YES),
                kVirtualGamepadElementB:      MakeElem(0.95, 0.65, 0.84, YES),
                kVirtualGamepadElementX:      MakeElem(0.83, 0.65, 0.84, YES),
                kVirtualGamepadElementY:      MakeElem(0.89, 0.54, 0.84, YES),
                kVirtualGamepadElementLS:     MakeElem(0.27, 0.81, 0.84, YES),
                kVirtualGamepadElementRS:     MakeElem(0.73, 0.81, 0.84, YES),
                kVirtualGamepadElementL1:     MakeElem(0.08, 0.38, 0.84, YES),
                kVirtualGamepadElementR1:     MakeElem(0.92, 0.38, 0.84, YES),
                kVirtualGamepadElementL2:     MakeElem(0.08, 0.21, 0.84, YES),
                kVirtualGamepadElementR2:     MakeElem(0.92, 0.21, 0.84, YES),
                kVirtualGamepadElementL3:     MakeElem(0.24, 0.50, 0.84, NO),
                kVirtualGamepadElementR3:     MakeElem(0.76, 0.50, 0.84, NO),
                kVirtualGamepadElementSelect: MakeElem(0.43, 0.93, 0.85, YES),
                kVirtualGamepadElementStart:  MakeElem(0.57, 0.93, 0.85, YES),
                kVirtualGamepadElementGuide:  MakeElem(0.50, 0.80, 0.84, NO),
            }];
        }
        case VirtualGamepadPresetFPSAction: {
            return [[VirtualGamepadProfile alloc] initWithGlobalOpacity:0.80
                                                       presetIdentifier:@"fps_action"
                                                               elements:@{
                kVirtualGamepadElementDpad:   MakeElem(0.11, 0.48, 0.86, YES),
                kVirtualGamepadElementA:      MakeElem(0.89, 0.62, 0.95, YES),
                kVirtualGamepadElementB:      MakeElem(0.955, 0.50, 0.95, YES),
                kVirtualGamepadElementX:      MakeElem(0.825, 0.50, 0.95, YES),
                kVirtualGamepadElementY:      MakeElem(0.89, 0.38, 0.95, YES),
                kVirtualGamepadElementLS:     MakeElem(0.23, 0.78, 1.15, YES),
                kVirtualGamepadElementRS:     MakeElem(0.77, 0.78, 1.18, YES),
                kVirtualGamepadElementL1:     MakeElem(0.22, 0.16, 1.08, YES),
                kVirtualGamepadElementR1:     MakeElem(0.78, 0.16, 1.08, YES),
                kVirtualGamepadElementL2:     MakeElem(0.09, 0.17, 1.12, YES),
                kVirtualGamepadElementR2:     MakeElem(0.91, 0.17, 1.12, YES),
                kVirtualGamepadElementL3:     MakeElem(0.38, 0.77, 0.92, YES),
                kVirtualGamepadElementR3:     MakeElem(0.62, 0.77, 0.92, YES),
                kVirtualGamepadElementSelect: MakeElem(0.43, 0.93, 0.88, YES),
                kVirtualGamepadElementStart:  MakeElem(0.57, 0.93, 0.88, YES),
                kVirtualGamepadElementGuide:  MakeElem(0.50, 0.77, 0.85, NO),
            }];
        }
        case VirtualGamepadPresetMinimal: {
            return [[VirtualGamepadProfile alloc] initWithGlobalOpacity:0.75
                                                       presetIdentifier:@"minimal"
                                                               elements:@{
                kVirtualGamepadElementDpad:   MakeElem(0.13, 0.58, 1.0, NO),
                kVirtualGamepadElementA:      MakeElem(0.87, 0.70, 1.0, NO),
                kVirtualGamepadElementB:      MakeElem(0.94, 0.58, 1.0, NO),
                kVirtualGamepadElementX:      MakeElem(0.80, 0.58, 1.0, NO),
                kVirtualGamepadElementY:      MakeElem(0.87, 0.46, 1.0, NO),
                kVirtualGamepadElementLS:     MakeElem(0.30, 0.76, 1.0, NO),
                kVirtualGamepadElementRS:     MakeElem(0.70, 0.76, 1.0, NO),
                kVirtualGamepadElementL1:     MakeElem(0.10, 0.29, 1.0, NO),
                kVirtualGamepadElementR1:     MakeElem(0.90, 0.29, 1.0, NO),
                kVirtualGamepadElementL2:     MakeElem(0.10, 0.12, 1.0, NO),
                kVirtualGamepadElementR2:     MakeElem(0.90, 0.12, 1.0, NO),
                kVirtualGamepadElementL3:     MakeElem(0.20, 0.86, 1.05, YES),
                kVirtualGamepadElementR3:     MakeElem(0.80, 0.86, 1.05, YES),
                kVirtualGamepadElementSelect: MakeElem(0.37, 0.90, 1.0, YES),
                kVirtualGamepadElementStart:  MakeElem(0.63, 0.90, 1.0, YES),
                kVirtualGamepadElementGuide:  MakeElem(0.50, 0.90, 0.95, YES),
            }];
        }
    }
    return [self landscapePreset:VirtualGamepadPresetDefault];
}

+ (VirtualGamepadProfile *)portraitPreset:(VirtualGamepadPreset)preset {
    switch (preset) {
        case VirtualGamepadPresetDefault: {
            return [[VirtualGamepadProfile alloc] initWithGlobalOpacity:kVirtualGamepadDefaultOpacity
                                                       presetIdentifier:@"default"
                                                               elements:@{
                kVirtualGamepadElementDpad:   MakeElem(0.20, 0.75, 0.92, YES),
                kVirtualGamepadElementA:      MakeElem(0.80, 0.82, 0.92, YES),
                kVirtualGamepadElementB:      MakeElem(0.925, 0.75, 0.92, YES),
                kVirtualGamepadElementX:      MakeElem(0.675, 0.75, 0.92, YES),
                kVirtualGamepadElementY:      MakeElem(0.80, 0.68, 0.92, YES),
                kVirtualGamepadElementLS:     MakeElem(0.30, 0.92, 0.90, YES),
                kVirtualGamepadElementRS:     MakeElem(0.70, 0.92, 0.90, YES),
                kVirtualGamepadElementL1:     MakeElem(0.12, 0.60, 0.92, YES),
                kVirtualGamepadElementR1:     MakeElem(0.88, 0.60, 0.92, YES),
                kVirtualGamepadElementL2:     MakeElem(0.12, 0.51, 0.92, YES),
                kVirtualGamepadElementR2:     MakeElem(0.88, 0.51, 0.92, YES),
                kVirtualGamepadElementL3:     MakeElem(0.09, 0.92, 0.85, NO),
                kVirtualGamepadElementR3:     MakeElem(0.91, 0.92, 0.85, NO),
                kVirtualGamepadElementSelect: MakeElem(0.37, 0.53, 0.90, YES),
                kVirtualGamepadElementStart:  MakeElem(0.63, 0.53, 0.90, YES),
                kVirtualGamepadElementGuide:  MakeElem(0.50, 0.61, 0.85, NO),
            }];
        }
        case VirtualGamepadPresetCompact: {
            return [[VirtualGamepadProfile alloc] initWithGlobalOpacity:0.72
                                                       presetIdentifier:@"compact"
                                                               elements:@{
                kVirtualGamepadElementDpad:   MakeElem(0.18, 0.78, 0.82, YES),
                kVirtualGamepadElementA:      MakeElem(0.82, 0.84, 0.82, YES),
                kVirtualGamepadElementB:      MakeElem(0.93, 0.78, 0.82, YES),
                kVirtualGamepadElementX:      MakeElem(0.71, 0.78, 0.82, YES),
                kVirtualGamepadElementY:      MakeElem(0.82, 0.72, 0.82, YES),
                kVirtualGamepadElementLS:     MakeElem(0.31, 0.93, 0.82, YES),
                kVirtualGamepadElementRS:     MakeElem(0.69, 0.93, 0.82, YES),
                kVirtualGamepadElementL1:     MakeElem(0.11, 0.64, 0.82, YES),
                kVirtualGamepadElementR1:     MakeElem(0.89, 0.64, 0.82, YES),
                kVirtualGamepadElementL2:     MakeElem(0.11, 0.55, 0.82, YES),
                kVirtualGamepadElementR2:     MakeElem(0.89, 0.55, 0.82, YES),
                kVirtualGamepadElementL3:     MakeElem(0.09, 0.93, 0.80, NO),
                kVirtualGamepadElementR3:     MakeElem(0.91, 0.93, 0.80, NO),
                kVirtualGamepadElementSelect: MakeElem(0.37, 0.57, 0.82, YES),
                kVirtualGamepadElementStart:  MakeElem(0.63, 0.57, 0.82, YES),
                kVirtualGamepadElementGuide:  MakeElem(0.50, 0.64, 0.80, NO),
            }];
        }
        case VirtualGamepadPresetFPSAction: {
            return [[VirtualGamepadProfile alloc] initWithGlobalOpacity:0.80
                                                       presetIdentifier:@"fps_action"
                                                               elements:@{
                kVirtualGamepadElementDpad:   MakeElem(0.16, 0.71, 0.82, YES),
                kVirtualGamepadElementA:      MakeElem(0.82, 0.77, 0.84, YES),
                kVirtualGamepadElementB:      MakeElem(0.935, 0.71, 0.84, YES),
                kVirtualGamepadElementX:      MakeElem(0.705, 0.71, 0.84, YES),
                kVirtualGamepadElementY:      MakeElem(0.82, 0.65, 0.84, YES),
                kVirtualGamepadElementLS:     MakeElem(0.24, 0.90, 1.08, YES),
                kVirtualGamepadElementRS:     MakeElem(0.76, 0.90, 1.10, YES),
                kVirtualGamepadElementL1:     MakeElem(0.27, 0.54, 1.00, YES),
                kVirtualGamepadElementR1:     MakeElem(0.73, 0.54, 1.00, YES),
                kVirtualGamepadElementL2:     MakeElem(0.11, 0.54, 1.05, YES),
                kVirtualGamepadElementR2:     MakeElem(0.89, 0.54, 1.05, YES),
                kVirtualGamepadElementL3:     MakeElem(0.43, 0.79, 0.82, YES),
                kVirtualGamepadElementR3:     MakeElem(0.57, 0.79, 0.82, YES),
                kVirtualGamepadElementSelect: MakeElem(0.39, 0.62, 0.82, YES),
                kVirtualGamepadElementStart:  MakeElem(0.61, 0.62, 0.82, YES),
                kVirtualGamepadElementGuide:  MakeElem(0.50, 0.70, 0.80, NO),
            }];
        }
        case VirtualGamepadPresetMinimal: {
            return [[VirtualGamepadProfile alloc] initWithGlobalOpacity:0.75
                                                       presetIdentifier:@"minimal"
                                                               elements:@{
                kVirtualGamepadElementDpad:   MakeElem(0.20, 0.75, 0.92, NO),
                kVirtualGamepadElementA:      MakeElem(0.80, 0.82, 0.92, NO),
                kVirtualGamepadElementB:      MakeElem(0.925, 0.75, 0.92, NO),
                kVirtualGamepadElementX:      MakeElem(0.675, 0.75, 0.92, NO),
                kVirtualGamepadElementY:      MakeElem(0.80, 0.68, 0.92, NO),
                kVirtualGamepadElementLS:     MakeElem(0.30, 0.92, 0.90, NO),
                kVirtualGamepadElementRS:     MakeElem(0.70, 0.92, 0.90, NO),
                kVirtualGamepadElementL1:     MakeElem(0.12, 0.60, 0.92, NO),
                kVirtualGamepadElementR1:     MakeElem(0.88, 0.60, 0.92, NO),
                kVirtualGamepadElementL2:     MakeElem(0.12, 0.51, 0.92, NO),
                kVirtualGamepadElementR2:     MakeElem(0.88, 0.51, 0.92, NO),
                kVirtualGamepadElementL3:     MakeElem(0.20, 0.85, 0.95, YES),
                kVirtualGamepadElementR3:     MakeElem(0.80, 0.85, 0.95, YES),
                kVirtualGamepadElementSelect: MakeElem(0.31, 0.95, 0.92, YES),
                kVirtualGamepadElementStart:  MakeElem(0.69, 0.95, 0.92, YES),
                kVirtualGamepadElementGuide:  MakeElem(0.50, 0.92, 0.90, YES),
            }];
        }
    }
    return [self portraitPreset:VirtualGamepadPresetDefault];
}

+ (VirtualGamepadProfile *)presetProfile:(VirtualGamepadPreset)preset
                          forOrientation:(VirtualGamepadOrientation)orientation {
    if (orientation == VirtualGamepadOrientationPortrait) {
        return [self portraitPreset:preset];
    }
    return [self landscapePreset:preset];
}

+ (instancetype)defaultLayout {
    VirtualGamepadLayout *layout = [[VirtualGamepadLayout alloc] init];
    return layout;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _version = kVirtualGamepadLayoutSchemaVersion;
        _landscapeProfile = [VirtualGamepadLayout presetProfile:VirtualGamepadPresetDefault
                                                 forOrientation:VirtualGamepadOrientationLandscape];
        _portraitProfile = [VirtualGamepadLayout presetProfile:VirtualGamepadPresetDefault
                                                forOrientation:VirtualGamepadOrientationPortrait];
    }
    return self;
}

- (VirtualGamepadProfile *)profileForOrientation:(VirtualGamepadOrientation)orientation {
    return (orientation == VirtualGamepadOrientationPortrait) ? _portraitProfile : _landscapeProfile;
}

- (void)setProfile:(VirtualGamepadProfile *)profile forOrientation:(VirtualGamepadOrientation)orientation {
    if (profile == nil) return;
    if (orientation == VirtualGamepadOrientationPortrait) {
        _portraitProfile = [profile copy];
    } else {
        _landscapeProfile = [profile copy];
    }
}

- (void)applyPreset:(VirtualGamepadPreset)preset forOrientation:(VirtualGamepadOrientation)orientation {
    VirtualGamepadProfile *profile = [VirtualGamepadLayout presetProfile:preset forOrientation:orientation];
    [self setProfile:profile forOrientation:orientation];
}

- (void)resetProfileForOrientation:(VirtualGamepadOrientation)orientation {
    [self applyPreset:VirtualGamepadPresetDefault forOrientation:orientation];
}

- (id)copyWithZone:(nullable NSZone *)zone {
    VirtualGamepadLayout *copy = [[VirtualGamepadLayout allocWithZone:zone] init];
    copy.landscapeProfile = [_landscapeProfile copy];
    copy.portraitProfile = [_portraitProfile copy];
    return copy;
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:VirtualGamepadLayout.class]) return NO;
    VirtualGamepadLayout *other = (VirtualGamepadLayout *)object;
    return _version == other->_version &&
        [_landscapeProfile isEqual:other->_landscapeProfile] &&
        [_portraitProfile isEqual:other->_portraitProfile];
}

- (NSUInteger)hash {
    NSUInteger h = (NSUInteger)_version;
    h = h * 31u + _landscapeProfile.hash;
    h = h * 31u + _portraitProfile.hash;
    return h;
}

#pragma mark - Safe-Area Geometry

+ (CGSize)baseSizeForElementKey:(NSString *)key inSafeBounds:(CGRect)safeBounds {
    CGFloat minDim = MIN(MAX(0.0, safeBounds.size.width), MAX(0.0, safeBounds.size.height));
    if (minDim <= 0.0) {
        return CGSizeZero;
    }
    CGFloat baseUnit = MIN(minDim, kVirtualGamepadMaxBaseUnit);

    if ([key isEqualToString:kVirtualGamepadElementDpad]) {
        CGFloat d = baseUnit * 0.265;
        return CGSizeMake(d, d);
    }
    if ([key isEqualToString:kVirtualGamepadElementLS] || [key isEqualToString:kVirtualGamepadElementRS]) {
        CGFloat d = baseUnit * 0.22;
        return CGSizeMake(d, d);
    }
    if ([key isEqualToString:kVirtualGamepadElementL2] || [key isEqualToString:kVirtualGamepadElementR2]) {
        CGFloat d = baseUnit * 0.145;
        return CGSizeMake(d, d);
    }
    if ([key isEqualToString:kVirtualGamepadElementL3] || [key isEqualToString:kVirtualGamepadElementR3]) {
        CGFloat d = baseUnit * 0.14;
        return CGSizeMake(d, d);
    }
    if ([key isEqualToString:kVirtualGamepadElementStart] || [key isEqualToString:kVirtualGamepadElementSelect]) {
        CGFloat w = baseUnit * 0.155;
        return CGSizeMake(w, w / 2.25);
    }
    if ([key isEqualToString:kVirtualGamepadElementGuide]) {
        CGFloat d = baseUnit * 0.11;
        return CGSizeMake(d, d);
    }
    // A, B, X, Y, L1, R1
    CGFloat d = baseUnit * 0.115;
    return CGSizeMake(d, d);
}

+ (CGSize)scaledSizeForElement:(VirtualGamepadElementLayout *)element
                           key:(NSString *)key
                  inSafeBounds:(CGRect)safeBounds {
    CGSize base = [self baseSizeForElementKey:key inSafeBounds:safeBounds];
    if (base.width <= 0.0 || base.height <= 0.0) {
        return CGSizeZero;
    }
    CGFloat scale = element ? element.scale : kVirtualGamepadDefaultScale;
    CGFloat w = MIN(base.width * scale, safeBounds.size.width);
    CGFloat h = MIN(base.height * scale, safeBounds.size.height);
    return CGSizeMake(w, h);
}

+ (CGPoint)clampedCenterPoint:(CGPoint)centerPoint
                  elementSize:(CGSize)elementSize
                 inSafeBounds:(CGRect)safeBounds {
    if (CGRectIsEmpty(safeBounds)) {
        return CGPointZero;
    }
    CGFloat w = MIN(MAX(0.0, elementSize.width), safeBounds.size.width);
    CGFloat h = MIN(MAX(0.0, elementSize.height), safeBounds.size.height);
    CGFloat minX = CGRectGetMinX(safeBounds) + w * 0.5;
    CGFloat maxX = CGRectGetMaxX(safeBounds) - w * 0.5;
    CGFloat minY = CGRectGetMinY(safeBounds) + h * 0.5;
    CGFloat maxY = CGRectGetMaxY(safeBounds) - h * 0.5;
    CGFloat clampedX = (minX <= maxX) ? ClampFinite(centerPoint.x, minX, maxX, CGRectGetMidX(safeBounds)) : CGRectGetMidX(safeBounds);
    CGFloat clampedY = (minY <= maxY) ? ClampFinite(centerPoint.y, minY, maxY, CGRectGetMidY(safeBounds)) : CGRectGetMidY(safeBounds);
    return CGPointMake(clampedX, clampedY);
}

+ (CGRect)frameForElement:(VirtualGamepadElementLayout *)element
                      key:(NSString *)key
             inSafeBounds:(CGRect)safeBounds {
    if (element == nil || CGRectIsEmpty(safeBounds)) {
        return CGRectZero;
    }
    CGSize size = [self scaledSizeForElement:element key:key inSafeBounds:safeBounds];
    if (size.width <= 0.0 || size.height <= 0.0) {
        return CGRectZero;
    }
    CGPoint rawCenter = CGPointMake(CGRectGetMinX(safeBounds) + element.cx * safeBounds.size.width,
                                    CGRectGetMinY(safeBounds) + element.cy * safeBounds.size.height);
    CGPoint center = [self clampedCenterPoint:rawCenter elementSize:size inSafeBounds:safeBounds];
    return CGRectMake(center.x - size.width * 0.5, center.y - size.height * 0.5, size.width, size.height);
}

+ (CGPoint)normalizedCenterForCenterPoint:(CGPoint)centerPoint
                              elementSize:(CGSize)elementSize
                             inSafeBounds:(CGRect)safeBounds {
    if (CGRectIsEmpty(safeBounds) || safeBounds.size.width <= 0.0 || safeBounds.size.height <= 0.0) {
        return CGPointMake(0.5, 0.5);
    }
    CGPoint clamped = [self clampedCenterPoint:centerPoint elementSize:elementSize inSafeBounds:safeBounds];
    CGFloat cx = (clamped.x - CGRectGetMinX(safeBounds)) / safeBounds.size.width;
    CGFloat cy = (clamped.y - CGRectGetMinY(safeBounds)) / safeBounds.size.height;
    return CGPointMake(ClampFinite(cx, 0.0, 1.0, 0.5), ClampFinite(cy, 0.0, 1.0, 0.5));
}

#pragma mark - Serialization

- (NSDictionary<NSString *, id> *)toJSONDictionary {
    return @{
        @"version": @(kVirtualGamepadLayoutSchemaVersion),
        @"profiles": @{
            @"landscape": [_landscapeProfile toJSONDictionary],
            @"portrait": [_portraitProfile toJSONDictionary],
        },
    };
}

- (nullable NSString *)toJSONString {
    NSDictionary *dict = [self toJSONDictionary];
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingSortedKeys error:&error];
    if (error != nil || data == nil) {
        return nil;
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

+ (instancetype)layoutFromJSONDictionary:(nullable NSDictionary *)dict {
    VirtualGamepadLayout *defaults = [VirtualGamepadLayout defaultLayout];
    if (![dict isKindOfClass:NSDictionary.class]) {
        return defaults;
    }
    id rawVersion = dict[@"version"];
    if (![rawVersion isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)rawVersion) == CFBooleanGetTypeID() ||
        [(NSNumber *)rawVersion integerValue] != kVirtualGamepadLayoutSchemaVersion) {
        return defaults;
    }
    NSDictionary *profiles = [dict[@"profiles"] isKindOfClass:NSDictionary.class] ? dict[@"profiles"] : nil;
    if (profiles == nil) {
        return defaults;
    }
    VirtualGamepadLayout *layout = [[VirtualGamepadLayout alloc] init];
    layout.landscapeProfile = [VirtualGamepadProfile fromJSONDictionary:profiles[@"landscape"]
                                                               fallback:defaults.landscapeProfile];
    layout.portraitProfile = [VirtualGamepadProfile fromJSONDictionary:profiles[@"portrait"]
                                                              fallback:defaults.portraitProfile];
    return layout;
}

+ (instancetype)layoutFromJSONString:(nullable NSString *)jsonString {
    if (![jsonString isKindOfClass:NSString.class] || jsonString.length == 0) {
        return [VirtualGamepadLayout defaultLayout];
    }
    NSData *data = [jsonString dataUsingEncoding:NSUTF8StringEncoding];
    if (data == nil) {
        return [VirtualGamepadLayout defaultLayout];
    }
    NSError *error = nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (error != nil || ![parsed isKindOfClass:NSDictionary.class]) {
        return [VirtualGamepadLayout defaultLayout];
    }
    return [self layoutFromJSONDictionary:(NSDictionary *)parsed];
}

@end

#pragma mark - VirtualGamepadLayoutStore

@implementation VirtualGamepadLayoutStore

+ (instancetype)sharedStore {
    static VirtualGamepadLayoutStore *store = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        store = [[VirtualGamepadLayoutStore alloc] initWithUserDefaults:NSUserDefaults.standardUserDefaults
                                                                    key:kVirtualGamepadLayoutUserDefaultsKey];
    });
    return store;
}

- (instancetype)initWithUserDefaults:(NSUserDefaults *)defaults key:(NSString *)key {
    self = [super init];
    if (self) {
        _userDefaults = defaults ?: NSUserDefaults.standardUserDefaults;
        _storageKey = key.length > 0 ? [key copy] : kVirtualGamepadLayoutUserDefaultsKey;
    }
    return self;
}

- (VirtualGamepadLayout *)loadLayout {
    id raw = [_userDefaults objectForKey:_storageKey];
    if ([raw isKindOfClass:NSString.class]) {
        return [VirtualGamepadLayout layoutFromJSONString:(NSString *)raw];
    }
    if ([raw isKindOfClass:NSDictionary.class]) {
        return [VirtualGamepadLayout layoutFromJSONDictionary:(NSDictionary *)raw];
    }
    return [VirtualGamepadLayout defaultLayout];
}

- (void)saveLayout:(VirtualGamepadLayout *)layout {
    if (layout == nil) return;
    NSString *json = [layout toJSONString];
    if (json == nil) return;
    [_userDefaults setObject:json forKey:_storageKey];
    [NSNotificationCenter.defaultCenter postNotificationName:VirtualGamepadLayoutDidChangeNotification object:self];
}

- (VirtualGamepadLayout *)resetProfileForOrientation:(VirtualGamepadOrientation)orientation {
    VirtualGamepadLayout *layout = [self loadLayout];
    [layout resetProfileForOrientation:orientation];
    [self saveLayout:layout];
    return layout;
}

- (VirtualGamepadLayout *)resetAllProfiles {
    VirtualGamepadLayout *layout = [VirtualGamepadLayout defaultLayout];
    [self saveLayout:layout];
    return layout;
}

@end
