import Foundation
import Combine
import Security
import ServiceManagement
import HelperProtocol
import XPC

/// Authorization Services presents macOS's own UI. RAMShear never receives a
/// password. launchd retains the authorized installation across app launches.
final class PrivilegedCleaner: ObservableObject {
    @Published private(set) var available = false
    @Published private(set) var working = false
    @Published private(set) var message: String?
    @Published private(set) var lastOutcome: PurgeOutcome?
    private var connection: xpc_connection_t?
    private let queue = DispatchQueue(label: "com.ramshear.privileged.client", qos: .utility)
    private var generation = UUID()
    var releaseSigned: Bool { Bundle.main.object(forInfoDictionaryKey: "RAMShearReleaseSigned") as? Bool == true }
    private var helperRequirement: SecRequirement? {
        guard releaseSigned,
              let entries = Bundle.main.object(forInfoDictionaryKey: "SMPrivilegedExecutables") as? [String: String],
              let text = entries[HelperIdentity.service] else { return nil }
        return PeerVerification.compile(text)
    }
    func check() {
        generation = UUID(); let current = generation
        available = false
        if let connection = connection { xpc_connection_cancel(connection) }
        connection = nil
        guard helperRequirement != nil else { return }
        let connection = xpc_connection_create_mach_service(HelperIdentity.service, queue, UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
        self.connection = connection
        xpc_connection_set_event_handler(connection) { [weak self] event in
            if xpc_get_type(event) == XPC_TYPE_ERROR {
                DispatchQueue.main.async { if self?.generation == current { self?.available = false } }
            }
        }
        xpc_connection_resume(connection)
        request("ping", timeout: 5) { [weak self] result in
            guard let self = self, self.generation == current else { return }
            if case .success = result { self.available = true }
        }
    }
    private func request(_ action: String, timeout: TimeInterval,
                         completion: @escaping (Result<PurgeOutcome?, Error>) -> Void) {
        guard let connection = connection, let requirement = helperRequirement else {
            completion(.failure(UtilityError(message: "Authorize the signed cleaning helper in Settings first."))); return
        }
        let lock = NSLock()
        var completed = false
        let finish: (Result<PurgeOutcome?, Error>) -> Void = { result in
            lock.lock(); guard !completed else { lock.unlock(); return }; completed = true; lock.unlock()
            DispatchQueue.main.async { completion(result) }
        }
        let request = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(request, "action", action)
        xpc_dictionary_set_int64(request, "version", HelperIdentity.version)
        xpc_connection_send_message_with_reply(connection, request, queue) { [weak self] reply in
            guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY,
                  xpc_connection_get_euid(connection) == 0,
                  PeerVerification.accepts(reply, requirement: requirement),
                  xpc_dictionary_get_int64(reply, "version") == HelperIdentity.version else {
                finish(.failure(UtilityError(message: "The signed cleaning helper is unavailable. Authorize it in Settings."))); return
            }
            var count = 0
            let outcome = xpc_dictionary_get_data(reply, "outcome", &count).flatMap { pointer -> PurgeOutcome? in
                guard count <= 16_384 else { return nil }
                return try? JSONDecoder().decode(PurgeOutcome.self, from: Data(bytes: pointer, count: count))
            }
            if let outcome = outcome {
                DispatchQueue.main.async { self?.lastOutcome = outcome }
                // Preserve a failed purge's status as data, rather than replacing it
                // with a generic transport error or a fabricated success status.
                finish(.success(outcome))
            } else if action == "ping", xpc_dictionary_get_bool(reply, "success") {
                finish(.success(nil))
            } else {
                let detail = xpc_dictionary_get_string(reply, "message").map(String.init(cString:)) ?? "The helper returned no purge result."
                finish(.failure(UtilityError(message: detail)))
            }
        }
        queue.asyncAfter(deadline: .now() + timeout) {
            finish(.failure(UtilityError(message: "The cleaning helper did not respond within \(Int(timeout)) seconds.")))
        }
    }
    func clean(completion: @escaping (Result<PurgeOutcome, Error>) -> Void) {
        lastOutcome = nil
        guard available else { completion(.failure(UtilityError(message: "The cleaning helper is not authorized."))); return }
        request("clean", timeout: 40) { result in
            completion(result.flatMap { outcome in
                outcome.map { .success($0) } ?? .failure(UtilityError(message: "The helper omitted the purge exit status."))
            })
        }
    }
    func authorize() { changeInstallation(remove: false) }
    func revoke() { changeInstallation(remove: true) }
    private func changeInstallation(remove: Bool) {
        guard !working else { return }
        guard releaseSigned else {
            message = "Privileged cleaning requires an app and helper signed with your Developer ID. This ad-hoc development build keeps native cleaning available."; return
        }
        working = true; message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Self.installation(remove: remove) }
            DispatchQueue.main.async {
                self.working = false
                switch result {
                case .success:
                    self.generation = UUID()
                    if let connection = self.connection { xpc_connection_cancel(connection) }
                    self.connection = nil; self.available = false
                    self.message = remove ? "Privileged access revoked." : "Helper authorized. Future cleaning requests use launchd without another password prompt."
                    if !remove { self.check() }
                case .failure(let error): self.message = error.localizedDescription
                }
            }
        }
    }
    private static func installation(remove: Bool) throws {
        var authorization: AuthorizationRef?
        var status = AuthorizationCreate(nil, nil, [], &authorization)
        guard status == errAuthorizationSuccess, let authorization = authorization else {
            throw UtilityError(message: "Authorization Services could not start (\(status)).")
        }
        defer { AuthorizationFree(authorization, [.destroyRights]) }
        let right = remove ? kSMRightModifySystemDaemons : kSMRightBlessPrivilegedHelper
        status = right.withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return AuthorizationCopyRights(authorization, &rights, nil,
                    [.interactionAllowed, .extendRights, .preAuthorize], nil)
            }
        }
        guard status == errAuthorizationSuccess else {
            throw UtilityError(message: status == errAuthorizationCanceled ? "Administrator authorization was cancelled." : "Authorization was denied (\(status)).",
                               cancelled: status == errAuthorizationCanceled)
        }
        var error: Unmanaged<CFError>?
        let success = remove
            ? SMJobRemove(kSMDomainSystemLaunchd, HelperIdentity.service as CFString, authorization, true, &error)
            : SMJobBless(kSMDomainSystemLaunchd, HelperIdentity.service as CFString, authorization, &error)
        guard success else {
            let detail = error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "Unknown Service Management error."
            throw UtilityError(message: detail)
        }
    }
    deinit { if let connection = connection { xpc_connection_cancel(connection) } }
}
