#import <UIKit/UIKit.h>

// Owns navigation-bar visibility and orientation restoration for the iOS device and streaming pages.
@interface SideLanternNavigationController : UINavigationController
- (void)schedulePortraitRestoreOnMainFrameReturn;
- (void)performPendingPortraitRestoreIfActive;
- (void)performPendingPortraitRestoreForApplicationState:(UIApplicationState)applicationState;
- (void)requestPortraitOrientationIfNeeded;
@end
