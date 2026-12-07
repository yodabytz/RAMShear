import Foundation
import Darwin

public enum NativeCleaningError: LocalizedError {
    case kernel(kern_return_t)
    public var errorDescription: String? {
        switch self {
        case .kernel(let status):
            return "macOS could not reclaim discardable memory (Mach error \(status))."
        }
    }
}

public enum NativeMemoryCleaner {
    // Public Mach operation supported by Monterey and current XNU. The kernel
    // discards only objects already declared volatile by their owners. No memory
    // is allocated to manufacture pressure, and no task ports for other apps
    // are requested. This call does not require administrator authorization.
    public static func reclaim() throws {
        var state: Int32 = 0
        let status = mach_vm_purgable_control(mach_task_self_, 0, VM_PURGABLE_PURGE_ALL, &state)
        guard status == KERN_SUCCESS else { throw NativeCleaningError.kernel(status) }
    }

    public static func clean(completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try reclaim() }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
