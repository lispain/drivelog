import Foundation

/// 차계부 양식(.xlsx) 등록 보관소 (test 브랜치).
///
/// 앱 번들에 양식을 넣지 않고, 사용자가 설정에서 파일 선택(document picker)으로
/// 고른 .xlsx 양식을 앱 샌드박스(Documents)에 복사해 보관한다.
/// 등록/교체/삭제가 가능하다. 차계부 엑셀은 드라이브에 해당 월 파일이 없을 때
/// 등록 양식 → 직전 달 차계부 파일 순서로 양식을 쓰므로, 등록은 선택 사항이다.
/// 원본 파일은 건드리지 않으며, 복사본만 앱 안에 남는다.
@MainActor
final class LogbookTemplateStore: ObservableObject {
    static let shared = LogbookTemplateStore()

    /// 등록된 양식의 원본 파일 이름. 미등록이면 nil.
    @Published private(set) var registeredFileName: String?
    /// 설정 화면에 그대로 보여줄 상태 문구.
    @Published private(set) var statusText: String = ""

    private static let fileNameDefaultsKey = "logbookTemplateFileName"
    private let templateURL: URL

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask)[0]
        templateURL = documents.appendingPathComponent("registered-logbook-form.xlsx")
        if FileManager.default.fileExists(atPath: templateURL.path) {
            registeredFileName = UserDefaults.standard.string(
                forKey: Self.fileNameDefaultsKey) ?? "차계부 양식.xlsx"
        } else {
            registeredFileName = nil
        }
    }

    var isRegistered: Bool { registeredFileName != nil }

    /// 등록된 양식 데이터. 미등록이거나 파일을 읽을 수 없으면 nil.
    func templateData() -> Data? {
        guard isRegistered else { return nil }
        return try? Data(contentsOf: templateURL)
    }

    /// document picker로 고른 .xlsx 파일을 검증한 뒤 샌드박스에 복사해 등록한다.
    /// 이미 등록된 양식이 있으면 새 파일로 교체한다.
    /// 검증에 실패하면 기존 등록 양식을 그대로 둔다.
    func register(from pickedURL: URL) {
        let accessed = pickedURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { pickedURL.stopAccessingSecurityScopedResource() }
        }
        guard pickedURL.pathExtension.lowercased() == "xlsx" else {
            statusText = "차계부 양식은 .xlsx 파일만 등록할 수 있어요."
            return
        }
        let data: Data
        do {
            data = try Data(contentsOf: pickedURL)
        } catch {
            statusText = "양식 파일을 읽지 못했어요: \(error.localizedDescription)"
            return
        }
        // 차계부 양식으로 쓸 수 있는지 현재 연/월 기준으로 한 번 만들어 보고 검증한다.
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        do {
            _ = try LogbookWorkbook.makeWorkbook(
                template: data,
                year: calendar.component(.year, from: now),
                month: calendar.component(.month, from: now),
                rows: [])
        } catch {
            statusText = "이 파일은 차계부 양식으로 쓸 수 없어요: \(error)"
            return
        }
        do {
            try data.write(to: templateURL, options: .atomic)
        } catch {
            statusText = "양식을 앱 안에 저장하지 못했어요: \(error.localizedDescription)"
            return
        }
        let name = pickedURL.lastPathComponent
        registeredFileName = name
        UserDefaults.standard.set(name, forKey: Self.fileNameDefaultsKey)
        statusText = "차계부 양식을 등록했어요: \(name)"
    }

    /// 등록된 양식 복사본을 지운다. 원본 파일과 기존 차계부 기록은 건드리지 않는다.
    func remove() {
        try? FileManager.default.removeItem(at: templateURL)
        registeredFileName = nil
        UserDefaults.standard.removeObject(forKey: Self.fileNameDefaultsKey)
        statusText = "등록된 차계부 양식을 삭제했어요."
    }
}
