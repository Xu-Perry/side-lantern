#import <UIKit/UIKit.h>
#import <unistd.h>
#import <objc/runtime.h>

// Loaded into the simulator's Debug app to exercise PR1 mobile UX fixes:
// 1) Orientation restore on exit from landscape stream when Portrait Lock is enabled.
// 2) Virtual gamepad overlay isolation, hit-testing, deadzones, and gesture exclusions.

@protocol UxCheckStreamView <NSObject>
@property (nonatomic, readonly) NSInteger touchMode;
@property (nonatomic, readonly, getter=isKeyboardVisible) BOOL keyboardVisible;
- (void)applyOnScreenControlsLevel:(NSInteger)level;
- (NSInteger)getCurrentOscState;
- (void)showOnScreenControls;
- (void)cancelTouchInput;
- (void)showKeyboard;
- (void)hideKeyboard;
- (BOOL)ownsOnScreenControlTouch:(UITouch *)touch;
- (BOOL)shouldOnScreenControlsClaimTouch:(UITouch *)touch;
- (BOOL)hasActiveOnScreenControlTouches;
- (NSSet<UITouch *> *)nonControlTouchesFromSet:(NSSet<UITouch *> *)touches;
- (NSSet<UITouch *> *)nonControlTouchesFromEvent:(UIEvent *)event;
@end

@protocol UxCheckOSC <NSObject>
@property (nonatomic) BOOL separateControlsSurface;
- (BOOL)handleTouchDownEvent:(NSSet *)touches;
- (BOOL)handleTouchMovedEvent:(NSSet *)touches;
- (BOOL)handleTouchUpEvent:(NSSet *)touches;
- (BOOL)handleTouchCancelledEvent:(NSSet *)touches;
- (BOOL)shouldClaimPoint:(CGPoint)point;
- (BOOL)shouldClaimTouch:(UITouch *)touch;
- (BOOL)isPointOnInteractiveControl:(CGPoint)point;
- (BOOL)isTouchOnInteractiveControl:(UITouch *)touch;
- (BOOL)ownsTouch:(UITouch *)touch;
- (BOOL)hasActiveTouches;
- (BOOL)hasActiveInteractiveTouches;
- (BOOL)isPointInDeadZone:(CGPoint)point;
- (void)setLevel:(NSInteger)level;
- (void)show;
- (void)layoutControls;
- (void)cancelTouches;
@end

@protocol UxCheckOverlay <NSObject>
@property (nonatomic, weak) id<UxCheckOSC> controls;
@property (nonatomic) BOOL separateMode;
@end

@protocol UxCheckStreamController <NSObject>
+ (BOOL)shouldRestorePortraitOnExitWithDidForceOrientation:(BOOL)didForceOrientation
                                          entryOrientation:(UIInterfaceOrientation)entryOrientation
                                        currentOrientation:(UIInterfaceOrientation)currentOrientation
                                                     idiom:(UIUserInterfaceIdiom)idiom;
- (void)applyLiveSettings;
- (void)updateKeyboardPanAnimated:(BOOL)animated duration:(NSTimeInterval)duration;
- (void)restoreOrientationOnExit;
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch;
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer;
@end

@protocol UxCheckRevealController <NSObject>
- (id)initWithRearViewController:(UIViewController *)rearViewController frontViewController:(UIViewController *)frontViewController;
- (void)setPrimaryViewController:(UIViewController *)viewController;
@end

@protocol UxCheckNavController <NSObject>
- (void)schedulePortraitRestoreOnMainFrameReturn;
- (void)performPendingPortraitRestoreForApplicationState:(UIApplicationState)applicationState;
- (void)navigationController:(UINavigationController *)navigationController
      willShowViewController:(UIViewController *)viewController animated:(BOOL)animated;
- (void)navigationController:(UINavigationController *)navigationController
       didShowViewController:(UIViewController *)viewController animated:(BOOL)animated;
@end

@protocol UxCheckDataManager <NSObject>
- (id)getSettings;
- (void)saveTouchMode:(NSInteger)mode;
- (void)saveLiveControls:(NSNumber *)controls statistics:(NSNumber *)statistics;
@end

@interface UxMockTouch : NSObject
@property (nonatomic) CGPoint point;
@property (nonatomic, weak) UIView *view;
@property (nonatomic) NSTimeInterval timestamp;
@end

@implementation UxMockTouch
- (UITouchType)type { return UITouchTypeDirect; }
- (CGPoint)locationInView:(UIView *)view {
    if (self.view != nil && view != nil && self.view != view) {
        return [self.view convertPoint:self.point toView:view];
    }
    return self.point;
}
- (CGFloat)force { return 0.5; }
- (CGFloat)maximumPossibleForce { return 1.0; }
- (CGFloat)majorRadius { return 10.0; }
@end

@interface UxMockEvent : NSObject
@property (nonatomic) NSSet *allTouches;
@end
@implementation UxMockEvent
@end

@interface UxMockEdgePanRecognizer : UIScreenEdgePanGestureRecognizer
@property (nonatomic) UIGestureRecognizerState mockedState;
@end
@implementation UxMockEdgePanRecognizer
- (UIGestureRecognizerState)state { return self.mockedState; }
@end

@interface UxMockModalViewController : UIViewController
@property (nonatomic) UIInterfaceOrientationMask mockedOrientations;
@property (nonatomic) BOOL mockedBeingDismissed;
@end
@implementation UxMockModalViewController
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return self.mockedOrientations; }
- (BOOL)isBeingDismissed { return self.mockedBeingDismissed; }
@end

@interface UxMockPresentingRootViewController : UIViewController
@property (nonatomic) UIInterfaceOrientationMask mockedOrientations;
@property (nonatomic, strong) UIViewController *mockedPresentedViewController;
@end
@implementation UxMockPresentingRootViewController
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return self.mockedOrientations; }
- (UIViewController *)presentedViewController { return self.mockedPresentedViewController; }
@end

@interface UxCountingNavigationController : UINavigationController
@property (nonatomic) NSInteger popToRootCount;
@end
@implementation UxCountingNavigationController
- (NSArray<UIViewController *> *)popToRootViewControllerAnimated:(BOOL)animated {
    self.popToRootCount++;
    return [super popToRootViewControllerAnimated:NO];
}
@end

static UIWindowScene *ActiveForegroundWindowScene(void) {
    UIWindowScene *fallback = nil;
    for (UIScene *connectedScene in UIApplication.sharedApplication.connectedScenes) {
        if (![connectedScene isKindOfClass:UIWindowScene.class]) {
            continue;
        }
        UIWindowScene *windowScene = (UIWindowScene *)connectedScene;
        if (windowScene.activationState == UISceneActivationStateForegroundActive) {
            return windowScene;
        }
        if (fallback == nil) {
            fallback = windowScene;
        }
    }
    return fallback;
}

static UIWindow *KeyWindowForScene(UIWindowScene *scene) {
    for (UIWindow *window in scene.windows) {
        if (window.isKeyWindow) {
            return window;
        }
    }
    return scene.windows.firstObject;
}

static void Require(BOOL condition, NSString *message) {
    if (!condition) {
        @throw [NSException exceptionWithName:@"MobileUxPR1CheckFailed" reason:message userInfo:nil];
    }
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

static void CheckOrientationRestoreLogic(void) {
    Class streamClass = NSClassFromString(@"StreamFrameViewController");
    Require(streamClass != nil, @"StreamFrameViewController class not found");

    // 1. Portrait entry + forced landscape + currently landscape -> restore Portrait
    Require([streamClass shouldRestorePortraitOnExitWithDidForceOrientation:YES
                                                           entryOrientation:UIInterfaceOrientationPortrait
                                                         currentOrientation:UIInterfaceOrientationLandscapeRight
                                                                      idiom:UIUserInterfaceIdiomPhone],
            @"Portrait entry + forced landscape on iPhone must restore portrait");
    Require([streamClass shouldRestorePortraitOnExitWithDidForceOrientation:YES
                                                           entryOrientation:UIInterfaceOrientationPortrait
                                                         currentOrientation:UIInterfaceOrientationLandscapeLeft
                                                                      idiom:UIUserInterfaceIdiomPad],
            @"Portrait entry + forced landscape on iPad must restore portrait");

    // 2. Auto-Rotate users (didForceOrientation == NO) must NOT be forcibly twisted back to Portrait
    Require(![streamClass shouldRestorePortraitOnExitWithDidForceOrientation:NO
                                                            entryOrientation:UIInterfaceOrientationPortrait
                                                          currentOrientation:UIInterfaceOrientationLandscapeRight
                                                                       idiom:UIUserInterfaceIdiomPhone],
            @"Auto-Rotate user physically holding landscape on iPhone must not be forced to portrait");
    Require(![streamClass shouldRestorePortraitOnExitWithDidForceOrientation:NO
                                                            entryOrientation:UIInterfaceOrientationPortrait
                                                          currentOrientation:UIInterfaceOrientationLandscapeLeft
                                                                       idiom:UIUserInterfaceIdiomPad],
            @"Auto-Rotate user physically holding landscape on iPad must not be forced to portrait");

    // 3. Landscape entry + forced -> do not force portrait on either idiom
    Require(![streamClass shouldRestorePortraitOnExitWithDidForceOrientation:YES
                                                            entryOrientation:UIInterfaceOrientationLandscapeLeft
                                                          currentOrientation:UIInterfaceOrientationLandscapeRight
                                                                       idiom:UIUserInterfaceIdiomPhone],
            @"Landscape entry on iPhone should not force portrait on exit");

    // 4. Landscape entry + NOT forced -> keep landscape
    Require(![streamClass shouldRestorePortraitOnExitWithDidForceOrientation:NO
                                                            entryOrientation:UIInterfaceOrientationLandscapeLeft
                                                          currentOrientation:UIInterfaceOrientationLandscapeLeft
                                                                       idiom:UIUserInterfaceIdiomPhone],
            @"Natural landscape stream on iPhone without forced rotation should not force portrait");
    Require(![streamClass shouldRestorePortraitOnExitWithDidForceOrientation:NO
                                                            entryOrientation:UIInterfaceOrientationLandscapeRight
                                                          currentOrientation:UIInterfaceOrientationLandscapeRight
                                                                       idiom:UIUserInterfaceIdiomPad],
            @"Natural landscape stream on iPad should not force portrait");

    // 5. Landscape entry + forced on iPad -> do not force portrait when user started in landscape
    Require(![streamClass shouldRestorePortraitOnExitWithDidForceOrientation:YES
                                                            entryOrientation:UIInterfaceOrientationLandscapeLeft
                                                          currentOrientation:UIInterfaceOrientationLandscapeRight
                                                                       idiom:UIUserInterfaceIdiomPad],
            @"iPad landscape entry should not force portrait");

    // 6. Unknown entry + forced -> restore Portrait on both idioms
    Require([streamClass shouldRestorePortraitOnExitWithDidForceOrientation:YES
                                                           entryOrientation:UIInterfaceOrientationUnknown
                                                         currentOrientation:UIInterfaceOrientationLandscapeRight
                                                                      idiom:UIUserInterfaceIdiomPhone],
            @"Unknown entry + forced landscape on iPhone must restore portrait");
    Require([streamClass shouldRestorePortraitOnExitWithDidForceOrientation:YES
                                                           entryOrientation:UIInterfaceOrientationUnknown
                                                         currentOrientation:UIInterfaceOrientationLandscapeRight
                                                                      idiom:UIUserInterfaceIdiomPad],
            @"Unknown entry + forced landscape on iPad must restore portrait");

    // 7. Already portrait -> no redundant restore needed
    Require(![streamClass shouldRestorePortraitOnExitWithDidForceOrientation:YES
                                                            entryOrientation:UIInterfaceOrientationPortrait
                                                          currentOrientation:UIInterfaceOrientationPortrait
                                                                       idiom:UIUserInterfaceIdiomPhone],
            @"Already in portrait should not request redundant portrait restore");

    // 8. SWRevealViewController delegates supportedInterfaceOrientations and shouldAutorotate to frontVC
    Class revealClass = NSClassFromString(@"SWRevealViewController");
    Class navClass = NSClassFromString(@"SideLanternNavigationController");
    Class mainClass = NSClassFromString(@"MainFrameViewController");
    Require(revealClass != nil && navClass != nil && mainClass != nil, @"Container VC classes not found");

    UIViewController *mainVC = [(UICollectionViewController *)[mainClass alloc] initWithCollectionViewLayout:[UICollectionViewFlowLayout new]];
    UINavigationController<UxCheckNavController> *navVC = [[navClass alloc] initWithRootViewController:mainVC];
    UIViewController<UxCheckRevealController> *revealVC = [[revealClass alloc] initWithRearViewController:nil frontViewController:navVC];

    UIViewController<UxCheckStreamController> *streamVC = [streamClass new];
    [navVC pushViewController:streamVC animated:NO];

    [streamVC setValue:@(UIInterfaceOrientationMaskLandscape) forKey:@"_lockedOrientationMask"];
    Require([streamVC supportedInterfaceOrientations] == UIInterfaceOrientationMaskLandscape,
            @"StreamFrameViewController did not report locked landscape mask");
    Require([navVC supportedInterfaceOrientations] == UIInterfaceOrientationMaskLandscape,
            @"SideLanternNavigationController did not delegate supportedInterfaceOrientations");
    Require([revealVC supportedInterfaceOrientations] == UIInterfaceOrientationMaskLandscape,
            @"SWRevealViewController did not delegate supportedInterfaceOrientations to frontViewController");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    Require([revealVC shouldAutorotate] == [navVC shouldAutorotate],
            @"SWRevealViewController did not delegate shouldAutorotate to frontViewController");
#pragma clang diagnostic pop

    // Simulate landscape exit with portrait entry + forced rotation
    [streamVC setValue:@(UIInterfaceOrientationPortrait) forKey:@"_entryOrientation"];
    [streamVC setValue:@YES forKey:@"_entryWasPortrait"];
    [streamVC setValue:@YES forKey:@"_hasCapturedEntryOrientation"];
    [streamVC setValue:@YES forKey:@"_didForceOrientation"];
    [streamVC setValue:@NO forKey:@"_didRestoreOrientationOnExit"];
    [streamVC restoreOrientationOnExit];

    Require([[(id)streamVC valueForKey:@"_lockedOrientationMask"] unsignedIntegerValue] == 0,
            @"restoreOrientationOnExit did not clear _lockedOrientationMask");
    Require([revealVC supportedInterfaceOrientations] == UIInterfaceOrientationMaskAllButUpsideDown,
            @"SWRevealViewController did not unlock orientation after restoreOrientationOnExit");

    // Simulate SideLanternNavigationController returning to MainFrameViewController:
    // Background state must retain pending restore until app becomes active again.
    [navVC schedulePortraitRestoreOnMainFrameReturn];
    Require([[(id)navVC valueForKey:@"_needsPortraitRestoreOnMainFrameReturn"] boolValue],
            @"schedulePortraitRestoreOnMainFrameReturn did not mark pending restore");
    [navVC popToRootViewControllerAnimated:NO];
    [navVC performPendingPortraitRestoreForApplicationState:UIApplicationStateBackground];
    Require([[(id)navVC valueForKey:@"_needsPortraitRestoreOnMainFrameReturn"] boolValue],
            @"Background state must NOT consume pending portrait restore before app becomes active");
    [navVC performPendingPortraitRestoreForApplicationState:UIApplicationStateActive];
    Require(![[(id)navVC valueForKey:@"_needsPortraitRestoreOnMainFrameReturn"] boolValue],
            @"Active state must consume pending portrait restore when MainFrameViewController is top");
    [navVC schedulePortraitRestoreOnMainFrameReturn];
    [navVC navigationController:navVC didShowViewController:mainVC animated:NO];
    Require(![[(id)navVC valueForKey:@"_needsPortraitRestoreOnMainFrameReturn"] boolValue],
            @"didShowViewController:MainFrameViewController did not consume pending portrait restore while active");

    // Verify temporary Portrait restore lock mask propagates through SWRevealViewController and AppDelegate
    id<UIApplicationDelegate> appDelegate = UIApplication.sharedApplication.delegate;
    Require([appDelegate respondsToSelector:@selector(application:supportedInterfaceOrientationsForWindow:)],
            @"AppDelegate must implement application:supportedInterfaceOrientationsForWindow:");
    UIWindow *testWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    testWindow.rootViewController = revealVC;

    UIInterfaceOrientationMask expectedDefault = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad)
        ? UIInterfaceOrientationMaskAll
        : UIInterfaceOrientationMaskAllButUpsideDown;
    Require([appDelegate application:UIApplication.sharedApplication supportedInterfaceOrientationsForWindow:testWindow] == expectedDefault,
            @"AppDelegate must preserve idiom default orientation mask when unlocked");

    [(id)navVC setValue:@(UIInterfaceOrientationMaskPortrait) forKey:@"_portraitRestoreLockMask"];
    Require([navVC supportedInterfaceOrientations] == UIInterfaceOrientationMaskPortrait,
            @"SideLanternNavigationController did not enforce temporary portrait restore lock on MainFrameViewController");
    Require([revealVC supportedInterfaceOrientations] == UIInterfaceOrientationMaskPortrait,
            @"SWRevealViewController did not propagate temporary portrait restore lock");
    Require([appDelegate application:UIApplication.sharedApplication supportedInterfaceOrientationsForWindow:testWindow] == UIInterfaceOrientationMaskPortrait,
            @"AppDelegate did not propagate temporary portrait restore lock");

    // Navigating away from MainFrameViewController must immediately cancel pending restore & clear lock
    [navVC schedulePortraitRestoreOnMainFrameReturn];
    [navVC navigationController:navVC willShowViewController:streamVC animated:NO];
    Require(![[(id)navVC valueForKey:@"_needsPortraitRestoreOnMainFrameReturn"] boolValue],
            @"willShowViewController:StreamFrameViewController must cancel pending portrait restore");
    Require([[(id)navVC valueForKey:@"_portraitRestoreLockMask"] unsignedIntegerValue] == 0,
            @"willShowViewController:StreamFrameViewController must release temporary portrait restore lock");

    // Cancelled interactive pop returning to StreamFrameViewController must also clean up stale restore state
    [navVC schedulePortraitRestoreOnMainFrameReturn];
    [(id)navVC setValue:@(UIInterfaceOrientationMaskPortrait) forKey:@"_portraitRestoreLockMask"];
    NSUInteger genBeforeCancel = [[(id)navVC valueForKey:@"_portraitRestoreGeneration"] unsignedIntegerValue];
    [navVC navigationController:navVC didShowViewController:streamVC animated:NO];
    Require(![[(id)navVC valueForKey:@"_needsPortraitRestoreOnMainFrameReturn"] boolValue],
            @"didShowViewController:StreamFrameViewController must cancel stale pending portrait restore");
    Require([[(id)navVC valueForKey:@"_portraitRestoreLockMask"] unsignedIntegerValue] == 0,
            @"didShowViewController:StreamFrameViewController must release stale portrait restore lock");
    Require([[(id)navVC valueForKey:@"_portraitRestoreGeneration"] unsignedIntegerValue] > genBeforeCancel,
            @"Cancelling portrait restore lock must bump _portraitRestoreGeneration to invalidate queued retries");

    // Verify AppDelegate propagates StreamFrameViewController landscape lock
    [navVC pushViewController:streamVC animated:NO];
    [streamVC setValue:@(UIInterfaceOrientationMaskLandscape) forKey:@"_lockedOrientationMask"];
    Require([appDelegate application:UIApplication.sharedApplication supportedInterfaceOrientationsForWindow:testWindow] == UIInterfaceOrientationMaskLandscape,
            @"AppDelegate did not propagate StreamFrameViewController landscape lock");
    [streamVC setValue:@(0) forKey:@"_lockedOrientationMask"];
    [navVC popToRootViewControllerAnimated:NO];

    // Verify AppDelegate respects active presentedViewController instead of forcing underlying lock onto modals
    UxMockPresentingRootViewController *mockRoot = [UxMockPresentingRootViewController new];
    mockRoot.mockedOrientations = UIInterfaceOrientationMaskPortrait;
    UxMockModalViewController *mockModal = [UxMockModalViewController new];
    mockModal.mockedOrientations = UIInterfaceOrientationMaskLandscape;
    mockModal.mockedBeingDismissed = NO;
    mockRoot.mockedPresentedViewController = mockModal;
    testWindow.rootViewController = mockRoot;
    Require([appDelegate application:UIApplication.sharedApplication supportedInterfaceOrientationsForWindow:testWindow] == UIInterfaceOrientationMaskLandscape,
            @"AppDelegate must delegate supportedInterfaceOrientations to active presentedViewController");
    mockModal.mockedBeingDismissed = YES;
    Require([appDelegate application:UIApplication.sharedApplication supportedInterfaceOrientationsForWindow:testWindow] == UIInterfaceOrientationMaskPortrait,
            @"AppDelegate must ignore a presentedViewController that isBeingDismissed");
    testWindow.rootViewController = nil;

    // Verify edgeSwiped: only fires on Began and returnToMainFrame guards against re-entrancy
    UIViewController *dummyRoot = [UIViewController new];
    UxCountingNavigationController *countingNav = [[UxCountingNavigationController alloc] initWithRootViewController:dummyRoot];
    UIViewController<UxCheckStreamController> *swipeStreamVC = [streamClass new];
    [countingNav pushViewController:swipeStreamVC animated:NO];
    UxMockEdgePanRecognizer *mockEdge = [UxMockEdgePanRecognizer new];
    mockEdge.mockedState = UIGestureRecognizerStateChanged;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [swipeStreamVC performSelector:NSSelectorFromString(@"edgeSwiped:") withObject:mockEdge];
    mockEdge.mockedState = UIGestureRecognizerStateEnded;
    [swipeStreamVC performSelector:NSSelectorFromString(@"edgeSwiped:") withObject:mockEdge];
    Require(countingNav.popToRootCount == 0,
            @"edgeSwiped: must ignore Changed and Ended recognizer states");
    mockEdge.mockedState = UIGestureRecognizerStateBegan;
    [swipeStreamVC performSelector:NSSelectorFromString(@"edgeSwiped:") withObject:mockEdge];
    Require(countingNav.popToRootCount == 1,
            @"edgeSwiped: must trigger returnToMainFrame on Began");
    // Repeated trigger must be blocked by _isReturningToMainFrame
    [swipeStreamVC performSelector:NSSelectorFromString(@"returnToMainFrame")];
    Require(countingNav.popToRootCount == 1,
            @"returnToMainFrame must guard against re-entrant popToRootViewControllerAnimated: calls");
#pragma clang diagnostic pop

    [revealVC setPrimaryViewController:mainVC];

    puts("PR1 Task 1 checks passed: AppDelegate + modal + SWRevealViewController delegation, orientation restore predicate, temporary portrait lock, edgeSwiped/returnToMainFrame re-entrancy guard, and MainFrame return hook.");
}

static void CheckOverlayAndTouchIsolation(void) {
    UIWindowScene *scene = ActiveForegroundWindowScene();
    UIWindow *window = KeyWindowForScene(scene);
    UINavigationController *navigation = (id)window.rootViewController;
    UIViewController<UxCheckStreamController> *controller = (id)navigation.topViewController;
    UIView<UxCheckStreamView> *stream = [(id)controller valueForKey:@"_streamView"];
    UIScrollView *scrollView = [(id)controller valueForKey:@"_scrollView"];
    UIView<UxCheckOverlay> *overlay = [(id)controller valueForKey:@"_controlsSurface"];
    id<UxCheckOSC> osc = [(id)stream valueForKey:@"onScreenControls"];
    UIScreenEdgePanGestureRecognizer *exitSwipe = [(id)controller valueForKey:@"_exitSwipeRecognizer"];
    id<UxCheckDataManager> data = [NSClassFromString(@"DataManager") new];

    Require(stream != nil && scrollView != nil && overlay != nil && osc != nil,
            @"Stream preview missing streamView, scrollView, controlsSurface, or onScreenControls");

    id savedSettings = [data getSettings];
    NSInteger savedTouchMode = [[savedSettings valueForKey:@"touchMode"] integerValue];
    NSNumber *savedControls = [savedSettings valueForKey:@"onscreenControls"];

    @try {
        // Ensure TouchModeRelative + Full OSC
        [data saveTouchMode:0];
        [data saveLiveControls:@3 statistics:nil];
        [controller applyLiveSettings];
        [stream showOnScreenControls];
        [controller.view setNeedsLayout];
        [controller.view layoutIfNeeded];

        // 1. Verify OSC lives in OnScreenControlsOverlayView sibling above _scrollView (NOT inside _scrollView / _streamView)
        Require([overlay isKindOfClass:NSClassFromString(@"OnScreenControlsOverlayView")],
                @"_controlsSurface is not an OnScreenControlsOverlayView");
        Require(![overlay isDescendantOfView:scrollView],
                @"OnScreenControlsOverlayView must NOT be inside _scrollView");
        Require(![overlay isDescendantOfView:stream],
                @"OnScreenControlsOverlayView must NOT be inside _streamView");
        Require(!overlay.hidden && !overlay.opaque && !overlay.separateMode,
                @"Overlay should be visible, transparent, and non-separate in normal mode");
        Require([(id)osc valueForKey:@"_view"] == overlay,
                @"OnScreenControls _view must be OnScreenControlsOverlayView");

        CALayer *aButton = [(id)osc valueForKey:@"_aButton"];
        CALayer *leftStickBg = [(id)osc valueForKey:@"_leftStickBackground"];
        CALayer *leftStick = [(id)osc valueForKey:@"_leftStick"];
        CALayer *rightStickBg = [(id)osc valueForKey:@"_rightStickBackground"];
        CALayer *rightStick = [(id)osc valueForKey:@"_rightStick"];
        Require(aButton.superlayer == overlay.layer,
                @"OSC button layer must be mounted in OnScreenControlsOverlayView.layer, not _streamView.layer");
        Require(!CGRectIsEmpty(aButton.frame) && !CGRectIsEmpty(leftStickBg.frame) && !CGRectIsEmpty(rightStickBg.frame),
                @"OSC layers have empty frames after layout");

        // 2. Verify OnScreenControlsOverlayView pointInside:withEvent:
        CGPoint aCenter = CGPointMake(CGRectGetMidX(aButton.frame), CGRectGetMidY(aButton.frame));
        CGPoint aDeadzone = CGPointMake(CGRectGetMinX(aButton.frame) - 8, CGRectGetMidY(aButton.frame));
        CGPoint emptyCenterTop = CGPointMake(CGRectGetMidX(overlay.bounds), 24);
        Require([overlay pointInside:aCenter withEvent:nil],
                @"Overlay must claim point on A button");
        Require([overlay pointInside:aDeadzone withEvent:nil],
                @"Overlay must claim point in A button deadzone padding");
        Require(![overlay pointInside:emptyCenterTop withEvent:nil],
                @"Overlay must pass empty screen area through to _scrollView");

        // 3. Verify expanded outer-ring hit-test for Left and Right analog sticks (outside inner nub!)
        CGPoint lsOuterEdge = CGPointMake(CGRectGetMaxX(leftStickBg.frame) - 2, CGRectGetMidY(leftStickBg.frame));
        Require(!CGRectContainsPoint(leftStick.frame, lsOuterEdge),
                @"Test precondition failed: lsOuterEdge should be outside inner stick nub");
        Require([overlay pointInside:lsOuterEdge withEvent:nil],
                @"Overlay must claim point on Left Stick outer ring");

        UxMockTouch *lsTouch = [UxMockTouch new];
        lsTouch.view = overlay;
        lsTouch.point = lsOuterEdge;
        lsTouch.timestamp = NSProcessInfo.processInfo.systemUptime;
        [overlay touchesBegan:(id)[NSSet setWithObject:lsTouch] withEvent:nil];
        Require([(id)osc valueForKey:@"_lsTouch"] == lsTouch,
                @"Touching Left Stick outer ring must activate _lsTouch (not deadzone)");
        Require(CGRectGetMidX(leftStick.frame) > CGRectGetMidX(leftStickBg.frame) + 10,
                @"Touching Left Stick outer ring should deflect left stick nub");

        // 4. Verify UIGestureRecognizerDelegate exclusions while OSC touch is active AND for OSC-claimed touch
        id<UIGestureRecognizerDelegate> scrollDelegate = (id<UIGestureRecognizerDelegate>)scrollView;
        UxMockTouch *emptyTouch = [UxMockTouch new];
        emptyTouch.view = stream;
        emptyTouch.point = [overlay convertPoint:emptyCenterTop toView:stream];
        emptyTouch.timestamp = NSProcessInfo.processInfo.systemUptime;

        Require(![scrollDelegate gestureRecognizer:scrollView.pinchGestureRecognizer shouldReceiveTouch:(id)emptyTouch],
                @"ScrollView pinch must reject touches while an OSC touch is active");
        Require(![scrollDelegate gestureRecognizer:scrollView.panGestureRecognizer shouldReceiveTouch:(id)emptyTouch],
                @"ScrollView pan must reject touches while an OSC touch is active");
        Require(![controller gestureRecognizer:exitSwipe shouldReceiveTouch:(id)emptyTouch],
                @"Exit swipe must reject touches while an OSC touch is active");
        Require(![scrollDelegate gestureRecognizerShouldBegin:scrollView.pinchGestureRecognizer],
                @"ScrollView pinch must not begin while an OSC touch is active");
        Require(![scrollDelegate gestureRecognizerShouldBegin:scrollView.panGestureRecognizer],
                @"ScrollView pan must not begin while an OSC touch is active");
        Require(![controller gestureRecognizerShouldBegin:exitSwipe],
                @"Exit swipe must not begin while an OSC touch is active");

        // 5. Verify per-touch isolation: holding Left Stick + touching StreamView must NOT trigger 2-finger right-click or 3-finger keyboard
        id relativeHandler = [(id)stream valueForKey:@"touchHandler"];
        Require([relativeHandler isKindOfClass:NSClassFromString(@"RelativeTouchHandler")],
                @"Expected RelativeTouchHandler in touchpad mode");
        UxMockEvent *comboEvent = [UxMockEvent new];
        comboEvent.allTouches = [NSSet setWithObjects:lsTouch, emptyTouch, nil];
        [stream touchesBegan:(id)[NSSet setWithObject:emptyTouch] withEvent:(id)comboEvent];
        Require([[relativeHandler valueForKey:@"peakTouchCount"] unsignedIntegerValue] == 1,
                @"OSC touch leaked into RelativeTouchHandler peakTouchCount (mis-triggered 2-finger gesture)");
        [stream touchesEnded:(id)[NSSet setWithObject:emptyTouch] withEvent:(id)comboEvent];
        Require([[relativeHandler valueForKey:@"pendingClickButton"] integerValue] == 1,
                @"Holding stick + tapping screen should send LEFT click (1), not RIGHT click (3)");
        Require([[relativeHandler valueForKey:@"peakTouchCount"] unsignedIntegerValue] == 0,
                @"RelativeTouchHandler peakTouchCount did not reset when stream finger lifted while OSC finger remained down");

        // Hold a second OSC touch (A button) + tap StreamView => 3 total touches, only 1 non-OSC touch -> NO keyboard!
        UxMockTouch *aTouch = [UxMockTouch new];
        aTouch.view = overlay;
        aTouch.point = aCenter;
        aTouch.timestamp = NSProcessInfo.processInfo.systemUptime;
        [overlay touchesBegan:(id)[NSSet setWithObject:aTouch] withEvent:nil];
        Require([(id)osc valueForKey:@"_aTouch"] == aTouch, @"A button touch was not claimed");

        UxMockTouch *screenTap = [UxMockTouch new];
        screenTap.view = stream;
        screenTap.point = [overlay convertPoint:emptyCenterTop toView:stream];
        screenTap.timestamp = NSProcessInfo.processInfo.systemUptime;
        UxMockEvent *threeTouchEvent = [UxMockEvent new];
        threeTouchEvent.allTouches = [NSSet setWithObjects:lsTouch, aTouch, screenTap, nil];
        [stream touchesBegan:(id)[NSSet setWithObject:screenTap] withEvent:(id)threeTouchEvent];
        Require(!stream.keyboardVisible,
                @"Holding 2 OSC controls + 1 screen touch must NOT mis-trigger 3-finger keyboard");
        Require([[relativeHandler valueForKey:@"peakTouchCount"] unsignedIntegerValue] == 1,
                @"Holding 2 OSC controls + 1 screen touch leaked into RelativeTouchHandler touch count");
        [stream touchesEnded:(id)[NSSet setWithObject:screenTap] withEvent:(id)threeTouchEvent];

        // 6. Verify touchesCancelled: releases stuck OSC controls (overlay view AND StreamView)
        [overlay touchesCancelled:(id)[NSSet setWithObjects:lsTouch, aTouch, nil] withEvent:nil];
        Require(![osc hasActiveTouches],
                @"Overlay touchesCancelled: left active OSC touches stuck");
        Require([(id)osc valueForKey:@"_lsTouch"] == nil && [(id)osc valueForKey:@"_aTouch"] == nil,
                @"Overlay touchesCancelled: did not clear _lsTouch / _aTouch");
        Require([(id)osc valueForKey:@"l3TouchStart"] == nil,
                @"Cancelled stick touch should not arm L3 double-tap timer");

        // Test Right Stick outer ring + StreamView touchesCancelled: forwarding
        CGPoint rsOuterEdge = CGPointMake(CGRectGetMinX(rightStickBg.frame) + 2, CGRectGetMidY(rightStickBg.frame));
        Require(!CGRectContainsPoint(rightStick.frame, rsOuterEdge),
                @"Test precondition failed: rsOuterEdge should be outside inner right stick nub");
        UxMockTouch *rsTouch = [UxMockTouch new];
        rsTouch.view = overlay;
        rsTouch.point = rsOuterEdge;
        [overlay touchesBegan:(id)[NSSet setWithObject:rsTouch] withEvent:nil];
        Require([(id)osc valueForKey:@"_rsTouch"] == rsTouch,
                @"Touching Right Stick outer ring must activate _rsTouch");
        [stream touchesCancelled:(id)[NSSet setWithObject:rsTouch] withEvent:nil];
        Require(![osc hasActiveTouches] && [(id)osc valueForKey:@"_rsTouch"] == nil,
                @"StreamView touchesCancelled: did not forward cancellation to OSC");

        // 7. Verify gesture delegate rejects OSC-claimed touch even when no prior touch is active, and allows empty touch
        UxMockTouch *aClaimTouch = [UxMockTouch new];
        aClaimTouch.view = overlay;
        aClaimTouch.point = aCenter;
        Require(![scrollDelegate gestureRecognizer:scrollView.pinchGestureRecognizer shouldReceiveTouch:(id)aClaimTouch],
                @"Pinch must reject touch starting on OSC button");
        Require(![scrollDelegate gestureRecognizer:scrollView.panGestureRecognizer shouldReceiveTouch:(id)aClaimTouch],
                @"Pan must reject touch starting on OSC button");
        Require(![controller gestureRecognizer:exitSwipe shouldReceiveTouch:(id)aClaimTouch],
                @"Exit swipe must reject touch starting on OSC button");

        Require([scrollDelegate gestureRecognizer:scrollView.pinchGestureRecognizer shouldReceiveTouch:(id)emptyTouch],
                @"Pinch should allow empty-area touch when no OSC touches are active");
        Require([scrollDelegate gestureRecognizer:scrollView.panGestureRecognizer shouldReceiveTouch:(id)emptyTouch],
                @"Pan should allow empty-area touch when no OSC touches are active");
        Require([controller gestureRecognizer:exitSwipe shouldReceiveTouch:(id)emptyTouch],
                @"Exit swipe should allow empty-area touch when no OSC touches are active");

        // 7b. Verify left-edge exit swipe at (4, MidY) is NOT blocked in Landscape Full OSC
        CGPoint leftEdgePoint = CGPointMake(4, CGRectGetMidY(overlay.bounds));
        Require(![osc isPointOnInteractiveControl:leftEdgePoint],
                @"Left screen edge (4, MidY) must not be treated as an interactive OSC control");
        UxMockTouch *leftEdgeTouch = [UxMockTouch new];
        leftEdgeTouch.view = overlay;
        leftEdgeTouch.point = leftEdgePoint;
        Require([controller gestureRecognizer:exitSwipe shouldReceiveTouch:(id)leftEdgeTouch],
                @"Left-edge exit swipe at (4, MidY) must not be blocked by OSC full-edge deadzone");
        // Even if the edge touch lands in _deadTouches on touchesBegan:, exitSwipe must still be allowed to begin
        [overlay touchesBegan:(id)[NSSet setWithObject:leftEdgeTouch] withEvent:nil];
        Require(![osc hasActiveInteractiveTouches],
                @"Deadzone touch at left edge must not count as an active interactive control touch");
        Require([controller gestureRecognizerShouldBegin:exitSwipe],
                @"Left-edge exit swipe must still begin when only a deadzone touch is present");
        [overlay touchesCancelled:(id)[NSSet setWithObject:leftEdgeTouch] withEvent:nil];

        // 7c. Verify shouldClaimPoint: guards view hidden / interaction disabled / alpha < 0.01
        overlay.hidden = YES;
        Require(![osc shouldClaimPoint:aCenter] && ![osc isPointOnInteractiveControl:aCenter],
                @"Hidden overlay view must not claim points");
        overlay.hidden = NO;
        overlay.userInteractionEnabled = NO;
        Require(![osc shouldClaimPoint:aCenter],
                @"Non-interactive overlay view must not claim points");
        overlay.userInteractionEnabled = YES;
        overlay.alpha = 0.0;
        Require(![osc shouldClaimPoint:aCenter],
                @"Transparent (alpha < 0.01) overlay view must not claim points");
        overlay.alpha = 1.0;

        // 7d. Verify cancelTouches uses cancellation semantics (clears stick without arming L3 timer)
        [overlay touchesBegan:(id)[NSSet setWithObject:lsTouch] withEvent:nil];
        Require([(id)osc valueForKey:@"_lsTouch"] == lsTouch, @"Left stick touch should be active before cancelTouches");
        [osc cancelTouches];
        Require(![osc hasActiveTouches] && [(id)osc valueForKey:@"l3TouchStart"] == nil,
                @"cancelTouches must release stick touch without arming l3TouchStart");

        // 8. Verify isL3R3DeadZone zero-width bug fix (level = OnScreenControlsLevelAutoGCExtendedGamepad = 5)
        [osc setLevel:5];
        CALayer *l3Button = [(id)osc valueForKey:@"_l3Button"];
        Require(l3Button.superlayer == overlay.layer && !CGRectIsEmpty(l3Button.frame),
                @"L3 button layer should be visible in AutoGCExtendedGamepad level");
        CGPoint l3DeadzonePoint = CGPointMake(CGRectGetMidX(l3Button.frame), CGRectGetMaxY(l3Button.frame) + 6);
        Require([osc isPointInDeadZone:l3DeadzonePoint],
                @"isL3R3DeadZone zero-width bug: point below L3 button must be inside deadzone");
        Require([overlay pointInside:l3DeadzonePoint withEvent:nil],
                @"Overlay must claim point in L3 deadzone");

        // 9. Verify updateKeyboardPanAnimated: keeps 2-finger pan disabled while OSC is visible
        [osc setLevel:3];
        [stream showKeyboard];
        [(id)controller setValue:@260.0 forKey:@"_keyboardOverlap"];
        [controller updateKeyboardPanAnimated:NO duration:0];
        Require(!scrollView.panGestureRecognizer.enabled && !scrollView.pinchGestureRecognizer.enabled,
                @"updateKeyboardPanAnimated: must keep 2-finger pan disabled while OSC is visible");

        // When OSC is Off in relative mode with keyboard visible, 2-finger keyboard pan can activate
        [stream applyOnScreenControlsLevel:0];
        [controller updateKeyboardPanAnimated:NO duration:0];
        Require(scrollView.panGestureRecognizer.enabled && !scrollView.pinchGestureRecognizer.enabled,
                @"Keyboard pan should enable in relative mode when OSC is Off");
        [stream hideKeyboard];
        [(id)controller setValue:@0.0 forKey:@"_keyboardOverlap"];
        [controller updateKeyboardPanAnimated:NO duration:0];
        Require(!scrollView.panGestureRecognizer.enabled && !scrollView.pinchGestureRecognizer.enabled,
                @"Hiding keyboard in relative mode must disable 2-finger pan");

        // 10. When OSC is Off, overlay passes all points through
        Require(![overlay pointInside:aCenter withEvent:nil],
                @"Overlay must pass through all points when OSC is Off");

        puts("PR1 Task 2 checks passed: overlay hierarchy, pointInside passthrough, stick outer ring, L3R3 deadzone fix, gesture exclusions, keyboard pan guard, touchesCancelled, and per-touch isolation.");
    } @finally {
        [stream hideKeyboard];
        [stream cancelTouchInput];
        [data saveLiveControls:savedControls statistics:nil];
        [data saveTouchMode:savedTouchMode];
        [controller applyLiveSettings];
    }
}

static BOOL WaitForConditionOnMain(NSTimeInterval timeoutSeconds, BOOL (^predicate)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeoutSeconds];
    while ([deadline timeIntervalSinceNow] > 0) {
        __block BOOL met = NO;
        OnMain(^{
            met = predicate();
        });
        if (met) {
            return YES;
        }
        usleep(50000);
    }
    return NO;
}

static void CheckLiveAnimatedPortraitRestore(void) {
    __block UIWindowScene *scene = nil;
    __block UIWindow *window = nil;
    __block UIViewController *savedRoot = nil;
    __block UINavigationController *nav = nil;
    __block UIViewController *streamVC = nil;
    __block NSUInteger baselineGeneration = 0;

    OnMain(^{
        scene = ActiveForegroundWindowScene();
        window = KeyWindowForScene(scene);
        Require(scene != nil && window != nil, @"Live animated portrait restore requires active window scene");
        savedRoot = window.rootViewController;

        NSString *storyboardName = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? @"iPad" : @"iPhone";
        UIStoryboard *storyboard = [UIStoryboard storyboardWithName:storyboardName bundle:nil];
        UIViewController *revealRoot = [storyboard instantiateInitialViewController];
        window.rootViewController = revealRoot;
        [window layoutIfNeeded];

        nav = [revealRoot valueForKey:@"frontViewController"];
        Require([nav isKindOfClass:NSClassFromString(@"SideLanternNavigationController")],
                @"Storyboard frontViewController must be SideLanternNavigationController");
        Require([nav.viewControllers.firstObject isKindOfClass:NSClassFromString(@"MainFrameViewController")],
                @"SideLanternNavigationController root must be MainFrameViewController");

        // Ensure we start in Portrait before pushing stream
        if (!UIInterfaceOrientationIsPortrait(scene.interfaceOrientation)) {
            UIWindowSceneGeometryPreferencesIOS *portraitPrefs =
                [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskPortrait];
            [scene requestGeometryUpdateWithPreferences:portraitPrefs errorHandler:nil];
        }
    });

    Require(WaitForConditionOnMain(2.0, ^BOOL {
        return UIInterfaceOrientationIsPortrait(scene.interfaceOrientation) &&
            window.bounds.size.width < window.bounds.size.height;
    }), @"Live check did not start in Portrait");

    OnMain(^{
        UIViewController *mainVC = nav.viewControllers.firstObject;
        streamVC = [mainVC.storyboard instantiateViewControllerWithIdentifier:@"streamFrame"];
        id config = [NSClassFromString(@"StreamConfiguration") new];
        [config setValue:@1920 forKey:@"width"];
        [config setValue:@1080 forKey:@"height"];
        [config setValue:@60 forKey:@"frameRate"];
        [config setValue:@"Desktop" forKey:@"appName"];
        [streamVC setValue:config forKey:@"streamConfig"];
        [nav pushViewController:streamVC animated:YES];
    });

    Require(WaitForConditionOnMain(2.0, ^BOOL {
        return nav.topViewController == streamVC && nav.transitionCoordinator == nil;
    }), @"StreamFrameViewController push animation did not settle");

    OnMain(^{
        Require([[streamVC valueForKey:@"_hasCapturedEntryOrientation"] boolValue] &&
                UIInterfaceOrientationIsPortrait([[streamVC valueForKey:@"_entryOrientation"] integerValue]),
                @"StreamFrameViewController must capture Portrait entry orientation before rotation");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [streamVC performSelector:NSSelectorFromString(@"toggleStreamOrientation")];
#pragma clang diagnostic pop
    });

    Require(WaitForConditionOnMain(2.5, ^BOOL {
        return UIInterfaceOrientationIsLandscape(scene.interfaceOrientation) &&
            window.bounds.size.width > window.bounds.size.height;
    }), @"toggleStreamOrientation did not rotate scene to Landscape");

    // Exit stream via animated pop (the exact real-device path that previously hit UISceneErrorDomain 101)
    OnMain(^{
        baselineGeneration = [[nav valueForKey:@"_portraitRestoreGeneration"] unsignedIntegerValue];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [streamVC performSelector:NSSelectorFromString(@"returnToMainFrame")];
#pragma clang diagnostic pop
    });

    Require(WaitForConditionOnMain(3.0, ^BOOL {
        return [nav.topViewController isKindOfClass:NSClassFromString(@"MainFrameViewController")] &&
            UIInterfaceOrientationIsPortrait(scene.interfaceOrientation) &&
            window.bounds.size.width < window.bounds.size.height;
    }), @"Animated stream exit from Landscape did not restore Portrait on MainFrameViewController");

    Require(WaitForConditionOnMain(2.0, ^BOOL {
        return ![[nav valueForKey:@"_needsPortraitRestoreOnMainFrameReturn"] boolValue] &&
            [[nav valueForKey:@"_portraitRestoreLockMask"] unsignedIntegerValue] == 0 &&
            [[nav valueForKey:@"_portraitRestoreGeneration"] unsignedIntegerValue] > baselineGeneration;
    }), @"Portrait restore path did not execute (_portraitRestoreGeneration) or release temporary lock");

    OnMain(^{
        window.rootViewController = savedRoot;
    });

    puts("PR1 Task 1 live animated check passed: Portrait -> Stream -> Landscape -> animated pop restored Portrait, verified generation > baseline, and released temporary lock.");
}

__attribute__((constructor)) static void StartMobileUxPR1Check(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            OnMain(^{
                CheckOrientationRestoreLogic();
                CheckOverlayAndTouchIsolation();
            });
            CheckLiveAnimatedPortraitRestore();
            fflush(stdout);
            _exit(0);
        } @catch (NSException *exception) {
            fprintf(stderr, "MobileUxPR1Check failed: %s\n", exception.description.UTF8String);
            fflush(stderr);
            _exit(1);
        }
    });
}
