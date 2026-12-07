import Foundation
import Darwin
import ReclaimBuffer

public final class ReclaimCancellation {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

public struct ReclaimReading {
    public let memory: MemorySnapshot
    public let pressureKnown: Bool
    public init(memory: MemorySnapshot, pressureKnown: Bool) { self.memory = memory; self.pressureKnown = pressureKnown }
}

public enum ReclaimStop: String, Codable {
    case completed, cancelled, pressureUnknown, elevatedPressure, availableReserve
    case compressionGrowth, swapActivity, timeLimit, allocationFailed, insufficientHeadroom, noCacheProgress
    public var explanation: String {
        switch self {
        case .completed: return "Working-memory pass completed"
        case .cancelled: return "Cancelled; temporary memory released"
        case .pressureUnknown: return "Allocation pass stopped: pressure could not be verified"
        case .elevatedPressure: return "Allocation pass stopped: elevated memory pressure"
        case .availableReserve: return "Stopped at the available-memory reserve"
        case .compressionGrowth: return "Stopped at the overall compression limit"
        case .noCacheProgress: return "Finished: no further memory reclamation observed"
        case .swapActivity: return "Stopped at the paging limit"
        case .timeLimit: return "Stopped at the cleaning time limit"
        case .allocationFailed: return "Stopped because a temporary allocation failed"
        case .insufficientHeadroom: return "No safe allocation budget was available"
        }
    }
}

public struct ReclaimProgress {
    public let pass: Int
    public let passes: Int
    public let heldBytes: UInt64
    public let plannedBytes: UInt64
    public let releasing: Bool
    public init(pass: Int, passes: Int, heldBytes: UInt64, plannedBytes: UInt64, releasing: Bool = false) {
        self.pass = pass; self.passes = passes; self.heldBytes = heldBytes
        self.plannedBytes = plannedBytes; self.releasing = releasing
    }
    public var fraction: Double {
        guard passes > 0, plannedBytes > 0 else { return 0 }
        if releasing { return min(1, Double(pass) / Double(passes)) }
        return min(1, (Double(pass - 1) + Double(heldBytes) / Double(plannedBytes)) / Double(passes))
    }
}

public struct ReclaimReport {
    public init(stop: ReclaimStop, passesCompleted: Int, peakTemporaryBytes: UInt64, elapsed: TimeInterval,
                passesAttempted: Int? = nil, earlyReleases: Int = 0, compressionLimitBytes: UInt64? = nil, swapLimitBytes: UInt64 = 0) {
        self.stop = stop; self.passesCompleted = passesCompleted; self.peakTemporaryBytes = peakTemporaryBytes; self.elapsed = elapsed
        self.passesAttempted = passesAttempted ?? passesCompleted
        self.earlyReleases = earlyReleases; self.compressionLimitBytes = compressionLimitBytes; self.swapLimitBytes = swapLimitBytes
    }
    public let stop: ReclaimStop
    public let passesCompleted: Int
    public let peakTemporaryBytes: UInt64
    public let elapsed: TimeInterval
    public let passesAttempted: Int
    public let earlyReleases: Int
    public let compressionLimitBytes: UInt64?
    public let swapLimitBytes: UInt64
}

public struct ReclaimConfiguration {
    public var passes: Int
    public var extraCacheFraction: Double
    public var chunkBytes: UInt64 = 16 * 1_048_576
    public var maximumBytes: UInt64 = 12 * 1_073_741_824
    public var minimumReserve: UInt64 = 512 * 1_048_576
    public var maximumReserve: UInt64 = 2 * 1_073_741_824
    public var compressionAllowance: UInt64 = 32 * 1_048_576
    public var timeLimit: TimeInterval
    /// A soft limit ends a pass and releases memory, rather than abandoning the
    /// whole operation. The cumulative hard limit still applies across passes.
    public var releaseCompressionGrowth: UInt64 = 0
    public var settlingSeconds: TimeInterval = 0
    public var requireMemoryProgress = false
    public var swapAllowance: UInt64 = 0
    public var compressionDivisor: UInt64 = 128
    public var allocationPacing: TimeInterval = 0
    public init(extreme: Bool) {
        passes = extreme ? 3 : 1
        compressionAllowance = extreme ? 2 * 1_073_741_824 : 32 * 1_048_576
        releaseCompressionGrowth = extreme ? 512 * 1_048_576 : 0
        compressionDivisor = extreme ? 12 : 128
        swapAllowance = extreme ? 256 * 1_048_576 : 0
        allocationPacing = extreme ? 0.002 : 0
        settlingSeconds = extreme ? 0.35 : 0
        requireMemoryProgress = extreme
        extraCacheFraction = extreme ? 0.75 : 0
        timeLimit = extreme ? 20 : 10
    }
    public func compressionLimit(total: UInt64) -> UInt64 {
        min(compressionAllowance, max(32 * 1_048_576, total / max(1, compressionDivisor)))
    }
    public func swapLimit(total: UInt64) -> UInt64 { min(swapAllowance, total / 96) }
    public func passCompressionLimit(total: UInt64) -> UInt64 {
        min(releaseCompressionGrowth, max(32 * 1_048_576, compressionLimit(total: total) / 3))
    }
    public func reserve(total: UInt64) -> UInt64 { max(minimumReserve, min(maximumReserve, total / 20)) }
    public func budget(for sample: MemorySnapshot) -> UInt64 {
        let reserve = self.reserve(total: sample.total)
        guard chunkBytes > 0, sample.available > reserve else { return 0 }
        let extra = min(UInt64(Double(sample.cached) * max(0, min(1, extraCacheFraction))), 2 * 1_073_741_824)
        let target = sample.free.addingReportingOverflow(extra)
        let desired = target.overflow ? UInt64.max : target.partialValue
        let cap = min(maximumBytes, UInt64(Double(sample.total) * 0.60))
        let raw = min(desired, min(cap, sample.available - reserve))
        return raw / chunkBytes * chunkBytes
    }
}

// The production buffer has one owner. Every exit path releases all mappings.
public protocol ReclaimBufferStore: AnyObject {
    func allocateAndTouch(bytes: UInt64) -> Bool
    func releaseAll()
}
public final class SystemReclaimBuffers: ReclaimBufferStore {
    private var regions: [(UnsafeMutableRawPointer, Int)] = []
    public init() {}
    public func allocateAndTouch(bytes: UInt64) -> Bool {
        guard bytes > 0, bytes <= UInt64(Int.max) else { return false }
        let size = Int(bytes)
        guard let pointer = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), pointer != MAP_FAILED else { return false }
        regions.append((pointer, size))
        ramshear_touch_buffer(pointer, size, UInt64.random(in: 1...UInt64.max))
        return true
    }
    public func releaseAll() {
        for (pointer, size) in regions { munmap(pointer, size) }
        regions.removeAll(keepingCapacity: false)
    }
    deinit { releaseAll() }
}

public enum AdaptiveReclaimer {
    public static func run(configuration: ReclaimConfiguration, cancellation: ReclaimCancellation,
                           read: () throws -> ReclaimReading,
                           buffers: ReclaimBufferStore = SystemReclaimBuffers(),
                           clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                           settle: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                           pace: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                           afterRelease: () throws -> Void = {},
                           progress: (ReclaimProgress) -> Void = { _ in }) throws -> ReclaimReport {
        let started = clock()
        var peak: UInt64 = 0
        var completed = 0
        var attempted = 0
        var earlyReleases = 0
        var compressionLimit: UInt64?
        var swapLimit: UInt64 = 0
        var lastProgress = -Double.infinity
        defer { buffers.releaseAll() }
        func report(_ stop: ReclaimStop) -> ReclaimReport {
            ReclaimReport(stop: stop, passesCompleted: completed, peakTemporaryBytes: peak,
                elapsed: max(0, clock() - started), passesAttempted: attempted,
                earlyReleases: earlyReleases, compressionLimitBytes: compressionLimit, swapLimitBytes: swapLimit)
        }
        func interrupted() -> ReclaimStop? {
            if cancellation.isCancelled { return .cancelled }
            if clock() - started >= configuration.timeLimit { return .timeLimit }
            return nil
        }
        guard configuration.chunkBytes > 0 else { return report(.insufficientHeadroom) }
        if let stop = interrupted() { return report(stop) }
        let baseline = try read()
        compressionLimit = configuration.compressionLimit(total: baseline.memory.total)
        swapLimit = configuration.swapLimit(total: baseline.memory.total)
        func safetyStop(_ current: ReclaimReading) -> ReclaimStop? {
            guard current.pressureKnown else { return .pressureUnknown }
            guard current.memory.pressure == .normal else { return .elevatedPressure }
            if current.memory.swapouts > baseline.memory.swapouts,
               current.memory.swapouts - baseline.memory.swapouts > swapLimit / current.memory.pageBytes { return .swapActivity }
            if let old = baseline.memory.swap, let now = current.memory.swap, now > old, now - old > swapLimit { return .swapActivity }
            if current.memory.compressed > baseline.memory.compressed,
               current.memory.compressed - baseline.memory.compressed > (compressionLimit ?? 0) {
                return .compressionGrowth
            }
            return nil
        }
        if let stop = safetyStop(baseline) { return report(stop) }
        let passes = max(1, configuration.passes)
        for pass in 1...passes {
            buffers.releaseAll()
            if let stop = interrupted() { return report(stop) }
            let initial = try read()
            if let stop = safetyStop(initial) { return report(stop) }
            let budget = configuration.budget(for: initial.memory)
            guard budget >= configuration.chunkBytes else { return report(.insufficientHeadroom) }
            attempted += 1
            let reserve = configuration.reserve(total: initial.memory.total)
            var held: UInt64 = 0
            var yielded = false
            func shouldRelease(_ current: ReclaimReading) -> Bool {
                configuration.releaseCompressionGrowth > 0 && held > 0 &&
                    current.memory.compressed > initial.memory.compressed &&
                    current.memory.compressed - initial.memory.compressed >= configuration.passCompressionLimit(total: initial.memory.total)
            }
            while held < budget {
                if let stop = interrupted() { return report(stop) }
                let current = try read()
                if let stop = safetyStop(current) { return report(stop) }
                if shouldRelease(current) { yielded = true; break }
                let chunk = min(configuration.chunkBytes, budget - held)
                guard current.memory.available > reserve, current.memory.available - reserve >= chunk else {
                    return report(.availableReserve)
                }
                guard buffers.allocateAndTouch(bytes: chunk) else { return report(.allocationFailed) }
                held += chunk; peak = max(peak, held)
                if let stop = interrupted() { return report(stop) }
                if configuration.allocationPacing > 0 { pace(min(0.05, configuration.allocationPacing)) }
                if clock() - lastProgress >= 0.1 || held == budget {
                    progress(ReclaimProgress(pass: pass, passes: passes, heldBytes: held, plannedBytes: budget))
                    lastProgress = clock()
                }
            }
            if let stop = interrupted() { return report(stop) }
            let last = try read()
            if let stop = safetyStop(last) { return report(stop) }
            yielded = yielded || (held < budget && shouldRelease(last))
            // Release before any settling, native purge, progress callback, or
            // post-pass statistics. Never retain buffers while resting.
            buffers.releaseAll()
            if yielded { earlyReleases += 1 }
            progress(ReclaimProgress(pass: pass, passes: passes, heldBytes: 0, plannedBytes: budget, releasing: true))
            if let stop = interrupted() { return report(stop) }
            try afterRelease()
            // Keep cancellation responsive during the brief recovery period.
            var remaining = max(0, configuration.settlingSeconds)
            while remaining > 0 {
                if let stop = interrupted() { return report(stop) }
                let slice = min(0.05, remaining)
                settle(slice); remaining -= slice
            }
            if let stop = interrupted() { return report(stop) }
            let recovered = try read()
            if let stop = safetyStop(recovered) { return report(stop) }
            completed += 1
            if pass < passes, configuration.requireMemoryProgress {
                let cacheDropped = initial.memory.cached > recovered.memory.cached ? initial.memory.cached - recovered.memory.cached : 0
                let discardableDropped = initial.memory.purgeable > recovered.memory.purgeable ? initial.memory.purgeable - recovered.memory.purgeable : 0
                let availableGain = recovered.memory.available > initial.memory.available ? recovered.memory.available - initial.memory.available : 0
                if max(availableGain, max(cacheDropped, discardableDropped)) < configuration.chunkBytes { return report(.noCacheProgress) }
            }
        }
        return report(.completed)
    }
}
