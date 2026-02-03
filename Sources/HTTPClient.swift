import Foundation

/// Interceptor for modifying the request (e.g. adding an auth token).
public protocol HTTPRequestInterceptor {
    func intercept(_ request: inout URLRequest)
}

/// Adds a single header (e.g. Authorization).
public struct HeaderInterceptor: HTTPRequestInterceptor {
    let name: String
    let value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    public func intercept(_ request: inout URLRequest) {
        request.setValue(value, forHTTPHeaderField: name)
    }
}

/// When to retry: always (any error), or only 5xx and timeouts/network errors (no retry on 4xx).
public enum RetryPolicy {
    case always
    case only5xxAndTimeout
}

/// Retry configuration: max attempts, delay, and when to retry.
public struct RetryConfig {
    public let maxAttempts: Int
    public let delay: TimeInterval
    public let policy: RetryPolicy

    public init(maxAttempts: Int = 3, delay: TimeInterval = 1.0, policy: RetryPolicy = .only5xxAndTimeout) {
        self.maxAttempts = maxAttempts
        self.delay = delay
        self.policy = policy
    }
}

/// Optional request/response logger. Called with the outgoing request and the response (or nil on failure).
public typealias HTTPRequestLogger = @Sendable (URLRequest, HTTPResponse?) -> Void

/// Logger that prints each request as a cURL command.
public func HTTPRequestLoggerCURL() -> HTTPRequestLogger {
    { request, _ in
        print(request.curlString)
    }
}

extension URLRequest {
    /// Request as a cURL command string.
    public var curlString: String {
        var parts = ["curl"]
        if let method = httpMethod, method != "GET" {
            parts.append("-X \(method)")
        }
        if let url = url {
            parts.append("\"\(url.absoluteString)\"")
        }
        allHTTPHeaderFields?.forEach { key, value in
            let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            parts.append("-H \"\(key): \(escaped)\"")
        }
        if let body = httpBody, !body.isEmpty, let str = String(data: body, encoding: .utf8) {
            parts.append("-d '\(str.replacingOccurrences(of: "'", with: "'\\''"))'")
        }
        return parts.joined(separator: " ")
    }
}

/// Task-local client for static API. Set via `HTTPClient.withScoped(client:) { ... }`.
public enum HTTPClientScoped {
    @TaskLocal public static var client: HTTPClient?
}

/// HTTP client built on URLSession: async/await, declarative requests.
public final class HTTPClient {
    public static var defaultClient: HTTPClient = HTTPClient()

    private let session: URLSession
    private let interceptors: [HTTPRequestInterceptor]
    private let retryConfig: RetryConfig?
    private let logger: HTTPRequestLogger?
    private let dataTaskProvider: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?
    private let inFlight = InFlightCoalescer()
    private let progressDelegate: ProgressSessionDelegate?

    /// Resolves the client to use: scoped for the current task, or process-wide default.
    private static var current: HTTPClient {
        HTTPClientScoped.client ?? defaultClient
    }

    /// Creates a client with the given session, optional interceptors, retry config, optional logger, and optional stub for tests. When `dataTask` is non-nil, it is used instead of the session to perform requests (e.g. return stub data in tests).
    public init(
        session: URLSession = .shared,
        interceptors: [HTTPRequestInterceptor] = [],
        retryConfig: RetryConfig? = nil,
        logger: HTTPRequestLogger? = nil,
        dataTask: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) {
        self.session = session
        self.interceptors = interceptors
        self.retryConfig = retryConfig
        self.logger = logger
        self.dataTaskProvider = dataTask
        self.progressDelegate = nil
    }

    /// Creates a client that uses a delegate-based session so `data(for:onProgress:)` uses the same session, interceptors, and retry. Use for upload/download with progress and auth/retry.
    public static func withProgressSupport(
        configuration: URLSessionConfiguration = .default,
        interceptors: [HTTPRequestInterceptor] = [],
        retryConfig: RetryConfig? = nil,
        logger: HTTPRequestLogger? = nil
    ) -> HTTPClient {
        let delegate = ProgressSessionDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        return HTTPClient(session: session, interceptors: interceptors, retryConfig: retryConfig, logger: logger, dataTaskProvider: nil, progressDelegate: delegate)
    }

    private init(session: URLSession, interceptors: [HTTPRequestInterceptor], retryConfig: RetryConfig?, logger: HTTPRequestLogger?, dataTaskProvider: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?, progressDelegate: ProgressSessionDelegate) {
        self.session = session
        self.interceptors = interceptors
        self.retryConfig = retryConfig
        self.logger = logger
        self.dataTaskProvider = dataTaskProvider
        self.progressDelegate = progressDelegate
    }

    /// Replaces the default client used by static methods (e.g. with interceptors or custom session).
    public static func configureDefault(client: HTTPClient) {
        defaultClient = client
    }

    /// Runs the given operation with a task-local client so static API (e.g. `HTTPClient.get(...)`) uses `client` instead of the process-wide default.
    public static func withScoped<R>(client: HTTPClient, operation: () async throws -> R) async rethrows -> R {
        try await HTTPClientScoped.$client.withValue(client, operation: operation)
    }

    /// Performs the request and returns the raw data and response. GET requests with the same URL are coalesced (one network call).
    public func data(for request: HTTPRequest) async throws -> (Data, HTTPResponse) {
        let coalesceKey = request.method == .get ? "GET \(request.url.absoluteString)" : nil
        if let key = coalesceKey {
            return try await inFlight.coalesce(key: key) { [self] in
                try await performDataWithRetry(for: request)
            }
        }
        return try await performDataWithRetry(for: request)
    }

    private func performDataWithRetry(for request: HTTPRequest) async throws -> (Data, HTTPResponse) {
        let urlRequest = makeURLRequest(from: request)
        let attempts = retryConfig?.maxAttempts ?? 1
        let delay = retryConfig?.delay ?? 0
        let policy = retryConfig?.policy ?? .only5xxAndTimeout
        var lastError: Error?

        for attempt in 1...attempts {
            do {
                let (data, urlResponse): (Data, URLResponse)
                if let task = dataTaskProvider {
                    (data, urlResponse) = try await task(urlRequest)
                } else {
                    (data, urlResponse) = try await session.data(for: urlRequest)
                }
                guard let http = urlResponse as? HTTPURLResponse else {
                    throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "Not HTTP response"])
                }
                var headers = [String: String](minimumCapacity: http.allHeaderFields.count)
                for (k, v) in http.allHeaderFields {
                    headers[String(describing: k)] = String(describing: v)
                }
                let response = HTTPResponse(statusCode: http.statusCode, headers: headers, data: data)
                logger?(urlRequest, response)
                if let valid = request.validStatusCodes {
                    try response.validate(statusCodes: valid)
                }
                if response.statusCode >= 500, policy == .only5xxAndTimeout {
                    lastError = URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "Server error \(response.statusCode)"])
                    if attempt < attempts {
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        continue
                    }
                    break
                }
                return (data, response)
            } catch {
                lastError = error
                logger?(urlRequest, nil)
                let shouldRetry = attempt < attempts && (policy == .always || Self.isRetryableError(error))
                if shouldRetry {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                } else {
                    throw error
                }
            }
        }
        throw lastError ?? URLError(.unknown)
    }

    private static func isRetryableError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .dnsLookupFailed, .cannotConnectToHost, .notConnectedToInternet:
                return true
            default: break
            }
        }
        return false
    }

    /// Performs the request and returns only the HTTPResponse (e.g. for decoding the body).
    public func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        let (_, response) = try await data(for: request)
        return response
    }

    /// Performs the request and reports upload/download progress. If this client was created with `withProgressSupport`, uses the same session, interceptors, and retry; otherwise creates a temporary session (no retry/coalescing).
    public func data(for request: HTTPRequest, onProgress: @escaping @Sendable (HTTPTransferProgress) -> Void) async throws -> (Data, HTTPResponse) {
        if progressDelegate != nil {
            return try await performWithProgressUsingDelegate(request: request, onProgress: onProgress)
        }
        let urlRequest = makeURLRequest(from: request)
        let tempDelegate = ProgressSessionDelegate()
        let tempSession = URLSession(configuration: .default, delegate: tempDelegate, delegateQueue: nil)
        defer { tempSession.finishTasksAndInvalidate() }
        return try await tempDelegate.run(request: urlRequest, session: tempSession, onProgress: onProgress)
    }

    private func performWithProgressUsingDelegate(request: HTTPRequest, onProgress: @escaping @Sendable (HTTPTransferProgress) -> Void) async throws -> (Data, HTTPResponse) {
        let attempts = retryConfig?.maxAttempts ?? 1
        let delay = retryConfig?.delay ?? 0
        let policy = retryConfig?.policy ?? .only5xxAndTimeout
        var lastError: Error?
        for attempt in 1...attempts {
            do {
                let urlRequest = makeURLRequest(from: request)
                let (data, response) = try await progressDelegate!.run(request: urlRequest, session: session, onProgress: onProgress)
                logger?(urlRequest, response)
                if let valid = request.validStatusCodes {
                    try response.validate(statusCodes: valid)
                }
                return (data, response)
            } catch {
                lastError = error
                logger?(makeURLRequest(from: request), nil)
                let shouldRetry = attempt < attempts && (policy == .always || Self.isRetryableError(error))
                if shouldRetry {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                } else {
                    throw error
                }
            }
        }
        throw lastError ?? URLError(.unknown)
    }

    /// Streams the response body in chunks. Use for large responses to avoid loading the full body into memory.
    public func stream(for request: HTTPRequest, chunkSize: Int = 65536) async throws -> (response: HTTPResponse, body: HTTPResponseStream) {
        let urlRequest = makeURLRequest(from: request)
        let (bytes, urlResponse) = try await session.bytes(for: urlRequest)
        guard let http = urlResponse as? HTTPURLResponse else {
            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "Not HTTP response"])
        }
        var headers = [String: String](minimumCapacity: http.allHeaderFields.count)
        for (k, v) in http.allHeaderFields {
            headers[String(describing: k)] = String(describing: v)
        }
        let response = HTTPResponse(statusCode: http.statusCode, headers: headers, data: Data())
        let stream = HTTPResponseStream(bytes: bytes, chunkSize: chunkSize)
        logger?(urlRequest, response)
        return (response, stream)
    }

    // MARK: - Convenience: one-liner GET/POST

    /// GET URL (URL or string), returns response. Throws if URL string is invalid.
    public func get(_ url: URL) async throws -> HTTPResponse {
        try await perform(.get(url))
    }

    /// GET from URL string. Throws if the string is not a valid URL or request fails.
    public func get(_ urlString: String) async throws -> HTTPResponse {
        guard let request = HTTPRequest.get(urlString) else {
            throw URLError(.badURL, userInfo: [NSLocalizedDescriptionKey: "Invalid URL: \(urlString)"])
        }
        return try await perform(request)
    }

    /// GET and decode JSON in one call.
    public func get<T: Decodable>(_ url: URL, as type: T.Type, decoder: JSONDecoder = JSONDecoder()) async throws -> T {
        let response = try await get(url)
        return try response.decode(type, decoder: decoder)
    }

    /// GET from URL string and decode JSON. Throws if URL is invalid or request/decoding fails.
    public func get<T: Decodable>(_ urlString: String, as type: T.Type, decoder: JSONDecoder = JSONDecoder()) async throws -> T {
        let response = try await get(urlString)
        return try response.decode(type, decoder: decoder)
    }

    /// POST JSON body and return response.
    public func post<Body: Encodable>(_ url: URL, body: Body, encoder: JSONEncoder? = nil) async throws -> HTTPResponse {
        let request = try HTTPRequest.post(url, body: body, encoder: encoder)
        return try await perform(request)
    }

    /// POST JSON body and decode response.
    public func post<Body: Encodable, Response: Decodable>(_ url: URL, body: Body, responseType: Response.Type, encoder: JSONEncoder? = nil, decoder: JSONDecoder = JSONDecoder()) async throws -> Response {
        let response = try await post(url, body: body, encoder: encoder)
        return try response.decode(responseType, decoder: decoder)
    }

    /// Uploads multipart/form-data (e.g. files) and returns the response.
    public func upload(multipart parts: [HTTPMultipartPart], to url: URL, method: HTTPRequest.HTTPMethod = .post) async throws -> HTTPResponse {
        let request = HTTPRequest.multipart(url: url, method: method, parts: parts)
        return try await perform(request)
    }

    // MARK: - Static API (scoped client or default)

    /// GET URL, returns response.
    public static func get(_ url: URL) async throws -> HTTPResponse {
        try await current.get(url)
    }

    /// GET from URL string. Throws if invalid URL or request fails.
    public static func get(_ urlString: String) async throws -> HTTPResponse {
        try await current.get(urlString)
    }

    /// GET and decode JSON.
    public static func get<T: Decodable>(_ url: URL, as type: T.Type, decoder: JSONDecoder = JSONDecoder()) async throws -> T {
        try await current.get(url, as: type, decoder: decoder)
    }

    /// GET from URL string and decode JSON.
    public static func get<T: Decodable>(_ urlString: String, as type: T.Type, decoder: JSONDecoder = JSONDecoder()) async throws -> T {
        try await current.get(urlString, as: type, decoder: decoder)
    }

    /// POST JSON body, returns response.
    public static func post<Body: Encodable>(_ url: URL, body: Body, encoder: JSONEncoder? = nil) async throws -> HTTPResponse {
        try await current.post(url, body: body, encoder: encoder)
    }

    /// POST JSON body and decode response.
    public static func post<Body: Encodable, Response: Decodable>(_ url: URL, body: Body, responseType: Response.Type, encoder: JSONEncoder? = nil, decoder: JSONDecoder = JSONDecoder()) async throws -> Response {
        try await current.post(url, body: body, responseType: responseType, encoder: encoder, decoder: decoder)
    }

    /// Uploads multipart/form-data (e.g. files) and returns the response.
    public static func upload(multipart parts: [HTTPMultipartPart], to url: URL, method: HTTPRequest.HTTPMethod = .post) async throws -> HTTPResponse {
        try await current.upload(multipart: parts, to: url, method: method)
    }

    @inline(__always)
    private func makeURLRequest(from request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.timeoutInterval = request.timeout
        urlRequest.cachePolicy = request.cachePolicy
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        for interceptor in interceptors {
            interceptor.intercept(&urlRequest)
        }
        return urlRequest
    }
}

private final class ProgressSessionDelegate: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var taskStates: [Int: TaskStateBox] = [:]

    private final class TaskStateBox: @unchecked Sendable {
        let onProgress: @Sendable (HTTPTransferProgress) -> Void
        let data = NSMutableData()
        var response: HTTPURLResponse?
        let continuation: CheckedContinuation<(Data, HTTPResponse), Error>
        init(onProgress: @Sendable @escaping (HTTPTransferProgress) -> Void, continuation: CheckedContinuation<(Data, HTTPResponse), Error>) {
            self.onProgress = onProgress
            self.continuation = continuation
        }
    }

    func run(request: URLRequest, session: URLSession, onProgress: @escaping @Sendable (HTTPTransferProgress) -> Void) async throws -> (Data, HTTPResponse) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, HTTPResponse), Error>) in
            let box = TaskStateBox(onProgress: onProgress, continuation: continuation)
            lock.lock()
            let task = session.dataTask(with: request)
            taskStates[task.taskIdentifier] = box
            lock.unlock()
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        taskStates[dataTask.taskIdentifier]?.response = response as? HTTPURLResponse
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock()
        let onProgress = taskStates[task.taskIdentifier]?.onProgress
        lock.unlock()
        onProgress?(HTTPTransferProgress(bytesSent: bytesSent, bytesReceived: Int64(task.countOfBytesReceived), totalBytesSent: totalBytesExpectedToSend > 0 ? totalBytesExpectedToSend : nil, totalBytesReceived: task.countOfBytesExpectedToReceive > 0 ? Int64(task.countOfBytesExpectedToReceive) : nil))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard let box = taskStates[dataTask.taskIdentifier] else { lock.unlock(); return }
        box.data.append(data)
        let onProgress = box.onProgress
        lock.unlock()
        let totalRecv = dataTask.countOfBytesExpectedToReceive > 0 ? Int64(dataTask.countOfBytesExpectedToReceive) : nil
        onProgress(HTTPTransferProgress(bytesSent: Int64(dataTask.countOfBytesSent), bytesReceived: Int64(dataTask.countOfBytesReceived), totalBytesSent: dataTask.countOfBytesExpectedToSend > 0 ? Int64(dataTask.countOfBytesExpectedToSend) : nil, totalBytesReceived: totalRecv))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let box = taskStates.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let box = box else { return }
        if let error = error {
            box.continuation.resume(throwing: error)
            return
        }
        guard let http = box.response else {
            box.continuation.resume(throwing: URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "Not HTTP response"]))
            return
        }
        var headers = [String: String](minimumCapacity: http.allHeaderFields.count)
        for (k, v) in http.allHeaderFields {
            headers[String(describing: k)] = String(describing: v)
        }
        let response = HTTPResponse(statusCode: http.statusCode, headers: headers, data: box.data as Data)
        box.continuation.resume(returning: (box.data as Data, response))
    }
}

private actor InFlightCoalescer {
    private var tasks: [String: Task<(Data, HTTPResponse), Error>] = [:]

    func coalesce(key: String, operation: @escaping @Sendable () async throws -> (Data, HTTPResponse)) async throws -> (Data, HTTPResponse) {
        if let existing = tasks[key] {
            return try await existing.value
        }
        let task = Task { try await operation() }
        tasks[key] = task
        defer { tasks[key] = nil }
        return try await task.value
    }
}
