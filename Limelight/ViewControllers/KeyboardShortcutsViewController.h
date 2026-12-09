#import <UIKit/UIKit.h>
#import "KeyboardShortcut.h"

@interface KeyboardShortcutsViewController : UIViewController
@property (nonatomic, copy, nullable) NSString *hostPlatform;
@property (nonatomic, copy) void (^shortcutHandler)(KeyboardShortcut *shortcut);
@property (nonatomic, copy) void (^editingHandler)(void);
- (instancetype)initWithHostPlatform:(nullable NSString *)hostPlatform;
@end
