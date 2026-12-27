//
//  WQAccessSafety.h  (CarrierFX subset)
//
//  Only WQCanonicalVarPath is used by CarrierEngine.m. Semantics match the
//  upstream helper exactly: "/var" and "/var/..." are rewritten to the
//  "/private/var" form; nothing else is normalised (in particular ".."
//  components are left alone for the engine's own path validation).
//

#ifndef CarrierFX_WQAccessSafety_h
#define CarrierFX_WQAccessSafety_h

#import <Foundation/Foundation.h>

static inline NSString *WQCanonicalVarPath(NSString *path)
{
    if (![path isKindOfClass:NSString.class]) return path;
    if ([path isEqualToString:@"/var"]) return @"/private/var";
    if ([path hasPrefix:@"/var/"]) {
        return [@"/private/var" stringByAppendingString:[path substringFromIndex:4]];
    }
    return path;
}

#endif /* CarrierFX_WQAccessSafety_h */
