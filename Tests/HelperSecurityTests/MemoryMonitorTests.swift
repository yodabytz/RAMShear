import XCTest
@testable import RAMShear

final class MemoryMonitorTests: XCTestCase {
    func testLaunchTimeMonitoringWorksWithoutPopoverAndCanRestart() {
        let monitor = MemoryMonitor(startSampling: false)
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertEqual(MemoryMonitor.refreshInterval, 5)
        let sampled = expectation(description: "Background launch sample")
        monitor.onSample = { _ in
            monitor.stop()
            sampled.fulfill()
        }
        monitor.start(); monitor.start()
        XCTAssertTrue(monitor.isMonitoring)
        wait(for: [sampled], timeout: 3)
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertNotNil(monitor.snapshot)
        let restarted = expectation(description: "Restart samples again")
        monitor.onSample = { _ in monitor.stop(); restarted.fulfill() }
        monitor.start(); monitor.start()
        wait(for: [restarted], timeout: 3)
        monitor.stop(); monitor.stop()
        XCTAssertFalse(monitor.isMonitoring)
    }
    func testStoppedQueuedSamplesAreNotPublished() {
        let monitor = MemoryMonitor(startSampling: false)
        let unexpected = expectation(description: "No publication after stopping")
        unexpected.isInverted = true
        monitor.onSample = { _ in unexpected.fulfill() }
        monitor.start(); monitor.refresh(); monitor.stop()
        wait(for: [unexpected], timeout: 0.15)
    }
}
