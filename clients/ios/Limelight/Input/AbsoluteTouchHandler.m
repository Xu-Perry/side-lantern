//
//  AbsoluteTouchHandler.m
//  Moonlight
//
//  Created by Cameron Gutman on 11/1/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "AbsoluteTouchHandler.h"

#include <Limelight.h>

// How long the fingers must be stationary to start a right click
#define LONG_PRESS_ACTIVATION_DELAY 0.650f

// How far the finger can move before it cancels a right click
#define LONG_PRESS_ACTIVATION_DELTA 0.01f

// How long the double tap deadzone stays in effect between touch up and touch down
#define DOUBLE_TAP_DEAD_ZONE_DELAY 0.250f

// How far the finger can move before it can override the double tap deadzone
#define DOUBLE_TAP_DEAD_ZONE_DELTA 0.025f

@implementation AbsoluteTouchHandler {
    __weak StreamView* view;
    
    NSTimer* longPressTimer;
    UITouch* lastTouchDown;
    CGPoint lastTouchDownLocation;
    UITouch* lastTouchUp;
    CGPoint lastTouchUpLocation;
    BOOL leftButtonDown;
    BOOL rightButtonDown;
}

- (id)initWithView:(StreamView*)view {
    self = [self init];
    self->view = view;
    return self;
}

- (void)onLongPressStart:(NSTimer*)timer {
    if (timer != longPressTimer || !leftButtonDown) return;
    longPressTimer = nil;
    // Raise the left click and start a right click
    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_RIGHT);
    leftButtonDown = NO;
    rightButtonDown = YES;
}

- (void)releaseButtons {
    if (leftButtonDown) LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    if (rightButtonDown) LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
    leftButtonDown = rightButtonDown = NO;
}

- (void)cancelTouches {
    [longPressTimer invalidate];
    longPressTimer = nil;
    [self releaseButtons];
    lastTouchDown = lastTouchUp = nil;
}

- (NSSet<UITouch *> *)activeStreamTouchesForEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    if ([view respondsToSelector:@selector(nonControlTouchesFromEvent:)]) {
        return [view nonControlTouchesFromEvent:event];
    }
#endif
    return [event allTouches];
}

- (NSSet<UITouch *> *)filteredStreamTouches:(NSSet<UITouch *> *)touches {
#if !TARGET_OS_TV
    if ([view respondsToSelector:@selector(nonControlTouchesFromSet:)]) {
        return [view nonControlTouchesFromSet:touches];
    }
#endif
    return touches;
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    NSSet<UITouch *> *streamTouches = [self filteredStreamTouches:touches];
    if (streamTouches.count == 0) {
        return;
    }
    NSSet<UITouch *> *allTouches = [self activeStreamTouchesForEvent:event];
    // Ignore touch down events with more than one finger
    if ([allTouches count] > 1) {
        [self cancelTouches];
        return;
    }

    UITouch* touch = [streamTouches anyObject];
    CGPoint touchLocation = [touch locationInView:view];

    // Don't reposition for finger down events within the deadzone. This makes double-clicking easier.
    if (lastTouchUp == nil || touch.timestamp - lastTouchUp.timestamp > DOUBLE_TAP_DEAD_ZONE_DELAY ||
        sqrt(pow((touchLocation.x / view.bounds.size.width) - (lastTouchUpLocation.x / view.bounds.size.width), 2) +
             pow((touchLocation.y / view.bounds.size.height) - (lastTouchUpLocation.y / view.bounds.size.height), 2)) > DOUBLE_TAP_DEAD_ZONE_DELTA) {
        [view updateCursorLocation:touchLocation isMouse:NO];
    }

    // Press the left button down
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
    leftButtonDown = YES;

    // Start the long press timer
    longPressTimer = [NSTimer scheduledTimerWithTimeInterval:LONG_PRESS_ACTIVATION_DELAY
                                                      target:self
                                                    selector:@selector(onLongPressStart:)
                                                    userInfo:nil
                                                     repeats:NO];

    lastTouchDown = touch;
    lastTouchDownLocation = touchLocation;
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    NSSet<UITouch *> *streamTouches = [self filteredStreamTouches:touches];
    if (streamTouches.count == 0) {
        return;
    }
    NSSet<UITouch *> *allTouches = [self activeStreamTouchesForEvent:event];
    // Ignore touch move events with more than one finger
    if (lastTouchDown == nil || [allTouches count] > 1) {
        return;
    }

    UITouch* touch = [streamTouches anyObject];
    CGPoint touchLocation = [touch locationInView:view];

    if (sqrt(pow((touchLocation.x / view.bounds.size.width) - (lastTouchDownLocation.x / view.bounds.size.width), 2) +
             pow((touchLocation.y / view.bounds.size.height) - (lastTouchDownLocation.y / view.bounds.size.height), 2)) > LONG_PRESS_ACTIVATION_DELTA) {
        // Moved too far since touch down. Cancel the long press timer.
        [longPressTimer invalidate];
        longPressTimer = nil;
    }

    [view updateCursorLocation:touchLocation isMouse:NO];
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    NSSet<UITouch *> *streamTouches = [self filteredStreamTouches:touches];
    if (streamTouches.count == 0) {
        return;
    }
    NSSet<UITouch *> *allTouches = [self activeStreamTouchesForEvent:event];
    NSMutableSet *remaining = [NSMutableSet setWithSet:allTouches];
    [remaining minusSet:streamTouches];
    // Only fire this logic if all touches have ended
    if (lastTouchDown != nil && [remaining count] == 0) {
        // Cancel the long press timer
        [longPressTimer invalidate];
        longPressTimer = nil;

        [self releaseButtons];
        lastTouchDown = nil;

        // Remember this last touch for touch-down deadzoning
        lastTouchUp = [streamTouches anyObject];
        lastTouchUpLocation = [lastTouchUp locationInView:view];
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    [self cancelTouches];
}

@end
