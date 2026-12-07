import XCTest
import Security
import XPC
import HelperProtocol
@testable import RAMShear
@testable import LegacyPrivileges

final class HelperSecurityTests: XCTestCase {
    private func currentRequirement() throws -> SecRequirement {
        var code: SecCode?
        XCTAssertEqual(SecCodeCopySelf([], &code), errSecSuccess)
        var staticCode: SecStaticCode?
        XCTAssertEqual(SecCodeCopyStaticCode(try XCTUnwrap(code), [], &staticCode), errSecSuccess)
        var requirement: SecRequirement?
        XCTAssertEqual(SecCodeCopyDesignatedRequirement(try XCTUnwrap(staticCode), [], &requirement), errSecSuccess)
        return try XCTUnwrap(requirement)
    }
    func testRejectsDictionaryWithoutKernelMessageIdentity() throws {
        let dictionary = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(dictionary, "auditToken", "pretend-to-be-RAMShear")
        XCTAssertFalse(PeerVerification.accepts(dictionary, requirement: try currentRequirement()))
    }
    func testRejectsMalformedRequirement() {
        XCTAssertNil(PeerVerification.compile("this is not a valid signing requirement"))
    }
    func testAuthenticatesActualXPCRequestsAndReplies() throws {
        let requirement = try currentRequirement()
        let wrong = try XCTUnwrap(PeerVerification.compile("identifier \"com.ramshear.untrusted\""))
        let queue = DispatchQueue(label: "com.ramshear.tests.xpc")
        let received = expectation(description: "Authenticated XPC request and reply")
        let listener = xpc_connection_create(nil, queue)
        xpc_connection_set_event_handler(listener) { event in
            guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
            let peer = event
            xpc_connection_set_event_handler(peer) { message in
                if xpc_get_type(message) == XPC_TYPE_ERROR {
                    xpc_connection_set_event_handler(peer) { _ in }
                    xpc_connection_cancel(peer); return
                }
                guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { return }
                XCTAssertTrue(PeerVerification.accepts(message, requirement: requirement))
                XCTAssertFalse(PeerVerification.accepts(message, requirement: wrong))
                if let reply = xpc_dictionary_create_reply(message) {
                    xpc_dictionary_set_bool(reply, "success", true)
                    xpc_connection_send_message(peer, reply)
                }
            }
            xpc_connection_resume(peer)
        }
        xpc_connection_resume(listener)
        let client = xpc_connection_create_from_endpoint(xpc_endpoint_create(listener))
        xpc_connection_set_event_handler(client) { _ in }
        xpc_connection_resume(client)
        defer { xpc_connection_cancel(client); xpc_connection_cancel(listener) }
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(message, "action", "ping")
        xpc_connection_send_message_with_reply(client, message, queue) { reply in
            XCTAssertTrue(PeerVerification.accepts(reply, requirement: requirement))
            XCTAssertFalse(PeerVerification.accepts(reply, requirement: wrong))
            XCTAssertTrue(xpc_dictionary_get_bool(reply, "success"))
            received.fulfill()
        }
        wait(for: [received], timeout: 5)
    }
    func testShellQuotingDoesNotExecuteSourcePaths() throws {
        let value = "/tmp/RAMShear's $(echo injected) `echo injected`\nfile"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf %s " + HelperInstaller.shellQuote(value)]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(String(data: data, encoding: .utf8), value)
    }
    func testPayloadDigestMatchesSHA256() {
        XCTAssertEqual(HelperInstaller.digest(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    func testExactBuildRequirementMatchesRunningCode() throws {
        var code: SecCode?
        XCTAssertEqual(SecCodeCopySelf([], &code), errSecSuccess)
        let running = try XCTUnwrap(code)
        var staticCode: SecStaticCode?
        XCTAssertEqual(SecCodeCopyStaticCode(running, [], &staticCode), errSecSuccess)
        var information: CFDictionary?
        XCTAssertEqual(SecCodeCopySigningInformation(try XCTUnwrap(staticCode), [], &information), errSecSuccess)
        let fields = try XCTUnwrap(information as? [String: Any])
        let url = try XCTUnwrap(fields[kSecCodeInfoMainExecutable as String] as? URL)
        let identifier = try XCTUnwrap(fields[kSecCodeInfoIdentifier as String] as? String)
        let text = try CodeIdentity.exactRequirement(executable: url, identifier: identifier)
        XCTAssertEqual(SecCodeCheckValidity(running, [], try XCTUnwrap(PeerVerification.compile(text))), errSecSuccess)
    }
    func testAppleScriptQuotingPreservesMultilineShellText() throws {
        let text = "printf '%s' \"$TASK_STAGE\\helper\"\n# quoted \"text\" and `literal`"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "return " + PrivilegedScript.appleScriptQuote(text)]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(String(data: data, encoding: .utf8), text + "\n")
    }
    func testInstallerShellParsesWithoutPerformingPrivilegedActions() throws {
        let directory = URL(fileURLWithPath: "/tmp/RAMShear's build $(not-a-command)")
        let payloads = ["helper", "authorization.plist", "launchd.plist"].map { ($0, Data($0.utf8)) }
        let script = HelperInstaller.installationShell(sourceDirectory: directory, payloads: payloads)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-n"]
        let input = Pipe()
        process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(Data(script.utf8))
        input.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(script.components(separatedBy: "/usr/bin/openssl dgst -sha256").count - 1, 3)
        XCTAssertTrue(script.contains("codesign --verify --strict --all-architectures"))
    }
}
