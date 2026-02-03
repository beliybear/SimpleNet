import Foundation

/// Declarative HTTP request: URL, method, headers, body, timeout, cache policy.
public struct HTTPRequest {
    public var url: URL
    public var method: HTTPMethod
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval
    public var cachePolicy: URLRequest.CachePolicy
    /// If set, response is validated: status code must be in this range or the client throws `HTTPClientError.unacceptableStatusCode`. Default nil = no automatic validation.
    public var validStatusCodes: Range<Int>?

    /// Creates a request with the given URL and optional method, headers, body, timeout, cache policy, and optional status code validation range.
    public init(
        url: URL,
        method: HTTPMethod = .get,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 60,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
        validStatusCodes: Range<Int>? = nil
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
        self.cachePolicy = cachePolicy
        self.validStatusCodes = validStatusCodes
    }

    /// Creates a request with an Encodable JSON body. Uses a shared encoder by default for fewer allocations.
    public static func request<Body: Encodable>(
        _ url: URL,
        method: HTTPMethod = .get,
        headers: [String: String] = [:],
        body: Body?,
        encoder: JSONEncoder? = nil,
        timeout: TimeInterval = 60
    ) throws -> HTTPRequest {
        var h = headers
        if body != nil, !h.keys.contains(where: { $0.caseInsensitiveCompare("content-type") == .orderedSame }) {
            h["Content-Type"] = "application/json"
        }
        let data: Data?
        if let b = body {
            data = try (encoder ?? _sharedEncoder).encode(b)
        } else {
            data = nil
        }
        return HTTPRequest(url: url, method: method, headers: h, body: data, timeout: timeout)
    }

    private static let _sharedEncoder = JSONEncoder()

    /// GET request from URL string. Uses default timeout and cache policy.
    public static func get(_ urlString: String) -> HTTPRequest? {
        guard let url = URL(string: urlString) else { return nil }
        return HTTPRequest(url: url, method: .get)
    }

    /// GET request from URL.
    public static func get(_ url: URL) -> HTTPRequest {
        HTTPRequest(url: url, method: .get)
    }

    /// POST request with JSON body. Content-Type is set automatically.
    public static func post<Body: Encodable>(_ url: URL, body: Body, encoder: JSONEncoder? = nil) throws -> HTTPRequest {
        try request(url, method: .post, body: body, encoder: encoder)
    }

    /// POST request with JSON body from URL string.
    public static func post<Body: Encodable>(_ urlString: String, body: Body, encoder: JSONEncoder? = nil) throws -> HTTPRequest? {
        guard let url = URL(string: urlString) else { return nil }
        return try request(url, method: .post, body: body, encoder: encoder)
    }

    /// HTTP method for the request.
    public enum HTTPMethod: String {
        case get = "GET"
        case post = "POST"
        case put = "PUT"
        case patch = "PATCH"
        case delete = "DELETE"
    }
}
