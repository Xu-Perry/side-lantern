//
//  VirtualGamepadLayout.h
//  Moonlight
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const kVirtualGamepadLayoutUserDefaultsKey;
extern NSNotificationName const VirtualGamepadLayoutDidChangeNotification;

extern const NSInteger kVirtualGamepadLayoutSchemaVersion;
extern const CGFloat kVirtualGamepadMinScale;
extern const CGFloat kVirtualGamepadMaxScale;
extern const CGFloat kVirtualGamepadDefaultScale;
extern const CGFloat kVirtualGamepadMinOpacity;
extern const CGFloat kVirtualGamepadMaxOpacity;
extern const CGFloat kVirtualGamepadDefaultOpacity;

// Canonical cross-platform v1 element keys
extern NSString *const kVirtualGamepadElementDpad;
extern NSString *const kVirtualGamepadElementA;
extern NSString *const kVirtualGamepadElementB;
extern NSString *const kVirtualGamepadElementX;
extern NSString *const kVirtualGamepadElementY;
extern NSString *const kVirtualGamepadElementLS;
extern NSString *const kVirtualGamepadElementRS;
extern NSString *const kVirtualGamepadElementL1;
extern NSString *const kVirtualGamepadElementR1;
extern NSString *const kVirtualGamepadElementL2;
extern NSString *const kVirtualGamepadElementR2;
extern NSString *const kVirtualGamepadElementL3;
extern NSString *const kVirtualGamepadElementR3;
extern NSString *const kVirtualGamepadElementStart;
extern NSString *const kVirtualGamepadElementSelect;
extern NSString *const kVirtualGamepadElementGuide;

typedef NS_ENUM(NSInteger, VirtualGamepadOrientation) {
    VirtualGamepadOrientationLandscape = 0,
    VirtualGamepadOrientationPortrait = 1,
};

typedef NS_ENUM(NSInteger, VirtualGamepadPreset) {
    VirtualGamepadPresetDefault = 0,
    VirtualGamepadPresetCompact = 1,
    VirtualGamepadPresetFPSAction = 2,
    VirtualGamepadPresetMinimal = 3,
};

@interface VirtualGamepadElementLayout : NSObject <NSCopying>

@property (nonatomic) CGFloat cx;
@property (nonatomic) CGFloat cy;
@property (nonatomic) CGFloat scale;
@property (nonatomic, nullable) NSNumber *opacity; // nil inherits profile globalOpacity
@property (nonatomic) BOOL visible;

- (instancetype)initWithCX:(CGFloat)cx
                        cy:(CGFloat)cy
                     scale:(CGFloat)scale
                   opacity:(nullable NSNumber *)opacity
                   visible:(BOOL)visible;

- (CGFloat)effectiveOpacityWithGlobalOpacity:(CGFloat)globalOpacity;
- (NSDictionary<NSString *, id> *)toJSONDictionary;
+ (instancetype)fromJSONDictionary:(nullable NSDictionary *)dict
                          fallback:(VirtualGamepadElementLayout *)fallback;

@end

@interface VirtualGamepadProfile : NSObject <NSCopying>

@property (nonatomic) CGFloat globalOpacity;
@property (nonatomic, copy) NSString *presetIdentifier;
@property (nonatomic, strong) NSMutableDictionary<NSString *, VirtualGamepadElementLayout *> *elements;

- (instancetype)initWithGlobalOpacity:(CGFloat)globalOpacity
                     presetIdentifier:(NSString *)presetIdentifier
                             elements:(NSDictionary<NSString *, VirtualGamepadElementLayout *> *)elements;

- (nullable VirtualGamepadElementLayout *)elementForKey:(NSString *)key;
- (void)setElement:(VirtualGamepadElementLayout *)element forKey:(NSString *)key;
- (NSDictionary<NSString *, id> *)toJSONDictionary;
+ (instancetype)fromJSONDictionary:(nullable NSDictionary *)dict
                          fallback:(VirtualGamepadProfile *)fallback;

@end

@interface VirtualGamepadLayout : NSObject <NSCopying>

@property (nonatomic, readonly) NSInteger version;
@property (nonatomic, strong) VirtualGamepadProfile *landscapeProfile;
@property (nonatomic, strong) VirtualGamepadProfile *portraitProfile;

+ (NSArray<NSString *> *)allElementKeys;
+ (NSArray<NSString *> *)abxyElementKeys;
+ (NSString *)presetIdentifierForPreset:(VirtualGamepadPreset)preset;
+ (VirtualGamepadOrientation)orientationForSize:(CGSize)size;

+ (instancetype)defaultLayout;
+ (VirtualGamepadProfile *)presetProfile:(VirtualGamepadPreset)preset
                          forOrientation:(VirtualGamepadOrientation)orientation;

- (VirtualGamepadProfile *)profileForOrientation:(VirtualGamepadOrientation)orientation;
- (void)setProfile:(VirtualGamepadProfile *)profile forOrientation:(VirtualGamepadOrientation)orientation;
- (void)applyPreset:(VirtualGamepadPreset)preset forOrientation:(VirtualGamepadOrientation)orientation;
- (void)resetProfileForOrientation:(VirtualGamepadOrientation)orientation;

// Safe-area geometry helpers shared by runtime rendering and the layout editor
+ (CGSize)baseSizeForElementKey:(NSString *)key inSafeBounds:(CGRect)safeBounds;
+ (CGSize)scaledSizeForElement:(VirtualGamepadElementLayout *)element
                           key:(NSString *)key
                  inSafeBounds:(CGRect)safeBounds;
+ (CGRect)frameForElement:(VirtualGamepadElementLayout *)element
                      key:(NSString *)key
             inSafeBounds:(CGRect)safeBounds;
+ (CGPoint)clampedCenterPoint:(CGPoint)centerPoint
                  elementSize:(CGSize)elementSize
                 inSafeBounds:(CGRect)safeBounds;
+ (CGPoint)normalizedCenterForCenterPoint:(CGPoint)centerPoint
                              elementSize:(CGSize)elementSize
                             inSafeBounds:(CGRect)safeBounds;

// Cross-platform v1 JSON serialization
- (NSDictionary<NSString *, id> *)toJSONDictionary;
- (nullable NSString *)toJSONString;
+ (instancetype)layoutFromJSONDictionary:(nullable NSDictionary *)dict;
+ (instancetype)layoutFromJSONString:(nullable NSString *)jsonString;

@end

@interface VirtualGamepadLayoutStore : NSObject

@property (nonatomic, readonly) NSUserDefaults *userDefaults;
@property (nonatomic, copy, readonly) NSString *storageKey;

+ (instancetype)sharedStore;
- (instancetype)initWithUserDefaults:(NSUserDefaults *)defaults key:(NSString *)key;

- (VirtualGamepadLayout *)loadLayout;
- (void)saveLayout:(VirtualGamepadLayout *)layout;
- (VirtualGamepadLayout *)resetProfileForOrientation:(VirtualGamepadOrientation)orientation;
- (VirtualGamepadLayout *)resetAllProfiles;

@end

NS_ASSUME_NONNULL_END
