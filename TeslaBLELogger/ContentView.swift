import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            TabView(selection: $model.selectedTab) {
                NavigationStack { DashboardView() }
                    .tabItem { Label("주행", systemImage: "car.fill") }
                    .tag(0)
                DestinationView()
                    .tabItem { Label("목적지", systemImage: "location.north.fill") }
                    .tag(1)
                // 3번째 탭(0.7.144): 평소에는 '내비'(map.fill), 내비 화면에 들어가면
                // 탭이 '계기판'(speedometer)으로 바뀌고, 다시 누르면 주행(계기판) 탭으로 돌아간다.
                // 0.7.146: 재탭은 최상위 ZStack에서 탭바 3번째 칸 위에 얹는 SwiftUI 투명 버튼으로 받는다.
                NaviTabView()
                    .tabItem {
                        Label(model.selectedTab == 2 ? "계기판" : "내비",
                              systemImage: model.selectedTab == 2 ? "speedometer" : "map.fill")
                    }
                    .tag(2)
                LogbookView()
                    .tabItem { Label("주행기록", systemImage: "list.bullet") }
                    .tag(3)
                SettingsView()
                    .tabItem { Label("설정", systemImage: "key.fill") }
                    .tag(4)
            }
            .tint(DriveTheme.blue)
            .environment(\.colorScheme, .dark)

            // 0.7.146: 내비 화면(2번 탭)일 때만 하단 탭바의 3번째 칸('계기판') 위치에
            // 투명 버튼 하나를 얹어, 누르면 주행(0번 탭)으로 돌아간다.
            // UITabBar 서브뷰로 넣으면 탭바가 레이아웃할 때마다 UITabBarButton들 뒤로 밀려
            // 터치를 못 받으므로(0.7.145 실패) SwiftUI 레이어에서 탭바 위에 올린다.
            // 팝업(NaviPromptOverlayHost, zIndex 30)보다 아래(zIndex 20)에 둔다.
            if model.selectedTab == 2 {
                TabBarRetapButton {
                    model.selectedTab = 0
                }
                .zIndex(20)
            }

            // 내비 경로 변경·장소 선택 팝업은 어느 탭에서든 화면 전체 위에 뜬다(0.7.144).
            NaviPromptOverlayHost()
                .zIndex(30)
        }
    }
}

// MARK: - 하단 탭바 '계기판' 재탭 → 주행 화면 (0.7.146)

/// SwiftUI `TabView`는 이미 선택된 탭을 다시 누르면 selection Binding을 바꾸지 않는다.
/// 0.7.146부터는 내비 화면(2번 탭)일 때만, 하단 탭바의 3번째 칸(5개 탭 중 가운데 1/5 너비,
/// 탭바 높이 52pt, 홈 인디케이터 safe area 바로 위) 위에 투명 버튼 하나만 SwiftUI 레이어로 얹는다.
/// 좌우를 채우는 `Color.clear`는 `allowsHitTesting(false)`라서 다른 탭(0·1·3·4)과
/// 지도 영역의 터치는 그대로 아래 탭바·지도가 받는다. 히트 영역은 가운데 `Button` 하나뿐이다.
private struct TabBarRetapButton: View {
    let action: () -> Void

    /// 하단 탭바 높이(홈 인디케이터 safe area 위쪽).
    private let barHeight: CGFloat = 52

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                Color.clear
                    .allowsHitTesting(false)
                Button(action: action) {
                    Color.clear
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: geo.size.width / 5, height: geo.size.height)
                .accessibilityLabel("계기판")
                Color.clear
                    .allowsHitTesting(false)
            }
        }
        .frame(height: barHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

// MARK: - 설정 탭 (시안: 설정 상단·하단)
//
// 연결 상태와 안내 방식을 한 화면에서 정한다.
// - 구간 자동 기록 = 실제 기록 시작/중지와 연결
// - 과속 단속 경고 · 음성 안내 멘트 · 과속 경고 기준 = 저장되는 설정으로,
//   주행 화면/단속 안내가 이 값을 읽는다. 기본값은 기존 동작과 같다.
//   (단속 경고음은 과속 단속 경고에 통합: 켜져 있으면 빨간 경고·앱 경고음이 함께 동작)
// - 플로팅 팝업은 PiP(다른 앱 위 속도·단속 아이콘)를 쓴다.

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(DriveSettingsKey.cameraAlerts) private var cameraAlerts = true
    @AppStorage(DriveSettingsKey.voiceGuide) private var voiceGuide = true
    @AppStorage(DriveSettingsKey.voiceCamera) private var voiceCamera = true
    @AppStorage(DriveSettingsKey.voiceOverSpeed) private var voiceOverSpeed = true
    @AppStorage(DriveSettingsKey.voiceSchoolZone) private var voiceSchoolZone = true
    @AppStorage(DriveSettingsKey.voiceBusLane) private var voiceBusLane = true
    @AppStorage(DriveSettingsKey.voiceTurn) private var voiceTurn = true
    @AppStorage(DriveSettingsKey.voiceRoute) private var voiceRoute = true
    @AppStorage(DriveSettingsKey.voiceFacility) private var voiceFacility = false
    @AppStorage(DriveSettingsKey.voiceStartEnd) private var voiceStartEnd = true
    @AppStorage(DriveSettingsKey.voiceVolume) private var voiceVolume = 1.0
    @AppStorage(DriveSettingsKey.alertVolume) private var alertVolume = 1.0
    @AppStorage(DriveSettingsKey.overSpeedPercent) private var overSpeedPercent = 10
    @AppStorage(DriveSettingsKey.naviThemeMode) private var naviThemeMode = NaviThemeMode.auto.rawValue
    /// 기어·속도·단위 스타일(0.7.147): 1안·2안·3안.
    @AppStorage(DriveSettingsKey.speedClusterStyle) private var speedClusterStyleRaw = SpeedClusterStyle.defaultStyle.rawValue
    @AppStorage(DriveSettingsKey.highwayCameraAlertDistance)
    private var highwayCameraAlertDistance = CameraAlertDistance.highwayDefault
    @AppStorage(DriveSettingsKey.localCameraAlertDistance)
    private var localCameraAlertDistance = CameraAlertDistance.localDefault
    @AppStorage(DriveSettingsKey.googleDriveAutoBackup) private var googleDriveAutoBackup = true
    @AppStorage(DriveSettingsKey.dataGoKrKey) private var dataGoKrKey = ""
    @AppStorage(DriveSettingsKey.exDataKey) private var exDataKey = ""
    @AppStorage(DriveSettingsKey.autoConnectOnLaunch) private var autoConnectOnLaunch = true
    // 정션뷰 · 차선 안내 오버레이 설정(0.7.112, 0.7.113 정션뷰 비율별 설정)
    @AppStorage(DriveSettingsKey.junctionGuideEnabled) private var junctionGuideEnabled = true
    @AppStorage(DriveSettingsKey.laneGuideEnabled) private var laneGuideEnabled = true
    @ObservedObject private var pip = PiPManager.shared
    @ObservedObject private var logbookTemplate = LogbookTemplateStore.shared

    @State private var showGuideLayoutEditor = false

    @State private var logFile: IdentifiableURL?
    @AppStorage("bleExtendedProbe") private var bleExtendedProbe = false
    @AppStorage("bleTelemetryCompression") private var bleTelemetryCompression = true
    @State private var showPairing = false
    @State private var showApiKeys = false
    @State private var showVoiceGuideItems = false
    @State private var showPipHelp = false
    @State private var showPlaces = false
    @State private var showTemplatePicker = false

    private let overSpeedChoices = [0, 5, 10, 15, 20]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DriveScreenHeader(title: "설정", subtitle: "연결과 안내 방식을 정해요")
                    vehicleSection
                    speedClusterStyleSection
                    apiKeySection
                    navigationSection
                    guideOverlaySection
                    floatingSection
                    logbookSection
                    appSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { model.refreshLogText() }
            .sheet(item: $logFile) { file in ShareSheet(items: [file.url]) }
            .fileImporter(isPresented: $showTemplatePicker,
                          allowedContentTypes: [UTType(filenameExtension: "xlsx") ?? .data],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        Task { @MainActor in
                            logbookTemplate.register(from: url)
                        }
                    }
                case .failure:
                    break
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: 차량 연결

    private var vehicleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "차량 연결")
            DriveCard(spacing: 14) {
                DriveInfoRow(title: "블루투스 (\(model.vehicleName))",
                             subtitle: model.vin.isEmpty ? "VIN을 넣고 키를 등록하세요" : "키 등록 완료 · 자동 연결") {
                    Text(bluetoothState.text)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(bluetoothState.color)
                }
                DriveHairline()
                DriveToggleRow(title: "구간 자동 기록",
                               subtitle: "기어 D/R에서 시작, P에서 저장",
                               isOn: bindingForLogging)
                DriveHairline()
                DriveToggleRow(title: "앱 열면 자동 연결",
                               subtitle: "VIN이 등록돼 있으면 앱을 열 때 기록을 시작해요 (중지 버튼을 누른 직후엔 쉬어요)",
                               isOn: $autoConnectOnLaunch)
                if autoConnectOnLaunch {
                    Text("앱을 열거나 포그라운드로 올라오면 VIN으로 알아서 연결해요.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textTertiary)
                }
                Text("단축어 앱의 'URL 열기'에 drivelog://start를 넣으면 이 설정과 상관없이 앱을 열면서 바로 기록을 시작해요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
                DriveHairline()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showPairing.toggle() }
                } label: {
                    DriveDisclosureRow(title: "차량 등록 · 페어링",
                                       subtitle: "VIN, 차량 이름, 키 등록",
                                       isExpanded: showPairing)
                }
                .buttonStyle(.plain)
                if showPairing {
                    pairingFields
                }
            }
        }
    }

    private var pairingFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("VIN (17자리)", text: $model.vin)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .driveField()
            TextField("차량 이름 (CSV용)", text: $model.vehicleName)
                .autocorrectionDisabled()
                .driveField()
            TextField("배터리 용량 kWh (선택, 에너지 계산용)", text: $model.batteryCapacityText)
                .keyboardType(.decimalPad)
                .driveField()
            Toggle("소유자 권한으로 등록", isOn: $model.pairAsOwner)
                .tint(DriveTheme.green)
                .font(.system(size: 14))
                .foregroundStyle(DriveTheme.textSecondary)
            DrivePrimaryButton(title: "차량에 키 등록 요청",
                               tint: DriveTheme.blue,
                               enabled: !model.vin.isEmpty) {
                model.requestPairing()
            }
            Text("1. 차량 근처에서 위 버튼을 누르세요.\n2. 차량 화면에 키 추가 안내가 뜨면 카드키를 센터콘솔에 대고 승인하세요.\n3. 승인 후 설정에서 구간 자동 기록을 켜면 기록이 시작됩니다.")
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
            Text(model.statusText)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textTertiary)
            Button(role: .destructive) {
                model.resetKey()
            } label: {
                Text("저장된 키 삭제")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DriveTheme.red)
            }
            .buttonStyle(.plain)
            Text("키를 지우면 차량 설정에서도 이 키를 삭제해야 합니다.")
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textTertiary)
        }
        .padding(.top, 4)
    }

    // MARK: API · 외부 키 설정

    /// 카카오 REST·네이티브 앱 키와 공공데이터포털 인증키를 한 카드에 모아 평소에는 접어 둔다.
    /// 접힌 줄의 부제에 연동 상태를 요약해 두고, 펼치면 상태 배지와 입력칸을 보여 준다.
    private var apiKeySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "API · 외부 키 설정")
            DriveCard(spacing: 14) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showApiKeys.toggle() }
                } label: {
                    DriveDisclosureRow(title: "API · 외부 키 설정",
                                       subtitle: "카카오 \(kakaoState.text) · 공공데이터포털 \(dataGoKrState.text) · 도로공사 \(exDataState.text)",
                                       isExpanded: showApiKeys)
                }
                .buttonStyle(.plain)
                if showApiKeys {
                    DriveInfoRow(title: "카카오내비 연동",
                                 subtitle: model.kakaoNativeKey.isEmpty
                                    ? "네이티브 앱 키를 넣으면 경로·단속 안내가 켜져요"
                                    : "네이티브 앱 키 입력됨 · 경로/단속 수신") {
                        Text(kakaoState.text)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(kakaoState.color)
                    }
                    SecureField("Kakao REST API 키", text: $model.kakaoKey)
                        .autocorrectionDisabled()
                        .driveField()
                    Text("목적지 검색·경로 안내에 쓰는 키예요. 발급: 카카오디벨로퍼스 로그인 → 내 애플리케이션 → 애플리케이션 추가 → 앱 키에서 REST API 키 복사. 키는 이 폰에만 저장됩니다.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                    Link("카카오디벨로퍼스에서 키 발급하기", destination: URL(string: "https://developers.kakao.com/console/app")!)
                        .font(.system(size: 12, weight: .semibold))
                    SecureField("카카오 네이티브 앱 키 (단속 안내용)", text: $model.kakaoNativeKey)
                        .autocorrectionDisabled()
                        .driveField()
                    Text("위와 같은 앱의 네이티브 앱 키를 넣으세요. 발급: 내 애플리케이션 → 앱 설정 → 플랫폼 → iOS 플랫폼 등록에 번들 ID com.lispain.teslablelogger 입력 → 앱 키에서 네이티브 앱 키 복사. 등록해야 단속카메라·구간단속 안내가 켜져요.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                    DriveHairline()
                    Picker("경로 탐색 엔진", selection: $model.routeEngine) {
                        Text("카카오").tag(RouteEngine.kakao)
                        Text("네이버").tag(RouteEngine.naver)
                    }.pickerStyle(.segmented)
                    SecureField("네이버 Client ID", text: $model.naverClientID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().driveField()
                    SecureField("네이버 Client Secret", text: $model.naverClientSecret)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().driveField()
                    Text("네이버 경로·ETA · 실패 시 카카오 전환. 단속·실시간 안내는 기존 카카오 SDK 유지. 키는 Keychain에 저장됩니다.")
                        .font(.system(size: 12)).foregroundStyle(DriveTheme.textSecondary)
                    NaverAPITestPanel(credentials: model.naverCredentials)
                    Link("네이버 클라우드 Maps 인증 정보", destination: URL(string: "https://console.ncloud.com/")!)
                        .font(.system(size: 12, weight: .semibold))
                    Group {
                    DriveHairline()
                    DriveInfoRow(title: "공공데이터포털 인증키",
                                 subtitle: dataGoKrKey.trimmingCharacters(in: .whitespaces).isEmpty
                                    ? "키를 넣으면 휴게소별 NACS·DC콤보 사용 가능 기수를 보여줘요"
                                    : "등록됨 · 고속도로 휴게소 충전기 조회") {
                        Text(dataGoKrState.text)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(dataGoKrState.color)
                    }
                    SecureField("공공데이터포털 인증키 (data.go.kr)", text: $dataGoKrKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .driveField()
                    Text("발급: 공공데이터포털 회원가입 → 한국환경공단_전기자동차 충전소 정보(data.go.kr 15076352) 활용 신청 → 마이페이지에서 인증키 복사. 인코딩·디코딩 키 모두 쓸 수 있고, 키는 이 폰에만 저장됩니다.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                    Link("공공데이터포털에서 인증키 발급하기", destination: URL(string: "https://www.data.go.kr/data/15076352/openapi.do")!)
                        .font(.system(size: 12, weight: .semibold))
                    DriveHairline()
                    DriveInfoRow(title: "한국도로공사 인증키",
                                 subtitle: exDataKey.trimmingCharacters(in: .whitespaces).isEmpty
                                    ? "키를 넣으면 휴게소 코드·노선·방면을 확인해 정방향만 보여줘요"
                                    : "등록됨 · 휴게소 코드·노선·방면 확인") {
                        Text(exDataState.text)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(exDataState.color)
                    }
                    SecureField("한국도로공사 인증키 (data.ex.co.kr)", text: $exDataKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .driveField()
                    Text("발급: 고속도로 공공데이터 포털(data.ex.co.kr) 회원가입 → OpenAPI → 인증키발급 신청 → 이메일로 받은 키 입력. 공공데이터포털 키와 별개이고, 키가 없으면 방면을 확정할 수 없어 휴게소를 숨겨요. 키는 이 폰에만 저장됩니다.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                    Link("한국도로공사 포털에서 인증키 발급하기", destination: URL(string: "https://data.ex.co.kr")!)
                        .font(.system(size: 12, weight: .semibold))
                    }
                }
            }
        }
    }

    // MARK: 네비 · 단속 안내

    private var navigationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "네비 · 단속 안내")
            DriveCard(spacing: 14) {
                // 과속 단속 경고 마스터 스위치. 단속 시 화면 빨간 경고와 앱 자체 경고음도 함께 제어한다.
                DriveToggleRow(title: "과속 단속 경고",
                               subtitle: "고속도로 \(CameraAlertDistance.label(highwayCameraAlertDistance)) · 국도·시내 \(CameraAlertDistance.label(localCameraAlertDistance)) 전부터 안내",
                               isOn: $cameraAlerts)
                if cameraAlerts {
                    Text("단속 시 화면 빨간 경고와 앱 자체 경고음이 함께 동작해요.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textTertiary)
                    volumeSliderRow(title: "경고음 볼륨",
                                    subtitle: "단속·과속 경고음 크기",
                                    value: alertVolumeBinding)
                }
                DriveHairline()
                cameraDistanceRow(title: "고속도로 단속 안내 거리",
                                  subtitle: "제한속도 90km/h 이상 · 고속도로·자동차전용도로",
                                  choices: CameraAlertDistance.highwayChoices,
                                  selection: $highwayCameraAlertDistance)
                DriveHairline()
                cameraDistanceRow(title: "국도·시내 단속 안내 거리",
                                  subtitle: "일반도로 · 시내 구간",
                                  choices: CameraAlertDistance.localChoices,
                                  selection: $localCameraAlertDistance)
                DriveHairline()
                naviThemeRow
                DriveHairline()
                DriveToggleRow(title: "음성 안내 멘트",
                               subtitle: voiceGuide
                                ? "항목별로 켜고 끌 수 있어요"
                                : "꺼져 있으면 시작·종료 멘트를 뺀 카카오 음성 안내를 재생하지 않아요",
                               isOn: $voiceGuide)
                if voiceGuide {
                    volumeSliderRow(title: "안내 멘트 볼륨",
                                    subtitle: "내비 음성 안내 크기",
                                    value: voiceVolumeBinding)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showVoiceGuideItems.toggle() }
                    } label: {
                        DriveDisclosureRow(title: showVoiceGuideItems ? "상세 항목 접기" : "상세 항목 보기",
                                           subtitle: "단속 카메라 · 과속 경고 · 어린이보호구역 등 7개 항목",
                                           isExpanded: showVoiceGuideItems)
                    }
                    .buttonStyle(.plain)
                    if showVoiceGuideItems {
                        voiceGuideItems
                    }
                }
                // 시작·종료 멘트는 음성 안내 멘트 마스터와 무관하게 따로 켜고 끈다(기본 켜짐).
                DriveToggleRow(title: "안내 시작 · 종료 멘트",
                               subtitle: "안내를 시작할 때와 종료할 때 멘트를 내보내요",
                               isOn: $voiceStartEnd)
                DriveHairline()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("과속 경고 기준")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(DriveTheme.textPrimary)
                        Text("제한속도 대비 초과 비율")
                            .font(.system(size: 12))
                            .foregroundStyle(DriveTheme.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Menu {
                        ForEach(overSpeedChoices, id: \.self) { value in
                            Button("+\(value)%") { overSpeedPercent = value }
                        }
                    } label: {
                        Text("+\(overSpeedPercent)%")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(DriveTheme.blue)
                    }
                }
            }
        }
    }

    // MARK: 계기판 스타일 (0.7.147)

    /// 설정에 노출하는 현재 스타일: 저장값이 없거나 알 수 없는 값이면 기본 노출값(2안 rounded).
    private var selectedSpeedClusterStyle: SpeedClusterStyle {
        SpeedClusterStyle.displayed(rawValue: speedClusterStyleRaw)
    }

    /// 기어·속도·단위 스타일 3안 선택(1안 스포츠 이탤릭 · 2안 라운드 모던 · 3안 모노 디지털).
    /// 어떤 스타일을 골라도 속도계 영역의 크기·자리는 1pt도 달라지지 않는다.
    private var speedClusterStyleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "계기판 스타일")
            DriveCard(spacing: 14) {
                HStack(spacing: 8) {
                    ForEach(SpeedClusterStyle.selectable, id: \.rawValue) { style in
                        let selected = selectedSpeedClusterStyle == style
                        Button {
                            speedClusterStyleRaw = style.rawValue
                        } label: {
                            VStack(spacing: 3) {
                                Text(style.label)
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(selected ? Color.white : DriveTheme.textSecondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Text(style.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(selected ? DriveTheme.textSecondary : DriveTheme.textTertiary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(selected ? DriveTheme.blue.opacity(0.28) : DriveTheme.cardRaised)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(selected ? DriveTheme.blue : DriveTheme.stroke,
                                            lineWidth: selected ? 1.4 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(style.label) 스타일")
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                    }
                }
                // 실제 주행 계기판과 같은 공용 속도 블록을 선택한 스타일 그대로 축소해 보여 준다.
                DashboardSpeedCluster(highlightedGear: "D", speedText: "84", speedColor: Color.white)
                    .scaleEffect(0.62)
                    .frame(maxWidth: .infinity)
                    .frame(height: 112)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(DriveTheme.background.opacity(0.7))
                    )
                Text("기어 · 속도 · 단위의 글꼴과 강조 모양만 바뀌어요. 영역 크기와 자리는 모든 스타일이 똑같아요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
        }
    }

    /// 내비 화면(KNNaviView) 주야간 테마 선택 줄(0.7.144): 자동(일출·일몰) · 주간 · 야간.
    private var naviThemeRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("내비 화면 테마")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Text("자동은 서울 일출·일몰에 맞춰 주간/야간을 바꿔요")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Menu {
                ForEach(NaviThemeMode.allCases, id: \.rawValue) { mode in
                    Button {
                        naviThemeMode = mode.rawValue
                    } label: {
                        if naviThemeMode == mode.rawValue {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Text(mode.label)
                        }
                    }
                }
            } label: {
                Text(NaviThemeMode(rawValue: naviThemeMode)?.label ?? "자동")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 정션뷰 · 차선 안내

    /// 카카오 경로 안내의 정션뷰(교차로 확대도)와 차선 안내를 켜고 끈다.
    /// 위치·크기는 설정 슬라이더 없이 "계기판 보면서 직접 조절" 편집기에서
    /// 아이콘을 탭해 이름을 확인한 뒤 드래그·모서리 핸들로 맞춘다(0.7.129, 0.7.130).
    private var guideOverlaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "정션뷰 · 차선 안내")
            DriveCard(spacing: 14) {
                DriveToggleRow(title: "정션뷰 (교차로 확대)",
                               subtitle: "카카오 경로 안내의 교차로 이미지를 원본 비율 그대로 보여줘요",
                               isOn: $junctionGuideEnabled)
                DriveHairline()
                DriveToggleRow(title: "차선 안내",
                               subtitle: "좌→우 차로별 방향 화살표와 추천 차로를 보여줘요",
                               isOn: $laneGuideEnabled)
                DriveHairline()
                DrivePrimaryButton(title: "계기판 보면서 직접 조절") {
                    showGuideLayoutEditor = true
                }
                Text("계기판 위 아이콘·배지를 탭해 이름을 확인한 뒤, 끌어 옮기고 모서리 점을 끌어 크기를 조절해요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
        }
        .fullScreenCover(isPresented: $showGuideLayoutEditor) {
            GuideLayoutEditorView()
        }
    }

    /// 볼륨 슬라이더 한 줄(0~100%, 5% 간격). 오른쪽에 현재 퍼센트를 표시한다.
    private func volumeSliderRow(title: String, subtitle: String,
                                 value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                Spacer(minLength: 8)
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(DriveTheme.blue)
            }
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
                Slider(value: value, in: 0...1, step: 0.05)
                    .tint(DriveTheme.blue)
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var voiceVolumeBinding: Binding<Double> {
        Binding(get: { min(1, max(0, voiceVolume)) },
                set: { voiceVolume = min(1, max(0, $0)) })
    }

    private var alertVolumeBinding: Binding<Double> {
        Binding(get: { min(1, max(0, alertVolume)) },
                set: { alertVolume = min(1, max(0, $0)) })
    }

    /// 단속 안내 거리 선택 줄. 고속도로(800·1,000·1,200·1,500m) / 국도·시내(400·600·800·1,000m).
    private func cameraDistanceRow(title: String, subtitle: String, choices: [Int],
                                   selection: Binding<Int>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Menu {
                ForEach(choices, id: \.self) { value in
                    Button {
                        selection.wrappedValue = value
                    } label: {
                        if selection.wrappedValue == value {
                            Label(CameraAlertDistance.label(value), systemImage: "checkmark")
                        } else {
                            Text(CameraAlertDistance.label(value))
                        }
                    }
                }
            } label: {
                Text(CameraAlertDistance.label(selection.wrappedValue))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 카카오내비처럼 음성 안내를 항목별로 켜고 끈다. 마스터(음성 안내 멘트)가 켜져 있고
    /// '상세 항목 보기'를 펼쳤을 때만 보인다. 높이제한·중량제한 같은 시설·주의 안내는
    /// 기본이 꺼짐이라 주행 중에 뜨지 않는다.
    private var voiceGuideItems: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("안내 항목")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(DriveTheme.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
            voiceItemToggle("단속 카메라", "과속·신호·구간·후면 단속 안내", $voiceCamera)
            voiceItemToggle("과속 경고", "제한속도 초과 경고음·멘트", $voiceOverSpeed)
            voiceItemToggle("어린이보호구역", "어린이보호구역 진입 안내", $voiceSchoolZone)
            voiceItemToggle("버스전용차로", "버스전용차로 안내", $voiceBusLane)
            voiceItemToggle("방향 안내", "교차로·방향 전환 안내(가까울 때만)", $voiceTurn)
            voiceItemToggle("경로 안내", "경로 이탈·경로 변경 안내", $voiceRoute)
            voiceItemToggle("기타 주의 안내", "높이·중량제한·터널·휴게소 등", $voiceFacility)
        }
        .padding(.leading, 4)
    }

    /// 항목별 토글 한 줄. 마스터 스위치 아래에 붙는 작은 줄이라 글자를 조금 줄인다.
    private func voiceItemToggle(_ title: String, _ subtitle: String,
                                 _ isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(DriveTheme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(DriveTheme.green)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 플로팅 팝업

    private var floatingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "플로팅 팝업")
            DriveCard(spacing: 10) {
                DriveToggleRow(title: "다른 앱 위에 PiP 표시", isOn: pipBinding)
                Text("상태: \(pip.statusText)")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Button("지금 표시해 보기") {
                    pip.showNow()
                }
                .font(.system(size: 15, weight: .bold))
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showPipHelp.toggle() }
                } label: {
                    DriveDisclosureRow(title: showPipHelp ? "설명 접기" : "설명 보기",
                                       isExpanded: showPipHelp)
                }
                .buttonStyle(.plain)
                if showPipHelp {
                    Text("켜 둔 상태에서 설정된 경로로 주행 중(D·R) 홈·다른 앱으로 나가면 자동으로 떠요. 경로가 없거나 P단으로 주차하거나 기록을 멈추면 자동으로 내려가요. '지금 표시해 보기'는 주차 중에도 테스트할 수 있어요. 재생 중인 음악은 줄지 않고 그대로 나와요. PiP 창의 X로 닫을 수 있고, 앱을 강제 종료하면 사라져요. 안 뜨면 아이폰 설정 > 일반 > 화면 속 화면에서 자동 시작이 켜져 있는지 확인해 주세요.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textTertiary)
                }
            }
        }
    }

    private var pipBinding: Binding<Bool> {
        Binding(
            get: { pip.isEnabled },
            set: { pip.setEnabled($0) }
        )
    }

    // MARK: 주소 · 백업

    private var logbookSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "주소 · 백업")
            DriveCard(spacing: 14) {
                DriveInfoRow(title: "집 / 회사 주소",
                             subtitle: "차계부 거래처 칸 제외 · 주행기록 자동 매칭") {
                    Text(placesReady ? "저장됨" : "설정 필요")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(placesReady ? DriveTheme.textPrimary : DriveTheme.orange)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showPlaces.toggle() }
                } label: {
                    DriveDisclosureRow(title: "주소 설정",
                                       subtitle: "주소만 넣으면 좌표를 찾아 채워요",
                                       isExpanded: showPlaces)
                }
                .buttonStyle(.plain)
                if showPlaces {
                    PlaceFieldsView(title: "집", name: $model.homeName, address: $model.homeAddress,
                                    latitude: $model.homeLatitudeText, longitude: $model.homeLongitudeText)
                    Divider().overlay(DriveTheme.stroke)
                    PlaceFieldsView(title: "회사", name: $model.companyName, address: $model.companyAddress,
                                    latitude: $model.companyLatitudeText, longitude: $model.companyLongitudeText)
                }
                DriveHairline()
                DriveInfoRow(title: "차계부 양식",
                             subtitle: logbookTemplate.registeredFileName.map { "등록됨 · \($0)" }
                                ?? "자동(선택) · 미등록 시 드라이브의 직전 달 차계부 양식을 자동으로 이어 써요") {
                    Text(logbookTemplate.isRegistered ? "등록됨" : "자동(선택)")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(logbookTemplate.isRegistered
                                         ? DriveTheme.green : DriveTheme.textSecondary)
                }
                DrivePrimaryButton(title: logbookTemplate.isRegistered
                                   ? "차계부 양식 교체" : "차계부 양식 등록",
                                   tint: DriveTheme.blue) {
                    showTemplatePicker = true
                }
                if logbookTemplate.isRegistered {
                    DriveTextButton(title: "등록된 양식 삭제", tint: DriveTheme.red) {
                        logbookTemplate.remove()
                    }
                }
                if !logbookTemplate.statusText.isEmpty {
                    Text(logbookTemplate.statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                DriveHairline()
                DriveToggleRow(title: "구글 드라이브 백업",
                               subtitle: "앱 시작·주행 확정·분류 수정 시 드라이브로그/주행기록 CSV·차계부 엑셀 자동 업데이트 (연결은 주행기록 탭에서)",
                               isOn: $googleDriveAutoBackup)
            }
        }
    }

    // MARK: 앱 정보

    private var appSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "앱 정보")
            DriveCard(spacing: 12) {
                DriveInfoRow(title: "버전", subtitle: "드라이브로그") {
                    Text(appVersion)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                DriveHairline()
                DriveToggleRow(title: "BLE 압축 응답 (실험)",
                               subtitle: "주행 데이터 zlib 압축 요청 · 다음 조회부터 적용",
                               isOn: $bleTelemetryCompression)
                DriveHairline()
                DriveToggleRow(title: "BLE 추가 필드 탐색 (실험)",
                               subtitle: "P/D단 자동 관측 · 주행 우선 · 실패 시 60초/5분 재시도 대기",
                               isOn: $bleExtendedProbe)
                DriveHairline()
                let fsdPresentation = model.fsdPresentation
                if fsdPresentation.lastStatistics != nil || fsdPresentation.lastObservation != nil {
                    DisclosureGroup("FSD 차량 통계 (실험)") {
                        VStack(alignment: .leading, spacing: 6) {
                            switch fsdPresentation.display {
                            case .active:
                                Text("FSD 관측: 활성").foregroundStyle(DriveTheme.green)
                            case .inactive:
                                Text("FSD 관측: 비활성")
                            case .updating(let previousActive):
                                Text("FSD 관측: \(previousActive ? "활성" : "비활성") · 갱신 중")
                                    .foregroundStyle(DriveTheme.textSecondary)
                            case .connectionCheckRequired:
                                Text("FSD 상태: 연결 확인 필요").foregroundStyle(DriveTheme.orange)
                            case .none:
                                Text("FSD 현재 상태: 미확인").foregroundStyle(DriveTheme.orange)
                                if let last = fsdPresentation.lastObservation {
                                    Text("마지막 D단 관측: " + (last.active ? "활성" : "비활성")
                                         + " · " + last.date.formatted(date: .omitted, time: .standard))
                                }
                            }
                            if let statistics = fsdPresentation.lastStatistics {
                                Text((fsdPresentation.statisticsFresh ? "최근 통계: " : "마지막 수신 통계 (현재값 아님): ")
                                     + statistics.date.formatted(date: .omitted, time: .standard))
                                    .font(.caption)
                                    .foregroundStyle(fsdPresentation.statisticsFresh ? DriveTheme.textSecondary : DriveTheme.orange)
                                let fsd = statistics.value
                                if let km = fsd.assistedKm { Text("누적 FSD " + String(format: "%.1f km", km)) }
                                if let km = fsd.monthlyAssistedKm { Text("이번 달 FSD " + String(format: "%.1f km", km)) }
                                if let km = fsd.currentHandsFreeKm { Text("핸즈프리 " + String(format: "%.1f km", km)) }
                                if let km = fsd.longestHandsFreeKm { Text("최장 핸즈프리 " + String(format: "%.1f km", km)) }
                                if let days = fsd.streakDays { Text("연속 사용 " + String(days) + "일") }
                                if let days = fsd.recentUsageDays { Text("최근 7일 사용 " + String(days.filter { $0 }.count) + "일") }
                                ForEach(Array(fsd.monthlyMileage.sorted { $0.yearMonth > $1.yearMonth }.prefix(6).enumerated()), id: \.offset) { entry in
                                    Text(entry.element.yearMonth + " · " + String(format: "%.1f / %.1f km", entry.element.assistedKm, entry.element.totalKm))
                                }
                            }
                            Text("차량 보고값 · 미확인 필드는 표시하지 않음")
                                .font(.caption)
                        }
                        .font(.system(size: 13))
                        .foregroundStyle(DriveTheme.textSecondary)
                    }
                    DriveHairline()
                }
                if bleExtendedProbe {
                    let canMark = model.lastSample.map { $0.driveStateFresh && $0.gearFresh && $0.gear == .park && ($0.speedKmh ?? 999) <= 1 && abs(Date().timeIntervalSince($0.date)) < 3 } ?? false
                    Menu("정차 중 프로필 관측 라벨") {
                        ForEach(["신속", "스탠다드", "컴포트", "나무늘보"], id: \.self) { profile in
                            Button(profile) {
                                guard let sample = model.lastSample, sample.driveStateFresh, sample.gearFresh, sample.gear == .park,
                                      (sample.speedKmh ?? 999) <= 1, abs(Date().timeIntervalSince(sample.date)) < 3 else { return }
                                model.service.markProfileObservation(profile)
                            }
                        }
                    }.disabled(!canMark)
                    Text("D단에서도 자동으로 변화 시점을 기록합니다. 운행 후 진단 로그를 공유하세요. 수동 라벨은 P단에서만 가능하며 실제 프로필 판정값은 아닙니다.")
                        .font(.caption).foregroundStyle(DriveTheme.textSecondary)
                    DriveHairline()
                }
                DisclosureGroup("FSD 주행 분석") {
                    FSDTripAnalysisView(legs: model.legs)
                }
                DriveHairline()
                if let sample = model.lastSample, let source = sample.locationSource,
                   let accuracy = sample.locationAccuracyM, let date = sample.locationDate {
                    Text("GPS · " + source + " · ±" + String(format: "%.1f m", accuracy) + " · " +
                         String(format: "%.1f초 전", max(0, Date().timeIntervalSince(date))))
                        .font(.caption).foregroundStyle(DriveTheme.textSecondary)
                    DriveHairline()
                }
                DriveTextButton(title: "진단 로그 공유",
                                enabled: model.hasLogs) {
                    logFile = model.makeLogFile().map(IdentifiableURL.init)
                }
                DriveTextButton(title: "진단 로그 지우기",
                                tint: DriveTheme.red,
                                enabled: model.hasLogs) {
                    model.clearLog()
                }
            }
        }
    }

    // MARK: 바인딩 · 상태

    private var bindingForLogging: Binding<Bool> {
        Binding(
            get: { model.isLogging },
            set: { newValue in
                guard newValue != model.isLogging else { return }
                model.toggleLogging()
            }
        )
    }

    private var bluetoothState: (text: String, color: Color) {
        guard model.isLogging else {
            if model.vin.isEmpty { return ("미등록", DriveTheme.textTertiary) }
            return ("대기", DriveTheme.textSecondary)
        }
        // 실제 연결 상태 기준: 서비스가 연결됨이고 최근(12초 이내) BLE 샘플이 들어왔을 때만 초록 '연결됨'.
        // BLE가 끊겨 재연결 중이거나 샘플이 12초 이상 끊기면 주황 '연결 대기 중'.
        if model.service.status == .connected, model.isBLESampleFresh {
            return ("연결됨", DriveTheme.green)
        }
        return ("연결 대기 중", DriveTheme.orange)
    }

    private var kakaoState: (text: String, color: Color) {
        if model.kakaoNativeKey.trimmingCharacters(in: .whitespaces).isEmpty {
            return ("키 필요", DriveTheme.orange)
        }
        return ("연동됨", DriveTheme.green)
    }

    private var exDataState: (text: String, color: Color) {
        if exDataKey.trimmingCharacters(in: .whitespaces).isEmpty {
            return ("키 필요", DriveTheme.orange)
        }
        return ("연동됨", DriveTheme.green)
    }

    private var dataGoKrState: (text: String, color: Color) {
        if dataGoKrKey.trimmingCharacters(in: .whitespaces).isEmpty {
            return ("키 필요", DriveTheme.orange)
        }
        return ("연동됨", DriveTheme.green)
    }

    private var placesReady: Bool {
        model.homePlace != nil && model.companyPlace != nil
    }
}

// 번들 정보는 실행 중 바뀌지 않으므로 한 번만 읽어 둔다.
private let appVersion: String = {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
    return "\(version) (\(build))"
}()

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct IdentifiableURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

