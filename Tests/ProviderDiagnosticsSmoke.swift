import Foundation

@main
struct ProviderDiagnosticsSmoke {
    static func main() {
        func data(_ json: String) -> Data { Data(json.utf8) }
        let bad = data(#"{"code":-401,"msg":"SECRET_KEY https://example.invalid/private"}"#)
        let auth = ProviderDiagnostics.http(401, kakaoData: bad)
        precondition(auth.contains("인증") && auth.contains("-401"))
        precondition(!auth.contains("SECRET_KEY") && !auth.contains("example"))
        precondition(ProviderDiagnostics.http(403).contains("권한"))
        precondition(ProviderDiagnostics.http(400, kakaoData: data(#"{"code":-10}"#)).contains("한도"))
        precondition(ProviderDiagnostics.transport(URLError(.timedOut)).contains("시간 초과"))
        let page = ProviderDiagnostics.ex(data(#"{"code":"SUCCESS","count":"2","pageSize":"2","list":[{"id":"synthetic"}]}"#))
        precondition(page.payload?.list.count == 1 && page.payload?.count == 2)
        precondition(!ProviderDiagnostics.completeCatalogue(locationRows: 1, count: 2, lastPage: 1, pages: 2))
        precondition(!ProviderDiagnostics.completeCatalogue(locationRows: 2, count: 2, lastPage: 1, pages: 2))
        precondition(ProviderDiagnostics.completeCatalogue(locationRows: 2, count: 2, lastPage: 2, pages: 2))
        precondition(!ProviderDiagnostics.completeDirections(rows: 1, count: 2))
        precondition(ProviderDiagnostics.completeDirections(rows: 2, count: 2))
        precondition(ProviderDiagnostics.ex(data("not JSON")).diagnostic.contains("JSON"))
        precondition(ProviderDiagnostics.ex(data(#"{"code":"SECRET_KEY"}"#)).diagnostic == "도로공사 응답 코드 비정상")
        precondition(ProviderDiagnostics.ex(data(#"{"code":"SUCCESS"}"#)).payload == nil)
        let noRoute = ProviderDiagnostics.kakaoRoute(data(#"{"routes":[{"result_code":101,"result_msg":"PRIVATE LOCATION"}]}"#))
        precondition(noRoute.route == nil && noRoute.diagnostic == "경로 결과 코드 101")
        precondition(ProviderDiagnostics.kakaoRoute(data(#"{"routes":[{"result_code":0}]}"#)).route != nil)
        var retry = ProviderRetryGate()
        let now = Date(timeIntervalSince1970: 100)
        retry.markFailure(key: "synthetic-1", now: now)
        precondition(!retry.canAttempt(key: "synthetic-1", now: now.addingTimeInterval(5), delay: 60))
        precondition(retry.canAttempt(key: "synthetic-2", now: now, delay: 60))
        precondition(retry.canAttempt(key: "synthetic-1", now: now.addingTimeInterval(60), delay: 60))
        retry.markFailure(key: "synthetic-1", now: now)
        precondition(!retry.canAttempt(key: "synthetic-1", now: now.addingTimeInterval(60), delay: 60))
        precondition(retry.canAttempt(key: "synthetic-1", now: now.addingTimeInterval(120), delay: 60))
        retry.reset()
        precondition(retry.canAttempt(key: "synthetic-1", now: now, delay: 60))
        print("Provider diagnostics smoke tests passed")
    }
}
