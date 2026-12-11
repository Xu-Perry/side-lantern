//
//  RelativeTouchHandler.m
//  Moonlight
//
//  Created by Cameron Gutman on 11/1/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "RelativeTouchHandler.h"

#include <Limelight.h>

static const int REFERENCE_WIDTH = 1280;
static const int REFERENCE_HEIGHT = 720;

@implementation RelativeTouchHandler {
    CGPoint touchLocation, originalLocation;
    BOOL touchMoved;
    BOOL isDragging;
    NSTimer* dragTimer;
    NSUInteger peakTouchCount;
    uint8_t pendingClickButton;
    NSUInteger clickGeneration;
    
#if TARGET_OS_TV
    UIGestureRecognizer* remotePressRecognizer;
    UIGestureRecognizer* remoteLongPressRecognizer;
#endif
    
    __weak StreamView* view;
}

- (id)initWithView:(StreamView*)view {
    self = [self init];
    self->view = view;
    
#if TARGET_OS_TV
    remotePressRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(remoteButtonPressed:)];
    remotePressRecognizer.allowedPressTypes = @[@(UIPressTypeSelect)];
    
    remoteLongPressRecognizer = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(remoteButtonLongPressed:)];
    remoteLongPressRecognizer.allowedPressTypes = @[@(UIPressTypeSelect)];
    
    [self->view addGestureRecognizer:remotePressRecognizer];
    [self->view addGestureRecognizer:remoteLongPressRecognizer];
#endif
    
    return self;
}

- (BOOL)isConfirmedMove:(CGPoint)currentPoint from:(CGPoint)originalPoint {
    // Movements of greater than 5 pixels are considered confirmed
    return hypotf(originalPoint.x - currentPoint.x, originalPoint.y - currentPoint.y) >= 5;
}

- (void)onDragStart:(NSTimer*)timer {
    if (timer != dragTimer) return;
    dragTimer = nil;
    if (!touchMoved && !isDragging){
        [self releasePendingClick];
        isDragging = true;
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
    }
}

- (void)releasePendingClick {
    clickGeneration++;
    if (pendingClickButton) LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, pendingClickButton);
    pendingClickButton = 0;
}

- (void)sendClick:(uint8_t)button {
    [self releasePendingClick];
    pendingClickButton = button;
    NSUInteger generation = clickGeneration;
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, button);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (generation == self->clickGeneration) [self releasePendingClick];
    });
}

- (void)cancelTouches {
    [dragTimer invalidate];
    dragTimer = nil;
    if (isDragging) LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    isDragging = NO;
    [self releasePendingClick];
    touchMoved = YES;
    peakTouchCount = 0;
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
    if (allTouches.count == 0) {
        allTouches = streamTouches;
    }

    [dragTimer invalidate];
    dragTimer = nil;
    touchMoved = false;
    peakTouchCount = [allTouches count];
    if (peakTouchCount == 1) {
        UITouch *touch = [allTouches anyObject];
        originalLocation = touchLocation = [touch locationInView:view];
        if (!isDragging) {
            dragTimer = [NSTimer scheduledTimerWithTimeInterval:0.650
                                                     target:self
                                                   selector:@selector(onDragStart:)
                                                   userInfo:nil
                                                    repeats:NO];
        }
    }
    else if (peakTouchCount == 2) {
        NSArray<UITouch *> *touchList = [allTouches allObjects];
        CGPoint firstLocation = [touchList[0] locationInView:view];
        CGPoint secondLocation = [touchList[1] locationInView:view];

        originalLocation = touchLocation = CGPointMake((firstLocation.x + secondLocation.x) / 2, (firstLocation.y + secondLocation.y) / 2);
    }
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    if (peakTouchCount == 0) return;
    NSSet<UITouch *> *streamTouches = [self filteredStreamTouches:touches];
    if (streamTouches.count == 0) {
        return;
    }
    NSSet<UITouch *> *allTouches = [self activeStreamTouchesForEvent:event];
    if (allTouches.count == 0) {
        allTouches = streamTouches;
    }

    if ([allTouches count] == 1) {
        UITouch *touch = [allTouches anyObject];
        CGPoint currentLocation = [touch locationInView:view];

        if (touchLocation.x != currentLocation.x ||
            touchLocation.y != currentLocation.y)
        {
            int deltaX = (currentLocation.x - touchLocation.x) * (REFERENCE_WIDTH / view.bounds.size.width);
            int deltaY = (currentLocation.y - touchLocation.y) * (REFERENCE_HEIGHT / view.bounds.size.height);

            if (deltaX != 0 || deltaY != 0) {
                LiSendMouseMoveEvent(deltaX, deltaY);
                touchLocation = currentLocation;

                // If we've moved far enough to confirm this wasn't just human/machine error,
                // mark it as such.
                if ([self isConfirmedMove:touchLocation from:originalLocation]) {
                    touchMoved = true;
                }
            }
        }
    } else if ([allTouches count] == 2) {
        NSArray<UITouch *> *touchList = [allTouches allObjects];
        CGPoint firstLocation = [touchList[0] locationInView:view];
        CGPoint secondLocation = [touchList[1] locationInView:view];

        CGPoint avgLocation = CGPointMake((firstLocation.x + secondLocation.x) / 2, (firstLocation.y + secondLocation.y) / 2);
        if (touchLocation.y != avgLocation.y) {
            LiSendHighResScrollEvent((avgLocation.y - touchLocation.y) * 10);
        }

        // If we've moved far enough to confirm this wasn't just human/machine error,
        // mark it as such.
        if ([self isConfirmedMove:firstLocation from:originalLocation]) {
            touchMoved = true;
        }

        touchLocation = avgLocation;
    }
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if (peakTouchCount == 0) return;
    NSSet<UITouch *> *streamTouches = [self filteredStreamTouches:touches];
    if (streamTouches.count == 0) {
        return;
    }
    NSSet<UITouch *> *allTouches = [self activeStreamTouchesForEvent:event];

    [dragTimer invalidate];
    dragTimer = nil;
    if (isDragging) {
        isDragging = false;
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    } else if (!touchMoved) {
        if (peakTouchCount == 2) {
            [self sendClick:BUTTON_RIGHT];
        } else if (peakTouchCount == 1) {
            [self sendClick:BUTTON_LEFT];
        }
    }

    // We we're moving from 2+ touches to 1. Synchronize the current position
    // of the active finger so we don't jump unexpectedly on the next touchesMoved
    // callback when finger 1 switches on us.
    NSMutableSet *activeSet = [NSMutableSet setWithSet:allTouches];
    [activeSet minusSet:streamTouches];
    if ([activeSet count] == 1) {
        touchLocation = [[activeSet anyObject] locationInView:view];

        // Mark this touch as moved so we don't send a left mouse click if the user
        // right clicks without moving their other finger.
        touchMoved = true;
    }
    else if ([activeSet count] == 0) {
        peakTouchCount = 0;
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    [self cancelTouches];
}

#if TARGET_OS_TV
- (void)remoteButtonPressed:(id)sender {
    // Mark this as touchMoved to avoid a duplicate press on touch up.
    touchMoved = YES;
    [self sendClick:BUTTON_LEFT];
}
- (void)remoteButtonLongPressed:(id)sender {
    Log(LOG_D, @"Holding left mouse button");
    [self releasePendingClick];
    isDragging = true;
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
}
#endif

@end
