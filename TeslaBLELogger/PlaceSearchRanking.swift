import Foundation

/// 검색 결과를 화면에 표시하기 위한 일시적인 분류. 저장하거나 차량으로 전송하지 않는다.
enum PlaceSearchRanking {
    struct Candidate {
        let name: String
        let address: String
        var group: String = ""
        var category: String = ""
        var isAddress: Bool = false
    }

    struct Intent {
        let group: String
        let stem: String
        var station: Bool = false
        var wantsExit: Bool = false
        var categoryWords: [String] = []
    }

    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                                  locale: Locale(identifier: "ko_KR"))
        return String(folded.filter { $0.isLetter || $0.isNumber })
    }

    static func isAddressQuery(_ query: String) -> Bool {
        // 도로명+건물번호 또는 동/리/가+지번. '역 2번 출구'는 주소로 보지 않는다.
        query.range(of: #"(?:대로|번길|로|길)\s*\d+(?:-\d+)?(?:\s|$)"#,
                    options: .regularExpression) != nil ||
        query.range(of: #"(?:동|리|가|읍|면)\s*(?:산\s*)?\d+(?:-\d+)?(?:\s|$)"#,
                    options: .regularExpression) != nil
    }

    static func intent(for query: String) -> Intent? {
        guard !isAddressQuery(query) else { return nil }
        let clean = normalize(query)
        guard !clean.isEmpty else { return nil }
        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map { normalize(String($0)) }
        // '서울 마곡역', '마곡역 5호선', '마곡역 2번 출구'도 역 검색으로 인식.
        // '마곡역 스타벅스', '마곡역점' 등 특정 상호를 검색하는 경우는 강제하지 않는다.
        if let i = tokens.lastIndex(where: { $0.count >= 2 && $0.hasSuffix("역")
            && !["지역", "구역", "영역", "번역", "무역", "용역", "교역"].contains($0) }) {
            let rest = tokens.dropFirst(i + 1).joined()
            let stationModifier = rest.isEmpty ||
                rest.range(of: #"^(?:\d+호선|공항철도|경의중앙선|신분당선|\d+번출구|출구)$"#,
                           options: .regularExpression) != nil
            if stationModifier {
                return Intent(group: "SW8", stem: tokens[i], station: true,
                              wantsExit: rest.contains("출구"),
                              categoryWords: ["지하철역", "기차역", "철도역"])
            }
        }
        // 붙여서 입력한 '마곡역2번출구'/'마곡역5호선'.
        if let range = clean.range(of: #"(?:\d+번출구|\d+호선)$"#, options: .regularExpression) {
            let stem = String(clean[..<range.lowerBound])
            if stem.count >= 2 && stem.hasSuffix("역") {
                return Intent(group: "SW8", stem: stem, station: true,
                              wantsExit: clean.hasSuffix("출구"),
                              categoryWords: ["지하철역", "기차역", "철도역"])
            }
        }

        // 명확한 시설 유형 접미사만 사용한다. 유형만 맞는 무관한 장소는 승격하지 않는다.
        let rules: [(suffixes: [String], group: String, words: [String])] = [
            (["병원", "의원", "치과", "한의원"], "HP8", ["병원", "의원", "치과", "한의원"]),
            (["약국"], "PM9", ["약국"]),
            (["초등학교", "중학교", "고등학교", "대학교", "학교", "캠퍼스"], "SC4", ["학교", "대학교"]),
            (["유치원", "어린이집"], "PS3", ["유치원", "어린이집"]),
            (["시청", "구청", "군청", "주민센터", "행정복지센터", "경찰서", "소방서", "우체국"], "PO3",
                ["공공기관", "관공서", "주민센터", "우체국"]),
            (["주차장"], "PK6", ["주차장"]),
            (["주유소", "충전소"], "OL7", ["주유소", "충전소"]),
            (["은행"], "BK9", ["은행"]),
            (["공항"], "", ["공항"]),
            (["버스터미널", "시외버스터미널", "고속버스터미널", "터미널"], "", ["터미널"])
        ]
        for rule in rules {
            if rule.suffixes.contains(where: { clean.hasSuffix($0) }) {
                let last = tokens.last ?? clean
                let stem = rule.suffixes.contains(last) ? clean : last
                return Intent(group: rule.group, stem: stem, categoryWords: rule.words)
            }
        }
        return nil
    }

    static func categoryMatches(_ candidate: Candidate, intent: Intent) -> Bool {
        guard !candidate.isAddress else { return false }
        if !intent.group.isEmpty && !candidate.group.isEmpty {
            return candidate.group == intent.group
        }
        // 역 출입구/기차역, 공항 등 그룹코드가 비어 있는 경우 세부 카테고리로 확인.
        let tail = candidate.category.split(separator: ">").last.map(String.init) ?? ""
        let category = normalize(tail)
        return intent.categoryWords.contains { word in
            category == normalize(word) || category.hasPrefix(normalize(word))
        }
    }

    static func nameMatchesIntent(_ candidate: Candidate, intent: Intent) -> Bool {
        let name = normalize(candidate.name)
        return !intent.stem.isEmpty && name.contains(intent.stem)
    }

    static func rank(_ candidate: Candidate, query: String, intent: Intent?) -> Int {
        let q = normalize(query)
        let name = normalize(candidate.name)
        let address = normalize(candidate.address)
        guard !q.isEmpty else { return 9 }
        if isAddressQuery(query) && candidate.isAddress { return 0 }
        // 실제 유형이 맞고 이름도 맞는 시설은 가게/주소보다 먼저. 단, 경유 후보 자동 수신에는 적용하지 않는다.
        if let intent, categoryMatches(candidate, intent: intent),
           nameMatchesIntent(candidate, intent: intent) || name.contains(q) {
            if intent.station {
                let exit = name.contains("출구") || normalize(candidate.category).contains("출입구")
                if intent.wantsExit {
                    if name == q || name.contains(q) { return 0 }
                    // 요청한 출구 번호가 다른 출구/역보다 우선. 다른 출구까지 무조건 올리지는 않는다.
                    return 5
                }
                if exit { return 4 }
            }
            if name == q { return 0 }
            // 호선 등 구체적인 이름을 입력한 경우 그 전체 이름을 먼저 고려한다.
            if intent.station && q.hasSuffix("호선") {
                return name.contains(q) ? 0 : 1
            }
            return name == intent.stem ? 0 : 1
        }
        if !candidate.isAddress {
            if name == q { return 2 }
            if name.hasPrefix(q) { return 3 }
            if name.contains(q) { return 4 }
            if address.contains(q) { return 6 }
            return 8
        }
        // 주소를 검색한 것이 아니면 정확한 상호/시설 후보보다 아래에 둔다.
        if name == q { return 3 }
        if name.contains(q) || address.contains(q) { return 7 }
        return 9
    }
}
