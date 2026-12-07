import XCTest
import Combine
import MemoryCore
@testable import RAMShear

final class CleaningFeedbackTests: XCTestCase {
    private let adaptive: CleaningController.AdaptiveOperation = { mode, _, progress, completion in
        completion(.success(ReclaimReport(stop: .completed, passesCompleted: mode == .standard ? 1 : 2,
            peakTemporaryBytes: 0, elapsed: 0)))
    }
    func testManualFailureKeepsTheActualErrorAndReportsIt() {
        let suite = "com.ramshear.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let reason = "Native volatile-memory reclamation failed (test)."
        let controller = CleaningController(preferences: Preferences(defaults: defaults),
            monitor: MemoryMonitor(),
            manualOperation: { completion in completion(.failure(UtilityError(message: reason))) })
        var reported: String?
        controller.onManualFailure = { reported = $0 }
        controller.clean()
        XCTAssertFalse(controller.busy)
        XCTAssertEqual(controller.phase, .failed)
        XCTAssertEqual(controller.result, reason)
        XCTAssertEqual(reported, reason)
        XCTAssertTrue(controller.showCleaningGraph)
        XCTAssertFalse(controller.manualReady)
    }
    func testCompletedCleanUsesThirtySecondCountdown() {
        let suite = "com.ramshear.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = CleaningController(preferences: Preferences(defaults: defaults),
            monitor: MemoryMonitor(),
            manualOperation: { completion in completion(.success(())) }, adaptiveOperation: adaptive)
        let finished = expectation(description: "Post-clean measurement finishes")
        let subscription = controller.$busy.dropFirst().filter { !$0 }.sink { _ in finished.fulfill() }
        controller.clean()
        wait(for: [finished], timeout: 4)
        withExtendedLifetime(subscription) {}
        XCTAssertEqual(controller.phase, .finished)
        XCTAssertNotNil(controller.measurement)
        XCTAssertTrue(controller.resultDetails?.contains("Normal Clean") == true)
        XCTAssertGreaterThanOrEqual(controller.cooldownSeconds(), 29)
        XCTAssertLessThanOrEqual(controller.cooldownSeconds(), 30)
        XCTAssertEqual(controller.cooldownSeconds(at: Date().addingTimeInterval(31)), 0)
        XCTAssertTrue(controller.isManualReady(at: Date().addingTimeInterval(31)))
    }
    func testLegacyPrivilegedPreferenceCannotDisableAutomation() {
        let suite = "com.ramshear.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "includeSystemCachePurge")
        let preferences = Preferences(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "includeSystemCachePurge"))
        let controller = CleaningController(preferences: preferences, monitor: MemoryMonitor())
        XCTAssertTrue(controller.canAutomaticallyClean)
        preferences.cleaningMode = .extreme
        XCTAssertTrue(controller.canAutomaticallyClean)
    }
    func testBothModesAlwaysRunFullNativeEngineDespiteLegacyPrivilegedSetting() {
        for mode in CleaningMode.allCases {
            for automatic in [false, true] {
                let suite = "com.ramshear.tests.\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite)!
                defer { defaults.removePersistentDomain(forName: suite) }
                defaults.set(true, forKey: "includeSystemCachePurge")
                let preferences = Preferences(defaults: defaults)
                // A stale external preference cannot enable an unauthorized helper.
                defaults.set(true, forKey: "includeSystemCachePurge")
                var stages: [String] = []
                let monitor = MemoryMonitor(startSampling: false)
                monitor.receive(MemorySnapshot(total: 100, free: 5, speculative: 0, fileBacked: 0,
                    purgeable: 0, compressed: 0, swap: nil, pressure: .warning), pressureKnown: true)
                let controller = CleaningController(preferences: preferences, monitor: monitor,
                    manualOperation: { completion in stages.append("native"); completion(.success(())) },
                    adaptiveOperation: { selected, token, progress, completion in
                        XCTAssertEqual(selected, mode)
                        stages.append("allocation")
                        self.adaptive(selected, token, progress, completion)
                    })
                controller.clean(automatic: automatic, mode: mode)
                XCTAssertEqual(stages, ["native", "allocation"])
                XCTAssertEqual(controller.activeMode, mode)
                XCTAssertEqual(controller.phase, .measuring)
            }
        }
    }
}
