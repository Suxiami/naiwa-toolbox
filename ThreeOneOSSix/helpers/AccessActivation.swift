import Foundation

/// Whether sandbox-grant container access is actually active.
///
/// iOS 26/27 access comes from bad_query / worse_query / hotd0g grants, not
/// a kernel exploit. A bare entitlement check would report "activated" even
/// when every grant fails (re-signed package, tightened build), so this
/// exercises the real grant chain through the 30-second TTL cached probe.
enum AccessActivation {
    static func hasSandboxAccess() -> Bool {
        switch SandboxAccess.backend {
        case .badQuery, .worseQuery, .hotd0g:
            return SandboxAccess.probeCached()
        case .unsupported:
            return false
        }
    }
}
