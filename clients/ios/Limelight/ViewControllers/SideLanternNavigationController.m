#import "SideLanternNavigationController.h"
#import "MainFrameViewController.h"
#import "DeviceBrowserViewController.h"
#import "StreamFrameViewController.h"
#import "SWRevealViewController.h"

@interface SideLanternNavigationController () <UINavigationControllerDelegate>
@end

@implementation SideLanternNavigationController {
    BOOL _needsPortraitRestoreOnMainFrameReturn;
    BOOL _portraitRestoreDeferredScheduled;
    UIInterfaceOrientationMask _portraitRestoreLockMask;
    NSUInteger _portraitRestoreGeneration;
    NSUInteger _portraitRestoreAttemptToken;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.delegate = self;

    // Settings use a dark appearance. Keep the shared bar stable while each
    // content controller continues to choose its own interface style.
    self.navigationBar.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
    self.navigationBar.translucent = YES;
    self.navigationBar.backgroundColor = nil;
    self.navigationBar.barTintColor = nil;
    self.navigationBar.tintColor = UIColor.labelColor;
    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithDefaultBackground];
    self.navigationBar.standardAppearance = appearance;
    self.navigationBar.scrollEdgeAppearance = appearance;
    self.navigationBar.compactAppearance = appearance;
    self.navigationBar.compactScrollEdgeAppearance = appearance;
    [self setNavigationBarHidden:[self hidesNavigationBarForViewController:self.topViewController] animated:NO];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(applicationDidBecomeActive:)
                                               name:UIApplicationDidBecomeActiveNotification
                                             object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    [self performPendingPortraitRestoreIfActive];
}

- (void)schedulePortraitRestoreOnMainFrameReturn {
    _needsPortraitRestoreOnMainFrameReturn = YES;
}

- (BOOL)hasActiveTransition {
    UIViewController *root = self.viewIfLoaded.window.rootViewController ?: self.revealViewController;
    return self.transitionCoordinator != nil ||
        self.topViewController.transitionCoordinator != nil ||
        root.transitionCoordinator != nil;
}

- (UIViewController *)activePresentedViewController {
    UIViewController *root = self.viewIfLoaded.window.rootViewController ?: self.revealViewController;
    return self.topViewController.presentedViewController ?:
        self.presentedViewController ?:
        root.presentedViewController;
}

- (BOOL)hasActiveTransitionOrModal {
    return [self hasActiveTransition] || [self activePresentedViewController] != nil;
}

- (void)notifySupportedInterfaceOrientationsChanged {
    if (@available(iOS 16.0, *)) {
        [self.topViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        [self.revealViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        UIViewController *root = self.viewIfLoaded.window.rootViewController;
        if (root != nil && root != self && root != self.revealViewController) {
            [root setNeedsUpdateOfSupportedInterfaceOrientations];
        }
    }
}

- (BOOL)isCurrentlyPortraitInScene:(UIWindowScene *)scene {
    UIInterfaceOrientation current = scene ? scene.interfaceOrientation : UIInterfaceOrientationUnknown;
    BOOL boundsPortrait = self.viewIfLoaded ? (self.viewIfLoaded.bounds.size.width <= self.viewIfLoaded.bounds.size.height) : YES;
    return UIInterfaceOrientationIsPortrait(current) && boundsPortrait;
}

- (void)releasePortraitRestoreLockIfNeeded {
    if (_portraitRestoreLockMask == 0) {
        return;
    }
    _portraitRestoreLockMask = 0;
    _portraitRestoreGeneration++;
    [self notifySupportedInterfaceOrientationsChanged];
}

- (void)cancelPendingPortraitRestore {
    _needsPortraitRestoreOnMainFrameReturn = NO;
    _portraitRestoreDeferredScheduled = NO;
    _portraitRestoreGeneration++;
    [self releasePortraitRestoreLockIfNeeded];
}

- (void)scheduleDeferredPortraitRestoreAttempt:(NSUInteger)transitionAttempt modalWaitCount:(NSUInteger)modalWaitCount {
    if (_portraitRestoreDeferredScheduled) {
        return;
    }
    _portraitRestoreDeferredScheduled = YES;
    NSUInteger generation = _portraitRestoreGeneration;
    __weak typeof(self) weakSelf = self;
    void (^resume)(void) = ^{
        SideLanternNavigationController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_portraitRestoreGeneration != generation) {
            return;
        }
        strongSelf->_portraitRestoreDeferredScheduled = NO;
        if (!strongSelf->_needsPortraitRestoreOnMainFrameReturn) {
            return;
        }
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
            return;
        }
        if (![strongSelf.topViewController isKindOfClass:MainFrameViewController.class]) {
            [strongSelf cancelPendingPortraitRestore];
            return;
        }
        UIWindowScene *scene = [strongSelf activeWindowScene];
        if (scene != nil && [strongSelf isCurrentlyPortraitInScene:scene]) {
            strongSelf->_needsPortraitRestoreOnMainFrameReturn = NO;
            [strongSelf releasePortraitRestoreLockIfNeeded];
            return;
        }
        if ([strongSelf hasActiveTransition]) {
            if (transitionAttempt < 20) {
                [strongSelf scheduleDeferredPortraitRestoreAttempt:transitionAttempt + 1 modalWaitCount:modalWaitCount];
            } else {
                strongSelf->_needsPortraitRestoreOnMainFrameReturn = NO;
            }
            return;
        }
        UIViewController *presented = [strongSelf activePresentedViewController];
        if (presented != nil) {
            if (presented.isBeingDismissed) {
                if (transitionAttempt < 20) {
                    [strongSelf scheduleDeferredPortraitRestoreAttempt:transitionAttempt + 1 modalWaitCount:modalWaitCount];
                } else {
                    strongSelf->_needsPortraitRestoreOnMainFrameReturn = NO;
                }
            } else if (modalWaitCount < 40) {
                [strongSelf scheduleDeferredPortraitRestoreAttempt:0 modalWaitCount:modalWaitCount + 1];
            } else {
                // Modal remained open long enough that the stream-exit context is stale;
                // clear the flag so a future app foreground transition does not unexpectedly snap.
                strongSelf->_needsPortraitRestoreOnMainFrameReturn = NO;
            }
            return;
        }
        [strongSelf performPendingPortraitRestoreIfActive];
    };
    if (transitionAttempt == 0 && modalWaitCount == 0) {
        dispatch_async(dispatch_get_main_queue(), resume);
    } else {
        NSTimeInterval delay = (transitionAttempt > 0) ? 0.05 : 0.25;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(),
                       resume);
    }
}

- (void)performPendingPortraitRestoreIfActive {
    [self performPendingPortraitRestoreForApplicationState:UIApplication.sharedApplication.applicationState];
}

- (void)performPendingPortraitRestoreForApplicationState:(UIApplicationState)applicationState {
    if (!_needsPortraitRestoreOnMainFrameReturn || applicationState != UIApplicationStateActive) {
        return;
    }
    if (![self.topViewController isKindOfClass:MainFrameViewController.class]) {
        return;
    }
    // UIKit locks effective supported orientations to the current orientation while a
    // navigation pop or modal dismissal transitionCoordinator is still active (including
    // during viewDidAppear: and didShowViewController:). Wait until the transition settles
    // before requesting Portrait so UISceneErrorDomain Code=101 is never triggered.
    if ([self hasActiveTransitionOrModal]) {
        [self scheduleDeferredPortraitRestoreAttempt:0 modalWaitCount:0];
        return;
    }
    _needsPortraitRestoreOnMainFrameReturn = NO;
    _portraitRestoreDeferredScheduled = NO;
    [self requestPortraitOrientationIfNeeded];
    [self.topViewController.view setNeedsLayout];
    [self.topViewController.view layoutIfNeeded];
}

- (UIWindowScene *)activeWindowScene {
    return self.viewIfLoaded.window.windowScene;
}

- (void)requestPortraitOrientationIfNeeded {
    UIWindowScene *scene = [self activeWindowScene];
    if (scene == nil || [self isCurrentlyPortraitInScene:scene]) {
        [self releasePortraitRestoreLockIfNeeded];
        return;
    }
    _portraitRestoreGeneration++;
    NSUInteger generation = _portraitRestoreGeneration;
    [self requestPortraitOrientationWithAttempt:0 generation:generation];
}

- (void)requestPortraitOrientationWithAttempt:(NSUInteger)attempt generation:(NSUInteger)generation {
    if (_portraitRestoreGeneration != generation) {
        return;
    }
    if (![self.topViewController isKindOfClass:MainFrameViewController.class]) {
        [self releasePortraitRestoreLockIfNeeded];
        return;
    }
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        _needsPortraitRestoreOnMainFrameReturn = YES;
        [self releasePortraitRestoreLockIfNeeded];
        return;
    }
    if ([self hasActiveTransitionOrModal]) {
        _needsPortraitRestoreOnMainFrameReturn = YES;
        [self releasePortraitRestoreLockIfNeeded];
        [self scheduleDeferredPortraitRestoreAttempt:0 modalWaitCount:0];
        return;
    }
    UIWindowScene *scene = [self activeWindowScene];
    if (scene == nil || [self isCurrentlyPortraitInScene:scene]) {
        [self releasePortraitRestoreLockIfNeeded];
        return;
    }

    // Temporarily constrain supportedInterfaceOrientations to Portrait so iOS 16-18
    // rotates out of Landscape reliably even when System Portrait Orientation Lock is ON.
    _portraitRestoreLockMask = UIInterfaceOrientationMaskPortrait;
    _portraitRestoreAttemptToken++;
    NSUInteger attemptToken = _portraitRestoreAttemptToken;
    [self notifySupportedInterfaceOrientationsChanged];

    __weak typeof(self) weakSelf = self;
    if (@available(iOS 16.0, *)) {
        UIWindowSceneGeometryPreferencesIOS *prefs =
            [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskPortrait];
        [scene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError * _Nonnull error) {
            Log(LOG_W, @"Restore portrait orientation failed (attempt %lu): %@", (unsigned long)attempt, error);
            dispatch_async(dispatch_get_main_queue(), ^{
                SideLanternNavigationController *strongSelf = weakSelf;
                if (!strongSelf || strongSelf->_portraitRestoreGeneration != generation) {
                    return;
                }
                if (attempt < 3) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        SideLanternNavigationController *retrySelf = weakSelf;
                        if (retrySelf && retrySelf->_portraitRestoreGeneration == generation) {
                            [retrySelf requestPortraitOrientationWithAttempt:attempt + 1 generation:generation];
                        }
                    });
                } else {
                    [strongSelf releasePortraitRestoreLockIfNeeded];
                }
            });
        }];
    } else {
        [UIDevice.currentDevice setValue:@(UIInterfaceOrientationPortrait) forKey:@"orientation"];
        [UIViewController attemptRotationToDeviceOrientation];
    }

    // Always release the temporary Portrait lock after rotation settles so Auto-Rotate
    // users remain free to rotate afterwards.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        SideLanternNavigationController *strongSelf = weakSelf;
        if (!strongSelf ||
            strongSelf->_portraitRestoreGeneration != generation ||
            strongSelf->_portraitRestoreAttemptToken != attemptToken) {
            return;
        }
        [strongSelf releasePortraitRestoreLockIfNeeded];
    });
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    if (_portraitRestoreLockMask == 0 || size.width > size.height) {
        return;
    }
    NSUInteger generation = _portraitRestoreGeneration;
    __weak typeof(self) weakSelf = self;
    void (^releaseBlock)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            SideLanternNavigationController *strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_portraitRestoreGeneration != generation) {
                return;
            }
            UIWindowScene *scene = [strongSelf activeWindowScene];
            if (scene == nil || [strongSelf isCurrentlyPortraitInScene:scene]) {
                [strongSelf releasePortraitRestoreLockIfNeeded];
            }
        });
    };
    if (coordinator != nil) {
        [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> _Nonnull context) {
            releaseBlock();
        }];
    } else {
        releaseBlock();
    }
}

- (BOOL)hidesNavigationBarForViewController:(UIViewController *)viewController {
    return [viewController isKindOfClass:MainFrameViewController.class] ||
        [viewController isKindOfClass:DeviceBrowserViewController.class] ||
        [viewController isKindOfClass:StreamFrameViewController.class];
}

- (void)navigationController:(UINavigationController *)navigationController
      willShowViewController:(UIViewController *)viewController animated:(BOOL)animated {
    if (![viewController isKindOfClass:MainFrameViewController.class]) {
        [self cancelPendingPortraitRestore];
    }
    // Use the transition's animation flag so UIKit coordinates the bar with
    // native push/pop, including an interactive pop's progress and rollback.
    [self setNavigationBarHidden:[self hidesNavigationBarForViewController:viewController] animated:animated];
}

- (void)navigationController:(UINavigationController *)navigationController
       didShowViewController:(UIViewController *)viewController animated:(BOOL)animated {
    // The shown controller may be the source after an interactive pop cancels.
    BOOL hidden = [self hidesNavigationBarForViewController:viewController];
    if (self.navigationBarHidden != hidden) {
        [self setNavigationBarHidden:hidden animated:NO];
    }
    if ([viewController isKindOfClass:MainFrameViewController.class]) {
        [self notifySupportedInterfaceOrientationsChanged];
        [self performPendingPortraitRestoreIfActive];
        [viewController.view setNeedsLayout];
        [viewController.view layoutIfNeeded];
    } else {
        // Clean up stale restore state if an interactive pop back to MainFrame
        // was cancelled or another view controller became active.
        [self cancelPendingPortraitRestore];
    }
}

- (BOOL)shouldAutorotate {
    return self.topViewController ? [self.topViewController shouldAutorotate] : [super shouldAutorotate];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    if (_portraitRestoreLockMask != 0 &&
        [self.topViewController isKindOfClass:MainFrameViewController.class]) {
        return _portraitRestoreLockMask;
    }
    return self.topViewController ? [self.topViewController supportedInterfaceOrientations] : [super supportedInterfaceOrientations];
}

@end
