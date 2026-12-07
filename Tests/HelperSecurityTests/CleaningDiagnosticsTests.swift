import XCTest
import Combine
import MemoryCore
@testable import RAMShear

final class CleaningDiagnosticsTests: XCTestCase {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ramshear-diagnostics-\(UUID().uuidString)", isDirectory: true)
    }
    private func report(completed: Bool = true) -> CleaningDiagnostic {
        let snapshot = MemorySnapshot(total: 8_589_934_592, free: 1_073_741_824, speculative: 0,
            fileBacked: 2_147_483_648, purgeable: 0, compressed: 0, swap: nil, pressure: .normal)
        return CleaningDiagnostic(schemaVersion: 1, id: UUID(), started: Date(), updated: Date(),
            version: "test", osVersion: "test OS", architecture: "test", mode: "Extreme",
            phase: completed ? "finished" : "reclaiming", automatic: false, systemCachePurge: false,
            helperAvailable: false, trigger: "freeOnly", thresholdPercent: 15, intervalMinutes: 1,
            cooldownMinutes: 10, stopReason: completed ? "completed" : nil,
            completedPasses: completed ? 2 : nil, peakTemporaryBytes: completed ? 16_777_216 : nil,
            allocationSeconds: completed ? 1 : nil, progressFraction: completed ? 1 : 0.5,
            plannedPassBytes: 16_777_216, completed: completed, summary: "Test summary",
            details: "Test details", events: [.init(date: Date(), stage: "reclaiming")],
            samples: [.init(snapshot, pressureKnown: false)])
    }
    func testPartialReportSurvivesRelaunchWithUnknownStatisticsAndPrivatePermissions() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CleaningDiagnostics(directory: directory)
        let written = expectation(description: "Report saved")
        store.save(report(completed: false)) { error in XCTAssertNil(error); written.fulfill() }
        wait(for: [written], timeout: 3)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let saved = try decoder.decode(CleaningDiagnostic.self,
            from: Data(contentsOf: directory.appendingPathComponent("latest-clean.json")))
        XCTAssertFalse(saved.completed)
        XCTAssertEqual(saved.phase, "reclaiming")
        XCTAssertNil(saved.samples.first?.pressure)
        XCTAssertNil(saved.samples.first?.swap)
        let relaunched = CleaningDiagnostics(directory: directory)
        XCTAssertTrue(relaunched.latestText?.contains("in progress; no final result yet") == true)
        XCTAssertTrue(relaunched.latestText?.contains("pressure=unknown") == true)
        let permissions = try FileManager.default.attributesOfItem(atPath: store.latestTextURL.path)
        XCTAssertEqual((permissions[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let directoryPermissions = try FileManager.default.attributesOfItem(atPath: directory.path)
        XCTAssertEqual((directoryPermissions[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }
    func testArchiveRetentionKeepsLatestAndDoesNotRemoveUnrelatedFiles() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: directory.appendingPathComponent("notes.txt"))
        let store = CleaningDiagnostics(directory: directory, retention: 2)
        for _ in 0..<3 { store.save(report()) }
        let latest = report()
        let written = expectation(description: "Last report saved")
        store.save(latest) { error in XCTAssertNil(error); written.fulfill() }
        wait(for: [written], timeout: 3)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(names.filter { $0.hasPrefix("clean-") }.count, 2)
        XCTAssertTrue(names.contains("clean-\(latest.id.uuidString).json"))
        XCTAssertTrue(names.contains("notes.txt"))
        XCTAssertEqual(try String(contentsOf: store.latestTextURL), latest.text)
    }
    func testWriteFailureIsVisible() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not a directory".utf8).write(to: directory)
        let store = CleaningDiagnostics(directory: directory)
        let attempted = expectation(description: "Save attempted")
        store.save(report()) { error in XCTAssertNotNil(error); attempted.fulfill() }
        wait(for: [attempted], timeout: 3)
        XCTAssertNotNil(store.writeError)
        XCTAssertNil(store.latestText)
    }
    func testControllerSavesAutomaticResultAndGuardReason() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "com.ramshear.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CleaningDiagnostics(directory: directory)
        let monitor = MemoryMonitor(startSampling: false)
        monitor.receive(MemorySnapshot(total: 100, free: 5, speculative: 0, fileBacked: 0,
            purgeable: 0, compressed: 0, swap: nil, pressure: .warning), pressureKnown: true)
        let controller = CleaningController(preferences: Preferences(defaults: defaults),
            monitor: monitor, manualOperation: { $0(.success(())) },
            adaptiveOperation: { _, _, progress, completion in
                progress(ReclaimProgress(pass: 1, passes: 3, heldBytes: 16_777_216, plannedBytes: 33_554_432))
                completion(.success(ReclaimReport(stop: .compressionGrowth, passesCompleted: 0,
                    peakTemporaryBytes: 16_777_216, elapsed: 0.5)))
            }, diagnostics: store)
        let saved = expectation(description: "Result saved automatically")
        let subscription = store.$latestText.compactMap { $0 }.filter { $0.contains("State: finished") }
            .prefix(1).sink { _ in saved.fulfill() }
        controller.clean(automatic: true, mode: .extreme)
        wait(for: [saved], timeout: 5)
        withExtendedLifetime(subscription) {}
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let result = try decoder.decode(CleaningDiagnostic.self,
            from: Data(contentsOf: directory.appendingPathComponent("latest-clean.json")))
        XCTAssertTrue(result.completed)
        XCTAssertTrue(result.automatic)
        XCTAssertEqual(result.stopReason, "compressionGrowth")
        XCTAssertEqual(result.completedPasses, 0)
        XCTAssertEqual(result.peakTemporaryBytes, 16_777_216)
        XCTAssertEqual(result.heldTemporaryBytes, 0)
        XCTAssertGreaterThanOrEqual(result.samples.count, 3)
        XCTAssertTrue(result.events.contains { $0.stage == "reclaiming" })
        XCTAssertTrue(result.events.contains { $0.stage == "measuring" })
        XCTAssertTrue(result.details.contains("Free RAM:"))
    }
    func testAutomationStatusIsSavedWithoutReplacingTheLastCleaningReport() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CleaningDiagnostics(directory: directory)
        let previous = report()
        store.save(previous)
        let saved = expectation(description: "Automatic wait reason saved")
        store.saveAutomation(AutomationDiagnostic(date: Date(), state: "cooldown", status: "Auto Clean cooldown",
            enabled: true, mode: "extreme", trigger: "availableOnly", thresholdPercent: 30,
            intervalMinutes: 10, cooldownMinutes: 10, available: 20, total: 100, pressure: "Normal",
            nextAction: Date().addingTimeInterval(600), lastAttempt: Date())) { error in
                XCTAssertNil(error); saved.fulfill()
            }
        wait(for: [saved], timeout: 3)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let status = try decoder.decode(AutomationDiagnostic.self,
            from: Data(contentsOf: directory.appendingPathComponent("latest-automation.json")))
        XCTAssertEqual(status.state, "cooldown")
        XCTAssertEqual(status.thresholdPercent, 30)
        XCTAssertEqual(status.mode, "extreme")
        XCTAssertNotNil(status.nextAction)
        XCTAssertEqual(try String(contentsOf: store.latestTextURL), previous.text)
        XCTAssertTrue(try String(contentsOf: directory.appendingPathComponent("latest-automation.txt")).contains("cooldown"))
    }
    func testControllerAutomaticallySavesFailedAttempt() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "com.ramshear.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CleaningDiagnostics(directory: directory)
        let controller = CleaningController(preferences: Preferences(defaults: defaults),
            monitor: MemoryMonitor(),
            manualOperation: { $0(.failure(UtilityError(message: "Native cleaning failed (test)"))) }, diagnostics: store)
        let saved = expectation(description: "Failure saved automatically")
        let subscription = store.$latestText.compactMap { $0 }.filter { $0.contains("State: failed") }
            .prefix(1).sink { _ in saved.fulfill() }
        controller.clean(mode: .extreme)
        wait(for: [saved], timeout: 3)
        withExtendedLifetime(subscription) {}
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let failure = try decoder.decode(CleaningDiagnostic.self,
            from: Data(contentsOf: directory.appendingPathComponent("latest-clean.json")))
        XCTAssertTrue(failure.completed)
        XCTAssertEqual(failure.mode, "Extreme")
        XCTAssertEqual(failure.summary, "Native cleaning failed (test)")
        XCTAssertTrue(failure.events.contains { $0.stage == "failed" })
        XCTAssertEqual(failure.samples.count, 1)
    }
}
