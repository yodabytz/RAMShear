import XCTest
@testable import MemoryCore

final class AdaptiveReclaimerTests: XCTestCase {
    private let mb: UInt64 = 1_048_576
    private final class Buffers: ReclaimBufferStore {
        var held: UInt64 = 0
        var allocations = 0
        var reject = false
        var onAllocate: (() -> Void)?
        func allocateAndTouch(bytes: UInt64) -> Bool {
            if reject { return false }
            held += bytes; allocations += 1; onAllocate?(); return true
        }
        func releaseAll() { held = 0 }
    }
    private func reading(known: Bool = true, pressure: MemoryPressure = .normal, compressed: UInt64 = 0,
                         swapouts: UInt64 = 0, free: UInt64 = 1024, cache: UInt64 = 1024, total: UInt64 = 8192, swap: UInt64? = nil, pageBytes: UInt64 = 4096) -> ReclaimReading {
        ReclaimReading(memory: MemorySnapshot(total: total * mb, free: free * mb, speculative: 0,
            fileBacked: cache * mb, purgeable: 0, compressed: compressed * mb, swap: swap,
            pressure: pressure, swapouts: swapouts, pageBytes: pageBytes), pressureKnown: known)
    }
    func testStopsForEachSafetySignalAndReleasesEveryAllocation() throws {
        let signals: [(ReclaimReading, ReclaimStop)] = [
            (reading(known: false), .pressureUnknown), (reading(pressure: .warning), .elevatedPressure),
            (reading(compressed: 33), .compressionGrowth), (reading(swapouts: 1), .swapActivity),
            (reading(free: 1, cache: 0), .availableReserve)
        ]
        for (signal, reason) in signals {
            let buffers = Buffers()
            let report = try AdaptiveReclaimer.run(configuration: ReclaimConfiguration(extreme: false),
                cancellation: ReclaimCancellation(), read: { buffers.allocations == 0 ? self.reading() : signal }, buffers: buffers)
            XCTAssertEqual(report.stop, reason)
            XCTAssertEqual(buffers.allocations, 1)
            XCTAssertEqual(buffers.held, 0)
        }
    }
    func testUnknownInitialPressureNeverAllocates() throws {
        let buffers = Buffers()
        let report = try AdaptiveReclaimer.run(configuration: ReclaimConfiguration(extreme: true),
            cancellation: ReclaimCancellation(), read: { self.reading(known: false) }, buffers: buffers)
        XCTAssertEqual(report.stop, .pressureUnknown); XCTAssertEqual(buffers.allocations, 0)
    }
    func testCancellationReleasesMemory() throws {
        let buffers = Buffers(), token = ReclaimCancellation()
        buffers.onAllocate = { token.cancel() }
        let report = try AdaptiveReclaimer.run(configuration: ReclaimConfiguration(extreme: true), cancellation: token,
            read: { self.reading() }, buffers: buffers)
        XCTAssertEqual(report.stop, .cancelled); XCTAssertEqual(buffers.held, 0)
    }
    func testTimeLimitAndAllocationFailure() throws {
        for failure in [false, true] {
            let buffers = Buffers(); buffers.reject = failure
            var configuration = ReclaimConfiguration(extreme: true)
            configuration.timeLimit = failure ? 20 : 0
            let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
                read: { self.reading() }, buffers: buffers)
            XCTAssertEqual(report.stop, failure ? .allocationFailed : .timeLimit)
            XCTAssertEqual(buffers.held, 0)
        }
    }
    func testExtremeCompletesTwoPassesAndProgressTracksBytes() throws {
        let buffers = Buffers()
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.maximumBytes = 32 * mb
        configuration.passes = 2; configuration.requireMemoryProgress = false; configuration.settlingSeconds = 0
        var progress: [ReclaimProgress] = []
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { self.reading() }, buffers: buffers, progress: { progress.append($0) })
        XCTAssertEqual(report.stop, .completed); XCTAssertEqual(report.passesCompleted, 2)
        XCTAssertEqual(buffers.allocations, 4); XCTAssertEqual(buffers.held, 0)
        XCTAssertEqual(progress.last?.fraction, 1)
        XCTAssertEqual(report.peakTemporaryBytes, 32 * mb)
    }
    func testReadErrorAlsoReleasesMemory() {
        let buffers = Buffers()
        XCTAssertThrowsError(try AdaptiveReclaimer.run(configuration: ReclaimConfiguration(extreme: true),
            cancellation: ReclaimCancellation(), read: {
                if buffers.allocations > 0 { throw NSError(domain: "test", code: 1) }
                return self.reading()
            }, buffers: buffers))
        XCTAssertEqual(buffers.held, 0)
    }
    func testLastChunkStillChecksSafetyBeforeReportingCompletion() throws {
        let buffers = Buffers()
        var configuration = ReclaimConfiguration(extreme: false)
        configuration.maximumBytes = 16 * mb
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { buffers.allocations == 0 ? self.reading() : self.reading(pressure: .critical) }, buffers: buffers)
        XCTAssertEqual(report.stop, .elevatedPressure)
        XCTAssertEqual(report.passesCompleted, 0)
        XCTAssertEqual(buffers.held, 0)
    }
    func testModeBudgetsHaveDistinctLimitsAndPreserveReserve() {
        let sample = reading().memory
        let normal = ReclaimConfiguration(extreme: false)
        let extreme = ReclaimConfiguration(extreme: true)
        XCTAssertEqual(normal.budget(for: sample), sample.free)
        XCTAssertGreaterThan(extreme.budget(for: sample), normal.budget(for: sample))
        XCTAssertLessThanOrEqual(extreme.budget(for: sample), sample.available - extreme.reserve(total: sample.total))
        XCTAssertLessThanOrEqual(extreme.budget(for: sample), extreme.maximumBytes)
        XCTAssertEqual(extreme.budget(for: reading(free: 1, cache: 0).memory), 0)
    }
    func testExtremeReleasesAtSoftCompressionLimitAndContinues() throws {
        let buffers = Buffers()
        var compression: UInt64 = 0
        var cache: UInt64 = 4096
        var releases = 0
        buffers.onAllocate = { compression += 600; cache -= 32 }
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.settlingSeconds = 0
        let report = try AdaptiveReclaimer.run(configuration: configuration,
            cancellation: ReclaimCancellation(),
            read: { self.reading(compressed: compression, cache: cache, total: 24576) }, buffers: buffers,
            afterRelease: { XCTAssertEqual(buffers.held, 0); releases += 1 })
        XCTAssertEqual(report.stop, .completed)
        XCTAssertEqual(report.passesCompleted, 3)
        XCTAssertEqual(report.passesAttempted, 3)
        XCTAssertEqual(report.earlyReleases, 3)
        XCTAssertEqual(releases, 3)
        XCTAssertEqual(buffers.allocations, 3)
        XCTAssertEqual(buffers.held, 0)
        XCTAssertEqual(report.compressionLimitBytes, 2048 * mb)
    }
    func testOverallCompressionLimitStillAppliesAcrossExtremePasses() throws {
        let buffers = Buffers()
        var compression: UInt64 = 0
        var cache: UInt64 = 4096
        buffers.onAllocate = { compression += 800; cache -= 32 }
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.settlingSeconds = 0
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { self.reading(compressed: compression, cache: cache, total: 24576) }, buffers: buffers)
        XCTAssertEqual(report.stop, .compressionGrowth)
        XCTAssertEqual(report.passesCompleted, 2)
        XCTAssertEqual(report.passesAttempted, 3)
        XCTAssertEqual(buffers.allocations, 3)
        XCTAssertEqual(buffers.held, 0)
    }
    func testRecoveryRechecksPressureBeforeAnotherPass() throws {
        let buffers = Buffers()
        var warning = false
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.maximumBytes = 16 * mb
        configuration.settlingSeconds = 0
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { self.reading(pressure: warning ? .warning : .normal) }, buffers: buffers,
            afterRelease: { XCTAssertEqual(buffers.held, 0); warning = true })
        XCTAssertEqual(report.stop, .elevatedPressure)
        XCTAssertEqual(buffers.allocations, 1)
        XCTAssertEqual(buffers.held, 0)
    }
    func testRecoveryRechecksSwapAndCancellation() throws {
        for cancel in [false, true] {
            let buffers = Buffers(), token = ReclaimCancellation()
            var swapouts: UInt64 = 0
            var configuration = ReclaimConfiguration(extreme: true)
            configuration.maximumBytes = 16 * mb
            configuration.settlingSeconds = 0
            configuration.swapAllowance = 0
            let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: token,
                read: { self.reading(swapouts: swapouts) }, buffers: buffers,
                afterRelease: { if cancel { token.cancel() } else { swapouts = 1 } })
            XCTAssertEqual(report.stop, cancel ? .cancelled : .swapActivity)
            XCTAssertEqual(buffers.allocations, 1)
            XCTAssertEqual(buffers.held, 0)
        }
    }
    func testNoCacheProgressAvoidsRepeatingUnproductivePasses() throws {
        let buffers = Buffers()
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.maximumBytes = 16 * mb
        configuration.settlingSeconds = 0
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { self.reading() }, buffers: buffers)
        XCTAssertEqual(report.stop, .noCacheProgress)
        XCTAssertEqual(report.passesCompleted, 1)
        XCTAssertEqual(buffers.allocations, 1)
    }
    func testSettlingDoesNotHoldMemoryAndHonorsTimeLimit() throws {
        let buffers = Buffers()
        var time: TimeInterval = 0
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.maximumBytes = 16 * mb
        configuration.timeLimit = 0.1
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { self.reading() }, buffers: buffers, clock: { time },
            settle: { duration in XCTAssertEqual(buffers.held, 0); time += duration })
        XCTAssertEqual(report.stop, .timeLimit)
        XCTAssertEqual(buffers.allocations, 1)
        XCTAssertEqual(buffers.held, 0)
    }
    func testSmallMacsRetainLowerCompressionBudget() {
        let extreme = ReclaimConfiguration(extreme: true)
        XCTAssertEqual(extreme.compressionLimit(total: 4096 * mb), 4096 * mb / 12)
        XCTAssertEqual(extreme.compressionLimit(total: 8192 * mb), 8192 * mb / 12)
        XCTAssertEqual(extreme.compressionLimit(total: 24576 * mb), 2048 * mb)
        XCTAssertEqual(ReclaimConfiguration(extreme: false).compressionLimit(total: 24576 * mb), 32 * mb)
    }
    func testPagingBudgetUsesActualPageSizeAndStopsAboveLimit() throws {
        for pageBytes in [UInt64(4096), UInt64(16384)] {
            for excess in [UInt64(0), UInt64(1)] {
                let buffers = Buffers()
                var configuration = ReclaimConfiguration(extreme: true)
                configuration.passes = 1; configuration.maximumBytes = 16 * mb
                configuration.settlingSeconds = 0; configuration.allocationPacing = 0
                let limit = configuration.swapLimit(total: 24576 * mb)
                let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
                    read: { self.reading(swapouts: buffers.allocations > 0 ? limit / pageBytes + excess : 0,
                        total: 24576, pageBytes: pageBytes) }, buffers: buffers)
                XCTAssertEqual(report.stop, excess == 0 ? .completed : .swapActivity)
                XCTAssertEqual(report.swapLimitBytes, 256 * mb)
                XCTAssertEqual(buffers.held, 0)
            }
        }
    }
    func testSwapUsageLimitAppliesEvenWithoutNewSwapoutCounter() throws {
        let buffers = Buffers()
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.maximumBytes = 16 * mb; configuration.settlingSeconds = 0
        let limit = configuration.swapLimit(total: 24576 * mb)
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { self.reading(total: 24576, swap: buffers.allocations > 0 ? limit + 1 : 0) }, buffers: buffers)
        XCTAssertEqual(report.stop, .swapActivity)
        XCTAssertEqual(buffers.held, 0)
    }
    func testAvailableMemoryGainAllowsFurtherPassesWithoutCacheDecrease() throws {
        let buffers = Buffers()
        var free: UInt64 = 1024
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.maximumBytes = 16 * mb; configuration.settlingSeconds = 0
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { self.reading(free: free) }, buffers: buffers, afterRelease: { free += 64 })
        XCTAssertEqual(report.stop, .completed)
        XCTAssertEqual(report.passesCompleted, 3)
        XCTAssertEqual(buffers.held, 0)
    }
    func testNormalHasZeroPagingAllowanceAndExtremeScalesWithRAM() {
        XCTAssertEqual(ReclaimConfiguration(extreme: false).swapLimit(total: 24576 * mb), 0)
        let extreme = ReclaimConfiguration(extreme: true)
        XCTAssertEqual(extreme.swapLimit(total: 4096 * mb), 4096 * mb / 96)
        XCTAssertEqual(extreme.swapLimit(total: 24576 * mb), 256 * mb)
        XCTAssertLessThanOrEqual(extreme.passCompressionLimit(total: 4096 * mb), extreme.compressionLimit(total: 4096 * mb) / 3)
    }
    func testPagingAllowanceCannotResetBetweenPasses() throws {
        let buffers = Buffers()
        var swapouts: UInt64 = 0
        var free: UInt64 = 1024
        buffers.onAllocate = { swapouts += 100 * self.mb / 4096 }
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.maximumBytes = 16 * mb; configuration.settlingSeconds = 0
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { self.reading(swapouts: swapouts, free: free, total: 24576) }, buffers: buffers,
            afterRelease: { free += 64 })
        XCTAssertEqual(report.stop, .swapActivity)
        XCTAssertEqual(report.passesCompleted, 2)
        XCTAssertEqual(buffers.allocations, 3)
        XCTAssertEqual(buffers.held, 0)
    }
    func testPacingStillHonorsDeadlineAndReleasesBuffers() throws {
        let buffers = Buffers()
        var time: TimeInterval = 0
        var configuration = ReclaimConfiguration(extreme: true)
        configuration.timeLimit = 0.001
        let report = try AdaptiveReclaimer.run(configuration: configuration, cancellation: ReclaimCancellation(),
            read: { self.reading() }, buffers: buffers, clock: { time },
            pace: { time += $0 })
        XCTAssertEqual(report.stop, .timeLimit)
        XCTAssertEqual(buffers.allocations, 1)
        XCTAssertEqual(buffers.held, 0)
    }
    func testSmallRealBufferCanBeWrittenAndReleased() {
        let buffers = SystemReclaimBuffers()
        XCTAssertTrue(buffers.allocateAndTouch(bytes: 16 * mb))
        buffers.releaseAll(); buffers.releaseAll()
    }
}
