import XCTest
@testable import MemoryCore

final class CleaningMeasurementTests: XCTestCase {
    private func sample(free: UInt64, cached: UInt64) -> MemorySnapshot {
        MemorySnapshot(total: 100, free: free, speculative: 0, fileBacked: cached,
                       purgeable: 0, compressed: 10, swap: 0, pressure: .normal)
    }
    func testCacheToFreeConversionIsMeasuredEvenWhenAvailabilityIsUnchanged() {
        let before = sample(free: 10, cached: 40)
        let after = sample(free: 40, cached: 10)
        XCTAssertEqual(before.available, after.available)
        let measurement = CleaningMeasurement(before: before, after: after)
        XCTAssertEqual(measurement.freeIncrease, 30)
        XCTAssertEqual(measurement.availableIncrease, 0)
        XCTAssertTrue(measurement.summary.contains("no net increase in available RAM"))
        XCTAssertEqual(measurement.cacheDecrease, 30)
    }
    func testPeakIsSeparateFromNetGainWhenMemoryIsReused() {
        let before = sample(free: 10, cached: 40)
        let peak = sample(free: 30, cached: 20)
        let after = sample(free: 10, cached: 40)
        let measurement = CleaningMeasurement(before: before, after: after, samples: [before, peak, after])
        XCTAssertEqual(measurement.freeIncrease, 0)
        XCTAssertEqual(measurement.peakIncrease, 20)
        XCTAssertTrue(measurement.summary.contains("no net increase"))
    }
    func testSummaryUsesAvailableMemoryGainForReferenceComparison() {
        let measurement = CleaningMeasurement(before: sample(free: 10, cached: 40), after: sample(free: 40, cached: 30))
        XCTAssertEqual(measurement.freeIncrease, 30)
        XCTAssertEqual(measurement.availableIncrease, 20)
        XCTAssertTrue(measurement.summary.contains("more available RAM"))
    }
    func testReferenceComponentsProduceComparableAvailableMemory() {
        let snapshot = MemorySnapshot(total: 24000, free: 11000, speculative: 0,
            fileBacked: 2040, purgeable: 330, compressed: 3340, swap: 0, pressure: .normal,
            anonymous: 4000, wired: 3130)
        XCTAssertEqual(snapshot.appMemory, 3670)
        XCTAssertEqual(snapshot.used, 10140)
        XCTAssertEqual(snapshot.available, 13860)
    }
    func testInconsistentComponentCountersCannotOverflowOrHideFreeRAM() {
        let snapshot = MemorySnapshot(total: 1024, free: 100, speculative: 0,
            fileBacked: 0, purgeable: 0, compressed: UInt64.max, swap: nil, pressure: .normal,
            anonymous: UInt64.max, wired: UInt64.max)
        XCTAssertEqual(snapshot.available, 100)
        XCTAssertEqual(snapshot.used, 924)
        XCTAssertEqual(snapshot.wired, 1024)
    }
    func testIncreasedMemoryDemandIsNotReportedAsReclaimedRAM() {
        let measurement = CleaningMeasurement(before: sample(free: 20, cached: 30), after: sample(free: 10, cached: 30))
        XCTAssertEqual(measurement.freeIncrease, 0)
        XCTAssertEqual(measurement.peakIncrease, 0)
        XCTAssertEqual(measurement.cacheDecrease, 0)
        XCTAssertEqual(measurement.summary, "No measurable increase in available RAM")
    }
}
