#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <unistd.h>
#import <math.h>
#import "VirtualGamepadLayout.h"
#import "OnScreenControls.h"
#import "OnScreenControlsEditorView.h"

// Loaded into the simulator's Debug app to exercise PR2 Custom Virtual Gamepad Layout:
// 1) v1 JSON schema round-trip, clamping, and corrupt JSON fallback
// 2) Portrait vs Landscape profile isolation, presets, and reset
// 3) Safe-area bounds clamping and multi-instance independence (no static layout globals)
// 4) Hidden control exclusion from rendering, hit-testing, deadzones, and touch handling
// 5) In-stream layout editor lifecycle, gesture suspension, drag/hide/restore, Cancel vs Save

@protocol LayoutCheckStreamView <NSObject>
@property (nonatomic, readonly) NSInteger touchMode;
- (void)applyOnScreenControlsLevel:(NSInteger)level;
- (NSInteger)getCurrentOscState;
- (void)showOnScreenControls;
- (void)cancelTouchInput;
- (VirtualGamepadLayout *)currentVirtualGamepadLayout;
- (void)applyVirtualGamepadLayout:(VirtualGamepadLayout *)layout;
@end

@protocol LayoutCheckStreamController <NSObject>
@property (nonatomic, readonly, getter=isEditingGamepadLayout) BOOL editingGamepadLayout;
- (void)beginEditingGamepadLayout;
- (void)cancelEditingGamepadLayout;
- (void)applyLiveSettings;
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch;
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer;
@end

@protocol LayoutCheckDataManager <NSObject>
- (id)getSettings;
- (void)saveTouchMode:(NSInteger)mode;
- (void)saveLiveControls:(NSNumber *)controls statistics:(NSNumber *)statistics;
@end

@interface LayoutMockTouch : NSObject
@property (nonatomic) CGPoint point;
@property (nonatomic, weak) UIView *view;
@property (nonatomic) NSTimeInterval timestamp;
@end

@implementation LayoutMockTouch
- (UITouchType)type { return UITouchTypeDirect; }
- (CGPoint)locationInView:(UIView *)view {
    if (self.view != nil && view != nil && self.view != view) {
        return [self.view convertPoint:self.point toView:view];
    }
    return self.point;
}
@end

static void Require(BOOL condition, NSString *message) {
    if (!condition) {
        @throw [NSException exceptionWithName:@"VirtualGamepadLayoutCheckFailed" reason:message userInfo:nil];
    }
}

static BOOL NearEqual(CGFloat a, CGFloat b, CGFloat eps) {
    return fabs(a - b) <= eps;
}

static BOOL RectInsideBounds(CGRect inner, CGRect outer) {
    CGFloat eps = 0.05;
    return CGRectGetMinX(inner) >= CGRectGetMinX(outer) - eps &&
        CGRectGetMinY(inner) >= CGRectGetMinY(outer) - eps &&
        CGRectGetMaxX(inner) <= CGRectGetMaxX(outer) + eps &&
        CGRectGetMaxY(inner) <= CGRectGetMaxY(outer) + eps;
}

static void OnMain(void (^action)(void)) {
    __block NSException *failure = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        @try { action(); }
        @catch (NSException *exception) { failure = exception; }
    });
    if (failure) {
        @throw failure;
    }
}

static void CheckSchemaRoundTripAndFallback(void) {
    NSArray<NSString *> *keys = [VirtualGamepadLayout allElementKeys];
    Require(keys.count == 16, @"Expected 16 canonical virtual gamepad element keys");
    for (NSString *expected in @[@"dpad", @"a", @"b", @"x", @"y", @"ls", @"rs",
                                 @"l1", @"r1", @"l2", @"r2", @"l3", @"r3",
                                 @"start", @"select", @"guide"]) {
        Require([keys containsObject:expected], [NSString stringWithFormat:@"Missing canonical key %@", expected]);
    }

    // Mutate layout across both profiles with custom scale, position, opacity override, and visibility
    VirtualGamepadLayout *layout = [VirtualGamepadLayout defaultLayout];
    layout.landscapeProfile.globalOpacity = 0.62;
    layout.landscapeProfile.presetIdentifier = @"custom";
    VirtualGamepadElementLayout *landA = [layout.landscapeProfile elementForKey:kVirtualGamepadElementA];
    landA.cx = 0.77;
    landA.cy = 0.68;
    landA.scale = 1.45;
    landA.opacity = @(0.95);
    landA.visible = NO;

    VirtualGamepadElementLayout *landGuide = [layout.landscapeProfile elementForKey:kVirtualGamepadElementGuide];
    landGuide.visible = YES;
    landGuide.opacity = nil; // inherits globalOpacity

    layout.portraitProfile.globalOpacity = 0.48;
    VirtualGamepadElementLayout *portLS = [layout.portraitProfile elementForKey:kVirtualGamepadElementLS];
    portLS.cx = 0.25;
    portLS.cy = 0.88;
    portLS.scale = 1.25;
    portLS.opacity = @(0.30);

    NSString *json = [layout toJSONString];
    Require(json.length > 0, @"toJSONString returned empty string");

    VirtualGamepadLayout *decoded = [VirtualGamepadLayout layoutFromJSONString:json];
    Require([decoded isEqual:layout], @"Decoded v1 JSON layout must equal original layout");
    Require(decoded.hash == layout.hash, @"Equal VirtualGamepadLayout instances must have equal -hash");
    Require(decoded.landscapeProfile.hash == layout.landscapeProfile.hash, @"Equal VirtualGamepadProfile instances must have equal -hash");
    Require([decoded.landscapeProfile elementForKey:kVirtualGamepadElementA].hash ==
            [layout.landscapeProfile elementForKey:kVirtualGamepadElementA].hash,
            @"Equal VirtualGamepadElementLayout instances must have equal -hash");
    NSSet *layoutSet = [NSSet setWithObjects:layout, decoded, [layout copy], nil];
    Require(layoutSet.count == 1, @"Equal VirtualGamepadLayout instances must deduplicate in NSSet");
    Require(decoded.version == 1, @"Expected schema version 1");

    VirtualGamepadElementLayout *decodedLandA = [decoded.landscapeProfile elementForKey:kVirtualGamepadElementA];
    Require(NearEqual(decodedLandA.cx, 0.77, 1e-3) && NearEqual(decodedLandA.cy, 0.68, 1e-3), @"Landscape A cx/cy mismatch");
    Require(NearEqual(decodedLandA.scale, 1.45, 1e-3), @"Landscape A scale mismatch");
    Require(decodedLandA.opacity != nil && NearEqual(decodedLandA.opacity.doubleValue, 0.95, 1e-3), @"Landscape A per-element opacity mismatch");
    Require(decodedLandA.visible == NO, @"Landscape A visibility mismatch");

    VirtualGamepadElementLayout *decodedGuide = [decoded.landscapeProfile elementForKey:kVirtualGamepadElementGuide];
    Require(decodedGuide.visible == YES && decodedGuide.opacity == nil, @"Guide should remain visible with nil opacity");
    Require(NearEqual([decodedGuide effectiveOpacityWithGlobalOpacity:decoded.landscapeProfile.globalOpacity], 0.62, 1e-3),
            @"Element with nil opacity must inherit globalOpacity");

    // Clamping checks
    VirtualGamepadElementLayout *clamped = [[VirtualGamepadElementLayout alloc] initWithCX:-5.0 cy:9.0 scale:99.0 opacity:@(0.01) visible:YES];
    Require(NearEqual(clamped.cx, 0.0, 1e-4) && NearEqual(clamped.cy, 1.0, 1e-4), @"cx/cy must clamp to [0, 1]");
    Require(NearEqual(clamped.scale, kVirtualGamepadMaxScale, 1e-4), @"scale must clamp to max");
    Require(clamped.opacity != nil && NearEqual(clamped.opacity.doubleValue, kVirtualGamepadMinOpacity, 1e-4), @"opacity must clamp to min");
    clamped.scale = 0.1;
    Require(NearEqual(clamped.scale, kVirtualGamepadMinScale, 1e-4), @"scale must clamp to min");
    clamped.cx = NAN;
    Require(NearEqual(clamped.cx, 0.5, 1e-4), @"NaN cx must safely fall back");

    // Corrupt / invalid JSON fallbacks
    VirtualGamepadLayout *defaults = [VirtualGamepadLayout defaultLayout];
    NSArray<NSString *> *badPayloads = @[
        @"",
        @"{not valid json",
        @"[1, 2, 3]",
        @"{\"version\": 99, \"profiles\": {}}",
        @"{\"version\": true, \"profiles\": {}}",
        @"{\"version\": 1}",
        @"{\"version\": 1, \"profiles\": \"wrong\"}",
    ];
    for (NSString *payload in badPayloads) {
        VirtualGamepadLayout *recovered = [VirtualGamepadLayout layoutFromJSONString:payload];
        Require([recovered isEqual:defaults], [NSString stringWithFormat:@"Corrupt payload should fall back to defaults: %@", payload]);
    }

    // Partial valid JSON recovers valid fields and fills missing ones from defaults
    NSString *partialJSON = @"{\"version\":1,\"profiles\":{\"landscape\":{\"globalOpacity\":0.5,\"elements\":{\"a\":{\"cx\":2.5,\"cy\":-1.0,\"scale\":0.2,\"opacity\":null,\"visible\":false}}}}}";
    VirtualGamepadLayout *partial = [VirtualGamepadLayout layoutFromJSONString:partialJSON];
    Require(NearEqual(partial.landscapeProfile.globalOpacity, 0.5, 1e-3), @"Partial JSON should preserve valid globalOpacity");
    VirtualGamepadElementLayout *partialA = [partial.landscapeProfile elementForKey:kVirtualGamepadElementA];
    Require(NearEqual(partialA.cx, 1.0, 1e-3) && NearEqual(partialA.cy, 0.0, 1e-3), @"Partial JSON should clamp out-of-range cx/cy");
    Require(NearEqual(partialA.scale, kVirtualGamepadMinScale, 1e-3) && partialA.visible == NO && partialA.opacity == nil,
            @"Partial JSON should clamp scale and preserve null opacity + visibility");
    Require([partial.landscapeProfile elementForKey:kVirtualGamepadElementDpad] != nil,
            @"Partial JSON should backfill missing canonical elements");
    Require([partial.portraitProfile isEqual:defaults.portraitProfile],
            @"Partial JSON missing portrait profile should fall back to portrait defaults");

    // Store persistence + resetProfile isolation using isolated NSUserDefaults suite
    NSString *suiteName = [NSString stringWithFormat:@"SideLantern.LayoutCheck.%@", NSUUID.UUID.UUIDString];
    NSUserDefaults *testDefaults = [[NSUserDefaults alloc] initWithSuiteName:suiteName];
    @try {
        VirtualGamepadLayoutStore *store = [[VirtualGamepadLayoutStore alloc] initWithUserDefaults:testDefaults
                                                                                               key:kVirtualGamepadLayoutUserDefaultsKey];
        Require([[store loadLayout] isEqual:defaults], @"Empty store should return default layout");

        [store saveLayout:layout];
        NSString *storedRaw = [testDefaults stringForKey:kVirtualGamepadLayoutUserDefaultsKey];
        Require(storedRaw.length > 0, @"Store must persist JSON under SideLantern.VirtualGamepadLayout.v1");
        Require([[store loadLayout] isEqual:layout], @"Store round-trip load mismatch");

        // Corrupt the stored value directly and confirm graceful fallback
        [testDefaults setObject:@"{broken!" forKey:kVirtualGamepadLayoutUserDefaultsKey];
        Require([[store loadLayout] isEqual:defaults], @"Corrupt stored JSON must fall back to defaults");

        // Save custom both profiles, reset ONLY landscape -> portrait must remain intact
        [store saveLayout:layout];
        VirtualGamepadLayout *afterReset = [store resetProfileForOrientation:VirtualGamepadOrientationLandscape];
        Require([afterReset.landscapeProfile isEqual:defaults.landscapeProfile], @"Reset landscape must match landscape defaults");
        Require([afterReset.portraitProfile isEqual:layout.portraitProfile], @"Reset landscape must NOT overwrite portrait profile");
    } @finally {
        [testDefaults removePersistentDomainForName:suiteName];
    }

    puts("PR2 Check 1 passed: v1 JSON round-trip, clamping, corrupt JSON fallback, and isolated profile reset.");
}

static void CheckPresetsAndSafeAreaClamping(void) {
    CGRect landscapeSafe = CGRectMake(59, 0, 726, 369);
    CGRect portraitSafe = CGRectMake(0, 59, 393, 759);

    VirtualGamepadPreset presets[] = {
        VirtualGamepadPresetDefault,
        VirtualGamepadPresetCompact,
        VirtualGamepadPresetFPSAction,
        VirtualGamepadPresetMinimal,
    };

    for (NSUInteger i = 0; i < sizeof(presets) / sizeof(*presets); i++) {
        VirtualGamepadProfile *land = [VirtualGamepadLayout presetProfile:presets[i] forOrientation:VirtualGamepadOrientationLandscape];
        VirtualGamepadProfile *port = [VirtualGamepadLayout presetProfile:presets[i] forOrientation:VirtualGamepadOrientationPortrait];
        Require(land.elements.count == 16 && port.elements.count == 16, @"Every preset must define all 16 elements");

        for (NSString *key in [VirtualGamepadLayout allElementKeys]) {
            CGRect lf = [VirtualGamepadLayout frameForElement:[land elementForKey:key] key:key inSafeBounds:landscapeSafe];
            CGRect pf = [VirtualGamepadLayout frameForElement:[port elementForKey:key] key:key inSafeBounds:portraitSafe];
            Require(!CGRectIsEmpty(lf) && RectInsideBounds(lf, landscapeSafe),
                    [NSString stringWithFormat:@"Landscape preset %ld element %@ exceeded safe bounds", (long)presets[i], key]);
            Require(!CGRectIsEmpty(pf) && RectInsideBounds(pf, portraitSafe),
                    [NSString stringWithFormat:@"Portrait preset %ld element %@ exceeded safe bounds", (long)presets[i], key]);
        }
    }

    // Verify preset semantics
    VirtualGamepadProfile *minimalLand = [VirtualGamepadLayout presetProfile:VirtualGamepadPresetMinimal
                                                              forOrientation:VirtualGamepadOrientationLandscape];
    Require([minimalLand elementForKey:kVirtualGamepadElementL3].visible &&
            [minimalLand elementForKey:kVirtualGamepadElementR3].visible &&
            [minimalLand elementForKey:kVirtualGamepadElementStart].visible &&
            [minimalLand elementForKey:kVirtualGamepadElementSelect].visible &&
            ![minimalLand elementForKey:kVirtualGamepadElementA].visible &&
            ![minimalLand elementForKey:kVirtualGamepadElementDpad].visible &&
            ![minimalLand elementForKey:kVirtualGamepadElementLS].visible,
            @"Minimal (L3/R3) preset visibility set mismatch");

    VirtualGamepadProfile *fpsLand = [VirtualGamepadLayout presetProfile:VirtualGamepadPresetFPSAction
                                                          forOrientation:VirtualGamepadOrientationLandscape];
    VirtualGamepadProfile *compactLand = [VirtualGamepadLayout presetProfile:VirtualGamepadPresetCompact
                                                              forOrientation:VirtualGamepadOrientationLandscape];
    Require([fpsLand elementForKey:kVirtualGamepadElementRS].scale > 1.1 &&
            [fpsLand elementForKey:kVirtualGamepadElementL3].visible,
            @"FPS/Action preset should enlarge sticks and show L3/R3");
    Require([compactLand elementForKey:kVirtualGamepadElementA].scale < 0.9,
            @"Compact preset should scale controls down");

    // Extreme corner + max scale clamping check
    VirtualGamepadElementLayout *topLeftHuge = [[VirtualGamepadElementLayout alloc] initWithCX:0.0 cy:0.0 scale:1.8 opacity:nil visible:YES];
    VirtualGamepadElementLayout *bottomRightHuge = [[VirtualGamepadElementLayout alloc] initWithCX:1.0 cy:1.0 scale:1.8 opacity:nil visible:YES];
    CGRect tlFrame = [VirtualGamepadLayout frameForElement:topLeftHuge key:kVirtualGamepadElementDpad inSafeBounds:landscapeSafe];
    CGRect brFrame = [VirtualGamepadLayout frameForElement:bottomRightHuge key:kVirtualGamepadElementDpad inSafeBounds:landscapeSafe];
    Require(RectInsideBounds(tlFrame, landscapeSafe), @"Top-left 1.8x D-pad must clamp strictly inside safe bounds");
    Require(RectInsideBounds(brFrame, landscapeSafe), @"Bottom-right 1.8x D-pad must clamp strictly inside safe bounds");

    // Dragging center outside bounds converts back to clamped normalized coordinates
    CGSize dpadSize = [VirtualGamepadLayout scaledSizeForElement:topLeftHuge key:kVirtualGamepadElementDpad inSafeBounds:landscapeSafe];
    CGPoint normOut = [VirtualGamepadLayout normalizedCenterForCenterPoint:CGPointMake(-500, 9999)
                                                               elementSize:dpadSize
                                                              inSafeBounds:landscapeSafe];
    Require(normOut.x > 0.0 && normOut.x < 0.5 && normOut.y > 0.5 && normOut.y < 1.0,
            @"Normalized center for out-of-bounds drag point must stay clamped away from clipping edges");

    // Pairwise non-overlap assertions across iPhone SE, iPhone Pro, and iPad (Portrait & Landscape)
    struct {
        const char *name;
        CGRect bounds;
        VirtualGamepadOrientation orient;
    } viewports[] = {
        { "iPhone SE Landscape",  CGRectMake(0, 0, 667, 355),   VirtualGamepadOrientationLandscape },
        { "iPhone Pro Landscape", CGRectMake(59, 0, 726, 369),  VirtualGamepadOrientationLandscape },
        { "iPad Landscape",       CGRectMake(0, 0, 1180, 780),  VirtualGamepadOrientationLandscape },
        { "iPhone SE Portrait",   CGRectMake(0, 20, 375, 647),  VirtualGamepadOrientationPortrait },
        { "iPhone Pro Portrait",  CGRectMake(0, 59, 393, 759),  VirtualGamepadOrientationPortrait },
        { "iPad Portrait",        CGRectMake(0, 24, 820, 1140), VirtualGamepadOrientationPortrait },
    };
    NSArray<NSString *> *allKeys = [VirtualGamepadLayout allElementKeys];
    NSArray<NSString *> *restorableKeys = @[kVirtualGamepadElementL3, kVirtualGamepadElementR3, kVirtualGamepadElementGuide];
    for (NSUInteger p = 0; p < sizeof(presets) / sizeof(*presets); p++) {
        for (NSUInteger v = 0; v < sizeof(viewports) / sizeof(*viewports); v++) {
            VirtualGamepadProfile *prof = [VirtualGamepadLayout presetProfile:presets[p] forOrientation:viewports[v].orient];
            CGRect safe = viewports[v].bounds;
            for (NSUInteger i = 0; i < allKeys.count; i++) {
                NSString *k1 = allKeys[i];
                VirtualGamepadElementLayout *e1 = [prof elementForKey:k1];
                CGRect f1 = [VirtualGamepadLayout frameForElement:e1 key:k1 inSafeBounds:safe];
                for (NSUInteger j = i + 1; j < allKeys.count; j++) {
                    NSString *k2 = allKeys[j];
                    VirtualGamepadElementLayout *e2 = [prof elementForKey:k2];
                    BOOL bothVisible = e1.visible && e2.visible;
                    BOOL restoreCheck = (presets[p] != VirtualGamepadPresetMinimal) &&
                        ((e1.visible && [restorableKeys containsObject:k2]) ||
                         (e2.visible && [restorableKeys containsObject:k1]));
                    if (!bothVisible && !restoreCheck) continue;
                    CGRect f2 = [VirtualGamepadLayout frameForElement:e2 key:k2 inSafeBounds:safe];
                    Require(!CGRectIntersectsRect(f1, f2),
                            [NSString stringWithFormat:@"Overlap in preset %ld on %s between %@ (%@) and %@ (%@)",
                             (long)presets[p], viewports[v].name, k1, NSStringFromCGRect(f1), k2, NSStringFromCGRect(f2)]);
                }
            }
        }
    }

    puts("PR2 Check 2 passed: all 4 presets in Landscape & Portrait, zero pairwise overlaps across SE/Pro/iPad, and safe-area clamping.");
}

static void CheckRuntimeControlsHiddenExclusionAndEditor(void) {
    UIWindow *window = ((UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject).windows.firstObject;
    UINavigationController *navigation = (id)window.rootViewController;
    UIViewController<LayoutCheckStreamController> *controller = (id)navigation.topViewController;
    UIView<LayoutCheckStreamView> *stream = [(id)controller valueForKey:@"_streamView"];
    UIScrollView *scrollView = [(id)controller valueForKey:@"_scrollView"];
    OnScreenControlsOverlayView *overlay = [(id)controller valueForKey:@"_controlsSurface"];
    OnScreenControls *osc = [(id)stream valueForKey:@"onScreenControls"];
    UIScreenEdgePanGestureRecognizer *exitSwipe = [(id)controller valueForKey:@"_exitSwipeRecognizer"];
    UIView *floatButton = [(id)controller valueForKey:@"_settingsFloatButton"];
    id<LayoutCheckDataManager> data = [NSClassFromString(@"DataManager") new];

    Require(stream != nil && scrollView != nil && overlay != nil && osc != nil,
            @"Stream preview missing required views/controls");

    id savedSettings = [data getSettings];
    NSInteger savedTouchMode = [[savedSettings valueForKey:@"touchMode"] integerValue];
    NSNumber *savedControls = [savedSettings valueForKey:@"onscreenControls"];
    VirtualGamepadLayout *savedLayout = [[VirtualGamepadLayoutStore sharedStore] loadLayout];

    @try {
        [data saveTouchMode:0];
        [data saveLiveControls:@3 statistics:nil];
        [controller applyLiveSettings];
        [stream showOnScreenControls];
        [controller.view setNeedsLayout];
        [controller.view layoutIfNeeded];

        // 1. Verify hidden controls do NOT render, claim touches, or contribute to deadzones
        VirtualGamepadLayout *custom = [VirtualGamepadLayout defaultLayout];
        VirtualGamepadOrientation orient = osc.activeOrientation;
        VirtualGamepadProfile *prof = [custom profileForOrientation:orient];
        prof.globalOpacity = 0.55;
        [prof elementForKey:kVirtualGamepadElementB].opacity = @(0.92);
        [prof elementForKey:kVirtualGamepadElementGuide].visible = YES;
        [osc applyLayout:custom];

        CGRect aFrameBefore = [osc frameForElementKey:kVirtualGamepadElementA];
        CGRect dpadFrameBefore = [osc frameForElementKey:kVirtualGamepadElementDpad];
        CGRect lsFrameBefore = [osc frameForElementKey:kVirtualGamepadElementLS];
        CGRect guideFrame = [osc frameForElementKey:kVirtualGamepadElementGuide];
        Require(!CGRectIsEmpty(aFrameBefore) && !CGRectIsEmpty(dpadFrameBefore) && !CGRectIsEmpty(lsFrameBefore),
                @"Expected A, D-pad, and LS frames before hiding");
        Require(!CGRectIsEmpty(guideFrame), @"Enabling Guide button must render _guideButton");

        // Verify per-element opacity vs global opacity on rendered CALayers
        CALayer *aLayer = [(id)osc valueForKey:@"_aButton"];
        CALayer *bLayer = [(id)osc valueForKey:@"_bButton"];
        Require(NearEqual(aLayer.opacity, 0.55, 0.02), @"A button should inherit globalOpacity 0.55");
        Require(NearEqual(bLayer.opacity, 0.92, 0.02), @"B button should use per-element opacity 0.92");

        // Verify Guide button touch works
        CGPoint guideCenter = CGPointMake(CGRectGetMidX(guideFrame), CGRectGetMidY(guideFrame));
        LayoutMockTouch *guideTouch = [LayoutMockTouch new];
        guideTouch.view = overlay;
        guideTouch.point = guideCenter;
        Require([osc handleTouchDownEvent:[NSSet setWithObject:guideTouch]], @"Guide touch down must be handled");
        Require([(id)osc valueForKey:@"_guideTouch"] == guideTouch, @"Guide touch must activate _guideTouch");
        [osc handleTouchUpEvent:[NSSet setWithObject:guideTouch]];
        Require([(id)osc valueForKey:@"_guideTouch"] == nil, @"Guide touch up must clear _guideTouch");

        // Now hide A, D-pad, and LS
        [prof elementForKey:kVirtualGamepadElementA].visible = NO;
        [prof elementForKey:kVirtualGamepadElementDpad].visible = NO;
        [prof elementForKey:kVirtualGamepadElementLS].visible = NO;
        [osc applyLayout:custom];

        Require(![osc isElementVisibleForKey:kVirtualGamepadElementA] && aLayer.superlayer == nil,
                @"Hidden A button must not be mounted in superlayer");
        Require(![osc isElementVisibleForKey:kVirtualGamepadElementDpad],
                @"Hidden D-pad must not be visible");
        Require(![osc isElementVisibleForKey:kVirtualGamepadElementLS],
                @"Hidden LS must not be visible");

        CGPoint oldACenter = CGPointMake(CGRectGetMidX(aFrameBefore), CGRectGetMidY(aFrameBefore));
        CGPoint oldDpadCenter = CGPointMake(CGRectGetMidX(dpadFrameBefore), CGRectGetMidY(dpadFrameBefore));
        CGPoint oldLSCenter = CGPointMake(CGRectGetMidX(lsFrameBefore), CGRectGetMidY(lsFrameBefore));

        Require(![osc isPointOnInteractiveControl:oldACenter] &&
                ![osc isPointInDeadZone:oldACenter] &&
                ![osc shouldClaimPoint:oldACenter] &&
                ![overlay pointInside:oldACenter withEvent:nil],
                @"Hidden A button position must NOT claim points or contribute to deadzones");
        Require(![osc isPointOnInteractiveControl:oldDpadCenter] &&
                ![osc isPointInDeadZone:oldDpadCenter] &&
                ![osc shouldClaimPoint:oldDpadCenter],
                @"Hidden D-pad position must NOT claim points or contribute to deadzones");
        Require(![osc isPointOnInteractiveControl:oldLSCenter] &&
                ![osc isPointInDeadZone:oldLSCenter] &&
                ![osc shouldClaimPoint:oldLSCenter],
                @"Hidden LS position must NOT claim points or contribute to deadzones");

        LayoutMockTouch *hiddenTouch = [LayoutMockTouch new];
        hiddenTouch.view = overlay;
        hiddenTouch.point = oldDpadCenter;
        Require(![osc handleTouchDownEvent:[NSSet setWithObject:hiddenTouch]],
                @"Touch on hidden D-pad area must not be handled by OSC");
        Require(![osc hasActiveTouches], @"Touch on hidden control must not create active or dead touches");

        // 2. Verify Portrait vs Landscape auto-switch & multi-instance independence (no static globals!)
        UIView *landHost = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 844, 390)];
        UIView *portHost = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
        VirtualGamepadLayout *splitLayout = [VirtualGamepadLayout defaultLayout];
        [splitLayout.landscapeProfile elementForKey:kVirtualGamepadElementA].cx = 0.70;
        [splitLayout.landscapeProfile elementForKey:kVirtualGamepadElementA].scale = 1.5;
        [splitLayout.portraitProfile elementForKey:kVirtualGamepadElementA].cx = 0.85;
        [splitLayout.portraitProfile elementForKey:kVirtualGamepadElementA].scale = 0.7;

        id ctrlSupport = [(id)osc valueForKey:@"_controllerSupport"];
        OnScreenControls *oscLand = [[OnScreenControls alloc] initWithView:landHost controllerSup:ctrlSupport streamConfig:nil];
        OnScreenControls *oscPort = [[OnScreenControls alloc] initWithView:portHost controllerSup:ctrlSupport streamConfig:nil];
        [oscLand setLevel:OnScreenControlsLevelFull];
        [oscPort setLevel:OnScreenControlsLevelFull];
        [oscLand applyLayout:splitLayout];
        [oscPort applyLayout:splitLayout];
        [oscLand show];
        [oscPort show];

        CGRect landAFrame = [oscLand frameForElementKey:kVirtualGamepadElementA];
        CGRect portAFrame = [oscPort frameForElementKey:kVirtualGamepadElementA];
        Require(oscLand.activeOrientation == VirtualGamepadOrientationLandscape &&
                oscPort.activeOrientation == VirtualGamepadOrientationPortrait,
                @"Simultaneous OSC instances must independently track Landscape and Portrait orientations");
        Require(landAFrame.size.width > portAFrame.size.width * 1.5,
                @"Simultaneous OSC instances must apply independent per-orientation scales without static global clashes");

        // Resize landHost to portrait and verify auto-switch
        landHost.frame = CGRectMake(0, 0, 390, 844);
        [oscLand layoutControls];
        Require(oscLand.activeOrientation == VirtualGamepadOrientationPortrait,
                @"Resizing host view to portrait must auto-switch OSC to portrait profile");
        Require(NearEqual([oscLand frameForElementKey:kVirtualGamepadElementA].size.width, portAFrame.size.width, 0.5),
                @"Auto-switched portrait layout should match portrait instance geometry");

        // 2b. Verify l3Set / r3Set toggle flags survive stick release and clear cleanly on cancelTouches (Important #2)
        VirtualGamepadLayout *fpsLayout = [VirtualGamepadLayout defaultLayout];
        [fpsLayout applyPreset:VirtualGamepadPresetFPSAction forOrientation:osc.activeOrientation];
        [osc applyLayout:fpsLayout];
        CGRect l3Frame = [osc frameForElementKey:kVirtualGamepadElementL3];
        CGRect r3Frame = [osc frameForElementKey:kVirtualGamepadElementR3];
        CGRect lsFpsFrame = [osc frameForElementKey:kVirtualGamepadElementLS];
        CGRect rsFpsFrame = [osc frameForElementKey:kVirtualGamepadElementRS];
        Require(!CGRectIsEmpty(l3Frame) && !CGRectIsEmpty(r3Frame) &&
                !CGRectIsEmpty(lsFpsFrame) && !CGRectIsEmpty(rsFpsFrame),
                @"FPS/Action preset must render L3, R3, LS, and RS simultaneously");

        id oscControllerObj = [(id)osc valueForKey:@"_controller"];
        CALayer *l3Layer = [(id)osc valueForKey:@"_l3Button"];
        CALayer *r3Layer = [(id)osc valueForKey:@"_r3Button"];

        // Toggle L3 & R3 ON
        LayoutMockTouch *l3Tap = [LayoutMockTouch new];
        l3Tap.view = overlay;
        l3Tap.point = CGPointMake(CGRectGetMidX(l3Frame), CGRectGetMidY(l3Frame));
        [osc handleTouchDownEvent:[NSSet setWithObject:l3Tap]];
        [osc handleTouchUpEvent:[NSSet setWithObject:l3Tap]];

        LayoutMockTouch *r3Tap = [LayoutMockTouch new];
        r3Tap.view = overlay;
        r3Tap.point = CGPointMake(CGRectGetMidX(r3Frame), CGRectGetMidY(r3Frame));
        [osc handleTouchDownEvent:[NSSet setWithObject:r3Tap]];
        [osc handleTouchUpEvent:[NSSet setWithObject:r3Tap]];

        int flagsAfterToggle = [[oscControllerObj valueForKey:@"lastButtonFlags"] intValue];
        Require((flagsAfterToggle & 0x0040) != 0 && (flagsAfterToggle & 0x0080) != 0,
                @"Toggling L3 and R3 must set LS_CLK_FLAG (0x40) and RS_CLK_FLAG (0x80)");
        Require(l3Layer.borderWidth > 0.5f && r3Layer.borderWidth > 0.5f,
                @"Toggled L3 and R3 must display green active border");

        // Touch & release LS and RS sticks -> MUST preserve LS_CLK_FLAG / RS_CLK_FLAG while l3Set / r3Set are active!
        LayoutMockTouch *lsStickTouch = [LayoutMockTouch new];
        lsStickTouch.view = overlay;
        lsStickTouch.point = CGPointMake(CGRectGetMidX(lsFpsFrame) + 12.0, CGRectGetMidY(lsFpsFrame));
        [osc handleTouchDownEvent:[NSSet setWithObject:lsStickTouch]];
        [osc handleTouchUpEvent:[NSSet setWithObject:lsStickTouch]];

        LayoutMockTouch *rsStickTouch = [LayoutMockTouch new];
        rsStickTouch.view = overlay;
        rsStickTouch.point = CGPointMake(CGRectGetMidX(rsFpsFrame) - 12.0, CGRectGetMidY(rsFpsFrame));
        [osc handleTouchDownEvent:[NSSet setWithObject:rsStickTouch]];
        [osc handleTouchUpEvent:[NSSet setWithObject:rsStickTouch]];

        int flagsAfterStickRelease = [[oscControllerObj valueForKey:@"lastButtonFlags"] intValue];
        Require((flagsAfterStickRelease & 0x0040) != 0 && (flagsAfterStickRelease & 0x0080) != 0,
                @"Releasing LS/RS stick must NOT clear LS_CLK_FLAG / RS_CLK_FLAG while l3Set / r3Set toggles are active");
        Require(l3Layer.borderWidth > 0.5f && r3Layer.borderWidth > 0.5f,
                @"L3/R3 active border must remain synced after stick release");

        // cancelTouches must clear both toggle flags and visual borders cleanly
        [osc cancelTouches];
        int flagsAfterCancel = [[oscControllerObj valueForKey:@"lastButtonFlags"] intValue];
        Require((flagsAfterCancel & (0x0040 | 0x0080)) == 0 &&
                l3Layer.borderWidth == 0.0f && r3Layer.borderWidth == 0.0f,
                @"cancelTouches must clear L3/R3 flags and active borders cleanly");

        // 3. Verify In-Stream Layout Editor lifecycle, input suspension, responsive layout, slider stability, Cancel & Save
        [[VirtualGamepadLayoutStore sharedStore] saveLayout:[VirtualGamepadLayout defaultLayout]];
        [osc reloadLayout];

        // Ensure _streamView is firstResponder and interactive before editing (Important #1)
        [(UIView *)stream becomeFirstResponder];
        Require(stream.userInteractionEnabled && scrollView.userInteractionEnabled,
                @"StreamView and ScrollView should be userInteractionEnabled before editing");

        [controller beginEditingGamepadLayout];
        [controller.view layoutIfNeeded];
        OnScreenControlsEditorView *editor = [(id)controller valueForKey:@"_layoutEditorView"];
        Require(controller.isEditingGamepadLayout && editor != nil && editor.superview == controller.view,
                @"beginEditingGamepadLayout must mount OnScreenControlsEditorView");
        Require(!stream.userInteractionEnabled && !scrollView.userInteractionEnabled && !stream.isFirstResponder,
                @"Editor mode must suspend _streamView/_scrollView interaction and resign firstResponder");
        Require(overlay.hidden && floatButton.hidden,
                @"Editor mode must hide live OSC overlay and floating settings button");
        Require(!scrollView.scrollEnabled && !scrollView.panGestureRecognizer.enabled && !scrollView.pinchGestureRecognizer.enabled,
                @"Editor mode must suspend scroll/pan/pinch zoom gestures");
        Require(![controller gestureRecognizerShouldBegin:exitSwipe],
                @"Editor mode must suspend left-edge exit swipe gesture");

        // Verify slider drag stability (Important #5) and clean restore chip accessibility (Minor #3 & #4)
        [editor selectElementKey:kVirtualGamepadElementA];
        UIStackView *hiddenChipsStack = [(id)editor valueForKey:@"_hiddenChipsStack"];
        UISlider *scaleSlider = [(id)editor valueForKey:@"_scaleSlider"];
        UISlider *opacitySlider = [(id)editor valueForKey:@"_opacitySlider"];
        UISegmentedControl *opacityScope = [(id)editor valueForKey:@"_opacityScopeControl"];
        Require(hiddenChipsStack.arrangedSubviews.count > 0, @"Default layout should show hidden restore chips (L3/R3/Guide)");
        UIButton *firstChipBefore = (UIButton *)hiddenChipsStack.arrangedSubviews.firstObject;
        Require(firstChipBefore.accessibilityHint == nil, @"Restore chip must not abuse accessibilityHint for internal key storage");
        Require(opacitySlider.accessibilityLabel.length > 0, @"Opacity slider must wire up gamepad.layout.opacity accessibilityLabel");

        opacityScope.selectedSegmentIndex = 1;
        [opacityScope sendActionsForControlEvents:UIControlEventValueChanged];
        [editor layoutIfNeeded];
        CGRect opacitySliderFrameBefore = opacitySlider.frame;
        for (int tick = 0; tick < 5; tick++) {
            scaleSlider.value = 1.0f + tick * 0.1f;
            [scaleSlider sendActionsForControlEvents:UIControlEventValueChanged];
            opacitySlider.value = 0.4f + tick * 0.1f;
            [opacitySlider sendActionsForControlEvents:UIControlEventValueChanged];
        }
        [editor layoutIfNeeded];
        Require(hiddenChipsStack.arrangedSubviews.firstObject == firstChipBefore,
                @"Slider ticks must NOT destroy & recreate hidden restore chip buttons");
        Require(NearEqual(opacitySlider.frame.origin.x, opacitySliderFrameBefore.origin.x, 0.5) &&
                NearEqual(opacitySlider.frame.size.width, opacitySliderFrameBefore.size.width, 0.5),
                @"Opacity slider must NOT shift horizontally mid-drag");

        // Verify responsive inspector: collapse/expand, 320pt Slide Over width, and <230pt foldable height (Important #4 & Minor #6)
        UIView *inspectorView = [(id)editor valueForKey:@"_inspectorView"];
        UIButton *saveBtn = [(id)editor valueForKey:@"_saveButton"];
        UIScrollView *bodyScroll = [(id)editor valueForKey:@"_bodyScrollView"];
        CGRect savedEditorBounds = editor.frame;

        CGFloat expandedHeight = inspectorView.frame.size.height;
        editor.inspectorCollapsed = YES;
        [editor layoutIfNeeded];
        Require(bodyScroll.hidden && inspectorView.frame.size.height < expandedHeight,
                @"Collapsing inspector pill must hide body and shrink height");
        editor.inspectorCollapsed = NO;
        [editor layoutIfNeeded];

        // 320pt Slide Over width: Save button must NOT be clipped
        editor.frame = CGRectMake(0, 0, 320, 568);
        [editor setNeedsLayout];
        [editor layoutIfNeeded];
        CGRect saveInInspector = [saveBtn convertRect:saveBtn.bounds toView:inspectorView];
        Require(CGRectGetMaxX(saveInInspector) <= CGRectGetWidth(inspectorView.bounds) + 0.5 &&
                CGRectGetMinX(saveInInspector) >= -0.5,
                @"320pt Slide Over width must not clip the Save button");

        // <230pt foldable operations height: inspector must fit within bounds and enable vertical scrolling
        editor.frame = CGRectMake(0, 0, 420, 210);
        [editor setNeedsLayout];
        [editor layoutIfNeeded];
        Require(inspectorView.frame.size.height <= 210.0 && bodyScroll.scrollEnabled,
                @"Foldable <230pt height must cap inspector height and enable vertical body scrolling");

        // separateControlsSurface setter triggers relayout (Minor #6)
        editor.separateControlsSurface = YES;
        [editor layoutIfNeeded];
        editor.separateControlsSurface = NO;
        editor.frame = savedEditorBounds;
        [editor setNeedsLayout];
        [editor layoutIfNeeded];

        // Test hide + restore + preset + drag inside editor, then Cancel -> must discard draft!
        [editor selectElementKey:kVirtualGamepadElementA];
        [editor setSelectedElementHidden:YES];
        VirtualGamepadProfile *draftProf = [editor.draftLayout profileForOrientation:editor.activeOrientation];
        Require(![draftProf elementForKey:kVirtualGamepadElementA].visible, @"Editor hide must mark draft A hidden");
        [editor restoreElementKey:kVirtualGamepadElementA];
        Require([draftProf elementForKey:kVirtualGamepadElementA].visible &&
                [editor.selectedElementKey isEqualToString:kVirtualGamepadElementA],
                @"Editor restore chip must restore element visibility and select it");

        [editor applyPreset:VirtualGamepadPresetMinimal];
        draftProf = [editor.draftLayout profileForOrientation:editor.activeOrientation];
        Require(![draftProf elementForKey:kVirtualGamepadElementDpad].visible, @"Applying Minimal preset in editor should hide D-pad in draft");

        // Reset current profile restores Default preset
        [editor resetCurrentProfile];
        draftProf = [editor.draftLayout profileForOrientation:editor.activeOrientation];
        Require([draftProf elementForKey:kVirtualGamepadElementDpad].visible, @"Resetting current profile must restore D-pad visibility");

        // Test ABXY group drag vs individual drag & safe-area clamping
        VirtualGamepadElementLayout *aBefore = [[draftProf elementForKey:kVirtualGamepadElementA] copy];
        VirtualGamepadElementLayout *bBefore = [[draftProf elementForKey:kVirtualGamepadElementB] copy];
        CGRect editorSafe = UIEdgeInsetsInsetRect(editor.bounds, editor.safeAreaInsets);
        CGRect aNodeFrame = [VirtualGamepadLayout frameForElement:aBefore key:kVirtualGamepadElementA inSafeBounds:editorSafe];
        LayoutMockTouch *dragTouch = [LayoutMockTouch new];
        dragTouch.view = editor;
        dragTouch.point = CGPointMake(CGRectGetMidX(aNodeFrame), CGRectGetMidY(aNodeFrame));
        editor.groupABXYDrag = YES;
        [editor touchesBegan:(id)[NSSet setWithObject:dragTouch] withEvent:nil];
        dragTouch.point = CGPointMake(dragTouch.point.x - 40.0, dragTouch.point.y - 30.0);
        [editor touchesMoved:(id)[NSSet setWithObject:dragTouch] withEvent:nil];
        [editor touchesEnded:(id)[NSSet setWithObject:dragTouch] withEvent:nil];
        Require([draftProf elementForKey:kVirtualGamepadElementA].cx < aBefore.cx - 0.01 &&
                [draftProf elementForKey:kVirtualGamepadElementB].cx < bBefore.cx - 0.01,
                @"ABXY group drag must translate A and B together");

        // Individual drag (groupABXYDrag = NO) moves ONLY A, leaving B fixed
        CGFloat aAfterGroup = [draftProf elementForKey:kVirtualGamepadElementA].cx;
        CGFloat bAfterGroup = [draftProf elementForKey:kVirtualGamepadElementB].cx;
        CGRect aNodeFrame2 = [VirtualGamepadLayout frameForElement:[draftProf elementForKey:kVirtualGamepadElementA] key:kVirtualGamepadElementA inSafeBounds:editorSafe];
        LayoutMockTouch *soloDrag = [LayoutMockTouch new];
        soloDrag.view = editor;
        soloDrag.point = CGPointMake(CGRectGetMidX(aNodeFrame2), CGRectGetMidY(aNodeFrame2));
        editor.groupABXYDrag = NO;
        [editor touchesBegan:(id)[NSSet setWithObject:soloDrag] withEvent:nil];
        soloDrag.point = CGPointMake(soloDrag.point.x - 30.0, soloDrag.point.y);
        [editor touchesMoved:(id)[NSSet setWithObject:soloDrag] withEvent:nil];
        [editor touchesEnded:(id)[NSSet setWithObject:soloDrag] withEvent:nil];
        Require([draftProf elementForKey:kVirtualGamepadElementA].cx < aAfterGroup - 0.01 &&
                NearEqual([draftProf elementForKey:kVirtualGamepadElementB].cx, bAfterGroup, 1e-4),
                @"Individual drag must move only selected ABXY button when groupABXYDrag is NO");

        // Verify editor auto-switches profile badge and activeOrientation when resized (rotated) during editing
        VirtualGamepadOrientation origEditorOrient = editor.activeOrientation;
        CGRect origEditorFrame = editor.frame;
        editor.frame = (origEditorOrient == VirtualGamepadOrientationPortrait)
            ? CGRectMake(0, 0, 844, 390)
            : CGRectMake(0, 0, 390, 844);
        [editor setNeedsLayout];
        [editor layoutIfNeeded];
        Require(editor.activeOrientation != origEditorOrient,
                @"Resizing editor across portrait/landscape must auto-switch activeOrientation");
        editor.frame = origEditorFrame;
        [editor setNeedsLayout];
        [editor layoutIfNeeded];
        Require(editor.activeOrientation == origEditorOrient,
                @"Restoring editor frame must switch activeOrientation back");

        // Cancel discards draft and restores stream interaction
        [controller cancelEditingGamepadLayout];
        [controller.view layoutIfNeeded];
        Require(!controller.isEditingGamepadLayout && !overlay.hidden,
                @"Canceling editor must exit edit mode and restore live overlay");
        Require(stream.userInteractionEnabled && scrollView.userInteractionEnabled,
                @"Canceling editor must restore _streamView and _scrollView userInteractionEnabled");
        Require([osc isElementVisibleForKey:kVirtualGamepadElementDpad],
                @"Canceling editor must NOT apply discarded Minimal preset");

        // Verify OSC level promotion on Save from Simple (2) and Auto (1), while Cancel preserves Simple (Important #3)
        [data saveLiveControls:@(OnScreenControlsLevelSimple) statistics:nil];
        [controller applyLiveSettings];
        Require([stream getCurrentOscState] == OnScreenControlsLevelSimple, @"Precondition: OSC should be Simple");
        [controller beginEditingGamepadLayout];
        [controller cancelEditingGamepadLayout];
        Require([stream getCurrentOscState] == OnScreenControlsLevelSimple,
                @"Canceling editor under Simple must preserve Simple OSC level");

        [controller beginEditingGamepadLayout];
        [controller.view layoutIfNeeded];
        editor = [(id)controller valueForKey:@"_layoutEditorView"];
        [editor applyPreset:VirtualGamepadPresetCompact];
        [editor selectElementKey:kVirtualGamepadElementB];
        VirtualGamepadProfile *saveDraft = [editor.draftLayout profileForOrientation:editor.activeOrientation];
        [saveDraft elementForKey:kVirtualGamepadElementB].scale = 1.55;
        [saveDraft elementForKey:kVirtualGamepadElementX].visible = NO;
        if (editor.onSave) {
            editor.onSave([editor.draftLayout copy]);
        }
        [controller.view layoutIfNeeded];
        Require(!controller.isEditingGamepadLayout && !overlay.hidden,
                @"Saving editor must close editor and restore live overlay");
        Require(stream.userInteractionEnabled && scrollView.userInteractionEnabled,
                @"Saving editor must restore _streamView and _scrollView userInteractionEnabled");
        id<LayoutCheckDataManager> freshDataAfterSimple = [NSClassFromString(@"DataManager") new];
        Require([stream getCurrentOscState] == OnScreenControlsLevelFull &&
                [[[freshDataAfterSimple getSettings] valueForKey:@"onscreenControls"] integerValue] == OnScreenControlsLevelFull,
                @"Saving custom layout under Simple must promote OSC level to Full so all customized controls appear");
        Require(![osc isElementVisibleForKey:kVirtualGamepadElementX] &&
                [osc isElementVisibleForKey:kVirtualGamepadElementLS],
                @"Promoted Full layout must hide X and display customized LS immediately");

        // Also verify promotion from Auto (1) -> Full (3) on Save
        [data saveLiveControls:@(OnScreenControlsLevelAuto) statistics:nil];
        [controller applyLiveSettings];
        [controller beginEditingGamepadLayout];
        [controller.view layoutIfNeeded];
        editor = [(id)controller valueForKey:@"_layoutEditorView"];
        if (editor.onSave) {
            editor.onSave([editor.draftLayout copy]);
        }
        [controller.view layoutIfNeeded];
        id<LayoutCheckDataManager> freshDataAfterAuto = [NSClassFromString(@"DataManager") new];
        Require([stream getCurrentOscState] == OnScreenControlsLevelFull &&
                [[[freshDataAfterAuto getSettings] valueForKey:@"onscreenControls"] integerValue] == OnScreenControlsLevelFull,
                @"Saving custom layout under Auto must promote OSC level to Full");
        VirtualGamepadLayout *reloaded = [[VirtualGamepadLayoutStore sharedStore] loadLayout];
        VirtualGamepadProfile *reloadedProf = [reloaded profileForOrientation:osc.activeOrientation];
        Require(![reloadedProf elementForKey:kVirtualGamepadElementX].visible &&
                NearEqual([reloadedProf elementForKey:kVirtualGamepadElementB].scale, 1.55, 1e-2),
                @"Saved layout changes must persist in VirtualGamepadLayoutStore");

        // 4. Verify bilingual localization strings exist in main bundle
        NSBundle *mainBundle = NSBundle.mainBundle;
        NSString *enPath = [mainBundle pathForResource:@"en" ofType:@"lproj"];
        NSString *zhPath = [mainBundle pathForResource:@"zh-Hans" ofType:@"lproj"];
        NSBundle *enBundle = enPath ? [NSBundle bundleWithPath:enPath] : nil;
        NSBundle *zhBundle = zhPath ? [NSBundle bundleWithPath:zhPath] : nil;
        NSString *enTitle = [enBundle localizedStringForKey:@"gamepad.layout.customize" value:@"" table:@"StreamTarget"];
        NSString *zhTitle = [zhBundle localizedStringForKey:@"gamepad.layout.customize" value:@"" table:@"StreamTarget"];
        Require([enTitle isEqualToString:@"Customize Gamepad Layout"],
                [NSString stringWithFormat:@"Expected en title 'Customize Gamepad Layout', got '%@'", enTitle]);
        Require([zhTitle isEqualToString:@"自定义手柄布局"],
                [NSString stringWithFormat:@"Expected zh-Hans title '自定义手柄布局', got '%@'", zhTitle]);

        puts("PR2 Check 3 passed: hidden control exclusion, multi-instance rotation, Guide button, editor Cancel/Save, and bilingual strings.");
    } @finally {
        [controller cancelEditingGamepadLayout];
        [[VirtualGamepadLayoutStore sharedStore] saveLayout:savedLayout];
        [stream applyVirtualGamepadLayout:savedLayout];
        [stream cancelTouchInput];
        [data saveLiveControls:savedControls statistics:nil];
        [data saveTouchMode:savedTouchMode];
        [controller applyLiveSettings];
    }
}

__attribute__((constructor)) static void StartVirtualGamepadLayoutCheck(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            OnMain(^{
                CheckSchemaRoundTripAndFallback();
                CheckPresetsAndSafeAreaClamping();
                CheckRuntimeControlsHiddenExclusionAndEditor();
            });
            fflush(stdout);
            _exit(0);
        } @catch (NSException *exception) {
            fprintf(stderr, "VirtualGamepadLayoutCheck failed: %s\n", exception.description.UTF8String);
            fflush(stderr);
            _exit(1);
        }
    });
}
