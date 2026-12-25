import Foundation
import AuthenticationServices
import SwiftUI

/// 구글 드라이브 동기화 오류. 토큰 값은 오류 메시지에 절대 넣지 않는다.
enum GoogleDriveSyncError: LocalizedError {
    case missingClientId
    case invalidClientId
    case notConnected
    case needsReconnect
    case authorizationFailed(String)
    case tokenRequestFailed(code: String, message: String)
    case httpError(statusCode: Int, message: String)
    case invalidResponse
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .missingClientId:
            return "구글 OAuth 클라이언트 ID가 입력되지 않았습니다. 설정 안내를 보고 먼저 입력해 주세요."
        case .invalidClientId:
            return "클라이언트 ID 형식이 올바르지 않습니다. iOS 유형 클라이언트 ID(...apps.googleusercontent.com)를 입력해 주세요."
        case .notConnected:
            return "구글 드라이브에 연결되지 않았습니다. 먼저 연결해 주세요."
        case .needsReconnect:
            return "구글 로그인이 만료됐습니다. 다시 연결해 주세요."
        case .authorizationFailed(let message):
            return "구글 로그인에 실패했습니다: \(message)"
        case .tokenRequestFailed(_, let message):
            return "구글 토큰 발급에 실패했습니다: \(message)"
        case .httpError(let statusCode, let message):
            return "구글 드라이브 요청이 실패했습니다(HTTP \(statusCode)): \(message)"
        case .invalidResponse:
            return "구글 서버 응답을 해석할 수 없습니다."
        case .invalidInput(let message):
            return message
        }
    }
}

/// 드라이브 CSV 병합 결과.
enum GoogleDriveMergeResult {
    /// 드라이브에 파일이 없어 새로 저장함.
    case created
    /// 기존 파일에 중복이 아닌 행을 이만큼 추가함.
    case merged(addedRows: Int)
    /// 기존 파일에 이미 모든 기록이 있어 변경 없음.
    case unchanged
    /// 기존 파일과 새 CSV의 헤더(열 형식)가 달라 기존 파일을 건드리지 않음.
    case headerMismatch

    var summary: String {
        switch self {
        case .created: return "새로 저장"
        case .merged(let addedRows): return "새 기록 \(addedRows)건 추가"
        case .unchanged: return "변경 없음"
        case .headerMismatch: return "열 형식이 달라 건드리지 않음"
        }
    }
}

/// 월별 주행기록 CSV(예: YYYY-MM.csv)와 차계부 엑셀(예: 차계부_YYYY-MM.xlsx)을 구글 드라이브
/// `드라이브로그/주행기록`, `드라이브로그/차계부` 폴더에 보존·병합 저장하고,
/// 기존 CSV를 가져와 이어쓰기 위한 동기화 객체.
///
/// 방식:
/// - 사용자가 구글 클라우드에서 만든 OAuth "iOS" 클라이언트 ID를 설정에 입력하면
///   ASWebAuthenticationSession + PKCE(S256, 클라이언트 시크릿 없음)로 로그인한다.
/// - 권한 범위는 drive.file 하나만 쓴다. 즉 이 앱이 만든 폴더/파일만 보이고 다룰 수 있다.
///   드라이브 웹/앱에서 미리 만들어 둔 동명 폴더나, 공유 시트로 수동 저장한 파일은
///   이 권한으로 찾을 수 없으므로, 폴더와 파일은 처음 업로드할 때 앱이 만든 것을 써야 한다.
/// - 리다이렉트는 구글 iOS 클라이언트 규격대로 클라이언트 ID를 뒤집은 스킴
///   (com.googleusercontent.apps.<접두사>:/oauth2redirect)을 쓴다. 번들 ID 스킴은
///   구글 iOS 클라이언트가 받아주지 않는다. ASWebAuthenticationSession이 콜백 스킴을
///   직접 가로채므로 Info.plist에 URL 스킴을 등록할 필요가 없다.
/// - 액세스/리프레시 토큰은 KeychainStore에 보관하고, 클라이언트 ID(비밀값 아님)만
///   UserDefaults에 저장한다.
///
@MainActor
final class GoogleDriveSync: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    /// 리프레시 토큰이 보관돼 있으면 true. 실제 유효성은 요청 시점에 확인되며,
    /// 만료/취소가 확인되면 false로 돌아간다.
    @Published var isConnected: Bool
    /// 설정 화면에 그대로 보여줄 상태 문구.
    @Published var statusText: String
    /// 사용자가 입력한 OAuth iOS 클라이언트 ID. 입력 즉시 UserDefaults에 저장된다.
    /// 설정 화면에서 TextField("클라이언트 ID", text: $driveSync.clientId)처럼 바인딩하면 된다.
    @Published var clientId: String {
        didSet {
            UserDefaults.standard.set(
                clientId.trimmingCharacters(in: .whitespacesAndNewlines),
                forKey: Self.clientIdDefaultsKey
            )
        }
    }

    /// 설정 화면에 그대로 보여줄 구글 클라우드 콘솔 설정 안내.
    static let setupGuide: String = """
    구글 드라이브 자동 저장을 켜려면 본인 구글 계정으로 OAuth 클라이언트 ID를 한 번 만들어 입력해야 합니다. 클라이언트 시크릿은 없습니다.

    1. 컴퓨터 브라우저에서 console.cloud.google.com에 접속해 프로젝트를 새로 만들거나 선택합니다.
    2. "API 및 서비스 > 라이브러리"에서 "Google Drive API"를 찾아 "사용"으로 켭니다.
    3. "Google Auth Platform"(또는 "API 및 서비스 > OAuth 동의 화면")에서 시작합니다. 대상(Audience)은 "외부(External)", 앱 이름은 알아볼 수 있는 이름(예: 드라이브로그), 지원 이메일은 본인 이메일을 입력합니다.
    4. 데이터 액세스(Data Access)에서 범위 추가: https://www.googleapis.com/auth/drive.file 하나만 추가합니다. 이 범위는 비민감 범위라 별도 심사 없이 쓸 수 있습니다.
    5. 대상(Audience) 화면에서 본인 이메일을 테스트 사용자로 추가한 뒤, "앱 게시(Publish app)"를 눌러 상태를 "프로덕션(In production)"으로 바꿉니다. 테스트 상태로 두면 로그인 토큰이 7일마다 만료돼 매주 다시 연결해야 합니다.
    6. "사용자 인증 정보 > 사용자 인증 정보 만들기 > OAuth 클라이언트 ID"에서 애플리케이션 유형을 "iOS"로 고르고, 번들 ID에 com.lispain.teslablelogger를 입력해 만듭니다.
    7. 발급된 클라이언트 ID(...apps.googleusercontent.com로 끝나는 값)를 복사해 이 앱 설정 칸에 붙여 넣습니다.
    8. "구글 드라이브 연결" 버튼을 눌러 본인 계정으로 로그인하고 동의를 마칩니다.

    주의:
    - 저장 폴더는 드라이브 최상위의 '드라이브로그'와 그 아래 '주행기록'·'차계부' 폴더로, 첫 연결/저장 때 앱이 자동으로 만듭니다. 드라이브에서 미리 만들어 둔 동명 폴더는 앱 권한(drive.file)으로 보이지 않아, 앱이 같은 이름의 폴더를 따로 만들 수 있습니다. 기존 CSV를 이어쓰려면 앱이 만든 폴더 안의 파일이어야 합니다.
    - 기존 CSV 파일이 있으면 내용을 지우지 않고, 기존 헤더와 행은 그대로 둔 채 중복을 뺀 새 기록만 뒤에 덧붙입니다(병합).
    - 공유 시트로 드라이브 앱에 수동 저장한 CSV는 백업용일 뿐, 앱이 다시 내려받아 이어쓸 수 없습니다.
    - 클라이언트 ID는 비밀값이 아니지만, 토큰은 앱이 키체인에 보관합니다. 연결을 끊으면 토큰이 기기에서 지워집니다.
    """

    /// 드라이브 최상위 폴더 이름.
    static let rootFolderName = "드라이브로그"
    /// 드라이브로그 하위 주행기록 폴더 이름.
    static let tripsFolderName = "주행기록"
    /// 드라이브로그 하위 차계부 폴더 이름.
    static let logbookFolderName = "차계부"

    private static let clientIdDefaultsKey = "googleDriveClientId"
    private static let tokenKeychainAccount = "googleDriveTokens"
    private static let scope = "https://www.googleapis.com/auth/drive.file"
    private static let folderMimeType = "application/vnd.google-apps.folder"
    private static let csvMimeType = "text/csv"
    static let xlsxMimeType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

    /// 로그인 세션이 끝나기 전에 해제되지 않도록 붙잡아 둔다.
    private var authSession: ASWebAuthenticationSession?

    override init() {
        // 저장된 클라이언트 ID가 있으면 그대로 쓰고, 없으면 빈 값으로 시작한다.
        let savedClientId = UserDefaults.standard.string(forKey: Self.clientIdDefaultsKey) ?? ""
        let hasToken = Self.loadTokens() != nil
        let connected = hasToken && !savedClientId.isEmpty
        clientId = savedClientId
        isConnected = connected
        if connected {
            statusText = "구글 드라이브에 연결돼 있습니다."
        } else if savedClientId.isEmpty {
            statusText = "클라이언트 ID를 입력한 뒤 연결해 주세요."
        } else {
            statusText = "구글 드라이브 연결이 필요합니다."
        }
        super.init()
    }

    // MARK: - 연결 / 해제

    /// ASWebAuthenticationSession으로 구글 로그인을 띄우고 토큰을 키체인에 저장한다.
    /// 실패해도 던지지 않고 statusText에 이유를 남긴다(설정 화면 버튼에서 바로 호출 가능).
    func connect() async {
        statusText = "구글 로그인 중…"
        do {
            try await performConnect()
        } catch {
            let nsError = error as NSError
            if nsError.domain == ASWebAuthenticationSessionErrorDomain && nsError.code == 1 {
                // ASWebAuthenticationSessionError.canceledLogin
                statusText = "구글 로그인이 취소됐습니다."
            } else {
                statusText = error.localizedDescription
            }
            if Self.loadTokens() == nil {
                isConnected = false
            }
        }
        authSession = nil
    }

    /// 기기에 보관된 토큰을 지운다. 구글 계정 쪽 권한 자체는 myaccount.google.com의
    /// 타사 액세스 화면에서 따로 취소할 수 있다.
    func disconnect() {
        Self.clearTokens()
        isConnected = false
        statusText = "구글 드라이브 연결을 끊었습니다."
    }

    private func performConnect() async throws {
        guard let callbackScheme = redirectScheme else {
            throw canonicalClientId.isEmpty
                ? GoogleDriveSyncError.missingClientId
                : GoogleDriveSyncError.invalidClientId
        }
        let redirectURI = "\(callbackScheme):/oauth2redirect"
        let codeVerifier = Self.makeCodeVerifier()
        let codeChallenge = Self.base64URL(GoogleDriveSHA256.hash(Data(codeVerifier.utf8)))
        let state = UUID().uuidString

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: canonicalClientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            // 리프레시 토큰을 받기 위해 오프라인 액세스 + 동의 화면을 명시한다.
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        guard let authURL = components?.url else {
            throw GoogleDriveSyncError.invalidResponse
        }

        let callbackURL = try await authenticate(url: authURL, callbackScheme: callbackScheme)
        let queryItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var parameters: [String: String] = [:]
        for item in queryItems {
            if let value = item.value {
                parameters[item.name] = value
            }
        }
        if let errorCode = parameters["error"] {
            throw GoogleDriveSyncError.authorizationFailed(errorCode)
        }
        guard parameters["state"] == state else {
            throw GoogleDriveSyncError.authorizationFailed("상태 값이 일치하지 않습니다.")
        }
        guard let code = parameters["code"], !code.isEmpty else {
            throw GoogleDriveSyncError.authorizationFailed("인증 코드가 없습니다.")
        }

        let response = try await requestTokens(form: [
            "code": code,
            "client_id": canonicalClientId,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code",
            "code_verifier": codeVerifier,
        ])

        // 재연결 시 리프레시 토큰이 새로 안 오면 같은 클라이언트의 기존 토큰을 유지한다.
        let existing = Self.loadTokens()
        let existingRefreshToken = (existing?.clientId == canonicalClientId) ? existing?.refreshToken : nil
        let refreshToken = response.refreshToken ?? existingRefreshToken
        let tokens = GoogleDriveStoredTokens(
            accessToken: response.accessToken,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(response.expiresIn),
            clientId: canonicalClientId
        )
        Self.saveTokens(tokens)
        isConnected = true
        statusText = refreshToken == nil
            ? "연결됐지만 갱신 토큰이 없어 약 1시간 뒤 다시 연결해야 할 수 있습니다."
            : "구글 드라이브에 연결됐습니다."
    }

    private func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let box = GoogleDriveContinuationBox(continuation)
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
                if let callbackURL {
                    box.resume(with: .success(callbackURL))
                } else if let error {
                    box.resume(with: .failure(error))
                } else {
                    box.resume(with: .failure(
                        GoogleDriveSyncError.authorizationFailed("콜백이 비어 있습니다.")
                    ))
                }
            }
            session.presentationContextProvider = self
            // 구글 계정 로그인이 유지되도록 임시 세션은 쓰지 않는다.
            session.prefersEphemeralWebBrowserSession = false
            authSession = session
            if !session.start() {
                box.resume(with: .failure(
                    GoogleDriveSyncError.authorizationFailed("로그인 화면을 열 수 없습니다.")
                ))
            }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            for scene in scenes {
                if let keyWindow = scene.windows.first(where: { $0.isKeyWindow }) {
                    return keyWindow
                }
            }
            return scenes.first?.windows.first ?? ASPresentationAnchor()
        }
    }

    // MARK: - 업로드 / 다운로드

    /// 드라이브 최상위 '드라이브로그' 아래 '주행기록'·'차계부' 폴더를 찾거나 만든다.
    /// 연결 직후 폴더를 바로 만들어 두기 위해 공개 메서드로 둔다.
    @discardableResult
    func ensureBackupFolders() async throws -> (rootId: String, tripsId: String, logbookId: String) {
        let rootId = try await ensureRootFolderId()
        let tripsId = try await ensureSubfolderId(name: Self.tripsFolderName, rootId: rootId)
        let logbookId = try await ensureSubfolderId(name: Self.logbookFolderName, rootId: rootId)
        return (rootId, tripsId, logbookId)
    }

    /// 같은 이름 파일이 없으면 새로 만들고, 있으면 기존 내용(헤더·행)을 보존한 채
    /// 중복을 뺀 새 행만 뒤에 덧붙인다(덮어쓰기로 지우지 않는다).
    /// 기존 파일의 헤더와 새 CSV의 헤더가 다르면 기존 파일을 건드리지 않고 .headerMismatch를 돌려준다.
    @discardableResult
    func mergeMonthlyCSV(fileName: String, data: Data, folderName: String,
                         keyColumns: [String]? = nil) async throws -> GoogleDriveMergeResult {
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !folder.isEmpty else {
            throw GoogleDriveSyncError.invalidInput("파일 이름과 폴더 이름이 필요합니다.")
        }
        statusText = "구글 드라이브에 저장 중…"
        do {
            let rootId = try await ensureRootFolderId()
            let folderId = try await ensureSubfolderId(name: folder, rootId: rootId)
            let existingFileId = try await findFileId(name: name, folderId: folderId)
            let newText = Self.decodeCSVText(data) ?? ""
            if let existingFileId {
                let existingData = try await downloadFile(id: existingFileId)
                let existingText = Self.decodeCSVText(existingData) ?? ""
                let merged = LogbookStore.mergeCSV(existingText: existingText,
                                                    newText: newText,
                                                    keyColumns: keyColumns)
                guard merged.headerMatches else {
                    isConnected = true
                    statusText = "\(Self.rootFolderName)/\(folder)/\(name): 기존 파일과 열 형식이 달라 건드리지 않았습니다."
                    return .headerMismatch
                }
                guard merged.added > 0 else {
                    isConnected = true
                    statusText = "\(Self.rootFolderName)/\(folder)/\(name) 새 기록 없음"
                    return .unchanged
                }
                let mergedData = Self.csvData(merged.text, includeBOM: Self.hasBOM(existingData))
                _ = try await uploadMultipart(
                    fileName: name,
                    data: mergedData,
                    folderId: folderId,
                    existingFileId: existingFileId,
                    mimeType: Self.csvMimeType
                )
                isConnected = true
                statusText = "\(Self.rootFolderName)/\(folder)/\(name)에 새 기록 \(merged.added)건 추가"
                return .merged(addedRows: merged.added)
            }
            _ = try await uploadMultipart(
                fileName: name,
                data: data,
                folderId: folderId,
                existingFileId: nil,
                mimeType: Self.csvMimeType
            )
            isConnected = true
            statusText = "\(Self.rootFolderName)/\(folder)/\(name) 새로 저장"
            return .created
        } catch {
            statusText = "저장 실패: \(error.localizedDescription)"
            throw error
        }
    }

    /// 폴더(`드라이브로그/<folderName>`)에 파일을 저장한다.
    /// 같은 이름 파일이 있으면 내용을 교체(PATCH), 없으면 새로 만든다(POST).
    /// xlsx처럼 호출 쪽에서 기존 내용을 병합해 새 데이터를 만든 경우에 쓴다.
    func uploadBackupFile(fileName: String, data: Data, folderName: String,
                          mimeType: String) async throws {
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !folder.isEmpty else {
            throw GoogleDriveSyncError.invalidInput("파일 이름과 폴더 이름이 필요합니다.")
        }
        statusText = "구글 드라이브에 저장 중…"
        do {
            let rootId = try await ensureRootFolderId()
            let folderId = try await ensureSubfolderId(name: folder, rootId: rootId)
            let existingFileId = try await findFileId(name: name, folderId: folderId)
            _ = try await uploadMultipart(
                fileName: name,
                data: data,
                folderId: folderId,
                existingFileId: existingFileId,
                mimeType: mimeType
            )
            isConnected = true
            statusText = "\(Self.rootFolderName)/\(folder)/\(name) \(existingFileId == nil ? "새로 저장" : "업데이트 완료")"
        } catch {
            statusText = "저장 실패: \(error.localizedDescription)"
            throw error
        }
    }

    /// 드라이브로그/차계부 같은 하위 폴더에 있는 파일을 내려받는다(없으면 nil).
    /// 먼저 `드라이브로그/<folder>/<name>`을 찾고, 없으면 예전 구조인
    /// 최상위 `<folder>/<name>` 폴더도 폴백으로 살펴본다.
    /// drive.file 권한이라 앱이 만든 폴더/파일만 찾을 수 있다.
    func downloadBackupFile(fileName: String, folderName: String) async throws -> Data? {
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !folder.isEmpty else {
            throw GoogleDriveSyncError.invalidInput("파일 이름과 폴더 이름이 필요합니다.")
        }
        statusText = "구글 드라이브에서 가져오는 중…"
        do {
            var targetFileId: String?
            if let rootId = try await findFolderId(name: Self.rootFolderName, parentId: "root"),
               let folderId = try await findFolderId(name: folder, parentId: rootId) {
                targetFileId = try await findFileId(name: name, folderId: folderId)
            }
            // 예전 최상위 폴더 구조 폴백
            if targetFileId == nil,
               let legacyFolderId = try await findFolderId(name: folder, parentId: "root") {
                targetFileId = try await findFileId(name: name, folderId: legacyFolderId)
            }
            guard let fileId = targetFileId else {
                statusText = "드라이브에 \(Self.rootFolderName)/\(folder)/\(name) 파일이 없습니다."
                return nil
            }
            let data = try await downloadFile(id: fileId)
            isConnected = true
            statusText = "\(Self.rootFolderName)/\(folder)/\(name) 가져오기 완료"
            return data
        } catch {
            statusText = "가져오기 실패: \(error.localizedDescription)"
            throw error
        }
    }

    /// 파일 ID로 파일 내용을 내려받는다.
    private func downloadFile(id: String) async throws -> Data {
        let url = try Self.makeURL(
            "https://www.googleapis.com/drive/v3/files/\(Self.encodePathComponent(id))",
            queryItems: [URLQueryItem(name: "alt", value: "media")]
        )
        return try await driveRequest {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            return request
        }
    }

    // MARK: - 클라이언트 ID / 리다이렉트

    /// 뒤집힌 형태(com.googleusercontent.apps.<접두사>)로 붙여넣어도 원래 ID로 되돌린다.
    private var canonicalClientId: String {
        let trimmed = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let reversedPrefix = "com.googleusercontent.apps."
        if trimmed.hasPrefix(reversedPrefix) {
            return String(trimmed.dropFirst(reversedPrefix.count)) + ".apps.googleusercontent.com"
        }
        return trimmed
    }

    /// 구글 iOS 클라이언트의 콜백 스킴은 클라이언트 ID를 뒤집은 형태다.
    private var redirectScheme: String? {
        let suffix = ".apps.googleusercontent.com"
        let id = canonicalClientId
        guard id.hasSuffix(suffix) else { return nil }
        let prefix = String(id.dropLast(suffix.count))
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        guard !prefix.isEmpty,
              prefix.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }
        return "com.googleusercontent.apps.\(prefix)"
    }

    // MARK: - 토큰

    /// 만료됐으면 리프레시 토큰으로 갱신한 액세스 토큰을 돌려준다.
    private func validAccessToken(forceRefresh: Bool) async throws -> String {
        guard !canonicalClientId.isEmpty else {
            throw GoogleDriveSyncError.missingClientId
        }
        guard redirectScheme != nil else {
            throw GoogleDriveSyncError.invalidClientId
        }
        guard let tokens = Self.loadTokens() else {
            isConnected = false
            throw GoogleDriveSyncError.notConnected
        }
        guard tokens.clientId == canonicalClientId else {
            // 클라이언트 ID를 바꾼 경우 옛 토큰은 쓸 수 없다.
            Self.clearTokens()
            isConnected = false
            statusText = "클라이언트 ID가 바뀌어 다시 연결해야 합니다."
            throw GoogleDriveSyncError.needsReconnect
        }
        if !forceRefresh && tokens.expiresAt > Date().addingTimeInterval(60) {
            return tokens.accessToken
        }
        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else {
            isConnected = false
            statusText = "구글 로그인이 만료됐습니다. 다시 연결해 주세요."
            throw GoogleDriveSyncError.needsReconnect
        }
        do {
            let response = try await requestTokens(form: [
                "client_id": canonicalClientId,
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
            ])
            let updated = GoogleDriveStoredTokens(
                accessToken: response.accessToken,
                refreshToken: response.refreshToken ?? refreshToken,
                expiresAt: Date().addingTimeInterval(response.expiresIn),
                clientId: canonicalClientId
            )
            Self.saveTokens(updated)
            isConnected = true
            return updated.accessToken
        } catch let error as GoogleDriveSyncError {
            if case .tokenRequestFailed(let code, _) = error,
               code == "invalid_grant" || code == "invalid_client" {
                Self.clearTokens()
                isConnected = false
                statusText = "구글 로그인이 만료됐습니다. 다시 연결해 주세요."
                throw GoogleDriveSyncError.needsReconnect
            }
            throw error
        }
    }

    private func requestTokens(form: [String: String]) async throws -> GoogleDriveTokenResponse {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else {
            throw GoogleDriveSyncError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.formEncoded(form).utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveSyncError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let parsed = Self.parseOAuthError(data)
            throw GoogleDriveSyncError.tokenRequestFailed(
                code: parsed.code,
                message: parsed.message.isEmpty ? "HTTP \(http.statusCode)" : parsed.message
            )
        }
        do {
            return try JSONDecoder().decode(GoogleDriveTokenResponse.self, from: data)
        } catch {
            throw GoogleDriveSyncError.invalidResponse
        }
    }

    private static func loadTokens() -> GoogleDriveStoredTokens? {
        guard let data = KeychainStore.load(account: tokenKeychainAccount) else {
            return nil
        }
        return try? JSONDecoder().decode(GoogleDriveStoredTokens.self, from: data)
    }

    private static func saveTokens(_ tokens: GoogleDriveStoredTokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        KeychainStore.save(data, account: tokenKeychainAccount)
    }

    private static func clearTokens() {
        KeychainStore.delete(account: tokenKeychainAccount)
    }

    // MARK: - Drive API

    /// 인증 헤더를 붙여 요청하고, 401이면 토큰을 강제 갱신해 한 번만 다시 시도한다.
    private func driveRequest(_ makeRequest: () -> URLRequest) async throws -> Data {
        for attempt in 0...1 {
            let accessToken = try await validAccessToken(forceRefresh: attempt == 1)
            var request = makeRequest()
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw GoogleDriveSyncError.invalidResponse
            }
            if http.statusCode == 401 && attempt == 0 {
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw GoogleDriveSyncError.httpError(
                    statusCode: http.statusCode,
                    message: Self.errorMessage(from: data)
                )
            }
            return data
        }
        throw GoogleDriveSyncError.invalidResponse
    }

    /// 지정한 부모(`root` 또는 폴더 ID) 바로 아래의 폴더를 이름으로 찾는다.
    private func findFolderId(name: String, parentId: String) async throws -> String? {
        let query = "name = '\(Self.escapeQueryLiteral(name))' "
            + "and mimeType = '\(Self.folderMimeType)' and trashed = false "
            + "and '\(Self.escapeQueryLiteral(parentId))' in parents"
        let url = try Self.makeURL(
            "https://www.googleapis.com/drive/v3/files",
            queryItems: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "fields", value: "files(id,name,createdTime)"),
                URLQueryItem(name: "spaces", value: "drive"),
                URLQueryItem(name: "orderBy", value: "createdTime"),
                URLQueryItem(name: "pageSize", value: "10"),
            ]
        )
        let data = try await driveRequest {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            return request
        }
        return Self.firstFileId(in: data)
    }

    /// 부모 아래에 폴더를 만든다. (`parents: [parentId]`)
    private func createFolder(name: String, parentId: String) async throws -> String {
        let url = try Self.makeURL(
            "https://www.googleapis.com/drive/v3/files",
            queryItems: [URLQueryItem(name: "fields", value: "id")]
        )
        let metadata: [String: Any] = [
            "name": name,
            "mimeType": Self.folderMimeType,
            "parents": [parentId],
        ]
        let body = try JSONSerialization.data(withJSONObject: metadata)
        let data = try await driveRequest {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            return request
        }
        guard let id = Self.fileId(in: data) else {
            throw GoogleDriveSyncError.invalidResponse
        }
        return id
    }

    /// 드라이브 최상위의 '드라이브로그' 폴더를 찾거나 만든다.
    private func ensureRootFolderId() async throws -> String {
        if let existing = try await findFolderId(name: Self.rootFolderName, parentId: "root") {
            return existing
        }
        return try await createFolder(name: Self.rootFolderName, parentId: "root")
    }

    /// '드라이브로그' 아래의 하위 폴더(주행기록/차계부)를 찾거나 만든다.
    private func ensureSubfolderId(name: String, rootId: String) async throws -> String {
        if let existing = try await findFolderId(name: name, parentId: rootId) {
            return existing
        }
        return try await createFolder(name: name, parentId: rootId)
    }

    private func findFileId(name: String, folderId: String) async throws -> String? {
        let query = "name = '\(Self.escapeQueryLiteral(name))' "
            + "and '\(Self.escapeQueryLiteral(folderId))' in parents and trashed = false"
        let url = try Self.makeURL(
            "https://www.googleapis.com/drive/v3/files",
            queryItems: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "fields", value: "files(id,name,modifiedTime)"),
                URLQueryItem(name: "spaces", value: "drive"),
                URLQueryItem(name: "orderBy", value: "modifiedTime desc"),
                URLQueryItem(name: "pageSize", value: "10"),
            ]
        )
        let data = try await driveRequest {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            return request
        }
        // 동명 파일이 여럿이면 가장 최근에 수정된 것을 덮어쓰기/다운로드 대상으로 삼는다.
        return Self.firstFileId(in: data)
    }

    private func uploadMultipart(
        fileName: String,
        data: Data,
        folderId: String,
        existingFileId: String?,
        mimeType: String
    ) async throws -> Data {
        var metadata: [String: Any] = ["name": fileName, "mimeType": mimeType]
        if existingFileId == nil {
            metadata["parents"] = [folderId]
        }
        let metadataData = try JSONSerialization.data(withJSONObject: metadata)
        let metadataJSON = String(data: metadataData, encoding: .utf8) ?? "{}"
        let boundary = "Boundary-\(UUID().uuidString)"

        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(Data("\(metadataJSON)\r\n".utf8))
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let baseURL: String
        let method: String
        if let existingFileId {
            baseURL = "https://www.googleapis.com/upload/drive/v3/files/\(Self.encodePathComponent(existingFileId))"
            method = "PATCH"
        } else {
            baseURL = "https://www.googleapis.com/upload/drive/v3/files"
            method = "POST"
        }
        let url = try Self.makeURL(
            baseURL,
            queryItems: [
                URLQueryItem(name: "uploadType", value: "multipart"),
                URLQueryItem(name: "fields", value: "id,name,modifiedTime"),
            ]
        )
        return try await driveRequest {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue(
                "multipart/related; boundary=\(boundary)",
                forHTTPHeaderField: "Content-Type"
            )
            request.httpBody = body
            return request
        }
    }

    // MARK: - 작은 도우미

    private static func decodeCSVText(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        // BOM 문자(U+FEFF)는 따로 hasBOM으로 판단하므로 본문에서는 뗀다.
        return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    private static func hasBOM(_ data: Data) -> Bool {
        guard data.count >= 3 else { return false }
        return [UInt8](data.prefix(3)) == [0xEF, 0xBB, 0xBF]
    }

    private static func csvData(_ text: String, includeBOM: Bool) -> Data {
        var data = includeBOM ? Data([0xEF, 0xBB, 0xBF]) : Data()
        data.append(Data(text.utf8))
        return data
    }

    private static func makeURL(_ base: String, queryItems: [URLQueryItem]) throws -> URL {
        var components = URLComponents(string: base)
        components?.queryItems = queryItems
        guard let url = components?.url else {
            throw GoogleDriveSyncError.invalidResponse
        }
        return url
    }

    private static func encodePathComponent(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Drive 검색식 문자열 리터럴 안에서 역슬래시와 작은따옴표를 이스케이프한다.
    private static func escapeQueryLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    private static func firstFileId(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any],
              let files = dictionary["files"] as? [[String: Any]],
              let first = files.first,
              let id = first["id"] as? String,
              !id.isEmpty else {
            return nil
        }
        return id
    }

    private static func fileId(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any],
              let id = dictionary["id"] as? String,
              !id.isEmpty else {
            return nil
        }
        return id
    }

    private static func errorMessage(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data),
           let dictionary = object as? [String: Any],
           let error = dictionary["error"] as? [String: Any],
           let message = error["message"] as? String,
           !message.isEmpty {
            return String(message.prefix(300))
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        return text.isEmpty ? "알 수 없는 오류" : String(text.prefix(300))
    }

    private static func parseOAuthError(_ data: Data) -> (code: String, message: String) {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            return ("", String((String(data: data, encoding: .utf8) ?? "").prefix(300)))
        }
        let code = dictionary["error"] as? String ?? ""
        let description = dictionary["error_description"] as? String ?? ""
        return (code, description.isEmpty ? code : description)
    }

    private static func formEncoded(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
    }

    private static func makeCodeVerifier() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in
            UInt8.random(in: UInt8.min...UInt8.max, using: &generator)
        }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// 키체인에 JSON으로 보관하는 토큰 묶음.
private struct GoogleDriveStoredTokens: Codable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var clientId: String
}

/// oauth2.googleapis.com/token 응답.
private struct GoogleDriveTokenResponse: Decodable {
    var accessToken: String
    var expiresIn: Double
    var refreshToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
    }
}

/// ASWebAuthenticationSession 콜백과 start() 실패가 겹쳐도 continuation을 한 번만 재개한다.
private final class GoogleDriveContinuationBox {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?

    init(_ continuation: CheckedContinuation<URL, Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<URL, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}

/// CryptoKit을 쓰지 않기 위한 순수 Swift SHA-256(PKCE S256 challenge 전용).
private enum GoogleDriveSHA256 {
    private static let roundConstants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
        0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
        0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
        0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
        0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    static func hash(_ data: Data) -> Data {
        var state: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ]

        var message = [UInt8](data)
        let bitLength = UInt64(message.count) &* 8
        message.append(0x80)
        while message.count % 64 != 56 {
            message.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }

        func rotateRight(_ value: UInt32, by amount: UInt32) -> UInt32 {
            (value >> amount) | (value << (32 - amount))
        }

        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            var words = [UInt32](repeating: 0, count: 64)
            for index in 0..<16 {
                let offset = chunkStart + index * 4
                words[index] = (UInt32(message[offset]) << 24)
                    | (UInt32(message[offset + 1]) << 16)
                    | (UInt32(message[offset + 2]) << 8)
                    | UInt32(message[offset + 3])
            }
            for index in 16..<64 {
                let s0 = rotateRight(words[index - 15], by: 7)
                    ^ rotateRight(words[index - 15], by: 18)
                    ^ (words[index - 15] >> 3)
                let s1 = rotateRight(words[index - 2], by: 17)
                    ^ rotateRight(words[index - 2], by: 19)
                    ^ (words[index - 2] >> 10)
                words[index] = words[index - 16] &+ s0 &+ words[index - 7] &+ s1
            }

            var a = state[0]
            var b = state[1]
            var c = state[2]
            var d = state[3]
            var e = state[4]
            var f = state[5]
            var g = state[6]
            var h = state[7]

            for index in 0..<64 {
                let sum1 = rotateRight(e, by: 6) ^ rotateRight(e, by: 11) ^ rotateRight(e, by: 25)
                let choose = (e & f) ^ (~e & g)
                let temp1 = h &+ sum1 &+ choose &+ roundConstants[index] &+ words[index]
                let sum0 = rotateRight(a, by: 2) ^ rotateRight(a, by: 13) ^ rotateRight(a, by: 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = sum0 &+ majority

                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            state[0] = state[0] &+ a
            state[1] = state[1] &+ b
            state[2] = state[2] &+ c
            state[3] = state[3] &+ d
            state[4] = state[4] &+ e
            state[5] = state[5] &+ f
            state[6] = state[6] &+ g
            state[7] = state[7] &+ h
        }

        var digest = Data()
        for value in state {
            digest.append(UInt8((value >> 24) & 0xff))
            digest.append(UInt8((value >> 16) & 0xff))
            digest.append(UInt8((value >> 8) & 0xff))
            digest.append(UInt8(value & 0xff))
        }
        return digest
    }
}
