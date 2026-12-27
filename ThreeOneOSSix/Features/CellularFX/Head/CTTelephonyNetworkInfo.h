/*
* Trimmed subset of the classdump-generated CTTelephonyNetworkInfo header
* (iOS 17.1, classdump-dyld, GPLv3, Copyright © 2013-2016 Elias Limneos)
* as carried by CellularInfo (GPL-3.0). The upstream category-with-ivars
* declaration does not compile as-is and nothing here is called yet; only
* the descriptor surface is kept for reference/future use.
*/

#import <Foundation/Foundation.h>
#import <CoreTelephony/CTTelephonyNetworkInfo.h>
#import "CTServiceDescriptorContainer.h"

@interface CTTelephonyNetworkInfo (CellularFXPrivate)
@property (nonatomic, readonly) CTServiceDescriptorContainer *descriptors;
@property (nonatomic, copy, readonly) NSString *dataServiceIdentifier;
@end
