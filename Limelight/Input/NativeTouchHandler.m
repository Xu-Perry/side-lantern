//
//  NativeTouchHandler.m
//  Moonlight
//
//  Copyright © 2026 Moonlight Game Streaming Project. All rights reserved.
//

#import "NativeTouchHandler.h"

#include <Limelight.h>

@implementation NativeTouchHandler {
    __weak StreamView *_view;
    NSMapTable<UITouch *, NSNumber *> *_activeTouches;
    NSMutableIndexSet *_usedPointerIds;
}

- (id)initWithView:(StreamView *)view {
    self = [super init];
    if (self) {
        _view = view;
        _activeTouches = [[NSMapTable alloc] initWithKeyOptions:NSPointerFunctionsObjectPointerPersonality | NSPointerFunctionsStrongMemory
                                                   valueOptions:NSPointerFunctionsStrongMemory
                                                       capacity:10];
        _usedPointerIds = [[NSMutableIndexSet alloc] init];
    }
    return self;
}

- (BOOL)shouldIgnoreTouch:(UITouch *)touch {
#if !TARGET_OS_TV
    if (touch.type == UITouchTypePencil) {
        return YES;
    }
    if (@available(iOS 13.4, *)) {
        if (touch.type == UITouchTypeIndirectPointer) {
            return YES;
        }
    }
#endif
    return NO;
}

- (uint32_t)allocatePointerId {
    uint32_t nextId = 0;
    while ([_usedPointerIds containsIndex:nextId]) {
        nextId++;
    }
    [_usedPointerIds addIndex:nextId];
    return nextId;
}

- (void)sendTouchEvent:(uint8_t)eventType pointerId:(uint32_t)pointerId touch:(UITouch *)touch {
    StreamView *view = _view;
    if (view == nil) {
        return;
    }
    CGSize videoSize = [view getVideoAreaSize];
    if (videoSize.width <= 0 || videoSize.height <= 0) {
        return;
    }
    CGPoint location = [view adjustCoordinatesForVideoArea:[touch locationInView:view]];
    float x = MIN(1.0f, MAX(0.0f, (float)(location.x / videoSize.width)));
    float y = MIN(1.0f, MAX(0.0f, (float)(location.y / videoSize.height)));
    float pressure = touch.maximumPossibleForce > 0 ? (float)(touch.force / touch.maximumPossibleForce) : 0.0f;
    float contactArea = touch.majorRadius > 0 ? MIN(1.0f, (float)((touch.majorRadius * 2.0f) / videoSize.width)) : 0.0f;
    LiSendTouchEvent(eventType, pointerId, x, y, pressure, contactArea, contactArea, LI_ROT_UNKNOWN);
}

- (void)cancelTouches {
    NSArray<UITouch *> *touches = [[_activeTouches keyEnumerator] allObjects];
    for (UITouch *touch in touches) {
        NSNumber *pointerIdNumber = [_activeTouches objectForKey:touch];
        if (pointerIdNumber != nil) {
            LiSendTouchEvent(LI_TOUCH_EVENT_CANCEL, pointerIdNumber.unsignedIntValue, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN);
        }
    }
    [_activeTouches removeAllObjects];
    [_usedPointerIds removeAllIndexes];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        if ([self shouldIgnoreTouch:touch]) {
            continue;
        }
        NSNumber *pointerIdNumber = [_activeTouches objectForKey:touch];
        if (pointerIdNumber == nil) {
            uint32_t pointerId = [self allocatePointerId];
            pointerIdNumber = @(pointerId);
            [_activeTouches setObject:pointerIdNumber forKey:touch];
        }
        [self sendTouchEvent:LI_TOUCH_EVENT_DOWN pointerId:pointerIdNumber.unsignedIntValue touch:touch];
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        if ([self shouldIgnoreTouch:touch]) {
            continue;
        }
        NSNumber *pointerIdNumber = [_activeTouches objectForKey:touch];
        if (pointerIdNumber == nil) {
            continue;
        }
        [self sendTouchEvent:LI_TOUCH_EVENT_MOVE pointerId:pointerIdNumber.unsignedIntValue touch:touch];
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        if ([self shouldIgnoreTouch:touch]) {
            continue;
        }
        NSNumber *pointerIdNumber = [_activeTouches objectForKey:touch];
        if (pointerIdNumber == nil) {
            continue;
        }
        uint32_t pointerId = pointerIdNumber.unsignedIntValue;
        [self sendTouchEvent:LI_TOUCH_EVENT_UP pointerId:pointerId touch:touch];
        [_activeTouches removeObjectForKey:touch];
        [_usedPointerIds removeIndex:pointerId];
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        if ([self shouldIgnoreTouch:touch]) {
            continue;
        }
        NSNumber *pointerIdNumber = [_activeTouches objectForKey:touch];
        if (pointerIdNumber == nil) {
            continue;
        }
        uint32_t pointerId = pointerIdNumber.unsignedIntValue;
        [self sendTouchEvent:LI_TOUCH_EVENT_CANCEL pointerId:pointerId touch:touch];
        [_activeTouches removeObjectForKey:touch];
        [_usedPointerIds removeIndex:pointerId];
    }
}

@end
