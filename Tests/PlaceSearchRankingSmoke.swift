import Foundation

@main
struct PlaceSearchRankingSmoke {
    static func main() {
        typealias Candidate = PlaceSearchRanking.Candidate

        func score(_ name: String, group: String = "", category: String = "",
                   address: String = "", isAddress: Bool = false, query: String) -> Int {
            PlaceSearchRanking.rank(
                Candidate(name: name, address: address, group: group, category: category, isAddress: isAddress),
                query: query, intent: PlaceSearchRanking.intent(for: query))
        }

        precondition(score("마곡역 5호선", group: "SW8", query: "마곡역")
                     < score("마곡역점", group: "FD6", query: "마곡역"))
        precondition(score("마곡역 5호선", group: "SW8", query: "마곡역")
                     < score("마곡역 1번출구", group: "SW8", query: "마곡역"))
        precondition(score("마곡역 5호선", group: "SW8", query: "서울 마곡역")
                     < score("마곡역점", group: "FD6", query: "서울 마곡역"))
        precondition(score("마곡역 2번출구", group: "SW8", query: "마곡역 2번 출구")
                     < score("마곡역 1번출구", group: "SW8", query: "마곡역 2번 출구"))
        precondition(score("마곡역 5호선", group: "SW8", query: "마곡역 5호선")
                     < score("마곡역", group: "SW8", query: "마곡역 5호선"))
        precondition(score("스타벅스 마곡역점", group: "CE7", query: "스타벅스 마곡역점")
                     < score("마곡역 5호선", group: "SW8", query: "스타벅스 마곡역점"))
        precondition(PlaceSearchRanking.intent(for: "마곡역 맛집") == nil)
        precondition(PlaceSearchRanking.intent(for: "영역") == nil)
        precondition(score("서울대학교 정문", group: "SC4", query: "서울대학교")
                     < score("서울대학교점", group: "FD6", query: "서울대학교"))
        precondition(score("이대서울병원 본관", group: "HP8", query: "이대서울병원")
                     < score("이대서울병원 약국", group: "PM9", query: "이대서울병원"))
        precondition(score("서울 강서구 공항대로 123", isAddress: true,
                           query: "공항대로 123")
                     < score("카페", group: "CE7", address: "서울 강서구 공항대로 123", query: "공항대로 123"))
        precondition(score("서울역", category: "교통,수송 > 기차,철도 > 기차역", query: "서울역")
                     < score("서울역점", group: "CE7", query: "서울역"))
        precondition(score("마곡역 5호선", group: "SW8", query: "마곡역")
                     < score("다른역", group: "SW8", query: "마곡역"))
        print("Place search ranking smoke tests passed")
    }
}
