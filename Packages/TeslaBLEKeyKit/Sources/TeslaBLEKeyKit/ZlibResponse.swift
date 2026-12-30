import Foundation
import CZlib

/// Experimental telemetry response flags (vehicle-command #547).
/// zlib validates RFC 1950 framing and Adler-32. Never inflate unauthenticated data.
enum ZlibResponse {
    static let compressedFlag: UInt32 = 1 << 3
    static let supportsFlag: UInt32 = 1 << 4
    static let maximumInflatedSize = 65_536

    enum DecodeError: Error { case invalidStream(Int32); case emptyStream }

    static func inflate(_ input: Data) throws -> Data {
        guard !input.isEmpty else { throw DecodeError.emptyStream }
        var output = Data(count: maximumInflatedSize)
        var length = uLongf(maximumInflatedSize)
        let status = output.withUnsafeMutableBytes { destination in
            input.withUnsafeBytes { source in
                uncompress(destination.bindMemory(to: Bytef.self).baseAddress,
                           &length, source.bindMemory(to: Bytef.self).baseAddress,
                           uLong(input.count))
            }
        }
        guard status == Z_OK, length > 0, length <= uLongf(maximumInflatedSize) else {
            throw DecodeError.invalidStream(status)
        }
        output.count = Int(length)
        return output
    }
}
