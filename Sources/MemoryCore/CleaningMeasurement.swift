import Foundation

public struct CleaningMeasurement {
    public let before: MemorySnapshot
    public let after: MemorySnapshot
    public let peakFree: UInt64
    public let peakAvailable: UInt64
    public var availableIncrease: UInt64 { after.available > before.available ? after.available - before.available : 0 }
    public var peakAvailableIncrease: UInt64 { peakAvailable > before.available ? peakAvailable - before.available : 0 }
    public var freeIncrease: UInt64 { after.free > before.free ? after.free - before.free : 0 }
    public var peakIncrease: UInt64 { peakFree > before.free ? peakFree - before.free : 0 }
    public var cacheDecrease: UInt64 { before.cached > after.cached ? before.cached - after.cached : 0 }
    public var discardableDecrease: UInt64 { before.purgeable > after.purgeable ? before.purgeable - after.purgeable : 0 }

    public init(before: MemorySnapshot, after: MemorySnapshot, samples: [MemorySnapshot] = []) {
        self.before = before; self.after = after
        peakAvailable = max(before.available, max(after.available, samples.map(\.available).max() ?? 0))
        peakFree = max(before.free, max(after.free, samples.map(\.free).max() ?? 0))
    }
    public var summary: String {
        if availableIncrease > 0 { return "\(MemoryFormat.bytes(availableIncrease)) more available RAM" }
        if peakAvailableIncrease > 0 {
            return "Peak +\(MemoryFormat.bytes(peakAvailableIncrease)) available RAM; no net increase now"
        }
        if freeIncrease > 0 {
            return "Free RAM +\(MemoryFormat.bytes(freeIncrease)); no net increase in available RAM"
        }
        if peakIncrease > 0 {
            return "Peak +\(MemoryFormat.bytes(peakIncrease)) free RAM; no net increase in available RAM"
        }
        return "No measurable increase in available RAM"
    }
}
