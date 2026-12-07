import Foundation
import Security
import HelperProtocol
import XPC

// SMJobBless validates the embedded signing policy at installation. Validate
// every subsequent XPC message using its kernel-provided audit token as well.
guard geteuid() == 0,
      let policy = Bundle.main.infoDictionary?["SMAuthorizedClients"] as? [String],
      let text = policy.first,
      let requirement = PeerVerification.compile(text),
      Bundle.main.infoDictionary?["RAMShearReleaseSigned"] as? Bool == true else { exit(EXIT_FAILURE) }

let queue = DispatchQueue(label: "com.ramshear.helper.requests", qos: .utility)
var busy = false
var lastAttempt: TimeInterval = -.infinity
let listener = xpc_connection_create_mach_service(HelperIdentity.service, queue, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
xpc_connection_set_event_handler(listener) { event in
    guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
    let peer = event
    guard xpc_connection_get_euid(peer) != 0 else { xpc_connection_cancel(peer); return }
    xpc_connection_set_event_handler(peer) { message in
        if xpc_get_type(message) == XPC_TYPE_ERROR {
            xpc_connection_set_event_handler(peer) { _ in }
            xpc_connection_cancel(peer); return
        }
        guard PeerVerification.accepts(message, requirement: requirement),
              let reply = xpc_dictionary_create_reply(message) else { xpc_connection_cancel(peer); return }
        let respond: (Bool, String, PurgeOutcome?) -> Void = { success, description, outcome in
            xpc_dictionary_set_bool(reply, "success", success)
            xpc_dictionary_set_int64(reply, "version", HelperIdentity.version)
            xpc_dictionary_set_string(reply, "message", description)
            if let outcome = outcome, let data = try? JSONEncoder().encode(outcome) {
                data.withUnsafeBytes { bytes in
                    if let base = bytes.baseAddress { xpc_dictionary_set_data(reply, "outcome", base, bytes.count) }
                }
            }
            xpc_connection_send_message(peer, reply)
        }
        guard xpc_dictionary_get_int64(message, "version") == HelperIdentity.version,
              let rawAction = xpc_dictionary_get_string(message, "action") else {
            respond(false, "Unsupported helper protocol.", nil); return
        }
        switch String(cString: rawAction) {
        case "ping": respond(true, "Ready", nil)
        case "clean":
            let uptime = ProcessInfo.processInfo.systemUptime
            guard !busy, uptime - lastAttempt >= SystemPurge.minimumManualInterval else {
                respond(false, "A clean is running or the helper is cooling down.", nil); return
            }
            busy = true; lastAttempt = uptime
            DispatchQueue.global(qos: .utility).async {
                let outcome = PurgeRunner.run()
                queue.async {
                    busy = false
                    // Report the real child status, including nonzero exits/signals.
                    respond(outcome.succeeded, outcome.message, outcome)
                }
            }
        default: respond(false, "Unsupported operation.", nil)
        }
    }
    xpc_connection_resume(peer)
}
xpc_connection_resume(listener)
RunLoop.current.run()
