import Foundation

/// Errors thrown by SimpleNet (validation, status code).
public enum HTTPClientError: Error, LocalizedError {
    /// Response status code was outside the accepted range.
    case unacceptableStatusCode(Int)

    public var errorDescription: String? {
        switch self {
        case .unacceptableStatusCode(let code):
            return "HTTP status code \(code) was not acceptable"
        }
    }
}
