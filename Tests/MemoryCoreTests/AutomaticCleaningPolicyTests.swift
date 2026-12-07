import XCTest
@testable import MemoryCore

final class AutomaticCleaningPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private func sample(available: UInt64, free: UInt64? = nil, pressure: MemoryPressure = .warning) -> MemorySnapshot {
        let free = free ?? available
        return MemorySnapshot(total: 100, free: free, speculative: 0, fileBacked: available - free,
            purgeable: 0, compressed: 0, swap: nil, pressure: pressure)
    }
    func testDefaultStartsAtAvailableThresholdWithWarningPressure() {
        let policy = CleaningPolicy(availableThreshold: 0.30)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 30), now: now,
            conditionSince: now.addingTimeInterval(-30), lastAttempt: nil, busy: false), .ready)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 31), now: now,
            conditionSince: now.addingTimeInterval(-30), lastAttempt: nil, busy: false), .aboveThreshold)
    }
    func testLegacyThresholdOnlyCannotBypassPressureOrUnknownPressure() {
        let policy = CleaningPolicy(availableThreshold: 0.30, trigger: .availableOnly)
        XCTAssertFalse(policy.qualifies(sample(available: 20, pressure: .normal)))
        XCTAssertFalse(policy.qualifies(sample(available: 20), pressureKnown: false))
        XCTAssertEqual(policy.trigger, .pressureAndAvailable)
    }
    func testCounterIsAvailableMemoryNotImmediatelyFreePages() {
        let policy = CleaningPolicy(availableThreshold: 0.30)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 60, free: 5), now: now,
            conditionSince: now.addingTimeInterval(-60), lastAttempt: nil, busy: false), .aboveThreshold)
    }
    func testLowConditionMustStayPresentForFullStabilityPeriod() {
        let policy = CleaningPolicy(availableThreshold: 0.30)
        let since = now.addingTimeInterval(-29)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 20), now: now, conditionSince: since,
            lastAttempt: nil, busy: false), .verifying(until: now.addingTimeInterval(1)))
        XCTAssertFalse(policy.shouldClean(snapshot: sample(available: 20), now: now, conditionSince: nil,
            lastAttempt: nil, busy: false))
    }
    func testOptionalPressureGateHasAnExplicitWaitReason() {
        let policy = CleaningPolicy(availableThreshold: 0.30, trigger: .pressureAndAvailable)
        let since = now.addingTimeInterval(-60)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 20, pressure: .normal), now: now, conditionSince: since,
            lastAttempt: nil, busy: false), .waitingForPressure)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 20), now: now, conditionSince: since,
            lastAttempt: nil, busy: false, pressureKnown: false), .pressureUnknown)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 20, pressure: .warning), now: now,
            conditionSince: since, lastAttempt: nil, busy: false), .ready)
    }
    func testCooldownAfterManualOrAutomaticAttemptUsesLongerInterval() {
        let policy = CleaningPolicy(availableThreshold: 0.30, interval: 900, cooldown: 600)
        let attempt = now.addingTimeInterval(-600)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 20), now: now,
            conditionSince: now.addingTimeInterval(-60), lastAttempt: attempt, busy: false),
            .cooldown(until: attempt.addingTimeInterval(900)))
    }
    func testStartupAndBusyAreVisibleAndPreventEarlyOrOverlappingCleans() {
        let policy = CleaningPolicy(availableThreshold: 0.30)
        let since = now.addingTimeInterval(-60), start = now.addingTimeInterval(-10)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 20), now: now, conditionSince: since,
            lastAttempt: nil, busy: false, sessionStart: start), .startup(until: start.addingTimeInterval(30)))
        XCTAssertEqual(policy.decision(snapshot: sample(available: 20), now: now, conditionSince: since,
            lastAttempt: nil, busy: true), .busy)
        XCTAssertEqual(policy.decision(snapshot: sample(available: 20), now: now, conditionSince: since,
            lastAttempt: nil, busy: false, enabled: false), .disabled)
    }
}
