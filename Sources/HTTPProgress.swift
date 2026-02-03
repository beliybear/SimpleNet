import Foundation

/// Upload/download progress: bytes sent, bytes received, and optional expected totals.
public struct HTTPTransferProgress: Sendable {
    public let bytesSent: Int64
    public let bytesReceived: Int64
    public let totalBytesSent: Int64?
    public let totalBytesReceived: Int64?

    public init(bytesSent: Int64 = 0, bytesReceived: Int64 = 0, totalBytesSent: Int64? = nil, totalBytesReceived: Int64? = nil) {
        self.bytesSent = bytesSent
        self.bytesReceived = bytesReceived
        self.totalBytesSent = totalBytesSent
        self.totalBytesReceived = totalBytesReceived
    }

    /// Fraction of upload complete (0...1), or nil if total unknown.
    public var uploadFraction: Double? {
        guard let total = totalBytesSent, total > 0 else { return nil }
        return min(1, Double(bytesSent) / Double(total))
    }

    /// Fraction of download complete (0...1), or nil if total unknown.
    public var downloadFraction: Double? {
        guard let total = totalBytesReceived, total > 0 else { return nil }
        return min(1, Double(bytesReceived) / Double(total))
    }
}
