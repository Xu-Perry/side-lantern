//
//  NativeTouchHandler.h
//  Moonlight
//
//  Copyright © 2026 Moonlight Game Streaming Project. All rights reserved.
//

#import "StreamView.h"

NS_ASSUME_NONNULL_BEGIN

@interface NativeTouchHandler : UIResponder

- (id)initWithView:(StreamView *)view;
- (void)cancelTouches;

@end

NS_ASSUME_NONNULL_END
