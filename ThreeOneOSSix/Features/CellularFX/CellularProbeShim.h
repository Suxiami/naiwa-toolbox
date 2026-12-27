#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One-shot, read-only cellular snapshot via private CoreTelephony
/// interfaces. Everything is resolved dynamically (NSClassFromString /
/// dlopen + dlsym) and guarded by respondsToSelector:, so a selector
/// removed by a future iOS degrades that single item instead of crashing
/// the app at launch or call time. No entitlement beyond the app's
/// existing App Group is used or required; items CommCenter refuses come
/// back with status "denied".
///
/// Returns an array of entry dictionaries:
///   section: @"device" or @"slot1" / @"slot2" ...
///   key:     stable item key (label mapping lives in CellularProbe.swift)
///   value:   display-ready raw value string (may be empty)
///   status:  @"ok" | @"denied" | @"unsupported" | @"unknown"
///   code:    NSNumber, CommCenter error code when status != ok (0 else)
///
/// Blocking: synchronous XPC plus two bounded async waits (2 s each).
/// Call off the main thread. No timer, no caching, no persistence.
NSArray<NSDictionary<NSString *, id> *> *CellularProbeSnapshot(void);

NS_ASSUME_NONNULL_END
