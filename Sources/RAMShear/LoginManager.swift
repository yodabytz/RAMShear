import Foundation
import ServiceManagement

// A bundled login helper is retained for Monterey compatibility.
enum LoginManager {
    static func setEnabled(_ enabled: Bool) throws {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            throw UtilityError(message: "Build and open RAMShear.app before enabling launch at login.")
        }
        if #available(macOS 13, *) {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } else {
            guard SMLoginItemSetEnabled("com.ramshear.login" as CFString, enabled) else {
                throw UtilityError(message: "macOS could not update the login item. Move RAMShear to Applications and try again.")
            }
        }
    }
    static func currentEnabled(fallback: Bool) -> Bool {
        if #available(macOS 13, *) {
            return SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval
        }
        return fallback
    }
}
