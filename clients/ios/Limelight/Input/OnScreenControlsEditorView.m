//
//  OnScreenControlsEditorView.m
//  Moonlight
//

#import "OnScreenControlsEditorView.h"
#import "OnScreenControls.h"
#import <QuartzCore/QuartzCore.h>

#if !TARGET_OS_TV

static const CGFloat kEditorSeparateTopInset = 64.0;
static const CGFloat kEditorTouchExpandPadding = 10.0;
static const CGFloat kNarrowHeaderWidthThreshold = 360.0;

static NSString *EditorText(NSString *key) {
    return NSLocalizedStringFromTable(key, @"StreamTarget", nil);
}

static UIColor *EditorAccentColor(void) {
    return [UIColor colorWithRed:116.0 / 255.0 green:214.0 / 255.0 blue:158.0 / 255.0 alpha:1.0];
}

static NSString *DisplayNameForElementKey(NSString *key) {
    if ([key isEqualToString:kVirtualGamepadElementDpad]) return @"D-Pad";
    if ([key isEqualToString:kVirtualGamepadElementA]) return @"A";
    if ([key isEqualToString:kVirtualGamepadElementB]) return @"B";
    if ([key isEqualToString:kVirtualGamepadElementX]) return @"X";
    if ([key isEqualToString:kVirtualGamepadElementY]) return @"Y";
    if ([key isEqualToString:kVirtualGamepadElementLS]) return @"LS";
    if ([key isEqualToString:kVirtualGamepadElementRS]) return @"RS";
    if ([key isEqualToString:kVirtualGamepadElementL1]) return @"L1";
    if ([key isEqualToString:kVirtualGamepadElementR1]) return @"R1";
    if ([key isEqualToString:kVirtualGamepadElementL2]) return @"L2";
    if ([key isEqualToString:kVirtualGamepadElementR2]) return @"R2";
    if ([key isEqualToString:kVirtualGamepadElementL3]) return @"L3";
    if ([key isEqualToString:kVirtualGamepadElementR3]) return @"R3";
    if ([key isEqualToString:kVirtualGamepadElementStart]) return @"Start";
    if ([key isEqualToString:kVirtualGamepadElementSelect]) return @"Select";
    if ([key isEqualToString:kVirtualGamepadElementGuide]) return @"Guide";
    return key.uppercaseString;
}

@interface EditorControlNodeView : UIView
@property (nonatomic, copy) NSString *elementKey;
@property (nonatomic) BOOL selectedNode;
@property (nonatomic) CGFloat controlOpacity;
@end

@implementation EditorControlNodeView {
    CALayer *_contentLayer;
    CALayer *_dpadUp;
    CALayer *_dpadDown;
    CALayer *_dpadLeft;
    CALayer *_dpadRight;
    CALayer *_stickKnob;
    UILabel *_badgeLabel;
}

- (instancetype)initWithElementKey:(NSString *)key {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _elementKey = [key copy];
        _controlOpacity = 1.0;
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.layer.cornerRadius = 10.0;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
        self.accessibilityIdentifier = [NSString stringWithFormat:@"gamepad-editor-node-%@", key];

        if ([key isEqualToString:kVirtualGamepadElementDpad]) {
            _dpadUp = [CALayer layer];
            _dpadUp.contents = (id)[UIImage imageNamed:@"UpButton"].CGImage;
            _dpadUp.contentsGravity = kCAGravityResizeAspect;
            _dpadDown = [CALayer layer];
            _dpadDown.contents = (id)[UIImage imageNamed:@"DownButton"].CGImage;
            _dpadDown.contentsGravity = kCAGravityResizeAspect;
            _dpadLeft = [CALayer layer];
            _dpadLeft.contents = (id)[UIImage imageNamed:@"LeftButton"].CGImage;
            _dpadLeft.contentsGravity = kCAGravityResizeAspect;
            _dpadRight = [CALayer layer];
            _dpadRight.contents = (id)[UIImage imageNamed:@"RightButton"].CGImage;
            _dpadRight.contentsGravity = kCAGravityResizeAspect;
            [self.layer addSublayer:_dpadUp];
            [self.layer addSublayer:_dpadDown];
            [self.layer addSublayer:_dpadLeft];
            [self.layer addSublayer:_dpadRight];
        } else if ([key isEqualToString:kVirtualGamepadElementLS] || [key isEqualToString:kVirtualGamepadElementRS]) {
            _contentLayer = [CALayer layer];
            _contentLayer.contents = (id)[UIImage imageNamed:@"StickOuter"].CGImage;
            _contentLayer.contentsGravity = kCAGravityResizeAspect;
            _stickKnob = [CALayer layer];
            _stickKnob.contents = (id)[UIImage imageNamed:@"StickInner"].CGImage;
            _stickKnob.contentsGravity = kCAGravityResizeAspect;
            [self.layer addSublayer:_contentLayer];
            [self.layer addSublayer:_stickKnob];
        } else {
            _contentLayer = [CALayer layer];
            _contentLayer.contents = (id)[self imageForElementKey:key].CGImage;
            _contentLayer.contentsGravity = kCAGravityResizeAspect;
            [self.layer addSublayer:_contentLayer];
        }

        _badgeLabel = [[UILabel alloc] init];
        _badgeLabel.text = DisplayNameForElementKey(key);
        _badgeLabel.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightBold];
        _badgeLabel.textColor = UIColor.blackColor;
        _badgeLabel.backgroundColor = EditorAccentColor();
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badgeLabel.layer.cornerRadius = 6.0;
        _badgeLabel.clipsToBounds = YES;
        _badgeLabel.hidden = YES;
        [self addSubview:_badgeLabel];
    }
    return self;
}

- (UIImage *)imageForElementKey:(NSString *)key {
    if ([key isEqualToString:kVirtualGamepadElementA]) return [UIImage imageNamed:@"AButton"];
    if ([key isEqualToString:kVirtualGamepadElementB]) return [UIImage imageNamed:@"BButton"];
    if ([key isEqualToString:kVirtualGamepadElementX]) return [UIImage imageNamed:@"XButton"];
    if ([key isEqualToString:kVirtualGamepadElementY]) return [UIImage imageNamed:@"YButton"];
    if ([key isEqualToString:kVirtualGamepadElementL1]) return [UIImage imageNamed:@"L1"];
    if ([key isEqualToString:kVirtualGamepadElementR1]) return [UIImage imageNamed:@"R1"];
    if ([key isEqualToString:kVirtualGamepadElementL2]) return [UIImage imageNamed:@"L2"];
    if ([key isEqualToString:kVirtualGamepadElementR2]) return [UIImage imageNamed:@"R2"];
    if ([key isEqualToString:kVirtualGamepadElementL3]) return [UIImage imageNamed:@"L3"];
    if ([key isEqualToString:kVirtualGamepadElementR3]) return [UIImage imageNamed:@"R3"];
    if ([key isEqualToString:kVirtualGamepadElementStart]) return [UIImage imageNamed:@"StartButton"];
    if ([key isEqualToString:kVirtualGamepadElementSelect]) return [UIImage imageNamed:@"SelectButton"];
    if ([key isEqualToString:kVirtualGamepadElementGuide]) return [OnScreenControls guideButtonImage];
    return nil;
}

- (void)setControlOpacity:(CGFloat)controlOpacity {
    _controlOpacity = controlOpacity;
    float alpha = (float)controlOpacity;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _contentLayer.opacity = alpha;
    _stickKnob.opacity = alpha;
    _dpadUp.opacity = alpha;
    _dpadDown.opacity = alpha;
    _dpadLeft.opacity = alpha;
    _dpadRight.opacity = alpha;
    [CATransaction commit];
}

- (void)setSelectedNode:(BOOL)selectedNode {
    _selectedNode = selectedNode;
    if (selectedNode) {
        self.layer.borderWidth = 2.5;
        self.layer.borderColor = EditorAccentColor().CGColor;
        self.backgroundColor = [EditorAccentColor() colorWithAlphaComponent:0.16];
        _badgeLabel.hidden = NO;
    } else {
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
        self.backgroundColor = UIColor.clearColor;
        _badgeLabel.hidden = YES;
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGRect bounds = self.bounds;
    if (_dpadUp != nil) {
        CGFloat side = MIN(bounds.size.width, bounds.size.height);
        CGFloat midX = CGRectGetMidX(bounds);
        CGFloat midY = CGRectGetMidY(bounds);
        CGFloat armLong = side * 0.395;
        CGFloat armShort = side * 0.318;
        CGFloat gap = side * 0.105;
        _dpadUp.frame = CGRectMake(midX - armShort * 0.5, midY - gap - armLong, armShort, armLong);
        _dpadDown.frame = CGRectMake(midX - armShort * 0.5, midY + gap, armShort, armLong);
        _dpadLeft.frame = CGRectMake(midX - gap - armLong, midY - armShort * 0.5, armLong, armShort);
        _dpadRight.frame = CGRectMake(midX + gap, midY - armShort * 0.5, armLong, armShort);
    } else if (_stickKnob != nil) {
        CGFloat side = MIN(bounds.size.width, bounds.size.height);
        CGFloat inner = side * 0.60;
        CGFloat midX = CGRectGetMidX(bounds);
        CGFloat midY = CGRectGetMidY(bounds);
        _contentLayer.frame = CGRectMake(midX - side * 0.5, midY - side * 0.5, side, side);
        _stickKnob.frame = CGRectMake(midX - inner * 0.5, midY - inner * 0.5, inner, inner);
    } else {
        _contentLayer.frame = bounds;
    }
    [CATransaction commit];

    [_badgeLabel sizeToFit];
    CGFloat bw = MAX(24.0, _badgeLabel.bounds.size.width + 8.0);
    CGFloat bh = 15.0;
    _badgeLabel.frame = CGRectMake((bounds.size.width - bw) * 0.5, -bh - 2.0, bw, bh);
}

@end

@interface OnScreenControlsEditorView () <UIGestureRecognizerDelegate>
@end

@implementation OnScreenControlsEditorView {
    VirtualGamepadLayout *_draftLayout;
    VirtualGamepadOrientation _activeOrientation;
    BOOL _swapABXY;

    CAShapeLayer *_gridLayer;
    CAShapeLayer *_safeAreaLayer;
    UIView *_canvasView;
    NSMutableDictionary<NSString *, EditorControlNodeView *> *_nodeViews;

    NSString *_selectedElementKey;
    UITouch *_activeDragTouch;
    NSString *_draggingElementKey;
    CGPoint _dragStartTouchPoint;
    NSDictionary<NSString *, NSValue *> *_dragStartCenters;

    UIVisualEffectView *_inspectorView;
    UIStackView *_inspectorRootStack;
    UIStackView *_headerContainerStack;
    UIStackView *_headerPrimaryRow;
    UIStackView *_headerSecondaryRow;
    UIView *_primaryHeaderSpacer;
    UIView *_secondaryHeaderSpacer;
    BOOL _narrowHeaderMode;
    BOOL _headerLayoutConfigured;

    UIScrollView *_bodyScrollView;
    UIStackView *_bodyStack;
    NSLayoutConstraint *_bodyScrollHeightConstraint;

    UILabel *_profileBadgeLabel;
    UIButton *_presetButton;
    UIButton *_collapseButton;
    UIButton *_resetButton;
    UIButton *_cancelButton;
    UIButton *_saveButton;

    UIView *_selectedRow;
    UILabel *_hintLabel;
    UILabel *_selectedNameLabel;
    UISlider *_scaleSlider;
    UILabel *_scaleValueLabel;
    UIButton *_groupABXYButton;
    UIButton *_hideButton;

    UISegmentedControl *_opacityScopeControl;
    UISlider *_opacitySlider;
    UILabel *_opacityValueLabel;
    UIButton *_inheritOpacityButton;

    UIView *_hiddenRow;
    UIScrollView *_hiddenChipsScroll;
    UIStackView *_hiddenChipsStack;
    NSMapTable<UIButton *, NSString *> *_restoreChipKeys;
    NSArray<NSString *> *_lastHiddenKeys;

    BOOL _inspectorManuallyPositioned;
    CGPoint _inspectorManualCenter;
    CGRect _lastSafeBounds;
}

- (instancetype)initWithLayout:(VirtualGamepadLayout *)layout
                      swapABXY:(BOOL)swapABXY
       separateControlsSurface:(BOOL)separateControlsSurface {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _draftLayout = layout ? [layout copy] : [VirtualGamepadLayout defaultLayout];
        _swapABXY = swapABXY;
        _separateControlsSurface = separateControlsSurface;
        _groupABXYDrag = YES;
        _activeOrientation = VirtualGamepadOrientationLandscape;
        _lastSafeBounds = CGRectNull;
        _restoreChipKeys = [NSMapTable weakToStrongObjectsMapTable];

        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.44];
        self.multipleTouchEnabled = NO;
        self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        self.accessibilityIdentifier = @"gamepad-layout-editor";

        _gridLayer = [CAShapeLayer layer];
        _gridLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
        _gridLayer.fillColor = UIColor.clearColor.CGColor;
        _gridLayer.lineWidth = 0.75;
        [self.layer addSublayer:_gridLayer];

        _safeAreaLayer = [CAShapeLayer layer];
        _safeAreaLayer.strokeColor = [EditorAccentColor() colorWithAlphaComponent:0.55].CGColor;
        _safeAreaLayer.fillColor = UIColor.clearColor.CGColor;
        _safeAreaLayer.lineWidth = 1.25;
        _safeAreaLayer.lineDashPattern = @[@6, @4];
        [self.layer addSublayer:_safeAreaLayer];

        _canvasView = [[UIView alloc] initWithFrame:CGRectZero];
        _canvasView.backgroundColor = UIColor.clearColor;
        _canvasView.userInteractionEnabled = NO;
        [self addSubview:_canvasView];

        _nodeViews = [NSMutableDictionary dictionary];
        for (NSString *key in [VirtualGamepadLayout allElementKeys]) {
            EditorControlNodeView *node = [[EditorControlNodeView alloc] initWithElementKey:key];
            _nodeViews[key] = node;
            [_canvasView addSubview:node];
        }

        [self buildInspectorView];
    }
    return self;
}

- (void)setSeparateControlsSurface:(BOOL)separateControlsSurface {
    if (_separateControlsSurface == separateControlsSurface) {
        return;
    }
    _separateControlsSurface = separateControlsSurface;
    _lastSafeBounds = CGRectNull;
    [self setNeedsLayout];
}

- (void)setInspectorCollapsed:(BOOL)inspectorCollapsed {
    if (_inspectorCollapsed == inspectorCollapsed) {
        return;
    }
    _inspectorCollapsed = inspectorCollapsed;
    [self updateCollapseAppearance];
    [self positionInspectorInSafeBounds:[self safeLayoutBounds]];
}

- (VirtualGamepadLayout *)draftLayout {
    return _draftLayout;
}

- (VirtualGamepadOrientation)activeOrientation {
    return _activeOrientation;
}

- (NSString *)selectedElementKey {
    return _selectedElementKey;
}

- (NSString *)layoutKeyForVisualKey:(NSString *)visualKey {
    return [OnScreenControls effectiveLayoutKeyForElementKey:visualKey swapABXY:_swapABXY];
}

- (VirtualGamepadProfile *)currentProfile {
    return [_draftLayout profileForOrientation:_activeOrientation];
}

- (CGRect)safeLayoutBounds {
    CGRect area = UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets);
    if (_separateControlsSurface) {
        area.origin.y += kEditorSeparateTopInset;
        area.size.height = MAX(0.0, area.size.height - kEditorSeparateTopInset);
    }
    return area;
}

#pragma mark - Inspector UI

- (UIButton *)makeCompactButtonWithTitle:(NSString *)title
                                  tint:(UIColor *)tint
                                filled:(BOOL)filled
                            identifier:(NSString *)identifier
                                action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *config = filled
        ? [UIButtonConfiguration filledButtonConfiguration]
        : [UIButtonConfiguration tintedButtonConfiguration];
    config.title = title;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.contentInsets = NSDirectionalEdgeInsetsMake(4.0, 8.0, 4.0, 8.0);
    if (filled) {
        config.baseBackgroundColor = tint;
        config.baseForegroundColor = UIColor.blackColor;
    } else {
        config.baseForegroundColor = tint;
        config.baseBackgroundColor = tint;
    }
    config.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
        NSMutableDictionary *copy = [attrs mutableCopy];
        copy[NSFontAttributeName] = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
        return copy;
    };
    button.configuration = config;
    button.accessibilityIdentifier = identifier;
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    if (action != nil) {
        [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    }
    return button;
}

- (void)buildInspectorView {
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
    _inspectorView = [[UIVisualEffectView alloc] initWithEffect:blur];
    _inspectorView.layer.cornerRadius = 16.0;
    _inspectorView.clipsToBounds = YES;
    _inspectorView.layer.borderWidth = 1.0;
    _inspectorView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    _inspectorView.accessibilityIdentifier = @"gamepad-editor-inspector";
    [self addSubview:_inspectorView];

    UIView *grabberBar = [[UIView alloc] init];
    grabberBar.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *grabberPill = [[UIView alloc] init];
    grabberPill.translatesAutoresizingMaskIntoConstraints = NO;
    grabberPill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    grabberPill.layer.cornerRadius = 2.0;
    [grabberBar addSubview:grabberPill];
    [NSLayoutConstraint activateConstraints:@[
        [grabberBar.heightAnchor constraintEqualToConstant:10.0],
        [grabberPill.centerXAnchor constraintEqualToAnchor:grabberBar.centerXAnchor],
        [grabberPill.centerYAnchor constraintEqualToAnchor:grabberBar.centerYAnchor],
        [grabberPill.widthAnchor constraintEqualToConstant:36.0],
        [grabberPill.heightAnchor constraintEqualToConstant:4.0],
    ]];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleInspectorPan:)];
    pan.delegate = self;
    [_inspectorView addGestureRecognizer:pan];

    // Header elements (arranged dynamically as 1 row >= 360pt or 2 compact rows for 320pt Slide Over)
    _profileBadgeLabel = [[UILabel alloc] init];
    _profileBadgeLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];
    _profileBadgeLabel.textColor = EditorAccentColor();
    _profileBadgeLabel.backgroundColor = [EditorAccentColor() colorWithAlphaComponent:0.16];
    _profileBadgeLabel.textAlignment = NSTextAlignmentCenter;
    _profileBadgeLabel.layer.cornerRadius = 8.0;
    _profileBadgeLabel.clipsToBounds = YES;
    _profileBadgeLabel.accessibilityIdentifier = @"gamepad-editor-profile-badge";
    [_profileBadgeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_profileBadgeLabel.widthAnchor constraintGreaterThanOrEqualToConstant:52.0].active = YES;
    [_profileBadgeLabel.heightAnchor constraintEqualToConstant:24.0].active = YES;

    _presetButton = [self makeCompactButtonWithTitle:EditorText(@"gamepad.layout.presets")
                                                tint:UIColor.whiteColor
                                              filled:NO
                                          identifier:@"gamepad-editor-preset"
                                              action:nil];
    _presetButton.showsMenuAsPrimaryAction = YES;
    _presetButton.menu = [self buildPresetMenu];

    _resetButton = [self makeCompactButtonWithTitle:EditorText(@"gamepad.layout.reset")
                                               tint:UIColor.systemOrangeColor
                                             filled:NO
                                         identifier:@"gamepad-editor-reset"
                                             action:@selector(resetTapped)];

    _cancelButton = [self makeCompactButtonWithTitle:EditorText(@"gamepad.layout.cancel")
                                                tint:UIColor.secondaryLabelColor
                                              filled:NO
                                          identifier:@"gamepad-editor-cancel"
                                              action:@selector(cancelTapped)];

    _saveButton = [self makeCompactButtonWithTitle:EditorText(@"gamepad.layout.save")
                                              tint:EditorAccentColor()
                                            filled:YES
                                        identifier:@"gamepad-editor-save"
                                            action:@selector(saveTapped)];

    _collapseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *collapseConfig = [UIButtonConfiguration tintedButtonConfiguration];
    collapseConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    collapseConfig.contentInsets = NSDirectionalEdgeInsetsMake(4.0, 6.0, 4.0, 6.0);
    collapseConfig.baseForegroundColor = UIColor.whiteColor;
    collapseConfig.baseBackgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
    collapseConfig.image = [UIImage systemImageNamed:@"chevron.up"];
    collapseConfig.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:11.0 weight:UIImageSymbolWeightBold];
    _collapseButton.configuration = collapseConfig;
    _collapseButton.accessibilityIdentifier = @"gamepad-editor-collapse";
    [_collapseButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_collapseButton addTarget:self action:@selector(toggleCollapseTapped) forControlEvents:UIControlEventTouchUpInside];

    _primaryHeaderSpacer = [[UIView alloc] init];
    [_primaryHeaderSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    _secondaryHeaderSpacer = [[UIView alloc] init];
    [_secondaryHeaderSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    _headerPrimaryRow = [[UIStackView alloc] init];
    _headerPrimaryRow.axis = UILayoutConstraintAxisHorizontal;
    _headerPrimaryRow.alignment = UIStackViewAlignmentCenter;
    _headerPrimaryRow.spacing = 4.0;

    _headerSecondaryRow = [[UIStackView alloc] init];
    _headerSecondaryRow.axis = UILayoutConstraintAxisHorizontal;
    _headerSecondaryRow.alignment = UIStackViewAlignmentCenter;
    _headerSecondaryRow.spacing = 6.0;

    _headerContainerStack = [[UIStackView alloc] initWithArrangedSubviews:@[_headerPrimaryRow, _headerSecondaryRow]];
    _headerContainerStack.axis = UILayoutConstraintAxisVertical;
    _headerContainerStack.spacing = 5.0;

    [self applyHeaderLayoutNarrow:NO];

    // Hint label shown when no control is selected
    _hintLabel = [[UILabel alloc] init];
    _hintLabel.text = EditorText(@"gamepad.layout.hint");
    _hintLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    _hintLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.75];
    _hintLabel.textAlignment = NSTextAlignmentCenter;

    // Row 2: Selected control controls (Name + Size slider + Group ABXY + Hide)
    _selectedNameLabel = [[UILabel alloc] init];
    _selectedNameLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
    _selectedNameLabel.textColor = EditorAccentColor();
    [_selectedNameLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *sizeTitle = [[UILabel alloc] init];
    sizeTitle.text = EditorText(@"gamepad.layout.size");
    sizeTitle.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
    sizeTitle.textColor = [UIColor colorWithWhite:1.0 alpha:0.72];
    [sizeTitle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _scaleSlider = [[UISlider alloc] init];
    _scaleSlider.minimumValue = (float)kVirtualGamepadMinScale;
    _scaleSlider.maximumValue = (float)kVirtualGamepadMaxScale;
    _scaleSlider.tintColor = EditorAccentColor();
    _scaleSlider.accessibilityIdentifier = @"gamepad-editor-scale-slider";
    _scaleSlider.accessibilityLabel = EditorText(@"gamepad.layout.size");
    [_scaleSlider addTarget:self action:@selector(scaleSliderChanged:) forControlEvents:UIControlEventValueChanged];

    _scaleValueLabel = [[UILabel alloc] init];
    _scaleValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightSemibold];
    _scaleValueLabel.textColor = UIColor.whiteColor;
    _scaleValueLabel.textAlignment = NSTextAlignmentRight;
    [_scaleValueLabel.widthAnchor constraintEqualToConstant:34.0].active = YES;

    _groupABXYButton = [self makeCompactButtonWithTitle:EditorText(@"gamepad.layout.group_abxy")
                                                   tint:EditorAccentColor()
                                                 filled:YES
                                             identifier:@"gamepad-editor-group-abxy"
                                                 action:@selector(toggleGroupABXY)];

    _hideButton = [self makeCompactButtonWithTitle:EditorText(@"gamepad.layout.hide")
                                              tint:UIColor.systemRedColor
                                            filled:NO
                                        identifier:@"gamepad-editor-hide"
                                            action:@selector(hideSelectedTapped)];

    UIStackView *selectedTopRow = [[UIStackView alloc] initWithArrangedSubviews:@[
        _selectedNameLabel, sizeTitle, _scaleSlider, _scaleValueLabel, _hideButton
    ]];
    selectedTopRow.axis = UILayoutConstraintAxisHorizontal;
    selectedTopRow.alignment = UIStackViewAlignmentCenter;
    selectedTopRow.spacing = 6.0;

    UIStackView *selectedContainer = [[UIStackView alloc] initWithArrangedSubviews:@[selectedTopRow, _groupABXYButton]];
    selectedContainer.axis = UILayoutConstraintAxisVertical;
    selectedContainer.alignment = UIStackViewAlignmentFill;
    selectedContainer.spacing = 6.0;
    _selectedRow = selectedContainer;

    // Row 3: Opacity scope + slider (keep _inheritOpacityButton always in layout so slider never jumps mid-drag)
    _opacityScopeControl = [[UISegmentedControl alloc] initWithItems:@[
        EditorText(@"gamepad.layout.opacity.global"),
        EditorText(@"gamepad.layout.opacity.selected"),
    ]];
    _opacityScopeControl.selectedSegmentIndex = 0;
    _opacityScopeControl.accessibilityIdentifier = @"gamepad-editor-opacity-scope";
    _opacityScopeControl.accessibilityLabel = EditorText(@"gamepad.layout.opacity");
    [_opacityScopeControl setTitleTextAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold]}
                                        forState:UIControlStateNormal];
    [_opacityScopeControl addTarget:self action:@selector(opacityScopeChanged:) forControlEvents:UIControlEventValueChanged];
    [_opacityScopeControl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _opacitySlider = [[UISlider alloc] init];
    _opacitySlider.minimumValue = (float)kVirtualGamepadMinOpacity;
    _opacitySlider.maximumValue = (float)kVirtualGamepadMaxOpacity;
    _opacitySlider.tintColor = EditorAccentColor();
    _opacitySlider.accessibilityIdentifier = @"gamepad-editor-opacity-slider";
    _opacitySlider.accessibilityLabel = EditorText(@"gamepad.layout.opacity");
    [_opacitySlider addTarget:self action:@selector(opacitySliderChanged:) forControlEvents:UIControlEventValueChanged];

    _opacityValueLabel = [[UILabel alloc] init];
    _opacityValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightSemibold];
    _opacityValueLabel.textColor = UIColor.whiteColor;
    _opacityValueLabel.textAlignment = NSTextAlignmentRight;
    [_opacityValueLabel.widthAnchor constraintEqualToConstant:34.0].active = YES;

    _inheritOpacityButton = [self makeCompactButtonWithTitle:@"↺"
                                                        tint:UIColor.whiteColor
                                                      filled:NO
                                                  identifier:@"gamepad-editor-opacity-inherit"
                                                      action:@selector(clearPerElementOpacity)];
    [_inheritOpacityButton.widthAnchor constraintEqualToConstant:28.0].active = YES;
    _inheritOpacityButton.enabled = NO;
    _inheritOpacityButton.alpha = 0.28;

    UIStackView *opacityRow = [[UIStackView alloc] initWithArrangedSubviews:@[
        _opacityScopeControl, _opacitySlider, _opacityValueLabel, _inheritOpacityButton
    ]];
    opacityRow.axis = UILayoutConstraintAxisHorizontal;
    opacityRow.alignment = UIStackViewAlignmentCenter;
    opacityRow.spacing = 6.0;

    // Row 4: Hidden controls restore chips
    UILabel *hiddenTitle = [[UILabel alloc] init];
    hiddenTitle.text = EditorText(@"gamepad.layout.hidden_label");
    hiddenTitle.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
    hiddenTitle.textColor = [UIColor colorWithWhite:1.0 alpha:0.72];
    [hiddenTitle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _hiddenChipsScroll = [[UIScrollView alloc] init];
    _hiddenChipsScroll.showsHorizontalScrollIndicator = NO;
    _hiddenChipsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [_hiddenChipsScroll.heightAnchor constraintEqualToConstant:28.0].active = YES;

    _hiddenChipsStack = [[UIStackView alloc] init];
    _hiddenChipsStack.axis = UILayoutConstraintAxisHorizontal;
    _hiddenChipsStack.alignment = UIStackViewAlignmentCenter;
    _hiddenChipsStack.spacing = 6.0;
    _hiddenChipsStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_hiddenChipsScroll addSubview:_hiddenChipsStack];
    [NSLayoutConstraint activateConstraints:@[
        [_hiddenChipsStack.topAnchor constraintEqualToAnchor:_hiddenChipsScroll.contentLayoutGuide.topAnchor],
        [_hiddenChipsStack.bottomAnchor constraintEqualToAnchor:_hiddenChipsScroll.contentLayoutGuide.bottomAnchor],
        [_hiddenChipsStack.leadingAnchor constraintEqualToAnchor:_hiddenChipsScroll.contentLayoutGuide.leadingAnchor],
        [_hiddenChipsStack.trailingAnchor constraintEqualToAnchor:_hiddenChipsScroll.contentLayoutGuide.trailingAnchor],
        [_hiddenChipsStack.heightAnchor constraintEqualToAnchor:_hiddenChipsScroll.frameLayoutGuide.heightAnchor],
    ]];

    UIStackView *hiddenStack = [[UIStackView alloc] initWithArrangedSubviews:@[hiddenTitle, _hiddenChipsScroll]];
    hiddenStack.axis = UILayoutConstraintAxisHorizontal;
    hiddenStack.alignment = UIStackViewAlignmentCenter;
    hiddenStack.spacing = 6.0;
    _hiddenRow = hiddenStack;

    // Scrollable vertical body container for foldable (<230pt) and compact viewports
    _bodyStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _hintLabel, _selectedRow, opacityRow, _hiddenRow
    ]];
    _bodyStack.axis = UILayoutConstraintAxisVertical;
    _bodyStack.spacing = 8.0;
    _bodyStack.translatesAutoresizingMaskIntoConstraints = NO;

    _bodyScrollView = [[UIScrollView alloc] init];
    _bodyScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _bodyScrollView.showsVerticalScrollIndicator = YES;
    _bodyScrollView.showsHorizontalScrollIndicator = NO;
    _bodyScrollView.alwaysBounceVertical = NO;
    _bodyScrollView.accessibilityIdentifier = @"gamepad-editor-body-scroll";
    [_bodyScrollView addSubview:_bodyStack];

    _bodyScrollHeightConstraint = [_bodyScrollView.heightAnchor constraintEqualToConstant:0.0];
    _bodyScrollHeightConstraint.priority = UILayoutPriorityRequired;

    [NSLayoutConstraint activateConstraints:@[
        [_bodyStack.topAnchor constraintEqualToAnchor:_bodyScrollView.contentLayoutGuide.topAnchor],
        [_bodyStack.bottomAnchor constraintEqualToAnchor:_bodyScrollView.contentLayoutGuide.bottomAnchor],
        [_bodyStack.leadingAnchor constraintEqualToAnchor:_bodyScrollView.contentLayoutGuide.leadingAnchor],
        [_bodyStack.trailingAnchor constraintEqualToAnchor:_bodyScrollView.contentLayoutGuide.trailingAnchor],
        [_bodyStack.widthAnchor constraintEqualToAnchor:_bodyScrollView.frameLayoutGuide.widthAnchor],
        _bodyScrollHeightConstraint,
    ]];

    _inspectorRootStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        grabberBar, _headerContainerStack, _bodyScrollView
    ]];
    _inspectorRootStack.axis = UILayoutConstraintAxisVertical;
    _inspectorRootStack.spacing = 6.0;
    _inspectorRootStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_inspectorView.contentView addSubview:_inspectorRootStack];
    [NSLayoutConstraint activateConstraints:@[
        [_inspectorRootStack.topAnchor constraintEqualToAnchor:_inspectorView.contentView.topAnchor constant:6.0],
        [_inspectorRootStack.bottomAnchor constraintEqualToAnchor:_inspectorView.contentView.bottomAnchor constant:-8.0],
        [_inspectorRootStack.leadingAnchor constraintEqualToAnchor:_inspectorView.contentView.leadingAnchor constant:10.0],
        [_inspectorRootStack.trailingAnchor constraintEqualToAnchor:_inspectorView.contentView.trailingAnchor constant:-10.0],
    ]];
}

- (void)applyHeaderLayoutNarrow:(BOOL)narrow {
    if (_headerLayoutConfigured && _narrowHeaderMode == narrow) {
        return;
    }
    _headerLayoutConfigured = YES;
    _narrowHeaderMode = narrow;

    for (UIView *sub in _headerPrimaryRow.arrangedSubviews.copy) {
        [_headerPrimaryRow removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }
    for (UIView *sub in _headerSecondaryRow.arrangedSubviews.copy) {
        [_headerSecondaryRow removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }

    if (narrow) {
        for (UIView *v in @[_profileBadgeLabel, _presetButton, _primaryHeaderSpacer, _collapseButton]) {
            [_headerPrimaryRow addArrangedSubview:v];
        }
        for (UIView *v in @[_resetButton, _secondaryHeaderSpacer, _cancelButton, _saveButton]) {
            [_headerSecondaryRow addArrangedSubview:v];
        }
        _headerSecondaryRow.hidden = NO;
    } else {
        for (UIView *v in @[_profileBadgeLabel, _presetButton, _primaryHeaderSpacer,
                            _resetButton, _cancelButton, _saveButton, _collapseButton]) {
            [_headerPrimaryRow addArrangedSubview:v];
        }
        _headerSecondaryRow.hidden = YES;
    }
}

- (void)updateCollapseAppearance {
    _bodyScrollView.hidden = _inspectorCollapsed;
    UIButtonConfiguration *cfg = _collapseButton.configuration;
    cfg.image = [UIImage systemImageNamed:_inspectorCollapsed ? @"chevron.down" : @"chevron.up"];
    _collapseButton.configuration = cfg;
}

- (UIMenu *)buildPresetMenu {
    __weak typeof(self) weakSelf = self;
    NSArray<NSDictionary *> *presets = @[
        @{@"preset": @(VirtualGamepadPresetDefault), @"title": EditorText(@"gamepad.layout.preset.default")},
        @{@"preset": @(VirtualGamepadPresetCompact), @"title": EditorText(@"gamepad.layout.preset.compact")},
        @{@"preset": @(VirtualGamepadPresetFPSAction), @"title": EditorText(@"gamepad.layout.preset.fps_action")},
        @{@"preset": @(VirtualGamepadPresetMinimal), @"title": EditorText(@"gamepad.layout.preset.minimal")},
    ];
    NSMutableArray<UIAction *> *actions = [NSMutableArray arrayWithCapacity:presets.count];
    for (NSDictionary *entry in presets) {
        VirtualGamepadPreset preset = (VirtualGamepadPreset)[entry[@"preset"] integerValue];
        NSString *title = entry[@"title"];
        UIAction *action = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(__kindof UIAction * _Nonnull act) {
            (void)act;
            [weakSelf applyPreset:preset];
        }];
        [actions addObject:action];
    }
    return [UIMenu menuWithTitle:EditorText(@"gamepad.layout.presets") children:actions];
}

#pragma mark - Layout & Rendering

- (void)layoutSubviews {
    [super layoutSubviews];
    _canvasView.frame = self.bounds;

    VirtualGamepadOrientation nextOrientation = [VirtualGamepadLayout orientationForSize:self.bounds.size];
    BOOL orientationChanged = (nextOrientation != _activeOrientation);
    _activeOrientation = nextOrientation;
    if (orientationChanged) {
        _inspectorManuallyPositioned = NO;
        _activeDragTouch = nil;
        _draggingElementKey = nil;
        _dragStartCenters = nil;
    }

    CGRect safeBounds = [self safeLayoutBounds];
    if (!CGRectEqualToRect(safeBounds, _lastSafeBounds)) {
        _lastSafeBounds = safeBounds;
        [self updateGridAndSafeAreaGuidesInBounds:safeBounds];
    }

    [self refreshControlNodes];
    [self refreshInspectorUI];
    [self positionInspectorInSafeBounds:safeBounds];
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self setNeedsLayout];
}

- (void)updateGridAndSafeAreaGuidesInBounds:(CGRect)safeBounds {
    _gridLayer.frame = self.bounds;
    _safeAreaLayer.frame = self.bounds;
    if (CGRectIsEmpty(safeBounds)) {
        _gridLayer.path = nil;
        _safeAreaLayer.path = nil;
        return;
    }

    UIBezierPath *safePath = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(safeBounds, 1.0, 1.0) cornerRadius:12.0];
    _safeAreaLayer.path = safePath.CGPath;

    UIBezierPath *gridPath = [UIBezierPath bezierPath];
    NSInteger cols = 8;
    NSInteger rows = 6;
    for (NSInteger c = 1; c < cols; c++) {
        CGFloat x = CGRectGetMinX(safeBounds) + safeBounds.size.width * ((CGFloat)c / (CGFloat)cols);
        [gridPath moveToPoint:CGPointMake(x, CGRectGetMinY(safeBounds))];
        [gridPath addLineToPoint:CGPointMake(x, CGRectGetMaxY(safeBounds))];
    }
    for (NSInteger r = 1; r < rows; r++) {
        CGFloat y = CGRectGetMinY(safeBounds) + safeBounds.size.height * ((CGFloat)r / (CGFloat)rows);
        [gridPath moveToPoint:CGPointMake(CGRectGetMinX(safeBounds), y)];
        [gridPath addLineToPoint:CGPointMake(CGRectGetMaxX(safeBounds), y)];
    }
    _gridLayer.path = gridPath.CGPath;
}

- (void)refreshControlNodes {
    CGRect safeBounds = [self safeLayoutBounds];
    VirtualGamepadProfile *profile = [self currentProfile];
    for (NSString *visualKey in [VirtualGamepadLayout allElementKeys]) {
        EditorControlNodeView *node = _nodeViews[visualKey];
        NSString *layoutKey = [self layoutKeyForVisualKey:visualKey];
        VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
        if (elem == nil || !elem.visible || CGRectIsEmpty(safeBounds)) {
            node.hidden = YES;
            node.frame = CGRectZero;
            node.selectedNode = NO;
            continue;
        }
        node.hidden = NO;
        node.frame = [VirtualGamepadLayout frameForElement:elem key:layoutKey inSafeBounds:safeBounds];
        node.controlOpacity = [elem effectiveOpacityWithGlobalOpacity:profile.globalOpacity];
        node.selectedNode = (_selectedElementKey != nil && [_selectedElementKey isEqualToString:visualKey]);
    }
}

- (void)updateSliderReadoutsAndInheritButton {
    VirtualGamepadProfile *profile = [self currentProfile];
    VirtualGamepadElementLayout *selectedElem = nil;
    if (_selectedElementKey != nil) {
        selectedElem = [profile elementForKey:[self layoutKeyForVisualKey:_selectedElementKey]];
    }
    if (selectedElem != nil) {
        _scaleValueLabel.text = [NSString stringWithFormat:@"%.1fx", selectedElem.scale];
    }

    BOOL editSelectedOpacity = (selectedElem != nil) && (_opacityScopeControl.selectedSegmentIndex == 1);
    CGFloat activeOpacity = editSelectedOpacity
        ? [selectedElem effectiveOpacityWithGlobalOpacity:profile.globalOpacity]
        : profile.globalOpacity;
    _opacityValueLabel.text = [NSString stringWithFormat:@"%ld%%", (long)llround(activeOpacity * 100.0)];

    BOOL canInherit = editSelectedOpacity && (selectedElem.opacity != nil);
    _inheritOpacityButton.enabled = canInherit;
    _inheritOpacityButton.alpha = canInherit ? 1.0 : 0.28;
}

- (void)rebuildHiddenChipsIfNeeded {
    VirtualGamepadProfile *profile = [self currentProfile];
    NSMutableArray<NSString *> *hiddenKeys = [NSMutableArray array];
    for (NSString *visualKey in [VirtualGamepadLayout allElementKeys]) {
        NSString *layoutKey = [self layoutKeyForVisualKey:visualKey];
        VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
        if (elem != nil && !elem.visible) {
            [hiddenKeys addObject:visualKey];
        }
    }
    if (_lastHiddenKeys != nil && [_lastHiddenKeys isEqualToArray:hiddenKeys]) {
        return;
    }
    _lastHiddenKeys = [hiddenKeys copy];

    [_restoreChipKeys removeAllObjects];
    for (UIView *sub in _hiddenChipsStack.arrangedSubviews.copy) {
        [_hiddenChipsStack removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }
    _hiddenRow.hidden = (hiddenKeys.count == 0);
    for (NSString *visualKey in hiddenKeys) {
        NSString *title = [NSString stringWithFormat:@"+ %@", DisplayNameForElementKey(visualKey)];
        UIButton *chip = [self makeCompactButtonWithTitle:title
                                                     tint:EditorAccentColor()
                                                   filled:NO
                                               identifier:[NSString stringWithFormat:@"gamepad-editor-restore-%@", visualKey]
                                                   action:@selector(restoreChipTapped:)];
        chip.accessibilityLabel = title;
        [_restoreChipKeys setObject:visualKey forKey:chip];
        [_hiddenChipsStack addArrangedSubview:chip];
    }
}

- (void)refreshInspectorUI {
    VirtualGamepadProfile *profile = [self currentProfile];
    _profileBadgeLabel.text = (_activeOrientation == VirtualGamepadOrientationPortrait)
        ? EditorText(@"gamepad.layout.profile.portrait")
        : EditorText(@"gamepad.layout.profile.landscape");

    VirtualGamepadElementLayout *selectedElem = nil;
    if (_selectedElementKey != nil) {
        selectedElem = [profile elementForKey:[self layoutKeyForVisualKey:_selectedElementKey]];
        if (selectedElem == nil || !selectedElem.visible) {
            _selectedElementKey = nil;
            selectedElem = nil;
        }
    }

    BOOL hasSelection = (selectedElem != nil);
    _hintLabel.hidden = hasSelection;
    _selectedRow.hidden = !hasSelection;
    [_opacityScopeControl setEnabled:hasSelection forSegmentAtIndex:1];
    if (!hasSelection && _opacityScopeControl.selectedSegmentIndex == 1) {
        _opacityScopeControl.selectedSegmentIndex = 0;
    }

    if (hasSelection) {
        _selectedNameLabel.text = DisplayNameForElementKey(_selectedElementKey);
        _scaleSlider.value = (float)selectedElem.scale;

        BOOL isABXY = [[VirtualGamepadLayout abxyElementKeys] containsObject:_selectedElementKey];
        _groupABXYButton.hidden = !isABXY;
        if (isABXY) {
            UIButtonConfiguration *cfg = _groupABXYButton.configuration;
            if (_groupABXYDrag) {
                cfg.baseBackgroundColor = EditorAccentColor();
                cfg.baseForegroundColor = UIColor.blackColor;
            } else {
                cfg.baseBackgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
                cfg.baseForegroundColor = UIColor.whiteColor;
            }
            _groupABXYButton.configuration = cfg;
        }
    }

    BOOL editSelectedOpacity = hasSelection && (_opacityScopeControl.selectedSegmentIndex == 1);
    CGFloat activeOpacity = editSelectedOpacity
        ? [selectedElem effectiveOpacityWithGlobalOpacity:profile.globalOpacity]
        : profile.globalOpacity;
    _opacitySlider.value = (float)activeOpacity;

    [self updateCollapseAppearance];
    [self updateSliderReadoutsAndInheritButton];
    [self rebuildHiddenChipsIfNeeded];
}

- (void)positionInspectorInSafeBounds:(CGRect)safeBounds {
    if (CGRectIsEmpty(safeBounds)) {
        return;
    }
    CGFloat availableWidth = MAX(240.0, safeBounds.size.width - 16.0);
    CGFloat width = MIN(availableWidth, 460.0);
    if (safeBounds.size.width > 8.0) {
        width = MIN(width, safeBounds.size.width - 8.0);
    }

    [self applyHeaderLayoutNarrow:(width < kNarrowHeaderWidthThreshold)];

    CGFloat innerWidth = MAX(180.0, width - 20.0);
    CGFloat maxTotalHeight = MAX(52.0, safeBounds.size.height - 12.0);

    // Measure header + chrome height first with body height = 0
    _bodyScrollHeightConstraint.constant = 0.0;
    CGSize headerOnlySize = [_inspectorView systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                                          withHorizontalFittingPriority:UILayoutPriorityRequired
                                                verticalFittingPriority:UILayoutPriorityFittingSizeLevel];

    CGFloat bodyHeight = 0.0;
    if (!_inspectorCollapsed) {
        CGSize bodyFit = [_bodyStack systemLayoutSizeFittingSize:CGSizeMake(innerWidth, UILayoutFittingCompressedSize.height)
                                   withHorizontalFittingPriority:UILayoutPriorityRequired
                                         verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        CGFloat maxBodyHeight = MAX(0.0, maxTotalHeight - headerOnlySize.height - 6.0);
        bodyHeight = MIN(ceil(bodyFit.height), maxBodyHeight);
        _bodyScrollHeightConstraint.constant = bodyHeight;
        _bodyScrollView.scrollEnabled = (bodyFit.height > maxBodyHeight + 1.0);
    } else {
        _bodyScrollView.scrollEnabled = NO;
    }

    CGSize finalFit = [_inspectorView systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                                    withHorizontalFittingPriority:UILayoutPriorityRequired
                                          verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat height = MIN(ceil(finalFit.height), maxTotalHeight);

    CGPoint targetCenter;
    if (_inspectorManuallyPositioned) {
        targetCenter = _inspectorManualCenter;
    } else {
        BOOL placeBottom = NO;
        if (_selectedElementKey != nil) {
            EditorControlNodeView *node = _nodeViews[_selectedElementKey];
            if (!node.hidden && !CGRectIsEmpty(node.frame)) {
                placeBottom = (CGRectGetMidY(node.frame) < CGRectGetMidY(safeBounds));
            }
        }
        CGFloat x = CGRectGetMidX(safeBounds);
        CGFloat y = placeBottom
            ? (CGRectGetMaxY(safeBounds) - height * 0.5 - 6.0)
            : (CGRectGetMinY(safeBounds) + height * 0.5 + 6.0);
        targetCenter = CGPointMake(x, y);
    }

    CGPoint clamped = [VirtualGamepadLayout clampedCenterPoint:targetCenter
                                                   elementSize:CGSizeMake(width, height)
                                                  inSafeBounds:safeBounds];
    _inspectorView.frame = CGRectMake(clamped.x - width * 0.5, clamped.y - height * 0.5, width, height);
}

#pragma mark - Public Actions & Inspector Handlers

- (void)selectElementKey:(nullable NSString *)key {
    _selectedElementKey = [key copy];
    [self refreshControlNodes];
    [self refreshInspectorUI];
    [self positionInspectorInSafeBounds:[self safeLayoutBounds]];
}

- (void)applyPreset:(VirtualGamepadPreset)preset {
    [_draftLayout applyPreset:preset forOrientation:_activeOrientation];
    [self refreshControlNodes];
    [self refreshInspectorUI];
    [self positionInspectorInSafeBounds:[self safeLayoutBounds]];
}

- (void)resetCurrentProfile {
    [_draftLayout resetProfileForOrientation:_activeOrientation];
    _selectedElementKey = nil;
    [self refreshControlNodes];
    [self refreshInspectorUI];
    [self positionInspectorInSafeBounds:[self safeLayoutBounds]];
}

- (void)setSelectedElementHidden:(BOOL)hidden {
    if (_selectedElementKey == nil) return;
    VirtualGamepadProfile *profile = [self currentProfile];
    NSString *layoutKey = [self layoutKeyForVisualKey:_selectedElementKey];
    VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
    if (elem == nil) return;
    elem.visible = !hidden;
    profile.presetIdentifier = @"custom";
    if (hidden) {
        _selectedElementKey = nil;
    }
    [self refreshControlNodes];
    [self refreshInspectorUI];
    [self positionInspectorInSafeBounds:[self safeLayoutBounds]];
}

- (void)restoreElementKey:(NSString *)key {
    if (key.length == 0) return;
    VirtualGamepadProfile *profile = [self currentProfile];
    NSString *layoutKey = [self layoutKeyForVisualKey:key];
    VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
    if (elem == nil) return;
    elem.visible = YES;
    profile.presetIdentifier = @"custom";
    _selectedElementKey = [key copy];
    [self refreshControlNodes];
    [self refreshInspectorUI];
    [self positionInspectorInSafeBounds:[self safeLayoutBounds]];
}

- (void)toggleCollapseTapped {
    self.inspectorCollapsed = !self.inspectorCollapsed;
}

- (void)resetTapped {
    [self resetCurrentProfile];
}

- (void)cancelTapped {
    if (self.onCancel) {
        self.onCancel();
    }
}

- (void)saveTapped {
    if (self.onSave) {
        self.onSave([_draftLayout copy]);
    }
}

- (void)hideSelectedTapped {
    [self setSelectedElementHidden:YES];
}

- (void)toggleGroupABXY {
    _groupABXYDrag = !_groupABXYDrag;
    [self refreshInspectorUI];
}

- (void)restoreChipTapped:(UIButton *)sender {
    NSString *key = [_restoreChipKeys objectForKey:sender];
    if (key.length > 0) {
        [self restoreElementKey:key];
    }
}

- (void)scaleSliderChanged:(UISlider *)slider {
    if (_selectedElementKey == nil) return;
    VirtualGamepadProfile *profile = [self currentProfile];
    NSString *layoutKey = [self layoutKeyForVisualKey:_selectedElementKey];
    VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
    if (elem == nil) return;
    elem.scale = slider.value;
    profile.presetIdentifier = @"custom";
    [self refreshControlNodes];
    [self updateSliderReadoutsAndInheritButton];
}

- (void)opacityScopeChanged:(UISegmentedControl *)control {
    (void)control;
    [self refreshInspectorUI];
}

- (void)opacitySliderChanged:(UISlider *)slider {
    VirtualGamepadProfile *profile = [self currentProfile];
    if (_opacityScopeControl.selectedSegmentIndex == 1 && _selectedElementKey != nil) {
        NSString *layoutKey = [self layoutKeyForVisualKey:_selectedElementKey];
        VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
        if (elem != nil) {
            elem.opacity = @(slider.value);
            profile.presetIdentifier = @"custom";
        }
    } else {
        profile.globalOpacity = slider.value;
        profile.presetIdentifier = @"custom";
    }
    [self refreshControlNodes];
    [self updateSliderReadoutsAndInheritButton];
}

- (void)clearPerElementOpacity {
    if (_selectedElementKey == nil) return;
    VirtualGamepadProfile *profile = [self currentProfile];
    NSString *layoutKey = [self layoutKeyForVisualKey:_selectedElementKey];
    VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
    if (elem == nil) return;
    elem.opacity = nil;
    [self refreshControlNodes];
    [self refreshInspectorUI];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    (void)gestureRecognizer;
    UIView *view = touch.view;
    while (view != nil && view != _inspectorView) {
        if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UIScrollView.class]) {
            return NO;
        }
        view = view.superview;
    }
    return YES;
}

- (void)handleInspectorPan:(UIPanGestureRecognizer *)recognizer {
    CGRect safeBounds = [self safeLayoutBounds];
    if (recognizer.state == UIGestureRecognizerStateChanged) {
        CGPoint delta = [recognizer translationInView:self];
        [recognizer setTranslation:CGPointZero inView:self];
        CGPoint nextCenter = CGPointMake(_inspectorView.center.x + delta.x, _inspectorView.center.y + delta.y);
        CGPoint clamped = [VirtualGamepadLayout clampedCenterPoint:nextCenter
                                                       elementSize:_inspectorView.bounds.size
                                                      inSafeBounds:safeBounds];
        _inspectorView.center = clamped;
        _inspectorManuallyPositioned = YES;
        _inspectorManualCenter = clamped;
    }
}

#pragma mark - Direct Touch Selection & Dragging

- (nullable NSString *)hitTestControlKeyAtPoint:(CGPoint)point {
    NSArray<NSString *> *keys = [VirtualGamepadLayout allElementKeys];
    for (NSInteger i = (NSInteger)keys.count - 1; i >= 0; i--) {
        NSString *key = keys[i];
        EditorControlNodeView *node = _nodeViews[key];
        if (!node.hidden && !CGRectIsEmpty(node.frame) && CGRectContainsPoint(node.frame, point)) {
            return key;
        }
    }
    NSString *closestKey = nil;
    CGFloat bestDistance = CGFLOAT_MAX;
    for (NSString *key in keys) {
        EditorControlNodeView *node = _nodeViews[key];
        if (node.hidden || CGRectIsEmpty(node.frame)) continue;
        CGRect expanded = CGRectInset(node.frame, -kEditorTouchExpandPadding, -kEditorTouchExpandPadding);
        if (CGRectContainsPoint(expanded, point)) {
            CGFloat dist = hypot(point.x - CGRectGetMidX(node.frame), point.y - CGRectGetMidY(node.frame));
            if (dist < bestDistance) {
                bestDistance = dist;
                closestKey = key;
            }
        }
    }
    return closestKey;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    if (_activeDragTouch != nil) return;
    UITouch *touch = touches.anyObject;
    if (touch == nil) return;
    CGPoint point = [touch locationInView:self];
    if (CGRectContainsPoint(_inspectorView.frame, point)) {
        return;
    }
    NSString *hitKey = [self hitTestControlKeyAtPoint:point];
    if (hitKey == nil) {
        [self selectElementKey:nil];
        return;
    }

    _activeDragTouch = touch;
    _draggingElementKey = [hitKey copy];
    _dragStartTouchPoint = point;

    NSMutableDictionary<NSString *, NSValue *> *centers = [NSMutableDictionary dictionary];
    BOOL groupDrag = _groupABXYDrag && [[VirtualGamepadLayout abxyElementKeys] containsObject:hitKey];
    NSArray<NSString *> *dragKeys = groupDrag ? [VirtualGamepadLayout abxyElementKeys] : @[hitKey];
    for (NSString *k in dragKeys) {
        EditorControlNodeView *node = _nodeViews[k];
        if (!node.hidden && !CGRectIsEmpty(node.frame)) {
            centers[k] = [NSValue valueWithCGPoint:CGPointMake(CGRectGetMidX(node.frame), CGRectGetMidY(node.frame))];
        }
    }
    _dragStartCenters = [centers copy];

    _selectedElementKey = [hitKey copy];
    [self refreshControlNodes];
    [self refreshInspectorUI];
    [self positionInspectorInSafeBounds:[self safeLayoutBounds]];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    if (_activeDragTouch == nil || ![touches containsObject:_activeDragTouch] || _draggingElementKey == nil) {
        return;
    }
    CGRect safeBounds = [self safeLayoutBounds];
    if (CGRectIsEmpty(safeBounds)) return;

    CGPoint point = [_activeDragTouch locationInView:self];
    CGFloat dx = point.x - _dragStartTouchPoint.x;
    CGFloat dy = point.y - _dragStartTouchPoint.y;

    VirtualGamepadProfile *profile = [self currentProfile];

    if (_dragStartCenters.count > 1) {
        CGFloat minDx = -CGFLOAT_MAX, maxDx = CGFLOAT_MAX;
        CGFloat minDy = -CGFLOAT_MAX, maxDy = CGFLOAT_MAX;
        for (NSString *visualKey in _dragStartCenters) {
            NSString *layoutKey = [self layoutKeyForVisualKey:visualKey];
            VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
            if (elem == nil || !elem.visible) continue;
            CGSize size = [VirtualGamepadLayout scaledSizeForElement:elem key:layoutKey inSafeBounds:safeBounds];
            CGPoint startCenter = [_dragStartCenters[visualKey] CGPointValue];
            CGFloat lowX = CGRectGetMinX(safeBounds) + size.width * 0.5 - startCenter.x;
            CGFloat highX = CGRectGetMaxX(safeBounds) - size.width * 0.5 - startCenter.x;
            CGFloat lowY = CGRectGetMinY(safeBounds) + size.height * 0.5 - startCenter.y;
            CGFloat highY = CGRectGetMaxY(safeBounds) - size.height * 0.5 - startCenter.y;
            minDx = MAX(minDx, lowX);
            maxDx = MIN(maxDx, highX);
            minDy = MAX(minDy, lowY);
            maxDy = MIN(maxDy, highY);
        }
        if (minDx <= maxDx) dx = MIN(MAX(dx, minDx), maxDx);
        if (minDy <= maxDy) dy = MIN(MAX(dy, minDy), maxDy);

        for (NSString *visualKey in _dragStartCenters) {
            NSString *layoutKey = [self layoutKeyForVisualKey:visualKey];
            VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
            if (elem == nil || !elem.visible) continue;
            CGSize size = [VirtualGamepadLayout scaledSizeForElement:elem key:layoutKey inSafeBounds:safeBounds];
            CGPoint startCenter = [_dragStartCenters[visualKey] CGPointValue];
            CGPoint targetCenter = CGPointMake(startCenter.x + dx, startCenter.y + dy);
            CGPoint norm = [VirtualGamepadLayout normalizedCenterForCenterPoint:targetCenter
                                                                    elementSize:size
                                                                   inSafeBounds:safeBounds];
            elem.cx = norm.x;
            elem.cy = norm.y;
        }
    } else {
        NSString *visualKey = _draggingElementKey;
        NSString *layoutKey = [self layoutKeyForVisualKey:visualKey];
        VirtualGamepadElementLayout *elem = [profile elementForKey:layoutKey];
        NSValue *startVal = _dragStartCenters[visualKey];
        if (elem != nil && startVal != nil) {
            CGSize size = [VirtualGamepadLayout scaledSizeForElement:elem key:layoutKey inSafeBounds:safeBounds];
            CGPoint startCenter = [startVal CGPointValue];
            CGPoint targetCenter = CGPointMake(startCenter.x + dx, startCenter.y + dy);
            CGPoint norm = [VirtualGamepadLayout normalizedCenterForCenterPoint:targetCenter
                                                                    elementSize:size
                                                                   inSafeBounds:safeBounds];
            elem.cx = norm.x;
            elem.cy = norm.y;
        }
    }

    profile.presetIdentifier = @"custom";
    [self refreshControlNodes];
}

- (void)finishDrag {
    _activeDragTouch = nil;
    _draggingElementKey = nil;
    _dragStartCenters = nil;
    [self positionInspectorInSafeBounds:[self safeLayoutBounds]];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    if (_activeDragTouch != nil && [touches containsObject:_activeDragTouch]) {
        [self finishDrag];
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    if (_activeDragTouch != nil && [touches containsObject:_activeDragTouch]) {
        [self finishDrag];
    }
}

@end

#endif
