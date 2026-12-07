import AppKit

// LoginItems/RAMShearLogin.app -> LoginItems -> Library -> Contents -> RAMShear.app
var appURL = Bundle.main.bundleURL
for _ in 0..<4 { appURL.deleteLastPathComponent() }
if appURL.lastPathComponent == "RAMShear.app", appURL.pathExtension == "app" {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in exit(0) }
    RunLoop.current.run()
}
