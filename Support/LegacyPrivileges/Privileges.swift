import Foundation
import Security
import XPC
import HelperProtocol

struct UtilityError: LocalizedError {
    let message: String
    var cancelled = false
    var errorDescription: String? { message }
}

final class ReplyOnce<T> {
    private let lock = NSLock()
    private var completion: ((T) -> Void)?
    init(_ completion: @escaping (T) -> Void) { self.completion = completion }
    func finish(_ result: T) {
        lock.lock(); let callback = completion; completion = nil; lock.unlock()
        if let callback = callback { DispatchQueue.main.async { callback(result) } }
    }
}

final class HelperClient: ObservableObject {
    @Published private(set) var available = false
    @Published private(set) var working = false
    @Published var message: String?
    private var connection: xpc_connection_t?
    private var peerRequirement: SecRequirement?
    private var connectionGeneration = UUID()
    private let queue = DispatchQueue(label: "com.ramshear.helper.client", qos: .utility)

    func check(reportFailure: Bool = false) {
        let generation = UUID()
        connectionGeneration = generation; available = false
        if let connection = connection { xpc_connection_cancel(connection) }
        connection = nil
        do {
            let text = try CodeIdentity.exactRequirement(executable: HelperInstaller.bundledHelper, identifier: HelperIdentity.service)
            guard let requirement = PeerVerification.compile(text) else { return }
            peerRequirement = requirement
        } catch { return }
        let connection = xpc_connection_create_mach_service(HelperIdentity.service, queue, UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
        xpc_connection_set_event_handler(connection) { [weak self] event in
            guard xpc_get_type(event) == XPC_TYPE_ERROR else { return }
            DispatchQueue.main.async {
                if self?.connectionGeneration == generation { self?.available = false }
            }
        }
        self.connection = connection
        xpc_connection_resume(connection)
        request("ping", timeout: 5) { [weak self] result in
            guard let self = self, self.connectionGeneration == generation else { return }
            switch result {
            case .success: self.available = true
            case .failure(let error):
                if reportFailure { self.message = error.localizedDescription }
            }
        }
    }
    private func request(_ action: String, timeout: TimeInterval,
                         completion: @escaping (Result<Void, Error>) -> Void) {
        guard let connection = connection, let requirement = peerRequirement else {
            completion(.failure(UtilityError(message: "Authorize the cleaning helper in Settings first."))); return
        }
        let once = ReplyOnce<Result<Void, Error>>(completion)
        let request = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(request, "action", action)
        xpc_dictionary_set_int64(request, "version", HelperIdentity.version)
        xpc_connection_send_message_with_reply(connection, request, queue) { response in
            guard xpc_get_type(response) == XPC_TYPE_DICTIONARY,
                  xpc_connection_get_euid(connection) == 0,
                  PeerVerification.accepts(response, requirement: requirement),
                  xpc_dictionary_get_int64(response, "version") == HelperIdentity.version else {
                once.finish(.failure(UtilityError(message: "The cleaning helper is unavailable or its signature changed. Authorize it again in Settings.")))
                return
            }
            if xpc_dictionary_get_bool(response, "success") { once.finish(.success(())) }
            else {
                let message = xpc_dictionary_get_string(response, "message").map { String(cString: $0) } ?? "The helper could not complete the operation."
                once.finish(.failure(UtilityError(message: message)))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            once.finish(.failure(UtilityError(message: "The cleaning helper did not respond. Authorize it again in Settings.")))
        }
    }
    func clean(completion: @escaping (Result<Void, Error>) -> Void) {
        guard available else { completion(.failure(UtilityError(message: "Authorize the cleaning helper in Settings first."))); return }
        request("clean", timeout: 45, completion: completion)
    }
    func install() {
        guard !working else { return }
        working = true; message = nil; available = false
        HelperInstaller.install { result in
            self.working = false
            switch result {
            case .success:
                self.message = "Optional system-cache helper authorized. Standard cleaning needs no helper."
                self.check(reportFailure: true)
            case .failure(let error): self.message = error.localizedDescription
            }
        }
    }
    func revoke(completion: @escaping () -> Void) {
        guard !working else { return }
        working = true; message = nil
        let shell = """
        set -eu
        if /bin/launchctl print system/com.ramshear.helper >/dev/null 2>&1; then
            /bin/launchctl bootout system/com.ramshear.helper
        fi
        /bin/rm -f /Library/LaunchDaemons/com.ramshear.helper.plist /Library/PrivilegedHelperTools/com.ramshear.helper '/Library/Application Support/RAMShear/authorization.plist'
        /bin/rmdir '/Library/Application Support/RAMShear' 2>/dev/null || true
        """
        PrivilegedScript.runShell(shell) { result in
            self.working = false
            switch result {
            case .success:
                self.connectionGeneration = UUID()
                if let connection = self.connection { xpc_connection_cancel(connection) }
                self.connection = nil; self.available = false
                self.message = "Privileged access revoked."; completion()
            case .failure(let error): self.message = error.localizedDescription
            }
        }
    }
    static func manualClean(completion: @escaping (Result<Void, Error>) -> Void) {
        guard let executable = SystemPurge.executableURL() else {
            completion(.failure(UtilityError(message: "The purge utility is unavailable on this Mac."))); return
        }
        PrivilegedScript.runShell(HelperInstaller.shellQuote(executable.path), completion: completion)
    }
    deinit { if let connection = connection { xpc_connection_cancel(connection) } }
}
