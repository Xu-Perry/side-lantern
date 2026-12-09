#import <UIKit/UIKit.h>
#import "TailscaleState.h"

NS_ASSUME_NONNULL_BEGIN

@interface TailscaleViewController : UITableViewController

@property (nonatomic, copy, nullable) void (^onSelectPeer)(TailscalePeer *peer, NSString *loopbackAddress);

@end

NS_ASSUME_NONNULL_END
