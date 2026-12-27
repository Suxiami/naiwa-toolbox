// CellularProbeShim.m
// Read-only cellular data via private CoreTelephony interfaces, adapted
// from CellularInfo (GPL-3.0, DevelopCubeLab) no-entitlement subset.
// Differences from upstream, by design:
//   * No direct linking of private classes/functions: NSClassFromString,
//     dlopen/dlsym, respondsToSelector: before every call.
//   * No singleton timer/delegate; one snapshot per explicit user visit.
//   * Only items documented as readable without extra entitlements.
//     Identifier/signal/plan/write APIs are not declared or called.
//   * Errors degrade per-item (denied/unsupported/unknown), never throw
//     across the boundary, and nothing is logged or persisted here.

#import "CellularProbeShim.h"
#import "Head/CoreTelephonyClient.h"
#import "Head/RadiosPreferences.h"
#import <dlfcn.h>
#import <objc/message.h>

#pragma mark - Entry helpers

static NSDictionary *CPEntry(NSString *section, NSString *key, NSString *value,
                             NSString *status, NSInteger code) {
    return @{@"section": section ?: @"device",
             @"key": key ?: @"",
             @"value": value ?: @"",
             @"status": status ?: @"unknown",
             @"code": @(code)};
}

static NSDictionary *CPBool(NSString *section, NSString *key, BOOL value) {
    return CPEntry(section, key, value ? @"true" : @"false", @"ok", 0);
}

static NSDictionary *CPErrorEntry(NSString *section, NSString *key, NSError *error) {
    if (!error) {
        return CPEntry(section, key, @"", @"unknown", 0);
    }
    // CommCenter codes (CellularInfo field notes): 1/13 = no entitlement,
    // 19 = unsupported on this device, 35 = no SIM / baseband restarting.
    NSString *status = @"unknown";
    if (error.code == 1 || error.code == 13) {
        status = @"denied";
    } else if (error.code == 19 || error.code == 45) {
        status = @"unsupported";
    }
    return CPEntry(section, key, @"", status, error.code);
}

static NSDictionary *CPUnsupported(NSString *section, NSString *key) {
    return CPEntry(section, key, @"", @"unsupported", 0);
}

#pragma mark - Dynamic resolution

static id CPClient(void) {
    static id client = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = NSClassFromString(@"CoreTelephonyClient");
        if (cls) {
            client = [[cls alloc] init];
        }
    });
    return client;
}

static BOOL CPResponds(id target, SEL selector) {
    return target != nil && [target respondsToSelector:selector];
}

/// NSNumber*-returning, NSError**-taking selector, e.g. isAnySimReadyWithError:.
static NSDictionary *CPNumberItem(id client, NSString *section, NSString *key, SEL selector) {
    if (!CPResponds(client, selector)) {
        return CPUnsupported(section, key);
    }
    NSError *error = nil;
    NSNumber *result = ((NSNumber *(*)(id, SEL, NSError **))objc_msgSend)(client, selector, &error);
    if (error || !result) {
        return CPErrorEntry(section, key, error);
    }
    return CPBool(section, key, result.boolValue);
}

/// BOOL-returning selector with no arguments, e.g. supportsCellular.
static NSDictionary *CPPlainBoolItem(id client, NSString *section, NSString *key, SEL selector) {
    if (!CPResponds(client, selector)) {
        return CPUnsupported(section, key);
    }
    BOOL result = ((BOOL (*)(id, SEL))objc_msgSend)(client, selector);
    return CPBool(section, key, result);
}

#pragma mark - Device items

static void CPAddDeviceItems(NSMutableArray *entries, id client) {
    NSString *section = @"device";

    // Airplane mode (read-only getter; the setter needs an entitlement we
    // neither have nor want). AppSupport is dlopen'ed lazily so a missing
    // private framework can never break app launch.
    void *appSupport = dlopen("/System/Library/PrivateFrameworks/AppSupport.framework/AppSupport",
                              RTLD_LAZY);
    Class radiosClass = appSupport ? NSClassFromString(@"RadiosPreferences") : nil;
    id radios = radiosClass ? [[radiosClass alloc] init] : nil;
    if (CPResponds(radios, @selector(airplaneMode))) {
        BOOL value = ((BOOL (*)(id, SEL))objc_msgSend)(radios, @selector(airplaneMode));
        [entries addObject:CPBool(section, @"airplaneMode", value)];
    } else {
        [entries addObject:CPUnsupported(section, @"airplaneMode")];
    }

    [entries addObject:CPPlainBoolItem(client, section, @"supportsCellular",
                                       @selector(supportsCellular))];
    [entries addObject:CPPlainBoolItem(client, section, @"dedicatedBearerSupport",
                                       @selector(hasDedicatedBearerSupport))];

    // Release-candidate baseband flag (NSNumber, no error out-param).
    if (CPResponds(client, @selector(getReleaseCandidateFlag))) {
        NSNumber *flag = ((NSNumber *(*)(id, SEL))objc_msgSend)(
            client, @selector(getReleaseCandidateFlag));
        [entries addObject:flag ? CPBool(section, @"releaseCandidateFlag", flag.boolValue)
                                : CPErrorEntry(section, @"releaseCandidateFlag", nil)];
    } else {
        [entries addObject:CPUnsupported(section, @"releaseCandidateFlag")];
    }

    [entries addObject:CPNumberItem(client, section, @"anySimReady",
                                    @selector(isAnySimReadyWithError:))];
    [entries addObject:CPNumberItem(client, section, @"needToLaunchSetUpESIM",
                                    @selector(needToLaunchSetUpeSIM:))];
    [entries addObject:CPNumberItem(client, section, @"shouldShowESIMTravelTip",
                                    @selector(shouldShoweSIMTravelTip:))];
    [entries addObject:CPNumberItem(client, section, @"shouldShowBrandedCallingInfo",
                                    @selector(shouldShowBrandedCallingInfo:))];

    // Packet context count (raw; 0 without entitlement per upstream notes).
    if (CPResponds(client, @selector(getPacketContextCount:))) {
        uint32_t count = 0;
        NSError *error = ((NSError *(*)(id, SEL, uint32_t *))objc_msgSend)(
            client, @selector(getPacketContextCount:), &count);
        [entries addObject:error ? CPErrorEntry(section, @"packetContextCount", error)
                                 : CPEntry(section, @"packetContextCount",
                                           [NSString stringWithFormat:@"%u", count], @"ok", 0)];
    } else {
        [entries addObject:CPUnsupported(section, @"packetContextCount")];
    }

    // Cellular data switch state via C entry points, dlsym-resolved.
    void *coreTelephony = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony",
                                 RTLD_LAZY);
    CTServerConnectionCreateFn createFn = coreTelephony
        ? (CTServerConnectionCreateFn)dlsym(coreTelephony, "_CTServerConnectionCreate") : NULL;
    CTServerConnectionGetCellularDataIsEnabledFn enabledFn = coreTelephony
        ? (CTServerConnectionGetCellularDataIsEnabledFn)dlsym(
              coreTelephony, "_CTServerConnectionGetCellularDataIsEnabled")
        : NULL;
    if (createFn && enabledFn) {
        CTServerConnectionRef connection = createFn(kCFAllocatorDefault, NULL, NULL);
        uint8_t enabled = 0;
        int rc = connection ? enabledFn(connection, &enabled) : -1;
        if (connection) {
            CFRelease(connection);
        }
        [entries addObject:rc == 0 ? CPBool(section, @"cellularDataEnabled", enabled != 0)
                                   : CPEntry(section, @"cellularDataEnabled", @"",
                                             @"unknown", rc)];
    } else {
        [entries addObject:CPUnsupported(section, @"cellularDataEnabled")];
    }

    // Connection availability (available + csiError reason).
    if (CPResponds(client, @selector(getInternetConnectionAvailabilitySync:))) {
        NSError *error = nil;
        id status = ((id (*)(id, SEL, NSError **))objc_msgSend)(
            client, @selector(getInternetConnectionAvailabilitySync:), &error);
        if (error || !status) {
            [entries addObject:CPErrorEntry(section, @"connectionAvailability", error)];
        } else {
            BOOL available = CPResponds(status, @selector(available))
                ? ((BOOL (*)(id, SEL))objc_msgSend)(status, @selector(available)) : NO;
            int csiError = CPResponds(status, @selector(csiError))
                ? ((int (*)(id, SEL))objc_msgSend)(status, @selector(csiError)) : 0;
            [entries addObject:CPEntry(section, @"connectionAvailability",
                                       [NSString stringWithFormat:@"available=%@ csiError=%d",
                                        available ? @"true" : @"false", csiError],
                                       @"ok", 0)];
        }
    } else {
        [entries addObject:CPUnsupported(section, @"connectionAvailability")];
    }

    // Connection state (raw fields only; QoS flows / APN name deliberately
    // not read — APN can identify the user's plan, flows are not QCI).
    if (CPResponds(client, @selector(getInternetConnectionStateSync:))) {
        NSError *error = nil;
        id state = ((id (*)(id, SEL, NSError **))objc_msgSend)(
            client, @selector(getInternetConnectionStateSync:), &error);
        if (error || !state) {
            [entries addObject:CPErrorEntry(section, @"connectionState", error)];
        } else {
            int rawState = CPResponds(state, @selector(state))
                ? ((int (*)(id, SEL))objc_msgSend)(state, @selector(state)) : 0;
            int ipFamily = CPResponds(state, @selector(ipFamily))
                ? ((int (*)(id, SEL))objc_msgSend)(state, @selector(ipFamily)) : 0;
            BOOL suspended = CPResponds(state, @selector(suspended))
                ? ((BOOL (*)(id, SEL))objc_msgSend)(state, @selector(suspended)) : NO;
            [entries addObject:CPEntry(section, @"connectionState",
                                       [NSString stringWithFormat:@"state=%d ipFamily=%d suspended=%@",
                                        rawState, ipFamily, suspended ? @"true" : @"false"],
                                       @"ok", 0)];
        }
    } else {
        [entries addObject:CPUnsupported(section, @"connectionState")];
    }
}

#pragma mark - Slot items

static id CPContextForSlot(id client, NSInteger slot, NSArray **allContexts) {
    // Prefer the full subscription list; fall back to a slot-constructed
    // context (upstream notes it is sufficient for these queries).
    if (*allContexts == nil && CPResponds(client, @selector(getSubscriptionInfoWithError:))) {
        NSError *error = nil;
        id info = ((id (*)(id, SEL, NSError **))objc_msgSend)(
            client, @selector(getSubscriptionInfoWithError:), &error);
        id subscriptions = (!error && CPResponds(info, @selector(subscriptions)))
            ? ((id (*)(id, SEL))objc_msgSend)(info, @selector(subscriptions)) : nil;
        *allContexts = [subscriptions isKindOfClass:[NSArray class]] ? subscriptions : @[];
    }
    for (id context in *allContexts) {
        if (CPResponds(context, @selector(slotID)) &&
            ((long long (*)(id, SEL))objc_msgSend)(context, @selector(slotID)) == slot) {
            return context;
        }
    }
    Class contextClass = NSClassFromString(@"CTXPCServiceSubscriptionContext");
    if (contextClass && [contextClass instancesRespondToSelector:@selector(initWithSlot:)]) {
        return [[contextClass alloc] initWithSlot:(int)slot];
    }
    return nil;
}

static void CPAddCarrierBundleItem(NSMutableArray *entries, id client, id context,
                                   NSString *section, NSString *key, NSString *bundleKey) {
    SEL selector = @selector(context:getCarrierBundleValue:error:);
    if (!CPResponds(client, selector)) {
        [entries addObject:CPUnsupported(section, key)];
        return;
    }
    NSError *error = nil;
    id value = ((id (*)(id, SEL, id, id, NSError **))objc_msgSend)(
        client, selector, context, @[bundleKey], &error);
    if (error) {
        [entries addObject:CPErrorEntry(section, key, error)];
    } else if (!value) {
        [entries addObject:CPEntry(section, key, @"", @"unknown", 0)];
    } else if ([value isKindOfClass:[NSNumber class]]) {
        [entries addObject:CPBool(section, key, [(NSNumber *)value boolValue])];
    } else if ([value isKindOfClass:[NSString class]]) {
        [entries addObject:CPEntry(section, key, value, @"ok", 0)];
    } else if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (id element in (NSArray *)value) {
            if ([element isKindOfClass:[NSString class]]) {
                [parts addObject:element];
            }
        }
        [entries addObject:CPEntry(section, key,
                                   [parts componentsJoinedByString:@", "], @"ok", 0)];
    } else {
        [entries addObject:CPEntry(section, key, @"", @"unknown", 0)];
    }
}

static void CPAddSlotItems(NSMutableArray *entries, id client, NSInteger slot,
                           NSArray **allContexts) {
    NSString *section = [NSString stringWithFormat:@"slot%ld", (long)slot];
    id context = CPContextForSlot(client, slot, allContexts);
    if (!context) {
        [entries addObject:CPUnsupported(section, @"slotContext")];
        return;
    }

    // SIM presence flags from the context itself (no CommCenter round trip).
    if (CPResponds(context, @selector(isSimPresent))) {
        BOOL present = ((BOOL (*)(id, SEL))objc_msgSend)(context, @selector(isSimPresent));
        [entries addObject:CPBool(section, @"simPresent", present)];
    }
    if (CPResponds(context, @selector(isSimGood))) {
        BOOL good = ((BOOL (*)(id, SEL))objc_msgSend)(context, @selector(isSimGood));
        [entries addObject:CPBool(section, @"simGood", good)];
    }

    // Radio access technology string.
    if (CPResponds(client, @selector(copyRadioAccessTechnology:error:))) {
        NSError *error = nil;
        NSString *rat = ((NSString *(*)(id, SEL, id, NSError **))objc_msgSend)(
            client, @selector(copyRadioAccessTechnology:error:), context, &error);
        [entries addObject:(error || !rat)
            ? CPErrorEntry(section, @"radioAccessTechnology", error)
            : CPEntry(section, @"radioAccessTechnology", rat, @"ok", 0)];
    } else {
        [entries addObject:CPUnsupported(section, @"radioAccessTechnology")];
    }

    // Data status: the richest no-entitlement object. Read fields through
    // guarded getters only; unknown future fields are simply not shown.
    id dataStatus = nil;
    if (CPResponds(client, @selector(getDataStatus:error:))) {
        NSError *error = nil;
        dataStatus = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(
            client, @selector(getDataStatus:error:), context, &error);
        if (error || !dataStatus) {
            [entries addObject:CPErrorEntry(section, @"dataStatus", error)];
            dataStatus = nil;
        }
    } else {
        [entries addObject:CPUnsupported(section, @"dataStatus")];
    }
    if (dataStatus) {
        struct { NSString *key; SEL selector; int kind; } fields[] = {
            {@"attached", @selector(attached), 0},
            {@"dataSim", @selector(dataSim), 0},
            {@"inHomeCountry", @selector(inHomeCountry), 0},
            {@"roamAllowed", @selector(roamAllowed), 0},
            {@"cellularDataPossible", @selector(cellularDataPossible), 0},
            {@"newRadioCoverage", @selector(newRadioCoverage), 0},
            {@"newRadioSaCoverage", @selector(newRadioSaCoverage), 0},
            {@"newRadioNsaCoverage", @selector(newRadioNsaCoverage), 0},
            {@"indicator", @selector(indicator), 1},
            {@"indicatorOverride", @selector(indicatorOverride), 1},
            {@"radioTechnology", @selector(radioTechnology), 1},
            {@"dataMode", @selector(dataMode), 1},
            {@"dataBearerTechnology", @selector(dataBearerTechnology), 1},
            {@"activeContexts", @selector(activeContexts), 2},
            {@"totalActiveContexts", @selector(totalActiveContexts), 2},
            {@"reason", @selector(reason), 1},
        };
        for (NSUInteger i = 0; i < sizeof(fields) / sizeof(fields[0]); i++) {
            if (!CPResponds(dataStatus, fields[i].selector)) {
                [entries addObject:CPUnsupported(section, fields[i].key)];
                continue;
            }
            if (fields[i].kind == 0) {
                BOOL value = ((BOOL (*)(id, SEL))objc_msgSend)(dataStatus, fields[i].selector);
                [entries addObject:CPBool(section, fields[i].key, value)];
            } else if (fields[i].kind == 1) {
                int value = ((int (*)(id, SEL))objc_msgSend)(dataStatus, fields[i].selector);
                [entries addObject:CPEntry(section, fields[i].key,
                                           [NSString stringWithFormat:@"%d", value], @"ok", 0)];
            } else {
                unsigned value = ((unsigned (*)(id, SEL))objc_msgSend)(dataStatus, fields[i].selector);
                [entries addObject:CPEntry(section, fields[i].key,
                                           [NSString stringWithFormat:@"%u", value], @"ok", 0)];
            }
        }
        // 5GA is indicatorOverride == 19 per upstream field notes.
        if (CPResponds(dataStatus, @selector(indicatorOverride))) {
            int override = ((int (*)(id, SEL))objc_msgSend)(
                dataStatus, @selector(indicatorOverride));
            [entries addObject:CPBool(section, @"fiveGA", override == 19)];
        }
    }

    // Home-country network policy (NSNumber variant; the BOOL-typed
    // classdump signature is wrong per upstream notes).
    if (CPResponds(client, @selector(copyIsInHomeCountry:error:))) {
        NSError *error = nil;
        NSNumber *value = ((NSNumber *(*)(id, SEL, id, NSError **))objc_msgSend)(
            client, @selector(copyIsInHomeCountry:error:), context, &error);
        [entries addObject:(error || !value)
            ? CPErrorEntry(section, @"homeCountryPolicy", error)
            : CPBool(section, @"homeCountryPolicy", value.boolValue)];
    } else {
        [entries addObject:CPUnsupported(section, @"homeCountryPolicy")];
    }

    // Active data services; IMS registration (basic) is inferred from the
    // presence of the IMS service type, matching upstream's fallback.
    if (CPResponds(client, @selector(getActiveConnections:error:))) {
        NSError *error = nil;
        NSArray *services = ((NSArray *(*)(id, SEL, id, NSError **))objc_msgSend)(
            client, @selector(getActiveConnections:error:), context, &error);
        if (error || ![services isKindOfClass:[NSArray class]]) {
            [entries addObject:CPErrorEntry(section, @"activeConnections", error)];
            [entries addObject:CPErrorEntry(section, @"imsRegisteredBasic", error)];
        } else {
            NSMutableArray *names = [NSMutableArray array];
            BOOL ims = NO;
            for (id service in services) {
                if ([service isKindOfClass:[NSString class]]) {
                    [names addObject:service];
                    if ([(NSString *)service containsString:@"IMS"]) {
                        ims = YES;
                    }
                }
            }
            [entries addObject:CPEntry(section, @"activeConnections",
                                       [names componentsJoinedByString:@", "], @"ok", 0)];
            [entries addObject:CPBool(section, @"imsRegisteredBasic", ims)];
        }
    } else {
        [entries addObject:CPUnsupported(section, @"activeConnections")];
        [entries addObject:CPUnsupported(section, @"imsRegisteredBasic")];
    }

    // Carrier-bundle configuration values (read-only, fixed key list —
    // arbitrary keys can crash CommCenter per upstream warning).
    CPAddCarrierBundleItem(entries, client, context, section,
                           @"lteIndicatorText", @"DataIndicatorOverrideForLTE");
    CPAddCarrierBundleItem(entries, client, context, section,
                           @"nrMmwaveIndicatorText", @"DataIndicatorOverrideForNRMmwave");
    CPAddCarrierBundleItem(entries, client, context, section,
                           @"show4GSwitch", @"Show4GSwitch");
    CPAddCarrierBundleItem(entries, client, context, section,
                           @"showVoLTESwitch", @"ShowVolteSwitch");
    CPAddCarrierBundleItem(entries, client, context, section,
                           @"supportedSIMs", @"SupportedSIMs");

    // Carrier bookmarks (async, bounded wait; snapshot runs off-main).
    if (CPResponds(client, @selector(copyCarrierBookmarks:completion:))) {
        dispatch_semaphore_t sema = dispatch_semaphore_create(0);
        __block NSDictionary *result = nil;
        __block NSError *bookmarkError = nil;
        ((void (*)(id, SEL, id, id))objc_msgSend)(
            client, @selector(copyCarrierBookmarks:completion:), context,
            ^(NSDictionary *bookmarks, NSError *error) {
                result = bookmarks;
                bookmarkError = error;
                dispatch_semaphore_signal(sema);
            });
        long timedOut = dispatch_semaphore_wait(
            sema, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
        if (timedOut != 0) {
            [entries addObject:CPEntry(section, @"carrierBookmarks", @"", @"unknown", 0)];
        } else if (bookmarkError) {
            [entries addObject:CPErrorEntry(section, @"carrierBookmarks", bookmarkError)];
        } else {
            id list = [result isKindOfClass:[NSDictionary class]]
                ? result[@"CarrierBookmarks"] : nil;
            NSUInteger count = [list isKindOfClass:[NSArray class]] ? [list count] : 0;
            [entries addObject:CPEntry(section, @"carrierBookmarks",
                                       [NSString stringWithFormat:@"%lu", (unsigned long)count],
                                       @"ok", 0)];
        }
    } else {
        [entries addObject:CPUnsupported(section, @"carrierBookmarks")];
    }

    // Travel eSIM (iOS 26+, async, bounded wait).
    if (@available(iOS 26.0, *)) {
        if (CPResponds(client, @selector(isTraveleSIM:completion:))) {
            dispatch_semaphore_t sema = dispatch_semaphore_create(0);
            __block BOOL isTravel = NO;
            __block NSError *travelError = nil;
            ((void (*)(id, SEL, id, id))objc_msgSend)(
                client, @selector(isTraveleSIM:completion:), context,
                ^(BOOL value, NSError *error) {
                    isTravel = value;
                    travelError = error;
                    dispatch_semaphore_signal(sema);
                });
            long timedOut = dispatch_semaphore_wait(
                sema, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
            if (timedOut != 0) {
                [entries addObject:CPEntry(section, @"travelESIM", @"", @"unknown", 0)];
            } else if (travelError) {
                [entries addObject:CPErrorEntry(section, @"travelESIM", travelError)];
            } else {
                [entries addObject:CPBool(section, @"travelESIM", isTravel)];
            }
        } else {
            [entries addObject:CPUnsupported(section, @"travelESIM")];
        }
    }
}

NSArray<NSDictionary<NSString *, id> *> *CellularProbeSnapshot(void) {
    NSMutableArray *entries = [NSMutableArray array];
    id client = CPClient();
    if (!client) {
        [entries addObject:CPUnsupported(@"device", @"coreTelephonyClient")];
        return [entries copy];
    }
    CPAddDeviceItems(entries, client);
    NSArray *allContexts = nil;
    // Dual-SIM devices expose slots 1 and 2; a missing slot degrades to
    // per-item errors from CommCenter rather than hiding the section.
    CPAddSlotItems(entries, client, 1, &allContexts);
    CPAddSlotItems(entries, client, 2, &allContexts);
    return [entries copy];
}
