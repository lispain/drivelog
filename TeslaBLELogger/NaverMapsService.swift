import Foundation
import CoreLocation

/// Credentials only live in the user's Keychain; never log request URLs or response bodies.
struct NaverMapsCredentials: Sendable {
    let id: String
    let secret: String
    var ready: Bool { !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

enum RouteEngine: String, Sendable, Hashable {
    case kakao, naver
    var label: String { self == .naver ? "네이버" : "카카오" }
}

enum NaverMapsService {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    struct Direction: Decodable {
        struct Summary: Decodable {
            let distance: Double
            let duration: Double
            let tollFare: Int?
        }
        struct Section: Decodable {
            let pointIndex: Int
            let pointCount: Int
            let name: String
        }
        struct Guide: Decodable {
            let pointIndex: Int
            let type: Int?
            let instructions: String?
            let distance: Double?
            let duration: Double?
        }
        let summary: Summary
        let path: [[Double]]
        let section: [Section]?
        let guide: [Guide]?
    }
    private struct DirectionResponse: Decodable {
        let code: Int
        let route: [String: [Direction]]?
    }
    // Prevent route validation loops from hammering a failed provider.
    private actor Gate {
        var recent: [String: [Date]] = [:]
        var blocked: [String: Date] = [:]
        func permit(_ kind: String) -> Bool {
            let now = Date()
            if let until = blocked[kind], until > now { return false }
            var calls = (recent[kind] ?? []).filter { now.timeIntervalSince($0) < 60 }
            guard calls.count < 40 else { return false }
            calls.append(now)
            recent[kind] = calls
            return true
        }
        func pause(_ kind: String, seconds: Double) { blocked[kind] = Date().addingTimeInterval(seconds) }
    }
    private static let gate = Gate()
    static func option(priority: String, avoid: String?) -> String {
        if avoid == "toll" || priority == "FREE" { return "traavoidtoll" }
        return priority == "TIME" ? "trafast" : "traoptimal"
    }
    private static func request(path: String, query: [URLQueryItem], credentials: NaverMapsCredentials) async throws -> Data {
        guard credentials.ready else { throw Failure(message: "네이버 API 키 없음") }
        guard !Task.isCancelled, await gate.permit(path) else { throw Failure(message: "네이버 요청 한도 또는 재시도 대기") }
        var url = URLComponents(string: "https://maps.apigw.ntruss.com/" + path)!
        url.queryItems = query
        guard let endpoint = url.url else { throw Failure(message: "네이버 요청 생성 실패") }
        var req = URLRequest(url: endpoint)
        req.timeoutInterval = 10
        req.setValue(credentials.id.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-ncp-apigw-api-key-id")
        req.setValue(credentials.secret.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-ncp-apigw-api-key")
        let data: Data
        let response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: req) }
        catch { throw Failure(message: "네이버 " + ProviderDiagnostics.transport(error)) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            if status == 401 || status == 403 || status == 429 { await gate.pause(path, seconds: 120) }
            throw Failure(message: "네이버 HTTP \(status)")
        }
        guard data.count <= 8_000_000 else { throw Failure(message: "네이버 응답 크기 초과") }
        return data
    }
    static func direction(originLat: Double, originLon: Double, waypoints: [DestinationPlace], final: DestinationPlace,
                          credentials: NaverMapsCredentials, priority: String, avoid: String?) async throws -> Direction {
        guard waypoints.count <= 15 else { throw Failure(message: "네이버 경유지 최대 15곳") }
        let routeOption = option(priority: priority, avoid: avoid)
        var query = [URLQueryItem(name: "start", value: "\(originLon),\(originLat)"),
                     URLQueryItem(name: "goal", value: "\(final.longitude),\(final.latitude)"),
                     URLQueryItem(name: "option", value: routeOption)]
        if !waypoints.isEmpty {
            query.append(URLQueryItem(name: "waypoints", value: waypoints.map { "\($0.longitude),\($0.latitude)" }.joined(separator: "|")))
        }
        let path = waypoints.count <= 5 ? "map-direction/v1/driving" : "map-direction-15/v1/driving"
        let data = try await request(path: path, query: query, credentials: credentials)
        guard let response = try? JSONDecoder().decode(DirectionResponse.self, from: data) else {
            throw Failure(message: "네이버 경로 응답 형식 오류")
        }
        guard response.code == 0, let route = response.route?[routeOption]?.first,
              route.summary.distance.isFinite, route.summary.distance > 0,
              route.summary.duration.isFinite, route.summary.duration > 0,
              route.path.count >= 2, route.path.count <= 100_000,
              route.path.allSatisfy({ $0.count == 2 && $0[0].isFinite && $0[1].isFinite && abs($0[0]) <= 180 && abs($0[1]) <= 90 })
        else { throw Failure(message: "네이버 경로 없음(코드 \(response.code))") }
        return route
    }
    private struct Geocode: Decodable {
        struct Address: Decodable { let roadAddress: String; let jibunAddress: String; let x: String; let y: String }
        let addresses: [Address]
    }
    static func geocode(_ address: String, credentials: NaverMapsCredentials) async throws -> DestinationPlace {
        let data = try await request(path: "map-geocode/v2/geocode", query: [.init(name: "query", value: address)], credentials: credentials)
        guard let result = try? JSONDecoder().decode(Geocode.self, from: data),
              let first = result.addresses.first, let lat = Double(first.y), let lon = Double(first.x),
              lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180 else { throw Failure(message: "네이버 주소 검색 결과 없음") }
        return DestinationPlace(name: address, roadAddress: first.roadAddress, lotAddress: first.jibunAddress, latitude: lat, longitude: lon)
    }
    static func reverseAddress(lat: Double, lon: Double, credentials: NaverMapsCredentials) async throws -> String {
        let data = try await request(path: "map-reversegeocode/v2/gc", query: [
            .init(name: "coords", value: "\(lon),\(lat)"), .init(name: "output", value: "json"),
            .init(name: "orders", value: "roadaddr,addr")], credentials: credentials)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = root["status"] as? [String: Any], status["code"] as? Int == 0,
              let result = (root["results"] as? [[String: Any]])?.first else { throw Failure(message: "네이버 주소 변환 결과 없음") }
        let region = result["region"] as? [String: Any] ?? [:]
        let land = result["land"] as? [String: Any] ?? [:]
        let road = result["name"] as? String == "roadaddr"
        let areas = (road ? ["area1","area2","area3"] : ["area1","area2","area3","area4"]).compactMap { (region[$0] as? [String: Any])?["name"] as? String }
        let number = [land["number1"] as? String, land["number2"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "-")
        let address = (areas + [land["name"] as? String ?? "", number]).filter { !$0.isEmpty }.joined(separator: " ")
        guard !address.isEmpty else { throw Failure(message: "네이버 주소 변환 결과 없음") }
        return address
    }
}
