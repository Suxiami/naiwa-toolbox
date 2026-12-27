//
//  WQHotdog.h  (CarrierFX subset)
//
//  CarrierSwitch's engine and model query hotd0g state through these four
//  entry points. In this integration they are backed by 3106's own hotd0g
//  shim (exploit/hotd0g/Hotd0gShim.h); see CarrierAccessAdapter.m.
//
//  3106's local-swap route needs no user-picked FileProvider carrier
//  folder, so the carrier state is always "ready" and picking a folder in
//  the UI is only a manual retry trigger (connection reset + refresh).
//

#ifndef CarrierFX_WQHotdog_h
#define CarrierFX_WQHotdog_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQHotdogCarrierState) {
    WQHotdogCarrierStateMissing = 0,
    WQHotdogCarrierStateUnchecked = 1,
    WQHotdogCarrierStateReady = 2,
};

/// Human-readable hotd0g channel state. Never nil.
NSString *wq_hotdog_status(void);

/// Carrier-folder state. Always Ready in this integration (local-swap
/// route, no user folder required).
WQHotdogCarrierState wq_hotdog_carrier_state(void);

/// Manual retry trigger from the folder picker: validates the URL is a
/// file URL and resets the hotd0g connection so the next refresh retries
/// every route. The folder itself is not stored or modified.
BOOL wq_hotdog_set_carrier_url(NSURL *url);

/// Reset the hotd0g connection and drop adapter-held grant handles.
void wq_hotdog_reset(void);

NS_ASSUME_NONNULL_END

#endif /* CarrierFX_WQHotdog_h */
