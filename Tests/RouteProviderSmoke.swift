import Foundation

@main
struct RouteProviderSmoke {
    static func main() {
        func engines(_ preference: String, fallback: Bool, ready: Set<String>) -> [String] {
            RouteProviderPolicy.candidates(preferred: preference,
                                           alternate: preference == "naver" ? "kakao" : "naver",
                                           allowFallback: fallback, isReady: { ready.contains($0) })
        }
        precondition(engines("naver", fallback: true, ready: ["naver", "kakao"]) == ["naver", "kakao"])
        precondition(engines("kakao", fallback: true, ready: ["naver"]) == ["naver"])
        precondition(engines("naver", fallback: false, ready: ["naver", "kakao"]) == ["naver"])
        precondition(engines("kakao", fallback: false, ready: ["naver"]).isEmpty)
        precondition(engines("naver", fallback: false, ready: []).isEmpty)
        print("Route provider fallback/strict handling OK")
    }
}
