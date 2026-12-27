import Foundation

enum ExploitRetryPolicy {
    /// A manual tap is an explicit retry: the old guard refused every tap
    /// after `.failed`, which made the orange banner's "tap to run" prompt
    /// permanently inert. Running and already-succeeded states stay blocked.
    static func canStart(isRunning: Bool, isSuccess: Bool) -> Bool {
        !isRunning && !isSuccess
    }
}

enum ExploitSupportPolicy {
    static let verifiedIOS26BadQueryRange = "26.0–26.6.1"
    static let verifiedIOS26WorseQueryRange = "26.7–26.7.3"

    /// Every 27.0–27.2 build is accepted unconditionally, so the range must
    /// stop at the minor version — writing "27.2.1" here would claim a patch
    /// boundary that `supportsWorseQuery` does not enforce.
    static let verifiedIOS27Range = "27.0–27.2"

    /// 27.3 is the only 27.x line that is build-gated, so it gets its own
    /// label. Rendering it inside `verifiedIOS27Range` would hide the fact
    /// that the boundary is a build number, not a version number.
    static let verifiedIOS27BuildGatedRange = "27.3 beta 1"

    /// bad_query still works on the builds it was verified for; it is kept as
    /// the primary backend there because it also reaches System Data.
    static func supportsBadQuery(major: Int, minor: Int, patch: Int) -> Bool {
        guard major == 26, minor >= 0, patch >= 0 else { return false }
        return minor < 6 || (minor == 6 && patch <= 1)
    }

    /// Builds where worse_query was verified working on 27.3.
    ///
    /// The upstream 3105 line gated every 27.x build through a table like this.
    /// 3106 replaced it with a bare `minor <= 3`, which let 27.3 beta 2 and
    /// later through even though Apple patched worse_query there — WQ Files
    /// reports the patch landing in 27.3 beta 2 (24C5049d) and recommends
    /// staying on beta 1 (24C5037i). A version range alone cannot express
    /// "this specific build was verified"; an unlisted build must be refused,
    /// otherwise the UI shows "activated" while every grant fails.
    static let verifiedIOS27Builds: [String] = [
        "24C5037i"   // iOS 27.3 beta 1 — operator-verified on hardware
    ]

    /// iOS 27.3 builds where the `hotd0g` sandbox backend is the verified
    /// path. worse_query was patched in 27.3 beta 2 (24C5049d); 24C69 is the
    /// 27.3 RC release build (ipsw.me, 2026-12-14). hotd0g covers iOS
    /// 15.0–27.3 RC, but same as worse_query an unlisted build is refused —
    /// only builds that were verified are allowed to claim support.
    static let verifiedIOS27HotD0gRange = "27.3 RC"
    static let verifiedIOS27HotD0gBuilds: [String] = [
        "24C69"   // iOS 27.3 RC — hotd0g backend (issue #3)
    ]

    /// One-line label for the build-gated 27.3 row: beta 1 goes through
    /// worse_query, RC through hotd0g. Shared by Settings and Onboarding so
    /// the two hand-written copies cannot drift.
    static var ios27BuildGatedDisplayValue: String {
        "\(verifiedIOS27BuildGatedRange) · \(verifiedIOS27Builds.joined(separator: ", ")) / \(verifiedIOS27HotD0gRange) · \(verifiedIOS27HotD0gBuilds.joined(separator: ", "))"
    }

    /// hotd0g covers iOS 15.0–27.3 RC. In 3106 `supportsHotD0g` selects
    /// 27.3.0 `24C` builds (excluding worse_query's verified 24C5037i) after
    /// build syntax validation; hotd0g's own runtime open/write probe decides
    /// real usability and fails closed. Empty builds always return false.
    static func supportsHotD0g(major: Int, minor: Int, patch: Int, build: String = "") -> Bool {
        guard major == 27, minor == 3, patch == 0 else { return false }
        // Beta 1 (24C5037i) stays on its verified worse_query route.
        guard !verifiedIOS27Builds.contains(build) else { return false }
        return isValidHotD0g27BuildString(build)
    }

    /// Validates `24C` build syntax (24C + digits + optional letters, e.g.
    /// 24C69, 24C5049d) before delegating to hotd0g's runtime open/write probe.
    /// hotd0g performs no kernel corruption, so a runtime probe failure is a
    /// safe refusal rather than a reason to pre-reject every 24C build.
    static func isValidHotD0g27BuildString(_ build: String) -> Bool {
        guard build.hasPrefix("24C"), build.count >= 4, build.count <= 12 else {
            return false
        }
        let suffix = build.dropFirst(3)
        guard let first = suffix.first, first.isASCII, first.isNumber else { return false }
        return suffix.allSatisfy { $0.isASCII && ($0.isNumber || ($0.isLetter && $0.isLowercase)) }
    }

    /// Runtime fallback candidates (e.g. when worse_query refuses a path on
    /// 26.0–27.2.1). Deliberately separate from `supportsHotD0g` so UI badges
    /// and `verifiedIOS27HotD0gBuilds` keep their "verified support" meaning.
    static func allowsHotD0gFallback(
        major: Int,
        minor: Int,
        patch: Int,
        build: String = ""
    ) -> Bool {
        if supportsHotD0g(major: major, minor: minor, patch: patch, build: build) {
            return true
        }
        guard minor >= 0, patch >= 0 else { return false }
        if major == 26 {
            return (minor == 6 && patch >= 2 && build == "23G90") ||
                (minor == 7 && patch <= 3)
        }
        if major == 27, minor <= 2 {
            return true
        }
        return false
    }

    /// worse_query targets iOS 26.7.0–26.7.3 and 27.0–27.2 (plus verified 26.6.2).
    /// 27.3 is gated by `verifiedIOS27Builds` because the technique was
    /// patched mid-cycle.
    ///
    /// Returns true for 27.3 test builds at or after beta 2 (`24C` train with
    /// numeric suffix >= 5049), where upstream reports worse_query patched.
    static func isWorseQueryPatchedBuild(_ build: String) -> Bool {
        guard build.hasPrefix("24C") else { return false }
        let digits = build.dropFirst(3).prefix(while: { $0.isASCII && $0.isNumber })
        guard let number = Int(digits) else { return false }
        return number >= 5049
    }

    /// `build` defaults to an empty string on purpose: an empty build is not
    /// in the 27.3 whitelist, so any call site that forgets to pass one fails
    /// closed on 27.3 instead of silently approving an unverified build.
    static func supportsWorseQuery(major: Int, minor: Int, patch: Int, build: String = "") -> Bool {
        guard minor >= 0, patch >= 0 else { return false }
        if major == 26 {
            if minor == 7 {
                // 26.7.3 has upstream device confirmation (WQFiles #91, 23H131).
                // 26.7.4+ remains unverified until evidence lands.
                return patch <= 3
            }
            // 26.6.2 (23G90) has medium-confidence upstream evidence; exact
            // build match plus the runtime grant probe keeps it fail-safe.
            if minor == 6, patch == 2 {
                return build == "23G90"
            }
            return false
        }
        if major == 27 {
            if minor <= 2 {
                // A 24C >=5049 build belongs to patched 27.3, never 27.0–27.2.
                return !isWorseQueryPatchedBuild(build)
            }
            if minor == 3 {
                // 27.3.0 only: beta 1 is a 27.3.0 build. Without the patch
                // check, a hypothetical 27.3.1 that reused a whitelisted
                // build string would slip through. Build numbers are unique
                // in practice, but the boundary should not depend on that.
                return patch == 0 &&
                    verifiedIOS27Builds.contains(build) &&
                    !isWorseQueryPatchedBuild(build)
            }
        }
        return false
    }

    static func isSupported(
        major: Int,
        minor: Int,
        patch: Int,
        build: String
    ) -> Bool {
        if supportsBadQuery(major: major, minor: minor, patch: patch) { return true }
        if supportsWorseQuery(major: major, minor: minor, patch: patch, build: build) { return true }
        if supportsHotD0g(major: major, minor: minor, patch: patch, build: build) { return true }
        return false
    }
}

/// Why a device is unsupported, as a localization key plus its arguments.
///
/// Pure on purpose: onboarding and `AppState.detectSupport()` both need this
/// explanation, and two hand-written copies would drift the moment one of the
/// version boundaries changes. Returns `nil` when the device *is* supported.
enum RejectionReason {
    struct Reason: Equatable {
        let key: String
        let arguments: [String]
    }

    static func make(
        major: Int,
        minor: Int,
        patch: Int,
        build: String,
        osVersion: String
    ) -> Reason? {
        let supported = ExploitSupportPolicy.isSupported(
            major: major, minor: minor, patch: patch, build: build
        )
        if supported { return nil }

        // 27.3 is build-gated: worse_query was patched mid-cycle (beta 1 is
        // the only worse_query build) and hotd0g covers the RC build, so the
        // user needs to know which builds are allowed.
        if major == 27 && minor == 3 {
            let builds = ExploitSupportPolicy.verifiedIOS27Builds
                + ExploitSupportPolicy.verifiedIOS27HotD0gBuilds
            return Reason(key: "status.unsupported_ios27_build",
                          arguments: [builds.joined(separator: ", ")])
        }

        return Reason(key: "status.unsupported_reason", arguments: [osVersion])
    }
}