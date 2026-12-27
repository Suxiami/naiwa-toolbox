//
//  WQAccess.h  (CarrierFX subset)
//
//  CarrierSwitch's engine (CarrierEngine.m) and model were written against
//  the WQAccess file-access API from WQ Files. The full WQAccess vendor
//  layer is NOT vendored here: 3106 already ships its own worse_query and
//  hotd0g exploit layers, and running two grant caches / two 4097 cooldowns
//  against the same XPC connection would interfere with each other.
//
//  This header declares only the subset CarrierFX actually calls. The
//  implementations live in CarrierAccessAdapter.m and forward to 3106's
//  worse_query_* / hd_* entry points. Signatures and semantics match the
//  upstream declarations so CarrierEngine.m stays unmodified.
//

#ifndef CarrierFX_WQAccess_h
#define CarrierFX_WQAccess_h

#import <Foundation/Foundation.h>
#include <sys/stat.h>

NS_ASSUME_NONNULL_BEGIN

/// Ask the exploit layers for sandbox access to `path` (a directory or a
/// file). Returns YES when a grant covering the path is held by this
/// process. Paths outside /private/var/mobile (notably the /System carrier
/// bundle targets, which are read-only system content the engine only
/// points symlinks at) are a no-op and return NO; callers must not treat
/// that as fatal, matching upstream behaviour.
BOOL wq_grant(NSString *path);

/// Drops every grant cached by the adapter (worse_query path entries and
/// hotd0g handles). The main chain must call this whenever it forgets all
/// worse_query tokens so both caches stay in sync.
void wq_invalidate_grant_cache(void);

/// lstat with grant-and-retry on EACCES/EPERM (parent first, then the path
/// itself). On failure returns NO and leaves the failing errno in place.
BOOL wq_stat(NSString *path, struct stat *st);

/// Directory listing (names only, "." and ".." excluded) with
/// grant-and-retry on denial. Returns nil and fills `errorText` on failure.
NSArray<NSString *> *_Nullable wq_list(NSString *directory, NSString *_Nullable *_Nullable errorText);

/// Stable identity of the item at `path`: @{device, inode, type} where
/// type is st_mode & S_IFMT. Nil when the item cannot be stat'ed.
NSDictionary<NSString *, NSNumber *> *_Nullable wq_item_identity(NSString *path);

/// Same identity dictionary built from an existing stat result.
NSDictionary<NSString *, NSNumber *> *wq_identity_for_stat(const struct stat *st);

/// Rename `path` to sibling `newName` only if the item still matches
/// `expectedIdentity` (nil identity skips the check, matching upstream)
/// and the destination does not already exist. Never replaces an existing
/// destination. Fills `errorText` on failure.
BOOL wq_rename_expecting(NSString *path,
                         NSString *newName,
                         NSDictionary<NSString *, NSNumber *> *_Nullable expectedIdentity,
                         NSString *_Nullable *_Nullable errorText);

/// chmod `path` to `mode` (0777 bits only; setuid/setgid/sticky bits are
/// preserved) only if the item still matches `expectedIdentity`.
/// Symlinks and special files are refused.
BOOL wq_chmod_expecting(NSString *path,
                        mode_t mode,
                        NSDictionary<NSString *, NSNumber *> *_Nullable expectedIdentity,
                        NSString *_Nullable *_Nullable errorText);

/// Delete `path` only if the item still matches `expectedIdentity`.
/// Directories are removed only when empty (rmdir semantics).
BOOL wq_delete_expecting(NSString *path,
                         NSDictionary<NSString *, NSNumber *> *_Nullable expectedIdentity,
                         NSString *_Nullable *_Nullable errorText);

/// The App Group identifier from the signed entitlements, or nil.
NSString *_Nullable wq_app_group(void);

/// YES when an App Group is present, i.e. the worse_query route can be
/// attempted. This does not prove the exploit itself still works.
BOOL wq_worse_query_available(void);

/// In-memory access log tail for the diagnostics page. Never written to
/// disk by CarrierFX.
NSString *wq_log_text(void);

NS_ASSUME_NONNULL_END

#endif /* CarrierFX_WQAccess_h */
