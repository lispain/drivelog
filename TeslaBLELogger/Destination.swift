import Foundation
import SwiftUI
import CoreLocation
import UIKit
#if canImport(KNSDK)
import KNSDK
#endif

/// 목적지 검색 결과 한 건. 카카오 장소 검색에서 온 결과를 담는다.
struct DestinationPlace: Identifiable, Equatable, Codable {
    var name: String
    var roadAddress: String
    var lotAddress: String
    var latitude: Double
    var longitude: Double

    var id: String { "\(name)|\(latitude)|\(longitude)" }
    var address: String { roadAddress.isEmpty ? lotAddress : roadAddress }
    /// 목록·요약의 부제로 쓸 주소(0.7.152). 주소 검색 결과처럼 이름이 도로명 주소와 같으면
    /// 같은 문장이 두 번 보이지 않게 지번 주소를 보여 준다. 번지가 없이 도로명만 맞은 결과는
    /// `도로명`, 동·읍·면 이름만 맞은 결과는 `지역`으로 알려 준다.
    var subtitle: String {
        let road = roadAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let lot = lotAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = address
        if name == primary {
            if !road.isEmpty && !lot.isEmpty && lot != road { return lot }
            if road.isEmpty { return "지역" }
            if lot.isEmpty { return "도로명" }
        }
        return primary
    }
}

enum TripPurpose: String, Codable, CaseIterable {
    case business
    case personal
    var label: String { self == .business ? "업무용" : "개인용" }
}

enum StopKind: String, Codable {
    case place
    case home
    case company
}

/// 전송할 정차지 한 곳(경유지 또는 최종 목적지).
struct StopDraft: Identifiable, Equatable, Codable {
    var id = UUID()
    var place: DestinationPlace
    var kind: StopKind = .place
    /// 거래처 여부(구버전 저장값 호환용). 업무용 토글과 함께 맞춘다.
    var isClient: Bool = false
    var clientName: String = ""
    /// 업무용 토글(0.7.147). 기본은 꺼짐=개인용이고, 업무용일 때만 켠다.
    /// 구버전 저장값에는 없을 수 있어 옵셔널이다. nil이면 거래처였던 장소만 켜진 것으로 본다.
    var isBusiness: Bool? = nil
    /// 카카오 추천경로에서 자동 등록한 경유지인지(0.7.157). 업무용 토글과 무관하게
    /// 업체명으로 기록하지 않고, 경로를 따라가기 위한 지점으로만 쓴다.
    var isAutoRouteWaypoint: Bool? = nil
    /// 분기를 결정하는 자동 경유지만 별도 도착 반경을 저장한다(기존 저장값 호환).
    var branchSwitchRadiusM: Double? = nil
    /// Optional private approach geometry from verified automatic-route planning.
    var branchHandoffCorridor: BranchHandoffCorridor? = nil
    /// 0.8.59: `via`로만 승인된 핀은 자동 전환(단일 destination 전송) 전에 네이버 단독
    /// `destination` 교차검증을 통과해야 한다. false면 자동 전환만 끄고 전체 경유지
    /// 일괄 전송(수동)으로 보낸다. nil/true는 기존 동작(자동 전환 허용).
    var autoSwitchAllowed: Bool? = nil

    var businessOn: Bool { isBusiness ?? (kind == .place && isClient) }
    /// 업무용으로 켠 장소만 차계부 거래처 칸에 업체명이 들어간다.
    /// 끈 경유지는 별도 표기 없이, 업무 경로면 거리만 포함된다(단순 경유).
    var effectiveIsClient: Bool { kind == .place && businessOn }

    mutating func setBusiness(_ on: Bool) {
        isBusiness = on
        isClient = on && kind == .place
        if on, kind == .place,
           clientName.trimmingCharacters(in: .whitespaces).isEmpty {
            clientName = place.name
        }
    }
    var effectiveClientName: String {
        guard effectiveIsClient else { return "" }
        let trimmed = clientName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? place.name : trimmed
    }
}

/// 전송 기록 한 건. 차계부 연동 규칙을 그대로 담는다.
/// - 업무용만 차계부 기록 대상이다.
/// - 거래처만 이름이 기록되고, 단순 경유는 거리만 포함된다.
/// - 집/회사는 거래처 칸에 들어가지 않는다.
/// - stopIndex/stopCount로 경유지 순서를 복원할 수 있다.
struct SendRecord: Identifiable, Codable {
    var id = UUID()
    var groupId: UUID
    var sentAt: Date
    var stopIndex: Int          // 0부터. 마지막이 최종 목적지
    var stopCount: Int
    var isWaypoint: Bool
    var autoSwitch: Bool
    var purpose: TripPurpose
    var kind: StopKind
    var placeName: String
    var roadAddress: String
    var lotAddress: String
    var latitude: Double
    var longitude: Double
    var isClient: Bool
    var clientName: String
    /// 내비 모드(KNNaviView) 안에서 직접 고른 목적지·경유지인지(0.7.118).
    /// 앱 내비(KNSDK)가 경로의 기준인 기록. 차량 전송 여부와 별개로
    /// 차 목적지와 어긋나도 앱 길안내·주행기록 연결을 지우지 않는다.
    var naviPicked: Bool? = nil
    /// 카카오 추천경로에서 자동으로 잡은 경유지인지(0.8.4). 최근 전송 목록에서는 뺀다.
    /// 구버전 저장 기록에는 없을 수 있어 옵셔널이다.
    var isAutoRouteWaypoint: Bool? = nil
    /// 차에서 직접 지정한 목적지를 자동 수신해 만든 안내인지(0.8.9).
    /// 사용자가 직접 보낸 기록처럼 최근 전송·차계부 연결에 섞이지 않게 이 표시로 가른다.
    var isCarAuto: Bool? = nil

    /// 차계부에 기록되는가 (업무용만).
    var logbookIncluded: Bool { purpose == .business }
    /// 차계부 거래처 칸에 들어가는 이름. 거래처가 아니면 빈칸.
    var logbookClientName: String {
        guard logbookIncluded, kind == .place, isClient else { return "" }
        return clientName
    }
    var address: String { roadAddress.isEmpty ? lotAddress : roadAddress }
    var place: DestinationPlace {
        DestinationPlace(name: placeName, roadAddress: roadAddress,
                         lotAddress: lotAddress, latitude: latitude, longitude: longitude)
    }
}

/// 목적지 이름 대조용 정규화(0.8.9).
/// 차 목적지(`routeDestination`)와 앱 목적지 이름을 느슨하게 맞출 때(대시보드의 불일치 판정,
/// 차 목적지 자동 수신의 저장된 장소 대조) 같은 규칙을 쓰도록 한곳에 둔다.
enum PlaceNameNormalizer {
    /// 표기 차이를 걷어 낸 목적지 이름. 괄호 안은 지우고 공백·가운뎃점·마침표를 없앤다.
    static func normalized(_ text: String) -> String {
        var result = ""
        var depth = 0
        for ch in text.lowercased() {
            if ch == "(" || ch == "[" || ch == "{" { depth += 1; continue }
            if ch == ")" || ch == "]" || ch == "}" { depth = max(0, depth - 1); continue }
            if depth > 0 { continue }
            if ch.isWhitespace || "·.,-/\\'".contains(ch) { continue }
            result.append(ch)
        }
        return result
    }

    /// 띄어쓰기·구두점으로 나눈 두 글자 이상 단어.
    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace || "·,./()[]{}\"'".contains($0) })
            .map(String.init)
            .filter { $0.count >= 2 }
    }
}

enum KakaoPlaceSearch {
    private struct Response: Decodable {
        struct Document: Decodable {
            var place_name: String
            var id: String?
            var category_name: String?
            var category_group_code: String?
            var road_address_name: String
            var address_name: String
            var x: String
            var y: String
        }
        var documents: [Document]
    }

    private struct SearchHit {
        let place: DestinationPlace
        var providerID: String? = nil
        var group: String = ""
        var category: String = ""
        var isAddress: Bool = false
        var rankCandidate: PlaceSearchRanking.Candidate {
            .init(name: place.name, address: place.roadAddress + " " + place.lotAddress,
                  group: group, category: category, isAddress: isAddress)
        }
    }

    /// 주소 검색 결과 최대 개수.
    private static let addressHitLimit = 5

    /// Kakao Local 키워드 검색 + 주소(도로명·지번) 검색(0.7.152).
    /// 키워드 결과는 페이지당 최대 15개라 2페이지를 모아 최대 30개를 일치도(정확도)순으로 돌려주고,
    /// 주소 검색 결과는 가장 직접적인 일치라 앞쪽에 둔다. 같은 자리(좌표)의 결과는 하나만 남긴다.
    static func search(keyword: String, apiKey: String, near: (lat: Double, lon: Double)?,
                       prioritizeIntent: Bool = false) async throws -> [DestinationPlace] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // 주소 검색은 키워드 검색과 동시에 보낸다. 실패해도 키워드 결과는 그대로 쓴다.
        async let addressResult = addressHits(address: trimmed, apiKey: apiKey)
        var hits: [SearchHit] = []
        for page in 1...2 {
            let places = try await fetchPage(keyword: trimmed, apiKey: apiKey, near: near, page: page)
            hits.append(contentsOf: places)
            if places.count < 15 { break }
        }
        let addressPlaces = await addressResult
        if prioritizeIntent {
            let intent = PlaceSearchRanking.intent(for: trimmed)
            // 지하철역이 일반 검색 30개에 누락됐을 때에만 SW8 필터 1회 보완.
            if let intent, intent.station,
               !hits.contains(where: {
                   PlaceSearchRanking.categoryMatches($0.rankCandidate, intent: intent)
                       && PlaceSearchRanking.nameMatchesIntent($0.rankCandidate, intent: intent)
               }),
               let stations = try? await fetchPage(keyword: trimmed, apiKey: apiKey, near: near,
                                                  page: 1, categoryGroup: "SW8") {
                hits.append(contentsOf: stations)
            }
            return intentRanked(hits: hits, addresses: addressPlaces, query: trimmed, intent: intent)
        }
        // 차량 목적지 자동 수신·차계부 지오코딩은 기존 순서와 대조 규칙을 유지.
        let all = hits.map(\.place)

        // 같은 자리로 볼 좌표 차이(위도·경도 각각 약 5자리, 3m 안팎). 주소 결과와 키워드 결과가
        // 같은 곳을 가리키면 하나만 남긴다. 카카오가 같은 건물이라도 몇 m씩 다르게 주기도 해서
        // 반올림 대신 차이로 비교한다.
        func sameSpot(_ a: DestinationPlace, _ b: DestinationPlace) -> Bool {
            abs(a.latitude - b.latitude) < 0.00003 && abs(a.longitude - b.longitude) < 0.00003
        }
        var merged: [DestinationPlace] = []
        // 주소 검색 결과를 맨 앞에 둔다. 이름·좌표가 같은 결과는 하나만 남긴다.
        for place in addressPlaces {
            if merged.contains(where: { $0.id == place.id || sameSpot($0, place) }) { continue }
            merged.append(place)
        }

        // 키워드 결과: 기존처럼 id 중복을 빼고, 주소 결과와 같은 자리면 주소 결과만 남긴다.
        // 일치도순: 이름 정확 일치 > 검색어로 시작 > 이름에 포함 > 주소만 매칭.
        // 같은 등급에서는 짧은 이름 우선, 그 다음 카카오 정확도 순서 유지.
        // 거리순 정렬은 하지 않는다(거리 표시는 화면에서만).
        var seen = Set<String>()
        var unique: [DestinationPlace] = []
        for place in all {
            if merged.contains(where: { sameSpot($0, place) }) { continue }
            if seen.insert(place.id).inserted { unique.append(place) }
        }
        let query = trimmed.replacingOccurrences(of: " ", with: "")
        func rank(_ place: DestinationPlace) -> Int {
            let name = place.name.replacingOccurrences(of: " ", with: "")
            if name == query { return 0 }
            if name.hasPrefix(query) { return 1 }
            if name.contains(query) { return 2 }
            let address = (place.roadAddress + place.lotAddress)
                .replacingOccurrences(of: " ", with: "")
            if address.contains(query) { return 3 }
            return 4
        }
        let sorted = unique.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            if ra != rb { return ra < rb }
            if a.element.name.count != b.element.name.count {
                return a.element.name.count < b.element.name.count
            }
            return a.offset < b.offset
        }.map(\.element)
        let remaining = max(30 - merged.count, 0)
        return merged + Array(sorted.prefix(remaining))
    }

    /// 수동 검색 화면용: 실제 장소의 분류·이름 일치를 함께 고려한 후 중복 제거.
    /// 동일 건물의 서로 다른 영업장은 제거하지 않고 주소와 장소가 겹칠 때만 우선순위에 맞게 정리한다.
    private static func intentRanked(hits: [SearchHit], addresses: [DestinationPlace], query: String,
                                     intent: PlaceSearchRanking.Intent?) -> [DestinationPlace] {
        let candidates = hits + addresses.map { SearchHit(place: $0, isAddress: true) }
        let ordered = candidates.enumerated().map { index, hit in
            (index: index, hit: hit,
             score: PlaceSearchRanking.rank(hit.rankCandidate, query: query, intent: intent))
        }.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            // 같은 점수라면 카카오 정확도 순서를 존중한다.
            return lhs.index < rhs.index
        }
        var result: [SearchHit] = []
        for entry in ordered {
            let hit = entry.hit
            let duplicate = result.contains { prior in
                if let id = hit.providerID, !id.isEmpty, id == prior.providerID { return true }
                let close = abs(hit.place.latitude - prior.place.latitude) < 0.00003
                         && abs(hit.place.longitude - prior.place.longitude) < 0.00003
                guard close else { return false }
                return hit.isAddress || prior.isAddress ||
                    PlaceSearchRanking.normalize(hit.place.name) == PlaceSearchRanking.normalize(prior.place.name)
            }
            if !duplicate { result.append(hit) }
            if result.count == 30 { break }
        }
        return result.map(\.place)
    }

    /// 주소 검색 결과를 앞쪽에 섞기 위한 도우미. 주소 검색이 실패(HTTP 오류·시간 초과 등)해도
    /// 전체 검색은 키워드 결과로 계속되도록 오류를 삼키고 빈 배열을 돌려준다.
    private static func addressHits(address: String, apiKey: String) async -> [DestinationPlace] {
        guard !address.isEmpty else { return [] }
        do {
            return try await searchAddresses(address: address, apiKey: apiKey, limit: addressHitLimit)
        } catch {
            return []
        }
    }

    private struct AddressResponse: Decodable {
        struct Document: Decodable {
            struct Address: Decodable { var address_name: String }
            var address_name: String
            var x: String
            var y: String
            var address: Address?
            var road_address: Address?
        }
        var documents: [Document]
    }

    /// Kakao Local 주소 검색(도로명·지번 모두). 검색어가 주소일 때 후보를 최대 limit개 돌려준다.
    /// 응답 문서에 도로명 주소가 있으면 이름·도로명 주소로 쓰고, 없으면 지번 주소를 쓴다.
    /// 지번 주소만 있는 문서도 지번 주소를 이름으로 보여 준다.
    static func searchAddresses(address: String, apiKey: String, limit: Int = 5,
                                timeout: TimeInterval = 6) async throws -> [DestinationPlace] {
        var components = URLComponents(string: "https://dapi.kakao.com/v2/local/search/address.json")!
        components.queryItems = [
            URLQueryItem(name: "query", value: address),
            URLQueryItem(name: "size", value: String(max(1, min(limit, 30)))),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("KakaoAK \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = timeout
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let detail = ProviderDiagnostics.http((response as? HTTPURLResponse)?.statusCode, kakaoData: data)
            throw NSError(domain: "KakaoAddressSearch", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "카카오 주소 검색 실패 · \(detail)"])
        }
        let decoded = try JSONDecoder().decode(AddressResponse.self, from: data)
        return decoded.documents.compactMap { doc in
            guard let lat = Double(doc.y), let lon = Double(doc.x) else { return nil }
            let road = doc.road_address?.address_name ?? ""
            let lot = doc.address?.address_name ?? (road.isEmpty ? doc.address_name : "")
            let name = road.isEmpty ? lot : road
            guard !name.isEmpty else { return nil }
            return DestinationPlace(
                name: name,
                roadAddress: road,
                lotAddress: lot,
                latitude: lat, longitude: lon)
        }
    }

    /// Kakao Local 주소 검색으로 주소 한 줄을 좌표로 바꾼다.
    /// 집처럼 좌표를 모르는 장소도 주소만 입력하면 쓸 수 있게 한다.
    static func geocode(address: String, apiKey: String) async throws -> DestinationPlace {
        let places = try await searchAddresses(address: address, apiKey: apiKey, limit: 1)
        guard let first = places.first else {
            throw NSError(domain: "KakaoAddressSearch", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "주소를 찾지 못했어요. 도로명주소를 정확히 입력하세요"])
        }
        return first
    }

    private struct CoordAddressResponse: Decodable {
        struct Document: Decodable {
            struct Address: Decodable { var address_name: String }
            var road_address: Address?
            var address: Address?
        }
        var documents: [Document]
    }

    /// 좌표를 주소로 바꾼다. 좌표만 남은 구간의 추정 표시에 쓴다.
    static func reverseAddress(latitude: Double, longitude: Double, apiKey: String) async throws -> String {
        var components = URLComponents(string: "https://dapi.kakao.com/v2/local/geo/coord2address.json")!
        components.queryItems = [
            URLQueryItem(name: "x", value: String(longitude)),
            URLQueryItem(name: "y", value: String(latitude)),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("KakaoAK \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let detail = ProviderDiagnostics.http((response as? HTTPURLResponse)?.statusCode, kakaoData: data)
            throw NSError(domain: "KakaoCoordAddress", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "카카오 주소 변환 실패 · \(detail)"])
        }
        let decoded = try JSONDecoder().decode(CoordAddressResponse.self, from: data)
        guard let doc = decoded.documents.first,
              let name = doc.road_address?.address_name ?? doc.address?.address_name else {
            throw NSError(domain: "KakaoCoordAddress", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "주소를 찾지 못했어요"])
        }
        return name
    }

    private static func fetchPage(keyword: String, apiKey: String, near: (lat: Double, lon: Double)?,
                                  page: Int, categoryGroup: String? = nil) async throws -> [SearchHit] {
        var components = URLComponents(string: "https://dapi.kakao.com/v2/local/search/keyword.json")!
        var items = [
            URLQueryItem(name: "query", value: keyword),
            URLQueryItem(name: "size", value: "15"),
            URLQueryItem(name: "page", value: String(page)),
        ]
        if let near {
            items.append(URLQueryItem(name: "x", value: String(near.lon)))
            items.append(URLQueryItem(name: "y", value: String(near.lat)))
            items.append(URLQueryItem(name: "sort", value: "accuracy"))
        }
        if let categoryGroup {
            items.append(URLQueryItem(name: "category_group_code", value: categoryGroup))
        }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.setValue("KakaoAK \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let detail = ProviderDiagnostics.http((response as? HTTPURLResponse)?.statusCode, kakaoData: data)
            throw NSError(domain: "KakaoPlaceSearch", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "카카오 검색 실패 · \(detail)"])
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        return decoded.documents.compactMap { doc in
            guard let lat = Double(doc.y), let lon = Double(doc.x) else { return nil }
            let place = DestinationPlace(name: doc.place_name, roadAddress: doc.road_address_name,
                                         lotAddress: doc.address_name, latitude: lat, longitude: lon)
            return SearchHit(place: place, providerID: doc.id,
                             group: doc.category_group_code ?? "", category: doc.category_name ?? "")
        }
    }
}

/// CarServer.Action protobuf를 직접 인코딩한다.
/// vendored proto에는 내비게이션 필드가 없어서 wire format으로 만든다.
/// - VehicleAction.navigationWaypointsRequest = field 90
///   { 1: waypoints(string) }
/// 실차 검증된 목적지 전송 형식은 field 90의 `location:위도|경도|encodeURIComponent(이름)` 하나다.
enum NavigationActionEncoder {
    /// NavigationWaypointsRequest(field 90).
    /// proto는 `string waypoints = 1` 한 칸이고, 항목은 쉼표로 이어 붙인 한 문자열이다.
    /// (`"location:위도|경도|이름"` — 마지막 항목이 최종 목적지, 앞은 경유지)
    /// 예전처럼 항목마다 field 1을 따로 실으면 같은 필드가 여러 번 나가 마지막 항목만 남는다.
    /// 0.7.111부터 경유지 자동 전환이 꺼져 있을 때는 경유지+최종 목적지 전체를
    /// 이렇게 한 문자열에 담아 한 번에 보낸다(TeslaBLEService.sendDestinations).
    static func waypoints(_ entries: [String]) -> Data {
        let values = entries
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var inner = Data()
        if !values.isEmpty { inner.append(stringField(1, values.joined(separator: ","))) }
        return action(vehicleActionField: 90, inner: inner)
    }

    /// 실차에서 확인한 field 90 `location:` 형식(2026-12-18).
    /// `location:<위도>|<경도>|<퍼센트 인코딩한 이름>` — 이름이 없으면 좌표만 쓴다.
    /// trip_plan_options(field 2)·order 필드는 싣지 않는다.
    static func waypointsLocation(name: String, latitude: Double, longitude: Double) -> Data {
        waypoints([locationString(name: name, latitude: latitude, longitude: longitude)])
    }

    /// `location:위도|경도|이름` 문자열. 이름은 JS `encodeURIComponent`와 같은 규칙으로 인코딩한다.
    /// (`CharacterSet.alphanumerics`는 한글을 남기므로 쓰지 않는다)
    static func locationString(name: String, latitude: Double, longitude: Double) -> String {
        var value = "location:\(latitude)|\(longitude)"
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: uriComponentAllowed) {
            value += "|\(encoded)"
        }
        return value
    }

    /// JS `encodeURIComponent`가 인코딩하지 않는 문자들. 한글·공백·`|`·`,`는 모두 인코딩된다.
    static let uriComponentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    private static func action(vehicleActionField: UInt64, inner: Data) -> Data {
        var action = Data()
        action.append(lengthDelimitedField(2, lengthDelimitedField(vehicleActionField, inner)))
        return action
    }

    private static func varint(_ value: UInt64) -> Data {
        var value = value
        var out = Data()
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value > 0 { byte |= 0x80 }
            out.append(byte)
        } while value > 0
        return out
    }

    private static func tag(_ field: UInt64, _ wireType: UInt64) -> Data {
        varint((field << 3) | wireType)
    }

    private static func lengthDelimitedField(_ field: UInt64, _ payload: Data) -> Data {
        tag(field, 2) + varint(UInt64(payload.count)) + payload
    }

    private static func stringField(_ field: UInt64, _ value: String) -> Data {
        lengthDelimitedField(field, Data(value.utf8))
    }
}

// MARK: - 목적지 탭 (시안 1: 검색 · 집/회사 · 업무/거래처 · 검색 결과)

/// 출근/퇴근 경로 프리셋(0.7.136). 회사 버튼은 출근 경로(0.7.137), 집 버튼은 퇴근 경로(0.7.150)를
/// 빠르게 두 번 눌러 연다. 경유지는 최대 두 곳까지 순서대로 저장하고(0.7.151), 전송할 때 최종 목적지는
/// 방향에 따라 항상 회사 또는 집, 경유지 자동 전환은 항상 켜짐이며 전환 거리는 1~5km 슬라이더로 정한다(0.7.154).
struct CommuteRoutePreset: Codable, Equatable {
    /// 저장할 수 있는 경유지 최대 개수(0.7.151).
    static let maxWaypoints = 2
    /// 즐겨찾기 자동 전환 거리 범위(km): 1~5km, 0.5km 간격(0.7.154).
    static let autoSwitchKmRange: ClosedRange<Double> = 1.0...5.0
    static let defaultAutoSwitchKm: Double = 2.0
    var waypoints: [StopDraft]
    /// 출근 즐겨찾기는 항상 개인용으로 고정한다(0.7.138).
    /// 기존 JSON에 업무용이 저장돼 있어도 읽을 때 개인용으로 취급한다.
    var purpose: TripPurpose
    /// 자동 전환 거리(km). 기본 2km이고 1~5km 범위로 클램핑한다(0.7.154).
    var autoSwitchKm: Double

    init(waypoints: [StopDraft], purpose: TripPurpose = .personal, autoSwitchKm: Double = 2.0) {
        self.waypoints = Self.sanitize(waypoints)
        self.purpose = .personal
        self.autoSwitchKm = Self.clampAutoSwitchKm(autoSwitchKm)
    }

    /// 1~5km 범위로 맞추고 0.5km 간격으로 반올림한다(0.7.154).
    static func clampAutoSwitchKm(_ km: Double) -> Double {
        let value = km.isFinite ? km : defaultAutoSwitchKm
        let snapped = (value * 2).rounded() / 2
        return min(max(snapped, autoSwitchKmRange.lowerBound), autoSwitchKmRange.upperBound)
    }

    /// 경유지 한 곳만 넘기던 기존 호출 호환용(0.7.151).
    init(waypoint: StopDraft, purpose: TripPurpose = .personal) {
        self.init(waypoints: [waypoint], purpose: purpose)
    }

    /// 거래처·단순 경유 구분을 없앴으므로 경유지는 단순 경유로 정리하고 최대 두 곳만 남긴다.
    private static func sanitize(_ list: [StopDraft]) -> [StopDraft] {
        list.prefix(maxWaypoints).map { stop in
            var normalized = stop
            normalized.isBusiness = false
            normalized.isClient = false
            normalized.clientName = ""
            return normalized
        }
    }

    enum CodingKeys: String, CodingKey {
        case waypoints, waypoint, purpose, autoSwitchKm
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 0.7.151부터 `waypoints` 배열로 저장한다. 기존 저장값(단일 `waypoint` 키)은
        // 한 곳짜리 배열로 읽어 기존 출근/퇴근 프리셋이 사라지지 않게 한다.
        var decoded: [StopDraft] = []
        if let list = try container.decodeIfPresent([StopDraft].self, forKey: .waypoints) {
            decoded = list
        } else if let single = try container.decodeIfPresent(StopDraft.self, forKey: .waypoint) {
            decoded = [single]
        }
        let sanitized = Self.sanitize(decoded)
        guard !sanitized.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .waypoints, in: container,
                                                   debugDescription: "저장된 경유지가 없습니다")
        }
        waypoints = sanitized
        // 기존에 `.business`로 저장된 JSON이 있어도 출근 즐겨찾기는 개인용으로 취급한다(0.7.138).
        purpose = .personal
        // 0.7.154부터 저장된 전환 거리를 그대로 읽는다. 키가 없거나 범위 밖 값이면 기본 2km·1~5km로 맞춘다.
        let savedKm = try container.decodeIfPresent(Double.self, forKey: .autoSwitchKm) ?? Self.defaultAutoSwitchKm
        autoSwitchKm = Self.clampAutoSwitchKm(savedKm)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.sanitize(waypoints), forKey: .waypoints)
        try container.encode(purpose, forKey: .purpose)
        try container.encode(autoSwitchKm, forKey: .autoSwitchKm)
    }
}

/// 출근(회사) / 퇴근(집) 방향별로 문구·최종 목적지·아이콘을 고른다(0.7.150).
/// 경유지 최대 두 곳 + 최종 목적지(회사/집) + 1~5km 자동 전환 거리 규칙은 두 방향이 같다.
enum CommuteDirection: String, Identifiable {
    case toWork
    case toHome

    var id: String { rawValue }

    /// 최종 목적지의 StopKind.
    var kind: StopKind { self == .toWork ? .company : .home }

    var title: String { self == .toWork ? "출근 경로" : "퇴근 경로" }

    var subtitle: String {
        self == .toWork ? "경유지 최대 두 곳을 거쳐 회사로 가요 · 자동 전환 거리 설정"
                        : "경유지 최대 두 곳을 거쳐 집으로 가요 · 자동 전환 거리 설정"
    }

    var sendButtonTitle: String { self == .toWork ? "출근 경로 전송" : "퇴근 경로 전송" }
    var saveButtonTitle: String { self == .toWork ? "출근 경로 저장" : "퇴근 경로 저장" }
    var searchPlaceholder: String { self == .toWork ? "출근 경유지 검색" : "퇴근 경유지 검색" }

    var finalLabel: String { self == .toWork ? "회사" : "집" }
    var finalIcon: String { self == .toWork ? "building.2.fill" : "house.fill" }

    var missingAddressHint: String {
        self == .toWork ? "회사 주소가 설정돼 있어야 전송할 수 있어요"
                        : "집 주소가 설정돼 있어야 전송할 수 있어요"
    }

    var doubleTapHint: String { self == .toWork ? "두 번 누르면 출근 경로" : "두 번 누르면 퇴근 경로" }
}

/// 경유지 카드의 화면 좌표(같은 목록 좌표계 기준)를 모아 드래그 순서 변경에 쓴다(0.7.144).
private struct WaypointCardFrameKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// 출퇴근 프리셋 JSON 디코드 캐시. 집/회사 카드가 렌더마다 프리셋 유무를 확인하므로,
/// 저장된 JSON 문자열이 바뀔 때만 다시 디코드한다. 참조 타입이라 뷰 본문에서
/// 갱신해도 SwiftUI 상태 변경으로 취급되지 않는다.
private final class CommutePresetDecodeCache {
    var workJSON: String?
    var workPreset: CommuteRoutePreset?
    var homeJSON: String?
    var homePreset: CommuteRoutePreset?
}

struct DestinationView: View {
    @EnvironmentObject var model: AppModel
    @State private var keyword = ""
    /// 경유지 순서 드래그 상태(0.7.144).
    @State private var draggingWaypointID: UUID?
    @State private var draggingWaypointTranslation: CGFloat = 0
    @State private var waypointFrames: [UUID: CGRect] = [:]
    @State private var dragStartFrames: [UUID: CGRect] = [:]
    private static let waypointDragSpace = "destination-waypoints"
    /// 최근 전송에서 고른 장소를 바로 확인할 수 있게 스크롤할 맨 위 앵커 id.
    private static let destinationTopID = "destinationTop"
    @State private var results: [DestinationPlace] = []
    @State private var searching = false
    @State private var finalStop: StopDraft?
    @State private var waypoints: [StopDraft] = []
    @State private var autoSwitch = true
    /// 경유지 자동 전환 거리(km). 설정에 저장해 다음 경로에도 이어진다(2~10km).
    @AppStorage(DriveSettingsKey.waypointAutoSwitchKm) private var autoSwitchKm = 2.0
    /// 카카오 추천경로 경유지 자동 등록(0.7.157). 켜면 전송 전에 추천경로 중간 지점을
    /// 경유지로 끼워 넣고 자동 전환으로 보낸다. 키가 없으면 기본으로 켜 둔다(이미 저장한 값은 그대로).
    @AppStorage(DriveSettingsKey.autoRouteWaypoints) private var autoRouteWaypoints = true
    @State private var planningAutoRoute = false
    @State private var locatingRouteOrigin = false
    /// 추천경로 확인 팝업에 띄울 추천경로 계획(0.7.158). 확인 후 전송한다.
    @State private var pendingRoutePlan: PendingRoutePlan?
    /// 추천경로 자동 등록을 건너뛴 이유를 한 줄로 알려 주는 토스트(0.7.160).
    @State private var routeToast: String?
    @State private var routeToastSeq = 0
    @State private var addingWaypoint = false
    @State private var showSearchResults = false
    @State private var scrollRequest: String?
    @State private var highlightedWaypointID: UUID?
    /// 현재 최종 목적지를 한 번만 자동으로 채웠는지. 해제하면 다시 채우지 않는다.
    @State private var didPrefillFinalStop = false
    @FocusState private var searchFocused: Bool
    /// 열려 있는 경로 시트의 방향(출근/퇴근). nil이면 닫힘(0.7.150).
    @State private var commuteDirection: CommuteDirection?
    /// 집·회사 버튼 빠른 더블 탭 판정용(0.7.137): 버튼별 마지막 첫 탭 시각과 예약된 원탭 동작.
    @State private var lastTapAt: [StopKind: Date] = [:]
    @State private var pendingTap: [StopKind: DispatchWorkItem] = [:]
    /// 출근 경로 프리셋(기존 키 유지 — 저장된 출근 프리셋 보존).
    @AppStorage("commuteRoutePresetJSON") private var commutePresetJSON = ""
    /// 퇴근 경로 프리셋(0.7.150).
    @AppStorage("commuteRoutePresetHomeJSON") private var commutePresetHomeJSON = ""
    @State private var presetDecodeCache = CommutePresetDecodeCache()
    /// 경로 옵션(카카오 추천경로·경유지 자동 전환·전환 거리)을 펼쳤는지. 평소에는 한 줄로 접어 둔다.
    @State private var routeOptionsExpanded = false
    /// 최근 전송을 3개보다 더 보여 주는지. 평소에는 3개만 보여 준다.
    @State private var recentExpanded = false

    private func commutePreset(for direction: CommuteDirection) -> CommuteRoutePreset? {
        let text = direction == .toWork ? commutePresetJSON : commutePresetHomeJSON
        // 렌더마다 JSON을 다시 디코드하지 않도록, 문자열이 같으면 캐시를 쓴다.
        if direction == .toWork, presetDecodeCache.workJSON == text {
            return presetDecodeCache.workPreset
        }
        if direction == .toHome, presetDecodeCache.homeJSON == text {
            return presetDecodeCache.homePreset
        }
        let preset = text.data(using: .utf8).flatMap {
            try? JSONDecoder().decode(CommuteRoutePreset.self, from: $0)
        }
        if direction == .toWork {
            presetDecodeCache.workJSON = text
            presetDecodeCache.workPreset = preset
        } else {
            presetDecodeCache.homeJSON = text
            presetDecodeCache.homePreset = preset
        }
        return preset
    }

    private func saveCommutePreset(_ preset: CommuteRoutePreset, for direction: CommuteDirection) {
        guard let data = try? JSONEncoder().encode(preset),
              let text = String(data: data, encoding: .utf8) else { return }
        if direction == .toWork { commutePresetJSON = text } else { commutePresetHomeJSON = text }
    }

    private func clearCommutePreset(for direction: CommuteDirection) {
        if direction == .toWork { commutePresetJSON = "" } else { commutePresetHomeJSON = "" }
    }

    /// 최하단에 고정 표시하는 경로 요약.
    private var routeSummaryText: String? {
        guard let finalStop else { return nil }
        if waypoints.isEmpty {
            return "목적지: \(finalStop.place.name)"
        }
        var parts = waypoints.enumerated().map { index, stop in
            waypoints.count == 1
                ? "경유지: \(stop.place.name)"
                : "경유지 \(index + 1): \(stop.place.name)"
        }
        parts.append("목적지: \(finalStop.place.name)")
        return parts.joined(separator: " → ")
    }

    private var hasSearchKey: Bool {
        !model.kakaoKey.isEmpty
    }

    private var searchEnabled: Bool {
        !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasSearchKey && !searching
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        DriveScreenHeader(title: "목적지", subtitle: "검색해서 차량으로 바로 전송해요")
                            .id(Self.destinationTopID)
                        if model.hasActiveRoute {
                            activeRouteCard
                        }
                        searchCard
                            .id("search")
                        homeCompanyRow
                        selectedStopBlock
                        waypointCards
                        searchResultsSection
                        sendSection
                        recentSection
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                    .animation(.easeInOut(duration: 0.22), value: waypoints.count)
                    .animation(.easeInOut(duration: 0.22), value: finalStop?.id)
                }
                // 핸들을 끌어 경유지 순서를 바꾸는 동안에는 스크롤이 같이 움직이지 않게 막는다(0.7.144).
                .scrollDisabled(draggingWaypointID != nil)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: scrollRequest) { target in
                    guard let target else { return }
                    // 맨 위 앵커는 화면 맨 위에 붙이고, 검색 결과·경유지 카드는 가운데로 스크롤한다.
                    let anchor: UnitPoint = target == Self.destinationTopID ? .top : .center
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(target, anchor: anchor)
                        }
                        scrollRequest = nil
                    }
                }
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { routeSummaryBar }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $commuteDirection) { direction in
                CommuteRouteSheet(
                    direction: direction,
                    preset: commutePreset(for: direction),
                    onSave: { preset in saveCommutePreset(preset, for: direction) },
                    onDelete: { clearCommutePreset(for: direction) },
                    onLoad: { preset in loadCommutePreset(preset, direction: direction, send: false) },
                    onSend: { preset in loadCommutePreset(preset, direction: direction, send: true) }
                )
                .environmentObject(model)
                .presentationDetents([.large])
            }
            .sheet(item: $pendingRoutePlan) { pending in
                RouteCompareSheet(pending: pending,
                                  nativeAppKey: model.kakaoNativeKey,
                                  naverClientID: model.naverClientID,
                                  vehicleConnected: vehicleConnected,
                                  isSendingDestination: model.isSendingDestination,
                                  onSend: { option in
                    sendPreview(pending, option: option, includeAutomatic: true)
                },
                                  onSendWithoutAuto: { option in
                    sendPreview(pending, option: option, includeAutomatic: false)
                },
                                  onCancel: {
                    pendingRoutePlan = nil
                })
                .presentationDetents([.large])
            }
            .onAppear {
                model.startLocationForDestination()
                // 목적지 하나로 주행 중이면 지금 가는 곳을 최종 목적지로 채워 둔다.
                // 경유지만 검색해 추가하고 "경유지부터 전송"을 누르면,
                // 경유지에서 설정한 거리 전에 최종 목적지로 자동 전환된다.
                if !didPrefillFinalStop, finalStop == nil,
                   let current = model.currentFinalStopForWaypoint() {
                    finalStop = current.stop
                    didPrefillFinalStop = true
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .overlay(alignment: .top) {
            routeToastBanner
        }
        .animation(.easeInOut(duration: 0.2), value: routeToast)
    }

    // MARK: - 진행 중 경로

    private var activeRouteCard: some View {
        DriveCard(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
                Text("진행 중 경로")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
            }
            Text(model.activeRouteText)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
            DrivePrimaryButton(title: model.activeRouteIsBatch ? "다음 목적지로 전환" : "다음 목적지 전송",
                               tint: DriveTheme.blue,
                               enabled: !model.isSendingDestination) {
                model.sendNextStop()
            }
            DriveTextButton(title: "경로 취소", tint: DriveTheme.red) {
                model.cancelRoute()
            }
        }
    }

    // MARK: - 검색

    private var searchCard: some View {
        DriveCard(spacing: 10) {
            if addingWaypoint {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                    Text("경유지 추가 중 — 검색해서 경유지를 선택하세요")
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DriveTheme.blue)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DriveTheme.textTertiary)
                    TextField(addingWaypoint ? "경유지 검색" : "장소·주소 검색", text: $keyword)
                        .focused($searchFocused)
                        .autocorrectionDisabled()
                        .font(.system(size: 15))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .tint(DriveTheme.blue)
                        .submitLabel(.search)
                        .onSubmit { runSearch() }
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                            results = []
                            showSearchResults = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(DriveTheme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(DriveTheme.field)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                Button {
                    runSearch()
                } label: {
                    Text(searching ? "검색 중" : "검색")
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1)
                        .foregroundStyle(searchEnabled ? Color.white : DriveTheme.textTertiary)
                        .padding(.horizontal, 14)
                        .frame(height: 48)
                        .background(searchEnabled ? DriveTheme.blue : DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!searchEnabled)
            }
            if !hasSearchKey {
                Text("설정에서 카카오 REST 키를 먼저 넣어 주세요")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
            if waypoints.count < 5 {
                Button {
                    toggleAddingWaypoint()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: addingWaypoint ? "xmark.circle.fill" : "plus.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text(addingWaypoint ? "경유지 추가 취소" : "경유지 추가 (최대 5개)")
                            .font(.system(size: 13, weight: .bold))
                    }
                    // 기본 상태는 "목적지 전송" 버튼과 같은 파란색 배경 + 흰색 글씨(0.7.115).
                    // 경유지 추가 중(취소)에는 카드 배경에 테두리로 구분한다.
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(addingWaypoint ? DriveTheme.cardRaised : DriveTheme.blue)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(addingWaypoint ? DriveTheme.stroke : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func runSearch() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, hasSearchKey, !searching else { return }
        searchFocused = false
        searching = true
        Task {
            let found = await model.searchPlaces(keyword: trimmed)
            results = found
            searching = false
            showSearchResults = !found.isEmpty
            if !found.isEmpty {
                scrollRequest = "results"
            }
        }
    }

    // MARK: - 집/회사

    private var homeCompanyRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                homeCompanyCard(title: "집", icon: .home, kind: .home, enabled: model.homePlace != nil)
                homeCompanyCard(title: "회사", icon: .company, kind: .company,
                                enabled: model.companyPlace != nil)
            }
            // 버튼 우상단 초록 점의 의미를 알려 주는 한 줄 범례.
            HStack(spacing: 5) {
                Circle()
                    .fill(DriveTheme.green)
                    .frame(width: 6, height: 6)
                Text("즐겨찾기 경로 저장됨")
                    .font(.system(size: 11))
                    .foregroundStyle(DriveTheme.textSecondary)
            }
            .padding(.leading, 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("초록 점: 즐겨찾기 경로 저장됨")
        }
    }

    /// 아이콘 + 집/회사 이름 + 더블탭 힌트를 한 카드에 놓는다.
    /// 해당 출퇴근 프리셋이 저장돼 있으면 우상단에 작은 색 점(집 초록 · 회사 파랑)을 보여 준다.
    /// 미설정이면 비활성·투명도 유지, 접근성 라벨은 "집"/"회사".
    private func homeCompanyCard(title: String, icon: DestinationIcon,
                                 kind: StopKind, enabled: Bool) -> some View {
        let selected = finalStop?.kind == kind
        let direction: CommuteDirection = kind == .company ? .toWork : .toHome
        let hasPreset = commutePreset(for: direction) != nil
        // 집·회사 모두 같은 초록 점으로 통일한다(즐겨찾기 경로가 저장돼 있음).
        let dotColor = DriveTheme.green
        let hint = direction == .toWork ? "더블탭 · 출근 경로" : "더블탭 · 퇴근 경로"
        let card = HStack(spacing: 10) {
            DestinationIconView(icon: icon, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        // 선택된 집/회사는 눌린 상태임을 알 수 있게 파란 배경·테두리로 표시한다(0.7.115).
        .background(selected ? DriveTheme.blue.opacity(0.22) : DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if hasPreset {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .padding(10)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(selected ? DriveTheme.blue : Color.clear, lineWidth: 2)
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(enabled ? 1 : 0.45)
        .accessibilityLabel(title)
        // 집·회사 모두: 한 번 누르면 선택, 0.22초 안에 빠르게 두 번 누르면 해당 방향 경로 시트
        // (회사=출근 0.7.137, 집=퇴근 0.7.150).
        // SwiftUI 기본 onTapGesture(count: 2)는 판정 대기(약 0.35초)가 길어 원탭이 굼뜨므로
        // 탭 시각과 DispatchWorkItem으로 0.22초 창을 직접 판정한다.
        return AnyView(card
            .onTapGesture { handleHomeCompanyTap(kind: kind, enabled: enabled) }
            .accessibilityHint(direction.doubleTapHint))
    }

    /// 집·회사 버튼 탭 처리: 같은 버튼에 0.22초 안에 두 번째 탭이 오면 예약된 원탭(선택)을 취소하고
    /// 바로 해당 방향 경로 시트를 연다(0.7.137 / 0.7.150). 버튼별로 상태를 따로 둬서
    /// 회사 → 집처럼 다른 버튼을 빠르게 눌러도 시트가 잘못 열리지 않는다.
    private func handleHomeCompanyTap(kind: StopKind, enabled: Bool) {
        guard enabled else { return }
        let now = Date()
        if let last = lastTapAt[kind], now.timeIntervalSince(last) <= 0.22 {
            lastTapAt[kind] = nil
            pendingTap[kind]?.cancel()
            pendingTap[kind] = nil
            commuteDirection = kind == .company ? .toWork : .toHome
            return
        }
        lastTapAt[kind] = now
        pendingTap[kind]?.cancel()
        let work = DispatchWorkItem {
            // 더블 탭으로 이미 처리됐으면 예약된 원탭은 실행하지 않는다.
            guard lastTapAt[kind] != nil else { return }
            pendingTap[kind] = nil
            lastTapAt[kind] = nil
            selectHomeCompany(kind: kind)
        }
        pendingTap[kind] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    /// 출근/퇴근 프리셋을 목적지 화면에 불러오고, send면 바로 전송한다.
    /// 최종 목적지는 방향에 따라 회사/집, 자동 전환 켜짐, 전환 거리는 프리셋에 저장된 1~5km 값(0.7.154).
    private func loadCommutePreset(_ preset: CommuteRoutePreset, direction: CommuteDirection, send: Bool) {
        let place = direction == .toWork ? model.companyPlace : model.homePlace
        guard let place else { return }
        let final = StopDraft(place: place, kind: direction.kind, isClient: false, clientName: "")
        let km = CommuteRoutePreset.clampAutoSwitchKm(preset.autoSwitchKm)
        withAnimation(.easeInOut(duration: 0.25)) {
            finalStop = final
            waypoints = preset.waypoints
            // 출근·퇴근 즐겨찾기는 업무용 토글 없이 항상 개인용이다(0.7.138).
            autoSwitch = true
            autoSwitchKm = km
            addingWaypoint = false
            showSearchResults = false
        }
        searchFocused = false
        if send {
            model.sendRoute(waypoints: preset.waypoints, final: final,
                            purpose: .personal, autoSwitch: true,
                            autoSwitchKm: km)
        }
    }

    // MARK: - 선택한 목적지 · 업무/거래처

    @ViewBuilder
    private var selectedStopBlock: some View {
        if let stop = finalStop {
            destinationSummary(stop)
            DriveCard(spacing: 8) {
                businessToggle(for: finalBinding, isWaypoint: false)
            }
        }
    }

    /// 업무용 토글 하나만 둔다(0.7.147). 기본은 꺼짐(개인용)이고,
    /// 업무용일 때만 켜서 차계부에 포함한다. 장소면 켰을 때 업체명이
    /// 차계부에 들어가고, 끈 경유지는 표기 없이 거리만 포함된다.
    @ViewBuilder
    private func businessToggle(for binding: Binding<StopDraft>, isWaypoint: Bool) -> some View {
        let stop = binding.wrappedValue
        VStack(spacing: 8) {
            DriveToggleRow(
                title: "업무용",
                subtitle: stop.businessOn
                    ? (stop.kind == .place ? "차계부에 업체명 포함" : "차계부에 포함")
                    : (isWaypoint ? "끄면 개인 경유 · 업무 경로면 거리만 포함"
                                  : "끄면 개인용 · 차계부 제외"),
                isOn: Binding(get: { binding.wrappedValue.businessOn },
                              set: { newValue in
                                  var edited = binding.wrappedValue
                                  edited.setBusiness(newValue)
                                  binding.wrappedValue = edited
                              }))
            if stop.businessOn && stop.kind == .place {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text("거래처")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(DriveTheme.textPrimary)
                        Text("(차계부에 기록)")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(DriveTheme.blue)
                    }
                    TextField("예: 거래처 이름", text: binding.clientName)
                        .autocorrectionDisabled()
                        .driveField()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func destinationSummary(_ stop: StopDraft) -> some View {
        DriveCard(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: kindIcon(stop.kind))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
                Text(kindTitle(stop.kind))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Button("해제") {
                    didPrefillFinalStop = true
                    withAnimation(.easeInOut(duration: 0.2)) { finalStop = nil }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DriveTheme.textTertiary)
                .buttonStyle(.plain)
            }
            Text(stop.place.name)
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(2)
            Text(stop.place.subtitle)
                .font(.system(size: 13))
                .foregroundStyle(DriveTheme.textSecondary)
                .lineLimit(2)
        }
    }

    private func kindIcon(_ kind: StopKind) -> String {
        switch kind {
        case .home: return "house.fill"
        case .company: return "building.2.fill"
        case .place: return "mappin"
        }
    }

    private func kindTitle(_ kind: StopKind) -> String {
        switch kind {
        case .home: return "집"
        case .company: return "회사"
        case .place: return "목적지"
        }
    }

    // MARK: - 경유지

    @ViewBuilder
    private var waypointCards: some View {
        // 0.7.144: '위로' 버튼 대신 오른쪽 드래그 핸들(≡)을 끌어 경유지 순서를 자유롭게 바꾼다.
        // 끄는 동안에는 카드를 손가락에 띄워 따라오게 하고(offset), 놓을 때 화면 좌표로
        // 새 순서를 계산해 waypoints 배열을 바꾼다. 배열 순서와 '경유지 1·2…' 번호가 바로 반영된다.
        VStack(spacing: 16) {
            ForEach(Array(waypoints.enumerated()), id: \.element.id) { index, stop in
                waypointCard(stop, index: index)
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: WaypointCardFrameKey.self,
                                value: [stop.id: proxy.frame(in: .named(Self.waypointDragSpace))])
                        }
                    )
                    .offset(y: draggingWaypointID == stop.id ? draggingWaypointTranslation : 0)
                    .scaleEffect(draggingWaypointID == stop.id ? 1.02 : 1)
                    .shadow(color: Color.black.opacity(draggingWaypointID == stop.id ? 0.45 : 0),
                            radius: draggingWaypointID == stop.id ? 14 : 0, y: 8)
                    .zIndex(draggingWaypointID == stop.id ? 2 : 0)
                    .opacity(draggingWaypointID == stop.id ? 0.96 : 1)
                    .animation(.easeInOut(duration: 0.16), value: draggingWaypointID)
                    .id("waypoint-\(stop.id.uuidString)")
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .coordinateSpace(name: Self.waypointDragSpace)
        .onPreferenceChange(WaypointCardFrameKey.self) { frames in
            waypointFrames = frames
        }
    }

    private func waypointCard(_ stop: StopDraft, index: Int) -> some View {
        DriveCard(spacing: 8) {
            HStack(spacing: 8) {
                Text("경유지 \(index + 1)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.green)
                Spacer(minLength: 8)
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(draggingWaypointID == stop.id ? DriveTheme.blue : DriveTheme.textSecondary)
                    .frame(width: 40, height: 32)
                    .contentShape(Rectangle())
                    .highPriorityGesture(waypointDragGesture(for: stop))
                    .accessibilityLabel("경유지 \(index + 1) 순서 바꾸기")
                    .accessibilityHint("끌어서 경유지 순서를 바꿉니다")
                Button("삭제") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        waypoints.removeAll { $0.id == stop.id }
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DriveTheme.red)
                .buttonStyle(.plain)
            }
            Text(stop.place.name)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(2)
            Text(stop.place.subtitle)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
                .lineLimit(2)
            businessToggle(for: stopBinding(id: stop.id), isWaypoint: true)
        }
        .overlay(
            RoundedRectangle(cornerRadius: DriveTheme.radius, style: .continuous)
                .stroke(DriveTheme.blue, lineWidth: highlightedWaypointID == stop.id ? 2 : 0)
        )
    }

    /// 드래그 핸들의 순서 변경 제스처. 카드 높이가 달라도(거래처 선택 줄 유무)
    /// 각 카드 중심(midY)과 손가락 위치를 비교해 놓을 위치를 정한다.
    private func waypointDragGesture(for stop: StopDraft) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.waypointDragSpace))
            .onChanged { value in
                if draggingWaypointID != stop.id {
                    guard draggingWaypointID == nil else { return }
                    draggingWaypointID = stop.id
                    dragStartFrames = waypointFrames
                    draggingWaypointTranslation = 0
                }
                draggingWaypointTranslation = value.translation.height
            }
            .onEnded { value in
                guard draggingWaypointID == stop.id else { return }
                let frames = dragStartFrames
                let targetY = value.location.y
                let fromIndex = waypoints.firstIndex(where: { $0.id == stop.id }) ?? 0
                let targetIndex = waypoints.reduce(0) { count, other in
                    guard other.id != stop.id, let frame = frames[other.id] else { return count }
                    return count + (frame.midY < targetY ? 1 : 0)
                }
                let clampedTarget = min(max(targetIndex, 0), max(waypoints.count - 1, 0))
                withAnimation(.easeInOut(duration: 0.2)) {
                    if clampedTarget != fromIndex, fromIndex < waypoints.count {
                        let moved = waypoints.remove(at: fromIndex)
                        waypoints.insert(moved, at: clampedTarget)
                    }
                    draggingWaypointID = nil
                    draggingWaypointTranslation = 0
                }
            }
    }

    // MARK: - 검색 결과

    /// 검색 결과 한 행 높이 56 + 구분선 1. 최대 5행까지만 보인다.
    private var searchResultsListHeight: CGFloat {
        let visible = min(results.count, 5)
        return CGFloat(visible * 56 + max(visible - 1, 0))
    }

    @ViewBuilder
    private var searchResultsSection: some View {
        if showSearchResults && !results.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("검색 결과 \(results.count)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.textSecondary)
                    Spacer(minLength: 8)
                    Button("접기") {
                        withAnimation(.easeInOut(duration: 0.2)) { showSearchResults = false }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .buttonStyle(.plain)
                }
                // 결과는 5개만 보이고 나머지는 목록 안에서 스크롤한다.
                // 새 검색이면 목록을 새로 만들어 스크롤이 맨 위에서 시작한다.
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, place in
                            Button {
                                select(place)
                            } label: {
                                searchResultRow(place)
                            }
                            .buttonStyle(.plain)
                            if index < results.count - 1 {
                                Rectangle()
                                    .fill(DriveTheme.stroke)
                                    .frame(height: 1)
                                    .padding(.leading, 60)
                            }
                        }
                    }
                }
                .id(results.map(\.id).joined(separator: "\n"))
                .frame(height: searchResultsListHeight)
                .background(DriveTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .id("results")
        }
    }

    private func searchResultRow(_ place: DestinationPlace) -> some View {
        let selected = finalStop?.place.id == place.id
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? DriveTheme.blue : DriveTheme.cardRaised)
                Image(systemName: "mappin")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(selected ? Color.white : DriveTheme.blue)
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(place.name)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Text(place.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if let distance = model.distanceText(to: place) {
                Text(distance)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56, alignment: .leading)
        .background(selected ? DriveTheme.blue.opacity(0.22) : Color.clear)
        .contentShape(Rectangle())
    }

    // MARK: - 전송

    private var sendSection: some View {
        VStack(spacing: 10) {
            if showsRouteOptions {
                routeOptionsCard
            }
            DrivePrimaryButton(title: sendButtonTitle,
                               tint: DriveTheme.blue,
                               enabled: sendButtonEnabled,
                               showsProgress: showsRoutePlanningProgress,
                               dimmed: sendButtonDimmed) {
                guard let finalStop else { return }
                sendWithOptionalAutoRoute(finalStop: finalStop)
            }
            if autoRouteWaypoints && finalStop != nil {
                Text("잠시 후 지도 팝업에서 확인 후 전송해요")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            if !model.destinationStatus.isEmpty {
                Text(model.destinationStatus)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 경로 옵션 카드를 보여 줄지. 목적지·경유지가 있거나 추천경로 자동 등록이 켜져 있을 때.
    private var showsRouteOptions: Bool {
        finalStop != nil || !waypoints.isEmpty || autoRouteWaypoints
    }

    /// 접힌 경로 옵션 한 줄 요약. 사용자가 정한 문구 그대로.
    private var routeOptionsSummary: String {
        if autoRouteWaypoints { return "추천경로 ON · 자동 거리 판단" }
        guard !waypoints.isEmpty else { return "추천경로 OFF" }
        return autoSwitch ? "추천경로 OFF · 수동 경유지 \(Int(clampedAutoSwitchKm))km" : "추천경로 OFF · 일괄 전송"
    }

    /// 평소에는 한 줄로 접어 두고, 누르면 추천경로·자동 전환 토글과 전환 거리 슬라이더를 펼친다.
    private var routeOptionsCard: some View {
        DriveCard(spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { routeOptionsExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text("경로 옵션")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .lineLimit(1)
                    Text(routeOptionsSummary)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DriveTheme.textTertiary)
                        .rotationEffect(.degrees(routeOptionsExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("경로 옵션, \(routeOptionsSummary)")

            if routeOptionsExpanded {
                DriveHairline()
                DriveToggleRow(title: "추천경로로 경유지 자동 등록",
                               subtitle: "선택한 지도 경로를 따라가기 위한 검증된 지점만 자동으로 추가해요.",
                               isOn: $autoRouteWaypoints)
                if autoRouteWaypoints {
                    Text("자동 전환 범위 · 일반도로 1~2km / 고속도로 2~5km\n미검증 지점은 자동 경유지로 추가하지 않아요. 실제 주행 중 진입이 확인되면 전환해요.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !waypoints.isEmpty {
                        DriveHairline()
                        DriveToggleRow(title: "수동 경유지만 전송할 때 자동 전환",
                                       subtitle: "자동 경유지가 포함되면 순차 전송해요. 수동 경유지만 남으면 이 설정을 따릅니다.",
                                       isOn: $autoSwitch)
                        if autoSwitch {
                            autoSwitchDistanceSlider
                        }
                    }
                } else if !waypoints.isEmpty {
                    DriveHairline()
                    DriveToggleRow(title: "경유지 자동 전환",
                                   subtitle: autoSwitch
                                       ? "직접 추가한 경유지에 가까워지면 다음 목적지를 전송해요"
                                       : "경유지와 최종 목적지를 한 번에 전송해요",
                                   isOn: $autoSwitch)
                    if autoSwitch {
                        DriveHairline()
                        autoSwitchDistanceSlider
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: autoSwitch)
    }

    /// 전송 버튼 라벨. 추천경로 자동 등록이 켜져 있으면 "경로 확인", 계산·검증 중에는 "경로 확인 중…".
    /// 꺼져 있으면 기존처럼 목적지·경유지 구성에 맞는 문구를 쓴다.
    private var sendButtonTitle: String {
        if autoRouteWaypoints && finalStop != nil {
            return locatingRouteOrigin ? "현재 위치 확인 중…" : (planningAutoRoute ? "경로 확인 중…" : "경로 확인")
        }
        return waypoints.isEmpty ? "목적지 전송"
            : (autoSwitch ? "경유지부터 전송" : "경유지·목적지 한 번에 전송")
    }

    private var showsRoutePlanningProgress: Bool {
        autoRouteWaypoints && finalStop != nil && planningAutoRoute
    }

    /// 차량 BLE 연결 상태. 끊겨 있어도 `경로 확인`(추천경로 ON)은 지도 팝업만 띄우므로 누를 수 있고,
    /// 실제 전송 버튼은 흐리게 보이되 탭하면 "차량이 연결되어 있지 않아요" 안내를 띄운다(0.7.179).
    private var vehicleConnected: Bool { model.service.status == .connected }

    private static let vehicleNotConnectedMessage = "차량이 연결되어 있지 않아요"

    /// 메인 전송 버튼 활성 여부.
    /// - 추천경로 ON(`경로 확인`): 계산 중만 막고, 차량 연결·전송 중 표시(isSendingDestination)와
    ///   무관하게 지도 팝업을 연다(0.7.179 — 전송 표시가 남아 버튼이 잠기던 문제 수정).
    /// - 추천경로 OFF(바로 전송): 실제 전송 중일 때만 막는다. 차량 미연결이면 흐리게 표시하되 탭은 받는다.
    private var sendButtonEnabled: Bool {
        guard finalStop != nil, !planningAutoRoute else { return false }
        if autoRouteWaypoints { return true }
        return !model.isSendingDestination
    }

    /// 차량이 연결되지 않았을 때 추천경로 OFF 전송 버튼을 흐리게 표시한다(탭은 받아 안내).
    private var sendButtonDimmed: Bool {
        !autoRouteWaypoints && !vehicleConnected
    }

    /// 전송 버튼 동작(0.7.157, 0.7.160). 추천경로 자동 등록이 켜져 있으면 카카오 추천경로를 받아
    /// 중간 경유지를 끼워 넣어 추천경로 확인 팝업을 띄운다. 건너뛰는 경우에는 원래 경로 그대로
    /// 보내고, 왜 건너뛰었는지 한 줄 토스트로 알려 준다.
    private func sendWithOptionalAutoRoute(finalStop: StopDraft) {
        let manualWaypoints = waypoints
        let routePurpose: TripPurpose =
            (manualWaypoints + [finalStop]).contains(where: \.businessOn) ? .business : .personal
        guard autoRouteWaypoints else {
            guard vehicleConnected else { showRouteToast(Self.vehicleNotConnectedMessage); return }
            model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                            purpose: routePurpose, autoSwitch: autoSwitch,
                            autoSwitchKm: autoSwitchKm)
            return
        }
        guard model.hasRouteProvider else {
            model.appendLog("진단: 추천경로 확인 불가 · REST API 키 없음 · 전송 보류")
            showRouteToast("경로 API 키가 없어 확인할 수 없어요. 자동 등록을 끄면 직접 전송할 수 있어요.")
            return
        }
        guard manualWaypoints.count < 6 else {
            model.appendLog("진단: 추천경로 자동 등록 보류 · 수동 경유지 6개 이상")
            showRouteToast("수동 경유지가 많아 자동 등록을 확인할 수 없어요. 직접 전송하려면 자동 등록을 꺼 주세요.")
            return
        }
        planningAutoRoute = true
        // 카카오 길찾기 응답 파싱·거리 계산은 메인 스레드를 막지 않도록 백그라운드에서 돌린다.
        let routeApiKey = model.kakaoKey
        let routeEngine = model.routeEngine
        let naverCredentials = model.naverCredentials
        let generalSwitchKm = clampedAutoSwitchKm
        Task { @MainActor in
            defer { planningAutoRoute = false; locatingRouteOrigin = false }
            locatingRouteOrigin = model.freshRoutePreviewLocation() == nil
            let origin = await model.acquireRoutePreviewLocation()
            locatingRouteOrigin = false
            guard model.selectedTab == 1, self.finalStop == finalStop,
                  self.waypoints == manualWaypoints, self.autoRouteWaypoints else { return }
            guard let origin else {
                model.appendLog("진단: 추천경로 확인 불가 · 현재 위치 갱신 실패 · 전송 보류")
                if model.locationManager.routeLocationPermissionDenied {
                    showRouteToast("설정에서 DriveLog 위치 사용을 허용해 주세요.")
                } else if model.locationManager.routeLocationReducedAccuracy {
                    showRouteToast("설정에서 정확한 위치를 켜고 다시 시도해 주세요.")
                } else {
                    showRouteToast("현재 위치를 받지 못했어요. GPS 수신이 가능한 곳에서 다시 시도해 주세요.")
                }
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                await KakaoRecommendedRoutePlanner.plan(
                    originLat: origin.coordinate.latitude, originLon: origin.coordinate.longitude,
                    manualWaypoints: manualWaypoints, final: finalStop, apiKey: routeApiKey,
                    autoSwitchKm: generalSwitchKm, preferred: routeEngine, naver: naverCredentials)
            }.value
            guard model.selectedTab == 1, self.finalStop == finalStop,
                  self.waypoints == manualWaypoints, self.autoRouteWaypoints else { return }
            model.appendLog("진단: 추천경로 \(result.diagnostic)")
            switch result {
            case .failed(let reason, _):
                // 실패해도 차로 자동 전송하지 않는다. 이유만 짧게 알려 주고 다시 시도하게 둔다.
                showRouteToast("추천경로 확인 실패: \(reason)")
            case .planned(let plan):
                guard !plan.options.isEmpty else {
                    showRouteToast("추천경로 확인 실패: 경로 후보 없음")
                    return
                }
                // 바로 보내지 않고 추천경로를 지도 확인 팝업으로 보여 준다.
                // 팝업에서 세 후보를 비교·선택해 전송한다.
                pendingRoutePlan = PendingRoutePlan(options: plan.options,
                                                    defaultOptionID: plan.defaultOptionID,
                                                    manualWaypoints: manualWaypoints,
                                                    finalStop: finalStop, purpose: routePurpose,
                                                    manualAutoSwitch: autoSwitch,
                                                    manualAutoSwitchKm: generalSwitchKm,
                                                    identicalNotice: plan.identicalNotice,
                                                    origin: origin.coordinate)
            }
        }
    }

    private func sendPreview(_ pending: PendingRoutePlan, option: KakaoRecommendedRoutePlanner.RouteOption,
                             includeAutomatic: Bool) {
        let selected = RoutePreviewSendPolicy.selection(
            manual: pending.manualWaypoints, merged: option.mergedWaypoints,
            automaticPinCount: option.autoWaypoints.count, includeAutomatic: includeAutomatic,
            manualAutoSwitch: pending.manualAutoSwitch, manualSwitchKm: pending.manualAutoSwitchKm,
            automaticSwitchKm: option.switchKm, perStopSwitchKm: option.perStopSwitchKm,
            automaticAutoSwitchAllowed: option.autoSwitchAllowed)
        pendingRoutePlan = nil
        model.sendRoute(waypoints: selected.waypoints, final: pending.finalStop, purpose: pending.purpose,
                        autoSwitch: selected.autoSwitch, autoSwitchKm: selected.switchKm,
                        autoSwitchKmPerStop: selected.perStopSwitchKm, priority: option.id, provider: option.provider,
                        selectedPreview: option.polyline)
    }

    /// 추천경로 자동 등록을 건너뛴 이유를 화면 위쪽 한 줄 토스트로 3초 동안 보여 준다(0.7.160).
    private func showRouteToast(_ text: String) {
        routeToastSeq += 1
        let seq = routeToastSeq
        withAnimation(.easeInOut(duration: 0.18)) { routeToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            guard routeToastSeq == seq else { return }
            withAnimation(.easeInOut(duration: 0.2)) { routeToast = nil }
        }
    }

    @ViewBuilder
    private var routeToastBanner: some View {
        if let routeToast {
            Text(routeToast)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DriveTheme.textPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(DriveTheme.cardRaised)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(DriveTheme.stroke, lineWidth: 1))
                .shadow(color: Color.black.opacity(0.35), radius: 10, y: 4)
                .padding(.horizontal, 18)
                // '목적지' 큰 제목·설명(약 66pt)을 가리지 않도록 그 아래로 내린다.
                .padding(.top, 70)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// 경유지 자동 전환 거리 슬라이더(2~10km, 1km 간격).
    private var autoSwitchDistanceSlider: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("수동 경유지 전환 거리")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Text("\(Int(clampedAutoSwitchKm)) km 전 자동 전환")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(DriveTheme.blue)
            }
            Slider(value: Binding(
                get: { clampedAutoSwitchKm },
                set: { autoSwitchKm = min(max($0.rounded(), 2), 10) }
            ), in: 2...10, step: 1)
            .tint(DriveTheme.blue)
            HStack {
                Text("2 km")
                Spacer(minLength: 0)
                Text("10 km")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(DriveTheme.textTertiary)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var clampedAutoSwitchKm: Double {
        min(max(autoSwitchKm.rounded(), 2), 10)
    }

    // MARK: - 최근 전송

    private var recentSection: some View {
        DriveCard(spacing: 10) {
            HStack(spacing: 8) {
                Text("최근 전송")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Spacer(minLength: 8)
                if model.recentSendRecords.count > 3 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { recentExpanded.toggle() }
                    } label: {
                        Text(recentExpanded ? "접기" : "더 보기 ›")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DriveTheme.blue)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(recentExpanded ? "최근 전송 접기" : "최근 전송 더 보기")
                }
            }
            if model.recentSendRecords.isEmpty {
                Text("아직 전송 기록이 없습니다")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            } else {
                let shown = recentExpanded ? model.recentSendRecords : Array(model.recentSendRecords.prefix(3))
                // 평소에는 3개만 보여 주고, 더 보기를 펼치면 최근 5개 높이 안에서 스크롤한다.
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(shown) { record in
                            HStack(alignment: .top, spacing: 8) {
                                Button {
                                    reuse(record)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 8) {
                                            Text(record.placeName)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(DriveTheme.textPrimary)
                                                .lineLimit(1)
                                            Spacer(minLength: 0)
                                            Text(record.sentAt, format: .dateTime.month().day().hour().minute())
                                                .font(.system(size: 11))
                                                .foregroundStyle(DriveTheme.textTertiary)
                                        }
                                        Text(recentDetail(record))
                                            .font(.system(size: 11))
                                            .foregroundStyle(DriveTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    model.deleteSendRecord(id: record.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundStyle(DriveTheme.textTertiary)
                                }
                                .buttonStyle(.plain)
                            }
                            .frame(height: 44)
                            DriveHairline()
                        }
                    }
                }
                .frame(height: CGFloat(min(shown.count, 5)) * 45)
                .scrollIndicators(.visible)
                .scrollDisabled(!recentExpanded)
            }
        }
    }

    private func recentDetail(_ record: SendRecord) -> String {
        var parts = [record.logbookIncluded && record.isClient ? "업무용" : record.purpose.label]
        if record.isWaypoint { parts.append("경유지 \(record.stopIndex + 1)/\(record.stopCount)") }
        if record.logbookIncluded {
            parts.append(record.logbookClientName.isEmpty ? "거리만 포함" : "거래처: \(record.logbookClientName)")
        } else {
            parts.append("차계부 제외")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 하단 고정 경로 요약

    @ViewBuilder
    private var routeSummaryBar: some View {
        if let routeSummaryText {
            HStack(spacing: 8) {
                // 최하단 목적지 요약 바는 "목적지 전송" 버튼(17pt)보다 20% 크게: 17 × 1.2 = 20.4 → 21pt(0.7.115).
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
                Text(routeSummaryText)
                    .font(.system(size: 21, weight: .heavy))
                    .foregroundStyle(DriveTheme.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DriveTheme.cardRaised)
            .overlay(alignment: .top) {
                Rectangle().fill(DriveTheme.stroke).frame(height: 1)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - 선택 동작

    private func toggleAddingWaypoint() {
        withAnimation(.easeInOut(duration: 0.25)) {
            addingWaypoint.toggle()
            if addingWaypoint {
                keyword = ""
                results = []
                showSearchResults = false
            }
        }
        if addingWaypoint {
            scrollRequest = "search"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                searchFocused = true
            }
        } else {
            searchFocused = false
        }
    }

    private func select(_ place: DestinationPlace) {
        // 기본은 개인용(업무용 토글 꺼짐). 업무용일 때만 카드에서 켠다.
        let stop = StopDraft(place: place, kind: .place, isClient: false,
                             clientName: place.name, isBusiness: false)
        let wasAddingWaypoint = addingWaypoint
        searchFocused = false
        if let id = applyPlace(stop), wasAddingWaypoint {
            // 검색 결과에서 넣은 경유지는 그 경유지 카드로 스크롤해 바로 보여 준다.
            scrollRequest = "waypoint-\(id.uuidString)"
            clearWaypointHighlight(id)
        }
    }

    /// 장소를 경유지 추가 중이면 경유지로, 아니면 최종 목적지로 반영한다.
    /// 경유지는 최대 5곳까지이고 같은 장소는 두 번 넣지 않는다(이미 있으면 그 카드를 강조).
    /// - Returns: 경유지로 넣었거나 이미 있던 경유지의 id. 목적지로 넣었거나 자리가 없으면 nil.
    @discardableResult
    private func applyPlace(_ stop: StopDraft) -> UUID? {
        if addingWaypoint {
            if let existing = waypoints.first(where: { $0.place.id == stop.place.id }) {
                withAnimation(.easeInOut(duration: 0.25)) {
                    addingWaypoint = false
                    showSearchResults = false
                    highlightedWaypointID = existing.id
                }
                return existing.id
            }
            guard waypoints.count < 5 else { return nil }
            withAnimation(.easeInOut(duration: 0.25)) {
                waypoints.append(stop)
                addingWaypoint = false
                showSearchResults = false
                highlightedWaypointID = stop.id
            }
            return stop.id
        }
        withAnimation(.easeInOut(duration: 0.25)) {
            finalStop = stop
            showSearchResults = false
        }
        return nil
    }

    /// 새로 넣은 경유지 강조(파란 테두리)를 잠시 뒤 끈다.
    private func clearWaypointHighlight(_ id: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if highlightedWaypointID == id {
                withAnimation { highlightedWaypointID = nil }
            }
        }
    }

    private func selectHomeCompany(kind: StopKind) {
        let place = kind == .home ? model.homePlace : model.companyPlace
        guard let place else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            finalStop = StopDraft(place: place, kind: kind, isClient: false,
                                  clientName: "", isBusiness: false)
            showSearchResults = false
        }
        searchFocused = false
    }

    /// 최근 전송에서 고른 장소를 다시 쓴다. 기본 상태에선 최종 목적지로, 경유지 추가 중이면
    /// 경유지로 넣고, 누르는 즉시 화면 맨 위로 부드럽게 스크롤해 방금 고른 곳을 바로 확인할 수 있게 한다.
    private func reuse(_ record: SendRecord) {
        let wasBusiness = record.purpose == .business && record.isClient
        let stop = StopDraft(place: record.place, kind: record.kind,
                             isClient: wasBusiness,
                             clientName: record.clientName.isEmpty ? record.placeName : record.clientName,
                             isBusiness: wasBusiness)
        searchFocused = false
        if let id = applyPlace(stop) {
            clearWaypointHighlight(id)
        }
        scrollRequest = Self.destinationTopID
    }

    private var finalBinding: Binding<StopDraft> {
        Binding(
            get: { finalStop ?? StopDraft(place: DestinationPlace(
                name: "", roadAddress: "", lotAddress: "", latitude: 0, longitude: 0)) },
            set: { finalStop = $0 }
        )
    }

    private func stopBinding(id: UUID) -> Binding<StopDraft> {
        Binding(
            get: { waypoints.first { $0.id == id } ?? StopDraft(place: DestinationPlace(
                name: "", roadAddress: "", lotAddress: "", latitude: 0, longitude: 0)) },
            set: { newValue in
                if let index = waypoints.firstIndex(where: { $0.id == id }) {
                    waypoints[index] = newValue
                }
            }
        )
    }
}

/// 집/회사 설정 입력란. 주소만 넣고 버튼을 누르면 카카오 주소 검색으로 좌표를 채운다.
struct PlaceFieldsView: View {
    @EnvironmentObject var model: AppModel
    let title: String
    @Binding var name: String
    @Binding var address: String
    @Binding var latitude: String
    @Binding var longitude: String
    @State private var converting = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
            TextField("\(title) 이름", text: $name)
                .autocorrectionDisabled()
                .driveField()
            TextField("\(title) 주소", text: $address)
                .autocorrectionDisabled()
                .driveField()
            HStack(spacing: 8) {
                TextField("위도", text: $latitude)
                    .keyboardType(.decimalPad)
                    .driveField()
                TextField("경도", text: $longitude)
                    .keyboardType(.decimalPad)
                    .driveField()
            }
            Button {
                converting = true
                message = ""
                Task {
                    if let place = await model.geocodeAddress(address) {
                        latitude = String(format: "%.6f", place.latitude)
                        longitude = String(format: "%.6f", place.longitude)
                        if !place.address.isEmpty { address = place.address }
                        message = "좌표를 채웠어요"
                    } else {
                        message = model.destinationStatus
                    }
                    converting = false
                }
            } label: {
                Text(converting ? "좌표 찾는 중" : "주소로 좌표 찾기")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.blue)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || !model.hasRouteProvider || converting)
            .opacity(address.trimmingCharacters(in: .whitespaces).isEmpty || !model.hasRouteProvider || converting ? 0.5 : 1)
            if !model.hasRouteProvider {
                Text("경로 API 키를 넣으면 주소만으로 좌표를 찾을 수 있어요")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            } else if !message.isEmpty {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
        }
    }
}

// MARK: - 출근/퇴근 경로 (회사·집 버튼 빠른 더블 탭, 0.7.137 / 0.7.150)

/// 출근·퇴근 때 쓰는 경로를 사전 지정해 저장하고 불러오는 시트.
/// 경유지 최대 두 곳(순서 변경 가능) + 최종 목적지(회사/집) + 1~5km 자동 전환 거리 슬라이더(0.7.154).
struct CommuteRouteSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let direction: CommuteDirection
    let preset: CommuteRoutePreset?
    let onSave: (CommuteRoutePreset) -> Void
    let onDelete: () -> Void
    let onLoad: (CommuteRoutePreset) -> Void
    let onSend: (CommuteRoutePreset) -> Void

    private var destinationPlace: DestinationPlace? {
        direction == .toWork ? model.companyPlace : model.homePlace
    }

    @State private var editing = false
    @State private var keyword = ""
    @State private var results: [DestinationPlace] = []
    @State private var searching = false
    /// 편집 중인 경유지(순서 포함, 최대 2곳) — 0.7.151.
    @State private var waypoints: [StopDraft] = []
    /// 경유지 자동 전환 거리(km) — 1~5km, 0.5km 간격(0.7.154).
    @State private var autoSwitchKm: Double = CommuteRoutePreset.defaultAutoSwitchKm
    /// 경유지가 이미 두 곳일 때 추가를 막고 보여 주는 안내(0.7.151).
    @State private var showLimitHint = false
    @State private var savedPreset: CommuteRoutePreset?
    /// 경로 확인 미리보기(0.7.182). 저장 버튼 위 카카오 지도에 단순 경로를 그린다.
    @State private var previewPolyline: [CLLocationCoordinate2D] = []
    @State private var previewWaypointPoints: [CLLocationCoordinate2D] = []
    @State private var previewSummary: String?
    @State private var previewMessage: String?
    @State private var previewLoading = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    DriveScreenHeader(title: direction.title,
                                      subtitle: direction.subtitle)
                    if let preset = savedPreset, !editing {
                        savedCard(preset)
                    } else {
                        editCard
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 30)
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                }
            }
            .onAppear {
                savedPreset = preset
                autoSwitchKm = preset?.autoSwitchKm ?? CommuteRoutePreset.defaultAutoSwitchKm
                if preset == nil { editing = true }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func savedCard(_ preset: CommuteRoutePreset) -> some View {
        VStack(spacing: 10) {
            DriveCard(spacing: 8) {
                ForEach(Array(preset.waypoints.enumerated()), id: \.element.id) { index, stop in
                    Text(preset.waypoints.count > 1 ? "경유지 \(index + 1)" : "경유지")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DriveTheme.green)
                    Text(stop.place.name)
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .lineLimit(2)
                    Text(stop.place.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(2)
                    if index < preset.waypoints.count - 1 {
                        DriveHairline()
                    }
                }
                DriveHairline()
                HStack(spacing: 8) {
                    Image(systemName: direction.finalIcon)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.blue)
                    Text(direction.finalLabel)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                    Spacer(minLength: 8)
                    Text("\(TripPurpose.personal.label) · \(AppModel.kmText(preset.autoSwitchKm * 1000)) 전 자동 전환")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
            }
            DrivePrimaryButton(title: direction.sendButtonTitle,
                               tint: DriveTheme.blue,
                               enabled: destinationPlace != nil && !model.isSendingDestination) {
                onSend(preset)
                dismiss()
            }
            DrivePrimaryButton(title: "불러오기만",
                               tint: DriveTheme.cardRaised,
                               enabled: destinationPlace != nil) {
                onLoad(preset)
                dismiss()
            }
            HStack(spacing: 16) {
                DriveTextButton(title: "경유지 수정", tint: DriveTheme.blue) {
                    waypoints = preset.waypoints
                    autoSwitchKm = CommuteRoutePreset.clampAutoSwitchKm(preset.autoSwitchKm)
                    showLimitHint = false
                    editing = true
                }
                DriveTextButton(title: "삭제", tint: DriveTheme.red) {
                    savedPreset = nil
                    onDelete()
                    waypoints = []
                    autoSwitchKm = CommuteRoutePreset.defaultAutoSwitchKm
                    showLimitHint = false
                    editing = true
                }
            }
            if destinationPlace == nil {
                Text(direction.missingAddressHint)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
        }
    }

    private var editCard: some View {
        VStack(spacing: 10) {
            DriveCard(spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DriveTheme.textTertiary)
                        TextField(direction.searchPlaceholder, text: $keyword)
                            .focused($searchFocused)
                            .autocorrectionDisabled()
                            .font(.system(size: 15))
                            .foregroundStyle(DriveTheme.textPrimary)
                            .tint(DriveTheme.blue)
                            .submitLabel(.search)
                            .onSubmit { runSearch() }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(DriveTheme.field)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    Button {
                        runSearch()
                    } label: {
                        Text(searching ? "검색 중" : "검색")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .frame(height: 48)
                            .background(DriveTheme.blue)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(keyword.trimmingCharacters(in: .whitespaces).isEmpty
                              || model.kakaoKey.isEmpty || searching)
                }
                if model.kakaoKey.isEmpty {
                    Text("설정에서 카카오 REST 키를 먼저 넣어 주세요")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textTertiary)
                }
                if waypoints.count >= CommuteRoutePreset.maxWaypoints {
                    Text("경유지는 최대 두 곳까지 넣을 수 있어요. 다른 곳을 넣으려면 하나를 먼저 빼 주세요.")
                        .font(.system(size: 12, weight: showLimitHint ? .bold : .regular))
                        .foregroundStyle(showLimitHint ? DriveTheme.orange : DriveTheme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(results) { place in
                    Button {
                        addWaypoint(place)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.name)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(DriveTheme.textPrimary)
                                .lineLimit(1)
                            Text(place.subtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(DriveTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    DriveHairline()
                }
            }
            if !waypoints.isEmpty {
                DriveCard(spacing: 10) {
                    HStack(spacing: 8) {
                        Text("선택한 경유지")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(DriveTheme.green)
                        Spacer(minLength: 8)
                        Text("\(waypoints.count)/\(CommuteRoutePreset.maxWaypoints)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DriveTheme.textTertiary)
                    }
                    ForEach(Array(waypoints.enumerated()), id: \.element.id) { index, stop in
                        waypointRow(stop, index: index)
                        if index < waypoints.count - 1 {
                            DriveHairline()
                        }
                    }
                }
                autoSwitchDistanceCard
                routePreviewCard
                DrivePrimaryButton(title: direction.saveButtonTitle,
                                   tint: DriveTheme.blue,
                                   enabled: !waypoints.isEmpty) {
                    let newPreset = CommuteRoutePreset(waypoints: waypoints,
                                                       autoSwitchKm: clampedAutoSwitchKm)
                    savedPreset = newPreset
                    onSave(newPreset)
                    showLimitHint = false
                    editing = false
                }
            }
            if savedPreset != nil {
                DriveTextButton(title: "수정 취소", tint: DriveTheme.textSecondary) {
                    editing = false
                }
            }
        }
    }

    /// 저장 버튼 바로 위에 띄우는 단순 경로 확인 카드(0.7.182).
    /// 출발지(집/회사, 없으면 현재 위치·첫 경유지)→경유지→목적지를 카카오 지도에
    /// 파란 실선·출발 점·주황 핀·빨강 깃발로 보여 준다. 후보 비교·자동 경유지는 없다.
    private var routePreviewCard: some View {
        let final = destinationPlace
        return DriveCard(spacing: 8) {
            HStack(spacing: 8) {
                Text("경로 확인")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                if previewLoading {
                    Text("경로 불러오는 중")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DriveTheme.textTertiary)
                } else if let previewSummary {
                    Text(previewSummary)
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundStyle(DriveTheme.blue)
                }
            }
            if final == nil {
                Text(direction.missingAddressHint)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            } else if let final, !previewPolyline.isEmpty, (!model.kakaoNativeKey.isEmpty || !model.naverClientID.isEmpty) {
                DriveRouteMapView(
                    candidates: [RouteCandidateOverlay(id: "commute-preview",
                                                       points: previewPolyline,
                                                       autoWaypoints: previewWaypointPoints)],
                    selectedID: "commute-preview",
                    destination: CLLocationCoordinate2D(latitude: final.latitude,
                                                        longitude: final.longitude),
                    nativeAppKey: model.kakaoNativeKey,
                    naverClientID: model.naverClientID,
                    unavailableHint: "경로 요약은 위에 그대로 보여요")
                    .frame(height: 190)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                HStack(spacing: 10) {
                    previewLegend(color: .blue, text: "경로")
                    previewLegend(color: .blue, text: "출발")
                    previewLegend(color: .orange, text: "경유지")
                    previewLegend(color: .red, text: "목적지")
                    Spacer(minLength: 0)
                }
            } else if !previewPolyline.isEmpty {
                Text("설정에 카카오 네이티브 앱 키를 입력하면 지도로 경로를 보여 줘요")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(previewMessage ?? "경로를 불러오는 중")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: previewKey) { await loadRoutePreview() }
    }

    private func previewLegend(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DriveTheme.textSecondary)
        }
    }

    /// 미리보기 출발지. 출근이면 집, 퇴근이면 회사가 있고, 없으면 현재 위치,
    /// 그것도 없으면 첫 경유지를 출발지로 쓴다.
    private func previewOriginInfo(waypoints list: [StopDraft]) -> (place: DestinationPlace, remaining: [StopDraft])? {
        let startPlace = direction == .toWork ? model.homePlace : model.companyPlace
        if let startPlace { return (startPlace, list) }
        if let location = model.lastPhoneLocation {
            return (DestinationPlace(name: "현재 위치", roadAddress: "", lotAddress: "",
                                     latitude: location.coordinate.latitude,
                                     longitude: location.coordinate.longitude), list)
        }
        if let first = list.first { return (first.place, Array(list.dropFirst())) }
        return nil
    }

    /// 경유지·목적지·출발지·키 상태가 바뀔 때만 다시 받는다.
    private var previewKey: String {
        let finalKey = destinationPlace.map { "\($0.latitude),\($0.longitude)" } ?? "nil"
        let stopKeys = waypoints.map { "\($0.id.uuidString)@\($0.place.latitude),\($0.place.longitude)" }
            .joined(separator: ";")
        let originKey: String
        if let origin = previewOriginInfo(waypoints: waypoints)?.place {
            // 현재 위치는 좌표 대신 존재 여부만 써서 위치 콜백마다 재요청하지 않는다.
            originKey = origin.name == "현재 위치" ? "현재" : "\(origin.latitude),\(origin.longitude)"
        } else {
            originKey = "none"
        }
        return "\(direction.rawValue)|\(finalKey)|\(stopKeys)|\(originKey)|\(model.hasRouteProvider ? "key" : "nokey")|\(model.routeEngine.rawValue)"
    }

    private func loadRoutePreview() async {
        guard let final = destinationPlace else {
            previewPolyline = []
            previewWaypointPoints = []
            previewSummary = nil
            previewMessage = nil
            previewLoading = false
            return
        }
        guard model.hasRouteProvider else {
            previewPolyline = []
            previewWaypointPoints = []
            previewSummary = nil
            previewMessage = "경로 API 키를 넣으면 여기서 경로를 확인할 수 있어요"
            previewLoading = false
            return
        }
        guard let origin = previewOriginInfo(waypoints: waypoints) else {
            previewPolyline = []
            previewWaypointPoints = []
            previewSummary = nil
            previewMessage = "출발지를 확인할 수 없어 경로를 보여 주지 못했어요"
            previewLoading = false
            return
        }
        previewLoading = true
        previewMessage = nil
        let outcome = await KakaoRecommendedRoutePlanner.previewRoute(
            origin: origin.place,
            waypoints: origin.remaining.map(\.place),
            destination: final, apiKey: model.kakaoKey, preferred: model.routeEngine, naver: model.naverCredentials)
        guard !Task.isCancelled else { return }
        previewLoading = false
        switch outcome {
        case .success(let route):
            previewPolyline = route.polyline
            previewWaypointPoints = origin.remaining.map {
                CLLocationCoordinate2D(latitude: $0.place.latitude, longitude: $0.place.longitude)
            }
            let km = route.distanceMeters / 1000
            let minutes = Int((route.durationSeconds / 60).rounded())
            previewSummary = route.provider.label + " · " + String(format: "%.1f km · %d분", km, minutes)
        case .failed(let reason):
            previewPolyline = []
            previewWaypointPoints = []
            previewSummary = nil
            previewMessage = "경로를 불러오지 못했어요 · \(reason)"
        }
    }

    /// 경유지 자동 전환 거리 슬라이더(1~5km, 0.5km 간격). 목적지 화면의 슬라이더와 같은 스타일이다(0.7.154).
    private var autoSwitchDistanceCard: some View {
        DriveCard(spacing: 8) {
            HStack(spacing: 8) {
                Text("경유지 자동 전환 거리")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Text("\(AppModel.kmText(clampedAutoSwitchKm * 1000)) 전 자동 전환")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(DriveTheme.blue)
            }
            Slider(value: Binding(
                get: { clampedAutoSwitchKm },
                set: { autoSwitchKm = CommuteRoutePreset.clampAutoSwitchKm($0) }
            ), in: CommuteRoutePreset.autoSwitchKmRange, step: 0.5)
            .tint(DriveTheme.blue)
            HStack {
                Text("1 km")
                Spacer(minLength: 0)
                Text("5 km")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(DriveTheme.textTertiary)
        }
    }

    private var clampedAutoSwitchKm: Double {
        CommuteRoutePreset.clampAutoSwitchKm(autoSwitchKm)
    }

    /// 선택한 경유지 한 행: 번호·이름·주소와 위/아래 순서 변경(끝에서는 비활성)·빼기 버튼(0.7.151).
    private func waypointRow(_ stop: StopDraft, index: Int) -> some View {
        let isFirst = index == 0
        let isLast = index == waypoints.count - 1
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("경유지 \(index + 1)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.green)
                Text(stop.place.name)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                    .lineLimit(2)
                Text(stop.place.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Button {
                    moveWaypoint(at: index, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isFirst)
                .opacity(isFirst ? 0.3 : 1)
                .accessibilityLabel("경유지 \(index + 1) 위로")
                Button {
                    moveWaypoint(at: index, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isLast)
                .opacity(isLast ? 0.3 : 1)
                .accessibilityLabel("경유지 \(index + 1) 아래로")
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        waypoints.removeAll { $0.id == stop.id }
                    }
                    showLimitHint = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DriveTheme.red)
                        .frame(width: 34, height: 34)
                        .background(DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("경유지 \(index + 1) 빼기")
            }
        }
    }

    /// 검색 결과를 경유지에 추가한다. 이미 두 곳이면 추가하지 않고 안내를 띄운다(0.7.151).
    private func addWaypoint(_ place: DestinationPlace) {
        guard waypoints.count < CommuteRoutePreset.maxWaypoints else {
            showLimitHint = true
            return
        }
        let stop = StopDraft(place: place, kind: .place,
                             isClient: false, clientName: "",
                             isBusiness: false)
        withAnimation(.easeInOut(duration: 0.2)) {
            waypoints.append(stop)
        }
        showLimitHint = false
        results = []
        searchFocused = false
    }

    private func moveWaypoint(at index: Int, by delta: Int) {
        let target = index + delta
        guard waypoints.indices.contains(index), waypoints.indices.contains(target) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            waypoints.swapAt(index, target)
        }
    }

    private func runSearch() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.kakaoKey.isEmpty, !searching else { return }
        searchFocused = false
        searching = true
        Task {
            results = await model.searchPlaces(keyword: trimmed)
            searching = false
        }
    }
}

// MARK: - 카카오 추천경로 경유지 자동 등록 (추천·최단 시간 동시 비교)

/// 경로 후보(카카오 추천경로, 네이버 추천경로, 네이버 무료 도로)를 받아 중간 지점을
/// 경유지로 자동 등록한다(0.8.27: 전체 거리가 아니라 갈라진 구간의 개수·길이가 핀 개수를 정하고,
/// 안전 상한은 자동 최대 10곳. 실제 이탈 구간에만 보강하고 재검증으로 불필요한 핀을 줄인다).
/// 무료 도로(FREE)는 경유지를 넣은 경로를 avoid 없이(유료 허용) 다시 탐색해 실제 유료 요금(toll)이 0원인지 검증한다(0.7.188).
/// 후보들을 함께 만들어 지도 팝업에서 비교·선택하게 한다.
/// 차가 최종 목적지만 보고 원치 않는 경로로 가는 것을 막으려는 선택 옵션이다.
/// 부작용 방지 규칙:
/// - 거리 게이트는 없다(0.8.27). 후보끼리 동일하면 거리와 무관하게 경유지 없이 확정하고,
///   경로가 갈라지면 5km라도 분기마다 핀을 우선 배치한다.
/// - 분기점·출구·교차로 등 안내 지점 800m 안쪽은 피하고, 직선 구간(전후 300m 방위 변화
///   작음)과 같은 도로명이 이어지는 구간을 우선한다.
/// - 세 후보가 모두 계산되면 조건 없이 함께 표시하고, 100% 같으면 합쳐서 동일 안내를 띄운다.
///   짧은 분기도 쌍별 경로 형상으로 구분하고, 분기 도로에 자동 경유지를 우선 배치한다.
///   경로 형상이 같으면 거리와 무관하게 핀 없이 확정한다.
/// - 성공한 후보(추천·최단)가 모두 이미 무료(toll == 0)면 무료 도로(FREE)는 호출·표시를 생략한다(0.8.2).
/// - 고속도로 구간 지점이 있으면 자동 전환 거리 기본값을 5km로 넉넉히 잡는다.
/// - 경유지를 넣은 경로의 도착 시간(소요시간)이 원래 경로보다 일정 이상
///   (3분 또는 5% 중 큰 값) 늦어지거나 형태가 갈라지면, 가장 크게 이탈한 지점에 핀 1곳을
///   보강해 재검증한다(최대 6회). 그래도 실패하면 부분 핀+미검증 안내로 솔직히 표시한다.
/// 검증까지 실패하면 nil로 버리지 않고 자동 경유지 없는 후보로 지도 확인 팝업을 띄운다.
/// 길찾기 자체가 실패하면 이유를 담은 .failed를 돌려주고, 호출 쪽은 차로 자동 전송하지 않는다.
enum KakaoRecommendedRoutePlanner {
    @TaskLocal private static var naverContext: NaverMapsCredentials? = nil
    private static func engines(preferred: RouteEngine, apiKey: String, naver: NaverMapsCredentials?,
                                allowFallback: Bool = true) -> [RouteEngine] {
        RouteProviderPolicy.candidates(preferred: preferred, alternate: preferred == .naver ? .kakao : .naver,
                                       allowFallback: allowFallback) {
            $0 == .naver ? naver?.ready == true : !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// 팝업에서 비교·선택할 경로 후보 1개.
    struct RouteOption: Identifiable {
        /// "RECOMMEND"(카카오) / "OPTIMAL"(네이버 traoptimal) / "FREE"(네이버 traavoidtoll)
        var id: String
        /// "카카오 추천경로" / "네이버 추천경로" / "무료 도로"
        var label: String
        /// Actual provider that produced this option, including initial fallback.
        var provider: RouteEngine = .kakao
        /// 무료 도로(FREE, 유료도로 제외 avoid=toll) 후보인지.
        /// 팝업 전송 버튼 위 주의 문구를 'FSD가 자기 가고 싶은 유료 도로로 휙 갈 수 있어요'로 보여 준다(0.7.187부터 다른 경로도 'FSD가 자기 가고 싶은 길로 휙 갈 수 있어요' 문구를 항상 보여 준다).
        var isFreeRoad: Bool { id == "FREE" }
        /// 후보별 고정 색(0.7.187). 선택이 바뀌어도 이 후보의 색은 그대로다.
        /// 지도 선(uiColor)과 카드 테두리·배경(color)이 같은 값을 쓴다.
        var color: Color { KakaoRecommendedRoutePlanner.fixedColor(for: id) }
        var uiColor: UIColor { KakaoRecommendedRoutePlanner.fixedUIColor(for: id) }
        /// 자동 경유지를 넣은 경로의 거리·예상 소요시간.
        var distanceMeters: Double
        var durationSeconds: Double
        /// 경로선 전체 좌표.
        var polyline: [CLLocationCoordinate2D]
        /// 실제로 경유지에 들어간 자동 경유지(안전 상한 최대 10곳).
        /// 개수는 전체 거리가 아니라 갈라진 구간의 개수·길이에서 나온다(0.8.27).
        var autoWaypoints: [StopDraft]
        /// 수동 경유지와 자동 경유지를 합친 순서(자동 최대 10곳). '이 경로로 전송'에 쓴다.
        var mergedWaypoints: [StopDraft]
        /// 사용자가 정한 설정을 반영한 자동 전환 거리(km).
        var switchKm: Double
        /// 자동 경유지가 고속도로(고속화도로) 위에 있는지.
        var usesHighwayWaypoint: Bool
        /// 팝업 안내 문구(예: "2km 전 자동 전환", 혼합 도로 "고속도로 5km / 일반 1.2km 전 자동 전환").
        var autoSwitchHint: String
        /// 자동 경유지가 없을 때 팝업 주황 핀 자리에 표시할 한 줄 안내
        /// (예: "갈라진 구간에 안전 지점 없음 · 목적지만 전송").
        var autoWaypointNote: String? = nil
        var manualHandoffCount: Int {
            autoWaypoints.filter { $0.branchHandoffCorridor?.isReadyForAutomaticHandoff != true }.count
        }
        /// 경유지별로 실제 적용되는 자동 전환 거리(km). mergedWaypoints와 같은 순서다.
        var perStopSwitchKm: [Double] = []
        /// 카카오 응답 유료 요금(원, summary.fare.toll). 팝업 예상 통행료 표시에 쓴다(0.7.192).
        /// - 무료 도로(FREE): 검증 재경로에서 확인한 요금(0이면 유료 도로 없음).
        /// - 추천·최단 시간: 검증 재경로 요금(응답에 없으면 초기 경로 요금). 응답에 없으면 nil.
        var tollFare: Int? = nil
        /// Which waypoint list produced the displayed polyline (not the vehicle send list).
        var tollPreviewBasis: TollPreviewRouteBasis = .validated
        /// 0.8.59: 모든 자동 핀이 자동 전환에 쓸 수 있는지(네이버 교차검증 포함). false면
        /// 핀은 표시하되 전체 경유지 일괄 전송(수동)으로만 보낸다.
        var autoSwitchAllowed: Bool = true
    }

    /// 경로 후보별 고정 색: 카카오 추천경로=노란색(#FFD60A), 네이버 추천경로=초록색(#03C75A),
    /// 네이버 무료 도로=보라색(#BF5AF2). 그 밖의 id(출퇴근 미리보기 등)는 카카오 노란색이다.
    /// 카드를 탭해 선택이 바뀌어도 색이 뒤바뀌지 않는다.
    static func fixedColor(for id: String) -> Color {
        switch id {
        case "OPTIMAL": return Color(red: 0.012, green: 0.780, blue: 0.353) // #03C75A 네이버 초록
        case "FREE": return Color(red: 0.749, green: 0.353, blue: 0.949)    // #BF5AF2 보라
        default: return Color(red: 1.0, green: 0.839, blue: 0.039)          // #FFD60A 카카오 노랑
        }
    }

    /// fixedColor(for:)와 같은 색을 지도 선에 쓴다.
    static func fixedUIColor(for id: String) -> UIColor {
        switch id {
        case "OPTIMAL": return UIColor(red: 0.012, green: 0.780, blue: 0.353, alpha: 1)
        case "FREE": return UIColor(red: 0.749, green: 0.353, blue: 0.949, alpha: 1)
        default: return UIColor(red: 1.0, green: 0.839, blue: 0.039, alpha: 1)
        }
    }

    struct Plan {
        /// 비교할 경로 후보(1~2개). 두 후보가 사실상 같으면 1개만.
        var options: [RouteOption]
        /// 팝업이 처음 선택해 둘 후보 id(소요 시간이 더 짧은 쪽).
        var defaultOptionID: String
        var note: String
        /// 진단 로그에 남길 한 줄 요약(후보별 자동 경유지 결과·검증 실패 이유).
        var diagnostic: String = ""
        /// 완전히 동일해 합쳐진 후보가 있을 때의 안내 문구(0.7.183).
        /// 예: "카카오 추천·네이버 추천경로 경로가 동일해 하나만 표시해요"
        var identicalNotice: String? = nil
    }

    /// plan() 결과. 팝업으로 띄울 성공과 실패를 나눈다.
    /// 자동 경유지가 없는 후보도 .planned로 돌려 지도 확인 팝업에서 확인 후 전송한다.
    enum PlanResult {
        case planned(Plan)
        /// 길찾기 실패. `reason`은 토스트용 짧은 이유, `detail`은 진단 로그용 자세한 이유다.
        /// 실패해도 호출 쪽은 차로 자동 전송하지 않고 이유만 알려 준다.
        case failed(reason: String, detail: String)

        /// 진단 로그(appendLog)에 남길 한 줄 요약.
        var diagnostic: String {
            switch self {
            case .planned(let plan): return plan.diagnostic
            case .failed(_, let detail): return "실패 · \(detail)"
            }
        }
    }

    private struct RouteData {
        var distanceM: Double
        var durationSec: Double
        /// 경로선 점과 누적 거리(m).
        var points: [(lat: Double, lon: Double, alongM: Double)]
        /// 도로 구간(이름, 시작·끝 누적 거리).
        var roads: [(name: String, startM: Double, endM: Double)]
        /// 안내 지점 누적 거리(분기·출구·회전 등). 근처는 후보에서 제외한다.
        var guideAlongM: [Double]
        /// 구간 경계 누적 거리(수동 경유지 위치). 근처도 제외한다.
        var sectionBoundsM: [Double]
        /// 카카오 응답 summary.fare.toll(유료 도로 요금, 원). 응답에 없으면 nil.
        var tollFare: Int? = nil
    }

    /// 길찾기 1회 결과. 실패 사유를 버리지 않고 호출 쪽까지 전달해 진단 로그·토스트에 쓴다.
    private struct FetchOutcome {
        var route: RouteData?
        /// 토스트·한 줄 요약용 짧은 실패 이유(예: "네트워크 시간 초과", "카카오 결과 -2").
        var reason: String?
        /// 진단 로그용 자세한 실패 이유(예: "카카오 result_code -2 · 길찾기 결과를 찾을 수 없습니다").
        var detail: String?
        /// 네트워크 오류(시간 초과·연결 끊김 등)로 실패했는지. 남은 검증 시도를 일찍 접는 데 쓴다.
        var network: Bool = false

        static func ok(_ route: RouteData) -> FetchOutcome {
            FetchOutcome(route: route, reason: nil, detail: nil)
        }

        static func fail(_ reason: String, detail: String? = nil, network: Bool = false) -> FetchOutcome {
            FetchOutcome(route: nil, reason: reason, detail: detail ?? reason, network: network)
        }
    }

    /// 후보 경로 1개를 처리한 결과. 초기 경로가 있으면 `option`은 항상 값이 있다.
    private struct OptionOutcome {
        var option: RouteOption?
        /// 진단 로그용 한 줄 요약(자동 경유지 수 또는 검증 실패 이유).
        var diagnostic: String
    }

    /// 자동 경유지 안전 상한(0.8.27). 거리별 개수·후보별 상한(4/6곳)은 없앴고, 분기 개수·길이가
    /// 개수를 정한다. 이 상한을 넘게 갈라지면 길고 크게 갈라진 분기부터 채우고 나머지는 미검증 안내.
    private static let maxAutoWaypoints: Int = 10
    private static let guideAvoidM: Double = 800
    private static let endAvoidM: Double = 3_000
    /// 갈라진 구간 경유지 후보에서 출발지·목적지로부터 피할 거리(m).
    private static let divergentEndAvoidM: Double = 1_500
    /// 갈라진 구간에서 고른 자동 경유지 사이 최소 간격(m).
    private static let divergentSpacingM: Double = 3_000
    /// 갈라진 구간 후보가 부족할 때 안내 지점 여백을 완화한 거리(m). 0m까지 풀지 않는다.
    private static let relaxedGuideAvoidM: Double = 300
    /// 갈라진 구간 정점 판정: 다른 경로선과의 최소 직선거리가 이 거리(m) 이상이면 갈라진 구간으로 본다.
    private static let divergentPointMinDistM: Double = 400
    /// 조기 자동 전환 방지: 설정 전환 거리보다 이만큼(m) 더 떨어진 지점을 우선한다.
    private static let divergentSwitchLeadM: Double = 1_000
    /// 후보별 도착 시간 검증 시도 최대 횟수(팝업 지연 방어). 이탈 지점 핀 보강 재검증까지 포함한다(0.8.27).
    private static let maxValidationAttempts: Int = 6
    /// 무료 도로(FREE) 유료 이탈 보강 핀과 기존 핀 사이 최소 간격(m, 0.7.192).
    private static let tollDetourMinSpacingM: Double = 2_000
    /// 길찾기 요청 1회의 타임아웃(초). 운전 중 LTE가 잠깐 느려져도 끊기지 않게 10초 → 15초로 늘렸다.
    private static let routeFetchTimeoutSec: TimeInterval = 15
    /// 경로 형상 검증 외에 동일 후보로 합칠 거리 차(m)·시간 차(초).
    private static let identicalDistanceToleranceM: Double = 100
    private static let identicalDurationToleranceSec: Double = 30
    /// 고속도로 경유지로 볼 도로 이름 키워드.
    /// "순환"은 일반 도로인 남부순환로까지 고속도로로 오판하므로 빼고,
    /// 순환 고속도로·내부순환로만 고속도로(고속화도로)로 본다.
    private static let highwayRoadKeywords = [
        "고속도로", "자동차전용", "올림픽대로", "강변북로", "자유로", "간선도로",
        "순환고속도로", "내부순환로", "외곽순환", "수도권제1순환", "수도권제2순환"
    ]

    /// 후보 3개(0.8.27): 카카오 추천경로 · 네이버 추천경로(traoptimal) · 네이버 무료 도로(traavoidtoll).
    /// 최단 시간(TIME)은 역할이 겹쳐 제거했다. 한쪽 엔진 키가 없거나 실패하면 그 후보만 빼고 표시하고,
    /// 전부 실패할 때만 .failed를 돌려준다(호출 쪽은 차로 자동 전송하지 않는다).
    /// 분기 검출은 후보를 나머지 후보들과 쌍별 비교하는 기존 방식 그대로다.
    static func plan(originLat: Double, originLon: Double,
                     manualWaypoints: [StopDraft], final: StopDraft, apiKey: String,
                     autoSwitchKm: Double = 2,
                     preferred: RouteEngine = .kakao, naver: NaverMapsCredentials? = nil) async -> PlanResult {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKakao = !key.isEmpty
        let hasNaver = naver?.ready == true
        guard hasKakao || hasNaver else {
            return .failed(reason: "경로 API 키 없음", detail: "경로 API 키 없음")
        }
        let manualPlaces = manualWaypoints.map(\.place)
        // 후보별 엔진으로 초기 경로를 병렬 호출한다. 네이버는 초기 2회 +
        // 후보별 전체/단독 경로 합산 최대 18회씩으로 자체 40회/분 한도에 여유를 둔다.
        func fetchOn(_ engine: RouteEngine, priority: String, avoid: String? = nil) async -> FetchOutcome {
            await $naverContext.withValue(engine == .naver ? naver : nil) {
                await fetch(originLat: originLat, originLon: originLon,
                            waypoints: manualPlaces, final: final.place,
                            apiKey: key, priority: priority, avoid: avoid)
            }
        }
        async let kakaoFetch: FetchOutcome? = hasKakao ? fetchOn(.kakao, priority: "RECOMMEND") : nil
        async let optimalFetch: FetchOutcome? = hasNaver ? fetchOn(.naver, priority: "RECOMMEND") : nil
        async let freeFetch: FetchOutcome? = hasNaver ? fetchOn(.naver, priority: "RECOMMEND", avoid: "toll") : nil
        let outcomes: [(id: String, engine: RouteEngine, outcome: FetchOutcome?)] = [
            ("RECOMMEND", .kakao, await kakaoFetch),
            ("OPTIMAL", .naver, await optimalFetch),
            ("FREE", .naver, await freeFetch)
        ]
        let available: [(id: String, engine: RouteEngine, base: RouteData)] = outcomes.compactMap { item in
            guard let base = item.outcome?.route else { return nil }
            return (item.id, item.engine, base)
        }
        guard !available.isEmpty else {
            let parts = outcomes.compactMap { item -> String? in
                guard let outcome = item.outcome else { return nil }
                return "\(noticeLabel(for: item.id)) \(outcome.reason ?? "응답 없음")"
            }
            return .failed(reason: "초기 경로 실패 · " + parts.joined(separator: " / "),
                           detail: "초기 경로 전부 실패 · " + parts.joined(separator: " · "))
        }
        func othersFor(_ id: String, base: RouteData) -> [RouteData] {
            available.filter { item in
                item.id != id && !RouteGeometrySupport.isFaithful(base.points, item.base.points)
            }.map(\.base)
        }
        // 후보별 자동 경유지 추출·검증도 병렬로 진행한다(검증 재탐색은 후보의 엔진으로).
        var optionByID: [String: OptionOutcome] = [:]
        await withTaskGroup(of: (String, OptionOutcome).self) { group in
            for item in available {
                group.addTask {
                    let outcome = await $naverContext.withValue(item.engine == .naver ? naver : nil) {
                        await option(for: item.base, priority: item.id,
                                     others: othersFor(item.id, base: item.base),
                                     hasComparison: available.count > 1,
                                     originLat: originLat, originLon: originLon,
                                     manualWaypoints: manualWaypoints, final: final,
                                     apiKey: key, naver: naver, autoSwitchKm: autoSwitchKm)
                    }
                    return (item.id, outcome)
                }
            }
            for await (id, outcome) in group { optionByID[id] = outcome }
        }
        var notes: [String] = []
        for item in outcomes {
            if let outcome = optionByID[item.id] {
                notes.append(outcome.diagnostic)
            } else if let fetchOutcome = item.outcome {
                notes.append("\(item.id) 초기 실패(\(fetchOutcome.reason ?? "응답 없음"))")
            }
        }
        let optionCandidates: [(id: String, engine: RouteEngine, base: RouteData, option: RouteOption)] =
            available.compactMap { item in
                guard let option = optionByID[item.id]?.option else { return nil }
                var labeled = option
                labeled.provider = item.engine
                                return (item.id, item.engine, item.base, labeled)
            }
        guard !optionCandidates.isEmpty else {
            return .failed(reason: "경로 후보 없음",
                           detail: "초기 경로는 있으나 후보 구성 실패 · " + notes.joined(separator: " · "))
        }
        // 100% 같은 후보는 하나로 합쳐 표시하고 동일 안내를 남긴다.
        let grouped = identicalRouteGroups(optionCandidates.map { (id: $0.id, base: $0.base) }) { first, second in
            let a = optionCandidates[first].option
            let b = optionCandidates[second].option
            guard a.tollFare == b.tollFare, a.autoWaypointNote == b.autoWaypointNote,
                  a.autoSwitchAllowed == b.autoSwitchAllowed,
                  abs(a.distanceMeters - b.distanceMeters) <= identicalDistanceToleranceM,
                  abs(a.durationSeconds - b.durationSeconds) <= identicalDurationToleranceSec,
                  a.autoWaypoints.count == b.autoWaypoints.count else { return false }
            if a.isFreeRoad || b.isFreeRoad {
                guard a.tollFare == 0, a.autoWaypointNote == nil else { return false }
            }
            func geometry(_ option: RouteOption) -> [RouteGeometrySupport.Point] {
                var along = 0.0
                return option.polyline.enumerated().map { index, point in
                    if index > 0 {
                        let prev = option.polyline[index - 1]
                        along += CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                            .distance(from: CLLocation(latitude: point.latitude, longitude: point.longitude))
                    }
                    return (lat: point.latitude, lon: point.longitude, alongM: along)
                }
            }
            return RouteGeometrySupport.isFaithful(geometry(a), geometry(b))
        }
        let options = grouped.representativeIndices.map { optionCandidates[$0].option }
        let defaultID = options.reduce(options[0]) { best, item in
            if (best.autoWaypointNote == nil) != (item.autoWaypointNote == nil) {
                return item.autoWaypointNote == nil ? item : best
            }
            return item.durationSeconds < best.durationSeconds ? item : best
        }.id
        let maxAuto = options.map { $0.autoWaypoints.count }.max() ?? 0
        let planNote = maxAuto > 0
            ? "경로 후보 \(options.count)개 · 자동 경유지 \(maxAuto)곳 자동 등록"
            : "경로 후보 \(options.count)개 · 자동 경유지 없음"
        let diagnostic = "후보 \(options.count)개 · " + notes.joined(separator: " · ")
            + (grouped.notice.map { " · \($0)" } ?? "")
        return .planned(Plan(options: options,
                             defaultOptionID: defaultID,
                             note: planNote,
                             diagnostic: diagnostic,
                             identicalNotice: grouped.notice))
    }

    /// 후보 경로 1개에서 자동 경유지(분기 개수·길이 기준, 안전 상한 10곳)를 뽑고,
    /// 자동 경유지를 끼운 경로를 다시 받아 도착 시간 증가(무료 도로는 유료 요금 0원까지)를 검증한다.
    /// 성공하면 RouteOption을 돌려준다.
    /// - `others`가 있으면 쌍별로 연속 갈라진 구간에서 전환 반경을 확보할 수 있는
    ///   안전한 지점을 고른다. 갈라진 구간에 지점을 못 찾으면
    ///   합쳐진 구간(위치 비율 50%)으로 대체하지 않고, 자동 경유지 없이 안내 문구만 남긴다.
    /// - 후보별 도착 시간 검증 시도는 최대 6회로 캡을 걸어 팝업 로딩 지연을 막는다. 형태 불일치·유료 이탈 시 이탈 지점 핀을 보강해 재검증한다(0.8.27).
    /// - 무료 도로(FREE)는 avoid 없이(유료 허용, RECOMMEND) 재탐색해 유료 요금(toll)이 0원인지 확인하고,
    ///   시도 캡 안에 0원이 없으면 유료 요금이 가장 작은 후보를 채택해 진단 로그에 솔직히 남긴다(0.7.188).
    /// - 전체 재검증 또는 단독 접근 확인에 실패한 자동 핀은 제외한다.
    ///   안전한 핀이 없으면 자동 경유지 없이 지도 확인 팝업을 띄운다(자동 전송 금지).
    private static func option(for base: RouteData?, priority: String,
                               others: [RouteData], hasComparison: Bool = true,
                               originLat: Double, originLon: Double,
                               manualWaypoints: [StopDraft], final: StopDraft,
                               apiKey: String, naver: NaverMapsCredentials? = nil,
                               autoSwitchKm: Double) async -> OptionOutcome {
        guard let base else { return OptionOutcome(option: nil, diagnostic: "\(priority) 초기 경로 없음") }
        let timeBudget = max(180.0, base.durationSec * 0.05)
        // 자동 경유지 안전 상한 10곳(0.8.27). 수동 경유지는 기존 동작 그대로 두고 그 위에 얹는다.
        let capAuto = maxAutoWaypoints
        let totalCap = manualWaypoints.count + capAuto

        // 시도할 자동 경유지 지점 조합 목록. 위에서부터 순서대로 시간 검증한다(최대 maxValidationAttempts회).
        var candidateSets: [[AutoWaypointCandidate]] = []
        var candidateNote = ""
        var branchRequirementCount = 0
        let highwayWindows = RouteGeometrySupport.highwayAnchorWindows(
            roads: base.roads.map { .init(name: $0.name, startM: $0.startM, endM: $0.endM,
                                         highway: isHighwayRoad($0.name)) },
            routeLength: base.points.last?.alongM ?? base.distanceM,
            manualStops: base.sectionBoundsM)

        var branchDiagnostics = RouteCandidateDiagnostics()
        // 0.8.52/0.8.53: 보호구간 핀 재선정·단독 조합 재검증 상태. 모든 반환 경로에서 진단에 반영한다.
        var reselector = ProtectionPinReselection()
        var singleRecovery = SinglePinRecovery()
        var singleRecoveryQueue: [AutoWaypointCandidate] = []
        // 0.8.57: 전체 경로 불일치 시 핀 축소 조합(예: 1곳 단독) 재검증 상태.
        var subsetRecovery = PinSubsetRecovery()
        // 0.8.57: 일반 분기·FREE 갈라진 구간 + 고속 보호 구간 대체 후보(요구 ID별).
        var alternatesByRequirement: [Int: [AutoWaypointCandidate]] = [:]
        var protectionExclusions = AlternateExclusionTally()
        func syncRecoveryDiagnostics() {
            branchDiagnostics.protectionReselectAttempts = reselector.attempts
            branchDiagnostics.protectionReselectAccepted = reselector.accepted
            branchDiagnostics.singlePinRecoveryAttempts = singleRecovery.attempts
            branchDiagnostics.subsetRecoveryAttempts = subsetRecovery.attempts
        }
        if !others.isEmpty {
            let branchPlan = divergentCandidateSets(in: base, others: others,
                                                   capAuto: capAuto)
            candidateSets = branchPlan.sets
            branchRequirementCount = branchPlan.requirementCount
            branchDiagnostics.divergenceWindows = branchPlan.windowCount
            branchDiagnostics.unresolvedAlternatives = branchPlan.unresolvedCount
            branchDiagnostics.pooledCandidates = branchPlan.poolCount
            branchDiagnostics.selectedCandidates = candidateSets.first?.count ?? 0
            branchDiagnostics.generationDroppedCorridor = branchPlan.droppedCorridor
            alternatesByRequirement = branchPlan.alternates
            protectionExclusions.merge(branchPlan.alternateExclusions)
            if candidateSets.isEmpty {
                guard !highwayWindows.isEmpty else {
                    syncRecoveryDiagnostics()
                    return OptionOutcome(option: plainOption(base: base, priority: priority,
                                            manualWaypoints: manualWaypoints, autoSwitchKm: autoSwitchKm,
                                            note: "분기 구분 가능한 안전 경유지 없음 · 차량 경로 다를 수 있음"),
                        diagnostic: "\(priority) 분기 구분 가능한 안전 경유지 없음 · \(branchDiagnostics.summary)")
                }
                candidateSets = [[]]
            }
            candidateNote = "갈라진 구간 후보 \(candidateSets.first?.count ?? 0)곳"
        } else if !hasComparison {
            return OptionOutcome(
                option: plainOption(base: base, priority: priority,
                                    manualWaypoints: manualWaypoints, autoSwitchKm: autoSwitchKm,
                                    note: priority == "FREE" ? "비교 불가 · 자동 경유지 제외 · 무료 경로 미확인" : "비교 불가 · 자동 경유지 제외"),
                diagnostic: "\(priority) 비교 불가 · 자동 경유지 제외")
        } else {
            // Known alternatives agree; check the ordinary route without automatic pins.
            // FREE must succeed WITHOUT avoid=toll rather than assuming that a free-route request proves it.
            candidateSets = [[]]
            candidateNote = "동일 경로 · 자동 경유지 0곳 재검증"
        }

        // 0.8.52/0.8.53/0.8.57: 보호 구간별 같은 구간 안 대체 후보(첫 후보 + 최대 2개). 단독 접근 불일치나
        // 전체 경로 불일치로 핀을 바꿔야 할 때 같은 제공자로 전체/단독을 다시 검증할 후보로만 쓴다.
        // 0.8.53: 기존 분기 핀이 보호 창을 덮어도 대체 후보를 항상 수집한다.
        // 0.8.57: 일반 분기·FREE 갈라진 구간 대체 후보는 alternatesByRequirement에 이미 담겨 있고,
        // 여기서는 고속 보호 창 대체 후보와 "보호대체후보 0개"의 제외 사유 개수를 남긴다.
        // Preserve branch coverage and add mainline anchors at entry/exit only
        // if there is no qualifying existing/manual pin in a long named corridor.
        // Use a distinct requirement ID so minimization cannot remove it.
        if !highwayWindows.isEmpty {
            let requirementBase = branchRequirementCount
            let samples = RouteGeometrySupport.sampled(base.points, step: 80)
            let approachSamples = RouteGeometrySupport.sampled(base.points, step: 40)
            candidateSets = candidateSets.enumerated().map { setIndex, existing in
                var pins = existing
                for (offset, window) in highwayWindows.enumerated() {
                    let requirement = requirementBase + offset
                    // 첫(대표) 조합 기준으로 보호 창 제외 사유를 한 번만 센다(비식별 개수).
                    let countable = setIndex == 0
                    let coveringIndex = pins.firstIndex(where: {
                        window.range.contains($0.alongM) && $0.road == window.name
                    })
                    if let index = coveringIndex {
                        pins[index].branchRequirementIDs.append(requirement)
                    } else {
                        guard pins.count < capAuto else {
                            if countable { protectionExclusions.record(.boundary) }
                            continue
                        }
                    }
                    var eligible: [RouteGeometrySupport.Point] = []
                    var sawWindowSample = false
                    for point in samples where window.range.contains(point.alongM) {
                        sawWindowSample = true
                        let along = point.alongM
                        guard roadName(in: base, at: along - 150) == window.name,
                              roadName(in: base, at: along) == window.name,
                              roadName(in: base, at: along + 150) == window.name else {
                            if countable { protectionExclusions.record(.roadName) }
                            continue
                        }
                        guard !base.guideAlongM.contains(where: { abs($0 - along) < relaxedGuideAvoidM }),
                              !base.sectionBoundsM.contains(where: { abs($0 - along) < relaxedGuideAvoidM }) else {
                            if countable { protectionExclusions.record(.boundary) }
                            continue
                        }
                        guard pins.allSatisfy({ abs($0.alongM - along) >= max(180, ($0.branchRadiusM ?? $0.switchKm * 1000) + 150) }) else {
                            if countable { protectionExclusions.record(.spacing) }
                            continue
                        }
                        guard let before = pointAt(in: base, alongM: along - 150),
                              let after = pointAt(in: base, alongM: along + 150) else {
                            if countable { protectionExclusions.record(.boundary) }
                            continue
                        }
                        guard bearingChange(before: before, mid: (point.lat, point.lon), after: after) <= 20 else {
                            if countable { protectionExclusions.record(.turn) }
                            continue
                        }
                        eligible.append(point)
                    }
                    if countable && !sawWindowSample { protectionExclusions.record(.boundary) }
                    guard !eligible.isEmpty else {
                        if countable { protectionExclusions.zeroWindows += 1 }
                        continue
                    }
                    let desired = BranchHandoffCorridor.maximumLead(highway: true) / 1000
                    let maximum = BranchHandoffCorridor.maximumLead(highway: true)
                    let minimum = BranchHandoffCorridor.minimumLead(highway: true)
                    func approachStart(_ point: RouteGeometrySupport.Point) -> Double {
                        let priorGuide = base.guideAlongM.filter { $0 < point.alongM }.max() ?? 0
                        let priorManual = base.sectionBoundsM.filter { $0 < point.alongM }.max() ?? 0
                        let priorPin = pins.filter { $0.alongM < point.alongM }.map(\.alongM).max() ?? 0
                        return max(priorGuide + 100, max(priorManual, priorPin) + 80)
                    }
                    // Prefer 3–5 km evidence, then shorter but >=2 km, without
                    // moving an anchor outside its required protection window.
                    let ranked = eligible.sorted { l, r in
                        let left = min(maximum, l.alongM - approachStart(l))
                        let right = min(maximum, r.alongM - approachStart(r))
                        if left != right { return left > right }
                        return window.preferLate ? l.alongM > r.alongM : l.alongM < r.alongM
                    }
                    var windowCandidates: [AutoWaypointCandidate] = []
                    // 0.8.53: 기존 핀(있으면)을 기준으로 두고, 대체 후보는 그 핀과 ≥300m 떨어진 다른 위치만 담는다.
                    var spacingAnchors: [Double] = coveringIndex.map { index in [pins[index].alongM] } ?? []
                    // 0.8.53: ranked.prefix(12) 제한 제거 — 상위 12개가 300m 안에 몰려도 전체를 순회해
                    // 서로 ≥300m 떨어진 후보를 최대 maxWindowCandidates개까지 확보한다(기존 조건 그대로).
                    for point in ranked {
                        let earliest = approachStart(point)
                        guard point.alongM - earliest >= minimum + 120 else {
                            if countable { protectionExclusions.record(.approach) }
                            continue
                        }
                        guard ProtectionWindowAlternates.isSpaced(alongM: point.alongM, from: spacingAnchors) else {
                            if countable { protectionExclusions.record(.spacing) }
                            continue
                        }
                        let evidence = approachSamples.map { p in
                            p.alongM >= earliest && p.alongM <= point.alongM - minimum
                                && roadName(in: base, at: p.alongM - 200) == window.name
                                && roadName(in: base, at: p.alongM) == window.name
                                && roadName(in: base, at: p.alongM + 100) == window.name
                        }
                        if let corridor = BranchHandoffCorridor.make(points: approachSamples,
                            eligible: evidence, pin: point, maximumAheadM: maximum,
                            requiredRoadName: window.name, minimumAheadM: minimum),
                           corridor.hasVerifiedMinimumLead {
                            windowCandidates.append(AutoWaypointCandidate(
                                alongM: point.alongM, lat: point.lat, lon: point.lon,
                                road: window.name, desiredSwitchKm: desired, switchKm: desired,
                                highway: true, branchRadiusM: 50,
                                branchRequirementIDs: [requirement], earlyHandoff: corridor))
                            spacingAnchors.append(point.alongM)
                            if windowCandidates.count >= ProtectionWindowAlternates.maxWindowCandidates { break }
                        } else if countable {
                            protectionExclusions.record(.corridor)
                        }
                    }
                    if coveringIndex != nil {
                        // 기존 분기 핀은 그대로 두고, 같은 구간 안 다른 위치만 대체 후보로 보관한다.
                        if !windowCandidates.isEmpty {
                            alternatesByRequirement[requirement] = windowCandidates
                        } else if countable {
                            protectionExclusions.zeroWindows += 1
                        }
                        continue
                    }
                    guard let selected = windowCandidates.first else {
                        if countable { protectionExclusions.zeroWindows += 1 }
                        continue
                    }
                    pins.append(selected)
                    if windowCandidates.count > 1 {
                        alternatesByRequirement[requirement] = Array(windowCandidates.dropFirst())
                    }
                }
                return pins.sorted { $0.alongM < $1.alongM }
            }
            branchRequirementCount += highwayWindows.count
            candidateNote += " · 고속화도로 주요 구간 보호 \(highwayWindows.count)구간"
        }
        branchDiagnostics.highwayProtectionWindows = highwayWindows.count
        // 0.8.57: 일반 분기·FREE 갈라진 구간 대체 후보까지 포함한 전체 대체 후보 수 + 제외 사유.
        branchDiagnostics.protectionAlternates = alternatesByRequirement.values.reduce(0) { $0 + $1.count }
        branchDiagnostics.protectionExclusions = protectionExclusions

        var attempts = 0
        // 0.8.52/0.8.53/0.8.57: 같은 보호 구간 재선정·단독 조합 재검증·핀 축소 조합 재검증 몫을 상한에 둔다.
        let attemptCap = maxValidationAttempts + ProtectionPinReselection.attemptLimit
            + SinglePinRecovery.attemptLimit + PinSubsetRecovery.attemptLimit
        var failureNotes: [String] = []
        var tollFallback: (option: RouteOption, toll: Int?, diagnostic: String)? = nil
        var bestHandoff: (option: RouteOption, diagnostic: String, covered: Int)?
        var stopValidation = false
        var excludedPinPositions = Set<Double>()
        var failedLegPins = Set<Double>()
        var untestedLegPins = Set<Double>()
        var legAttempts = 0
        // NAVER has two parallel options and a common 40/min request gate.
        // Reserve room for their initial queries and live guide; both the full
        // route and standalone legs consume this per-option combined budget.
        let providerBudget = naverContext == nil ? 30 : 18
        var legAttemptCap = 12
        func legVerificationSummary(excluding verified: [AutoWaypointCandidate] = []) -> String {
            let retained = Set(verified.map(\.alongM))
            let failed = failedLegPins.subtracting(retained)
            let untested = untestedLegPins.subtracting(retained).subtracting(failed)
            return "단독 접근 불일치 \(failed.count)곳 · 단독 접근 미확인(미시도/응답실패) \(untested.count)곳 · 단독 조회 \(legAttempts)회"
        }
        func mustStopProvider(_ outcome: FetchOutcome) -> Bool {
            if outcome.network { return true }
            guard let reason = outcome.reason else { return false }
            return reason.contains("요청 한도") || reason.contains("HTTP 429") ||
                   reason.contains("HTTP 401") || reason.contains("HTTP 403") ||
                   reason.contains("통신 시간 초과") || reason.contains("인터넷 연결") ||
                   reason.contains("서버 연결 실패") || reason.contains("요청 취소")
        }
        var checkedSets: [[Double]: FetchOutcome] = [:]
        func checkPins(_ pins: [AutoWaypointCandidate]) async -> FetchOutcome? {
            let key = pins.map(\.alongM)
            if let cached = checkedSets[key] { return cached }
            guard attempts < attemptCap, attempts + legAttempts < providerBudget,
                  !Task.isCancelled, !stopValidation else { return nil }
            attempts += 1
            let merged = mergedPlaces(manual: manualWaypoints, auto: pins, base: base)
            let result = await fetch(originLat: originLat, originLon: originLon,
                                     waypoints: merged.places, final: final.place,
                                     apiKey: apiKey, priority: "RECOMMEND", avoid: nil)
            checkedSets[key] = result
            if mustStopProvider(result) { stopValidation = true }
            return result
        }
        func shapeAndPinsMatch(_ route: RouteData, pins: [AutoWaypointCandidate]) -> Bool {
            RouteGeometrySupport.isFaithful(base.points, route.points) && pins.allSatisfy { pin in
                guard let radius = pin.branchRadiusM else { return false }
                let point: RouteGeometrySupport.Point = (lat: pin.lat, lon: pin.lon, alongM: pin.alongM)
                return (RouteGeometrySupport.distances(from: [point], to: route.points).first ?? .infinity)
                    <= min(25, radius / 2)
            }
        }
        func requiredStandaloneEdges(_ pins: [AutoWaypointCandidate]) -> Int {
            // One incoming and outgoing edge per contiguous group of automatic
            // pins, plus the edges between pins in that group.
            let groups = Set(pins.map { pin in base.sectionBoundsM.filter { $0 < pin.alongM }.count })
            return pins.count + groups.count
        }
        func metadata(_ pins: [AutoWaypointCandidate]) -> [RouteGeometrySupport.BranchCandidate] {
            pins.map { .init(alongM: $0.alongM, score: $0.score,
                            radiusM: $0.branchRadiusM ?? 0, requirements: $0.branchRequirementIDs) }
        }

        // Keep only usable ordered approach geometry after all preceding stops.
        // Ineligible synthetic pins are not sent; real manual stops are untouched.
        func geometryEligible(_ pins: [AutoWaypointCandidate], route: RouteData) -> [AutoWaypointCandidate] {
            guard base.sectionBoundsM.count == manualWaypoints.count else { return [] }
            var kept: [AutoWaypointCandidate] = []
            for var pin in pins.sorted(by: { $0.alongM < $1.alongM }) {
                let priorManual = base.sectionBoundsM.filter { $0 < pin.alongM }.max() ?? 0
                let priorAuto = kept.last?.alongM ?? 0
                guard let corridor = pin.earlyHandoff?.validated(after: max(priorManual, priorAuto),
                                                                    against: route.points),
                      corridor.hasVerifiedMinimumLead,
                      corridor.minimumAheadM == BranchHandoffCorridor.minimumLead(highway: pin.highway) else {
                    excludedPinPositions.insert(pin.alongM)
                    branchDiagnostics.geometryExcluded += 1
                    continue
                }
                pin.earlyHandoff = corridor
                kept.append(pin)
            }
            return kept
        }

        // A multi-leg via can snap differently if used as a destination alone.
        // Check each edge touching an automatic pin, including departure from
        // the previous pin's first eligible handoff point. Bounded, cached,
        // same-provider requests; a failure never produces a synthetic pin.
        struct LegAnchor {
            var alongM: Double
            var place: DestinationPlace
            var pin: AutoWaypointCandidate?
        }
        var legCache: [[Double]: FetchOutcome] = [:]
        // 0.8.59: via 보조 조회·네이버 교차검증은 옵션 전체에서 누적 예산·상한을 센다.
        // (기존에는 standaloneEligible 호출마다 지역 변수로 초기화돼 호출 사이 예산이 새었다.)
        var viaAttempts = 0
        var viaCache: [[Double]: FetchOutcome] = [:]
        var viaCrossCheckAttempts = 0
        var viaCrossCheckCache: [[Double]: FetchOutcome] = [:]

        /// 0.8.59: `via`로만 승인된 핀의 자동 전환(단일 destination 전송) 전에 네이버 단독
        /// `destination` 응답을 교차 검증한다. 같은 본선·방향(≤45°)·핀 근접·전환 거리
        /// (조기 진입 여유)를 모두 확인해야 `allowed`, 아니면 `manual`(수동 유지)과 이유를 남긴다.
        func naverAutoSwitchDecision(pin: AutoWaypointCandidate, radius: Double,
                                     start: Double, toAlongM: Double, lat: Double, lon: Double,
                                     place: DestinationPlace, afterAlongM: Double,
                                     expected: [RouteGeometrySupport.Point],
                                     crossCheckCap: Int) async -> ViaAutoSwitchPolicy.Decision {
            let naverReady = naver?.ready == true
            guard naverReady, let naver else {
                let decision = ViaAutoSwitchPolicy.Decision.manual(reason: "네이버 키 없음")
                branchDiagnostics.recordViaCrossCheck(allowed: false,
                    detail: ViaAutoSwitchPolicy.detail(decision, touchingPins: 1))
                return decision
            }
            let key: [Double] = [start, toAlongM, lat, lon, place.latitude, place.longitude]
            var outcome = viaCrossCheckCache[key]
            if outcome == nil, viaCrossCheckAttempts < crossCheckCap, !stopValidation, !Task.isCancelled {
                viaCrossCheckAttempts += 1
                branchDiagnostics.viaCrossCheckAttempts = viaCrossCheckAttempts
                let result = await $naverContext.withValue(naver) {
                    await fetch(originLat: lat, originLon: lon, waypoints: [],
                                final: place, apiKey: apiKey, priority: "RECOMMEND", avoid: nil)
                }
                if mustStopProvider(result) { stopValidation = true }
                viaCrossCheckCache[key] = result
                outcome = result
            }
            let naverRoute = outcome?.route
            let sameMainline = naverRoute.map {
                RouteGeometrySupport.crossProviderDestinationConfirms(
                    expected: expected, destinationRoute: $0.points,
                    pinToleranceM: ViaAutoSwitchPolicy.pinToleranceM(branchRadiusM: radius))
            } ?? false
            let switchLeadValid = naverRoute.map {
                pin.earlyHandoff?.validated(after: afterAlongM, against: $0.points)?.hasVerifiedMinimumLead == true
            } ?? false
            let decision = ViaAutoSwitchPolicy.decision(
                naverKeyAvailable: true,
                responseReceived: naverRoute != nil,
                sameMainlineAndDirection: sameMainline,
                switchLeadValid: switchLeadValid)
            branchDiagnostics.recordViaCrossCheck(
                allowed: decision.isAllowed,
                detail: ViaAutoSwitchPolicy.detail(decision, touchingPins: 1))
            return decision
        }

        func standaloneEligible(_ pins: [AutoWaypointCandidate]) async
            -> (kept: [AutoWaypointCandidate], mismatch: Int, unverified: Int, skipped: Int) {
            guard !pins.isEmpty, base.sectionBoundsM.count == manualWaypoints.count,
                  let startM = base.points.first?.alongM, let endM = base.points.last?.alongM else {
                return ([], 0, 0, 0)
            }
            // A route with 10 pins can have 16 independent adjacent edges.
            // Allow two edges per pin plus a small reserve for revised topology,
            // while respecting one combined cap per provider option.
            legAttemptCap = max(legAttemptCap, min(24, pins.count * 2 + 4))
            var anchors: [LegAnchor] = [
                .init(alongM: startM, place: .init(name: "출발지", roadAddress: "", lotAddress: "",
                                                  latitude: originLat, longitude: originLon), pin: nil)]
            anchors += zip(base.sectionBoundsM, manualWaypoints).map { bound, stop in
                LegAnchor(alongM: bound, place: stop.place, pin: nil)
            }
            anchors += pins.map { pin in
                LegAnchor(alongM: pin.alongM,
                          place: DestinationPlace(name: "추천경로 경유지", roadAddress: pin.road, lotAddress: "",
                                                  latitude: pin.lat, longitude: pin.lon), pin: pin)
            }
            anchors.append(.init(alongM: endM, place: final.place, pin: nil))
            anchors.sort { $0.alongM < $1.alongM }
            var rejected = Set<Double>()
            var failed = Set<Double>()
            var untested = Set<Double>()
            var skippedAfterReject = 0
            // A static tangent is appropriate only for a previously verified
            // automatic pin's actual early-handoff departure, not an arbitrary
            // manual stop or the user's unknown current heading.
            func departureAngle(from node: BranchHandoffCorridor.Node?, endM: Double) -> Int? {
                guard naverContext == nil, let node, node.alongM + 80 < endM,
                      let a = pointAt(in: base, alongM: node.alongM),
                      let b = pointAt(in: base, alongM: node.alongM + 40),
                      let c = pointAt(in: base, alongM: node.alongM + 80),
                      CLLocation(latitude: node.lat, longitude: node.lon)
                        .distance(from: CLLocation(latitude: a.lat, longitude: a.lon)) <= 25,
                      bearingChange(before: a, mid: b, after: c) <= 20,
                      CLLocation(latitude: a.lat, longitude: a.lon)
                        .distance(from: CLLocation(latitude: b.lat, longitude: b.lon)) >= 25,
                      CLLocation(latitude: b.lat, longitude: b.lon)
                        .distance(from: CLLocation(latitude: c.lat, longitude: c.lon)) >= 25 else { return nil }
                let dx = (b.lon - a.lon) * cos(a.lat * .pi / 180)
                let dy = b.lat - a.lat
                let angle = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
                return angle.isFinite ? Int(angle.rounded()) % 360 : nil
            }
            var viaAutoSwitchDecisions: [Double: ViaAutoSwitchPolicy.Decision] = [:]
            let viaAttemptCap = StandaloneBoundaryPolicy.viaAttemptCap(pinCount: pins.count)
            let viaCrossCheckCap = viaAttemptCap
            let anchorPairs: [(LegAnchor, LegAnchor)] = Array(zip(anchors, anchors.dropFirst()))
            for (anchorIndex, pair) in anchorPairs.enumerated() where pair.0.pin != nil || pair.1.pin != nil {
                let from = pair.0
                let to = pair.1
                // If an earlier edge forced removal, the next edge will be
                // checked after the exact reduced set is re-fetched.
                if let fromPin = from.pin, rejected.contains(fromPin.alongM) {
                    skippedAfterReject += 1
                    continue
                }
                let touching = [from.pin?.alongM, to.pin?.alongM].compactMap { $0 }
                let startNode = from.pin?.earlyHandoff?.runs.flatMap { $0 }.min(by: { $0.alongM < $1.alongM })
                let start = startNode?.alongM ?? from.alongM
                let lat = startNode?.lat ?? from.place.latitude
                let lon = startNode?.lon ?? from.place.longitude
                let angle = departureAngle(from: startNode, endM: to.alongM)
                let key = [start, to.alongM, lat, lon, to.place.latitude, to.place.longitude, Double(angle ?? -1)]
                var response = legCache[key]
                if response == nil, legAttempts < legAttemptCap,
                   // Reserve one full-route call to verify an exact reduced set.
                   attempts + legAttempts < providerBudget - 1,
                   !stopValidation, !Task.isCancelled, to.alongM > start {
                    legAttempts += 1
                    let result = await fetch(originLat: lat, originLon: lon, waypoints: [],
                                               final: to.place, apiKey: apiKey, priority: "RECOMMEND", avoid: nil,
                                               originAngle: angle)
                    if mustStopProvider(result) { stopValidation = true }
                    legCache[key] = result
                    response = result
                }
                var expected: [RouteGeometrySupport.Point] = []
                if let expectedA = RouteGeometrySupport.point(at: start, in: base.points),
                   let expectedB = RouteGeometrySupport.point(at: to.alongM, in: base.points),
                   to.alongM > start {
                    expected = [expectedA] + base.points.filter { $0.alongM > start && $0.alongM < to.alongM } + [expectedB]
                }
                guard let route = response?.route, expected.count >= 2,
                      let actualStart = route.points.first, let actualEnd = route.points.last else {
                    // Budget, cancellation, throttling and missing response are
                    // absence of evidence, never proof a route diverged.
                    untested.formUnion(touching)
                    rejected.formUnion(touching)
                    branchDiagnostics.standaloneFailures.record(startGapM: nil, endGapM: nil,
                        shapeMatched: false, earlyHandoffValid: nil, touchingPins: touching.count)
                    branchDiagnostics.recordStandaloneDetail(StandaloneFailureTally.reason(
                        startGapM: nil, endGapM: nil, shapeMatched: false,
                        earlyHandoffValid: nil, touchingPins: touching.count))
                    continue
                }
                // 0.8.53: 실패 사유를 비식별 수치로 남긴다(좌표·장소명 없음).
                let startGap = RouteGeometrySupport.distances(from: [expected[0]], to: [actualStart]).first
                let endGap = RouteGeometrySupport.distances(from: [expected[expected.count - 1]], to: [actualEnd]).first
                let shapeMatched = RouteGeometrySupport.orderedTollGeometryMatches(expected, route.points)
                let earlyHandoffValid = to.pin.map({
                    $0.earlyHandoff?.validated(after: from.alongM, against: route.points)?.hasVerifiedMinimumLead == true
                }) ?? true
                let strictLegMatch = RouteGeometrySupport.standaloneLegMatches(expected, route.points)
                // 0.8.58: 카카오가 핀을 destination으로 보낼 때 옆 차로/노드로 25m를 살짝 넘게
                // 스냅되는 경우가 있다. 같은 방향(≤45°)·끝점 직전 본선 연속이 확인된 국소 경계
                // 오차만 `via`(핀을 waypoint로 넣은 호출) 보조 확인까지 통과하면 인정한다.
                // 반대 차로·다른 노드·나란한 다른 도로는 계속 제외하며, 전체 경로 검증·핀 위치·
                // FREE tollFare==0 게이트는 그대로 따른다.
                // 0.8.59: 카카오 `destination` 단독 호출이 고속도로 본선 좌표를 주변 지도로 크게
                // 스냅해 25m를 넘는 오차·반대 방향을 내는 사례가 실주행에서 확인됐다. strict 실패 +
                // 카카오 엔진이면 국소 경계 통과 여부와 무관하게 `via` 접근 검증을 시도한다
                // (StandaloneBoundaryPolicy 기준은 그대로 별도 분류로 유지). 승인 시 조기 전환
                // 코리도어를 via 경로에서도 확인하고, via로만 승인된 핀은 자동 전환(단일
                // destination) 대신 네이버 단독 destination 교차 검증을 통과해야
                // autoSwitchAllowed로 인정하며 미통과는 수동 유지로 남긴다.
                var localBoundaryApproved = false
                var viaDirectApproved = false
                var viaHandoffValid = false
                var boundarySnap: RouteGeometrySupport.EndpointSnap?
                var viaDirectSnap: RouteGeometrySupport.EndpointSnap?
                // `earlyHandoffValid`는 destination 단독 응답 기준이다. 카카오 destination
                // 스냅이 본선을 벗어난 응답을 주면 이 값이 false가 되므로, via를 시도하는
                // 조건에는 넣지 않고 승인된 via 경로 기준의 조기 전환 검증(viaHandoffValid)을
                // 별도로 요구한다.
                if !strictLegMatch, naverContext == nil,
                   let pin = to.pin, let radius = pin.branchRadiusM,
                   radius.isFinite, radius > 0,
                   let startGapValue = startGap, startGapValue.isFinite,
                   startGapValue <= StandaloneBoundaryPolicy.strictToleranceM {
                    let measured = RouteGeometrySupport.endpointSnap(expected: expected, actual: route.points)
                    let snap = measured.map {
                        StandaloneBoundaryPolicy.Snap(
                            totalGapM: $0.totalGapM, lateralM: $0.lateralM,
                            longitudinalM: $0.longitudinalM,
                            directionDeltaDegrees: $0.directionDeltaDegrees,
                            bodyMaxDeviationM: $0.bodyMaxDeviationM)
                    }
                    let allowsLocalBoundary = snap.map {
                        StandaloneBoundaryPolicy.allowsLocalBoundary(
                            startGapM: startGapValue, snap: $0, branchRadiusM: radius,
                            shapeMatched: shapeMatched)
                    } ?? false
                    let nextAnchor = anchorIndex + 2 < anchors.count ? anchors[anchorIndex + 2] : nil
                    let viaDestination = nextAnchor.flatMap { $0.alongM > to.alongM ? $0 : nil } ?? anchors.last
                    if let viaDestination, viaDestination.alongM > to.alongM {
                        let viaKey: [Double] = [start, to.alongM, lat, lon,
                                                to.place.latitude, to.place.longitude,
                                                viaDestination.place.latitude, viaDestination.place.longitude]
                        var viaResponse = viaCache[viaKey]
                        if viaResponse == nil, viaAttempts < viaAttemptCap,
                           attempts + legAttempts + viaAttempts < providerBudget - 1,
                           !stopValidation, !Task.isCancelled {
                            viaAttempts += 1
                            branchDiagnostics.viaCheckAttempts += 1
                            let result = await fetch(originLat: lat, originLon: lon,
                                                     waypoints: [to.place], final: viaDestination.place,
                                                     apiKey: apiKey, priority: "RECOMMEND", avoid: nil)
                            if mustStopProvider(result) { stopValidation = true }
                            viaCache[viaKey] = result
                            viaResponse = result
                        }
                        if let viaRoute = viaResponse?.route,
                           RouteGeometrySupport.viaApproachConfirms(
                               expected: expected, viaRoute: viaRoute.points,
                               pinToleranceM: StandaloneBoundaryPolicy.viaPinToleranceM(branchRadiusM: radius)) {
                            // 0.8.59: 핀의 조기 전환 코리도어는 승인하는 via 경로에서도
                            // 그대로 검증한다(전환 거리 조건 유지).
                            let viaHandoff = pin.earlyHandoff?.validated(after: from.alongM,
                                against: viaRoute.points)?.hasVerifiedMinimumLead == true
                            if viaHandoff {
                                viaHandoffValid = true
                                if allowsLocalBoundary && earlyHandoffValid {
                                    localBoundaryApproved = true
                                    boundarySnap = measured
                                } else {
                                    viaDirectApproved = true
                                    viaDirectSnap = measured
                                }
                                let crossDecision = await naverAutoSwitchDecision(
                                    pin: pin, radius: radius, start: start, toAlongM: to.alongM,
                                    lat: lat, lon: lon, place: to.place, afterAlongM: from.alongM,
                                    expected: expected, crossCheckCap: viaCrossCheckCap)
                                viaAutoSwitchDecisions[to.alongM] = crossDecision
                            } else {
                                branchDiagnostics.recordStandaloneDetail(
                                    "via조기전환미달(간선=\(min(max(touching.count, 0), 2)))")
                            }
                        }
                    }
                }
                guard (strictLegMatch || localBoundaryApproved || viaDirectApproved),
                      (earlyHandoffValid || viaHandoffValid) else {
                    failed.formUnion(touching)
                    rejected.formUnion(touching)
                    branchDiagnostics.standaloneFailures.record(startGapM: startGap, endGapM: endGap,
                        shapeMatched: shapeMatched, earlyHandoffValid: earlyHandoffValid, touchingPins: touching.count)
                    // 0.8.57: 실패 간선마다 도착점 오차·진행 방향·최대/누적 이탈(비율)을 비식별 수치로 남긴다.
                    // 0.8.58: 이탈 시작·재합류 위치·도착까지 거리까지 함께 남긴다(제외 없음).
                    branchDiagnostics.recordStandaloneDetail(StandaloneLegDetail.summary(
                        expected: expected, actual: route.points,
                        startGapM: startGap, endGapM: endGap, touchingPins: touching.count))
                    continue
                }
                if localBoundaryApproved, let boundarySnap {
                    branchDiagnostics.recordLocalBoundary(StandaloneBoundaryPolicy.acceptedDetail(
                        snap: .init(totalGapM: boundarySnap.totalGapM, lateralM: boundarySnap.lateralM,
                                    longitudinalM: boundarySnap.longitudinalM,
                                    directionDeltaDegrees: boundarySnap.directionDeltaDegrees,
                                    bodyMaxDeviationM: boundarySnap.bodyMaxDeviationM),
                        touchingPins: touching.count))
                }
                if viaDirectApproved {
                    let directSnap = viaDirectSnap.map {
                        StandaloneBoundaryPolicy.Snap(totalGapM: $0.totalGapM, lateralM: $0.lateralM,
                            longitudinalM: $0.longitudinalM,
                            directionDeltaDegrees: $0.directionDeltaDegrees,
                            bodyMaxDeviationM: $0.bodyMaxDeviationM)
                    }
                    branchDiagnostics.recordViaDirect(StandaloneBoundaryPolicy.viaDirectDetail(
                        snap: directSnap, touchingPins: touching.count))
                }
            }
            // A later, exact reduced topology may recover a prior pin. Remove
            // historical classifications for retained pins only after all its
            // incident edges are positively verified in the final set.
            failedLegPins.formUnion(failed)
            untestedLegPins.formUnion(untested)
            excludedPinPositions.formUnion(rejected)
            let keptPins = pins.filter { !rejected.contains($0.alongM) }.map { original -> AutoWaypointCandidate in
                var pin = original
                if let decision = viaAutoSwitchDecisions[original.alongM], !decision.isAllowed {
                    pin.autoSwitchAllowed = false
                }
                return pin
            }
            return (keptPins, failed.count, untested.count, skippedAfterReject)
        }

        var expandedSets = Set<[Double]>()
        for originalChosen in candidateSets {
            guard attempts < attemptCap, !stopValidation, !Task.isCancelled else { break }
            var chosen = geometryEligible(originalChosen, route: base)
            validation: while true {
                guard !Task.isCancelled,
                      expandedSets.insert(chosen.map(\.alongM)).inserted,
                      let check = await checkPins(chosen) else { break }
                guard var checkRoute = check.route else {
                    branchDiagnostics.fullRouteRejections += 1
                    failureNotes.append("\(chosen.count)곳 재경로 실패(\(check.reason ?? "응답 없음"))")
                    break validation
                }
                let durationOverSec = checkRoute.durationSec - (base.durationSec + timeBudget)
                let faithful = RouteGeometrySupport.isFaithful(base.points, checkRoute.points)
                let pinsMatched = chosen.allSatisfy { pin in
                    guard let radius = pin.branchRadiusM else { return false }
                    let point: RouteGeometrySupport.Point = (lat: pin.lat, lon: pin.lon, alongM: pin.alongM)
                    return (RouteGeometrySupport.distances(from: [point], to: checkRoute.points).first ?? .infinity)
                        <= min(25, radius / 2)
                }
                // 0.8.57: FREE(무료 도로)만 시간 1초 반올림 여유를 둔다. 형상·핀 위치 불일치는
                // 이 여유로 통과시키지 않고 기존 임계값을 그대로 유지한다.
                let durationExceeded = WholeRouteAcceptancePolicy.exceedsTime(
                    durationOverSec: durationOverSec, priority: priority)
                if durationExceeded || !faithful || !pinsMatched {
                    let reportableOver = WholeRouteAcceptancePolicy.reportableOverSeconds(
                        durationOverSec: durationOverSec, priority: priority)
                    branchDiagnostics.shapeOrTimeMismatches += 1
                    branchDiagnostics.mismatchReasons.record(durationOverSec: reportableOver,
                        shapeMatched: faithful, pinsMatched: pinsMatched, tollFare: checkRoute.tollFare)
                    // 0.8.58: 전체 경로 불일치도 앞부분·출도착을 빼지 않고 이탈 시작·재합류·
                    // 도착까지 거리를 비식별 수치로 남긴다(예: 공항 출구부 51m 실제 분기 구분).
                    if !faithful {
                        branchDiagnostics.recordWholeRouteMismatchDetail(
                            StandaloneLegDetail.wholeRouteSummary(expected: base.points, actual: checkRoute.points))
                    }
                    let mismatchReason = FullRouteMismatchTally.reason(durationOverSec: reportableOver,
                        shapeMatched: faithful, pinsMatched: pinsMatched, tollFare: checkRoute.tollFare)
                    failureNotes.append("\(chosen.count)곳 전체 경로 불일치(\(mismatchReason))")
                    reselector.finishVerification(fullyVerified: false)
                    // 0.8.53: 같은 보호 구간 대체 후보로 교체해 다시 검증한다(FREE 포함, 요청 한도·안전 게이트 유지).
                    if let choice = reselector.chooseNext(
                        planned: chosen.map {
                            ProtectionPinReselection.PlannedPin(alongM: $0.alongM,
                                                                requirementIDs: $0.branchRequirementIDs)
                        },
                        keptAlongM: [],
                        alternates: alternatesByRequirement.mapValues { $0.map { $0.alongM } }),
                       let backup = alternatesByRequirement[choice.requirementID]?.first(where: {
                           $0.alongM == choice.alongM
                       }),
                       let replacedIndex = chosen.firstIndex(where: { $0.alongM == choice.fromAlongM }) {
                        var replaced = chosen
                        replaced[replacedIndex] = backup
                        replaced.sort { $0.alongM < $1.alongM }
                        let trial = geometryEligible(replaced, route: base)
                        let trialKey = trial.map { $0.alongM }
                        if trial.count == chosen.count,
                           trialKey != chosen.map { $0.alongM },
                           !expandedSets.contains(trialKey) {
                            failureNotes.append("보호구간 대체 후보 교체 시도(같은 구간 대체 후보 \(trial.count)곳 조합)")
                            chosen = trial
                            continue validation
                        }
                        reselector.finishVerification(fullyVerified: false)
                    }
                    if chosen.count < capAuto,
                       let extra = detourCandidate(base: base, checkRoute: checkRoute, existing: chosen) {
                        let trial = geometryEligible(chosen + [extra], route: base)
                        if trial.map(\.alongM) != chosen.map(\.alongM) {
                            chosen = trial
                            continue validation
                        }
                    }
                    // 0.8.57: 핀 수가 2곳 이상인 조합이 전체 경로 불일치로 실패하면 바로 포기하지 않고
                    // 핀 수를 줄인 조합(예: 1곳 단독)을 같은 제공자로 다시 검증한다.
                    // 형상·무료 통행료 게이트는 그대로 엄격하며 시도 횟수를 제한한다.
                    var reducedChosen = false
                    while !reducedChosen,
                          let reduced = subsetRecovery.chooseNext(planned: chosen.map {
                              PinSubsetRecovery.PlannedPin(alongM: $0.alongM,
                                                           requirementIDs: $0.branchRequirementIDs)
                          }, excluding: expandedSets) {
                        let trialPins = chosen.filter { reduced.contains($0.alongM) }
                        let trial = geometryEligible(trialPins, route: base)
                        let trialKey = trial.map(\.alongM)
                        guard trial.count == reduced.count,
                              trialKey != chosen.map(\.alongM),
                              !expandedSets.contains(trialKey) else { continue }
                        failureNotes.append("전체 경로 불일치 → 핀 축소 재검증 시도(\(chosen.count)곳 → \(trial.count)곳)")
                        chosen = trial
                        reducedChosen = true
                    }
                    if reducedChosen { continue validation }
                    break validation
                }
                if priority != "FREE" || checkRoute.tollFare == 0 {
                    var removed = true
                    while removed, !Task.isCancelled, attempts < attemptCap, !stopValidation {
                        removed = false
                        for index in RouteGeometrySupport.removableBranchIndices(metadata(chosen)) {
                            var trial = chosen
                            trial.remove(at: index)
                            // Optional pruning must not consume the budget
                            // needed to positively verify the resulting legs.
                            guard attempts + legAttempts + requiredStandaloneEdges(trial) + 1 < providerBudget,
                                  let response = await checkPins(trial), let route = response.route,
                                  route.durationSec <= base.durationSec + timeBudget,
                                  shapeAndPinsMatch(route, pins: trial),
                                  priority != "FREE" || route.tollFare == 0 else { continue }
                            chosen = trial
                            checkRoute = route
                            removed = true
                            break
                        }
                    }
                }

                let geometricallyVerified = geometryEligible(chosen, route: checkRoute)
                let standalone = await standaloneEligible(geometricallyVerified)
                let verified = standalone.kept
                branchDiagnostics.legMismatch = max(branchDiagnostics.legMismatch,
                                                    failedLegPins.subtracting(Set(verified.map(\.alongM))).count)
                branchDiagnostics.legUnverified = max(branchDiagnostics.legUnverified,
                    untestedLegPins.subtracting(failedLegPins).subtracting(Set(verified.map(\.alongM))).count)
                branchDiagnostics.legSkippedAfterReject = max(branchDiagnostics.legSkippedAfterReject,
                                                             standalone.skipped)
                branchDiagnostics.legQueries = legAttempts
                if verified.count != chosen.count {
                    failureNotes.append("조기 전환/단독 접근 미검증 \(chosen.count - verified.count)곳 제외 · \(legVerificationSummary())")
                    reselector.finishVerification(fullyVerified: false)
                    let verifiedAlong = Set(verified.map { $0.alongM })
                    for pin in geometricallyVerified where !verifiedAlong.contains(pin.alongM)
                        && !singleRecoveryQueue.contains(where: { $0.alongM == pin.alongM }) {
                        singleRecoveryQueue.append(pin)
                    }
                    // 0.8.52: 같은 보호 구간에서 다른 후보를 재선정해 이 제공자의 전체 경로·단독
                    // 접근 요청으로 다시 검증한다. 다른 제공자의 통과 증거는 쓰지 않는다.
                    if let choice = reselector.chooseNext(
                        planned: chosen.map {
                            ProtectionPinReselection.PlannedPin(alongM: $0.alongM,
                                                                requirementIDs: $0.branchRequirementIDs)
                        },
                        keptAlongM: Set(verified.map { $0.alongM }),
                        alternates: alternatesByRequirement.mapValues { $0.map { $0.alongM } }),
                       let backup = alternatesByRequirement[choice.requirementID]?.first(where: {
                           $0.alongM == choice.alongM
                       }) {
                        let trial = geometryEligible(verified + [backup], route: base)
                        let trialKey: [Double] = trial.map { $0.alongM }
                        if trial.count == verified.count + 1,
                           trialKey != chosen.map { $0.alongM },
                           !expandedSets.contains(trialKey) {
                            failureNotes.append("보호구간 핀 재선정 시도(같은 구간 대체 후보 \(trial.count)곳 조합)")
                            chosen = trial
                            continue validation
                        }
                        // 재선정 후보를 실제로 검증하지 못했으므로 통과로 세지 않는다.
                        reselector.finishVerification(fullyVerified: false)
                    }
                    // 0.8.53: 0개로 확정하기 전에 실패한 핀을 하나씩 단독 조합(유지 핀 + 실패 핀 1개)으로
                    // 다시 검증해 검증 통과한 최대 커버리지를 유지한다. 전체/단독 재검증은 그대로 수행한다.
                    while let nextAlong = singleRecovery.chooseNext(
                        failed: singleRecoveryQueue.map { $0.alongM }) {
                        guard let pin = singleRecoveryQueue.first(where: { $0.alongM == nextAlong })
                        else { continue }
                        var trialPins = verified + [pin]
                        trialPins.sort { $0.alongM < $1.alongM }
                        let trialKey = trialPins.map { $0.alongM }
                        guard trialKey != chosen.map({ $0.alongM }),
                              !expandedSets.contains(trialKey) else { continue }
                        let trial = geometryEligible(trialPins, route: base)
                        let eligibleKey = trial.map { $0.alongM }
                        guard trial.count == trialPins.count,
                              eligibleKey != chosen.map({ $0.alongM }),
                              !expandedSets.contains(eligibleKey) else { continue }
                        failureNotes.append("단독 조합 재검증 시도(유지 \(verified.count)곳 + 실패 핀 1곳)")
                        chosen = trial
                        continue validation
                    }
                    chosen = verified
                    // Requery the reduced set. Never reuse a rejected polyline,
                    // duration or toll as the route actually being transmitted.
                    continue validation
                }
                // All edges are checked for this exact ordered set only.
                reselector.finishVerification(fullyVerified: true)
                syncRecoveryDiagnostics()
                chosen = verified.map { original in
                    var pin = original
                    pin.earlyHandoff?.standaloneValidated = true
                    return pin
                }

                if chosen.isEmpty {
                    syncRecoveryDiagnostics()
                    var plain = plainOption(base: checkRoute, priority: priority, manualWaypoints: manualWaypoints,
                                            autoSwitchKm: autoSwitchKm, note: "")
                    plain.autoWaypointNote = branchRequirementCount == 0 && excludedPinPositions.isEmpty
                        ? nil : "지도 경로 대조 통과 · 분기 유도는 미검증"
                    plain.tollFare = TollPreviewRouteBasis.validated.fare(original: base.tollFare, validated: checkRoute.tollFare)
                    plain.tollPreviewBasis = .validated
                    if priority != "FREE" || checkRoute.tollFare == 0 {
                        if let bestHandoff { return OptionOutcome(option: bestHandoff.option, diagnostic: bestHandoff.diagnostic) }
                        return OptionOutcome(option: plain,
                            diagnostic: "\(priority) 자동 경유지 0곳 · 미검증 지점 제외 \(excludedPinPositions.count)곳 · \(legVerificationSummary()) · \(branchDiagnostics.summary)")
                    }
                    if tollFallback == nil {
                        plain.autoWaypointNote = "무료 경로 미확인 · 자동 경유지 제외"
                        tollFallback = (plain, checkRoute.tollFare, "\(priority) 자동 경유지 없음 · 무료 경로 미확인")
                    }
                    break validation
                }
                let coverage = Set(chosen.flatMap(\.branchRequirementIDs)).count
                let incomplete = coverage < branchRequirementCount
                guard let option = buildWaypointOption(chosen: chosen, base: base, displayRoute: checkRoute,
                                                        priority: priority, manualWaypoints: manualWaypoints,
                                                        totalCap: totalCap, autoSwitchKm: autoSwitchKm,
                                                        tollFare: TollPreviewRouteBasis.validated.fare(original: base.tollFare, validated: checkRoute.tollFare),
                                                        note: RouteConfirmationCopy.note(incomplete: incomplete)),
                      option.manualHandoffCount == 0 else {
                    failureNotes.append("최종 자동 경유지 검증 실패 · 제외")
                    break validation
                }
                let km = String(format: "%.1fkm", checkRoute.distanceM / 1000)
                let minutes = Int((checkRoute.durationSec / 60).rounded())
                let diagnostic = "\(priority) 검증 자동 경유지 \(option.autoWaypoints.count)곳(\(km) · \(minutes)분 · \(option.autoSwitchHint)) · 미검증 제외 \(excludedPinPositions.subtracting(Set(chosen.map(\.alongM))).count)곳 · 분기 커버리지 \(coverage)/\(branchRequirementCount) · \(legVerificationSummary(excluding: chosen)) · \(branchDiagnostics.summary)"
                if priority == "FREE" && checkRoute.tollFare != 0 {
                    if tollFallback == nil || (checkRoute.tollFare ?? Int.max) < (tollFallback!.toll ?? Int.max) {
                        var uncertain = option
                        uncertain.autoWaypointNote = [option.autoWaypointNote, "무료 경로 미확인"].compactMap { $0 }.joined(separator: " · ")
                        tollFallback = (uncertain, checkRoute.tollFare, diagnostic + " · 무료 경로 미확인")
                    }
                    if chosen.count < capAuto, let extra = detourCandidate(base: base, checkRoute: checkRoute, existing: chosen) {
                        let trial = geometryEligible(chosen + [extra], route: base)
                        if trial.map(\.alongM) != chosen.map(\.alongM) {
                            chosen = trial
                            continue validation
                        }
                    }
                    break validation
                }
                if !incomplete { return OptionOutcome(option: option, diagnostic: diagnostic) }
                if bestHandoff == nil || coverage > bestHandoff!.covered ||
                    (coverage == bestHandoff!.covered && option.autoWaypoints.count < bestHandoff!.option.autoWaypoints.count) {
                    bestHandoff = (option, diagnostic, coverage)
                }
                break validation
            }
        }
        if let bestHandoff {
            syncRecoveryDiagnostics()
            return OptionOutcome(option: bestHandoff.option, diagnostic: bestHandoff.diagnostic)
        }

        // 무료 도로(FREE): 시도 캡 안에 유료 0원 후보가 없었으면 가장 적은 유료 요금 후보를 채택하고 솔직히 남긴다.
        if let fallback = tollFallback {
            syncRecoveryDiagnostics()
            return OptionOutcome(option: fallback.option, diagnostic: fallback.diagnostic)
        }

        // 초기 경로는 정상 수신했는데 자동 경유지 검증만 모두 실패한 경우.
        // nil → .failed로 버리지 않고, 자동 경유지 없는 후보로 지도 확인 팝업을 띄운다.
        syncRecoveryDiagnostics()
        let failureDetail = failureNotes.isEmpty ? "후보 0개" : failureNotes.joined(separator: " / ")
        let diagnostic = "\(priority) 자동 경유지 검증 미완료(시도 \(attempts)회 · \(candidateNote) · \(failureDetail)) · \(legVerificationSummary()) · \(branchDiagnostics.summary) · 목적지만 전송 팝업"
        return OptionOutcome(
            option: plainOption(base: base, priority: priority,
                                manualWaypoints: manualWaypoints, autoSwitchKm: autoSwitchKm,
                                note: "선택 경로 유지 검증 미완료 · 자동 경유지 제외"),
            diagnostic: diagnostic)
    }

    /// Construct only verified automatic pins from the exact checked ordered set.
    /// If any pin lacks proof, fail rather than presenting a different send list.
    private static func buildWaypointOption(chosen: [AutoWaypointCandidate], base: RouteData,
                                             displayRoute: RouteData, priority: String,
                                             manualWaypoints: [StopDraft], totalCap: Int,
                                             autoSwitchKm: Double,
                                             tollFare: Int?, note: String? = nil,
                                             tollPreviewBasis: TollPreviewRouteBasis = .validated) -> RouteOption? {
        guard !chosen.isEmpty else { return nil }
        let slots = max(0, totalCap - manualWaypoints.count)
        guard chosen.count <= slots else { return nil }
        let merged = mergedPlaces(manual: manualWaypoints, auto: chosen, base: base)
        // 자동 경유지는 안전 상한(10곳) 안에서만 넣고 수동 경유지는 그대로 둔다(0.8.27).
        var rawInsertions: [(index: Int, order: Int, stop: StopDraft, switchKm: Double, highway: Bool)] = []
        for (offset, item) in merged.insertions.enumerated() {
            var stop = StopDraft(place: DestinationPlace(
                name: "추천경로 경유지 \(offset + 1)",
                roadAddress: item.road, lotAddress: "",
                latitude: item.lat, longitude: item.lon))
            stop.isAutoRouteWaypoint = true
            stop.setBusiness(false)
            let candidate: AutoWaypointCandidate = offset < chosen.count ? chosen[offset] : chosen[chosen.count - 1]
            stop.branchSwitchRadiusM = candidate.branchRadiusM
            guard tollPreviewBasis == .validated,
                  let corridor = candidate.earlyHandoff,
                  corridor.isReadyForAutomaticHandoff,
                  corridor.matchesPin(lat: stop.place.latitude, lon: stop.place.longitude) else { return nil }
            stop.branchHandoffCorridor = corridor
            stop.autoSwitchAllowed = candidate.autoSwitchAllowed
            rawInsertions.append((index: item.index, order: offset, stop: stop,
                                  switchKm: candidate.switchKm, highway: candidate.highway))
        }
        let sortedInsertions = rawInsertions.sorted { lhs, rhs in
            lhs.index != rhs.index ? lhs.index < rhs.index : lhs.order < rhs.order
        }
        let insertions = Array(sortedInsertions.prefix(slots))
        var mergedWaypoints = manualWaypoints
        // 뒤쪽 삽입부터 넣어야 앞쪽 인덱스가 밀리지 않는다.
        // 같은 삽입 위치에 여러 곳이면 늦은 순서(order 큰 쪽)부터 넣어야 경로 순서가 뒤집히지 않는다(0.7.178).
        for item in insertions.sorted(by: { lhs, rhs in
            lhs.index != rhs.index ? lhs.index > rhs.index : lhs.order > rhs.order
        }) {
            mergedWaypoints.insert(item.stop, at: min(item.index, mergedWaypoints.count))
        }
        mergedWaypoints = Array(mergedWaypoints.prefix(totalCap))
        let insertedIDs = Set(insertions.map { $0.stop.id })
        let autoWaypoints = mergedWaypoints.filter { insertedIDs.contains($0.id) }
        guard !autoWaypoints.isEmpty else {
            return nil
        }

        // 경유지별로 실제 적용되는 전환 거리를 따로 잡는다(혼합 도로 방어).
        var switchKmByID: [UUID: Double] = [:]
        var highwayByID: [UUID: Bool] = [:]
        for item in insertions {
            switchKmByID[item.stop.id] = item.switchKm
            highwayByID[item.stop.id] = item.highway
        }
        // 수동 경유지는 사용자가 정한 일반 자동 전환 거리를 쓴다.
        let perStopSwitchKm = mergedWaypoints.map { stop -> Double in
            if let km = switchKmByID[stop.id] { return km }
            return autoSwitchKm
        }
        let autoHighways = autoWaypoints.map { highwayByID[$0.id] ?? isHighwayRoad($0.place.roadAddress) }
        guard autoWaypoints.allSatisfy({ $0.branchHandoffCorridor?.isReadyForAutomaticHandoff == true }) else { return nil }
        // Partial-branch coverage is shown once as the concise note; detailed
        // counts stay in the diagnostic log.
        let autoSwitchAllowed = autoWaypoints.allSatisfy { $0.autoSwitchAllowed != false }
        let hint = RouteConfirmationCopy.switchHint(verifiedCount: autoWaypoints.count,
                                                    autoSwitchAllowed: autoSwitchAllowed)
        let combinedNote = note
        return RouteOption(
            id: priority,
            label: candidateLabel(for: priority),
            distanceMeters: displayRoute.distanceM,
            durationSeconds: displayRoute.durationSec,
            polyline: displayRoute.points.map {
                CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)
            },
            autoWaypoints: autoWaypoints,
            mergedWaypoints: mergedWaypoints,
            switchKm: autoSwitchKm,
            usesHighwayWaypoint: autoHighways.contains(true),
            autoSwitchHint: hint,
            autoWaypointNote: combinedNote,
            perStopSwitchKm: perStopSwitchKm,
            tollFare: tollFare,
            tollPreviewBasis: tollPreviewBasis,
            autoSwitchAllowed: autoSwitchAllowed)
    }

    /// 자동 경유지를 넣지 못했을 때 보여 줄 후보(초기 카카오 경로선 그대로, 경유지는 수동 경유지만).
    private static func plainOption(base: RouteData, priority: String,
                                    manualWaypoints: [StopDraft], autoSwitchKm: Double,
                                    note: String) -> RouteOption {
        RouteOption(
            id: priority,
            label: candidateLabel(for: priority),
            distanceMeters: base.distanceM,
            durationSeconds: base.durationSec,
            polyline: base.points.map {
                CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)
            },
            autoWaypoints: [],
            mergedWaypoints: manualWaypoints,
            switchKm: autoSwitchKm,
            usesHighwayWaypoint: false,
            autoSwitchHint: "",
            autoWaypointNote: note,
            tollFare: TollPreviewRouteBasis.original.fare(original: base.tollFare, validated: nil),
            tollPreviewBasis: .original)
    }

    /// 수동 경유지 구간 경계를 기준으로 자동 경유지가 들어갈 삽입 위치를 정한다.
    private static func mergedPlaces(manual: [StopDraft],
                                     auto: [AutoWaypointCandidate],
                                     base: RouteData)
        -> (places: [DestinationPlace],
            insertions: [(index: Int, order: Int, lat: Double, lon: Double, road: String)]) {
        // sectionBoundsM[i]는 i번째 수동 경유지까지의 누적 거리다.
        var insertions: [(index: Int, order: Int, lat: Double, lon: Double, road: String)] = []
        for (order, point) in auto.enumerated() {
            var index = manual.count
            for (i, bound) in base.sectionBoundsM.enumerated() where point.alongM < bound {
                index = i; break
            }
            insertions.append((index: index, order: order, lat: point.lat, lon: point.lon, road: point.road))
        }
        var places = manual.map(\.place)
        // 뒤쪽 삽입부터 넣어야 앞쪽 인덱스가 밀리지 않는다.
        // 같은 삽입 위치(수동 경유지가 없으면 전부 끝 자리)에 여러 곳이면 늦은 순서(order 큰 쪽)부터
        // 넣어야 경로 순서가 뒤집히지 않는다. 예전에는 같은 index 정렬이 임의 순서라 경유지 순서가
        // 거꾸로 들어가 검증 재경로가 크게 우회했다(장거리 다중 경유지 검증 실패 원인, 0.7.178).
        for item in insertions.sorted(by: { lhs, rhs in
            lhs.index != rhs.index ? lhs.index > rhs.index : lhs.order > rhs.order
        }) {
            places.insert(DestinationPlace(name: "추천경로 경유지", roadAddress: item.road,
                                           lotAddress: "", latitude: item.lat, longitude: item.lon),
                          at: min(item.index, places.count))
        }
        return (places, insertions)
    }

    /// 목표 거리 근처에서 안내 지점을 피하고 직선·같은 도로 구간인 점을 고른다.
    private static func pickCandidate(in route: RouteData, targetM: Double,
                                      excluding: [Double],
                                      excludingM: Double = 5_000,
                                      within: ClosedRange<Double>? = nil)
        -> (alongM: Double, lat: Double, lon: Double, road: String)? {
        var best: (score: Double, alongM: Double, lat: Double, lon: Double, road: String)?
        let samples = RouteGeometrySupport.sampled(route.points, step: 100)
        let routeLength = route.points.last?.alongM ?? route.distanceM
        for point in samples {
            let along = point.alongM
            guard along > endAvoidM, along < routeLength - endAvoidM else { continue }
            guard within?.contains(along) != false,
                  abs(along - targetM) < routeLength * 0.18 else { continue }
            if route.guideAlongM.contains(where: { abs($0 - along) < guideAvoidM }) { continue }
            if route.sectionBoundsM.contains(where: { abs($0 - along) < endAvoidM }) { continue }
            if excluding.contains(where: { abs($0 - along) < excludingM }) { continue }
            let road = roadName(in: route, at: along)
            var score = abs(along - targetM)
            // 같은 도로명이 전후 500m 이어지면 가산점(점수 차감).
            if roadName(in: route, at: along - 500) == road,
               roadName(in: route, at: along + 500) == road, !road.isEmpty {
                score -= 1_500
            }
            // 전후 300m 방위 변화가 크면(커브·분기 근처) 감점한다.
            guard let before = pointAt(in: route, alongM: along - 300),
                  let after = pointAt(in: route, alongM: along + 300) else { continue }
            let turn = bearingChange(before: before, mid: (point.lat, point.lon), after: after)
            guard turn <= 30 else { continue }
            if turn > 25 { score += 3_000 } else if turn > 12 { score += 1_000 }
            if best == nil || score < best!.score {
                best = (score, along, point.lat, point.lon, road)
            }
        }
        guard let best else { return nil }
        return (best.alongM, best.lat, best.lon, best.road)
    }

    /// 이탈 지점 핀 보강(0.7.192 무료 도로에서 도입, 0.8.27 모든 후보로 일반화).
    /// 재검색 경로가 원본에서 벗어난 연속 구간 안의 GPS-safe 후보 1곳을 고른다.
    /// 이미 잡힌 핀은 그대로 두고 중첩되는 전환 반경을 제외한다.
    /// 안전 지점을 찾지 못하면 nil.
    private static func detourCandidate(base: RouteData, checkRoute: RouteData,
                                            existing: [AutoWaypointCandidate]) -> AutoWaypointCandidate? {
        let proposed = divergentCandidateSets(in: base, others: [checkRoute],
                                              capAuto: maxAutoWaypoints,
                                              collectAlternates: false).sets
        // These are actual observed differences using the same 35m / 60m sampled
        // criteria as the shape check. No 120m gate; only a GPS-safe branch radius qualifies.
        let viable = proposed.flatMap { $0 }.filter { pin in
            guard pin.earlyHandoff?.hasVerifiedMinimumLead == true,
                  let radius = pin.branchRadiusM,
                  RouteGeometrySupport.branchSwitchRadius(separationM: pin.separation,
                      maximumM: min(10_000, pin.desiredSwitchKm * 1000)) != nil else { return false }
            return existing.allSatisfy { prior in
                let priorRadius = prior.branchRadiusM ?? prior.switchKm * 1000
                return abs(prior.alongM - pin.alongM) >= max(180, radius + priorRadius + 100)
            }
        }
        guard var pick = viable.min(by: { lhs, rhs in
            let left = lhs.earlyHandoff?.hasVerifiedMinimumLead == true
            let right = rhs.earlyHandoff?.hasVerifiedMinimumLead == true
            return left != right ? left : lhs.score < rhs.score
        }) else { return nil }
        // Requirement IDs for this reroute are unrelated to the original alternatives.
        pick.branchRequirementIDs = []
        return pick
    }

    // MARK: 갈라진 구간 탐색·경유지 선정 (실차 부작용 6가지 방어)

    /// 자동 경유지 후보 1점.
    private struct AutoWaypointCandidate {
        var alongM: Double
        var lat: Double
        var lon: Double
        var road: String
        /// 설정에서 정한(하한을 맞춘) 자동 전환 거리(km). 도로 유형에 따라 다르다.
        var desiredSwitchKm: Double
        /// 이 지점에 실제로 적용되는 자동 전환 거리(km). 가까우면 안전하게 줄인다.
        var switchKm: Double
        var highway: Bool
        /// 다른 경로선까지의 최소 직선거리(m). 갈라진 구간 후보 우선순위에 쓴다.
        var separation: Double = 0
        /// 같은 구간 안 후보 점수(낮을수록 좋다).
        var score: Double = 0
        /// 분기용 경유지는 다른 경로와 겹치지 않는 근접 반경까지 전환을 보류한다.
        var branchRadiusM: Double? = nil
        var branchRequirementIDs: [Int] = []
        var earlyHandoff: BranchHandoffCorridor? = nil
        var handoffLeadM: Double = 0
        /// 0.8.59: via로만 승인된 핀은 네이버 단독 destination 교차검증까지 통과해야 true다.
        /// false면 자동 전환 대신 전체 경유지 일괄 전송(수동)으로만 보낸다.
        var autoSwitchAllowed: Bool = true
    }

    /// 도로 이름이 고속도로(고속화도로)인지. 일반 도로인 남부순환로는 고속도로가 아니다.
    private static func isHighwayRoad(_ road: String) -> Bool {
        guard !road.isEmpty else { return false }
        return highwayRoadKeywords.contains { road.contains($0) }
    }

    /// 무료 도로 이탈 보강도 정점 샘플이 아닌 실제 선분까지의 거리를 쓴다.
    private static func distancesToRoute(from points: [RouteGeometrySupport.Point],
                                         to others: [RouteData]) -> [Double] {
        var result = [Double](repeating: .infinity, count: points.count)
        for other in others {
            let distances = RouteGeometrySupport.distances(from: points, to: other.points)
            for index in result.indices { result[index] = min(result[index], distances[index]) }
        }
        return result
    }

    /// 후보마다 각각의 대체 경로와 비교한다. 제3 경로가 한 분기를 공유하더라도
    /// 다른 경로와의 짧은 분기가 사라지지 않는다. 좌표는 40m 간격으로 보간한다.
    /// 0.8.57: 분기 후보 생성 결과(일반 분기·FREE 갈라진 구간 대체 후보·제외 사유 포함).
    private struct BranchPlanResult {
        var sets: [[AutoWaypointCandidate]]
        var requirementCount: Int
        var windowCount: Int
        var unresolvedCount: Int
        var poolCount: Int
        var droppedCorridor: Int
        var alternates: [Int: [AutoWaypointCandidate]] = [:]
        var alternateExclusions = AlternateExclusionTally()
    }

    private static func divergentCandidateSets(in base: RouteData, others: [RouteData],
                                               capAuto: Int,
                                               collectAlternates: Bool = true) -> BranchPlanResult {
        guard capAuto >= 1 else {
            return BranchPlanResult(sets: [], requirementCount: 0, windowCount: 0,
                                    unresolvedCount: 0, poolCount: 0, droppedCorridor: 0)
        }
        let points = RouteGeometrySupport.sampled(base.points, step: 40)
        guard points.count >= 2, let last = points.last else {
            return BranchPlanResult(sets: [], requirementCount: 0, windowCount: 0,
                                    unresolvedCount: 0, poolCount: 0, droppedCorridor: 0)
        }

        struct BranchWindow {
            let range: ClosedRange<Int>
            let distances: [Double]
        }
        var windows: [BranchWindow] = []
        var unresolvedPairs = 0
        for other in others {
            let distances = RouteGeometrySupport.distances(from: points, to: other.points)
            // 짧고 가까운 분기(고가/일반, 본선/측도, 진출입로)도 놓치지 않게 문턱을 낮춘다(0.8.27).
            let ranges = RouteGeometrySupport.runs(points: points, distances: distances,
                                                   minSeparation: 35, minLength: 60)
            if ranges.isEmpty { unresolvedPairs += 1 }
            for range in ranges {
                windows.append(BranchWindow(range: range, distances: distances))
            }
        }
        guard !windows.isEmpty else {
            return BranchPlanResult(sets: [], requirementCount: unresolvedPairs, windowCount: 0,
                                    unresolvedCount: unresolvedPairs, poolCount: 0, droppedCorridor: 0)
        }

        // 분기·회전 지점 자체에는 핀을 놓지 않고 분기가 이미 시작된 도로 위의
        // 직선 구간을 고른다. 일반 도로는 짧은 분기를 위해 기존 1.5km 제한을 완화하되
        // 고속도로와 수동 경유지 인근에는 더 넓은 여백을 유지한다.
        var pool: [AutoWaypointCandidate] = []
        for (index, point) in points.enumerated() {
            let along = point.alongM
            guard along >= 150, along <= last.alongM - 150 else { continue }
            let matching = windows.indices.filter { windows[$0].range.contains(index) }
            guard !matching.isEmpty else { continue }
            let road = roadName(in: base, at: along)
            let highway = isHighwayRoad(road)
            let guideMargin: Double = highway ? relaxedGuideAvoidM : 70
            let endpointMargin: Double = highway ? divergentEndAvoidM : 150
            guard along >= endpointMargin, last.alongM - along >= endpointMargin,
                  !base.guideAlongM.contains(where: { abs($0 - along) < guideMargin }),
                  !base.sectionBoundsM.contains(where: { abs($0 - along) < (highway ? endAvoidM : 150) }) else { continue }

            let desired = BranchHandoffCorridor.maximumLead(highway: highway) / 1000
            let maximum = min(10_000, desired * 1000)
            // 고속도로·고가·측도처럼 가까이 붙은 다른 도로도 분기로 인정한다(0.8.27).
            let minimum: Double = 35
            let specialRoad = ["고가", "측도", "진출", "진입", "램프"].contains { road.contains($0) }
            // The preceding manual stop (or origin) must not already be inside the
            // branch pin's arrival radius, including routes that loop back geographically.
            let anchorAlong = base.sectionBoundsM.filter { $0 < along }.max() ?? points[0].alongM
            guard let anchor = pointAt(in: base, alongM: anchorAlong) else { continue }
            let anchorDistance = straightDistanceM(lat1: point.lat, lon1: point.lon, lat2: anchor.lat, lon2: anchor.lon)
            // 분기점·합류점 바로 옆은 피하고 고유 구간의 안쪽을 우선한다(0.8.27).
            let insideUniqueSegment = matching.contains { id in
                let range = windows[id].range
                let start = points[range.lowerBound].alongM
                let end = points[range.upperBound].alongM
                let margin = min(150.0, (end - start) * 0.2)
                return along >= start + margin && along <= end - margin
            }
            guard insideUniqueSegment else { continue }
            func radiusFor(_ separation: Double) -> Double? {
                if let radius = RouteGeometrySupport.branchSwitchRadius(
                    separationM: separation, maximumM: maximum, minimumM: minimum,
                    previousAnchorDistanceM: anchorDistance) { return radius }
                // 도로 종류가 확실히 다른 구간은 이격이 작아도 최소 반경으로 인정한다.
                if (specialRoad || highway), separation >= 40, anchorDistance > 80 { return 35 }
                return nil
            }
            let covered = matching.filter { radiusFor(windows[$0].distances[index]) != nil }
            guard let separation = covered.map({ windows[$0].distances[index] }).min(),
                  let radius = radiusFor(separation)
            else { continue }

            // 경유지 전후 실제 경로 방향을 확인해 급회전/진출입부를 제외한다.
            let before = points[max(0, index - 2)]
            let after = points[min(points.count - 1, index + 2)]
            let turn = bearingChange(before: (before.lat, before.lon), mid: (point.lat, point.lon),
                                     after: (after.lat, after.lon))
            guard turn <= 30 else { continue }
            let stableRoad = !road.isEmpty && roadName(in: base, at: along - 80) == road
                && roadName(in: base, at: along + 80) == road
            // 고유 구간 중간에 가까운 핀을 우선한다(분기점·합류점 근처 회피, 0.8.27).
            let centerDistance = covered.map { id -> Double in
                let range = windows[id].range
                let center = (points[range.lowerBound].alongM + points[range.upperBound].alongM) / 2
                return abs(along - center)
            }.min() ?? 0
            let score = Double(covered.count) * -1000 - min(separation, 1000) + turn * 8
                - (stableRoad ? 80 : 0) - (specialRoad ? 120 : 0)
                + min(centerDistance, 2_000) * 0.1
            let minimumLead = BranchHandoffCorridor.minimumLead(highway: highway)
            let maximumLead = BranchHandoffCorridor.maximumLead(highway: highway)
            // Cheap pre-ranking: ensure an uninterrupted candidate window before
            // building exact corridor geometry for the selected pins. A short
            // divergence is excluded, never a fabricated large radius.
            var runStart: Double?
            var potential = 0.0
            let earliestIndex = max(0, index - Int(ceil(maximumLead / 40)) - 2)
            for i in earliestIndex..<index {
                let p = points[i], remain = along - p.alongM
                let eligible = remain >= minimumLead + 20 && remain <= maximumLead
                    && p.alongM >= anchorAlong + 80
                    && BranchHandoffCorridor.distanceFromPin(p, pin: point) >= minimumLead + 20
                    && covered.allSatisfy { id in
                        let w = windows[id]
                        return w.range.contains(i)
                            && p.alongM >= points[w.range.lowerBound].alongM + 80
                            && w.distances[i].isFinite && w.distances[i] >= 85
                    }
                if eligible {
                    if runStart == nil { runStart = p.alongM }
                    if let first = runStart, p.alongM - first >= 80 {
                        potential = max(potential, along - first)
                    }
                } else { runStart = nil }
            }
            guard potential > 0 else { continue }
            pool.append(AutoWaypointCandidate(alongM: along, lat: point.lat, lon: point.lon, road: road,
                                               desiredSwitchKm: desired, switchKm: desired, highway: highway,
                                               separation: separation, score: score, branchRadiusM: radius,
                                               branchRequirementIDs: covered, handoffLeadM: potential))
        }
        guard !pool.isEmpty else {
            return BranchPlanResult(sets: [], requirementCount: windows.count + unresolvedPairs,
                                    windowCount: windows.count, unresolvedCount: unresolvedPairs,
                                    poolCount: 0, droppedCorridor: 0)
        }

        // 0.8.57: 핀에 조기 전환 코리도어를 붙인다(요구 창과 겹치는 분기 형상을 확인).
        // 검증되지 않은 후보는 nil을 돌려줘 대체 후보에서도 제외한다.
        func corridorCandidate(_ original: AutoWaypointCandidate,
                             requirements: [Int]) -> AutoWaypointCandidate? {
            guard !requirements.isEmpty else { return original }
            var pin = original
            pin.branchRequirementIDs = requirements
            // Every divergence covered by this pin must already have
            // separated. 85m at 40m sampling ensures a useful clearance
            // even between points; never substitute a guessed radius.
            let eligible = points.indices.map { i in
                requirements.allSatisfy { id in
                    let window = windows[id]
                    return window.range.contains(i)
                        && points[i].alongM >= points[window.range.lowerBound].alongM + 80
                        && window.distances[i].isFinite && window.distances[i] >= 85
                }
            }
            pin.earlyHandoff = BranchHandoffCorridor.make(points: points, eligible: eligible,
                pin: (pin.lat, pin.lon, pin.alongM),
                maximumAheadM: BranchHandoffCorridor.maximumLead(highway: pin.highway),
                minimumAheadM: BranchHandoffCorridor.minimumLead(highway: pin.highway))
            guard pin.earlyHandoff?.hasVerifiedMinimumLead == true else { return nil }
            return pin
        }

        var droppedCorridor = 0
        func select(early: Bool, preferHandoff: Bool) -> [AutoWaypointCandidate] {
            // 상한(10곳)보다 분기가 많으면 길고 크게 갈라진 분기부터 채우고, 나머지는 미검증으로 남긴다(0.8.27).
            let chronological = windows.indices.sorted {
                windows[$0].range.lowerBound < windows[$1].range.lowerBound
            }
            let orderedWindows = windows.count > capAuto
                ? windows.indices.sorted {
                    let left = points[windows[$0].range.upperBound].alongM - points[windows[$0].range.lowerBound].alongM
                    let right = points[windows[$1].range.upperBound].alongM - points[windows[$1].range.lowerBound].alongM
                    return left == right ? windows[$0].range.lowerBound < windows[$1].range.lowerBound : left > right
                }
                : chronological
            let inputs = pool.map {
                RouteGeometrySupport.BranchCandidate(alongM: $0.alongM,
                    score: $0.score - (preferHandoff && $0.handoffLeadM > 0 ? 15_000 + min(5_000, $0.handoffLeadM) : 0),
                                                     radiusM: $0.branchRadiusM ?? 0,
                                                     requirements: $0.branchRequirementIDs)
            }
            let selected = RouteGeometrySupport.selectBranchIndices(inputs, orderedRequirements: orderedWindows,
                                                                    cap: capAuto, early: early).map { pool[$0] }

            var dropped = 0
            let kept = selected.sorted { $0.alongM < $1.alongM }.compactMap { original -> AutoWaypointCandidate? in
                guard let pin = corridorCandidate(original, requirements: original.branchRequirementIDs) else {
                    dropped += 1
                    return nil
                }
                return pin
            }
            droppedCorridor = max(droppedCorridor, dropped)
            return kept
        }
        var sets: [[AutoWaypointCandidate]] = []
        for selection in [select(early: true, preferHandoff: true), select(early: false, preferHandoff: true),
                          select(early: true, preferHandoff: false), select(early: false, preferHandoff: false)] where !selection.isEmpty {
            if !sets.contains(where: { $0.map(\.alongM) == selection.map(\.alongM) }) { sets.append(selection) }

        }
        // 완전한 분기 커버리지가 가능한 조합부터 검증한다.
        let ranked = sets.enumerated().sorted { lhs, rhs in
            let left = Set(lhs.element.flatMap(\.branchRequirementIDs)).count
            let right = Set(rhs.element.flatMap(\.branchRequirementIDs)).count
            if left != right { return left > right }
            let verifiedLeft = lhs.element.filter { $0.earlyHandoff?.hasVerifiedMinimumLead == true }.count
            let verifiedRight = rhs.element.filter { $0.earlyHandoff?.hasVerifiedMinimumLead == true }.count
            let manualLeft = lhs.element.count - verifiedLeft
            let manualRight = rhs.element.count - verifiedRight
            if manualLeft != manualRight { return manualLeft < manualRight }
            if lhs.element.count != rhs.element.count { return lhs.element.count < rhs.element.count }
            return lhs.offset < rhs.offset
        }.map { $0.element }

        // 0.8.57: 일반 분기 및 FREE 갈라진 구간까지 대체 후보를 확장한다.
        // 고속 보호 창이 없는 FREE도 갈라진 구간 핀을 같은 제공자로 다시 검증할 후보를 갖는다.
        // 선택된 대표 핀과 ≥300m 떨어진 후보만, 점수 순으로 요구별 최대 3개 고른다.
        var alternates: [Int: [AutoWaypointCandidate]] = [:]
        var alternateExclusions = AlternateExclusionTally()
        if collectAlternates, let primary = ranked.first {
            var byRequirement: [Int: [Int]] = [:]
            for (index, candidate) in pool.enumerated() {
                for requirement in candidate.branchRequirementIDs {
                    byRequirement[requirement, default: []].append(index)
                }
            }
            for requirement in byRequirement.keys {
                byRequirement[requirement]?.sort { lhs, rhs in
                    let left = pool[lhs], right = pool[rhs]
                    if left.score != right.score { return left.score < right.score }
                    return left.alongM < right.alongM
                }
            }
            var built: [Int: [Int: AutoWaypointCandidate]] = [:]
            let picked = DivergenceAlternateSupport.choose(
                requirements: Array(0..<windows.count),
                ordered: { requirement in
                    (byRequirement[requirement] ?? []).map { (candidate: $0, alongM: pool[$0].alongM) }
                },
                anchors: primary.map(\.alongM),
                accept: { requirement, index in
                    guard let pin = corridorCandidate(pool[index], requirements: [requirement]) else { return false }
                    built[requirement, default: [:]][index] = pin
                    return true
                },
                tally: &alternateExclusions)
            for pick in picked {
                guard let pin = built[pick.requirement]?[pick.candidate] else { continue }
                alternates[pick.requirement, default: []].append(pin)
            }
        }
        return BranchPlanResult(sets: ranked, requirementCount: windows.count + unresolvedPairs,
                                windowCount: windows.count, unresolvedCount: unresolvedPairs,
                                poolCount: pool.count, droppedCorridor: droppedCorridor,
                                alternates: alternates, alternateExclusions: alternateExclusions)
    }

    /// 두 좌표 사이 직선 거리(m).
    private static func straightDistanceM(lat1: Double, lon1: Double,
                                          lat2: Double, lon2: Double) -> Double {
        let earthRadius = 6_371_000.0
        let phi1 = lat1 * .pi / 180
        let phi2 = lat2 * .pi / 180
        let dPhi = (lat2 - lat1) * .pi / 180
        let dLambda = (lon2 - lon1) * .pi / 180
        let h = sin(dPhi / 2) * sin(dPhi / 2)
            + cos(phi1) * cos(phi2) * sin(dLambda / 2) * sin(dLambda / 2)
        return 2 * earthRadius * atan2(sqrt(h), sqrt(max(0, 1 - h)))
    }

    private static func roadName(in route: RouteData, at alongM: Double) -> String {
        route.roads.first { alongM >= $0.startM && alongM <= $0.endM }?.name ?? ""
    }

    private static func pointAt(in route: RouteData, alongM: Double) -> (lat: Double, lon: Double)? {
        RouteGeometrySupport.point(at: alongM, in: route.points)
            .map { ($0.lat, $0.lon) }
    }

    private static func bearingChange(before: (lat: Double, lon: Double),
                                      mid: (lat: Double, lon: Double),
                                      after: (lat: Double, lon: Double)) -> Double {
        func bearing(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Double {
            let dLon = (b.lon - a.lon) * .pi / 180
            let lat1 = a.lat * .pi / 180, lat2 = b.lat * .pi / 180
            let y = sin(dLon) * cos(lat2)
            let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
            return atan2(y, x) * 180 / .pi
        }
        var diff = abs(bearing(mid, after) - bearing(before, mid))
        if diff > 180 { diff = 360 - diff }
        return diff
    }

    /// 단순 경로 확인용 결과(0.7.182). 후보 비교·자동 경유지 없이 한 경로의 선과 요약만 담는다.
    struct PreviewRoute {
        var polyline: [CLLocationCoordinate2D]
        var distanceMeters: Double
        var durationSeconds: Double
        var provider: RouteEngine = .kakao
    }

    /// 경로 확인 미리보기 결과. 실패 사유를 짧게 돌려주어 안내 문구에 쓴다.
    enum PreviewOutcome {
        case success(PreviewRoute)
        case failed(reason: String)
    }

    /// 출발지→경유지→목적지의 단순 경로 확인용 카카오 추천 경로 한 건을 받는다(0.7.182).
    /// 추천/최단 후보 비교나 자동 경유지 등록은 하지 않고 지도에 그릴 선과 거리·시간만 돌려준다.
    /// `priority`(0.7.190)가 "FREE"면 유료도로 제외(avoid=toll) 추천 경로, "TIME"이면 최단 시간,
    /// 그 밖에는 카카오 추천경로으로 요청한다.
    static func previewRoute(origin: DestinationPlace, waypoints: [DestinationPlace],
                             destination: DestinationPlace, apiKey: String,
                             priority: String = "RECOMMEND", preferred: RouteEngine = .kakao,
                             naver: NaverMapsCredentials? = nil, allowFallback: Bool = true) async -> PreviewOutcome {
        var failure: PreviewOutcome = .failed(reason: "선택한 경로 API 키 없음")
        for engine in engines(preferred: preferred, apiKey: apiKey, naver: naver, allowFallback: allowFallback) {
            guard !Task.isCancelled else { break }
            let result = await $naverContext.withValue(engine == .naver ? naver : nil) {
                await previewOnProvider(origin: origin, waypoints: waypoints, destination: destination, apiKey: apiKey, priority: priority)
            }
            if case .success(var route) = result { route.provider = engine; return .success(route) }
            failure = result
        }
        return failure
    }

    private static func previewOnProvider(origin: DestinationPlace, waypoints: [DestinationPlace],
                             destination: DestinationPlace, apiKey: String, priority: String) async -> PreviewOutcome {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty || naverContext?.ready == true else { return .failed(reason: "경로 API 키 없음") }
        let fetchPriority: String
        let avoid: String?
        if priority == "FREE" {
            fetchPriority = "RECOMMEND"
            avoid = "toll"
        } else if priority == "TIME" {
            fetchPriority = "TIME"
            avoid = nil
        } else {
            fetchPriority = "RECOMMEND"
            avoid = nil
        }
        let outcome = await fetch(originLat: origin.latitude, originLon: origin.longitude,
                                  waypoints: waypoints, final: destination,
                                  apiKey: key, priority: fetchPriority, avoid: avoid)
        guard let route = outcome.route, !route.points.isEmpty else {
            return .failed(reason: outcome.reason ?? "경로를 불러오지 못했어요")
        }
        return .success(PreviewRoute(
            polyline: route.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
            distanceMeters: route.distanceM,
            durationSeconds: route.durationSec))
    }

    /// 후보 id(RECOMMEND·TIME·FREE)를 카카오 길찾기 priority 파라미터로 바꾼다.
    /// 무료 도로(FREE)도 추천(RECOMMEND) 우선순위로 요청한다(초기 후보만 avoid=toll, 재경로 검증은 avoid 없이 유료 허용).
    private static func apiPriority(for priority: String) -> String {
        priority == "TIME" ? "TIME" : "RECOMMEND"
    }

    /// 팝업 카드에 보여 줄 후보 이름. 네이버 추천경로는 traoptimal 매핑 그대로다(0.8.27).
    private static func candidateLabel(for priority: String) -> String {
        switch priority {
        case "RECOMMEND": return "카카오 추천경로"
        case "OPTIMAL": return "네이버 추천경로"
        case "FREE": return "네이버 무료 도로"
        default: return priority
        }
    }

    /// 동일 경로 안내 문구에 쓸 짧은 후보 이름.
    private static func noticeLabel(for priority: String) -> String {
        switch priority {
        case "RECOMMEND": return "카카오 추천"
        case "OPTIMAL": return "네이버 추천경로"
        case "FREE": return "네이버 무료 도로"
        default: return priority
        }
    }

    /// 후보 경로 목록에서 동일한 경로(형상 검증 통과 · 거리 차 100m 이내 · 시간 차 30초 이내)를
    /// 하나로 묶는다. 반환: 표시할 대표 인덱스 순서(첫 등장 순)와 동일 안내 문구.
    private static func identicalRouteGroups(_ bases: [(id: String, base: RouteData)],
                                             equivalent: (Int, Int) -> Bool = { _, _ in true })
        -> (representativeIndices: [Int], notice: String?) {
        var groups: [[Int]] = []
        for (index, item) in bases.enumerated() {
            if let g = groups.firstIndex(where: { group in
                guard let first = group.first else { return false }
                let rep = bases[first].base
                return equivalent(first, index)
                    && rep.tollFare == item.base.tollFare
                    && RouteGeometrySupport.isFaithful(rep.points, item.base.points)
                    && abs(rep.distanceM - item.base.distanceM) <= identicalDistanceToleranceM
                    && abs(rep.durationSec - item.base.durationSec) <= identicalDurationToleranceSec
            }) {
                groups[g].append(index)
            } else {
                groups.append([index])
            }
        }
        let representatives = groups.compactMap { $0.first }
        let notices: [String] = groups.compactMap { group in
            guard group.count >= 2 else { return nil }
            let labels = group.map { noticeLabel(for: bases[$0].id) }
            if group.count >= 3 {
                return "\(labels.joined(separator: "·")) 경로가 동일해 하나만 표시해요"
            }
            // 동일해 합친 둘 말에 다른 후보가 남아 있으면 "하나만"을 붙이지 않고 솔직하게 쓴다.
            return representatives.count == 1
                ? "\(labels[0])과 \(labels[1]) 경로가 동일해 하나만 표시해요"
                : "\(labels[0])과 \(labels[1]) 경로가 동일해요"
        }
        return (representatives, notices.isEmpty ? nil : notices.joined(separator: " / "))
    }

    /// 카카오 길찾기 1회 호출. 실패 사유를 버리지 않고 FetchOutcome으로 돌려준다.
    /// - 요청 파라미터: origin=경도,위도 / destination=경도,위도 / waypoints=경도,위도|... / priority=RECOMMEND|TIME.
    /// - HTTP 상태·카카오 result_code를 구별하고 응답 본문은 진단에 남기지 않는다.
    /// - 시간 초과는 이미 충분히 기다렸으므로 다시 보내지 않고, 그 밖의 연결 오류만 0.3초 뒤 한 번 재시도한다.
    private static func fetch(originLat: Double, originLon: Double,
                              waypoints: [DestinationPlace], final: DestinationPlace,
                              apiKey: String, priority: String = "RECOMMEND",
                              avoid: String? = nil, originAngle: Int? = nil) async -> FetchOutcome {
        if let credentials = naverContext {
            do {
                let route = try await NaverMapsService.direction(originLat: originLat, originLon: originLon, waypoints: waypoints, final: final, credentials: credentials, priority: priority, avoid: avoid)
                if avoid == "toll", route.summary.tollFare != 0 { return .fail("네이버 무료 경로 미확인") }
                var points: [(lat: Double, lon: Double, alongM: Double)] = []
                var running = 0.0
                for pair in route.path {
                    let lat = pair[1], lon = pair[0]
                    if let last = points.last {
                        running += CLLocation(latitude: last.lat, longitude: last.lon).distance(from: CLLocation(latitude: lat, longitude: lon))
                    }
                    points.append((lat, lon, running))
                }
                let roads: [(name: String, startM: Double, endM: Double)] = (route.section ?? []).compactMap { section in
                    guard points.indices.contains(section.pointIndex), section.pointCount > 0,
                          section.pointCount <= points.count - section.pointIndex else { return nil }
                    return (section.name, points[section.pointIndex].alongM, points[section.pointIndex + section.pointCount - 1].alongM)
                }
                let guides = (route.guide ?? []).compactMap { points.indices.contains($0.pointIndex) ? points[$0.pointIndex].alongM : nil }
                // Ordered nearest route positions; reject a waypoint that cannot be matched.
                var boundaries: [Double] = []
                var startIndex = 0
                for stop in waypoints {
                    guard let nearest = points.indices.dropFirst(startIndex).min(by: {
                        pow(points[$0].lat - stop.latitude, 2) + pow(points[$0].lon - stop.longitude, 2) <
                        pow(points[$1].lat - stop.latitude, 2) + pow(points[$1].lon - stop.longitude, 2)
                    }), CLLocation(latitude: points[nearest].lat, longitude: points[nearest].lon)
                        .distance(from: CLLocation(latitude: stop.latitude, longitude: stop.longitude)) < 250
                    else { return .fail("네이버 경유지 경로 대조 실패") }
                    boundaries.append(points[nearest].alongM)
                    startIndex = nearest
                }
                return .ok(RouteData(distanceM: route.summary.distance, durationSec: route.summary.duration / 1000,
                                     points: points, roads: roads, guideAlongM: guides, sectionBoundsM: boundaries,
                                     tollFare: route.summary.tollFare))
            } catch { return .fail((error as? NaverMapsService.Failure)?.message ?? "네이버 경로 요청 실패") }
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            return FetchOutcome.fail("REST API 키 없음")
        }
        // 경유지 5개 초과(자동 최대 10곳+수동)는 다중 경유지 API(최대 30개, 0.8.30).
        // 응답 형식은 일반 길찾기와 같아 아래 파싱을 그대로 쓴다.
        var request: URLRequest
        if waypoints.count > 5 {
            guard waypoints.count <= 30 else {
                return FetchOutcome.fail("카카오 경유지 최대 30곳")
            }
            var body: [String: Any] = [
                "origin": ["x": originLon, "y": originLat],
                "destination": ["x": final.longitude, "y": final.latitude],
                "waypoints": waypoints.map { ["name": $0.name, "x": $0.longitude, "y": $0.latitude] },
                "priority": priority,
                "summary": false,
            ]
            if let avoid, !avoid.isEmpty { body["avoid"] = [avoid] }
            guard let url = URL(string: "https://apis-navi.kakaomobility.com/v1/waypoints/directions"),
                  let payload = try? JSONSerialization.data(withJSONObject: body) else {
                return FetchOutcome.fail("요청 주소 생성 실패")
            }
            request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = payload
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else {
            var components = URLComponents(string: "https://apis-navi.kakaomobility.com/v1/directions")!
            // Official Kakao directions origin angle syntax; intentionally
            // omit for normal/full routes and NAVER (unsupported).
            var origin = "\(originLon),\(originLat)"
            if waypoints.isEmpty, let angle = originAngle, (0...360).contains(angle) {
                origin += ",angle=\(angle)"
            }
            var items = [
                URLQueryItem(name: "origin", value: origin),
                URLQueryItem(name: "destination", value: "\(final.longitude),\(final.latitude)"),
                URLQueryItem(name: "priority", value: priority),
                URLQueryItem(name: "summary", value: "false"),
            ]
            if !waypoints.isEmpty {
                items.append(URLQueryItem(
                    name: "waypoints",
                    value: waypoints.map { "\($0.longitude),\($0.latitude)" }.joined(separator: "|")))
            }
            if let avoid, !avoid.isEmpty {
                items.append(URLQueryItem(name: "avoid", value: avoid))
            }
            components.queryItems = items
            guard let url = components.url else {
                return FetchOutcome.fail("요청 주소 생성 실패")
            }
            request = URLRequest(url: url)
        }
        request.setValue("KakaoAK \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = routeFetchTimeoutSec

        var data: Data?
        var failureReason = "네트워크 오류"
        var failureDetail = "네트워크 오류"
        for attempt in 0..<2 {
            do {
                let (body, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else {
                    // 인증/권한/한도 오류는 재시도하지 않는다. 길이나 키를 포함할 수 있는 본문은 기록하지 않는다.
                    let detail = ProviderDiagnostics.http((response as? HTTPURLResponse)?.statusCode, kakaoData: body)
                    return FetchOutcome.fail(detail, detail: detail)
                }
                data = body
                break
            } catch {
                let urlError = error as? URLError
                let code = urlError?.code
                let shortReason: String
                switch code {
                case .some(.timedOut): shortReason = "네트워크 시간 초과"
                case .some(.notConnectedToInternet): shortReason = "인터넷 연결 없음"
                case .some(.networkConnectionLost): shortReason = "네트워크 끊김"
                case .some(.cannotConnectToHost), .some(.cannotFindHost), .some(.dnsLookupFailed):
                    shortReason = "서버 연결 실패"
                default: shortReason = "네트워크 오류(\(code?.rawValue ?? -1))"
                }
                let detail = ProviderDiagnostics.transport(error)
                if code == .cancelled {
                    return FetchOutcome.fail("요청 취소", detail: detail, network: true)
                }
                let retried = attempt > 0
                failureReason = retried ? shortReason + " · 재시도 후 실패" : shortReason
                failureDetail = retried ? detail + " · 재시도 후 실패" : detail
                if attempt == 0 && code != .timedOut {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                break
            }
        }
        guard let data else {
            return FetchOutcome.fail(failureReason, detail: failureDetail, network: true)
        }
        let parsed = ProviderDiagnostics.kakaoRoute(data)
        guard let route = parsed.route else {
            return FetchOutcome.fail("카카오 " + parsed.diagnostic, detail: parsed.diagnostic)
        }
        guard let summary = route["summary"] as? [String: Any],
              let sections = route["sections"] as? [[String: Any]] else {
            return FetchOutcome.fail("카카오 경로 본문 없음")
        }

        var points: [(lat: Double, lon: Double, alongM: Double)] = []
        var roads: [(name: String, startM: Double, endM: Double)] = []
        var guideAlongM: [Double] = []
        var sectionBoundsM: [Double] = []
        var running = 0.0
        var last: (lat: Double, lon: Double)?
        func appendPoint(lat: Double, lon: Double) {
            if let last {
                let step = CLLocation(latitude: last.lat, longitude: last.lon)
                    .distance(from: CLLocation(latitude: lat, longitude: lon))
                if step < 1 { return }
                running += step
            }
            last = (lat, lon)
            points.append((lat, lon, running))
        }
        for (sectionIndex, section) in sections.enumerated() {
            for road in section["roads"] as? [[String: Any]] ?? [] {
                let start = running
                let vertexes = road["vertexes"] as? [Any] ?? []
                var i = 0
                while i + 1 < vertexes.count {
                    if let x = (vertexes[i] as? NSNumber)?.doubleValue,
                       let y = (vertexes[i + 1] as? NSNumber)?.doubleValue {
                        appendPoint(lat: y, lon: x)
                    }
                    i += 2
                }
                roads.append((road["name"] as? String ?? "", start, running))
            }
            for guide in section["guides"] as? [[String: Any]] ?? [] {
                guard let gx = (guide["x"] as? NSNumber)?.doubleValue,
                      let gy = (guide["y"] as? NSNumber)?.doubleValue,
                      let nearest = points.min(by: {
                          ($0.lat - gy) * ($0.lat - gy) + ($0.lon - gx) * ($0.lon - gx)
                          < ($1.lat - gy) * ($1.lat - gy) + ($1.lon - gx) * ($1.lon - gx)
                      }) else { continue }
                guideAlongM.append(nearest.alongM)
            }
            if sectionIndex < sections.count - 1 {
                sectionBoundsM.append(running)
            }
        }
        guard points.count > 2 else {
            return FetchOutcome.fail("카카오 경로 좌표 부족", detail: "카카오 경로 좌표 부족(\(points.count)점)")
        }
        // 유료 도로 요금(summary.fare.toll, 원). 무료 도로(FREE) 재경로 검증이 0원인지 확인한다(0.7.188).
        let tollFare = ((summary["fare"] as? [String: Any])?["toll"] as? NSNumber)?.intValue
        let routeData = RouteData(distanceM: (summary["distance"] as? NSNumber)?.doubleValue ?? running,
                                  durationSec: (summary["duration"] as? NSNumber)?.doubleValue ?? 0,
                                  points: points, roads: roads,
                                  guideAlongM: guideAlongM, sectionBoundsM: sectionBoundsM,
                                  tollFare: tollFare)
        return FetchOutcome.ok(routeData)
    }
}

// MARK: - 추천경로 확인 팝업

/// 추천경로 계획과 전송에 필요한 값을 묶어 지도 확인 팝업에 넘긴다.
struct PendingRoutePlan: Identifiable {
    var id = UUID()
    /// 비교할 경로 후보(추천·최단 시간, 1~2개). 중복이면 1개만.
    var options: [KakaoRecommendedRoutePlanner.RouteOption]
    /// 팝업이 처음 선택해 둘 후보 id(소요 시간이 더 짧은 쪽).
    var defaultOptionID: String
    /// 사용자가 원래 고른 수동 경유지와 전송 설정. 자동 핀이 없는 전송에는 그대로 적용한다.
    var manualWaypoints: [StopDraft]
    var finalStop: StopDraft
    var purpose: TripPurpose
    var manualAutoSwitch: Bool
    var manualAutoSwitchKm: Double
    /// 동일한 경로라 합쳐진 후보가 있을 때의 안내 문구(0.7.183).
    var identicalNotice: String? = nil
    /// Exact original origin used when planning the selected candidate.
    var origin: CLLocationCoordinate2D? = nil
    /// 후보 id로 경로를 찾는다.
    func option(id: String) -> KakaoRecommendedRoutePlanner.RouteOption? {
        options.first { $0.id == id }
    }

    /// 기본 선택 후보(소요 시간이 더 짧은 쪽).
    var defaultOption: KakaoRecommendedRoutePlanner.RouteOption {
        option(id: defaultOptionID) ?? options[0]
    }
}

/// 지도에 그릴 경로 후보 1개(경로선 좌표 + 그 후보의 자동 경유지).
struct RouteCandidateOverlay: Identifiable {
    var id: String
    var points: [CLLocationCoordinate2D]
    var autoWaypoints: [CLLocationCoordinate2D]
}

/// 카카오 추천경로(추천·최단 시간·무료 도로)를 지도에서 비교·선택하는 팝업.
/// 후보마다 고정 색이 있다(카카오=노랑, 네이버=초록, 무료=보라). 선택한 후보의 경로는
/// 두껍고 선명하게, 다른 후보는 같은 색의 얇은 반투명 선으로 함께 보여 준다.
/// 주황 핀은 선택한 경로의 자동 경유지, 빨강 핀은 최종 목적지다.
struct RouteCompareSheet: View {
    var pending: PendingRoutePlan
    /// 설정에 입력한 카카오 네이티브 앱 키. 팝업 지도(KNSDK)를 초기화할 때 쓴다.
    var nativeAppKey: String = ""
    var naverClientID: String = ""
    /// 차량 BLE 연결 상태(0.7.179). 끊겨 있으면 전송 버튼을 흐리게 표시하고 탭 시 안내만 띄운다.
    var vehicleConnected: Bool = true
    /// 실제 전송 중인지(중복 전송 방지). 0.7.179.
    var isSendingDestination: Bool = false
    var onSend: (KakaoRecommendedRoutePlanner.RouteOption) -> Void
    var onSendWithoutAuto: (KakaoRecommendedRoutePlanner.RouteOption) -> Void
    var onCancel: () -> Void

    /// 사용자가 카드로 고른 후보 id. nil이면 기본 선택(소요 시간이 더 짧은 쪽).
    @State private var selectedID: String?
    /// 차량 미연결 상태에서 전송 버튼을 눌렀을 때 버튼 위에 보여 줄 안내 배너.
    @State private var sendNotice: String?
    @State private var sendNoticeSeq = 0
    @State private var configuredTolls: [String: KakaoTollEstimate] = [:]
    @State private var unavailableTollKeys: [String: TollPreviewFailure] = [:]
    @State private var tollPreviewRequests = 0
    @State private var tollRetrySequence = 0

    private var selectedTollKey: String { "\(pending.id.uuidString)#\(selectedOption.id)" }
    private var selectedOption: KakaoRecommendedRoutePlanner.RouteOption {
        if let selectedID, let picked = pending.option(id: selectedID) { return picked }
        return pending.defaultOption
    }

    private var candidateOverlays: [RouteCandidateOverlay] {
        pending.options.map { option in
            RouteCandidateOverlay(
                id: option.id,
                points: option.polyline,
                autoWaypoints: option.autoWaypoints.map {
                    CLLocationCoordinate2D(latitude: $0.place.latitude,
                                           longitude: $0.place.longitude)
                })
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            Text("추천경로 확인")
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)

            DriveRouteMapView(candidates: candidateOverlays,
                                selectedID: selectedOption.id,
                                destination: CLLocationCoordinate2D(
                                    latitude: pending.finalStop.place.latitude,
                                    longitude: pending.finalStop.place.longitude),
                                nativeAppKey: nativeAppKey,
                                naverClientID: naverClientID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                if pending.options.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(pending.options) { option in
                            optionCard(option, compact: pending.options.count >= 3)
                        }
                    }
                } else {
                    singleOptionRow(selectedOption)
                }
                // 무료 도로(FREE)에 유료 구간이 불가피하게 남을 때만 보여 주는 통행료 안내 한 줄(0.8.0).
                if let tollNotice = tollNoticeText(selectedOption) {
                    Text(tollNotice)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DriveTheme.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                selectedTollSummary
                if let notice = pending.identicalNotice {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(DriveTheme.green)
                        Text(notice)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DriveTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: "mappin.circle.fill")
                        .foregroundStyle(DriveTheme.orange)
                    Text(orangePinText(selectedOption))
                        .font(.system(size: 13))
                        .foregroundStyle(selectedOption.autoWaypointNote != nil && !selectedOption.autoWaypoints.isEmpty
                                         ? DriveTheme.orange : DriveTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let pinDetail = RouteConfirmationCopy.pinDetail(
                    autoWaypointsEmpty: selectedOption.autoWaypoints.isEmpty,
                    note: selectedOption.autoWaypointNote) {
                    Text(pinDetail)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 8) {
                if let sendNotice {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DriveTheme.orange)
                        Text(sendNotice)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DriveTheme.textPrimary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(DriveTheme.cardRaised)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(DriveTheme.stroke, lineWidth: 1))
                    .transition(.opacity)
                }
                routeWarningBanner(selectedOption)
                DrivePrimaryButton(title: selectedOption.autoWaypoints.isEmpty
                                   ? (selectedOption.mergedWaypoints.isEmpty ? "목적지만 전송" : "수동 경유지로 전송")
                                   : (selectedOption.autoWaypointNote == nil ? "이 경로로 전송" : "검증된 경유지만 전송"), tint: DriveTheme.blue,
                                   enabled: !isSendingDestination,
                                   dimmed: !vehicleConnected) {
                    guard vehicleConnected else {
                        showSendNotice("차량이 연결되어 있지 않아요")
                        return
                    }
                    onSend(selectedOption)
                }
                if !selectedOption.autoWaypoints.isEmpty {
                    DriveSecondaryButton(title: pending.manualWaypoints.isEmpty ? "목적지만 전송" : "수동 경유지만 전송",
                                         dimmed: !vehicleConnected) {
                        guard vehicleConnected else {
                            showSendNotice("차량이 연결되어 있지 않아요")
                            return
                        }
                        onSendWithoutAuto(selectedOption)
                    }
                }
                DriveTextButton(title: "취소", tint: DriveTheme.textSecondary) {
                    onCancel()
                }
            }
        }
        .padding(18)
        .background(DriveTheme.background)
        .environment(\.colorScheme, .dark)
        .task(id: selectedTollKey + "#\(tollRetrySequence)") { await loadSelectedToll() }
    }

    @MainActor
    private func loadSelectedToll() async {
        let key = selectedTollKey
        let option = selectedOption
        guard TollPreviewRouteBasis.requiresSDKQuote(displayedFare: option.tollFare),
              configuredTolls[key] == nil, unavailableTollKeys[key] == nil else { return }
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled, key == selectedTollKey else { return }
        guard let origin = pending.origin else {
            unavailableTollKeys[key] = .invalidRoute; return
        }
        // At most 4 selected attempts on one sheet, at most 3 SDK calls per
        // selected candidate. Never infer a price for an unverified alternative.
        guard tollPreviewRequests < 4 else { unavailableTollKeys[key] = .sdkBusy; return }
        tollPreviewRequests += 1
        let result = await KakaoTollPreview.shared.estimate(nativeKey: nativeAppKey,
            origin: origin, destination: pending.finalStop.place,
            stops: option.tollPreviewBasis.waypoints(original: pending.manualWaypoints,
                                                        merged: option.mergedWaypoints),
            selected: option.polyline,
            free: option.isFreeRoad, allowAlternative: !option.isFreeRoad,
            baselineWon: option.tollFare)
        guard !Task.isCancelled, key == selectedTollKey else { return }
        switch result {
        case .success(let quote):
            configuredTolls[key] = quote
            let policy = quote.policy(at: Date())
            KakaoSafetyService.shared.onLog?("진단: 예상 통행료 SDK 확인 · 경로 제공사 \(option.provider.label) · 요금소 \(policy.confirmedGateCount)/\(policy.chargeCount) · 정책 \(policy.currentWon == nil ? "미확인" : "대조됨") · 이전 요율 의심 \(policy.suspectedOldRate ? "있음" : "없음")")
        case .failure(let error):
            unavailableTollKeys[key] = error
            KakaoSafetyService.shared.onLog?("진단: 예상 통행료 미확인 · 경로 제공사 \(option.provider.label) · \(error.message)")
        }
    }

    private var selectedTollSummary: some View {
        let key = selectedTollKey
        let baseline = selectedOption.tollFare.map { "약 \(Self.commaWon($0))원" } ?? "미확인"
        let now = Date()
        return VStack(alignment: .leading, spacing: 3) {
            if !TollPreviewRouteBasis.requiresSDKQuote(displayedFare: selectedOption.tollFare) {
                Text("예상 통행료: 0원 (\(selectedOption.provider.label) 기준)")
                    .fontWeight(.semibold)
                    .foregroundStyle(DriveTheme.textPrimary)
            } else {
                Text("\(selectedOption.provider.label) 경로 통행료: \(baseline)" +
                     (selectedOption.tollPreviewBasis == .original ? " (지도 기준)" : ""))
                if let result = configuredTolls[key] {
                    let policy = result.policy(at: now)
                    if let amount = policy.currentWon {
                        Text("2027 전기차·하이패스 정책 예상: 약 \(Self.commaWon(amount))원")
                            .fontWeight(.semibold)
                            .foregroundStyle(DriveTheme.textPrimary)
                    } else {
                        Text("현재 연도 전기차 예상 요금 미확인 · 요금소 대조 \(policy.confirmedGateCount)/\(policy.chargeCount)")
                    }
                    Text("카카오 SDK 원본: \(Self.commaWon(result.electricWon))원" +
                        (policy.suspectedOldRate ? " · 2026년 요율 의심" : " · 실제 결제 아님"))
                        .foregroundStyle(policy.suspectedOldRate ? DriveTheme.orange : DriveTheme.textSecondary)
                    if let standard = result.standardWon {
                        Text("동일 경로 일반 설정: \(Self.commaWon(standard))원")
                    }
                    if let issue = result.standardIssue { Text(issue) }
                    if result.standardWon != nil, !result.baselineMatches, result.electricWon > 0 {
                        Text("경로 요금 또는 요금소 목록 대조 미완료")
                    }
                    if !result.gates.isEmpty {
                        let shown = Array(result.gates.prefix(3))
                        Text(shown.map { gate in
                            let name = gate.name.isEmpty ? "요금소" : gate.name
                            if let current = gate.currentPolicyWon(at: now) {
                                return "\(name) 약 \(Self.commaWon(current))원(정책)"
                            }
                            guard gate.electricWon > 0 else { return "\(name) 요금 미확인" }
                            return "\(name) SDK \(Self.commaWon(gate.electricWon))원(요율 미확인)"
                        }.joined(separator: " · ") + (result.gates.count > shown.count ? " 외 \(result.gates.count - shown.count)곳" : ""))
                        .lineLimit(2)
                    }
                } else if let issue = unavailableTollKeys[key] {
                    HStack(spacing: 7) {
                        Text("전기차 예상 요금 미확인: \(issue.message)")
                        if issue.transient, tollPreviewRequests < 4 {
                            Button("다시 조회") {
                                unavailableTollKeys.removeValue(forKey: key)
                                tollRetrySequence += 1
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(DriveTheme.orange)
                        }
                    }
                } else {
                    Text("동일 경로 전기차 예상 요금 조회 중…")
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(DriveTheme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 차량 미연결 안내 배너를 3초 동안 보여 준다(0.7.179).
    private func showSendNotice(_ text: String) {
        sendNoticeSeq += 1
        let seq = sendNoticeSeq
        withAnimation(.easeInOut(duration: 0.18)) { sendNotice = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            guard sendNoticeSeq == seq else { return }
            withAnimation(.easeInOut(duration: 0.2)) { sendNotice = nil }
        }
    }

    /// 무료 도로(FREE)가 유료 구간을 포함할 때만 보여 주는 통행료 안내 한 줄(0.8.0).
    /// - 무료 도로: 유료 구간이 남을 때만(toll > 0) "유료 구간 포함(약 O,OOO원) · 무료만으로는 어려워요", 0원·없으면 nil.
    /// - 추천·최단 시간: 금액 줄을 표시하지 않는다(nil).
    private func tollNoticeText(_ option: KakaoRecommendedRoutePlanner.RouteOption) -> String? {
        guard option.isFreeRoad else { return nil }
        if option.tollPreviewBasis == .original, option.autoWaypointNote != nil {
            return "차량 경로 통행료 미확인 (지도와 다를 수 있음)"
        }
        guard let toll = option.tollFare else { return "자동 경유지 적용 통행료 미확인" }
        guard toll > 0 else { return nil }
        return "유료 구간 포함(약 \(Self.commaWon(toll))원) · 무료만으로는 어려워요"
    }

    /// 금액 천 단위 콤마 표시(예: 2800 → "2,800").
    private static let commaWonFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter
    }()

    private static func commaWon(_ value: Int) -> String {
        commaWonFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// 전송 버튼 바로 위에 보여 주는 주의 문구(0.7.184 무료 도로 전용 → 0.7.187 모든 경로, FSD 문구 반영).
    /// 무료 도로(FREE)는 유료 도로로, 그 밖의 경로는 다른 길로 FSD가 휙 갈 수 있다는 문구다.

    /// 주황/노란색 작은 글씨 1~2줄 + 연한 주황 둥근 배경. 폭이 좁으면 자동으로 줄바꿈한다.
    /// 부분 미검증 경고는 핀 아래 한 줄로만 표시하고 여기서 중복하지 않는다.
    @ViewBuilder
    private func routeWarningBanner(_ option: KakaoRecommendedRoutePlanner.RouteOption) -> some View {
        if let text = RouteConfirmationCopy.warningBanner(autoWaypointsEmpty: option.autoWaypoints.isEmpty,
                                                          note: option.autoWaypointNote,
                                                          autoSwitchAllowed: option.autoSwitchAllowed) {
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DriveTheme.orange)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(DriveTheme.orange.opacity(0.12))
                )
                .accessibilityElement(children: .combine)
        }
    }

    /// 주황 핀 안내 문구. 자동 경유지가 없으면(갈라진 구간에 안전 지점 없음) 그 안내를 그대로 보여 준다.
    private func orangePinText(_ option: KakaoRecommendedRoutePlanner.RouteOption) -> String {
        RouteConfirmationCopy.pinLine(autoWaypointCount: option.autoWaypoints.count,
                                      switchHint: option.autoSwitchHint,
                                      note: option.autoWaypointNote,
                                      manualWaypointsEmpty: pending.manualWaypoints.isEmpty)
    }

    /// 후보가 2~3개일 때 나란히 놓는 선택 카드. 후보마다 고정 색(카카오 노랑·네이버 초록·무료 보라)이 있다.
    /// 선택된 카드는 그 색의 굵은 테두리(2)와 연한 같은 색 배경, 미선택 카드는 같은 색의 얇은 테두리(1).
    /// 후보가 3개면 폭이 좁아 글자를 조금 줄인다(compact).
    private func optionCard(_ option: KakaoRecommendedRoutePlanner.RouteOption, compact: Bool = false) -> some View {
        let isSelected = option.id == selectedOption.id
        let tint = option.color
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) { selectedID = option.id }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(option.label)
                    .font(.system(size: compact ? 12 : 14, weight: .bold))
                    .foregroundStyle(isSelected ? DriveTheme.textPrimary : DriveTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(compact ? 0.6 : 0.75)
                Text(cardSummary(distanceM: option.distanceMeters,
                                 durationSec: option.durationSeconds))
                    .font(.system(size: compact ? 11 : 13, weight: .semibold))
                    .foregroundStyle(isSelected ? DriveTheme.textPrimary : DriveTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, compact ? 8 : 12)
            .padding(.vertical, compact ? 8 : 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? tint.opacity(0.14) : DriveTheme.cardRaised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(tint.opacity(isSelected ? 1.0 : 0.55),
                            lineWidth: isSelected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.label), \(cardSummary(distanceM: option.distanceMeters, durationSec: option.durationSeconds))")
        .accessibilityAddTraits(isSelected ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    /// 후보가 1개일 때 한 줄 요약. 이 경로의 고정 색 테두리와 연한 같은 색 배경을 입힌다.
    private func singleOptionRow(_ option: KakaoRecommendedRoutePlanner.RouteOption) -> some View {
        let tint = option.color
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(tint)
                .frame(width: 22, height: 5)
            Text(option.label)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
            Spacer(minLength: 6)
            Text(summary(distanceM: option.distanceMeters,
                         durationSec: option.durationSeconds))
                .font(.system(size: 13))
                .foregroundStyle(DriveTheme.textSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(tint, lineWidth: 2)
        )
    }

    /// 카드 부제: 거리 · 예상 소요시간(예: "19.1km · 41분").
    private func cardSummary(distanceM: Double, durationSec: Double) -> String {
        let km = distanceM / 1000
        let minutes = Int((durationSec / 60).rounded())
        return String(format: "%.1fkm · %d분", km, minutes)
    }

    /// 한 줄 요약: 거리 · 예상 소요시간.
    private func summary(distanceM: Double, durationSec: Double) -> String {
        let km = distanceM / 1000
        let minutes = Int((durationSec / 60).rounded())
        return String(format: "%.1fkm · 예상 %d분", km, minutes)
    }
}

/// 선택한 경로(후보 고정 색의 두꺼운 실선)와 다른 후보(같은 고정 색의 얇은 반투명 실선), 자동 경유지(주황)·최종 목적지(빨강) 핀을
/// KNSDK 내장 지도(KNMapView)에 그린다. 카드를 탭해 선택이 바뀌면 선 두께·z순서·주황 핀만 즉시 다시 그린다.
struct RouteCompareMapView: UIViewRepresentable {
    /// 비교할 후보 경로들(선택된 것 포함).
    var candidates: [RouteCandidateOverlay]
    /// 선택된 후보 id.
    var selectedID: String
    var destination: CLLocationCoordinate2D
    /// KNSDK 초기화에 쓰는 카카오 네이티브 앱 키(설정에 입력한 값).
    var nativeAppKey: String = ""
    /// 지도를 못 띄울 때 안내 문구의 둘째 줄(팝업 밖에서 재사용할 때 문맥에 맞게 바꾼다).
    var unavailableHint: String? = nil

    /// 선택된 후보(없으면 첫 후보).
    var selected: RouteCandidateOverlay? {
        candidates.first { $0.id == selectedID } ?? candidates.first
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(red: 0.086, green: 0.094, blue: 0.113, alpha: 1)
        container.clipsToBounds = true
        context.coordinator.attachIfNeeded(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attachIfNeeded(to: container)
        context.coordinator.applyRouteIfNeeded()
    }

    static func dismantleUIView(_ container: UIView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: RouteCompareMapView
        private weak var container: UIView?
        #if canImport(KNSDK)
        private weak var mapView: KNMapView?
        #endif
        private var fallbackLabel: UILabel?
        private var retryCount = 0
        private var retryScheduled = false
        private var appliedKey = ""
        /// 전체 경로를 마지막으로 맞춘 기하 키와 지도 크기. 팝업이 열리는 동안 크기가
        /// 바뀌면 다시 맞추고, 후보 선택만 바뀌면 지도를 강제로 되돌리지 않는다.
        private var fittedGeometryKey = ""
        private var fittedSize: CGSize = .zero
        /// 팝업에서 KNSDK 초기화를 요청한 뒤 응답을 기다리는 중인지(중복 initialize 호출 방지).
        private var initRequested = false
        /// 팝업에서 요청한 KNSDK 초기화가 성공했는지(이후 같은 initialize를 다시 부르지 않는다).
        private var initCompleted = false

        init(_ parent: RouteCompareMapView) {
            self.parent = parent
        }

        /// KNSDK 지도(KNMapView)를 한 번만 만든다.
        /// - SDK가 이미 초기화돼 있으면 바로 지도를 만든다.
        /// - 아직이면 저장된 카카오 네이티브 앱 키로 팝업에서 직접 초기화를 요청한다(중복 호출 방지).
        /// - 키가 비어 있으면 기다리지 않고 설정 안내를, 초기화가 실패하면 오류 요약과 안내를 보여 준다.
        func attachIfNeeded(to container: UIView) {
            self.container = container
            guard fallbackLabel == nil else { return }
            #if canImport(KNSDK)
            guard mapView == nil else { return }
            guard container.bounds.width > 1, container.bounds.height > 1 else {
                scheduleRetry(for: container)
                return
            }
            guard let sdk = KNSDK.sharedInstance() else {
                showFallback(in: container, text: genericFallbackText)
                return
            }
            if KNMapIsInitialized(sdk) {
                if let map = KNMapCreateView(sdk, container.bounds) {
                    map.frame = container.bounds
                    map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    map.mapTheme = KNMapNightTheme()
                    map.isVisibleTraffic = false
                    KNMapHideUserLocation(map)
                    container.addSubview(map)
                    mapView = map
                    appliedKey = ""
                    applyRouteIfNeeded()
                    return
                }
                if retryCount < 24 {
                    scheduleRetry(for: container)
                    return
                }
                showFallback(in: container, text: genericFallbackText)
                return
            }
            let key = parent.nativeAppKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty {
                showFallback(in: container, text: Self.missingKeyText)
                return
            }
            // 이 팝업이 이미 초기화를 요청했거나(중복 호출 방지) 다른 곳에서 초기화 중이면
            // initialize를 다시 부르지 않고 끝날 때까지 다시 시도한다.
            if initRequested || initCompleted || KNMapIsInitializing(sdk) {
                if retryCount < 24 {
                    scheduleRetry(for: container)
                    return
                }
                showFallback(in: container, text: genericFallbackText)
                return
            }
            initRequested = true
            let clientVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.7.4"
            sdk.initialize(withAppKey: key, clientVersion: clientVersion) { [weak self, weak container] error in
                Task { @MainActor in
                    guard let self else { return }
                    self.initRequested = false
                    if let error {
                        let summary = Self.errorSummary(error)
                        let hint = self.parent.unavailableHint ?? "추천경로 정보는 아래에 그대로 보여요"
                        let text = "카카오 지도를 초기화하지 못했어요\n" + hint
                            + (summary.isEmpty ? "" : "\n(\(summary))")
                        if let container {
                            self.showFallback(in: container, text: text)
                        }
                        return
                    }
                    self.initCompleted = true
                    // 초기화를 기다리는 동안 안내 문구가 떠 있었을 수 있으니 지우고 바로 지도를 만든다.
                    self.fallbackLabel?.removeFromSuperview()
                    self.fallbackLabel = nil
                    self.retryCount = 0
                    // 팝업이 먼저 초기화했으니 단속 안내 서비스가 같은 키로 다시 initialize하지 않게 기록한다.
                    KakaoSafetyService.shared.noteInitializedExternally(key: key)
                    if let container {
                        self.attachIfNeeded(to: container)
                    }
                }
            }
            return
            #else
            showFallback(in: container, text: Self.genericFallbackText)
            #endif
        }

        private var genericFallbackText: String {
            "카카오 지도를 표시할 수 없어요\n" + (parent.unavailableHint ?? "추천경로 정보는 아래에 그대로 보여요")
        }
        private static let missingKeyText = "설정에 카카오 네이티브 앱 키를 입력하면\n지도가 표시돼요"

        private func scheduleRetry(for container: UIView) {
            guard !retryScheduled, retryCount < 24 else { return }
            retryScheduled = true
            retryCount += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak container] in
                guard let self, let container else { return }
                self.retryScheduled = false
                if container.window == nil {
                    if self.retryCount < 24 {
                        self.scheduleRetry(for: container)
                    } else {
                        self.showFallback(in: container, text: self.genericFallbackText)
                    }
                    return
                }
                self.attachIfNeeded(to: container)
            }
        }

        /// 지도를 못 띄우는 상태에서도 팝업이 깨지지 않게 안내 문구를 대신 보여 준다.
        private func showFallback(in container: UIView, text: String) {
            guard fallbackLabel == nil else { return }
            let label = UILabel()
            label.numberOfLines = 0
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 14, weight: .semibold)
            label.textColor = UIColor(white: 1, alpha: 0.56)
            label.text = text
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                label.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
            ])
            fallbackLabel = label
        }

        #if canImport(KNSDK)
        /// KNSDK 초기화 오류를 한 줄로 요약한다(예: "C103 · SDK Certification Failed").
        private static func errorSummary(_ error: KNError) -> String {
            let code = error.code.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = (error.msg ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if code.isEmpty { return message }
            if message.isEmpty { return code }
            return "\(code) · \(message)"
        }
        #endif

        func detach() {
            #if canImport(KNSDK)
            if let map = mapView {
                KNMapClearOverlays(map)
                map.removeFromSuperview()
            }
            mapView = nil
            #endif
            fallbackLabel?.removeFromSuperview()
            fallbackLabel = nil
        }

        /// 비선택 후보(고정 색의 얇은 반투명 선)·선택 경로(고정 색의 두꺼운 선)·자동 경유지 핀·최종 목적지 핀을 그리고
        /// 화면을 모든 경로를 포함하도록 맞춘다.
        func applyRouteIfNeeded() {
            #if canImport(KNSDK)
            guard let map = mapView, let sdk = KNSDK.sharedInstance() else { return }
            let key = routeKey()
            let geometry = geometryKey()
            let size = container?.bounds.size ?? .zero
            let needsRedraw = key != appliedKey
            let needsFit = geometry != fittedGeometryKey
                || abs(size.width - fittedSize.width) > 1
                || abs(size.height - fittedSize.height) > 1
            guard needsRedraw || needsFit else { return }
            appliedKey = key

            let selected = parent.selected
            let selectedID = selected?.id ?? ""

            // 후보별 KATEC 좌표는 한 번만 변환해 두고, 맞춤 범위는 세 후보 경로 전체와
            // 핀·목적지를 모두 포함한다.
            var pointsByID: [String: [FloatPoint]] = [:]
            var boundsPoints: [FloatPoint] = []
            for candidate in parent.candidates {
                let points = candidate.points.map { katecPoint(sdk, $0) }
                pointsByID[candidate.id] = points
                boundsPoints.append(contentsOf: points)
                boundsPoints.append(contentsOf: candidate.autoWaypoints.map { katecPoint(sdk, $0) })
            }

            if needsRedraw {
            KNMapClearOverlays(map)
            KNMapHideUserLocation(map)

            // 비선택 후보: 후보별 고정 색(카카오 노랑, 네이버 초록, 무료 보라)으로 얇게(4.0)·반투명(0.75) 먼저 그려 아래에 둔다.
            // 선택이 바뀌어도 같은 후보는 같은 색으로 남는다(0.7.187).
            let unselected = parent.candidates.filter { $0.id != selectedID }
            for candidate in unselected {
                let points = pointsByID[candidate.id] ?? []
                guard points.count > 1 else { continue }
                let line = KNMapCreatePolyline()
                for point in points {
                    KNMapPolylineAddPoint(line, point)
                }
                line.lineColor = KakaoRecommendedRoutePlanner.fixedUIColor(for: candidate.id).withAlphaComponent(0.75)
                line.lineWidth = 4.0
                line.priority = 5
                KNMapAddPolyline(map, line)
            }

            // 선택한 후보: 그 후보의 고정 색 그대로, 두껍게(8.0)·불투명(1.0)·높은 zIndex로 맨 위에 그린다.
            if let selected {
                let routePoints = pointsByID[selected.id] ?? []
                if routePoints.count > 1 {
                    let line = KNMapCreatePolyline()
                    for point in routePoints {
                        KNMapPolylineAddPoint(line, point)
                    }
                    line.lineColor = KakaoRecommendedRoutePlanner.fixedUIColor(for: selected.id)
                    line.lineWidth = 8.0
                    line.priority = 10
                    KNMapAddPolyline(map, line)
                }

                // 출발지 점(파랑 원). 선택 경로 첫 좌표를 출발지로 표시한다.
                if let startPoint = routePoints.first {
                    let startMarker = KNMapCreateMarker(startPoint)
                    startMarker.icon = Self.startIcon()
                    startMarker.priority = 19
                    KNMapAddMarker(map, startMarker)
                }

                // 주황 핀: 선택한 경로의 자동 경유지.
                for (index, coordinate) in selected.autoWaypoints.enumerated() {
                    let point = katecPoint(sdk, coordinate)
                    let marker = KNMapCreateMarker(point)
                    marker.icon = Self.waypointIcon()
                    marker.tag = index + 1
                    marker.priority = 20
                    KNMapAddMarker(map, marker)
                }
            }

            let destinationPoint = katecPoint(sdk, parent.destination)
            boundsPoints.append(destinationPoint)
            let destinationMarker = KNMapCreateMarker(destinationPoint)
            destinationMarker.icon = Self.destinationIcon()
            destinationMarker.priority = 21
            KNMapAddMarker(map, destinationMarker)
            }

            guard needsFit, let first = boundsPoints.first else { return }
            fittedGeometryKey = geometry
            fittedSize = size
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for point in boundsPoints {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
            // 핀이 가장자리에 붙지 않도록 여유를 둔다(최소 약 700m).
            // 두 후보 경로를 모두 포함하므로 선택을 바꿔도 지도가 튀지 않는다.
            let padX = max((maxX - minX) * 0.12, 700)
            let padY = max((maxY - minY) * 0.12, 700)
            KNMapFitRegion(map,
                           FloatPoint(x: minX - padX, y: minY - padY),
                           FloatPoint(x: maxX + padX, y: maxY + padY))
            #endif
        }

        #if canImport(KNSDK)
        /// WGS84 좌표를 KNSDK 지도(KNMapView)가 쓰는 KATEC 평면 좌표로 바꾼다.
        private func katecPoint(_ sdk: KNSDK, _ coordinate: CLLocationCoordinate2D) -> FloatPoint {
            let katec = KNConvertWGS84ToKATEC(sdk, coordinate.longitude, coordinate.latitude)
            return FloatPoint(x: Float(katec.x), y: Float(katec.y))
        }

        /// 출발지 점 아이콘(파랑 원 + 흰 테두리, 지름 16pt).
        private static func startIcon() -> UIImage {
            badgeIcon(fill: .systemBlue, symbol: nil, diameter: 16, borderWidth: 2)
        }

        /// 자동 경유지 핀 아이콘(주황 원 + 흰 테두리 + 흰 mappin, 지름 30pt).
        private static func waypointIcon() -> UIImage {
            badgeIcon(fill: .systemOrange, symbol: "mappin", diameter: 30, borderWidth: 2.5)
        }

        /// 최종 목적지 핀 아이콘(빨강 원 + 흰 테두리 + 흰 flag.fill, 지름 32pt).
        private static func destinationIcon() -> UIImage {
            badgeIcon(fill: .systemRed, symbol: "flag.fill", diameter: 32, borderWidth: 2.5)
        }

        /// KNMapMarker.icon에 넘길 핀 배지를 투명 배경 위에 실제 RGB 색으로 직접 그린다.
        /// SF Symbol을 그대로 넘기면 KNSDK가 템플릿/라벨 색(검은 원 + 회색 기호)으로 그려
        /// 주황·빨강이 사라지므로, 원형 배지·흰 테두리·흰 기호를 비트맵으로 굽는다.
        private static func badgeIcon(fill: UIColor,
                                      symbol: String?,
                                      diameter: CGFloat,
                                      borderWidth: CGFloat) -> UIImage {
            let size = CGSize(width: diameter, height: diameter)
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false
            format.scale = max(UIScreen.main.scale, 2)
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                let cg = context.cgContext
                let bounds = CGRect(origin: .zero, size: size)
                let fillColor = fill.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
                // 흰 테두리 원
                cg.setFillColor(UIColor.white.cgColor)
                cg.fillEllipse(in: bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2))
                // 안쪽 컬러 원
                cg.setFillColor(fillColor.cgColor)
                cg.fillEllipse(in: bounds.insetBy(dx: borderWidth, dy: borderWidth))
                guard let symbol, let glyph = whiteSymbol(symbol, pointSize: diameter * 0.55) else { return }
                let glyphSize = glyph.size
                glyph.draw(in: CGRect(x: (diameter - glyphSize.width) / 2,
                                      y: (diameter - glyphSize.height) / 2,
                                      width: glyphSize.width,
                                      height: glyphSize.height))
            }
            return image.withRenderingMode(.alwaysOriginal)
        }

        /// SF Symbol을 흰색 글리프로 굽는다.
        /// 심볼을 기본(검은) 색으로 그린 뒤 sourceIn 블렌드로 흰색을 덮어, 틴트·팔레트 API의
        /// 렌더링 모드 차이에 기대지 않고 알파 모양만 남긴다.
        private static func whiteSymbol(_ symbol: String, pointSize: CGFloat) -> UIImage? {
            let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .bold)
            guard let base = UIImage(systemName: symbol, withConfiguration: config) else { return nil }
            let size = base.size
            guard size.width > 0, size.height > 0 else { return base }
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false
            format.scale = max(UIScreen.main.scale, 2)
            return UIGraphicsImageRenderer(size: size, format: format).image { context in
                base.draw(in: CGRect(origin: .zero, size: size))
                context.cgContext.setBlendMode(.sourceIn)
                context.cgContext.setFillColor(UIColor.white.cgColor)
                context.cgContext.fill(CGRect(origin: .zero, size: size))
            }
        }
        #endif

        /// 선택 후보를 뺀 기하 키. 경로 자체가 바뀔 때만 전체 맞춤을 다시 한다.
        private func geometryKey() -> String {
            let parts = parent.candidates.map { candidate -> String in
                let first = candidate.points.first.map { "\($0.latitude),\($0.longitude)" } ?? ""
                let last = candidate.points.last.map { "\($0.latitude),\($0.longitude)" } ?? ""
                return "\(candidate.id):\(candidate.points.count)|\(first)|\(last)"
            }.joined(separator: "||")
            return "\(parts)#\(parent.destination.latitude),\(parent.destination.longitude)"
        }

        /// 선택 후보·후보 경로·핀이 바뀐 경우에만 다시 그리도록 짧은 키를 만든다.
        private func routeKey() -> String {
            let selectedID = parent.selected?.id ?? ""
            let parts = parent.candidates.map { candidate -> String in
                let first = candidate.points.first.map { "\($0.latitude),\($0.longitude)" } ?? ""
                let last = candidate.points.last.map { "\($0.latitude),\($0.longitude)" } ?? ""
                let autos = candidate.autoWaypoints
                    .map { "\($0.latitude),\($0.longitude)" }.joined(separator: ";")
                return "\(candidate.id):\(candidate.points.count)|\(first)|\(last)|\(autos)"
            }.joined(separator: "||")
            return "\(selectedID)#\(parts)#\(parent.destination.latitude),\(parent.destination.longitude)"
        }
    }
}

