/*
 * Trimmed subset of the classdump-generated CoreTelephonyClient header
 * (iOS 17.1, classdump-dyld, GPLv3, Copyright © 2013-2016 Elias Limneos)
 * as carried by CellularInfo (GPL-3.0, DevelopCubeLab). Only the selectors
 * actually called by CellularProbeShim are declared here. All calls go
 * through NSClassFromString + respondsToSelector: guards; nothing in this
 * header is linked directly, so a removed selector degrades to "unknown"
 * instead of failing at dyld load time.
 */

#import <Foundation/Foundation.h>
#import "CTXPCServiceSubscriptionContext.h"
#import "CTXPCServiceSubscriptionInfo.h"
#import "CTDataStatus.h"
#import "CTDataStatusBasic.h"
#import "CTDataConnectionStatus.h"
#import "CTDataConnectionAvailabilityStatus.h"
#import "CTIMSRegistrationStatus.h"

@interface CoreTelephonyClient : NSObject
- (BOOL)supportsCellular API_AVAILABLE(ios(15.0));
- (NSNumber *)getReleaseCandidateFlag API_AVAILABLE(ios(15.4));
- (NSNumber *)isAnySimReadyWithError:(NSError **)error API_AVAILABLE(ios(16.4));
- (CTXPCServiceSubscriptionInfo *)getSubscriptionInfoWithError:(NSError **)error;
- (NSError *)getPacketContextCount:(uint32_t *)count;
- (NSArray<NSString *> *)getActiveConnections:(CTXPCServiceSubscriptionContext *)context
                                        error:(NSError **)error;
- (NSString *)copyRadioAccessTechnology:(CTXPCServiceSubscriptionContext *)context
                                  error:(NSError **)error;
- (id)context:(CTXPCServiceSubscriptionContext *)context
    getCarrierBundleValue:(NSArray<NSString *> *)keyHierarchy
                    error:(NSError **)error;
- (void)copyCarrierBookmarks:(CTXPCServiceSubscriptionContext *)context
                  completion:(void (^)(NSDictionary *result, NSError *error))completion;
- (NSNumber *)copyIsInHomeCountry:(CTXPCServiceSubscriptionContext *)context
                            error:(NSError **)error API_AVAILABLE(ios(13.0));
- (CTDataStatus *)getDataStatus:(CTXPCServiceSubscriptionContext *)context
                          error:(NSError **)error;
- (CTDataStatusBasic *)getDataStatusBasic:(CTXPCServiceSubscriptionContext *)context
                                    error:(NSError **)error API_AVAILABLE(ios(15.4));
- (CTDataConnectionAvailabilityStatus *)getInternetConnectionAvailabilitySync:(NSError **)error
    API_AVAILABLE(ios(13.0));
- (CTDataConnectionStatus *)getInternetConnectionStateSync:(NSError **)error
    API_AVAILABLE(ios(13.0));
- (BOOL)hasDedicatedBearerSupport API_AVAILABLE(ios(15.0));
- (NSNumber *)needToLaunchSetUpeSIM:(NSError **)error API_AVAILABLE(ios(16.0));
- (NSNumber *)shouldShowBrandedCallingInfo:(NSError **)error API_AVAILABLE(ios(16.0));
- (NSNumber *)shouldShoweSIMTravelTip:(NSError **)error API_AVAILABLE(ios(17.0));
- (void)isTraveleSIM:(CTXPCServiceSubscriptionContext *)context
          completion:(void (^)(BOOL isTravelESIM, NSError *error))completion
    API_AVAILABLE(ios(26.0));
@end

/* C entry points, resolved with dlsym at call time (never linked). */
typedef struct _CTServerConnection *CTServerConnectionRef;
typedef CTServerConnectionRef (*CTServerConnectionCreateFn)(CFAllocatorRef, void *, void *);
typedef int (*CTServerConnectionGetCellularDataIsEnabledFn)(CTServerConnectionRef, uint8_t *);
