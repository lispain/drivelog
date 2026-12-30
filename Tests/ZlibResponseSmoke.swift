import Foundation

@main
struct ZlibResponseSmoke {
    static func main() throws {
        let encoded = Data([120, 156, 115, 242, 113, 85, 40, 73, 205, 73, 205, 77, 45, 41, 170, 4, 178, 138, 75, 0, 59, 46, 6, 175])
        let decoded = try ZlibResponse.inflate(encoded)
        precondition(decoded == Data("BLE telemetry test".utf8))
        var damaged = encoded
        damaged[damaged.count - 1] ^= 1
        let oversized = Data([120, 156, 237, 193, 1, 1, 0, 0, 0, 130, 160, 219, 206, 175, 33, 64, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 192, 13, 63, 208, 7, 129])
        for invalid in [Data(), Data([1,2,3]), Data(encoded.dropLast()), damaged, oversized] {
            do {
                _ = try ZlibResponse.inflate(invalid)
                preconditionFailure("Invalid compressed response accepted")
            } catch {}
        }
        print("zlib roundtrip, truncation, integrity, and size limit OK")
    }
}
