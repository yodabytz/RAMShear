import Foundation
import Security
import CryptoKit
import HelperProtocol

// A local build has no Apple-issued signing identity. Pin both architecture
// code hashes instead; the root-owned policy survives application relaunches.
enum CodeIdentity {
    static func exactRequirement(executable: URL, identifier: String) throws -> String {
        var hashes = Set<String>()
        for architecture in ["arm64", "x86_64"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            process.arguments = ["-d", "--verbose=4", "--arch", architecture, executable.path]
            let pipe = Pipe()
            process.standardError = pipe; process.standardOutput = FileHandle.nullDevice
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let text = String(data: output, encoding: .utf8) else { continue }
            for line in text.components(separatedBy: .newlines) where line.hasPrefix("CDHash=") {
                let hash = String(line.dropFirst(7))
                if hash.range(of: "^[0-9a-fA-F]{40}$", options: .regularExpression) != nil { hashes.insert(hash.lowercased()) }
            }
        }
        guard !hashes.isEmpty else { throw UtilityError(message: "The app or helper is missing a valid code signature. Rebuild RAMShear.app first.") }
        let alternatives = hashes.sorted().map { "cdhash H\"\($0)\"" }.joined(separator: " or ")
        return "identifier \"\(identifier)\" and (\(alternatives))"
    }
    static func clientRequirement() throws -> String {
        if let team = Bundle.main.object(forInfoDictionaryKey: "RAMShearTeamID") as? String,
           team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil {
            return "anchor apple generic and identifier \"\(HelperIdentity.app)\" and certificate leaf[subject.OU] = \"\(team)\""
        }
        guard let executable = Bundle.main.executableURL else { throw UtilityError(message: "The app executable could not be found.") }
        return try exactRequirement(executable: executable, identifier: HelperIdentity.app)
    }
}

enum HelperInstaller {
    static var bundledHelper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/\(HelperIdentity.service)")
    }
    static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func installationShell(sourceDirectory: URL, payloads: [(String, Data)]) -> String {
        let temporary = sourceDirectory
        let directory = shellQuote(HelperIdentity.authorizationDirectory)
        var shell = """
        set -eu
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin
        if [ -L \(directory) ]; then exit 1; fi
        if [ -e \(directory) ] && [ "$(/usr/bin/stat -f %u \(directory))" != 0 ]; then exit 1; fi
        /usr/bin/install -d -o root -g wheel -m 700 \(directory)
        TASK_STAGE=$(/usr/bin/mktemp -d \(shellQuote(HelperIdentity.authorizationDirectory + "/install.XXXXXX")))
        trap '/bin/rm -rf "$TASK_STAGE"' EXIT
        """
        for (name, data) in payloads {
            shell += "\n/usr/bin/install -o root -g wheel -m 600 \(shellQuote(temporary.appendingPathComponent(name).path)) \"$TASK_STAGE/\(name)\""
            shell += "\n[ \"$(/usr/bin/openssl dgst -sha256 \"$TASK_STAGE/\(name)\" | /usr/bin/awk '{print $NF}')\" = \(shellQuote(digest(data))) ]"
        }
        shell += """

        /usr/bin/codesign --verify --strict --all-architectures "$TASK_STAGE/helper"
        /usr/bin/plutil -lint "$TASK_STAGE/authorization.plist" "$TASK_STAGE/launchd.plist" >/dev/null
        if /bin/launchctl print system/com.ramshear.helper >/dev/null 2>&1; then
            /bin/launchctl bootout system/com.ramshear.helper
        fi
        /usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
        /bin/rm -f /Library/PrivilegedHelperTools/com.ramshear.helper /Library/LaunchDaemons/com.ramshear.helper.plist \(shellQuote(HelperIdentity.authorizationFile))
        /usr/bin/install -o root -g wheel -m 755 "$TASK_STAGE/helper" /Library/PrivilegedHelperTools/com.ramshear.helper
        /usr/bin/install -o root -g wheel -m 600 "$TASK_STAGE/authorization.plist" \(shellQuote(HelperIdentity.authorizationFile))
        /usr/bin/install -o root -g wheel -m 644 "$TASK_STAGE/launchd.plist" /Library/LaunchDaemons/com.ramshear.helper.plist
        /bin/launchctl bootstrap system /Library/LaunchDaemons/com.ramshear.helper.plist
        """
        return shell
    }

    static func install(completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("RAMShear-install-\(UUID().uuidString)", isDirectory: true)
            do {
                guard Bundle.main.bundleURL.pathExtension == "app" else { throw UtilityError(message: "Open the packaged RAMShear.app before authorizing automatic cleaning.") }
                try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let helperData = try Data(contentsOf: bundledHelper)
                let policy: [String: Any] = ["ClientRequirement": try CodeIdentity.clientRequirement(),
                    "UserID": NSNumber(value: getuid()), "ProtocolVersion": NSNumber(value: HelperIdentity.version)]
                let executablePath = "/Library/PrivilegedHelperTools/\(HelperIdentity.service)"
                let launchd: [String: Any] = ["Label": HelperIdentity.service,
                    "ProgramArguments": [executablePath], "MachServices": [HelperIdentity.service: true],
                    "ProcessType": "Background", "RunAtLoad": false]
                let policyData = try PropertyListSerialization.data(fromPropertyList: policy, format: .xml, options: 0)
                let launchdData = try PropertyListSerialization.data(fromPropertyList: launchd, format: .xml, options: 0)
                let payloads = [("helper", helperData), ("authorization.plist", policyData), ("launchd.plist", launchdData)]
                for (name, data) in payloads {
                    let url = temporary.appendingPathComponent(name)
                    try data.write(to: url, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                }
                let shell = installationShell(sourceDirectory: temporary, payloads: payloads)
                PrivilegedScript.runShell(shell) { result in
                    try? FileManager.default.removeItem(at: temporary)
                    completion(result)
                }
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}

enum PrivilegedScript {
    static func outcome(status: Int32, output: String?) -> Result<Void, Error> {
        if status == 0 { return .success(()) }
        let text = output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.contains("(-128)") {
            return .failure(UtilityError(message: "Administrator authorization was cancelled. No cleaning was performed.", cancelled: true))
        }
        return .failure(UtilityError(message: text.isEmpty
            ? "macOS ended the privileged operation without an error description (exit status \(status))."
            : text))
    }
    static func appleScriptQuote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }
    static func runShell(_ shell: String, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "do shell script \(appleScriptQuote(shell)) with administrator privileges"]
            let pipe = Pipe()
            process.standardError = pipe; process.standardOutput = FileHandle.nullDevice
            do {
                try process.run()
                let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: timeout)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit(); timeout.cancel()
                let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let result = outcome(status: process.terminationStatus, output: text)
                DispatchQueue.main.async { completion(result) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }
}
