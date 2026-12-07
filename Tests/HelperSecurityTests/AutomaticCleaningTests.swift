import XCTest
import MemoryCore
@testable import RAMShear

final class AutomaticCleaningTests: XCTestCase {
    private final class Clock { var date = Date() }
    private func sample(_ date: Date, available: UInt64, pressure: MemoryPressure = .warning) -> MemorySnapshot {
        MemorySnapshot(date: date, total: 100, free: available, speculative: 0, fileBacked: 0,
            purgeable: 0, compressed: 0, swap: nil, pressure: pressure)
    }
    private func settings() -> (String, UserDefaults) {
        let name = "com.ramshear.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.set(true, forKey: "automatic"); defaults.set(30.0, forKey: "threshold")
        defaults.set("extreme", forKey: "cleaningMode")
        defaults.set("pressureAndFree", forKey: "cleaningTrigger")
        defaults.set(10.0, forKey: "interval"); defaults.set(10.0, forKey: "cooldown")
        return (name, defaults)
    }
    func testUpgradeRepairsOldDefaultWithoutChangingThresholdModeOrCooldown() {
        let (name, defaults) = settings()
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = Preferences(defaults: defaults)
        XCTAssertTrue(preferences.automatic)
        XCTAssertEqual(preferences.cleaningTrigger, .pressureAndAvailable)
        XCTAssertEqual(preferences.thresholdPercent, 30)
        XCTAssertEqual(preferences.cleaningMode, .extreme)
        XCTAssertEqual(preferences.intervalMinutes, 10)
        XCTAssertEqual(preferences.cooldownMinutes, 10)
        preferences.cleaningTrigger = .pressureAndAvailable
        XCTAssertEqual(Preferences(defaults: defaults).cleaningTrigger, .pressureAndAvailable)
    }
    func testHighPressureSamplesTriggerConfiguredExtremeWithoutPopover() {
        let (name, defaults) = settings()
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = Preferences(defaults: defaults), monitor = MemoryMonitor(startSampling: false)
        let clock = Clock(), start = clock.date
        var nativeCalls = 0, modes: [CleaningMode] = []
        let controller = CleaningController(preferences: preferences, monitor: monitor,
            manualOperation: { nativeCalls += 1; $0(.success(())) },
            adaptiveOperation: { mode, _, _, _ in modes.append(mode) }, clock: { clock.date })
        // Inject complete monitor deliveries. No popover or UI application exists.
        for seconds in stride(from: 0, through: 27, by: 3) {
            clock.date = start.addingTimeInterval(Double(seconds))
            monitor.receive(sample(clock.date, available: 25), pressureKnown: true)
        }
        XCTAssertEqual(nativeCalls, 0)
        clock.date = start.addingTimeInterval(30)
        monitor.receive(sample(clock.date, available: 25), pressureKnown: true)
        XCTAssertEqual(nativeCalls, 1)
        XCTAssertEqual(modes, [.extreme])
        XCTAssertTrue(controller.busy)
        monitor.receive(sample(clock.date, available: 10), pressureKnown: true)
        XCTAssertEqual(nativeCalls, 1)
        XCTAssertEqual(controller.automaticDecision, .busy)
    }
    func testNormalAndUnknownPressureNeverStartAutomaticCleaning() {
        let (name, defaults) = settings()
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), start = clock.date
        let monitor = MemoryMonitor(startSampling: false)
        var calls = 0
        let controller = CleaningController(preferences: Preferences(defaults: defaults), monitor: monitor,
            manualOperation: { _ in calls += 1 }, clock: { clock.date })
        for seconds in stride(from: 0, through: 60, by: 5) {
            clock.date = start.addingTimeInterval(Double(seconds))
            monitor.receive(sample(clock.date, available: 10, pressure: .normal), pressureKnown: true)
        }
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(controller.automaticDecision, .waitingForPressure)
        for seconds in stride(from: 65, through: 100, by: 5) {
            clock.date = start.addingTimeInterval(Double(seconds))
            monitor.receive(sample(clock.date, available: 10), pressureKnown: false)
        }
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(controller.automaticDecision, .pressureUnknown)
        for seconds in stride(from: 105, through: 135, by: 5) {
            clock.date = start.addingTimeInterval(Double(seconds))
            monitor.receive(sample(clock.date, available: 10), pressureKnown: true)
        }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(controller.busy)
    }
    func testBriefDipRecoveryAndSamplingGapResetTheCountdown() {
        let (name, defaults) = settings()
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), start = clock.date
        let monitor = MemoryMonitor(startSampling: false)
        let controller = CleaningController(preferences: Preferences(defaults: defaults), monitor: monitor,
            manualOperation: { _ in XCTFail("A short dip must not clean") }, clock: { clock.date })
        monitor.receive(sample(clock.date, available: 25), pressureKnown: true)
        clock.date = start.addingTimeInterval(12)
        monitor.receive(sample(clock.date, available: 40), pressureKnown: true)
        XCTAssertEqual(controller.automaticDecision, .aboveThreshold)
        clock.date = start.addingTimeInterval(15)
        monitor.receive(sample(clock.date, available: 25), pressureKnown: true)
        clock.date = start.addingTimeInterval(35) // long monitor gap, not 35s of confirmed low RAM
        monitor.receive(sample(clock.date, available: 25), pressureKnown: true)
        XCTAssertEqual(controller.automaticDecision, .verifying(until: clock.date.addingTimeInterval(30)))
    }
    func testAutomaticFailurePausesWithVisibleReasonInsteadOfSilentlyRetrying() {
        let (name, defaults) = settings()
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = Preferences(defaults: defaults), monitor = MemoryMonitor(startSampling: false)
        let clock = Clock(), start = clock.date
        var calls = 0
        let controller = CleaningController(preferences: preferences, monitor: monitor,
            manualOperation: { completion in
                calls += 1; completion(.failure(UtilityError(message: "test cleaning failure")))
            }, clock: { clock.date })
        for seconds in stride(from: 0, through: 33, by: 3) {
            clock.date = start.addingTimeInterval(Double(seconds))
            monitor.receive(sample(clock.date, available: 20), pressureKnown: true)
        }
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(preferences.automatic)
        XCTAssertEqual(controller.automaticDecision, .disabled)
        XCTAssertTrue(controller.automaticStatus(at: clock.date).contains("test cleaning failure"))
    }
    func testDirectAutomaticEntryCannotBypassPressureGate() {
        let (name, defaults) = settings()
        defer { defaults.removePersistentDomain(forName: name) }
        let monitor = MemoryMonitor(startSampling: false)
        monitor.receive(sample(Date(), available: 10, pressure: .normal), pressureKnown: true)
        let controller = CleaningController(preferences: Preferences(defaults: defaults), monitor: monitor,
            manualOperation: { _ in XCTFail("Normal pressure cannot clean automatically") })
        controller.clean(automatic: true)
        XCTAssertFalse(controller.busy)
        XCTAssertNil(controller.lastAttempt)
    }
    func testStaleSampleCannotStartAutomaticCleaning() {
        let (name, defaults) = settings()
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), monitor = MemoryMonitor(startSampling: false)
        let controller = CleaningController(preferences: Preferences(defaults: defaults), monitor: monitor,
            manualOperation: { _ in XCTFail("Stale data must not clean") }, clock: { clock.date })
        monitor.receive(sample(clock.date.addingTimeInterval(-20), available: 20), pressureKnown: true)
        XCTAssertEqual(controller.automaticDecision, .unavailable)
    }
}
