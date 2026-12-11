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

#define UPDATE_BUTTON(x, y) (buttonFlags = \
(y) ? (buttonFlags | (x)) : (buttonFlags & ~(x)))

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
    
    NSDate* l3TouchStart;
    NSDate* r3TouchStart;
    
    BOOL l3Set;
    BOOL r3Set;
    
    BOOL _iPad;
    CGRect _controlArea;
    __weak UIView* _view;
    CGRect _lastBounds;
    UIEdgeInsets _lastInsets;
    OnScreenControlsLevel _level;
    BOOL _visible;
    
    __weak ControllerSupport *_controllerSupport;
    Controller *_controller;
    NSMutableArray* _deadTouches;
    BOOL _swapABXY;
}

static const float EDGE_WIDTH = .05;

//static const float BUTTON_SIZE = 50;
static const float BUTTON_DIST = 20;
static float BUTTON_CENTER_X;
static float BUTTON_CENTER_Y;

static const float D_PAD_DIST = 10;
static float D_PAD_CENTER_X;
static float D_PAD_CENTER_Y;

static const float DEAD_ZONE_PADDING = 15;

static const double STICK_CLICK_RATE = 100;
static const float STICK_DEAD_ZONE = .1;
static float STICK_INNER_SIZE;
static float STICK_OUTER_SIZE;
static float LS_CENTER_X;
static float LS_CENTER_Y;
static float RS_CENTER_X;
static float RS_CENTER_Y;

static float START_X;
static float START_Y;

static float SELECT_X;
static float SELECT_Y;

static float R1_X;
static float R1_Y;
static float R2_X;
static float R2_Y;
static float R3_X;
static float R3_Y;
static float L1_X;
static float L1_Y;
static float L2_X;
static float L2_Y;
static float L3_X;
static float L3_Y;

- (id) initWithView:(UIView*)view controllerSup:(ControllerSupport*)controllerSupport streamConfig:(StreamConfiguration*)streamConfig {
    self = [self init];
    _view = view;
    _controllerSupport = controllerSupport;
    _controller = [controllerSupport getOscController];
    _deadTouches = [[NSMutableArray alloc] init];
    _swapABXY = streamConfig.swapABXYButtons;
    
    _iPad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);
    _controlArea = CGRectMake(0, 0, _view.frame.size.width, _view.frame.size.height);
    if (_iPad)
    {
        // Cut down the control area on an iPad so the controls are more reachable
        _controlArea.size.height = _view.frame.size.height / 2.0;
        _controlArea.origin.y = _view.frame.size.height - _controlArea.size.height;
    }
    else
    {
        _controlArea.origin.x = _controlArea.size.width * EDGE_WIDTH;
        _controlArea.size.width -= _controlArea.origin.x * 2;
    }
    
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
    _leftStickBackground = [CALayer layer];
    _rightStickBackground = [CALayer layer];
    _leftStick = [CALayer layer];
    _rightStick = [CALayer layer];
    
    return self;
}

- (void) show {
    _visible = YES;
    _lastBounds = CGRectNull;
        
    [self layoutControls];
}

- (void)cancelTouches {
    NSMutableSet *touches = [NSMutableSet setWithArray:_deadTouches];
    UITouch *active[] = {_aTouch, _bTouch, _xTouch, _yTouch, _dpadTouch, _lsTouch, _rsTouch,
        _startTouch, _selectTouch, _r1Touch, _r2Touch, _r3Touch, _l1Touch, _l2Touch, _l3Touch};
    for (NSUInteger i = 0; i < sizeof(active) / sizeof(*active); i++) {
        if (active[i]) [touches addObject:active[i]];
    }
    [self handleTouchCancelledEvent:touches];
    if (l3Set || r3Set) {
        [_controllerSupport clearButtonFlag:_controller flags:LS_CLK_FLAG | RS_CLK_FLAG];
        [_controllerSupport updateFinished:_controller];
        l3Set = r3Set = NO;
    }
}

- (void)setView:(UIView *)view {
    if (_view == view) return;
    [self cancelTouches];
    [self hideButtons]; [self hideBumpers]; [self hideTriggers];
    [self hideStartSelect]; [self hideSticks]; [self hideL3R3];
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
    CGRect bounds = _view.bounds;
    UIEdgeInsets insets = _view.safeAreaInsets;
    if (CGRectEqualToRect(bounds, _lastBounds) && UIEdgeInsetsEqualToEdgeInsets(insets, _lastInsets)) return;
    [self cancelTouches];
    _lastBounds = bounds;
    _lastInsets = insets;
    _controlArea = UIEdgeInsetsInsetRect(bounds, insets);
    if (_separateControlsSurface) {
        // Keep the settings entry clear of the shoulder buttons in the
        // separate controls region.
        _controlArea.origin.y += 64;
        _controlArea.size.height = MAX(0, _controlArea.size.height - 64);
    }
    if (_iPad && !_separateControlsSurface) {
        _controlArea.origin.y += _controlArea.size.height / 2;
        _controlArea.size.height /= 2;
    }
    else {
        CGFloat edge = _controlArea.size.width * EDGE_WIDTH;
        _controlArea.origin.x += edge;
        _controlArea.size.width -= edge * 2;
    }
    if (_visible) [self updateControls];
}

- (void) setLevel:(OnScreenControlsLevel)level {
    if (_level != level) [self cancelTouches];
    _level = level;
    
    // Only update controls if we're showing, otherwise
    // show will do it for us.
    if (_visible) {
        [self updateControls];
    }
}

- (OnScreenControlsLevel) getLevel {
    return _level;
}

- (void) updateControls {
    switch (_level) {
        case OnScreenControlsLevelOff:
            [self hideButtons];
            [self hideBumpers];
            [self hideTriggers];
            [self hideStartSelect];
            [self hideSticks];
            [self hideL3R3];
            break;
        case OnScreenControlsLevelAutoGCGamepad:
            // GCGamepad is missing triggers, both analog sticks,
            // and the select button
            [self setupGamepadControls];
            
            [self hideButtons];
            [self hideBumpers];
            [self hideL3R3];
            [self drawTriggers];
            [self drawStartSelect];
            [self drawSticks];
            break;
        case OnScreenControlsLevelAutoGCExtendedGamepad:
            // GCExtendedGamepad is missing R3, L3, and select
            [self setupExtendedGamepadControls];
            
            [self hideButtons];
            [self hideBumpers];
            [self hideTriggers];
            [self drawStartSelect];
            [self hideSticks];
            [self drawL3R3];
            break;
        case OnScreenControlsLevelAutoGCExtendedGamepadWithStickButtons:
            // This variant of GCExtendedGamepad has L3 and R3 but
            // is still missing Select
            [self setupExtendedGamepadControls];
            
            [self hideButtons];
            [self hideBumpers];
            [self hideTriggers];
            [self hideL3R3];
            [self drawStartSelect];
            [self hideSticks];
            break;
        case OnScreenControlsLevelSimple:
            [self setupSimpleControls];
            
            [self hideTriggers];
            [self hideL3R3];
            [self hideBumpers];
            [self hideSticks];
            [self drawStartSelect];
            [self drawButtons];
            break;
        case OnScreenControlsLevelFull:
            [self setupComplexControls];
            
            [self drawButtons];
            [self drawStartSelect];
            [self drawBumpers];
            [self drawTriggers];
            [self drawSticks];
            [self hideL3R3]; // Full controls don't need these they have the sticks
            break;
        default:
            Log(LOG_W, @"Unknown on-screen controls level: %d", (int)_level);
            break;
    }
}

// For GCExtendedGamepad controls we move start, select, L3, and R3 to the button
- (void) setupExtendedGamepadControls {
    // Start with the default complex layout
    [self setupComplexControls];
    
    START_X = _controlArea.size.width * .95 + _controlArea.origin.x;
    START_Y = _controlArea.size.height * .9 + _controlArea.origin.y;
    SELECT_X = _controlArea.size.width * .05 + _controlArea.origin.x;
    SELECT_Y = _controlArea.size.height * .9 + _controlArea.origin.y;
    
    L3_Y = _controlArea.size.height * .85 + _controlArea.origin.y;
    R3_Y = _controlArea.size.height * .85 + _controlArea.origin.y;
    
    if (_iPad) {
        L3_X = _controlArea.size.width * .15 + _controlArea.origin.x;
        R3_X = _controlArea.size.width * .85 + _controlArea.origin.x;
    }
    else {
        L3_X = _controlArea.size.width * .25 + _controlArea.origin.x;
        R3_X = _controlArea.size.width * .75 + _controlArea.origin.x;
    }
}

// For GCGamepad controls we move triggers, start, and select
// to sit right above the analog sticks
- (void) setupGamepadControls {
    // Start with the default complex layout
    [self setupComplexControls];
    
    L2_Y = _controlArea.size.height * .75 + _controlArea.origin.y;
    L2_X = _controlArea.size.width * .05 + _controlArea.origin.x;
    
    R2_Y = _controlArea.size.height * .75 + _controlArea.origin.y;
    R2_X = _controlArea.size.width * .95 + _controlArea.origin.x;
    
    START_X = _controlArea.size.width * .95 + _controlArea.origin.x;
    START_Y = _controlArea.size.height * .95 + _controlArea.origin.y;
    SELECT_X = _controlArea.size.width * .05 + _controlArea.origin.x;
    SELECT_Y = _controlArea.size.height * .95 + _controlArea.origin.y;
    
    if (_iPad) {
        // The analog sticks are kept closer to the sides on iPad
        LS_CENTER_X = _controlArea.size.width * .15 + _controlArea.origin.x;
        RS_CENTER_X = _controlArea.size.width * .85 + _controlArea.origin.x;
    }
}

// For simple controls we move the triggers and buttons to the bottom
- (void) setupSimpleControls {
    // Start with the default complex layout
    [self setupComplexControls];
    
    START_Y = _controlArea.size.height * .9 + _controlArea.origin.y;
    SELECT_Y = _controlArea.size.height * .9 + _controlArea.origin.y;
    
    L2_Y = _controlArea.size.height * .9 + _controlArea.origin.y;
    L2_X = _controlArea.size.width * .1 + _controlArea.origin.x;

    R2_Y = _controlArea.size.height * .9 + _controlArea.origin.y;
    R2_X = _controlArea.size.width * .9 + _controlArea.origin.x;
    
    if (_iPad) {
        // Lower the D-pad and buttons on iPad
        D_PAD_CENTER_Y = _controlArea.size.height * .75 + _controlArea.origin.y;
        BUTTON_CENTER_Y = _controlArea.size.height * .75 + _controlArea.origin.y;
        
        // Move Start and Select closer to sides
        SELECT_X = _controlArea.size.width * .2 + _controlArea.origin.x;
        START_X = _controlArea.size.width * .8 + _controlArea.origin.x;
    }
    else {
        SELECT_X = _controlArea.size.width * .4 + _controlArea.origin.x;
        START_X = _controlArea.size.width * .6 + _controlArea.origin.x;
    }
}

- (void) setupComplexControls
{
    D_PAD_CENTER_X = _controlArea.size.width * .1 + _controlArea.origin.x;
    D_PAD_CENTER_Y = _controlArea.size.height * .60 + _controlArea.origin.y;
    BUTTON_CENTER_X = _controlArea.size.width * .9 + _controlArea.origin.x;
    BUTTON_CENTER_Y = _controlArea.size.height * .60 + _controlArea.origin.y;
    
    if (_iPad)
    {
        // The analog sticks are kept closer to the sides on iPad
        LS_CENTER_X = _controlArea.size.width * .22 + _controlArea.origin.x;
        LS_CENTER_Y = _controlArea.size.height * .80 + _controlArea.origin.y;
        RS_CENTER_X = _controlArea.size.width * .77 + _controlArea.origin.x;
        RS_CENTER_Y = _controlArea.size.height * .80 + _controlArea.origin.y;
    }
    else
    {
        LS_CENTER_X = _controlArea.size.width * .35 + _controlArea.origin.x;
        LS_CENTER_Y = _controlArea.size.height * .75 + _controlArea.origin.y;
        RS_CENTER_X = _controlArea.size.width * .65 + _controlArea.origin.x;
        RS_CENTER_Y = _controlArea.size.height * .75 + _controlArea.origin.y;
    }
    
    START_X = _controlArea.size.width * .9 + _controlArea.origin.x;
    START_Y = _controlArea.size.height * .9 + _controlArea.origin.y;
    SELECT_X = _controlArea.size.width * .1 + _controlArea.origin.x;
    SELECT_Y = _controlArea.size.height * .9 + _controlArea.origin.y;
    
    L1_Y = _controlArea.size.height * .27 + _controlArea.origin.y;
    L2_Y = _controlArea.size.height * .1 + _controlArea.origin.y;
    R1_Y = _controlArea.size.height * .27 + _controlArea.origin.y;
    R2_Y = _controlArea.size.height * .1 + _controlArea.origin.y;
    
    if (_iPad) {
        // Move L/R buttons closer to the side on iPad
        L1_X = _controlArea.size.width * .05 + _controlArea.origin.x;
        L2_X = _controlArea.size.width * .05 + _controlArea.origin.x;
        R1_X = _controlArea.size.width * .95 + _controlArea.origin.x;
        R2_X = _controlArea.size.width * .95 + _controlArea.origin.x;
    }
    else {
        L1_X = _controlArea.size.width * .1 + _controlArea.origin.x;
        L2_X = _controlArea.size.width * .1 + _controlArea.origin.x;
        R1_X = _controlArea.size.width * .9 + _controlArea.origin.x;
        R2_X = _controlArea.size.width * .9 + _controlArea.origin.x;
    }
}

- (void) drawButtons {
    UIImage* aButtonImage = [UIImage imageNamed:@"AButton"];
    UIImage* bButtonImage = [UIImage imageNamed:@"BButton"];
    UIImage* xButtonImage = [UIImage imageNamed:@"XButton"];
    UIImage* yButtonImage = [UIImage imageNamed:@"YButton"];
    
    CGRect aButtonFrame = CGRectMake(BUTTON_CENTER_X - aButtonImage.size.width / 2, BUTTON_CENTER_Y + BUTTON_DIST, aButtonImage.size.width, aButtonImage.size.height);
    CGRect bButtonFrame = CGRectMake(BUTTON_CENTER_X + BUTTON_DIST, BUTTON_CENTER_Y - bButtonImage.size.height / 2, bButtonImage.size.width, bButtonImage.size.height);
    CGRect xButtonFrame = CGRectMake(BUTTON_CENTER_X - BUTTON_DIST - xButtonImage.size.width, BUTTON_CENTER_Y - xButtonImage.size.height/ 2, xButtonImage.size.width, xButtonImage.size.height);
    CGRect yButtonFrame = CGRectMake(BUTTON_CENTER_X - yButtonImage.size.width / 2, BUTTON_CENTER_Y - BUTTON_DIST - yButtonImage.size.height, yButtonImage.size.width, yButtonImage.size.height);
    
    // create A button
    _aButton.contents = (id) aButtonImage.CGImage;
    _aButton.frame = _swapABXY ? bButtonFrame : aButtonFrame;
    [_view.layer addSublayer:_aButton];
    
    // create B button
    _bButton.frame = _swapABXY ? aButtonFrame : bButtonFrame;
    _bButton.contents = (id) bButtonImage.CGImage;
    [_view.layer addSublayer:_bButton];
    
    // create X Button
    _xButton.frame = _swapABXY ? yButtonFrame : xButtonFrame;
    _xButton.contents = (id) xButtonImage.CGImage;
    [_view.layer addSublayer:_xButton];
    
    // create Y Button
    _yButton.frame = _swapABXY ? xButtonFrame : yButtonFrame;
    _yButton.contents = (id) yButtonImage.CGImage;
    [_view.layer addSublayer:_yButton];
    
    // create Down button
    UIImage* downButtonImage = [UIImage imageNamed:@"DownButton"];
    _downButton.frame = CGRectMake(D_PAD_CENTER_X - downButtonImage.size.width / 2, D_PAD_CENTER_Y + D_PAD_DIST, downButtonImage.size.width, downButtonImage.size.height);
    _downButton.contents = (id) downButtonImage.CGImage;
    [_view.layer addSublayer:_downButton];
    
    // create Right button
    UIImage* rightButtonImage = [UIImage imageNamed:@"RightButton"];
    _rightButton.frame = CGRectMake(D_PAD_CENTER_X + D_PAD_DIST, D_PAD_CENTER_Y - rightButtonImage.size.height / 2, rightButtonImage.size.width, rightButtonImage.size.height);
    _rightButton.contents = (id) rightButtonImage.CGImage;
    [_view.layer addSublayer:_rightButton];
    
    // create Up button
    UIImage* upButtonImage = [UIImage imageNamed:@"UpButton"];
    _upButton.frame = CGRectMake(D_PAD_CENTER_X - upButtonImage.size.width / 2, D_PAD_CENTER_Y - D_PAD_DIST - upButtonImage.size.height, upButtonImage.size.width, upButtonImage.size.height);
    _upButton.contents = (id) upButtonImage.CGImage;
    [_view.layer addSublayer:_upButton];
    
    // create Left button
    UIImage* leftButtonImage = [UIImage imageNamed:@"LeftButton"];
    _leftButton.frame = CGRectMake(D_PAD_CENTER_X - D_PAD_DIST - leftButtonImage.size.width, D_PAD_CENTER_Y - leftButtonImage.size.height / 2, leftButtonImage.size.width, leftButtonImage.size.height);
    _leftButton.contents = (id) leftButtonImage.CGImage;
    [_view.layer addSublayer:_leftButton];
}

- (void) drawStartSelect {
    // create Start button
    UIImage* startButtonImage = [UIImage imageNamed:@"StartButton"];
    _startButton.frame = CGRectMake(START_X - startButtonImage.size.width / 2, START_Y - startButtonImage.size.height / 2, startButtonImage.size.width, startButtonImage.size.height);
    _startButton.contents = (id) startButtonImage.CGImage;
    [_view.layer addSublayer:_startButton];
    
    // create Select button
    UIImage* selectButtonImage = [UIImage imageNamed:@"SelectButton"];
    _selectButton.frame = CGRectMake(SELECT_X - selectButtonImage.size.width / 2, SELECT_Y - selectButtonImage.size.height / 2, selectButtonImage.size.width, selectButtonImage.size.height);
    _selectButton.contents = (id) selectButtonImage.CGImage;
    [_view.layer addSublayer:_selectButton];
}

- (void) drawBumpers {
    // create L1 button
    UIImage* l1ButtonImage = [UIImage imageNamed:@"L1"];
    _l1Button.frame = CGRectMake(L1_X - l1ButtonImage.size.width / 2, L1_Y - l1ButtonImage.size.height / 2, l1ButtonImage.size.width, l1ButtonImage.size.height);
    _l1Button.contents = (id) l1ButtonImage.CGImage;
    [_view.layer addSublayer:_l1Button];
    
    // create R1 button
    UIImage* r1ButtonImage = [UIImage imageNamed:@"R1"];
    _r1Button.frame = CGRectMake(R1_X - r1ButtonImage.size.width / 2, R1_Y - r1ButtonImage.size.height / 2, r1ButtonImage.size.width, r1ButtonImage.size.height);
    _r1Button.contents = (id) r1ButtonImage.CGImage;
    [_view.layer addSublayer:_r1Button];
}

- (void) drawTriggers {
    // create L2 button
    UIImage* l2ButtonImage = [UIImage imageNamed:@"L2"];
    _l2Button.frame = CGRectMake(L2_X - l2ButtonImage.size.width / 2, L2_Y - l2ButtonImage.size.height / 2, l2ButtonImage.size.width, l2ButtonImage.size.height);
    _l2Button.contents = (id) l2ButtonImage.CGImage;
    [_view.layer addSublayer:_l2Button];
    
    // create R2 button
    UIImage* r2ButtonImage = [UIImage imageNamed:@"R2"];
    _r2Button.frame = CGRectMake(R2_X - r2ButtonImage.size.width / 2, R2_Y - r2ButtonImage.size.height / 2, r2ButtonImage.size.width, r2ButtonImage.size.height);
    _r2Button.contents = (id) r2ButtonImage.CGImage;
    [_view.layer addSublayer:_r2Button];
}

- (void) drawSticks {
    // create left analog stick
    UIImage* leftStickBgImage = [UIImage imageNamed:@"StickOuter"];
    _leftStickBackground.frame = CGRectMake(LS_CENTER_X - leftStickBgImage.size.width / 2, LS_CENTER_Y - leftStickBgImage.size.height / 2, leftStickBgImage.size.width, leftStickBgImage.size.height);
    _leftStickBackground.contents = (id) leftStickBgImage.CGImage;
    [_view.layer addSublayer:_leftStickBackground];
    
    UIImage* leftStickImage = [UIImage imageNamed:@"StickInner"];
    _leftStick.frame = CGRectMake(LS_CENTER_X - leftStickImage.size.width / 2, LS_CENTER_Y - leftStickImage.size.height / 2, leftStickImage.size.width, leftStickImage.size.height);
    _leftStick.contents = (id) leftStickImage.CGImage;
    [_view.layer addSublayer:_leftStick];
    
    // create right analog stick
    UIImage* rightStickBgImage = [UIImage imageNamed:@"StickOuter"];
    _rightStickBackground.frame = CGRectMake(RS_CENTER_X - rightStickBgImage.size.width / 2, RS_CENTER_Y - rightStickBgImage.size.height / 2, rightStickBgImage.size.width, rightStickBgImage.size.height);
    _rightStickBackground.contents = (id) rightStickBgImage.CGImage;
    [_view.layer addSublayer:_rightStickBackground];
    
    UIImage* rightStickImage = [UIImage imageNamed:@"StickInner"];
    _rightStick.frame = CGRectMake(RS_CENTER_X - rightStickImage.size.width / 2, RS_CENTER_Y - rightStickImage.size.height / 2, rightStickImage.size.width, rightStickImage.size.height);
    _rightStick.contents = (id) rightStickImage.CGImage;
    [_view.layer addSublayer:_rightStick];
    
    STICK_INNER_SIZE = rightStickImage.size.width;
    STICK_OUTER_SIZE = rightStickBgImage.size.width;
}

- (void) drawL3R3 {
    UIImage* l3ButtonImage = [UIImage imageNamed:@"L3"];
    _l3Button.frame = CGRectMake(L3_X - l3ButtonImage.size.width / 2, L3_Y - l3ButtonImage.size.height / 2, l3ButtonImage.size.width, l3ButtonImage.size.height);
    _l3Button.contents = (id) l3ButtonImage.CGImage;
    _l3Button.cornerRadius = l3ButtonImage.size.width / 2;
    _l3Button.borderColor = [UIColor colorWithRed:15.f/255 green:160.f/255 blue:40.f/255 alpha:1.f].CGColor;
    [_view.layer addSublayer:_l3Button];
    
    UIImage* r3ButtonImage = [UIImage imageNamed:@"R3"];
    _r3Button.frame = CGRectMake(R3_X - r3ButtonImage.size.width / 2, R3_Y - r3ButtonImage.size.height / 2, r3ButtonImage.size.width, r3ButtonImage.size.height);
    _r3Button.contents = (id) r3ButtonImage.CGImage;
    _r3Button.cornerRadius = r3ButtonImage.size.width / 2;
    _r3Button.borderColor = [UIColor colorWithRed:15.f/255 green:160.f/255 blue:40.f/255 alpha:1.f].CGColor;
    [_view.layer addSublayer:_r3Button];
}

- (void) hideButtons {
    [_aButton removeFromSuperlayer];
    [_bButton removeFromSuperlayer];
    [_xButton removeFromSuperlayer];
    [_yButton removeFromSuperlayer];
    [_upButton removeFromSuperlayer];
    [_downButton removeFromSuperlayer];
    [_leftButton removeFromSuperlayer];
    [_rightButton removeFromSuperlayer];
}

- (void) hideStartSelect {
    [_startButton removeFromSuperlayer];
    [_selectButton removeFromSuperlayer];
}

- (void) hideBumpers {
    [_l1Button removeFromSuperlayer];
    [_r1Button removeFromSuperlayer];
}

- (void) hideTriggers {
    [_l2Button removeFromSuperlayer];
    [_r2Button removeFromSuperlayer];
}

- (void) hideSticks {
    [_leftStickBackground removeFromSuperlayer];
    [_rightStickBackground removeFromSuperlayer];
    [_leftStick removeFromSuperlayer];
    [_rightStick removeFromSuperlayer];
}

- (void) hideL3R3 {
    [_l3Button removeFromSuperlayer];
    [_r3Button removeFromSuperlayer];
}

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
    CGRect expanded = CGRectInset(leftFrame, -DEAD_ZONE_PADDING, -DEAD_ZONE_PADDING);
    if (!CGRectContainsPoint(expanded, point)) {
        return NO;
    }
    if (_rightStickBackground.superlayer != nil && !CGRectIsEmpty(_rightStickBackground.frame)) {
        CGRect rightExpanded = CGRectInset(_rightStickBackground.frame, -DEAD_ZONE_PADDING, -DEAD_ZONE_PADDING);
        if (CGRectContainsPoint(rightExpanded, point)) {
            CGFloat leftDist = hypot(point.x - LS_CENTER_X, point.y - LS_CENTER_Y);
            CGFloat rightDist = hypot(point.x - RS_CENTER_X, point.y - RS_CENTER_Y);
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
    CGRect expanded = CGRectInset(rightFrame, -DEAD_ZONE_PADDING, -DEAD_ZONE_PADDING);
    if (!CGRectContainsPoint(expanded, point)) {
        return NO;
    }
    if (_leftStickBackground.superlayer != nil && !CGRectIsEmpty(_leftStickBackground.frame)) {
        CGRect leftExpanded = CGRectInset(_leftStickBackground.frame, -DEAD_ZONE_PADDING, -DEAD_ZONE_PADDING);
        if (CGRectContainsPoint(leftExpanded, point)) {
            CGFloat leftDist = hypot(point.x - LS_CENTER_X, point.y - LS_CENTER_Y);
            CGFloat rightDist = hypot(point.x - RS_CENTER_X, point.y - RS_CENTER_Y);
            return rightDist < leftDist;
        }
    }
    return YES;
}

- (BOOL)updateLeftStickForPoint:(CGPoint)touchLocation {
    float halfOuter = STICK_OUTER_SIZE / 2.0f;
    if (halfOuter <= 0.0f) {
        return NO;
    }
    float lsMaxX = LS_CENTER_X + halfOuter;
    float lsMaxY = LS_CENTER_Y + halfOuter;
    float lsMinX = LS_CENTER_X - halfOuter;
    float lsMinY = LS_CENTER_Y - halfOuter;
    float xLoc = MIN(MAX(touchLocation.x, lsMinX), lsMaxX);
    float yLoc = MIN(MAX(touchLocation.y, lsMinY), lsMaxY);

    _leftStick.frame = CGRectMake(xLoc - STICK_INNER_SIZE / 2.0f, yLoc - STICK_INNER_SIZE / 2.0f, STICK_INNER_SIZE, STICK_INNER_SIZE);

    float xStickVal = (xLoc - LS_CENTER_X) / halfOuter;
    float yStickVal = (yLoc - LS_CENTER_Y) / halfOuter;

    if (fabsf(xStickVal) < STICK_DEAD_ZONE) xStickVal = 0;
    if (fabsf(yStickVal) < STICK_DEAD_ZONE) yStickVal = 0;

    [_controllerSupport updateLeftStick:_controller x:0x7FFE * xStickVal y:0x7FFE * -yStickVal];
    return YES;
}

- (BOOL)updateRightStickForPoint:(CGPoint)touchLocation {
    float halfOuter = STICK_OUTER_SIZE / 2.0f;
    if (halfOuter <= 0.0f) {
        return NO;
    }
    float rsMaxX = RS_CENTER_X + halfOuter;
    float rsMaxY = RS_CENTER_Y + halfOuter;
    float rsMinX = RS_CENTER_X - halfOuter;
    float rsMinY = RS_CENTER_Y - halfOuter;
    float xLoc = MIN(MAX(touchLocation.x, rsMinX), rsMaxX);
    float yLoc = MIN(MAX(touchLocation.y, rsMinY), rsMaxY);

    _rightStick.frame = CGRectMake(xLoc - STICK_INNER_SIZE / 2.0f, yLoc - STICK_INNER_SIZE / 2.0f, STICK_INNER_SIZE, STICK_INNER_SIZE);

    float xStickVal = (xLoc - RS_CENTER_X) / halfOuter;
    float yStickVal = (yLoc - RS_CENTER_Y) / halfOuter;

    if (fabsf(xStickVal) < STICK_DEAD_ZONE) xStickVal = 0;
    if (fabsf(yStickVal) < STICK_DEAD_ZONE) yStickVal = 0;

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
        _startButton, _selectButton,
        _l1Button, _r1Button, _l2Button, _r2Button,
        _l3Button, _r3Button
    };
    for (NSUInteger i = 0; i < sizeof(buttonLayers) / sizeof(*buttonLayers); i++) {
        if ([self hitTestLayer:buttonLayers[i] atPoint:point padding:DEAD_ZONE_PADDING]) {
            return YES;
        }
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

- (BOOL) handleTouchMovedEvent:touches {
    BOOL updated = false;
    BOOL buttonTouch = false;

    for (UITouch* touch in touches) {
        CGPoint touchLocation = [touch locationInView:_view];
        if (touch == _lsTouch) {
            if ([self updateLeftStickForPoint:touchLocation]) {
                updated = true;
            } else {
                buttonTouch = true;
            }
        } else if (touch == _rsTouch) {
            if ([self updateRightStickForPoint:touchLocation]) {
                updated = true;
            } else {
                buttonTouch = true;
            }
        } else if (touch == _dpadTouch) {
            [_controllerSupport clearButtonFlag:_controller
                                          flags:UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG];

            // Allow the user to slide their finger to another d-pad button
            if ([self hitTestLayer:_upButton atPoint:touchLocation padding:0]) {
                [_controllerSupport setButtonFlag:_controller flags:UP_FLAG];
                updated = true;
            } else if ([self hitTestLayer:_downButton atPoint:touchLocation padding:0]) {
                [_controllerSupport setButtonFlag:_controller flags:DOWN_FLAG];
                updated = true;
            } else if ([self hitTestLayer:_leftButton atPoint:touchLocation padding:0]) {
                [_controllerSupport setButtonFlag:_controller flags:LEFT_FLAG];
                updated = true;
            } else if ([self hitTestLayer:_rightButton atPoint:touchLocation padding:0]) {
                [_controllerSupport setButtonFlag:_controller flags:RIGHT_FLAG];
                updated = true;
            } else {
                updated = true;
            }

            buttonTouch = true;
        } else if (touch == _aTouch) {
            buttonTouch = true;
        } else if (touch == _bTouch) {
            buttonTouch = true;
        } else if (touch == _xTouch) {
            buttonTouch = true;
        } else if (touch == _yTouch) {
            buttonTouch = true;
        } else if (touch == _startTouch) {
            buttonTouch = true;
        } else if (touch == _selectTouch) {
            buttonTouch = true;
        } else if (touch == _l1Touch) {
            buttonTouch = true;
        } else if (touch == _r1Touch) {
            buttonTouch = true;
        } else if (touch == _l2Touch) {
            buttonTouch = true;
        } else if (touch == _r2Touch) {
            buttonTouch = true;
        } else if (touch == _l3Touch) {
            buttonTouch = true;
        } else if (touch == _r3Touch) {
            buttonTouch = true;
        }
        if ([_deadTouches containsObject:touch]) {
            buttonTouch = true;
        }
    }
    if (updated) {
        [_controllerSupport updateFinished:_controller];
    }
    return updated || buttonTouch;
}

- (BOOL)handleTouchDownEvent:touches {
    BOOL updated = false;
    BOOL anyHandled = false;
    for (UITouch* touch in touches) {
        BOOL touchHandled = false;
        CGPoint touchLocation = [touch locationInView:_view];

        if ([self hitTestLayer:_aButton atPoint:touchLocation padding:0]) {
            if (_aTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:A_FLAG];
                _aTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_bButton atPoint:touchLocation padding:0]) {
            if (_bTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:B_FLAG];
                _bTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_xButton atPoint:touchLocation padding:0]) {
            if (_xTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:X_FLAG];
                _xTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_yButton atPoint:touchLocation padding:0]) {
            if (_yTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:Y_FLAG];
                _yTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_upButton atPoint:touchLocation padding:0]) {
            if (_dpadTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:UP_FLAG];
                _dpadTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_downButton atPoint:touchLocation padding:0]) {
            if (_dpadTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:DOWN_FLAG];
                _dpadTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_leftButton atPoint:touchLocation padding:0]) {
            if (_dpadTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:LEFT_FLAG];
                _dpadTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_rightButton atPoint:touchLocation padding:0]) {
            if (_dpadTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:RIGHT_FLAG];
                _dpadTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_startButton atPoint:touchLocation padding:0]) {
            if (_startTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:PLAY_FLAG];
                _startTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_selectButton atPoint:touchLocation padding:0]) {
            if (_selectTouch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:BACK_FLAG];
                _selectTouch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_l1Button atPoint:touchLocation padding:0]) {
            if (_l1Touch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:LB_FLAG];
                _l1Touch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_r1Button atPoint:touchLocation padding:0]) {
            if (_r1Touch == nil) {
                [_controllerSupport setButtonFlag:_controller flags:RB_FLAG];
                _r1Touch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_l2Button atPoint:touchLocation padding:0]) {
            if (_l2Touch == nil) {
                [_controllerSupport updateLeftTrigger:_controller left:0xFF];
                _l2Touch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLayer:_r2Button atPoint:touchLocation padding:0]) {
            if (_r2Touch == nil) {
                [_controllerSupport updateRightTrigger:_controller right:0xFF];
                _r2Touch = touch;
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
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
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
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
                updated = true;
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestLeftStickAtPoint:touchLocation]) {
            if (_lsTouch == nil) {
                if (l3TouchStart != nil) {
                    // Find elapsed time and convert to milliseconds
                    // Use (-) modifier to conversion since receiver is earlier than now
                    double l3TouchTime = [l3TouchStart timeIntervalSinceNow] * -1000.0;
                    if (l3TouchTime < STICK_CLICK_RATE) {
                        [_controllerSupport setButtonFlag:_controller flags:LS_CLK_FLAG];
                        updated = true;
                    }
                }
                _lsTouch = touch;
                if ([self updateLeftStickForPoint:touchLocation]) {
                    updated = true;
                }
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        } else if ([self hitTestRightStickAtPoint:touchLocation]) {
            if (_rsTouch == nil) {
                if (r3TouchStart != nil) {
                    // Find elapsed time and convert to milliseconds
                    // Use (-) modifier to conversion since receiver is earlier than now
                    double r3TouchTime = [r3TouchStart timeIntervalSinceNow] * -1000.0;
                    if (r3TouchTime < STICK_CLICK_RATE) {
                        [_controllerSupport setButtonFlag:_controller flags:RS_CLK_FLAG];
                        updated = true;
                    }
                }
                _rsTouch = touch;
                if ([self updateRightStickForPoint:touchLocation]) {
                    updated = true;
                }
            } else {
                [_deadTouches addObject:touch];
            }
            touchHandled = true;
        }
        if (!touchHandled && ([self isPointInDeadZone:touchLocation] || [self shouldClaimPoint:touchLocation])) {
            [_deadTouches addObject:touch];
            touchHandled = true;
        }
        if (touchHandled) {
            anyHandled = true;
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

- (BOOL)handleTouchUpEvent:touches {
    BOOL updated = false;
    BOOL touched = false;
    for (UITouch* touch in touches) {
        if (touch == _aTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:A_FLAG];
            _aTouch = nil;
            updated = true;
        } else if (touch == _bTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:B_FLAG];
            _bTouch = nil;
            updated = true;
        } else if (touch == _xTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:X_FLAG];
            _xTouch = nil;
            updated = true;
        } else if (touch == _yTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:Y_FLAG];
            _yTouch = nil;
            updated = true;
        } else if (touch == _dpadTouch) {
            [_controllerSupport clearButtonFlag:_controller
                                          flags:UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG];
            _dpadTouch = nil;
            updated = true;
        } else if (touch == _startTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:PLAY_FLAG];
            _startTouch = nil;
            updated = true;
        } else if (touch == _selectTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:BACK_FLAG];
            _selectTouch = nil;
            updated = true;
        } else if (touch == _l1Touch) {
            [_controllerSupport clearButtonFlag:_controller flags:LB_FLAG];
            _l1Touch = nil;
            updated = true;
        } else if (touch == _r1Touch) {
            [_controllerSupport clearButtonFlag:_controller flags:RB_FLAG];
            _r1Touch = nil;
            updated = true;
        } else if (touch == _l2Touch) {
            [_controllerSupport updateLeftTrigger:_controller left:0];
            _l2Touch = nil;
            updated = true;
        } else if (touch == _r2Touch) {
            [_controllerSupport updateRightTrigger:_controller right:0];
            _r2Touch = nil;
            updated = true;
        } else if (touch == _lsTouch) {
            _leftStick.frame = CGRectMake(LS_CENTER_X - STICK_INNER_SIZE / 2, LS_CENTER_Y - STICK_INNER_SIZE / 2, STICK_INNER_SIZE, STICK_INNER_SIZE);
            [_controllerSupport updateLeftStick:_controller x:0 y:0];
            [_controllerSupport clearButtonFlag:_controller flags:LS_CLK_FLAG];
            l3TouchStart = [NSDate date];
            _lsTouch = nil;
            updated = true;
        } else if (touch == _rsTouch) {
            _rightStick.frame = CGRectMake(RS_CENTER_X - STICK_INNER_SIZE / 2, RS_CENTER_Y - STICK_INNER_SIZE / 2, STICK_INNER_SIZE, STICK_INNER_SIZE);
            [_controllerSupport updateRightStick:_controller x:0 y:0];
            [_controllerSupport clearButtonFlag:_controller flags:RS_CLK_FLAG];
            r3TouchStart = [NSDate date];
            _rsTouch = nil;
            updated = true;
        }
        else if (touch == _l3Touch) {
            _l3Touch = nil;
            touched = true;
        }
        else if (touch == _r3Touch) {
            _r3Touch = nil;
            touched = true;
        }
        if ([_deadTouches containsObject:touch]) {
            [_deadTouches removeObject:touch];
            touched = true;
        }
    }
    if (updated) {
        [_controllerSupport updateFinished:_controller];
    }

    return updated || touched;
}

- (BOOL)isPointInDeadZone:(CGPoint)point {
    if (![self isControlsSurfaceInteractive]) {
        return NO;
    }
    // Dynamically evaluate deadzones based on the controls
    // on screen at the time
    if (_leftButton.superlayer != nil && [self isDpadDeadZoneAtPoint:point]) {
        return YES;
    }
    else if (_aButton.superlayer != nil && [self isAbxyDeadZoneAtPoint:point]) {
        return YES;
    }
    else if (_l2Button.superlayer != nil && [self isTriggerDeadZoneAtPoint:point]) {
        return YES;
    }
    else if (_l1Button.superlayer != nil && [self isBumperDeadZoneAtPoint:point]) {
        return YES;
    }
    else if (_startButton.superlayer != nil && [self isStartSelectDeadZoneAtPoint:point]) {
        return YES;
    }
    else if (_l3Button.superlayer != nil && [self isL3R3DeadZoneAtPoint:point]) {
        return YES;
    }
    else if (_leftStickBackground.superlayer != nil && [self isStickDeadZoneAtPoint:point]) {
        return YES;
    }

    return NO;
}

- (BOOL) isInDeadZone:(UITouch*) touch {
    return [self isPointInDeadZone:[touch locationInView:_view]];
}

- (BOOL) isDpadDeadZoneAtPoint:(CGPoint)point {
    return [self isDeadZoneAtPoint:point
                            startX:_view.bounds.origin.x
                            startY:_upButton.frame.origin.y
                              endX:_rightButton.frame.origin.x + _rightButton.frame.size.width
                              endY:_view.bounds.origin.y + _view.bounds.size.height];
}

- (BOOL) isDpadDeadZone:(UITouch*) touch {
    return [self isDpadDeadZoneAtPoint:[touch locationInView:_view]];
}

- (BOOL) isAbxyDeadZoneAtPoint:(CGPoint)point {
    CGFloat minX = MIN(MIN(_aButton.frame.origin.x, _bButton.frame.origin.x),
                       MIN(_xButton.frame.origin.x, _yButton.frame.origin.x));
    CGFloat minY = MIN(MIN(_aButton.frame.origin.y, _bButton.frame.origin.y),
                       MIN(_xButton.frame.origin.y, _yButton.frame.origin.y));
    return [self isDeadZoneAtPoint:point
                            startX:minX
                            startY:minY
                              endX:_view.bounds.origin.x + _view.bounds.size.width
                              endY:_view.bounds.origin.y + _view.bounds.size.height];
}

- (BOOL) isAbxyDeadZone:(UITouch*) touch {
    return [self isAbxyDeadZoneAtPoint:[touch locationInView:_view]];
}

- (BOOL) isBumperDeadZoneAtPoint:(CGPoint)point {
    return [self isDeadZoneAtPoint:point
                            startX:_view.bounds.origin.x
                            startY:_l2Button.frame.origin.y + _l2Button.frame.size.height
                              endX:_l1Button.frame.origin.x + _l1Button.frame.size.width
                              endY:_upButton.frame.origin.y]
    || [self isDeadZoneAtPoint:point
                        startX:_r2Button.frame.origin.x
                        startY:_r2Button.frame.origin.y + _r2Button.frame.size.height
                          endX:_view.bounds.origin.x + _view.bounds.size.width
                          endY:MIN(_xButton.frame.origin.y, _yButton.frame.origin.y)];
}

- (BOOL) isBumperDeadZone:(UITouch*) touch {
    return [self isBumperDeadZoneAtPoint:[touch locationInView:_view]];
}

- (BOOL) isTriggerDeadZoneAtPoint:(CGPoint)point {
    return [self isDeadZoneAtPoint:point
                            startX:_view.bounds.origin.x
                            startY:_l2Button.frame.origin.y
                              endX:_l2Button.frame.origin.x + _l2Button.frame.size.width
                              endY:_view.bounds.origin.y + _view.bounds.size.height]
    || [self isDeadZoneAtPoint:point
                        startX:_r2Button.frame.origin.x
                        startY:_r2Button.frame.origin.y
                          endX:_view.bounds.origin.x + _view.bounds.size.width
                          endY:_view.bounds.origin.y + _view.bounds.size.height];
}

- (BOOL) isTriggerDeadZone:(UITouch*) touch {
    return [self isTriggerDeadZoneAtPoint:[touch locationInView:_view]];
}

- (BOOL) isL3R3DeadZoneAtPoint:(CGPoint)point {
    return [self isDeadZoneAtPoint:point
                            startX:_view.bounds.origin.x
                            startY:_l3Button.frame.origin.y
                              endX:_l3Button.frame.origin.x + _l3Button.frame.size.width
                              endY:_view.bounds.origin.y + _view.bounds.size.height]
    || [self isDeadZoneAtPoint:point
                        startX:_r3Button.frame.origin.x
                        startY:_r3Button.frame.origin.y
                          endX:_view.bounds.origin.x + _view.bounds.size.width
                          endY:_view.bounds.origin.y + _view.bounds.size.height];
}

- (BOOL) isL3R3DeadZone:(UITouch*) touch {
    return [self isL3R3DeadZoneAtPoint:[touch locationInView:_view]];
}

- (BOOL) isStartSelectDeadZoneAtPoint:(CGPoint)point {
    return [self isDeadZoneAtPoint:point
                            startX:_startButton.frame.origin.x
                            startY:_startButton.frame.origin.y
                              endX:_view.bounds.origin.x + _view.bounds.size.width
                              endY:_view.bounds.origin.y + _view.bounds.size.height]
    || [self isDeadZoneAtPoint:point
                        startX:_view.bounds.origin.x
                        startY:_selectButton.frame.origin.y
                          endX:_selectButton.frame.origin.x + _selectButton.frame.size.width
                          endY:_view.bounds.origin.y + _view.bounds.size.height];
}

- (BOOL) isStartSelectDeadZone:(UITouch*) touch {
    return [self isStartSelectDeadZoneAtPoint:[touch locationInView:_view]];
}

- (BOOL) isStickDeadZoneAtPoint:(CGPoint)point {
    return [self isDeadZoneAtPoint:point
                            startX:_leftStickBackground.frame.origin.x - 15
                            startY:_leftStickBackground.frame.origin.y - 15
                              endX:_leftStickBackground.frame.origin.x + _leftStickBackground.frame.size.width + 15
                              endY:_view.bounds.origin.y + _view.bounds.size.height]
    || [self isDeadZoneAtPoint:point
                        startX:_rightStickBackground.frame.origin.x - 15
                        startY:_rightStickBackground.frame.origin.y - 15
                          endX:_rightStickBackground.frame.origin.x + _rightStickBackground.frame.size.width + 15
                          endY:_view.bounds.origin.y + _view.bounds.size.height];
}

- (BOOL) isStickDeadZone:(UITouch*) touch {
    return [self isStickDeadZoneAtPoint:[touch locationInView:_view]];
}

- (BOOL) isDeadZoneAtPoint:(CGPoint)touchLocation startX:(float)deadZoneStartX startY:(float)deadZoneStartY endX:(float)deadZoneEndX endY:(float)deadZoneEndY {
    deadZoneStartX -= DEAD_ZONE_PADDING;
    deadZoneStartY -= DEAD_ZONE_PADDING;
    deadZoneEndX += DEAD_ZONE_PADDING;
    deadZoneEndY += DEAD_ZONE_PADDING;

    return (touchLocation.x > deadZoneStartX && touchLocation.x < deadZoneEndX
            && touchLocation.y > deadZoneStartY && touchLocation.y < deadZoneEndY);
}

- (BOOL) isDeadZone:(UITouch*) touch startX:(float)deadZoneStartX startY:(float)deadZoneStartY endX:(float)deadZoneEndX endY:(float)deadZoneEndY {
    return [self isDeadZoneAtPoint:[touch locationInView:_view]
                            startX:deadZoneStartX
                            startY:deadZoneStartY
                              endX:deadZoneEndX
                              endY:deadZoneEndY];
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
