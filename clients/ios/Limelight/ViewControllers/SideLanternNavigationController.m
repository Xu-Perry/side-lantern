#import "SideLanternNavigationController.h"
#import "MainFrameViewController.h"
#import "DeviceBrowserViewController.h"
#import "StreamFrameViewController.h"
#import "SWRevealViewController.h"

@interface SideLanternNavigationController () <UINavigationControllerDelegate>
@end

@implementation SideLanternNavigationController {
    BOOL _needsPortraitRestoreOnMainFrameReturn;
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
    _needsPortraitRestoreOnMainFrameReturn = NO;
    [self requestPortraitOrientationIfNeeded];
    [self.topViewController.view setNeedsLayout];
    [self.topViewController.view layoutIfNeeded];
}

- (UIWindowScene *)activeWindowScene {
    UIWindowScene *scene = self.view.window.windowScene;
    if (scene != nil) {
        return scene;
    }
    for (UIScene *connectedScene in UIApplication.sharedApplication.connectedScenes) {
        if ([connectedScene isKindOfClass:UIWindowScene.class] &&
            connectedScene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)connectedScene;
        }
    }
    for (UIScene *connectedScene in UIApplication.sharedApplication.connectedScenes) {
        if ([connectedScene isKindOfClass:UIWindowScene.class]) {
            return (UIWindowScene *)connectedScene;
        }
    }
    return nil;
}

- (void)requestPortraitOrientationIfNeeded {
    UIWindowScene *scene = [self activeWindowScene];
    UIInterfaceOrientation current = scene ? scene.interfaceOrientation : UIInterfaceOrientationUnknown;
    BOOL alreadyPortrait = UIInterfaceOrientationIsPortrait(current) &&
        (self.view.bounds.size.width <= self.view.bounds.size.height);
    if (alreadyPortrait) {
        return;
    }
    if (@available(iOS 16.0, *)) {
        [self.topViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        [self.revealViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        if (scene != nil) {
            UIWindowSceneGeometryPreferencesIOS *prefs =
                [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskPortrait];
            [scene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError * _Nonnull error) {
                Log(LOG_W, @"Restore portrait orientation failed: %@", error);
            }];
        }
    } else {
        [UIDevice.currentDevice setValue:@(UIInterfaceOrientationPortrait) forKey:@"orientation"];
        [UIViewController attemptRotationToDeviceOrientation];
    }
}

- (BOOL)hidesNavigationBarForViewController:(UIViewController *)viewController {
    return [viewController isKindOfClass:MainFrameViewController.class] ||
        [viewController isKindOfClass:DeviceBrowserViewController.class] ||
        [viewController isKindOfClass:StreamFrameViewController.class];
}

- (void)navigationController:(UINavigationController *)navigationController
      willShowViewController:(UIViewController *)viewController animated:(BOOL)animated {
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
        if (@available(iOS 16.0, *)) {
            [viewController setNeedsUpdateOfSupportedInterfaceOrientations];
            [self setNeedsUpdateOfSupportedInterfaceOrientations];
            [self.revealViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        }
        [self performPendingPortraitRestoreIfActive];
        [viewController.view setNeedsLayout];
        [viewController.view layoutIfNeeded];
    }
}

- (BOOL)shouldAutorotate {
    return self.topViewController ? [self.topViewController shouldAutorotate] : [super shouldAutorotate];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return self.topViewController ? [self.topViewController supportedInterfaceOrientations] : [super supportedInterfaceOrientations];
}

@end
