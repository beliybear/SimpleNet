import Foundation

/// A single part of a multipart/form-data body (field or file).
public struct HTTPMultipartPart {
    public let name: String
    public let filename: String?
    public let mimeType: String?
    public let data: Data

    /// Form field (e.g. string).
    public init(name: String, data: Data, mimeType: String? = nil) {
        self.name = name
        self.filename = nil
        self.mimeType = mimeType ?? "application/octet-stream"
        self.data = data
    }

    /// Form field with string value.
    public init(name: String, stringValue: String) {
        self.name = name
        self.filename = nil
        self.mimeType = "text/plain; charset=utf-8"
        self.data = Data(stringValue.utf8)
    }

    /// File upload part.
    public init(name: String, filename: String, data: Data, mimeType: String? = "application/octet-stream") {
        self.name = name
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
    }
}

extension HTTPRequest {
    /// Creates a multipart/form-data request. Use for file uploads or form submissions with files.
    public static func multipart(
        url: URL,
        method: HTTPMethod = .post,
        parts: [HTTPMultipartPart],
        boundary: String? = nil,
        headers: [String: String] = [:],
        timeout: TimeInterval = 60
    ) -> HTTPRequest {
        let boundaryValue = boundary ?? "SimpleNet-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        let boundaryData = "--\(boundaryValue)\r\n".data(using: .utf8)!
        let endBoundary = "--\(boundaryValue)--\r\n".data(using: .utf8)!

        for part in parts {
            body.append(boundaryData)
            var disposition = "Content-Disposition: form-data; name=\"\(part.name)\""
            if let filename = part.filename {
                disposition += "; filename=\"\(filename)\""
            }
            body.append(Data((disposition + "\r\n").utf8))
            if let mime = part.mimeType {
                body.append(Data(("Content-Type: \(mime)\r\n").utf8))
            }
            body.append(Data("\r\n".utf8))
            body.append(part.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(endBoundary)

        var h = headers
        h["Content-Type"] = "multipart/form-data; boundary=\(boundaryValue)"
        h["Content-Length"] = "\(body.count)"
        return HTTPRequest(url: url, method: method, headers: h, body: body, timeout: timeout)
    }
}
