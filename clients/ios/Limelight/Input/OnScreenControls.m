//
//  OnScreenControls.m
//  Moonlight
//
//  Created by Diego Waxemberg on 12/28/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "OnScreenControls.h"
#import "StreamView.h"
#import "ControllerSupport.h"
#import "Controller.h"
#include "Limelight.h"
#import <QuartzCore/QuartzCore.h>

static const CGFloat kDeadZonePadding = 15.0;
static const double kStickClickRateMs = 100.0;
static const float kStickDeadZone = 0.1f;
static const CGFloat kStickInnerRatio = 0.60;
static const CGFloat kSeparateControlsTopInset = 64.0;

@implementation OnScreenControls {
    CALayer* _aButton;
    CALayer* _bButton;
    CALayer* _xButton;
    CALayer* _yButton;
    CALayer* _upButton;
    CALayer* _downButton;
    CALayer* _leftButton;
    CALayer* _rightButton;
    CALayer* _leftStickBackground;
    CALayer* _leftStick;
    CALayer* _rightStickBackground;
    CALayer* _rightStick;
    CALayer* _startButton;
    CALayer* _selectButton;
    CALayer* _r1Button;
    CALayer* _r2Button;
    CALayer* _r3Button;
    CALayer* _l1Button;
    CALayer* _l2Button;
    CALayer* _l3Button;
    CALayer* _guideButton;

    UITouch* _aTouch;
    UITouch* _bTouch;
    UITouch* _xTouch;
    UITouch* _yTouch;
    UITouch* _dpadTouch;
    UITouch* _lsTouch;
    UITouch* _rsTouch;
    UITouch* _startTouch;
    UITouch* _selectTouch;
    UITouch* _r1Touch;
    UITouch* _r2Touch;
    UITouch* _r3Touch;
    UITouch* _l1Touch;
    UITouch* _l2Touch;
    UITouch* _l3Touch;
    UITouch* _guideTouch;

    NSDate* l3TouchStart;
    NSDate* r3TouchStart;

    BOOL l3Set;
    BOOL r3Set;

    CGRect _controlArea;
    __weak UIView* _view;
    CGRect _lastBounds;
    UIEdgeInsets _lastInsets;
    OnScreenControlsLevel _level;
    BOOL _visible;

    VirtualGamepadLayout *_layout;
    VirtualGamepadOrientation _activeOrientation;

    CGPoint _lsCenter;
    CGFloat _lsOuterSize;
    CGFloat _lsInnerSize;
    CGPoint _rsCenter;
    CGFloat _rsOuterSize;
    CGFloat _rsInnerSize;

    __weak ControllerSupport *_controllerSupport;
    Controller *_controller;
    NSMutableArray* _deadTouches;
    BOOL _swapABXY;
}

+ (UIImage *)guideButtonImage {
    static UIImage *cachedImage = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGSize size = CGSizeMake(80.0, 80.0);
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.opaque = NO;
        format.scale = 3.0;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
        cachedImage = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull rendererContext) {
            CGRect bounds = CGRectMake(3.0, 3.0, size.width - 6.0, size.height - 6.0);
            UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:bounds];
            [[UIColor colorWithWhite:0.12 alpha:0.78] setFill];
            [circle fill];
            [[UIColor colorWithWhite:1.0 alpha:0.72] setStroke];
            circle.lineWidth = 3.0;
            [circle stroke];

            UIImage *symbol = nil;
            if (@available(iOS 13.0, tvOS 13.0, *)) {
                UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:30.0 weight:UIImageSymbolWeightSemibold];
                symbol = [[UIImage systemImageNamed:@"gamecontroller.fill" withConfiguration:config]
                          imageWithTintColor:[UIColor colorWithWhite:1.0 alpha:0.95]
                          renderingMode:UIImageRenderingModeAlwaysOriginal];
            }
            if (symbol != nil) {
                CGSize symSize = symbol.size;
                CGFloat maxSide = 40.0;
                CGFloat scale = MIN(maxSide / MAX(1.0, symSize.width), maxSide / MAX(1.0, symSize.height));
                CGSize drawSize = CGSizeMake(symSize.width * scale, symSize.height * scale);
                CGRect drawRect = CGRectMake((size.width - drawSize.width) * 0.5,
                                             (size.height - drawSize.height) * 0.5,
                                             drawSize.width,
                                             drawSize.height);
                [symbol drawInRect:drawRect];
            } else {
                NSDictionary *attrs = @{
                    NSFontAttributeName: [UIFont boldSystemFontOfSize:30.0],
                    NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.95],
                };
                NSString *glyph = @"G";
                CGSize textSize = [glyph sizeWithAttributes:attrs];
                [glyph drawAtPoint:CGPointMake((size.width - textSize.width) * 0.5,
                                               (size.height - textSize.height) * 0.5)
                    withAttributes:attrs];
            }
        }];
    });
    return cachedImage;
}

+ (NSString *)effectiveLayoutKeyForElementKey:(NSString *)key swapABXY:(BOOL)swapABXY {
    if (!swapABXY) {
        return key;
    }
    if ([key isEqualToString:kVirtualGamepadElementA]) return kVirtualGamepadElementB;
    if ([key isEqualToString:kVirtualGamepadElementB]) return kVirtualGamepadElementA;
    if ([key isEqualToString:kVirtualGamepadElementX]) return kVirtualGamepadElementY;
    if ([key isEqualToString:kVirtualGamepadElementY]) return kVirtualGamepadElementX;
    return key;
}

- (id) initWithView:(UIView*)view controllerSup:(ControllerSupport*)controllerSupport streamConfig:(StreamConfiguration*)streamConfig {
    self = [super init];
    if (self) {
        _view = view;
        _controllerSupport = controllerSupport;
        _controller = [controllerSupport getOscController];
        _deadTouches = [[NSMutableArray alloc] init];
        _swapABXY = streamConfig.swapABXYButtons;
        _lastBounds = CGRectNull;
        _lastInsets = UIEdgeInsetsZero;
        _layout = [[VirtualGamepadLayoutStore sharedStore] loadLayout];
        _activeOrientation = [VirtualGamepadLayout orientationForSize:view.bounds.size];

        _aButton = [CALayer layer];
        _bButton = [CALayer layer];
        _xButton = [CALayer layer];
        _yButton = [CALayer layer];
        _upButton = [CALayer layer];
        _downButton = [CALayer layer];
        _leftButton = [CALayer layer];
        _rightButton = [CALayer layer];
        _l1Button = [CALayer layer];
        _r1Button = [CALayer layer];
        _l2Button = [CALayer layer];
        _r2Button = [CALayer layer];
        _l3Button = [CALayer layer];
        _r3Button = [CALayer layer];
        _startButton = [CALayer layer];
        _selectButton = [CALayer layer];
        _guideButton = [CALayer layer];
        _leftStickBackground = [CALayer layer];
        _rightStickBackground = [CALayer layer];
        _leftStick = [CALayer layer];
        _rightStick = [CALayer layer];

        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(handleStoredLayoutDidChange:)
                                                   name:VirtualGamepadLayoutDidChangeNotification
                                                 object:[VirtualGamepadLayoutStore sharedStore]];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)handleStoredLayoutDidChange:(NSNotification *)notification {
    (void)notification;
    if (NSThread.isMainThread) {
        [self reloadLayout];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self reloadLayout];
        });
    }
}

- (VirtualGamepadLayout *)layout {
    return _layout;
}

- (void)setLayout:(VirtualGamepadLayout *)layout {
    [self applyLayout:layout];
}

- (CGRect)controlArea {
    return _controlArea;
}

- (VirtualGamepadOrientation)activeOrientation {
    return _activeOrientation;
}

- (BOOL)swapABXY {
    return _swapABXY;
}

- (void)applyLayout:(VirtualGamepadLayout *)layout {
    VirtualGamepadLayout *next = layout ? [layout copy] : [VirtualGamepadLayout defaultLayout];
    [self cancelTouches];
    _layout = next;
    if (_visible) {
        [self updateControls];
    }
}

- (void)reloadLayout {
    [self applyLayout:[[VirtualGamepadLayoutStore sharedStore] loadLayout]];
}

- (void) show {
    _visible = YES;
    _lastBounds = CGRectNull;

    [self layoutControls];
}

- (void)cancelTouches {
    NSMutableSet *touches = [NSMutableSet setWithArray:_deadTouches];
    UITouch *active[] = {_aTouch, _bTouch, _xTouch, _yTouch, _dpadTouch, _lsTouch, _rsTouch,
        _startTouch, _selectTouch, _r1Touch, _r2Touch, _r3Touch, _l1Touch, _l2Touch, _l3Touch, _guideTouch};
    for (NSUInteger i = 0; i < sizeof(active) / sizeof(*active); i++) {
        if (active[i]) [touches addObject:active[i]];
    }
    [self handleTouchCancelledEvent:touches];
    if (l3Set || r3Set) {
        [_controllerSupport clearButtonFlag:_controller flags:LS_CLK_FLAG | RS_CLK_FLAG];
        [_controllerSupport updateFinished:_controller];
        l3Set = r3Set = NO;
        _l3Button.borderWidth = 0.0f;
        _r3Button.borderWidth = 0.0f;
    }
}

- (void)setView:(UIView *)view {
    if (_view == view) return;
    [self cancelTouches];
    [self hideAllControls];
    _view = view;
    _lastBounds = CGRectNull;
    [self layoutControls];
}

- (void)setSeparateControlsSurface:(BOOL)separateControlsSurface {
    if (_separateControlsSurface == separateControlsSurface) {
        return;
    }
    _separateControlsSurface = separateControlsSurface;
    _lastBounds = CGRectNull;
    [self layoutControls];
}

- (void)layoutControls {
    if (_view == nil) {
        return;
    }
    CGRect bounds = _view.bounds;
    UIEdgeInsets insets = _view.safeAreaInsets;
    if (CGRectEqualToRect(bounds, _lastBounds) && UIEdgeInsetsEqualToEdgeInsets(insets, _lastInsets)) return;
    [self cancelTouches];
    _lastBounds = bounds;
    _lastInsets = insets;
    _activeOrientation = [VirtualGamepadLayout orientationForSize:bounds.size];
    _controlArea = UIEdgeInsetsInsetRect(bounds, insets);
    if (_separateControlsSurface) {
        // Keep the settings entry clear of the shoulder buttons in the separate controls region.
        _controlArea.origin.y += kSeparateControlsTopInset;
        _controlArea.size.height = MAX(0.0, _controlArea.size.height - kSeparateControlsTopInset);
    }
    if (_visible) {
        [self updateControls];
    }
}

- (void) setLevel:(OnScreenControlsLevel)level {
    if (_level != level) [self cancelTouches];
    _level = level;

    // Only update controls if we're showing, otherwise show will do it for us.
    if (_visible) {
        [self updateControls];
    }
}

- (OnScreenControlsLevel) getLevel {
    return _level;
}

- (BOOL)levelAllowsElementKey:(NSString *)key forcedVisible:(BOOL *)forcedVisible {
    if (forcedVisible) *forcedVisible = NO;
    switch (_level) {
        case OnScreenControlsLevelOff:
            return NO;
        case OnScreenControlsLevelFull:
            return YES;
        case OnScreenControlsLevelSimple:
            return [key isEqualToString:kVirtualGamepadElementDpad] ||
                [key isEqualToString:kVirtualGamepadElementA] ||
                [key isEqualToString:kVirtualGamepadElementB] ||
                [key isEqualToString:kVirtualGamepadElementX] ||
                [key isEqualToString:kVirtualGamepadElementY] ||
                [key isEqualToString:kVirtualGamepadElementStart] ||
                [key isEqualToString:kVirtualGamepadElementSelect] ||
                [key isEqualToString:kVirtualGamepadElementGuide];
        case OnScreenControlsLevelAutoGCGamepad:
            return [key isEqualToString:kVirtualGamepadElementL2] ||
                [key isEqualToString:kVirtualGamepadElementR2] ||
                [key isEqualToString:kVirtualGamepadElementLS] ||
                [key isEqualToString:kVirtualGamepadElementRS] ||
                [key isEqualToString:kVirtualGamepadElementStart] ||
                [key isEqualToString:kVirtualGamepadElementSelect];
        case OnScreenControlsLevelAutoGCExtendedGamepad:
            if ([key isEqualToString:kVirtualGamepadElementL3] ||
                [key isEqualToString:kVirtualGamepadElementR3]) {
                if (forcedVisible) *forcedVisible = YES;
                return YES;
            }
            return [key isEqualToString:kVirtualGamepadElementStart] ||
                [key isEqualToString:kVirtualGamepadElementSelect];
        case OnScreenControlsLevelAutoGCExtendedGamepadWithStickButtons:
            return [key isEqualToString:kVirtualGamepadElementStart] ||
                [key isEqualToString:kVirtualGamepadElementSelect];
        default:
            return NO;
    }
}

- (BOOL)shouldRenderElementKey:(NSString *)key inProfile:(VirtualGamepadProfile *)profile {
    if (profile == nil) return NO;
    BOOL forcedVisible = NO;
    if (![self levelAllowsElementKey:key forcedVisible:&forcedVisible]) {
        return NO;
    }
    NSString *layoutKey = [OnScreenControls effectiveLayoutKeyForElementKey:key swapABXY:_swapABXY];
    VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
    if (elem == nil) {
        return NO;
    }
    return forcedVisible ? YES : elem.visible;
}

- (void)hideLayer:(CALayer *)layer {
    [layer removeFromSuperlayer];
    layer.frame = CGRectZero;
}

- (void)hideAllControls {
    CALayer *allLayers[] = {
        _aButton, _bButton, _xButton, _yButton,
        _upButton, _downButton, _leftButton, _rightButton,
        _startButton, _selectButton, _guideButton,
        _l1Button, _r1Button, _l2Button, _r2Button,
        _l3Button, _r3Button,
        _leftStickBackground, _leftStick,
        _rightStickBackground, _rightStick
    };
    for (NSUInteger i = 0; i < sizeof(allLayers) / sizeof(*allLayers); i++) {
        [self hideLayer:allLayers[i]];
    }
    _lsCenter = CGPointZero;
    _lsOuterSize = 0.0;
    _lsInnerSize = 0.0;
    _rsCenter = CGPointZero;
    _rsOuterSize = 0.0;
    _rsInnerSize = 0.0;
}

- (void)applyButtonLayer:(CALayer *)layer
              elementKey:(NSString *)key
               imageName:(NSString *)imageName
                   image:(UIImage *)directImage
                 profile:(VirtualGamepadProfile *)profile
                circular:(BOOL)circular
             activeState:(BOOL)activeState {
    if (![self shouldRenderElementKey:key inProfile:profile]) {
        [self hideLayer:layer];
        return;
    }
    NSString *layoutKey = [OnScreenControls effectiveLayoutKeyForElementKey:key swapABXY:_swapABXY];
    VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
    CGRect frame = [VirtualGamepadLayout frameForElement:elem key:layoutKey inSafeBounds:_controlArea];
    if (CGRectIsEmpty(frame)) {
        [self hideLayer:layer];
        return;
    }
    UIImage *img = directImage ?: [UIImage imageNamed:imageName];
    layer.contents = (id)img.CGImage;
    layer.contentsGravity = kCAGravityResizeAspect;
    layer.frame = frame;
    layer.opacity = (float)[elem effectiveOpacityWithGlobalOpacity:profile.globalOpacity];
    if (circular) {
        layer.cornerRadius = frame.size.width * 0.5;
        layer.borderColor = [UIColor colorWithRed:15.f/255 green:160.f/255 blue:40.f/255 alpha:1.f].CGColor;
        layer.borderWidth = activeState ? 2.0f : 0.0f;
    }
    if (layer.superlayer != _view.layer) {
        [_view.layer addSublayer:layer];
    }
}

- (void)applyDpadWithProfile:(VirtualGamepadProfile *)profile {
    if (![self shouldRenderElementKey:kVirtualGamepadElementDpad inProfile:profile]) {
        [self hideLayer:_upButton];
        [self hideLayer:_downButton];
        [self hideLayer:_leftButton];
        [self hideLayer:_rightButton];
        return;
    }
    VirtualGamepadElementLayout *elem = [profile elementForKey:kVirtualGamepadElementDpad];
    CGRect dpadFrame = [VirtualGamepadLayout frameForElement:elem key:kVirtualGamepadElementDpad inSafeBounds:_controlArea];
    if (CGRectIsEmpty(dpadFrame)) {
        [self hideLayer:_upButton];
        [self hideLayer:_downButton];
        [self hideLayer:_leftButton];
        [self hideLayer:_rightButton];
        return;
    }

    CGFloat side = MIN(dpadFrame.size.width, dpadFrame.size.height);
    CGFloat midX = CGRectGetMidX(dpadFrame);
    CGFloat midY = CGRectGetMidY(dpadFrame);
    CGFloat armLong = side * 0.395;
    CGFloat armShort = side * 0.318;
    CGFloat gap = side * 0.105;
    float opacity = (float)[elem effectiveOpacityWithGlobalOpacity:profile.globalOpacity];

    _upButton.contents = (id)[UIImage imageNamed:@"UpButton"].CGImage;
    _upButton.contentsGravity = kCAGravityResizeAspect;
    _upButton.frame = CGRectMake(midX - armShort * 0.5, midY - gap - armLong, armShort, armLong);
    _upButton.opacity = opacity;

    _downButton.contents = (id)[UIImage imageNamed:@"DownButton"].CGImage;
    _downButton.contentsGravity = kCAGravityResizeAspect;
    _downButton.frame = CGRectMake(midX - armShort * 0.5, midY + gap, armShort, armLong);
    _downButton.opacity = opacity;

    _leftButton.contents = (id)[UIImage imageNamed:@"LeftButton"].CGImage;
    _leftButton.contentsGravity = kCAGravityResizeAspect;
    _leftButton.frame = CGRectMake(midX - gap - armLong, midY - armShort * 0.5, armLong, armShort);
    _leftButton.opacity = opacity;

    _rightButton.contents = (id)[UIImage imageNamed:@"RightButton"].CGImage;
    _rightButton.contentsGravity = kCAGravityResizeAspect;
    _rightButton.frame = CGRectMake(midX + gap, midY - armShort * 0.5, armLong, armShort);
    _rightButton.opacity = opacity;

    CALayer *dpadLayers[] = {_upButton, _downButton, _leftButton, _rightButton};
    for (NSUInteger i = 0; i < 4; i++) {
        if (dpadLayers[i].superlayer != _view.layer) {
            [_view.layer addSublayer:dpadLayers[i]];
        }
    }
}

- (void)applyStickWithKey:(NSString *)key
                  bgLayer:(CALayer *)bgLayer
                knobLayer:(CALayer *)knobLayer
                centerOut:(CGPoint *)centerOut
             outerSizeOut:(CGFloat *)outerSizeOut
             innerSizeOut:(CGFloat *)innerSizeOut
                  profile:(VirtualGamepadProfile *)profile {
    if (![self shouldRenderElementKey:key inProfile:profile]) {
        [self hideLayer:bgLayer];
        [self hideLayer:knobLayer];
        *centerOut = CGPointZero;
        *outerSizeOut = 0.0;
        *innerSizeOut = 0.0;
        return;
    }
    VirtualGamepadElementLayout *elem = [profile elementForKey:key];
    CGRect outerFrame = [VirtualGamepadLayout frameForElement:elem key:key inSafeBounds:_controlArea];
    if (CGRectIsEmpty(outerFrame)) {
        [self hideLayer:bgLayer];
        [self hideLayer:knobLayer];
        *centerOut = CGPointZero;
        *outerSizeOut = 0.0;
        *innerSizeOut = 0.0;
        return;
    }
    CGFloat outerSize = MIN(outerFrame.size.width, outerFrame.size.height);
    CGFloat innerSize = outerSize * kStickInnerRatio;
    CGPoint center = CGPointMake(CGRectGetMidX(outerFrame), CGRectGetMidY(outerFrame));
    float opacity = (float)[elem effectiveOpacityWithGlobalOpacity:profile.globalOpacity];

    *centerOut = center;
    *outerSizeOut = outerSize;
    *innerSizeOut = innerSize;

    bgLayer.contents = (id)[UIImage imageNamed:@"StickOuter"].CGImage;
    bgLayer.contentsGravity = kCAGravityResizeAspect;
    bgLayer.frame = CGRectMake(center.x - outerSize * 0.5, center.y - outerSize * 0.5, outerSize, outerSize);
    bgLayer.opacity = opacity;

    knobLayer.contents = (id)[UIImage imageNamed:@"StickInner"].CGImage;
    knobLayer.contentsGravity = kCAGravityResizeAspect;
    knobLayer.frame = CGRectMake(center.x - innerSize * 0.5, center.y - innerSize * 0.5, innerSize, innerSize);
    knobLayer.opacity = opacity;

    if (bgLayer.superlayer != _view.layer) {
        [_view.layer addSublayer:bgLayer];
    }
    if (knobLayer.superlayer != _view.layer) {
        [_view.layer addSublayer:knobLayer];
    }
}

- (void) updateControls {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    if (_level == OnScreenControlsLevelOff || _view == nil || CGRectIsEmpty(_controlArea)) {
        [self hideAllControls];
        [CATransaction commit];
        return;
    }

    if (_layout == nil) {
        _layout = [[VirtualGamepadLayoutStore sharedStore] loadLayout];
    }
    VirtualGamepadProfile *profile = [_layout profileForOrientation:_activeOrientation];

    [self applyButtonLayer:_aButton elementKey:kVirtualGamepadElementA imageName:@"AButton" image:nil profile:profile circular:NO activeState:NO];
    [self applyButtonLayer:_bButton elementKey:kVirtualGamepadElementB imageName:@"BButton" image:nil profile:profile circular:NO activeState:NO];
    [self applyButtonLayer:_xButton elementKey:kVirtualGamepadElementX imageName:@"XButton" image:nil profile:profile circular:NO activeState:NO];
    [self applyButtonLayer:_yButton elementKey:kVirtualGamepadElementY imageName:@"YButton" image:nil profile:profile circular:NO activeState:NO];

    [self applyDpadWithProfile:profile];

    [self applyButtonLayer:_startButton elementKey:kVirtualGamepadElementStart imageName:@"StartButton" image:nil profile:profile circular:NO activeState:NO];
    [self applyButtonLayer:_selectButton elementKey:kVirtualGamepadElementSelect imageName:@"SelectButton" image:nil profile:profile circular:NO activeState:NO];
    [self applyButtonLayer:_guideButton elementKey:kVirtualGamepadElementGuide imageName:nil image:[OnScreenControls guideButtonImage] profile:profile circular:NO activeState:NO];

    [self applyButtonLayer:_l1Button elementKey:kVirtualGamepadElementL1 imageName:@"L1" image:nil profile:profile circular:NO activeState:NO];
    [self applyButtonLayer:_r1Button elementKey:kVirtualGamepadElementR1 imageName:@"R1" image:nil profile:profile circular:NO activeState:NO];
    [self applyButtonLayer:_l2Button elementKey:kVirtualGamepadElementL2 imageName:@"L2" image:nil profile:profile circular:NO activeState:NO];
    [self applyButtonLayer:_r2Button elementKey:kVirtualGamepadElementR2 imageName:@"R2" image:nil profile:profile circular:NO activeState:NO];

    [self applyButtonLayer:_l3Button elementKey:kVirtualGamepadElementL3 imageName:@"L3" image:nil profile:profile circular:YES activeState:l3Set];
    [self applyButtonLayer:_r3Button elementKey:kVirtualGamepadElementR3 imageName:@"R3" image:nil profile:profile circular:YES activeState:r3Set];

    [self applyStickWithKey:kVirtualGamepadElementLS
                    bgLayer:_leftStickBackground
                  knobLayer:_leftStick
                  centerOut:&_lsCenter
               outerSizeOut:&_lsOuterSize
               innerSizeOut:&_lsInnerSize
                    profile:profile];

    [self applyStickWithKey:kVirtualGamepadElementRS
                    bgLayer:_rightStickBackground
                  knobLayer:_rightStick
                  centerOut:&_rsCenter
               outerSizeOut:&_rsOuterSize
               innerSizeOut:&_rsInnerSize
                    profile:profile];

    [CATransaction commit];
}

- (CGRect)dpadBoundingFrame {
    if (_upButton.superlayer == nil || _downButton.superlayer == nil ||
        _leftButton.superlayer == nil || _rightButton.superlayer == nil) {
        return CGRectZero;
    }
    CGRect frame = CGRectUnion(_upButton.frame, _downButton.frame);
    frame = CGRectUnion(frame, _leftButton.frame);
    frame = CGRectUnion(frame, _rightButton.frame);
    return frame;
}

- (CGRect)frameForElementKey:(NSString *)key {
    if ([key isEqualToString:kVirtualGamepadElementDpad]) return [self dpadBoundingFrame];
    if ([key isEqualToString:kVirtualGamepadElementA]) return _aButton.superlayer ? _aButton.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementB]) return _bButton.superlayer ? _bButton.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementX]) return _xButton.superlayer ? _xButton.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementY]) return _yButton.superlayer ? _yButton.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementLS]) return _leftStickBackground.superlayer ? _leftStickBackground.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementRS]) return _rightStickBackground.superlayer ? _rightStickBackground.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementL1]) return _l1Button.superlayer ? _l1Button.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementR1]) return _r1Button.superlayer ? _r1Button.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementL2]) return _l2Button.superlayer ? _l2Button.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementR2]) return _r2Button.superlayer ? _r2Button.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementL3]) return _l3Button.superlayer ? _l3Button.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementR3]) return _r3Button.superlayer ? _r3Button.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementStart]) return _startButton.superlayer ? _startButton.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementSelect]) return _selectButton.superlayer ? _selectButton.frame : CGRectZero;
    if ([key isEqualToString:kVirtualGamepadElementGuide]) return _guideButton.superlayer ? _guideButton.frame : CGRectZero;
    return CGRectZero;
}

- (BOOL)isElementVisibleForKey:(NSString *)key {
    return !CGRectIsEmpty([self frameForElementKey:key]);
}

#pragma mark - Hit-Testing & Stick Math

- (BOOL)hitTestLayer:(CALayer *)layer atPoint:(CGPoint)point padding:(CGFloat)padding {
    if (layer.superlayer == nil || CGRectIsEmpty(layer.frame)) {
        return NO;
    }
    CGRect hitFrame = CGRectInset(layer.frame, -padding, -padding);
    return CGRectContainsPoint(hitFrame, point);
}

- (BOOL)hitTestLeftStickAtPoint:(CGPoint)point {
    if (_leftStickBackground.superlayer == nil && _leftStick.superlayer == nil) {
        return NO;
    }
    CGRect leftFrame = CGRectIsEmpty(_leftStickBackground.frame) ? _leftStick.frame : _leftStickBackground.frame;
    if (CGRectIsEmpty(leftFrame)) {
        return NO;
    }
    CGRect expanded = CGRectInset(leftFrame, -kDeadZonePadding, -kDeadZonePadding);
    if (!CGRectContainsPoint(expanded, point)) {
        return NO;
    }
    if (_rightStickBackground.superlayer != nil && !CGRectIsEmpty(_rightStickBackground.frame)) {
        CGRect rightExpanded = CGRectInset(_rightStickBackground.frame, -kDeadZonePadding, -kDeadZonePadding);
        if (CGRectContainsPoint(rightExpanded, point)) {
            CGFloat leftDist = hypot(point.x - _lsCenter.x, point.y - _lsCenter.y);
            CGFloat rightDist = hypot(point.x - _rsCenter.x, point.y - _rsCenter.y);
            return leftDist <= rightDist;
        }
    }
    return YES;
}

- (BOOL)hitTestRightStickAtPoint:(CGPoint)point {
    if (_rightStickBackground.superlayer == nil && _rightStick.superlayer == nil) {
        return NO;
    }
    CGRect rightFrame = CGRectIsEmpty(_rightStickBackground.frame) ? _rightStick.frame : _rightStickBackground.frame;
    if (CGRectIsEmpty(rightFrame)) {
        return NO;
    }
    CGRect expanded = CGRectInset(rightFrame, -kDeadZonePadding, -kDeadZonePadding);
    if (!CGRectContainsPoint(expanded, point)) {
        return NO;
    }
    if (_leftStickBackground.superlayer != nil && !CGRectIsEmpty(_leftStickBackground.frame)) {
        CGRect leftExpanded = CGRectInset(_leftStickBackground.frame, -kDeadZonePadding, -kDeadZonePadding);
        if (CGRectContainsPoint(leftExpanded, point)) {
            CGFloat leftDist = hypot(point.x - _lsCenter.x, point.y - _lsCenter.y);
            CGFloat rightDist = hypot(point.x - _rsCenter.x, point.y - _rsCenter.y);
            return rightDist < leftDist;
        }
    }
    return YES;
}

- (BOOL)updateLeftStickForPoint:(CGPoint)touchLocation {
    CGFloat halfOuter = _lsOuterSize * 0.5;
    if (halfOuter <= 0.0) {
        return NO;
    }
    CGFloat xLoc = MIN(MAX(touchLocation.x, _lsCenter.x - halfOuter), _lsCenter.x + halfOuter);
    CGFloat yLoc = MIN(MAX(touchLocation.y, _lsCenter.y - halfOuter), _lsCenter.y + halfOuter);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _leftStick.frame = CGRectMake(xLoc - _lsInnerSize * 0.5, yLoc - _lsInnerSize * 0.5, _lsInnerSize, _lsInnerSize);
    [CATransaction commit];

    float xStickVal = (float)((xLoc - _lsCenter.x) / halfOuter);
    float yStickVal = (float)((yLoc - _lsCenter.y) / halfOuter);

    if (fabsf(xStickVal) < kStickDeadZone) xStickVal = 0;
    if (fabsf(yStickVal) < kStickDeadZone) yStickVal = 0;

    [_controllerSupport updateLeftStick:_controller x:0x7FFE * xStickVal y:0x7FFE * -yStickVal];
    return YES;
}

- (BOOL)updateRightStickForPoint:(CGPoint)touchLocation {
    CGFloat halfOuter = _rsOuterSize * 0.5;
    if (halfOuter <= 0.0) {
        return NO;
    }
    CGFloat xLoc = MIN(MAX(touchLocation.x, _rsCenter.x - halfOuter), _rsCenter.x + halfOuter);
    CGFloat yLoc = MIN(MAX(touchLocation.y, _rsCenter.y - halfOuter), _rsCenter.y + halfOuter);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _rightStick.frame = CGRectMake(xLoc - _rsInnerSize * 0.5, yLoc - _rsInnerSize * 0.5, _rsInnerSize, _rsInnerSize);
    [CATransaction commit];

    float xStickVal = (float)((xLoc - _rsCenter.x) / halfOuter);
    float yStickVal = (float)((yLoc - _rsCenter.y) / halfOuter);

    if (fabsf(xStickVal) < kStickDeadZone) xStickVal = 0;
    if (fabsf(yStickVal) < kStickDeadZone) yStickVal = 0;

    [_controllerSupport updateRightStick:_controller x:0x7FFE * xStickVal y:0x7FFE * -yStickVal];
    return YES;
}

- (BOOL)ownsTouch:(UITouch *)touch {
    if (touch == nil) {
        return NO;
    }
    return touch == _aTouch ||
        touch == _bTouch ||
        touch == _xTouch ||
        touch == _yTouch ||
        touch == _dpadTouch ||
        touch == _lsTouch ||
        touch == _rsTouch ||
        touch == _startTouch ||
        touch == _selectTouch ||
        touch == _guideTouch ||
        touch == _r1Touch ||
        touch == _r2Touch ||
        touch == _r3Touch ||
        touch == _l1Touch ||
        touch == _l2Touch ||
        touch == _l3Touch ||
        [_deadTouches containsObject:touch];
}

- (BOOL)hasActiveInteractiveTouches {
    return _aTouch != nil ||
        _bTouch != nil ||
        _xTouch != nil ||
        _yTouch != nil ||
        _dpadTouch != nil ||
        _lsTouch != nil ||
        _rsTouch != nil ||
        _startTouch != nil ||
        _selectTouch != nil ||
        _guideTouch != nil ||
        _r1Touch != nil ||
        _r2Touch != nil ||
        _r3Touch != nil ||
        _l1Touch != nil ||
        _l2Touch != nil ||
        _l3Touch != nil;
}

- (BOOL)hasActiveTouches {
    return [self hasActiveInteractiveTouches] || _deadTouches.count > 0;
}

- (BOOL)isControlsSurfaceInteractive {
    if (!_visible || _level == OnScreenControlsLevelOff || _view == nil) {
        return NO;
    }
    if (_view.hidden || !_view.userInteractionEnabled || _view.alpha < 0.01) {
        return NO;
    }
    return YES;
}

- (BOOL)isPointOnInteractiveControl:(CGPoint)point {
    if (![self isControlsSurfaceInteractive]) {
        return NO;
    }
    CALayer *buttonLayers[] = {
        _aButton, _bButton, _xButton, _yButton,
        _upButton, _downButton, _leftButton, _rightButton,
        _startButton, _selectButton, _guideButton,
        _l1Button, _r1Button, _l2Button, _r2Button,
        _l3Button, _r3Button
    };
    for (NSUInteger i = 0; i < sizeof(buttonLayers) / sizeof(*buttonLayers); i++) {
        if ([self hitTestLayer:buttonLayers[i] atPoint:point padding:kDeadZonePadding]) {
            return YES;
        }
    }
    CGRect dpadFrame = [self dpadBoundingFrame];
    if (!CGRectIsEmpty(dpadFrame) && CGRectContainsPoint(CGRectInset(dpadFrame, -kDeadZonePadding, -kDeadZonePadding), point)) {
        return YES;
    }
    return [self hitTestLeftStickAtPoint:point] || [self hitTestRightStickAtPoint:point];
}

- (BOOL)isTouchOnInteractiveControl:(UITouch *)touch {
    if (touch == nil || _view == nil) {
        return NO;
    }
    if ([self ownsTouch:touch] && ![_deadTouches containsObject:touch]) {
        return YES;
    }
    if (![self isControlsSurfaceInteractive]) {
        return NO;
    }
    CGPoint location = [touch locationInView:_view];
    return [self isPointOnInteractiveControl:location];
}

- (BOOL)isPointInDeadZone:(CGPoint)point {
    if (![self isControlsSurfaceInteractive]) {
        return NO;
    }
    // Evaluate localized deadzones strictly from currently mounted (visible) controls.
    // Hidden controls have superlayer == nil and frame == CGRectZero, so they never contribute.
    CALayer *buttonLayers[] = {
        _aButton, _bButton, _xButton, _yButton,
        _upButton, _downButton, _leftButton, _rightButton,
        _startButton, _selectButton, _guideButton,
        _l1Button, _r1Button, _l2Button, _r2Button,
        _l3Button, _r3Button
    };
    for (NSUInteger i = 0; i < sizeof(buttonLayers) / sizeof(*buttonLayers); i++) {
        if ([self hitTestLayer:buttonLayers[i] atPoint:point padding:kDeadZonePadding]) {
            return YES;
        }
    }
    CGRect dpadFrame = [self dpadBoundingFrame];
    if (!CGRectIsEmpty(dpadFrame) && CGRectContainsPoint(CGRectInset(dpadFrame, -kDeadZonePadding, -kDeadZonePadding), point)) {
        return YES;
    }
    if (_leftStickBackground.superlayer != nil && !CGRectIsEmpty(_leftStickBackground.frame) &&
        CGRectContainsPoint(CGRectInset(_leftStickBackground.frame, -kDeadZonePadding, -kDeadZonePadding), point)) {
        return YES;
    }
    if (_rightStickBackground.superlayer != nil && !CGRectIsEmpty(_rightStickBackground.frame) &&
        CGRectContainsPoint(CGRectInset(_rightStickBackground.frame, -kDeadZonePadding, -kDeadZonePadding), point)) {
        return YES;
    }
    return NO;
}

- (BOOL)shouldClaimPoint:(CGPoint)point {
    if (![self isControlsSurfaceInteractive]) {
        return NO;
    }
    if ([self isPointOnInteractiveControl:point]) {
        return YES;
    }
    return [self isPointInDeadZone:point];
}

- (BOOL)shouldClaimTouch:(UITouch *)touch {
    if (touch == nil || _view == nil) {
        return NO;
    }
    if ([self ownsTouch:touch]) {
        return YES;
    }
    if (![self isControlsSurfaceInteractive]) {
        return NO;
    }
    CGPoint location = [touch locationInView:_view];
    return [self shouldClaimPoint:location];
}

#pragma mark - Touch Handling

- (BOOL) handleTouchMovedEvent:(NSSet *)touches {
    BOOL updated = NO;
    BOOL buttonTouch = NO;

    for (UITouch* touch in touches) {
        CGPoint touchLocation = [touch locationInView:_view];
        if (touch == _lsTouch) {
            if ([self updateLeftStickForPoint:touchLocation]) {
                updated = YES;
            } else {
                buttonTouch = YES;
            }
        } else if (touch == _rsTouch) {
            if ([self updateRightStickForPoint:touchLocation]) {
                updated = YES;
            } else {
                buttonTouch = YES;
            }
        } else if (touch == _dpadTouch) {
            [_controllerSupport clearButtonFlag:_controller
                                          flags:UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG];

            // Allow the user to slide their finger to another d-pad button
            if ([self hitTestLayer:_upButton atPoint:touchLocation padding:0]) {
                [_controllerSupport setButtonFlag:_controller flags:UP_FLAG];
                updated = YES;
            } else if ([self hitTestLayer:_downButton atPoint:touchLocation padding:0]) {
                [_controllerSupport setButtonFlag:_controller flags:DOWN_FLAG];
                updated = YES;
            } else if ([self hitTestLayer:_leftButton atPoint:touchLocation padding:0]) {
                [_controllerSupport setButtonFlag:_controller flags:LEFT_FLAG];
                updated = YES;
            } else if ([self hitTestLayer:_rightButton atPoint:touchLocation padding:0]) {
                [_controllerSupport setButtonFlag:_controller flags:RIGHT_FLAG];
                updated = YES;
            } else {
                updated = YES;
            }

            buttonTouch = YES;
        } else if (touch == _aTouch || touch == _bTouch || touch == _xTouch || touch == _yTouch ||
                   touch == _startTouch || touch == _selectTouch || touch == _guideTouch ||
                   touch == _l1Touch || touch == _r1Touch || touch == _l2Touch || touch == _r2Touch ||
                   touch == _l3Touch || touch == _r3Touch) {
            buttonTouch = YES;
        }
        if ([_deadTouches containsObject:touch]) {
            buttonTouch = YES;
        }
    }
    if (updated) {
        [_controllerSupport updateFinished:_controller];
    }
    return updated || buttonTouch;
}

- (BOOL)handleTouchDownEvent:(NSSet *)touches {
    BOOL updated = NO;
    BOOL anyHandled = NO;
    for (UITouch* touch in touches) {
        BOOL touchHandled = NO;
        CGPoint touchLocation = [touch locationInView:_view];

        if ([self hitTestLayer:_aButton atPoint:touchLocation padding:0]) {
            if (_aTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:A_FLAG];
                _aTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_bButton atPoint:touchLocation padding:0]) {
            if (_bTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:B_FLAG];
                _bTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_xButton atPoint:touchLocation padding:0]) {
            if (_xTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:X_FLAG];
                _xTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_yButton atPoint:touchLocation padding:0]) {
            if (_yTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:Y_FLAG];
                _yTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_upButton atPoint:touchLocation padding:0]) {
            if (_dpadTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:UP_FLAG];
                _dpadTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_downButton atPoint:touchLocation padding:0]) {
            if (_dpadTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:DOWN_FLAG];
                _dpadTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_leftButton atPoint:touchLocation padding:0]) {
            if (_dpadTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:LEFT_FLAG];
                _dpadTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_rightButton atPoint:touchLocation padding:0]) {
            if (_dpadTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:RIGHT_FLAG];
                _dpadTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_startButton atPoint:touchLocation padding:0]) {
            if (_startTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:PLAY_FLAG];
                _startTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_selectButton atPoint:touchLocation padding:0]) {
            if (_selectTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:BACK_FLAG];
                _selectTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_guideButton atPoint:touchLocation padding:0]) {
            if (_guideTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:SPECIAL_FLAG];
                _guideTouch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_l1Button atPoint:touchLocation padding:0]) {
            if (_l1Touch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:LB_FLAG];
                _l1Touch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_r1Button atPoint:touchLocation padding:0]) {
            if (_r1Touch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:RB_FLAG];
                _r1Touch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_l2Button atPoint:touchLocation padding:0]) {
            if (_l2Touch == nil) {
                [_controllerSupport updateLeftTrigger:_controller left:0xFF];
                _l2Touch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_r2Button atPoint:touchLocation padding:0]) {
            if (_r2Touch == nil) {
                [_controllerSupport updateRightTrigger:_controller right:0xFF];
                _r2Touch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_l3Button atPoint:touchLocation padding:0]) {
            if (_l3Touch == nil) {
                if (l3Set) {
                    [_controllerSupport clearButtonFlag:_controller flags:LS_CLK_FLAG];
                    _l3Button.borderWidth = 0.0f;
                } else {
                    [_controllerSupport setButtonFlag:_controller flags:LS_CLK_FLAG];
                    _l3Button.borderWidth = 2.0f;
                }
                l3Set = !l3Set;
                _l3Touch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLayer:_r3Button atPoint:touchLocation padding:0]) {
            if (_r3Touch == nil) {
                if (r3Set) {
                    [_controllerSupport clearButtonFlag:_controller flags:RS_CLK_FLAG];
                    _r3Button.borderWidth = 0.0f;
                } else {
                    [_controllerSupport setButtonFlag:_controller flags:RS_CLK_FLAG];
                    _r3Button.borderWidth = 2.0f;
                }
                r3Set = !r3Set;
                _r3Touch = touch;
                updated = YES;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestLeftStickAtPoint:touchLocation]) {
            if (_lsTouch == nil) {
                if (l3TouchStart != nil) {
                    double l3TouchTime = [l3TouchStart timeIntervalSinceNow] * -1000.0;
                    if (l3TouchTime < kStickClickRateMs) {
                        [_controllerSupport setButtonFlag:_controller flags:LS_CLK_FLAG];
                        updated = YES;
                    }
                }
                _lsTouch = touch;
                if ([self updateLeftStickForPoint:touchLocation]) {
                    updated = YES;
                }
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        } else if ([self hitTestRightStickAtPoint:touchLocation]) {
            if (_rsTouch == nil) {
                if (r3TouchStart != nil) {
                    double r3TouchTime = [r3TouchStart timeIntervalSinceNow] * -1000.0;
                    if (r3TouchTime < kStickClickRateMs) {
                        [_controllerSupport setButtonFlag:_controller flags:RS_CLK_FLAG];
                        updated = YES;
                    }
                }
                _rsTouch = touch;
                if ([self updateRightStickForPoint:touchLocation]) {
                    updated = YES;
                }
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = YES;
        }
        if (!touchHandled && ([self isPointInDeadZone:touchLocation] || [self shouldClaimPoint:touchLocation])) {
            [_deadTouches addObject:touch];
            touchHandled = YES;
        }
        if (touchHandled) {
            anyHandled = YES;
        }
    }
    if (updated) {
        [_controllerSupport updateFinished:_controller];
    }
    return updated || anyHandled;
}

- (BOOL)handleTouchCancelledEvent:(NSSet *)touches {
    BOOL hadLeftStick = (_lsTouch != nil && [touches containsObject:_lsTouch]);
    BOOL hadRightStick = (_rsTouch != nil && [touches containsObject:_rsTouch]);
    BOOL handled = [self handleTouchUpEvent:touches];
    if (hadLeftStick) {
        l3TouchStart = nil;
    }
    if (hadRightStick) {
        r3TouchStart = nil;
    }
    return handled;
}

- (BOOL)handleTouchUpEvent:(NSSet *)touches {
    BOOL updated = NO;
    BOOL touched = NO;
    for (UITouch* touch in touches) {
        if (touch == _aTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:A_FLAG];
            _aTouch = nil;
            updated = YES;
        } else if (touch == _bTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:B_FLAG];
            _bTouch = nil;
            updated = YES;
        } else if (touch == _xTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:X_FLAG];
            _xTouch = nil;
            updated = YES;
        } else if (touch == _yTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:Y_FLAG];
            _yTouch = nil;
            updated = YES;
        } else if (touch == _dpadTouch) {
            [_controllerSupport clearButtonFlag:_controller
                                          flags:UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG];
            _dpadTouch = nil;
            updated = YES;
        } else if (touch == _startTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:PLAY_FLAG];
            _startTouch = nil;
            updated = YES;
        } else if (touch == _selectTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:BACK_FLAG];
            _selectTouch = nil;
            updated = YES;
        } else if (touch == _guideTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:SPECIAL_FLAG];
            _guideTouch = nil;
            updated = YES;
        } else if (touch == _l1Touch) {
            [_controllerSupport clearButtonFlag:_controller flags:LB_FLAG];
            _l1Touch = nil;
            updated = YES;
        } else if (touch == _r1Touch) {
            [_controllerSupport clearButtonFlag:_controller flags:RB_FLAG];
            _r1Touch = nil;
            updated = YES;
        } else if (touch == _l2Touch) {
            [_controllerSupport updateLeftTrigger:_controller left:0];
            _l2Touch = nil;
            updated = YES;
        } else if (touch == _r2Touch) {
            [_controllerSupport updateRightTrigger:_controller right:0];
            _r2Touch = nil;
            updated = YES;
        } else if (touch == _lsTouch) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _leftStick.frame = CGRectMake(_lsCenter.x - _lsInnerSize * 0.5, _lsCenter.y - _lsInnerSize * 0.5, _lsInnerSize, _lsInnerSize);
            [CATransaction commit];
            [_controllerSupport updateLeftStick:_controller x:0 y:0];
            if (!l3Set) {
                [_controllerSupport clearButtonFlag:_controller flags:LS_CLK_FLAG];
            }
            l3TouchStart = [NSDate date];
            _lsTouch = nil;
            updated = YES;
        } else if (touch == _rsTouch) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _rightStick.frame = CGRectMake(_rsCenter.x - _rsInnerSize * 0.5, _rsCenter.y - _rsInnerSize * 0.5, _rsInnerSize, _rsInnerSize);
            [CATransaction commit];
            [_controllerSupport updateRightStick:_controller x:0 y:0];
            if (!r3Set) {
                [_controllerSupport clearButtonFlag:_controller flags:RS_CLK_FLAG];
            }
            r3TouchStart = [NSDate date];
            _rsTouch = nil;
            updated = YES;
        } else if (touch == _l3Touch) {
            _l3Touch = nil;
            touched = YES;
        } else if (touch == _r3Touch) {
            _r3Touch = nil;
            touched = YES;
        }
        if ([_deadTouches containsObject:touch]) {
            [_deadTouches removeObject:touch];
            touched = YES;
        }
    }
    if (updated) {
        [_controllerSupport updateFinished:_controller];
    }

    return updated || touched;
}

@end

#if !TARGET_OS_TV
@implementation OnScreenControlsOverlayView {
    UILabel *_titleLabel;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.multipleTouchEnabled = YES;
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.accessibilityIdentifier = @"stream-controls-area";

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, 240, 52)];
        _titleLabel.textColor = UIColor.secondaryLabelColor;
        _titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        _titleLabel.hidden = YES;
        [self addSubview:_titleLabel];
    }
    return self;
}

- (void)setSeparateTitle:(NSString *)title {
    self.accessibilityLabel = title;
    _titleLabel.text = title;
}

- (void)setSeparateMode:(BOOL)separateMode {
    if (_separateMode == separateMode) {
        return;
    }
    _separateMode = separateMode;
    self.backgroundColor = separateMode ? [UIColor colorWithWhite:0.06 alpha:1] : UIColor.clearColor;
    self.opaque = separateMode;
    self.overrideUserInterfaceStyle = separateMode ? UIUserInterfaceStyleDark : UIUserInterfaceStyleUnspecified;
    _titleLabel.hidden = !separateMode;
    self.controls.separateControlsSurface = separateMode;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self.controls layoutControls];
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self.controls layoutControls];
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled || self.alpha < 0.01) {
        return NO;
    }
    if (!CGRectContainsPoint(self.bounds, point)) {
        return NO;
    }
    if (self.separateMode) {
        return YES;
    }
    return [self.controls shouldClaimPoint:point];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.interactionBegan) {
        self.interactionBegan();
    }
    [self.controls handleTouchDownEvent:touches];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.interactionBegan) {
        self.interactionBegan();
    }
    [self.controls handleTouchMovedEvent:touches];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self.controls handleTouchUpEvent:touches];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self.controls handleTouchCancelledEvent:touches];
}

@end
#endif
