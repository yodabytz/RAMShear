import Foundation
import Security
import XPC

public enum HelperIdentity {
    public static let app = "com.ramshear.app"
    public static let service = "com.ramshear.helper"
    public static let version: Int64 = 3
    public static let authorizationDirectory = "/Library/Application Support/RAMShear"
    public static let authorizationFile = authorizationDirectory + "/authorization.plist"
}

public enum SystemPurge {
    public static let minimumManualInterval: TimeInterval = 30
    // Search only Apple-controlled absolute paths, never the caller's PATH.
    public static let allowedPaths = ["/usr/bin/purge", "/usr/sbin/purge"]
    public static func executableURL(isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        allowedPaths.first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }
}

public enum PeerVerification {
    // This public API uses the audit token attached to this particular message,
    // not a recyclable PID or an audit token supplied in the message payload.
    public static func accepts(_ message: xpc_object_t, requirement: SecRequirement) -> Bool {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { return false }
        var code: SecCode?
        guard SecCodeCreateWithXPCMessage(message, [], &code) == errSecSuccess, let code = code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
    public static func compile(_ text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }
}
