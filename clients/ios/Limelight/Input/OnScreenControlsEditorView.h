//
//  OnScreenControlsEditorView.h
//  Moonlight
//

#import <UIKit/UIKit.h>
#import "VirtualGamepadLayout.h"

#if !TARGET_OS_TV

NS_ASSUME_NONNULL_BEGIN

@interface OnScreenControlsEditorView : UIView

@property (nonatomic, readonly) VirtualGamepadLayout *draftLayout;
@property (nonatomic, readonly) VirtualGamepadOrientation activeOrientation;
@property (nonatomic, copy, readonly, nullable) NSString *selectedElementKey;
@property (nonatomic) BOOL groupABXYDrag;
@property (nonatomic) BOOL separateControlsSurface;
@property (nonatomic, getter=isInspectorCollapsed) BOOL inspectorCollapsed;

@property (nonatomic, copy, nullable) void (^onSave)(VirtualGamepadLayout *layout);
@property (nonatomic, copy, nullable) void (^onCancel)(void);

- (instancetype)initWithLayout:(VirtualGamepadLayout *)layout
                      swapABXY:(BOOL)swapABXY
       separateControlsSurface:(BOOL)separateControlsSurface;

- (void)selectElementKey:(nullable NSString *)key;
- (void)applyPreset:(VirtualGamepadPreset)preset;
- (void)resetCurrentProfile;
- (void)setSelectedElementHidden:(BOOL)hidden;
- (void)restoreElementKey:(NSString *)key;

@end

NS_ASSUME_NONNULL_END

#endif
