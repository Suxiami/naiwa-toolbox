//
//  CarrierAccessAdapter.m
//
//  Adapter between CarrierSwitch's WQAccess/WQHotdog API surface (used by
//  CarrierEngine.m and CarrierSwitchModel.swift) and 3106's own exploit
//  layers: worse_query (exploit/worse_query.h) and the hotd0g shim
//  (exploit/hotd0g/Hotd0gShim.h). The upstream WQAccess vendor layer is
//  deliberately not vendored, so there is exactly one grant cache and one
//  XPC connection owner per exploit route.
//
//  Grant order for a path mirrors 3106's Hotd0gAccess library routing:
//  worse_query first when an App Group is present, then hotd0g
//  local-swap -> photos -> fid -> bookmark. Hotd0g handles returned by the
//  shim are owned by this adapter, cached per path (bounded, FIFO
//  eviction), and released exactly once. Worse_query handles are owned by
//  3106's internal cache and are never released here.
//
//  The identity-checked rename/chmod/delete operations are implemented
//  here with openat/fstatat so the identity check and the operation act on
//  the same parent directory descriptor. Rename never replaces an
//  existing destination. Every operation re-verifies the result before
//  reporting success, and retries once after a grant when the sandbox
//  refuses with EACCES/EPERM.
//

#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQHotdog.h"
#import "../../exploit/worse_query.h"
#import "../../exploit/hotd0g/Hotd0gShim.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// Darwin renameatx_np with RENAME_EXCL: atomic rename that fails with
// EEXIST instead of replacing the destination. Declared here because
// the SDK header only exposes it under _DARWIN_C_SOURCE.
#ifndef RENAME_EXCL
#define RENAME_EXCL 0x00000004
#endif
int renameatx_np(int fromfd, const char *from, int tofd, const char *to,
                 unsigned int flags);

#pragma mark - In-memory log

static NSLock *CSAdapterLogLock(void)
{
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

static NSMutableArray<NSString *> *CSAdapterLogLines(void)
{
    static NSMutableArray<NSString *> *lines;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lines = [NSMutableArray array]; });
    return lines;
}

static void CSAdapterLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void CSAdapterLog(NSString *format, ...)
{
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"%@ %@", [formatter stringFromDate:NSDate.date], message];
    NSLock *lock = CSAdapterLogLock();
    [lock lock];
    NSMutableArray<NSString *> *lines = CSAdapterLogLines();
    [lines addObject:line];
    while (lines.count > 200) [lines removeObjectAtIndex:0];
    [lock unlock];
}

NSString *wq_log_text(void)
{
    NSLock *lock = CSAdapterLogLock();
    [lock lock];
    NSString *text = [CSAdapterLogLines() componentsJoinedByString:@"\n"];
    [lock unlock];
    return text ?: @"";
}

#pragma mark - Grant cache

/// Serialises grant attempts: the hotd0g XPC routes are not safe to race
/// against themselves, and the engine only ever grants from one queue.
static NSLock *CSAdapterGrantLock(void)
{
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

/// path -> NSNumber hotd0g handle owned by this adapter.
static NSMutableDictionary<NSString *, NSNumber *> *CSAdapterHotdogHandles(void)
{
    static NSMutableDictionary<NSString *, NSNumber *> *handles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ handles = [NSMutableDictionary dictionary]; });
    return handles;
}

static NSMutableArray<NSString *> *CSAdapterHotdogHandleOrder(void)
{
    static NSMutableArray<NSString *> *order;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ order = [NSMutableArray array]; });
    return order;
}

/// Paths already covered by a worse_query grant (handle owned by 3106).
/// Bounded FIFO: the main chain's token LRU can evict or forget these
/// grants at any time, so this cache must never grow unbounded or be
/// trusted without a reachability re-check (see wq_grant).
static NSMutableSet<NSString *> *CSAdapterWorseGrantedPaths(void)
{
    static NSMutableSet<NSString *> *paths;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ paths = [NSMutableSet set]; });
    return paths;
}

static NSMutableArray<NSString *> *CSAdapterWorseGrantedOrder(void)
{
    static NSMutableArray<NSString *> *order;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ order = [NSMutableArray array]; });
    return order;
}

static const NSUInteger CSAdapterMaxWorseGrantedPaths = 32;
static void CSAdapterDropHotdogHandles(void);

/// Caller must hold the grant lock.
static void CSAdapterRememberWorseGrant(NSString *path)
{
    NSMutableSet<NSString *> *paths = CSAdapterWorseGrantedPaths();
    NSMutableArray<NSString *> *order = CSAdapterWorseGrantedOrder();
    [order removeObject:path];
    [paths addObject:path];
    [order addObject:path];
    while (order.count > CSAdapterMaxWorseGrantedPaths) {
        [paths removeObject:order.firstObject];
        [order removeObjectAtIndex:0];
    }
}

/// Caller must hold the grant lock. Drops one cached grant (worse_query
/// path entry and/or hotd0g handle) so the next wq_grant re-acquires it.
static void CSAdapterForgetGrantLocked(NSString *path)
{
    [CSAdapterWorseGrantedPaths() removeObject:path];
    [CSAdapterWorseGrantedOrder() removeObject:path];
    NSNumber *handle = CSAdapterHotdogHandles()[path];
    if (handle) {
        hd_release_extension_handle(handle.longLongValue);
        [CSAdapterHotdogHandles() removeObjectForKey:path];
        [CSAdapterHotdogHandleOrder() removeObject:path];
    }
}

/// Drops every cached grant in this adapter. The main chain calls this
/// whenever it forgets all worse_query tokens, so the adapter can never
/// report a grant the main chain has already dropped.
void wq_invalidate_grant_cache(void)
{
    NSLock *lock = CSAdapterGrantLock();
    [lock lock];
    [CSAdapterWorseGrantedPaths() removeAllObjects];
    [CSAdapterWorseGrantedOrder() removeAllObjects];
    CSAdapterDropHotdogHandles();
    [lock unlock];
    CSAdapterLog(@"grant cache invalidated");
}

static const NSUInteger CSAdapterMaxHotdogHandles = 32;

/// Caller must hold the grant lock.
static void CSAdapterStoreHotdogHandle(NSString *path, int64_t handle)
{
    NSMutableDictionary<NSString *, NSNumber *> *handles = CSAdapterHotdogHandles();
    NSMutableArray<NSString *> *order = CSAdapterHotdogHandleOrder();
    NSNumber *previous = handles[path];
    if (previous) {
        hd_release_extension_handle(previous.longLongValue);
        [order removeObject:path];
    }
    handles[path] = @(handle);
    [order addObject:path];
    while (order.count > CSAdapterMaxHotdogHandles) {
        NSString *oldest = order.firstObject;
        NSNumber *evicted = handles[oldest];
        [handles removeObjectForKey:oldest];
        [order removeObjectAtIndex:0];
        if (evicted) hd_release_extension_handle(evicted.longLongValue);
    }
}

/// Caller must hold the grant lock.
static void CSAdapterDropHotdogHandles(void)
{
    NSMutableDictionary<NSString *, NSNumber *> *handles = CSAdapterHotdogHandles();
    for (NSNumber *handle in handles.allValues) {
        hd_release_extension_handle(handle.longLongValue);
    }
    [handles removeAllObjects];
    [CSAdapterHotdogHandleOrder() removeAllObjects];
}

#pragma mark - Grant

static BOOL CSAdapterIsGrantablePath(NSString *path)
{
    if (![path isKindOfClass:NSString.class] || !path.length) return NO;
    if ([path rangeOfString:@"\0"].location != NSNotFound) return NO;
    // Only the mobile tree is reachable by either exploit route. /System
    // carrier bundle targets are symlink destinations, never grant
    // targets; refusing here makes engine calls for them a safe no-op.
    if (![path hasPrefix:@"/private/var/mobile/"]) return NO;
    for (NSString *part in path.pathComponents) {
        if ([part isEqualToString:@".."]) return NO;
    }
    return YES;
}

/// A grant is only useful if the path is no longer sandbox-hidden.
/// ENOENT is fine (grant worked, item simply does not exist yet).
static BOOL CSAdapterPathReachable(NSString *path)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) == 0) return YES;
    return errno != EACCES && errno != EPERM;
}

BOOL wq_grant(NSString *path)
{
    NSString *canonical = WQCanonicalVarPath(path ?: @"");
    if (!CSAdapterIsGrantablePath(canonical)) return NO;

    NSLock *lock = CSAdapterGrantLock();
    [lock lock];

    if ([CSAdapterWorseGrantedPaths() containsObject:canonical] ||
        CSAdapterHotdogHandles()[canonical] != nil) {
        if (CSAdapterPathReachable(canonical)) {
            [lock unlock];
            return YES;
        }
        // Cached grant no longer reaches the path (main chain forgot the
        // token, LRU eviction, connection reset): drop it and fall
        // through to a fresh grant instead of reporting false success.
        CSAdapterLog(@"grant cache stale, re-granting: %@", canonical);
        CSAdapterForgetGrantLocked(canonical);
    }

    // Route 1: worse_query (needs the App Group entitlement).
    if (worse_query_available()) {
        int64_t handle = worse_query_grant_ex(canonical.UTF8String, 0);
        // -12 means another caller holds the Caches swap lock; the header
        // contract is short backoff and retry, never repair or reset.
        for (int retry = 0; handle == -12 && retry < 2; retry++) {
            [NSThread sleepForTimeInterval:0.15 * (retry + 1)];
            handle = worse_query_grant_ex(canonical.UTF8String, 0);
        }
        if (handle >= 0 && CSAdapterPathReachable(canonical)) {
            CSAdapterRememberWorseGrant(canonical);
            CSAdapterLog(@"grant ok (worse_query): %@", canonical);
            [lock unlock];
            return YES;
        }
        CSAdapterLog(@"grant worse_query failed (%lld): %@", (long long)handle, canonical);
    }

    // Route 2: hotd0g. Skip while the XPC connection is interrupted
    // (4097); hammering it only extends the outage. The next refresh
    // after the connection recovers retries.
    if (hd_xpc_interrupted() || hd_xpc_cooldown_active()) {
        if (hd_xpc_interrupted()) hd_note_xpc_interrupted();
        CSAdapterLog(@"grant skipped, hotd0g XPC interrupted/cooldown: %@", canonical);
        [lock unlock];
        return NO;
    }

    typedef NSDictionary *(*CSHotdogRoute)(NSString *);
    CSHotdogRoute routes[] = { hd_local_carrier_grant, hd_photos_grant, hd_fid_grant, hd_grant };
    const char *routeNames[] = { "local-swap", "photos", "fid", "bookmark" };
    for (NSUInteger i = 0; i < sizeof(routes) / sizeof(routes[0]); i++) {
        // Re-check the shared cooldown before every route: an interruption
        // on route N must not let routes N+1.. keep hammering siriactionsd.
        if (hd_xpc_interrupted() || hd_xpc_cooldown_active()) {
            if (hd_xpc_interrupted()) hd_note_xpc_interrupted();
            CSAdapterLog(@"grant aborted before hotd0g %s, XPC interrupted/cooldown: %@",
                         routeNames[i], canonical);
            break;
        }
        NSDictionary *result = routes[i](canonical);
        BOOL ok = [result[@"ok"] boolValue];
        int64_t handle = [result[@"handle"] longLongValue];
        if (!ok || handle < 0) {
            CSAdapterLog(@"grant hotd0g %s failed: %@", routeNames[i], canonical);
            NSString *errorText = [NSString stringWithFormat:@"%@ %@",
                result[@"error"] ?: @"", result[@"detail"] ?: @""].lowercaseString;
            if ([result[@"xpcInterrupted"] boolValue] || hd_xpc_interrupted()
                || [errorText containsString:@"4097"]
                || [errorText containsString:@"interrupted"]) {
                if (handle >= 0) hd_release_extension_handle(handle);
                hd_note_xpc_interrupted();
                CSAdapterLog(@"grant aborted after hotd0g %s, XPC interrupted: %@",
                             routeNames[i], canonical);
                break;
            }
            continue;
        }
        if (!CSAdapterPathReachable(canonical)) {
            // Grant claimed success but the sandbox still hides the path:
            // release the handle and try the next route instead of
            // caching a useless extension.
            hd_release_extension_handle(handle);
            CSAdapterLog(@"grant hotd0g %s unverified, released: %@", routeNames[i], canonical);
            continue;
        }
        CSAdapterStoreHotdogHandle(canonical, handle);
        CSAdapterLog(@"grant ok (hotd0g %s): %@", routeNames[i], canonical);
        [lock unlock];
        return YES;
    }

    CSAdapterLog(@"grant failed on all routes: %@", canonical);
    [lock unlock];
    return NO;
}

#pragma mark - stat / list / identity

BOOL wq_stat(NSString *path, struct stat *st)
{
    if (!path.length || !st) { errno = EINVAL; return NO; }
    NSString *canonical = WQCanonicalVarPath(path);
    if (lstat(canonical.fileSystemRepresentation, st) == 0) return YES;
    int error = errno;
    if (error != EACCES && error != EPERM) { errno = error; return NO; }

    NSString *parent = canonical.stringByDeletingLastPathComponent;
    if (parent.length) wq_grant(parent);
    if (lstat(canonical.fileSystemRepresentation, st) == 0) return YES;
    error = errno;
    if (error != EACCES && error != EPERM) { errno = error; return NO; }

    wq_grant(canonical);
    if (lstat(canonical.fileSystemRepresentation, st) == 0) return YES;
    error = errno;
    errno = error;
    return NO;
}

NSArray<NSString *> *wq_list(NSString *directory, NSString **errorText)
{
    NSString *canonical = WQCanonicalVarPath(directory ?: @"");
    for (int attempt = 0; attempt < 2; attempt++) {
        DIR *dir = opendir(canonical.fileSystemRepresentation);
        if (dir) {
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            struct dirent *entry;
            errno = 0;
            while ((entry = readdir(dir)) != NULL) {
                if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) continue;
                NSString *name = [NSString stringWithUTF8String:entry->d_name];
                if (name) [names addObject:name];
            }
            int readError = errno;
            closedir(dir);
            if (readError != 0) {
                // A partial listing would make the engine miss backups;
                // fail loudly instead.
                if (errorText) *errorText = [NSString stringWithUTF8String:strerror(readError)];
                errno = readError;
                return nil;
            }
            return names.copy;
        }
        int error = errno;
        if (attempt == 0 && (error == EACCES || error == EPERM) && wq_grant(canonical)) {
            continue;
        }
        if (errorText) *errorText = [NSString stringWithUTF8String:strerror(error)];
        errno = error;
        return nil;
    }
    if (errorText) *errorText = @"无法列出目录";
    return nil;
}

NSDictionary<NSString *, NSNumber *> *wq_identity_for_stat(const struct stat *st)
{
    if (!st) return @{};
    return @{
        @"device": @((long long)st->st_dev),
        @"inode": @((long long)st->st_ino),
        @"type": @((long long)(st->st_mode & S_IFMT)),
    };
}

NSDictionary<NSString *, NSNumber *> *wq_item_identity(NSString *path)
{
    struct stat st;
    if (!wq_stat(path, &st)) return nil;
    return wq_identity_for_stat(&st);
}

#pragma mark - Identity-checked mutations

static NSString *CSAdapterErrorText(int error)
{
    const char *text = strerror(error);
    return text ? [NSString stringWithUTF8String:text] : @"Unknown error";
}

static BOOL CSAdapterIdentityMatches(NSDictionary<NSString *, NSNumber *> *expected,
                                     const struct stat *st)
{
    if (!expected) return YES; // upstream semantics: nil identity passes
    return [wq_identity_for_stat(st) isEqualToDictionary:expected];
}

/// Opens the parent directory of `path`. On success returns the fd and
/// fills `leafOut` with the final component. On failure returns -1 with
/// errno set.
static int CSAdapterOpenParent(NSString *path, NSString **leafOut)
{
    NSString *parent = path.stringByDeletingLastPathComponent;
    NSString *leaf = path.lastPathComponent;
    if (!parent.length || !leaf.length ||
        [leaf isEqualToString:@"."] || [leaf isEqualToString:@".."]) {
        errno = EINVAL;
        return -1;
    }
    int fd = open(parent.fileSystemRepresentation, O_RDONLY | O_DIRECTORY);
    if (fd < 0) return -1;
    if (leafOut) *leafOut = leaf;
    return fd;
}

/// Runs `attempt` (returns 0 on success or an errno value). When the
/// sandbox refuses with EACCES/EPERM, grants the parent directory once
/// and runs the whole attempt again, so identity and destination checks
/// are repeated against fresh state before any mutation.
static BOOL CSAdapterRunWithGrantRetry(NSString *path,
                                       int (^attempt)(void),
                                       NSString **errorText)
{
    int error = attempt();
    if (error == EACCES || error == EPERM) {
        NSString *parent = WQCanonicalVarPath(path).stringByDeletingLastPathComponent;
        if (parent.length && wq_grant(parent)) {
            error = attempt();
            if (error == EACCES || error == EPERM) {
                // Grant claimed success but the sandbox still refuses:
                // the cached grant is stale. Forget it, re-grant, retry
                // the whole attempt (identity checks included) once.
                NSLock *lock = CSAdapterGrantLock();
                [lock lock];
                CSAdapterForgetGrantLocked(parent);
                [lock unlock];
                if (wq_grant(parent)) {
                    error = attempt();
                }
            }
        }
    }
    if (error != 0) {
        if (errorText) *errorText = CSAdapterErrorText(error);
        errno = error;
        return NO;
    }
    return YES;
}

BOOL wq_rename_expecting(NSString *path,
                         NSString *newName,
                         NSDictionary<NSString *, NSNumber *> *expectedIdentity,
                         NSString **errorText)
{
    NSString *canonical = WQCanonicalVarPath(path ?: @"");
    if (!canonical.length || !newName.length ||
        [newName containsString:@"/"] ||
        [newName rangeOfString:@"\0"].location != NSNotFound ||
        [newName isEqualToString:@"."] || [newName isEqualToString:@".."]) {
        if (errorText) *errorText = CSAdapterErrorText(EINVAL);
        errno = EINVAL;
        return NO;
    }

    return CSAdapterRunWithGrantRetry(canonical, ^int(void) {
        NSString *leaf = nil;
        int parentFD = CSAdapterOpenParent(canonical, &leaf);
        if (parentFD < 0) return errno;

        struct stat st;
        if (fstatat(parentFD, leaf.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0) {
            int error = errno;
            close(parentFD);
            return error;
        }
        if (!CSAdapterIdentityMatches(expectedIdentity, &st)) {
            close(parentFD);
            return ESTALE;
        }
        // Never replace an existing destination: the engine's backup /
        // rollback flow depends on rename failing instead of clobbering
        // a link someone else just created.
        struct stat destinationStat;
        if (fstatat(parentFD, newName.fileSystemRepresentation, &destinationStat,
                    AT_SYMLINK_NOFOLLOW) == 0) {
            close(parentFD);
            return EEXIST;
        }
        if (errno != ENOENT) {
            int error = errno;
            close(parentFD);
            return error;
        }
        // RENAME_EXCL closes the check-then-rename race above: even if
        // the destination appeared after the fstatat, this fails with
        // EEXIST instead of replacing it.
        if (renameatx_np(parentFD, leaf.fileSystemRepresentation,
                         parentFD, newName.fileSystemRepresentation,
                         RENAME_EXCL) != 0) {
            int error = errno;
            close(parentFD);
            return error;
        }
        // Read back: the destination must now be the item we checked.
        struct stat afterStat;
        BOOL verified = fstatat(parentFD, newName.fileSystemRepresentation, &afterStat,
                                AT_SYMLINK_NOFOLLOW) == 0 &&
                        CSAdapterIdentityMatches(expectedIdentity, &afterStat) &&
                        afterStat.st_ino == st.st_ino && afterStat.st_dev == st.st_dev;
        close(parentFD);
        if (!verified) {
            CSAdapterLog(@"rename read-back mismatch: %@ -> %@", canonical, newName);
            return EIO;
        }
        CSAdapterLog(@"rename ok: %@ -> %@", canonical, newName);
        return 0;
    }, errorText);
}

BOOL wq_chmod_expecting(NSString *path,
                        mode_t mode,
                        NSDictionary<NSString *, NSNumber *> *expectedIdentity,
                        NSString **errorText)
{
    NSString *canonical = WQCanonicalVarPath(path ?: @"");
    if (!canonical.length || (mode & ~(mode_t)0777) != 0) {
        if (errorText) *errorText = CSAdapterErrorText(EINVAL);
        errno = EINVAL;
        return NO;
    }

    return CSAdapterRunWithGrantRetry(canonical, ^int(void) {
        NSString *leaf = nil;
        int parentFD = CSAdapterOpenParent(canonical, &leaf);
        if (parentFD < 0) return errno;

        struct stat st;
        if (fstatat(parentFD, leaf.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0) {
            int error = errno;
            close(parentFD);
            return error;
        }
        if (!CSAdapterIdentityMatches(expectedIdentity, &st)) {
            close(parentFD);
            return ESTALE;
        }
        if (!S_ISDIR(st.st_mode) && !S_ISREG(st.st_mode)) {
            // Refuse symlinks and special files: chmod would follow the
            // link or touch a device, neither of which the engine wants.
            close(parentFD);
            return EINVAL;
        }
        mode_t wanted = (mode_t)((st.st_mode & 07000) | mode);

        // Prefer fchmod on an fd opened with O_NOFOLLOW so the mode lands
        // on exactly the inode whose identity was checked.
        int flags = O_RDONLY | O_NOFOLLOW | (S_ISDIR(st.st_mode) ? O_DIRECTORY : 0);
        int fd = openat(parentFD, leaf.fileSystemRepresentation, flags);
        int result;
        if (fd >= 0) {
            struct stat fdStat;
            if (fstat(fd, &fdStat) != 0 || fdStat.st_ino != st.st_ino ||
                fdStat.st_dev != st.st_dev) {
                result = ESTALE;
            } else {
                result = fchmod(fd, wanted) == 0 ? 0 : errno;
            }
            close(fd);
        } else {
            result = fchmodat(parentFD, leaf.fileSystemRepresentation, wanted, 0) == 0
                         ? 0 : errno;
        }
        if (result != 0) {
            close(parentFD);
            return result;
        }
        struct stat afterStat;
        BOOL verified = fstatat(parentFD, leaf.fileSystemRepresentation, &afterStat,
                                AT_SYMLINK_NOFOLLOW) == 0 &&
                        (afterStat.st_mode & 0777) == mode &&
                        afterStat.st_ino == st.st_ino && afterStat.st_dev == st.st_dev;
        close(parentFD);
        if (!verified) {
            CSAdapterLog(@"chmod read-back mismatch: %@ -> %04o", canonical, (unsigned)mode);
            return EIO;
        }
        CSAdapterLog(@"chmod ok: %@ -> %04o", canonical, (unsigned)mode);
        return 0;
    }, errorText);
}

BOOL wq_delete_expecting(NSString *path,
                         NSDictionary<NSString *, NSNumber *> *expectedIdentity,
                         NSString **errorText)
{
    NSString *canonical = WQCanonicalVarPath(path ?: @"");
    if (!canonical.length) {
        if (errorText) *errorText = CSAdapterErrorText(EINVAL);
        errno = EINVAL;
        return NO;
    }

    return CSAdapterRunWithGrantRetry(canonical, ^int(void) {
        NSString *leaf = nil;
        int parentFD = CSAdapterOpenParent(canonical, &leaf);
        if (parentFD < 0) return errno;

        struct stat st;
        if (fstatat(parentFD, leaf.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0) {
            int error = errno;
            close(parentFD);
            return error;
        }
        if (!CSAdapterIdentityMatches(expectedIdentity, &st)) {
            close(parentFD);
            return ESTALE;
        }
        int flags = S_ISDIR(st.st_mode) ? AT_REMOVEDIR : 0;
        if (unlinkat(parentFD, leaf.fileSystemRepresentation, flags) != 0) {
            int error = errno;
            close(parentFD);
            return error;
        }
        struct stat afterStat;
        BOOL gone = fstatat(parentFD, leaf.fileSystemRepresentation, &afterStat,
                            AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT;
        close(parentFD);
        if (!gone) {
            CSAdapterLog(@"delete read-back still present: %@", canonical);
            return EIO;
        }
        CSAdapterLog(@"delete ok: %@", canonical);
        return 0;
    }, errorText);
}

#pragma mark - App Group / worse_query state

NSString *wq_app_group(void)
{
    return worse_query_app_group();
}

BOOL wq_worse_query_available(void)
{
    return worse_query_available();
}

#pragma mark - hotd0g state

NSString *wq_hotdog_status(void)
{
    if (hd_xpc_interrupted() || hd_xpc_cooldown_active()) {
        return @"hotd0g 连接中断（4097），等待恢复后自动重试";
    }
    if (hd_connection_state() == 1) {
        return @"hotd0g 已连接（3106 通道，local-swap 无需中转文件夹）";
    }
    return @"hotd0g 尚未连接，刷新时自动尝试（local-swap 无需中转文件夹）";
}

WQHotdogCarrierState wq_hotdog_carrier_state(void)
{
    // 3106's local-swap route uses a private marker inside the app's own
    // Documents; no user-picked carrier folder is required.
    return WQHotdogCarrierStateReady;
}

BOOL wq_hotdog_set_carrier_url(NSURL *url)
{
    if (!url.isFileURL) return NO;
    // The picked folder is not stored or modified in this integration;
    // picking one is purely a manual "retry access now" trigger.
    CSAdapterLog(@"manual access retry requested via folder picker");
    wq_hotdog_reset();
    return YES;
}

void wq_hotdog_reset(void)
{
    NSLock *lock = CSAdapterGrantLock();
    [lock lock];
    CSAdapterDropHotdogHandles();
    [lock unlock];
    hd_clear_xpc_cooldown();
    hd_reset_connection();
    CSAdapterLog(@"hotd0g connection reset, adapter handles dropped");
}
