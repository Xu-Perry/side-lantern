#import <Foundation/Foundation.h>
#import "TailscaleState.h"
#include <assert.h>

static NSDictionary<NSString *, NSString *> *LoadStringsFile(NSString *path) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:path];
    assert(dict != nil);
    return dict;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // 1. Constants match design spec
        assert(TailscaleDirectGraceDuration == 2.0);
        assert(TailscaleDirectUpgradeDebounceDuration == 1.0);
        assert(TailscaleRelaySafeBitrateKbps == 6000);
        assert(TailscalePreLaunchDirectWaitTimeoutMs == 1500);

        // 2. Status badge resolution: 2.0s direct-optimization grace window & plain vs detail copy
        // Relay inside grace -> Optimizing direct link (both list and detail)
        assert(TailscaleResolveStatusBadgeKind(YES, NO, TailscaleHostRouteTailscaleRelay, YES, NO, NO) == TailscaleStatusBadgeOptimizingDirect);
        assert(TailscaleResolveStatusBadgeKind(YES, NO, TailscaleHostRouteTailscaleRelay, YES, YES, NO) == TailscaleStatusBadgeOptimizingDirect);
        // Relay after grace -> Plain limited label on list, DERP detail on detail view
        assert(TailscaleResolveStatusBadgeKind(YES, NO, TailscaleHostRouteTailscaleRelay, NO, NO, NO) == TailscaleStatusBadgeOnlineRelayLimited);
        assert(TailscaleResolveStatusBadgeKind(YES, NO, TailscaleHostRouteTailscaleRelay, NO, YES, NO) == TailscaleStatusBadgeOnlineRelayDetailed);
        // Direct P2P ignores grace window and immediately shows Online · Direct
        assert(TailscaleResolveStatusBadgeKind(YES, NO, TailscaleHostRouteTailscaleDirect, YES, NO, NO) == TailscaleStatusBadgeOnlineDirect);
        assert(TailscaleResolveStatusBadgeKind(YES, NO, TailscaleHostRouteTailscaleDirect, NO, NO, NO) == TailscaleStatusBadgeOnlineDirect);
        // LAN and WAN unaffected by grace window
        assert(TailscaleResolveStatusBadgeKind(YES, NO, TailscaleHostRouteLAN, YES, NO, NO) == TailscaleStatusBadgeOnlineLAN);
        assert(TailscaleResolveStatusBadgeKind(YES, NO, TailscaleHostRouteWAN, YES, NO, NO) == TailscaleStatusBadgeOnlineWAN);
        assert(TailscaleResolveStatusBadgeKind(YES, NO, TailscaleHostRouteNone, YES, NO, NO) == TailscaleStatusBadgeOnline);
        // Offline / Reconnecting / Connecting states
        assert(TailscaleResolveStatusBadgeKind(NO, YES, TailscaleHostRouteTailscaleRelay, YES, NO, YES) == TailscaleStatusBadgeOffline);
        assert(TailscaleResolveStatusBadgeKind(NO, NO, TailscaleHostRouteTailscaleRelay, YES, NO, YES) == TailscaleStatusBadgeReconnecting);
        assert(TailscaleResolveStatusBadgeKind(NO, NO, TailscaleHostRouteNone, NO, NO, NO) == TailscaleStatusBadgeConnecting);

        // 3. Pre-launch relay bitrate protection plan
        {
            TailscaleRelayBitratePlan capped = TailscaleResolveRelayBitratePlan(20000, @"relay");
            assert(capped.relayBitrateCapped == YES);
            assert(capped.effectiveBitrateKbps == 6000);
            assert(capped.savedTargetRemoteBitrateKbps == 20000);

            // Already <= 6000 kbps: no cap needed
            TailscaleRelayBitratePlan atLimit = TailscaleResolveRelayBitratePlan(6000, @"relay");
            assert(atLimit.relayBitrateCapped == NO);
            assert(atLimit.effectiveBitrateKbps == 6000);
            assert(atLimit.savedTargetRemoteBitrateKbps == 6000);

            TailscaleRelayBitratePlan belowLimit = TailscaleResolveRelayBitratePlan(4000, @"relay");
            assert(belowLimit.relayBitrateCapped == NO);
            assert(belowLimit.effectiveBitrateKbps == 4000);
            assert(belowLimit.savedTargetRemoteBitrateKbps == 4000);

            // Direct link: never capped
            TailscaleRelayBitratePlan direct = TailscaleResolveRelayBitratePlan(25000, @"direct");
            assert(direct.relayBitrateCapped == NO);
            assert(direct.effectiveBitrateKbps == 25000);
            assert(direct.savedTargetRemoteBitrateKbps == 25000);

            // Idle / nil: never capped
            TailscaleRelayBitratePlan idle = TailscaleResolveRelayBitratePlan(25000, @"idle");
            assert(idle.relayBitrateCapped == NO);
            assert(idle.effectiveBitrateKbps == 25000);
        }

        // 4. Auto-upgrade state machine: steady relay -> direct debounce -> restore -> clear capped
        {
            NSMutableArray<void (^)(void)> *scheduledBlocks = [NSMutableArray array];
            NSMutableArray<NSNumber *> *scheduledDelays = [NSMutableArray array];
            NSMutableArray<NSNumber *> *restoredBitrates = [NSMutableArray array];

            TailscaleRelayUpgradeController *ctrl = [[TailscaleRelayUpgradeController alloc]
                initWithSavedTargetBitrateKbps:18000
                                      schedule:^(NSTimeInterval delay, void (^operation)(void)) {
                                          [scheduledDelays addObject:@(delay)];
                                          [scheduledBlocks addObject:[operation copy]];
                                      }
                                restoreHandler:^(NSInteger targetBitrateKbps) {
                                    [restoredBitrates addObject:@(targetBitrateKbps)];
                                }];
            assert(ctrl.relayBitrateCapped == YES);
            assert(ctrl.savedTargetRemoteBitrateKbps == 18000);
            assert(ctrl.userManuallyAdjustedBitrate == NO);
            assert(ctrl.pendingDirectDebounce == NO);

            [ctrl markManualVideoReady];
            [ctrl handleConnectionMode:@"relay"];
            assert(scheduledBlocks.count == 0);

            // Transition to direct schedules one 1.0s debounce
            [ctrl handleConnectionMode:@"direct"];
            assert(ctrl.pendingDirectDebounce == YES);
            assert(scheduledBlocks.count == 1);
            assert(scheduledDelays.firstObject.doubleValue == 1.0);

            // Repeated direct events during debounce do NOT reschedule/reset timer
            [ctrl handleConnectionMode:@"direct"];
            [ctrl handleConnectionMode:@"direct"];
            assert(scheduledBlocks.count == 1);
            assert(restoredBitrates.count == 0);

            // Debounce fires -> restoreHandler invoked with 18000
            scheduledBlocks.firstObject();
            assert(ctrl.pendingDirectDebounce == NO);
            assert(ctrl.restoreInFlight == YES);
            assert(restoredBitrates.count == 1);
            assert(restoredBitrates.firstObject.integerValue == 18000);

            // Restore succeeds -> clears relayBitrateCapped
            [ctrl markRestoreSucceeded];
            assert(ctrl.restoreInFlight == NO);
            assert(ctrl.relayBitrateCapped == NO);

            // Subsequent events do nothing
            [ctrl handleConnectionMode:@"relay"];
            [ctrl handleConnectionMode:@"direct"];
            assert(scheduledBlocks.count == 1);
            assert(restoredBitrates.count == 1);
        }

        // 5. Flapping relay -> direct -> relay before 1.0s debounce cancels restore
        {
            NSMutableArray<void (^)(void)> *scheduledBlocks = [NSMutableArray array];
            NSMutableArray<NSNumber *> *restoredBitrates = [NSMutableArray array];

            TailscaleRelayUpgradeController *ctrl = [[TailscaleRelayUpgradeController alloc]
                initWithSavedTargetBitrateKbps:20000
                                      schedule:^(NSTimeInterval delay, void (^operation)(void)) {
                                          (void)delay;
                                          [scheduledBlocks addObject:[operation copy]];
                                      }
                                restoreHandler:^(NSInteger targetBitrateKbps) {
                                    [restoredBitrates addObject:@(targetBitrateKbps)];
                                }];
            [ctrl markManualVideoReady];
            [ctrl handleConnectionMode:@"direct"];
            assert(scheduledBlocks.count == 1);
            // Flap back to relay before debounce fires
            [ctrl handleConnectionMode:@"relay"];
            assert(ctrl.pendingDirectDebounce == NO);
            // Stale timer firing must be ignored
            scheduledBlocks[0]();
            assert(restoredBitrates.count == 0);
            assert(ctrl.restoreInFlight == NO);
            assert(ctrl.relayBitrateCapped == YES);

            // Stable direct afterwards succeeds
            [ctrl handleConnectionMode:@"direct"];
            assert(scheduledBlocks.count == 2);
            scheduledBlocks[1]();
            assert(restoredBitrates.count == 1);
            assert(restoredBitrates.firstObject.integerValue == 20000);
        }

        // 6. Direct upgrade confirmed BEFORE ManualVideoController finishes loading waits for markManualVideoReady
        {
            NSMutableArray<void (^)(void)> *scheduledBlocks = [NSMutableArray array];
            NSMutableArray<NSNumber *> *restoredBitrates = [NSMutableArray array];

            TailscaleRelayUpgradeController *ctrl = [[TailscaleRelayUpgradeController alloc]
                initWithSavedTargetBitrateKbps:15000
                                      schedule:^(NSTimeInterval delay, void (^operation)(void)) {
                                          (void)delay;
                                          [scheduledBlocks addObject:[operation copy]];
                                      }
                                restoreHandler:^(NSInteger targetBitrateKbps) {
                                    [restoredBitrates addObject:@(targetBitrateKbps)];
                                }];
            [ctrl handleConnectionMode:@"direct"];
            assert(scheduledBlocks.count == 1);
            scheduledBlocks[0]();
            // ManualVideoController not ready yet -> must not fire early
            assert(restoredBitrates.count == 0);
            assert(ctrl.restoreInFlight == NO);

            // As soon as ManualVideoController becomes ready, restore fires immediately
            [ctrl markManualVideoReady];
            assert(restoredBitrates.count == 1);
            assert(restoredBitrates.firstObject.integerValue == 15000);
            assert(ctrl.restoreInFlight == YES);
        }

        // 7. User manual bitrate adjustment permanently blocks auto-restore (even mid-debounce)
        {
            NSMutableArray<void (^)(void)> *scheduledBlocks = [NSMutableArray array];
            NSMutableArray<NSNumber *> *restoredBitrates = [NSMutableArray array];

            TailscaleRelayUpgradeController *ctrl = [[TailscaleRelayUpgradeController alloc]
                initWithSavedTargetBitrateKbps:20000
                                      schedule:^(NSTimeInterval delay, void (^operation)(void)) {
                                          (void)delay;
                                          [scheduledBlocks addObject:[operation copy]];
                                      }
                                restoreHandler:^(NSInteger targetBitrateKbps) {
                                    [restoredBitrates addObject:@(targetBitrateKbps)];
                                }];
            [ctrl markManualVideoReady];
            [ctrl handleConnectionMode:@"direct"];
            assert(ctrl.pendingDirectDebounce == YES);

            [ctrl markUserManuallyAdjustedBitrate];
            assert(ctrl.userManuallyAdjustedBitrate == YES);
            assert(ctrl.pendingDirectDebounce == NO);

            // Pending debounce block fires -> ignored
            scheduledBlocks[0]();
            assert(restoredBitrates.count == 0);

            // Future relay -> direct upgrades -> ignored
            [ctrl handleConnectionMode:@"relay"];
            [ctrl handleConnectionMode:@"direct"];
            assert(scheduledBlocks.count == 1);
            assert(restoredBitrates.count == 0);
        }

        // 8. Stream teardown (invalidate) cancels pending debounce & suppresses callbacks
        {
            NSMutableArray<void (^)(void)> *scheduledBlocks = [NSMutableArray array];
            NSMutableArray<NSNumber *> *restoredBitrates = [NSMutableArray array];

            TailscaleRelayUpgradeController *ctrl = [[TailscaleRelayUpgradeController alloc]
                initWithSavedTargetBitrateKbps:20000
                                      schedule:^(NSTimeInterval delay, void (^operation)(void)) {
                                          (void)delay;
                                          [scheduledBlocks addObject:[operation copy]];
                                      }
                                restoreHandler:^(NSInteger targetBitrateKbps) {
                                    [restoredBitrates addObject:@(targetBitrateKbps)];
                                }];
            [ctrl markManualVideoReady];
            [ctrl handleConnectionMode:@"direct"];
            [ctrl invalidate];
            assert(ctrl.invalidated == YES);
            assert(ctrl.pendingDirectDebounce == NO);
            scheduledBlocks[0]();
            assert(restoredBitrates.count == 0);
        }

        // 9. Restore failure sets restoreAttempted=YES so subsequent stateChanged (e.g. FPS/resolution changes) never re-trigger auto-restore
        {
            NSMutableArray<void (^)(void)> *scheduledBlocks = [NSMutableArray array];
            NSMutableArray<NSNumber *> *restoredBitrates = [NSMutableArray array];

            TailscaleRelayUpgradeController *ctrl = [[TailscaleRelayUpgradeController alloc]
                initWithSavedTargetBitrateKbps:20000
                                      schedule:^(NSTimeInterval delay, void (^operation)(void)) {
                                          (void)delay;
                                          [scheduledBlocks addObject:[operation copy]];
                                      }
                                restoreHandler:^(NSInteger targetBitrateKbps) {
                                    [restoredBitrates addObject:@(targetBitrateKbps)];
                                }];
            [ctrl markManualVideoReady];
            [ctrl handleConnectionMode:@"direct"];
            scheduledBlocks[0]();
            assert(ctrl.restoreInFlight == YES);
            assert(ctrl.restoreAttempted == YES);
            assert(restoredBitrates.count == 1);

            [ctrl markRestoreFailed];
            assert(ctrl.restoreInFlight == NO);
            assert(ctrl.restoreAttempted == YES);
            assert(ctrl.relayBitrateCapped == YES);

            // Subsequent ManualVideoController stateChanged callbacks (e.g. user later changing FPS/resolution) must NOT re-fire auto-restore
            [ctrl markManualVideoReady];
            [ctrl markManualVideoReady];
            assert(restoredBitrates.count == 1);
            assert(ctrl.restoreInFlight == NO);

            // Subsequent relay -> direct updates must also not re-trigger after permanent failure
            [ctrl handleConnectionMode:@"direct"];
            [ctrl handleConnectionMode:@"relay"];
            [ctrl handleConnectionMode:@"direct"];
            assert(scheduledBlocks.count == 1);
            assert(restoredBitrates.count == 1);
        }

        // 9b. Slider touch-down mid-debounce immediately suppresses pending restore before finger-up commit
        {
            NSMutableArray<void (^)(void)> *scheduledBlocks = [NSMutableArray array];
            NSMutableArray<NSNumber *> *restoredBitrates = [NSMutableArray array];

            TailscaleRelayUpgradeController *ctrl = [[TailscaleRelayUpgradeController alloc]
                initWithSavedTargetBitrateKbps:20000
                                      schedule:^(NSTimeInterval delay, void (^operation)(void)) {
                                          (void)delay;
                                          [scheduledBlocks addObject:[operation copy]];
                                      }
                                restoreHandler:^(NSInteger targetBitrateKbps) {
                                    [restoredBitrates addObject:@(targetBitrateKbps)];
                                }];
            [ctrl markManualVideoReady];
            [ctrl handleConnectionMode:@"direct"];
            assert(ctrl.pendingDirectDebounce == YES);
            assert(scheduledBlocks.count == 1);

            // User touches down on bitrate slider while 1.0s debounce is still ticking (before finger-up)
            [ctrl markUserManuallyAdjustedBitrate];
            assert(ctrl.userManuallyAdjustedBitrate == YES);
            assert(ctrl.pendingDirectDebounce == NO);

            // Debounce timer expires while user is still dragging -> MUST NOT fire auto-restore
            scheduledBlocks[0]();
            assert(restoredBitrates.count == 0);
            assert(ctrl.restoreInFlight == NO);
            assert(ctrl.restoreAttempted == NO);
        }

        // 10. Localization verification for both en.lproj and zh-Hans.lproj
        if (argc > 1) {
            NSString *iosRoot = [NSString stringWithUTF8String:argv[1]];
            NSDictionary *enDevices = LoadStringsFile([iosRoot stringByAppendingPathComponent:@"Limelight/en.lproj/Devices.strings"]);
            NSDictionary *zhDevices = LoadStringsFile([iosRoot stringByAppendingPathComponent:@"Limelight/zh-Hans.lproj/Devices.strings"]);
            NSDictionary *enStream = LoadStringsFile([iosRoot stringByAppendingPathComponent:@"Limelight/en.lproj/StreamTarget.strings"]);
            NSDictionary *zhStream = LoadStringsFile([iosRoot stringByAppendingPathComponent:@"Limelight/zh-Hans.lproj/StreamTarget.strings"]);

            assert([enDevices[@"status.online_p2p"] isEqualToString:@"Online · Direct"]);
            assert([zhDevices[@"status.online_p2p"] isEqualToString:@"在线 · 远程直连"]);
            assert([enDevices[@"status.online_optimizing_direct"] isEqualToString:@"Optimizing direct link..."]);
            assert([zhDevices[@"status.online_optimizing_direct"] isEqualToString:@"正在优化直连…"]);
            assert([enDevices[@"status.online_relay_limited"] isEqualToString:@"Online · Relay (Limited)"]);
            assert([zhDevices[@"status.online_relay_limited"] isEqualToString:@"在线 · 远程中继（画质受限）"]);
            assert(enDevices[@"status.online_derp_region"] != nil);
            assert(zhDevices[@"status.online_derp_region"] != nil);

            assert([enStream[@"stream.relay_bitrate_capped"] isEqualToString:@"Using relay — bitrate reduced for smoothness"]);
            assert([zhStream[@"stream.relay_bitrate_capped"] isEqualToString:@"当前网络走中继，已自动降低码率保障流畅"]);
            assert([enStream[@"stream.direct_quality_restored"] isEqualToString:@"Direct P2P active — full quality restored"]);
            assert([zhStream[@"stream.direct_quality_restored"] isEqualToString:@"已切换为直连，已恢复清晰画质"]);
        }

        puts("Tailscale Fast-P2P UX checks passed");
    }
    return 0;
}
