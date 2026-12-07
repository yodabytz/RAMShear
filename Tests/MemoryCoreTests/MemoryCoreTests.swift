import XCTest
@testable import MemoryCore

final class MemoryCoreTests: XCTestCase {
    private func sample(pressure: MemoryPressure = .warning, free: UInt64 = 5, cache: UInt64 = 5) -> MemorySnapshot {
        MemorySnapshot(total: 100, free: free, speculative: 3, fileBacked: cache,
                       purgeable: 4, compressed: 20, swap: 7, pressure: pressure)
    }
    func testSpeculativeAndPurgeablePagesAreNotDoubleCounted() {
        let value = sample()
        XCTAssertEqual(value.available, 9)
        XCTAssertEqual(value.free, 5)
        XCTAssertEqual(value.used, 91)
        XCTAssertEqual(value.cached, 5)
        XCTAssertEqual(value.compressed, 20)
        XCTAssertEqual(value.swap, 7)
    }
    func testCountersAreBoundedEvenForInconsistentKernelSample() {
        let value = sample(free: 110, cache: 200)
        XCTAssertEqual(value.available, 100)
        XCTAssertEqual(value.free, 100)
        XCTAssertEqual(value.used, 0)
        XCTAssertLessThanOrEqual(value.cached, value.total)
    }
    func testSpeculativeFileCacheIsNotAddedToFreeTwice() {
        let value = MemorySnapshot(total: 100, free: 10, speculative: 4,
                                   fileBacked: 20, purgeable: 0, compressed: 0,
                                   swap: nil, pressure: .normal)
        XCTAssertEqual(value.available, 26)
        XCTAssertEqual(value.cached, 20)
        XCTAssertNil(value.swap)
    }
    func testPressureOptionRequiresElevatedPressure() {
        let now = Date()
        XCTAssertFalse(CleaningPolicy(trigger: .pressureAndAvailable).shouldClean(snapshot: sample(pressure: .normal), now: now,
                         conditionSince: now.addingTimeInterval(-60), lastAttempt: nil, busy: false))
    }
    func testRequiresSustainedPressureAndLowAvailability() {
        let policy = CleaningPolicy()
        let now = Date()
        XCTAssertFalse(policy.shouldClean(snapshot: sample(), now: now, conditionSince: nil, lastAttempt: nil, busy: false))
        XCTAssertFalse(policy.shouldClean(snapshot: sample(), now: now, conditionSince: now.addingTimeInterval(-29), lastAttempt: nil, busy: false))
        XCTAssertFalse(policy.shouldClean(snapshot: sample(free: 30), now: now, conditionSince: now.addingTimeInterval(-60), lastAttempt: nil, busy: false))
        XCTAssertTrue(policy.shouldClean(snapshot: sample(), now: now, conditionSince: now.addingTimeInterval(-30), lastAttempt: nil, busy: false))
    }
    func testCooldownAndBusyPreventRepeatedCleaning() {
        let policy = CleaningPolicy(interval: 900, cooldown: 600)
        let now = Date(), since = Date().addingTimeInterval(-1000)
        XCTAssertFalse(policy.shouldClean(snapshot: sample(), now: now, conditionSince: since, lastAttempt: now.addingTimeInterval(-700), busy: false))
        XCTAssertTrue(policy.shouldClean(snapshot: sample(), now: now, conditionSince: since, lastAttempt: now.addingTimeInterval(-901), busy: false))
        XCTAssertFalse(policy.shouldClean(snapshot: sample(), now: now, conditionSince: since, lastAttempt: nil, busy: true))
    }
    func testCriticalSettingAndSafetyFloors() {
        let policy = CleaningPolicy(minimumPressure: .critical, availableThreshold: 1, interval: -1, cooldown: -1, trigger: .pressureAndAvailable)
        let now = Date(), since = Date().addingTimeInterval(-60)
        XCTAssertEqual(policy.availableThreshold, 0.5)
        XCTAssertEqual(policy.interval, 30)
        XCTAssertEqual(policy.cooldown, 120)
        XCTAssertFalse(policy.shouldClean(snapshot: sample(), now: now, conditionSince: since, lastAttempt: nil, busy: false))
        XCTAssertTrue(policy.shouldClean(snapshot: sample(pressure: .critical), now: now, conditionSince: since, lastAttempt: nil, busy: false))
    }
    func testNativeMemoryRead() throws {
        let value = try MemoryReader.read(pressure: .normal)
        XCTAssertGreaterThan(value.total, 0)
        XCTAssertGreaterThan(value.active + value.inactive, 0)
        XCTAssertGreaterThan(value.pageBytes, 0)
        XCTAssertEqual(value.cached, value.fileBacked)
        XCTAssertNotNil(value.appMemory)
        XCTAssertNotNil(value.wired)
        XCTAssertEqual(value.used + value.available, value.total)
        XCTAssertLessThanOrEqual(value.compressed, value.total)
        XCTAssertLessThanOrEqual(value.free, value.available)
    }
}
