import Foundation
import Darwin

public struct PurgeOutcome: Codable, Equatable {
    public let executable: String
    // A launch failure has no exit status. Signals are never reported as success.
    public let exitStatus: Int32?
    public let terminatedBySignal: Bool
    public let timedOut: Bool
    public let message: String
    public var succeeded: Bool { exitStatus == 0 && !terminatedBySignal && !timedOut }
    public init(executable: String, exitStatus: Int32?, terminatedBySignal: Bool = false,
                timedOut: Bool = false, message: String) {
        self.executable = executable; self.exitStatus = exitStatus
        self.terminatedBySignal = terminatedBySignal; self.timedOut = timedOut; self.message = message
    }
}

public enum PurgeRunner {
    public static func run() -> PurgeOutcome {
        guard let executable = SystemPurge.executableURL() else {
            return PurgeOutcome(executable: "/usr/bin/purge", exitStatus: nil,
                                message: "Neither Apple system purge path is available on this Mac.")
        }
        return runProcess(executable: executable, timeout: 30)
    }
    // Internal seam for tests; the XPC service never accepts a path or arguments.
    static func runProcess(executable: URL, timeout: TimeInterval) -> PurgeOutcome {
        let process = Process(), ended = DispatchSemaphore(value: 0)
        process.executableURL = executable; process.arguments = []
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
            let timedOut = ended.wait(timeout: .now() + timeout) == .timedOut
            if timedOut {
                if process.isRunning { process.terminate() }
                if ended.wait(timeout: .now() + 2) == .timedOut {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    ended.wait()
                }
            }
            process.waitUntilExit()
            let status = process.terminationStatus, signal = process.terminationReason == .uncaughtSignal
            return PurgeOutcome(executable: executable.path, exitStatus: status,
                terminatedBySignal: signal, timedOut: timedOut,
                message: timedOut ? "System purge exceeded its 30-second time limit."
                    : signal ? "System purge ended with signal \(status)." : "System purge exited with status \(status).")
        } catch {
            return PurgeOutcome(executable: executable.path, exitStatus: nil,
                                message: "Could not start system purge: \(error.localizedDescription)")
        }
    }
}
