import Foundation

struct UtilityError: LocalizedError {
    let message: String
    var cancelled = false
    var errorDescription: String? { message }
}
