import XCTest
@testable import HelperProtocol

final class SystemPurgeTests: XCTestCase {
    func testFindsInstalledMacOSPurgeWithoutRunningIt() throws {
        let executable = try XCTUnwrap(SystemPurge.executableURL())
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path))
        XCTAssertTrue(SystemPurge.allowedPaths.contains(executable.path))
    }
    func testPrefersRequestedSystemPath() {
        XCTAssertEqual(SystemPurge.executableURL(isExecutable: { _ in true })?.path, "/usr/bin/purge")
    }
    func testSupportsTheOtherAppleSystemPath() {
        XCTAssertEqual(SystemPurge.executableURL(isExecutable: { $0 == "/usr/bin/purge" })?.path, "/usr/bin/purge")
    }
    func testFallsBackToSystemAdministrationPath() {
        XCTAssertEqual(SystemPurge.executableURL(isExecutable: { $0 == "/usr/sbin/purge" })?.path, "/usr/sbin/purge")
    }
    func testRealNonzeroExitIsPreserved() {
        let outcome = PurgeRunner.runProcess(executable: URL(fileURLWithPath: "/usr/bin/false"), timeout: 2)
        XCTAssertEqual(outcome.exitStatus, 1)
        XCTAssertFalse(outcome.succeeded)
        XCTAssertFalse(outcome.timedOut)
    }
    func testRealZeroExitIsPreserved() throws {
        let outcome = PurgeRunner.runProcess(executable: URL(fileURLWithPath: "/usr/bin/true"), timeout: 2)
        XCTAssertEqual(outcome.exitStatus, 0)
        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(try JSONDecoder().decode(PurgeOutcome.self, from: JSONEncoder().encode(outcome)), outcome)
    }
    func testTimeoutCannotBeReportedAsSuccess() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("test-child")
        try Data("#!/bin/sh\nexec /bin/sleep 5\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let outcome = PurgeRunner.runProcess(executable: script, timeout: 0.05)
        XCTAssertTrue(outcome.timedOut)
        XCTAssertFalse(outcome.succeeded)
        XCTAssertNotNil(outcome.exitStatus)
    }
    func testLaunchFailureHasNoInventedExitStatus() {
        let outcome = PurgeRunner.runProcess(executable: URL(fileURLWithPath: "/nonexistent/ramshear-test"), timeout: 2)
        XCTAssertNil(outcome.exitStatus)
        XCTAssertFalse(outcome.succeeded)
    }
    func testMissingUtilityDoesNotFallBackToUserPATH() {
        XCTAssertNil(SystemPurge.executableURL(isExecutable: { _ in false }))
        XCTAssertFalse(SystemPurge.allowedPaths.contains(where: { $0.hasPrefix("/usr/local/") || $0.hasPrefix("/opt/") }))
    }
}
