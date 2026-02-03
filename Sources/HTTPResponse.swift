import Foundation

/// HTTP response: status code, headers, and response body data.
public struct HTTPResponse {
    public let statusCode: Int
    public let headers: [String: String]
    public let data: Data

    /// Creates a response with the given status code, headers, and body data.
    public init(statusCode: Int, headers: [String: String], data: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
    }

    /// Decodes the response body as JSON into type T.
    public func decode<T: Decodable>(_ type: T.Type, decoder: JSONDecoder = JSONDecoder()) throws -> T {
        try decoder.decode(type, from: data)
    }

    /// Whether the status code is in the success range (2xx).
    public var isSuccess: Bool {
        (200..<300).contains(statusCode)
    }

    /// Response body as UTF-8 string, or nil if decoding fails.
    public var text: String? {
        String(data: data, encoding: .utf8)
    }

    /// Response body as string with the given encoding.
    public func text(encoding: String.Encoding = .utf8) -> String? {
        String(data: data, encoding: encoding)
    }

    /// Throws `HTTPClientError.unacceptableStatusCode` if the status code is not in the given range. Use after a request to validate before decoding.
    public func validate(statusCodes: Range<Int> = 200..<300) throws {
        if !statusCodes.contains(statusCode) {
            throw HTTPClientError.unacceptableStatusCode(statusCode)
        }
    }

    /// Throws if status code is not 2xx.
    public func validateSuccess() throws {
        try validate(statusCodes: 200..<300)
    }
}

// MARK: - Streaming

/// Streamed response body: async sequence of `Data` chunks. Use with `HTTPClient.stream(for:)` for large responses.
public struct HTTPResponseStream: AsyncSequence, Sendable {
    public typealias Element = Data

    let bytes: URLSession.AsyncBytes
    let chunkSize: Int

    public init(bytes: URLSession.AsyncBytes, chunkSize: Int = 65536) {
        self.bytes = bytes
        self.chunkSize = chunkSize
    }

    public func makeAsyncIterator() -> Iterator {
        Iterator(bytes: bytes, chunkSize: chunkSize)
    }

    public struct Iterator: AsyncIteratorProtocol, Sendable {
        var bytes: URLSession.AsyncBytes.Iterator
        let chunkSize: Int

        init(bytes: URLSession.AsyncBytes, chunkSize: Int) {
            self.bytes = bytes.makeAsyncIterator()
            self.chunkSize = chunkSize
        }

        public mutating func next() async throws -> Data? {
            var data = Data()
            data.reserveCapacity(chunkSize)
            while data.count < chunkSize {
                guard let byte = try await bytes.next() else {
                    return data.isEmpty ? nil : data
                }
                data.append(byte)
            }
            return data
        }
    }
}
