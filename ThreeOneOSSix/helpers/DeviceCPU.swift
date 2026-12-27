import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Chip-family readout for the launch log line.
enum DeviceCPU {
    /// Read once: the chip cannot change at runtime.
    ///
    /// `hw.cpufamily` is 32-bit. Reading it needs no entitlement and does not
    /// leak anything more specific than the chip family.
    static let cpuFamily: Int32? = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.cpufamily", &value, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        return value
    }()
}
