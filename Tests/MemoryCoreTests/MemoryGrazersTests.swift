import XCTest
import Darwin
@testable import MemoryCore

final class MemoryGrazersTests: XCTestCase {
    private func process(_ pid: Int32, parent: Int32 = 1, path: String, bytes: UInt64, name: String = "process") -> ProcessMemorySample {
        ProcessMemorySample(pid: pid, parentPID: parent, name: name, executablePath: path, footprint: bytes)
    }
    func testRanksAppsWithTheirReadableChildProcesses() {
        let apps = [GrazerApplication(pid: 10, name: "Browser", bundlePath: "/Applications/Browser.app"),
                    GrazerApplication(pid: 20, name: "Editor", bundlePath: "/Applications/Editor.app")]
        let rows = MemoryGrazers.rank(processes: [
            process(10, path: "/Applications/Browser.app/Contents/MacOS/Browser", bytes: 100),
            process(11, parent: 10, path: "/some/renderer", bytes: 200),
            process(12, parent: 11, path: "/some/gpu", bytes: 300),
            process(20, path: "/Applications/Editor.app/Contents/MacOS/Editor", bytes: 400)
        ], applications: apps)
        XCTAssertEqual(rows.map(\.name), ["Browser", "Editor"])
        XCTAssertEqual(rows.first?.footprint, 600)
        XCTAssertEqual(rows.first?.processCount, 3)
        XCTAssertEqual(rows.first?.applicationPID, 10)
    }
    func testAppLaunchedFromTerminalDoesNotBecomeTerminalMemory() {
        let rows = MemoryGrazers.rank(processes: [
            process(10, path: "/Applications/Terminal.app/Contents/MacOS/Terminal", bytes: 100),
            process(20, parent: 10, path: "/Applications/Editor.app/Contents/MacOS/Editor", bytes: 200),
            process(21, parent: 20, path: "/tools/language-server", bytes: 300)
        ], applications: [GrazerApplication(pid: 10, name: "Terminal", bundlePath: "/Applications/Terminal.app"),
                          GrazerApplication(pid: 20, name: "Editor", bundlePath: "/Applications/Editor.app")])
        XCTAssertEqual(rows.first?.name, "Editor")
        XCTAssertEqual(rows.first?.footprint, 500)
        XCTAssertEqual(rows.last?.footprint, 100)
    }
    func testReparentedNestedHelperGroupsByBundlePathWithBoundary() {
        let rows = MemoryGrazers.rank(processes: [
            process(10, path: "/Applications/Browser.app/Contents/MacOS/Browser", bytes: 100),
            process(11, path: "/Applications/Browser.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", bytes: 500),
            process(12, path: "/Applications/Browser.app.copy/Contents/MacOS/Other", bytes: 200)
        ], applications: [GrazerApplication(pid: 10, name: "Browser", bundlePath: "/Applications/Browser.app")])
        XCTAssertEqual(rows.first?.name, "Browser")
        XCTAssertEqual(rows.first?.footprint, 600)
        XCTAssertEqual(rows.count, 2)
    }
    func testUnattributedWebContentIsNotAssignedToSafari() {
        let rows = MemoryGrazers.rank(processes: [
            process(10, path: "/Applications/Safari.app/Contents/MacOS/Safari", bytes: 100),
            process(11, path: "/System/Library/WebKit/com.apple.WebKit.WebContent", bytes: 500)
        ], applications: [GrazerApplication(pid: 10, name: "Safari", bundlePath: "/Applications/Safari.app")])
        XCTAssertEqual(rows.first?.name, "Web Content")
        XCTAssertNil(rows.first?.applicationPID)
        XCTAssertEqual(rows.last?.name, "Safari")
    }
    func testDuplicatePIDsAreNotDoubleCountedAndCyclesAreBounded() {
        let value = process(10, parent: 11, path: "/usr/bin/worker", bytes: 100)
        let rows = MemoryGrazers.rank(processes: [value, value,
            process(11, parent: 10, path: "/usr/bin/worker", bytes: 200),
            process(12, path: "/usr/bin/empty", bytes: 0)], applications: [])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.footprint, 300)
        XCTAssertEqual(rows.first?.processCount, 2)
    }
    func testLimitsAndStableTieOrdering() {
        let data = [process(10, path: "/tools/Zebra", bytes: 100), process(11, path: "/tools/Alpha", bytes: 100),
                    process(12, path: "/tools/Big", bytes: 200), process(13, path: "/tools/Small", bytes: 1)]
        XCTAssertEqual(MemoryGrazers.rank(processes: data, applications: []).map(\.name), ["Big", "Alpha", "Zebra"])
        XCTAssertTrue(MemoryGrazers.rank(processes: data, applications: [], limit: 0).isEmpty)
    }
    func testPIDReusePathMismatchDoesNotUseStaleAppIdentity() {
        let rows = MemoryGrazers.rank(processes: [process(10, path: "/tools/new-process", bytes: 100)],
            applications: [GrazerApplication(pid: 10, name: "Old App", bundlePath: "/Applications/Old.app")])
        XCTAssertEqual(rows.first?.name, "new-process")
        XCTAssertNil(rows.first?.applicationPID)
    }
    func testNativeOwnProcessFootprintNeedsNoPrivileges() throws {
        guard let own = ProcessMemoryReader.read(pid: getpid()) else {
            throw XCTSkip("This environment denies native process statistics, including self.")
        }
        XCTAssertEqual(own.pid, getpid())
        XCTAssertGreaterThan(own.footprint, 0)
        XCTAssertFalse(own.name.isEmpty)
        XCTAssertNil(ProcessMemoryReader.read(pid: getpid(), userID: getuid() == 0 ? 501 : 0))
    }
}
