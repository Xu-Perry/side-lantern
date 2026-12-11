//
//  OnScreenControls.h
//  Moonlight
//
//  Created by Diego Waxemberg on 12/28/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class ControllerSupport;
@class StreamConfiguration;

@interface OnScreenControls : NSObject

typedef NS_ENUM(NSInteger, OnScreenControlsLevel) {
    OnScreenControlsLevelOff,
    OnScreenControlsLevelAuto,
    OnScreenControlsLevelSimple,
    OnScreenControlsLevelFull,

    // Internal levels selected by ControllerSupport
    OnScreenControlsLevelAutoGCGamepad,
    OnScreenControlsLevelAutoGCExtendedGamepad,
    OnScreenControlsLevelAutoGCExtendedGamepadWithStickButtons
};

@property (nonatomic) BOOL separateControlsSurface;

- (id) initWithView:(UIView*)view controllerSup:(ControllerSupport*)controllerSupport streamConfig:(StreamConfiguration*)streamConfig;
- (BOOL) handleTouchDownEvent:(NSSet*)touches;
- (BOOL) handleTouchUpEvent:(NSSet*)touches;
- (BOOL) handleTouchCancelledEvent:(NSSet*)touches;
- (BOOL) handleTouchMovedEvent:(NSSet*)touches;
- (BOOL) shouldClaimPoint:(CGPoint)point;
- (BOOL) shouldClaimTouch:(UITouch*)touch;
- (BOOL) isPointOnInteractiveControl:(CGPoint)point;
- (BOOL) isTouchOnInteractiveControl:(UITouch*)touch;
- (BOOL) ownsTouch:(UITouch*)touch;
- (BOOL) hasActiveTouches;
- (BOOL) hasActiveInteractiveTouches;
- (void) setLevel:(OnScreenControlsLevel)level;
- (OnScreenControlsLevel) getLevel;
- (void) show;
- (void)setView:(UIView *)view;
- (void)layoutControls;
- (void)cancelTouches;

@end

#if !TARGET_OS_TV
@interface OnScreenControlsOverlayView : UIView

@property (nonatomic, weak) OnScreenControls *controls;
@property (nonatomic) BOOL separateMode;
@property (nonatomic, copy) void (^interactionBegan)(void);
- (void)setSeparateTitle:(NSString *)title;

@end
#endif
