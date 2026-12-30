import Foundation

/// Bounded, read-only protobuf inspection; unknown bytes never leave the process.
enum BLEWireFields {
    enum Value {
        case varint(UInt64), fixed32(UInt32), fixed64(UInt64), bytes(Data)
    }
    struct Field { let number: UInt64; let value: Value }
    static func decode(_ data: Data) -> [Field]? {
        guard data.count <= 65_536 else { return nil }
        let bytes = Array(data)
        var i = 0
        func varint() -> UInt64? {
            var v: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard i < bytes.count else { return nil }
                let b = bytes[i]; i += 1
                guard shift != 63 || b <= 1 else { return nil }
                v |= UInt64(b & 127) << shift
                if b < 128 { return v }
            }
            return nil
        }
        func fixed(_ count: Int) -> UInt64? {
            guard count <= bytes.count - i else { return nil }
            var v: UInt64 = 0
            for j in 0..<count { v |= UInt64(bytes[i+j]) << (8*j) }
            i += count
            return v
        }
        var result: [Field] = []
        while i < bytes.count {
            guard result.count < 4096, let tag = varint(), (1...536_870_911).contains(tag >> 3) else { return nil }
            let value: Value
            switch tag & 7 {
            case 0: guard let v = varint() else { return nil }; value = .varint(v)
            case 1: guard let v = fixed(8) else { return nil }; value = .fixed64(v)
            case 2:
                guard let n = varint(), n <= UInt64(bytes.count - i) else { return nil }
                value = .bytes(Data(bytes[i..<(i + Int(n))])); i += Int(n)
            case 5: guard let v = fixed(4) else { return nil }; value = .fixed32(UInt32(v))
            default: return nil
            }
            result.append(Field(number: tag >> 3, value: value))
        }
        return result
    }
}

struct BLELocationFix: Equatable {
    let latitude: Double
    let longitude: Double
    let accuracyM: Double?
    let source: String

    static func valid(_ lat: Double, _ lon: Double) -> Bool {
        lat.isFinite && lon.isFinite && abs(lat) <= 90 && abs(lon) <= 180 && (lat != 0 || lon != 0)
    }
    /// Community LocationState schema: geo coordinates 124/125, accuracy 128.
    /// Do not assume native (122/123) or raw hardware (126/127) coordinates are WGS84.
    static func decode(_ data: Data) -> BLELocationFix? {
        guard let fields = BLEWireFields.decode(data) else { return nil }
        var lat: Double?, lon: Double?, accuracy: Double?
        for f in fields {
            switch (f.number, f.value) {
            case (124, .fixed64(let v)): lat = Double(bitPattern: v)
            case (125, .fixed64(let v)): lon = Double(bitPattern: v)
            case (128, .fixed32(let v)):
                let a = Double(Float(bitPattern: v))
                if a.isFinite, a > 0, a <= 100 { accuracy = a }
            default: break
            }
        }
        guard let lat, let lon, valid(lat, lon), let accuracy else { return nil }
        return BLELocationFix(latitude: lat, longitude: lon, accuracyM: accuracy, source: "차량 GPS64")
    }

    static func usable(age: TimeInterval, accuracy: Double?, maxAge: TimeInterval = 3) -> Bool {
        guard let accuracy else { return false }
        return age.isFinite && age >= -0.5 && age <= maxAge && accuracy.isFinite && accuracy > 0 && accuracy <= 100
    }

    /// Keep the rapidly refreshed phone fix unless the car fix is both fresh and materially better.
    static func preferVehicle(carAge: TimeInterval, carAccuracy: Double?, phoneAge: TimeInterval, phoneAccuracy: Double?) -> Bool {
        guard usable(age: carAge, accuracy: carAccuracy) else { return false }
        guard usable(age: phoneAge, accuracy: phoneAccuracy) else { return true }
        return carAge <= phoneAge + 1 && (carAccuracy ?? 100) * 2 < (phoneAccuracy ?? 0) && (phoneAccuracy ?? 0) > 10
    }
}
