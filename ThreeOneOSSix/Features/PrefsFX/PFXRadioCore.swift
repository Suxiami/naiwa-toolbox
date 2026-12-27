import Foundation

/// Pure Foundation key/value mapping for AirDrop (`com.apple.sharingd.plist`) and
/// Apple Watch cross-version pairing (`com.apple.NanoRegistry.plist`).
/// Strings and Int types copied verbatim from Facet `AirDropTool.swift` and
/// `WatchPairingTool.swift`.
enum PFXRadioCore {
    // MARK: - AirDrop

    static let airDropOverrideKey = "OverrideTimeLimitEveryoneMode"
    static let airDropDiscoverableKey = "DiscoverableMode"
    static let airDropEveryoneMode = "Everyone"

    static var airDropOwnedKeys: Set<String> {
        [airDropOverrideKey, airDropDiscoverableKey]
    }

    /// Facet AirDropTool: `unlimited` = `(dict[overrideKey] as? NSNumber)?.boolValue == true`.
    static func isAirDropPermanentEveryone(in dict: [String: Any]) -> Bool {
        (dict[airDropOverrideKey] as? NSNumber)?.boolValue == true
    }

    static func isAirDropEveryoneModeSelected(in dict: [String: Any]) -> Bool {
        (dict[airDropDiscoverableKey] as? String) == airDropEveryoneMode
    }

    /// Builds AirDrop patch:
    /// - ON: `OverrideTimeLimitEveryoneMode = true` (Bool), optionally
    ///   `DiscoverableMode = "Everyone"` (String).
    /// - OFF: removes both owned keys so the system default (time-limited
    ///   Everyone / contacts-only discoverability) returns. The baseline
    ///   must NOT be written back here: callers pass the current disk dict,
    ///   so restoring baseline values would re-write `true`/`"Everyone"`
    ///   and make permanent-Everyone impossible to switch off. Restoring
    ///   pre-existing original values is the snapshot-restore path's job.
    static func airDropChanges(
        unlimitedEveryone: Bool,
        setEveryoneNow: Bool,
        baseline: [String: Any]
    ) -> [String: Any?] {
        _ = baseline
        var changes: [String: Any?] = [:]
        if unlimitedEveryone {
            changes.updateValue(true, forKey: airDropOverrideKey)
            changes.updateValue(
                setEveryoneNow ? airDropEveryoneMode : nil,
                forKey: airDropDiscoverableKey
            )
        } else {
            changes.updateValue(nil, forKey: airDropOverrideKey)
            changes.updateValue(nil, forKey: airDropDiscoverableKey)
        }
        return changes
    }

    // MARK: - Watch pairing

    static let watchMaxVerKey = "maxPairingCompatibilityVersion"
    static let watchMinVerKey = "minPairingCompatibilityVersion"
    static let watchMinChipVerKey = "minPairingCompatibilityVersionWithChipID"
    static let watchMinQuickSwitchKey = "minQuickSwitchCompatibilityVersion"
    static let watchEolChipIDsKey = "IOS_PAIRING_EOL_MIN_PAIRING_COMPATIBILITY_VERSION_CHIPIDS"

    static let defaultWatchTargetMaxVersion = 37
    static let stockWatchMaxVersion = 27

    static var watchOwnedKeys: Set<String> {
        [
            watchMaxVerKey,
            watchMinVerKey,
            watchMinChipVerKey,
            watchMinQuickSwitchKey,
            watchEolChipIDsKey
        ]
    }

    /// 5 exact keys & types from Facet `WatchPairingModel.applyUnlock()`:
    /// - `maxPairingCompatibilityVersion`: Int (`targetMaxVersion`, must exceed 27)
    /// - `minPairingCompatibilityVersion`: Int `1` (or removed if legacy lowering disabled)
    /// - `minPairingCompatibilityVersionWithChipID`: Int `1` (or removed)
    /// - `minQuickSwitchCompatibilityVersion`: Int `1` (or removed)
    /// - `IOS_PAIRING_EOL_MIN_PAIRING_COMPATIBILITY_VERSION_CHIPIDS`: String `""` (or removed)
    static func watchUnlockChanges(
        targetMaxVersion: Int = defaultWatchTargetMaxVersion,
        allowLegacyWatches: Bool = true
    ) -> [String: Any?] {
        let clampedMax = min(99, max(28, targetMaxVersion))
        var changes: [String: Any?] = [:]
        changes.updateValue(Int(clampedMax), forKey: watchMaxVerKey)
        if allowLegacyWatches {
            changes.updateValue(Int(1), forKey: watchMinVerKey)
            changes.updateValue(Int(1), forKey: watchMinChipVerKey)
            changes.updateValue(Int(1), forKey: watchMinQuickSwitchKey)
            changes.updateValue("", forKey: watchEolChipIDsKey)
        } else {
            for key in [watchMinVerKey, watchMinChipVerKey, watchMinQuickSwitchKey, watchEolChipIDsKey] {
                changes.updateValue(nil, forKey: key)
            }
        }
        return changes
    }

    static func watchLockedChanges() -> [String: Any?] {
        var changes: [String: Any?] = [:]
        for key in watchOwnedKeys.sorted() { changes.updateValue(nil, forKey: key) }
        return changes
    }

    static func currentWatchMaxVersion(in dict: [String: Any]) -> Int? {
        (dict[watchMaxVerKey] as? NSNumber)?.intValue
    }

    static func currentWatchMinVersion(in dict: [String: Any]) -> Int? {
        (dict[watchMinVerKey] as? NSNumber)?.intValue
    }
}
