import SwiftUI
import UIKit

#if canImport(KNSDK)
import KNSDK
#endif

// MARK: - 내비 모드 (0.7.114: 카카오내비 풀 UI — KNNaviView)
//
// 계기판 화면 ↔ 내비 모드는 하단 탭바의 3번째 탭(내비 ↔ 계기판)으로 오간다.
// - 상단: 드라이브로그 얇은 상태바(연결 상태 점·문구 + 배터리%·주행가능km, 기록 중지).
//   0.7.145: 상태바의 작은 돋보기 버튼과 파란 `계기판` 전환 버튼은 뺐다(계기판은 하단 탭바와 중복).
// - 좌하단: 지도 위 원형 돋보기 검색 버튼(0.7.145). 우하단 카카오내비 버튼(신호등·충전기)의
//   맞은편, 하단 안내 바 바로 위에 같은 높이로 둔다.
// - 나머지 전체: 카카오내비 SDK(KNSDK-UI)의 KNNaviView. TBT·단속/속도 표지·정션뷰·차선 안내·
//   3D 주행 지도·하단 현재 속도/도착시간/안내 종료 버튼을 SDK가 그대로 그린다.
// - KNNaviView는 KNGuidance의 델리게이트 콜백을 그대로 받아 화면을 갱신하므로,
//   KakaoSafetyService가 콜백을 받을 때마다 attachedNaviView(이 화면)에도 그대로 전달한다.

#if canImport(KNSDK)

// MARK: - KNNaviView 래퍼 (UIViewRepresentable)

/// KNNaviView를 담는 UIViewRepresentable.
/// KNSDK 초기화·안내 시작이 끝나면 컨테이너 안에 KNNaviView를 붙이고,
/// 안내 종료(X·도착)는 guideStateDelegate로 받아 앱의 목적지 안내도 함께 끝낸다.
struct KNNaviViewRepresentable: UIViewRepresentable {
    /// 지금 안내 중인 KNTrip. 바뀌면(새 목적지) 내비 뷰를 새 여정으로 다시 만든다.
    var trip: KNTrip?
    /// 지금 시각·테마 설정으로 계산한 야간 여부(0.7.144).
    var darkMode: Bool
    /// KNNaviView 안의 안내 종료(X·길안내 종료·도착 결과 창 닫기) 시 앱 안내도 함께 끝낸다.
    var onEndGuidance: () -> Void
    /// 지도 롱터치(KATEC→WGS84)로 고른 위치를 받는다(위도, 경도). 0.7.118
    var onMapLongPress: ((Double, Double) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(red: 0.035, green: 0.039, blue: 0.051, alpha: 1)
        context.coordinator.attachIfNeeded(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attachIfNeeded(to: container)
        context.coordinator.sync()
    }

    static func dismantleUIView(_ container: UIView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, KNNaviView_GuideStateDelegate, KNNaviView_MapEventDelegate {
        var parent: KNNaviViewRepresentable
        private weak var container: UIView?
        private weak var naviView: KNNaviView?
        private var attachedTripId: ObjectIdentifier?
        private var appliedVolume: Float = -1
        private var appliedDarkMode: Bool?
        private var themeTransitionWork: DispatchWorkItem?
        private var retryCount = 0
        private var retryScheduled = false

        init(_ parent: KNNaviViewRepresentable) {
            self.parent = parent
            super.init()
        }

        // MARK: KNNaviView_GuideStateDelegate

        /// KNNaviView에서 길안내 종료(X·길안내 종료 메뉴·도착 결과 창 닫기)가 호출되면
        /// 앱의 목적지 안내도 함께 끝내고 계기판 화면으로 돌아간다.
        nonisolated func naviViewGuideEnded(_ aNaviView: KNNaviView) {
            Task { @MainActor in self.parent.onEndGuidance() }
        }

        nonisolated func naviViewGuideState(_ aGuideState: KNGuideState) {}

        // MARK: KNNaviView_MapEventDelegate

        /// 지도 롱터치: 누른 위치(KATEC)를 WGS84로 바꿔 목적지 선택 팝업으로 넘긴다(0.7.118).
        nonisolated func longPressed(withPos aPos: FloatPoint) {
            let x = Int32(aPos.x.rounded())
            let y = Int32(aPos.y.rounded())
            Task { @MainActor in
                guard let sdk = KNSDK.sharedInstance() else { return }
                let wgs = KNConvertKATECToWGS84(sdk, x, y)
                self.parent.onMapLongPress?(wgs.y, wgs.x)
            }
        }

        // MARK: 붙이기 / 떼기

        /// KNSDK 초기화와 안내 시작이 끝났으면 KNNaviView를 만들어 붙인다. 아직이면 잠깐 뒤 다시 시도한다.
        func attachIfNeeded(to container: UIView) {
            self.container = container
            guard naviView == nil else { return }
            let service = KakaoSafetyService.shared
            if !service.isGuiding {
                // 앱이 아직 카카오 SDK를 초기화하지 않았으면 저장된 네이티브 앱 키로 초기화를 시작한다.
                if !service.isRunning,
                   let data = KeychainStore.load(account: "kakao-native-key"),
                   let key = String(data: data, encoding: .utf8), !key.isEmpty {
                    service.startIfNeeded(nativeKey: key)
                }
                scheduleRetry(for: container)
                return
            }
            guard let guidance = KNSDK.sharedInstance()?.sharedGuidance() else {
                scheduleRetry(for: container)
                return
            }
            let trip = service.currentTrip
            let view = KNNaviView(guidance: guidance, trip: trip,
                                  routeOption: .recommand, avoidOption: 0)
            // 주유소 버튼 대신 전기차 충전기 버튼이 뜨도록 유종을 전기로 설정한다(0.7.115).
            // sync()에서 여정 변경으로 다시 붙일 때도 이 함수를 거치므로 함께 적용된다.
            view.fuelType(.electric)
            let dark = NaviTheme.isDark(modeRaw: DriveSettings.naviThemeMode)
            view.useDarkMode(dark)
            appliedDarkMode = dark
            scheduleThemeTransition()
            let volume = Float(DriveSettings.voiceVolume)
            view.sndVolume(volume)
            appliedVolume = volume
            view.frame = container.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.guideStateDelegate = self
            view.mapEventDelegate = self
            container.addSubview(view)
            naviView = view
            attachedTripId = trip.map { ObjectIdentifier($0) }
            // 내비 모드는 안내가 이미 시작된 뒤에 열리므로, 지금까지의 안내 상태를 내비 뷰에 바로 채운다.
            service.attachNaviView(view)
        }

        /// 새 목적지로 여정(KNTrip)이 바뀌면 새 여정으로 내비 뷰를 다시 만들고, 볼륨·주야간 변경도 반영한다.
        func sync() {
            guard let container, let naviView else { return }
            let volume = Float(DriveSettings.voiceVolume)
            if volume != appliedVolume {
                appliedVolume = volume
                naviView.sndVolume(volume)
            }
            // 주야간 자동 전환(0.7.144): 설정(자동/주간/야간)이나 시각이 바뀌었을 때만 useDarkMode를 호출한다.
            let dark = NaviTheme.isDark(modeRaw: DriveSettings.naviThemeMode)
            if appliedDarkMode != dark {
                appliedDarkMode = dark
                naviView.useDarkMode(dark)
                scheduleThemeTransition()
            }
            let tripId = parent.trip.map { ObjectIdentifier($0) }
            if tripId != attachedTripId {
                detach()
                attachIfNeeded(to: container)
            }
        }

        /// 자동 모드에서 다음 일출·일몰 시각에 한 번만 깨어 주야간을 바꾸도록 예약한다.
        /// 주기 타이머를 두지 않아 배터리 소모가 없다.
        private func scheduleThemeTransition() {
            themeTransitionWork?.cancel()
            themeTransitionWork = nil
            guard let next = NaviTheme.nextChange(after: Date()) else { return }
            let delay = max(1, next.timeIntervalSinceNow + 1)
            let work = DispatchWorkItem { [weak self] in
                guard let self, let view = self.naviView else { return }
                let dark = NaviTheme.isDark(modeRaw: DriveSettings.naviThemeMode)
                if self.appliedDarkMode != dark {
                    self.appliedDarkMode = dark
                    view.useDarkMode(dark)
                }
                self.scheduleThemeTransition()
            }
            themeTransitionWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        func detach() {
            themeTransitionWork?.cancel()
            themeTransitionWork = nil
            appliedDarkMode = nil
            if let view = naviView {
                KakaoSafetyService.shared.detachNaviView(view)
                view.guideStateDelegate = nil
                view.mapEventDelegate = nil
                view.removeFromSuperview()
            }
            naviView = nil
            attachedTripId = nil
        }

        private func scheduleRetry(for container: UIView) {
            guard !retryScheduled, retryCount < 120 else { return }
            retryScheduled = true
            retryCount += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak container] in
                guard let self else { return }
                self.retryScheduled = false
                guard let container, container.window != nil else { return }
                self.attachIfNeeded(to: container)
            }
        }
    }
}

#endif

// MARK: - 내비 모드 화면

struct NaviModeView: View {
    /// 상단 상태바: 연결 상태 점 색과 `연결됨 · 기록 중` 문구.
    var statusDotColor: Color
    var statusText: String
    var batteryPercent: Int?
    var rangeKm: Double?
    var isLogging: Bool
    var recordingDisabled: Bool
    var onToggleRecording: () -> Void
    var onEndGuidance: () -> Void

    /// 내비 뷰가 쓰는 현재 여정(KNTrip)이 바뀌면 다시 그리도록 관찰한다.
    @ObservedObject private var kakaoSafety = KakaoSafetyService.shared
    /// 내비 모드 목적지 검색 시트·지도 롱터치에서 장소를 고를 때 쓴다(0.7.118).
    @EnvironmentObject var model: AppModel
    /// 내비 주야간 테마 설정(자동/주간/야간, 0.7.144).
    @AppStorage(DriveSettingsKey.naviThemeMode) private var naviThemeModeRaw = NaviThemeMode.auto.rawValue
    @State private var showDestinationSheet = false

    private var naviDarkMode: Bool {
        NaviTheme.isDark(modeRaw: naviThemeModeRaw)
    }

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            if let state = model.naviPickedVehicleState {
                HStack(spacing: 6) {
                    if state == .sending { ProgressView().scaleEffect(0.7) }
                    Text(state.message)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(state.isWarning ? DriveTheme.orange : DriveTheme.textPrimary)
                        .lineLimit(1)
                    if state != .sending {
                        Button {
                            model.dismissNaviPickedVehicleState()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(DriveTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("차량 전송 상태 닫기")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            if model.activeAutoRoutingPin {
                Text("카카오 별도 경유지 안내 · 선택 경로/차량 경로와 다를 수 있음")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DriveTheme.orange)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
            }
            naviViewArea
                // 0.7.145: 내비 목적지 검색 버튼을 상단 상태바에서 지도 좌하단으로 옮겼다.
                .overlay(alignment: .bottomLeading) {
                    naviSearchButton
                }
        }
        .background(DriveTheme.background)
        // 내비 모드 안에서 목적지 검색·즐겨찾기 시트(0.7.118).
        .sheet(isPresented: $showDestinationSheet) {
            NaviDestinationSearchSheet()
                .environmentObject(model)
        }
    }

    // MARK: 상단 드라이브로그 상태바

    private var statusBar: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 6, height: 6)
            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DriveTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .layoutPriority(1)
            if let batteryText {
                Text("· \(batteryText)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 8)
            // 0.7.145: 작은 돋보기 검색 버튼과 파란 `계기판` 전환 버튼은 뺐다.
            // - 검색은 지도 좌하단 원형 버튼(naviSearchButton)으로 옮겼다.
            // - 계기판 전환은 하단 탭바의 `계기판` 탭과 겹쳐서 뺐다.
            // 기록 시작/중지 버튼.
            Button(action: onToggleRecording) {
                HStack(spacing: 4) {
                    Image(systemName: isLogging ? "stop.fill" : "record.circle")
                        .font(.system(size: 10, weight: .bold))
                    Text(isLogging ? "기록 중지" : "기록 시작")
                        .font(.system(size: 11, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(isLogging ? DriveTheme.red : DriveTheme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(DriveTheme.cardRaised)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(recordingDisabled)
            .opacity(recordingDisabled ? 0.45 : 1)
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }

    /// "44% · 312km" (주행가능거리가 있을 때만 뒤에 붙인다).
    private var batteryText: String? {
        guard let batteryPercent else { return nil }
        guard let rangeKm else { return "\(batteryPercent)%" }
        return "\(batteryPercent)% · \(String(format: "%.0fkm", rangeKm))"
    }

    // MARK: 좌하단 목적지 검색 버튼 (0.7.145)

    /// 카카오내비 우하단 버튼(신호등·충전기, 약 43pt 정사각)과 높이·여백을 맞춘 원형 돋보기 버튼.
    /// `KNNaviView` 하단 안내 바(약 85pt) 바로 위에 띄워 안전운행·경로 안내 중에도 바에 가리지 않는다.
    private static let searchButtonSize: CGFloat = 48
    private static let searchButtonLeading: CGFloat = 12
    /// KNNaviView 하단 안내 바 높이(실기기 캡처 기준 약 85pt).
    private static let naviBottomBarHeight: CGFloat = 85
    /// 우하단 카카오내비 버튼이 하단 바 위로 띄운 여백(약 14pt)과 같은 값.
    private static let naviButtonBottomGap: CGFloat = 14

    private var naviSearchButton: some View {
        Button {
            showDestinationSheet = true
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: Self.searchButtonSize, height: Self.searchButtonSize)
                .background(
                    // 어두운 반투명 원 — 주간 지도에서도 야간 지도에서도 또렷하게 보인다.
                    Circle()
                        .fill(DriveTheme.cardRaised.opacity(0.94))
                )
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.16), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.35), radius: 8, x: 0, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("목적지 검색")
        .padding(.leading, Self.searchButtonLeading)
        .padding(.bottom, Self.naviBottomBarHeight + Self.naviButtonBottomGap)
    }

    // MARK: KNNaviView (나머지 전체 화면)

    @ViewBuilder
    private var naviViewArea: some View {
        #if canImport(KNSDK)
        // 0.7.144: 하단 탭바를 숨기지 않고 그대로 두므로, KNNaviView는 탭바 위 영역에
        // 맞춰진다(예전처럼 ignoresSafeArea(edges: .bottom)로 탭바 밑까지 덮지 않는다).
        KNNaviViewRepresentable(trip: kakaoSafety.currentTrip, darkMode: naviDarkMode,
                                onEndGuidance: onEndGuidance,
                                onMapLongPress: { latitude, longitude in
                                    handleMapLongPress(latitude: latitude, longitude: longitude)
                                })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        // KNSDK를 못 불러오는 빌드용 안내 스텁.
        VStack(spacing: 10) {
            Image(systemName: "map")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(DriveTheme.textSecondary)
            Text("이 빌드에서는 카카오내비 화면(KNNaviView)을 사용할 수 없어요")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DriveTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
    }

    /// 지도 롱터치한 좌표를 주소로 바꿔 목적지 선택 팝업을 띄운다(0.7.118).
    private func handleMapLongPress(latitude: Double, longitude: Double) {
        Task {
            var place = DestinationPlace(name: "지도에서 고른 위치", roadAddress: "", lotAddress: "",
                                         latitude: latitude, longitude: longitude)
            if let address = await model.reversePlaceAddress(latitude: latitude, longitude: longitude), !address.isEmpty {
                place.name = address
                place.roadAddress = address
            }
            kakaoSafety.presentNaviPlacePrompt(place: place, suggestedRole: .destination)
        }
    }
}

// MARK: - 하단 탭바 3번째 '내비' 탭 (0.7.144)

/// 하단 탭바의 3번째 탭(내비 → 내비 화면 상태에서는 계기판으로 바뀜) 컨텐츠.
/// 다른 탭에 있을 때는 KNNaviView를 만들지 않는다(내비 모드 활성 플래그·SDK 전달이
/// 내비 탭을 보고 있을 때만 켜지게). 내비 탭을 고르면 카카오내비 풀 화면(NaviModeView)을 보여 준다.
struct NaviTabView: View {
    @EnvironmentObject var model: AppModel
    /// 경로 안내 값(5Hz 갱신)을 그릴 필요는 없고 안내 종료 때만 읽으므로 관찰하지 않는다.
    private let routeGuide = RouteGuideService.shared
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("guidanceEndedGroupId") private var guidanceEndedGroupId = ""
    @AppStorage("guidanceHeldGroupId") private var guidanceHeldGroupId = ""
    @AppStorage("guidanceParkedAt") private var guidanceParkedAt = 0.0

    var body: some View {
        Group {
            if model.selectedTab == 2 {
                naviContent
            } else {
                DriveTheme.background.ignoresSafeArea()
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            // 내비 화면을 보는 동안에도 자동 잠금으로 화면이 어두워지지 않게 한다.
            ScreenAwakeController.shared.setForeground(scenePhase == .active)
            ScreenAwakeController.shared.setNaviVisible(true)
            model.startLocationForDestination()
        }
        .onDisappear {
            ScreenAwakeController.shared.setNaviVisible(false)
            model.refreshLocationUsage()
        }
        .onChange(of: scenePhase) { phase in
            ScreenAwakeController.shared.setForeground(phase == .active)
        }
    }

    private var naviContent: some View {
        let sample = model.lastSample
        let recordingDisabled = model.vin.isEmpty && !model.isLogging
        return NaviModeView(
            statusDotColor: model.statusLineDotColor,
            statusText: model.statusCoreText,
            batteryPercent: sample?.batteryPercent,
            rangeKm: sample?.rangeKm,
            isLogging: model.isLogging,
            recordingDisabled: recordingDisabled,
            onToggleRecording: { model.toggleLogging() },
            onEndGuidance: { endGuidance() })
    }

    /// 내비 화면의 '안내 종료'. 앱 경로 안내와 잠금화면 안내를 함께 끝내고 계기판(주행 탭)으로 돌아간다.
    private func endGuidance() {
        model.clearPersistedRouteState(reason: "안내 종료")
        if let destination = latestDestination() {
            guidanceEndedGroupId = destination.groupId.uuidString
            guidanceHeldGroupId = destination.groupId.uuidString
        }
        guidanceParkedAt = 0
        if routeGuide.guide != nil { routeGuide.clear() }
        #if canImport(ActivityKit)
        LiveActivityManager.shared.clearDestination(reason: "안내 종료")
        #endif
        model.selectedTab = 0
    }

    private func latestDestination() -> SendRecord? {
        guard let latest = model.sendRecordsDescending.first,
              Date().timeIntervalSince(latest.sentAt) < 12 * 3600 else { return nil }
        return model.sendRecords
            .filter { $0.groupId == latest.groupId }
            .max { lhs, rhs in
                lhs.stopIndex == rhs.stopIndex ? lhs.sentAt < rhs.sentAt : lhs.stopIndex < rhs.stopIndex
            }
    }
}

// MARK: - 내비 경로 반영 팝업 호스트 (탭 위 최상단, 0.7.144)

/// 내비 모드(KNNaviView) 안이나 계기판·경로 상세에서 목적지·경유지를 고를 때
/// "이 장소를 반영할까요?" 팝업을 어느 탭에서든 화면 전체 위에 띄운다.
/// 예전에는 DashboardView 안에 있어 내비 화면이 탭으로 빠진 뒤에는 내비 탭에서 뜨지 않았다.
struct NaviPromptOverlayHost: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var kakaoSafety = KakaoSafetyService.shared
    private let routeGuide = RouteGuideService.shared
    @AppStorage(DriveSettingsKey.dataGoKrKey) private var dataGoKrKey = ""
    @AppStorage(DriveSettingsKey.exDataKey) private var exDataKey = ""
    @AppStorage("guidanceGroupId") private var guidanceGroupId = ""
    @AppStorage("guidanceUpdatedAt") private var guidanceUpdatedAt = 0.0
    @AppStorage("guidanceHeldGroupId") private var guidanceHeldGroupId = ""
    @AppStorage("guidanceCarConfirmedGroupId") private var guidanceCarConfirmedGroupId = ""
    @AppStorage("guidanceEndedGroupId") private var guidanceEndedGroupId = ""
    @AppStorage("guidanceArrivedGroupId") private var guidanceArrivedGroupId = ""
    @AppStorage("guidanceParkedAt") private var guidanceParkedAt = 0.0
    @State private var activeRestError: String?

    var body: some View {
        Group {
            if let prompt = kakaoSafety.naviRoutePrompt {
                NaviPlacePromptOverlay(
                    prompt: prompt,
                    onConfirm: { role, purpose in
                        confirmNaviPrompt(prompt, role: role, purpose: purpose)
                    },
                    onCancel: {
                        if prompt.source == .sdkRouteChange {
                            // SDK가 바꾼 경로를 변경 전 앱 경로(또는 안전운행 모드)로 되돌린다(0.7.121).
                            kakaoSafety.cancelNaviRouteChange()
                        } else {
                            kakaoSafety.finishNaviPrompt()
                        }
                    })
                .id(prompt.id)
                .transition(.opacity)
                .alert("목적지 반영 실패", isPresented: Binding(
                    get: { activeRestError != nil },
                    set: { if !$0 { activeRestError = nil } })) {
                    Button("확인", role: .cancel) { activeRestError = nil }
                } message: {
                    Text(activeRestError ?? "")
                }
            }
        }
        .animation(.easeInOut(duration: 0.18), value: kakaoSafety.naviRoutePrompt?.id)
        .environment(\.colorScheme, .dark)
    }

    private var recentPhoneCourse: Double? {
        guard let location = model.lastPhoneLocation,
              Date().timeIntervalSince(location.timestamp) < 10,
              location.course >= 0 else { return nil }
        return location.course
    }

    /// 내비 모드 팝업에서 고른 경유지 여부·업무용/개인용을 앱 목적지·주행기록·KNTrip에 반영한다(0.7.118).
    private func confirmNaviPrompt(_ prompt: NaviPlacePrompt, role: NaviPlaceRole, purpose: TripPurpose) {
        // Active-route rest insertion must never use the generic picker: it
        // creates a new group and cancels the existing BLE route/logbook state.
        if let proposal = prompt.activeRestInsertion {
            if model.applyActiveRestStop(prompt.place, proposal: proposal) {
                kakaoSafety.finishNaviPrompt()
            } else {
                activeRestError = model.destinationStatus
            }
            return
        }
        // A second confirmed route must not clear an outstanding vehicle
        // transfer and then allow its late result to overwrite the new one.
        guard !model.isSendingDestination else {
            activeRestError = "차량 목적지 전송 중이에요. 응답이 끝난 뒤 다시 선택해 주세요."
            return
        }
        // 지금 최종 목적지가 없으면 경유지로 추가할 수 없으므로 새 목적지로 처리한다.
        let effectiveRole: NaviPlaceRole = (role == .waypoint && prompt.currentGoal == nil)
            ? .destination : role
        let result = model.applyNaviPickedPlace(prompt.place, role: effectiveRole,
                                                purpose: purpose, kind: prompt.kind)
        // 앱 목적지 상태(최종 목적지·경유지)를 KNSDK 여정(KNTrip)과 일치시킨다.
        let sessionKey = "\(result.groupId.uuidString)#\(result.vias.count)"
        kakaoSafety.syncNaviTrip(goal: result.goal, vias: result.vias,
                                 reason: effectiveRole == .waypoint ? "내비 모드 경유지" : "내비 모드 목적지",
                                 sessionKey: sessionKey)
        kakaoSafety.finishNaviPrompt()
        if NaviPickedVehicleTransferPolicy.requestsTransfer(manualPick: prompt.source == .manualSearch,
                    finalDestination: effectiveRole == .destination,
                    restInsertion: prompt.activeRestInsertion != nil) {
            model.sendNaviPickedDestinationToVehicle(result.goal, groupId: result.groupId)
        }
        // 새 전송 그룹이다: 이전 그룹의 도착·접힘·종료 래치를 새 그룹 기준으로 비운다.
        let groupId = result.groupId.uuidString
        if guidanceGroupId != groupId {
            guidanceHeldGroupId = ""
            guidanceCarConfirmedGroupId = ""
            guidanceEndedGroupId = ""
            guidanceArrivedGroupId = ""
            guidanceParkedAt = 0
        }
        guidanceGroupId = groupId
        guidanceUpdatedAt = Date().timeIntervalSince1970
        // 계기판 TBT·경로 상세·PiP도 다음 위치 표본을 기다리지 않고 바로 새 목적지로 갱신한다.
        if let location = model.lastPhoneLocation {
            routeGuide.update(lat: location.coordinate.latitude, lon: location.coordinate.longitude,
                              destinationName: result.goal.name,
                              destLat: result.goal.latitude, destLon: result.goal.longitude,
                              apiKey: model.kakaoKey, dataGoKrKey: dataGoKrKey, exDataKey: exDataKey,
                              course: recentPhoneCourse, sessionKey: sessionKey)
        } else if let sample = model.lastSample, let lat = sample.latitude, let lon = sample.longitude {
            routeGuide.update(lat: lat, lon: lon, destinationName: result.goal.name,
                              destLat: result.goal.latitude, destLon: result.goal.longitude,
                              apiKey: model.kakaoKey, dataGoKrKey: dataGoKrKey, exDataKey: exDataKey,
                              course: recentPhoneCourse, sessionKey: sessionKey)
        }
    }
}

// MARK: - 내비 모드 경유지 여부 · 업무용/개인용 팝업 (0.7.118)

/// 내비 모드(KNNaviView) 안에서 경로가 새로 잡혔거나(충전기 버튼·내비 메뉴) 목적지를 직접 고를 때
/// 경유지로 추가할지 새 목적지로 변경할지, 업무용/개인용인지 묻는 팝업.
struct NaviPlacePromptOverlay: View {
    let prompt: NaviPlacePrompt
    let onConfirm: (NaviPlaceRole, TripPurpose) -> Void
    /// 취소(닫기). 검색·지도 롱터치면 팝업만 닫고, SDK가 바꾼 경로면 변경 전 경로로 되돌린다(0.7.121).
    let onCancel: () -> Void

    @State private var role: NaviPlaceRole
    /// 기본은 개인용(꺼짐). 업무용일 때만 켠다(0.7.147).
    @State private var isBusiness = false

    init(prompt: NaviPlacePrompt,
         onConfirm: @escaping (NaviPlaceRole, TripPurpose) -> Void,
         onCancel: @escaping () -> Void) {
        self.prompt = prompt
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        let canWaypoint = prompt.currentGoal != nil
        _role = State(initialValue: (prompt.suggestedRole == .waypoint && canWaypoint) ? .waypoint : .destination)
    }

    private var canAddWaypoint: Bool { prompt.currentGoal != nil }

    private var roleOptions: [(value: NaviPlaceRole, label: String)] {
        if canAddWaypoint {
            return [(.waypoint, "경유지로 추가"), (.destination, "새 목적지로 변경")]
        }
        return [(.destination, "새 목적지로 설정")]
    }

    /// 경유지 선택지가 실제로 고를 수 있을 때(canAddWaypoint)만 안내 문구에 경유지를 넣는다(0.7.143).
    private var subtitleText: String {
        if let insertion = prompt.activeRestInsertion {
            if let previous = insertion.previousName {
                return "\(previous) 다음, \(insertion.nextName) 이전에 추가해요."
            }
            return "\(insertion.nextName)보다 먼저 들러요. 안전하게 정차(P)한 상태에서 확인해 주세요."
        }
        if canAddWaypoint {
            return prompt.source == .sdkRouteChange
                ? "경유지로 추가할지, 새 목적지로 변경할지 골라 주세요"
                : "경유지 여부를 골라 주세요"
        }
        return prompt.source == .manualSearch
            ? "앱 내비와 연결된 차량에 목적지를 설정해요"
            : "업무용이면 켜 주세요"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.66)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(prompt.source == .sdkRouteChange ? "내비 경로가 바뀌었어요" : "이 장소를 반영할까요?")
                            .font(.system(size: 17, weight: .heavy))
                            .foregroundStyle(DriveTheme.textPrimary)
                        Text(subtitleText)
                            .font(.system(size: 12))
                            .foregroundStyle(DriveTheme.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Button {
                        onCancel()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .padding(8)
                            .background(DriveTheme.cardRaised)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("닫기")
                }
                // 고른 장소
                VStack(alignment: .leading, spacing: 4) {
                    Text(prompt.place.name)
                        .font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .lineLimit(2)
                    if !prompt.place.subtitle.isEmpty {
                        Text(prompt.place.subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .lineLimit(2)
                    }
                    if let goal = prompt.currentGoal {
                        Text("현재 최종 목적지: \(goal.name)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DriveTheme.blue)
                            .lineLimit(1)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DriveTheme.cardRaised)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                // 경유지 여부 — 기존 목적지가 없으면 선택지가 1개뿐이라 세그먼트를 숨긴다(0.7.143).
                // 그대로 두면 아래 확인 버튼과 글자가 같아 "새 목적지로 설정"이 두 줄로 겹쳐 보였다.
                if prompt.activeRestInsertion == nil {
                    if canAddWaypoint {
                        DriveSegmented(options: roleOptions, tint: DriveTheme.blue, selection: $role)
                    }
                    // 업무용 토글 하나만 둔다. 기존 일반 검색 동작은 그대로 유지.
                    DriveToggleRow(title: "업무용",
                                   subtitle: isBusiness
                                       ? "차계부에 업체명 포함"
                                       : (role == .waypoint ? "끄면 개인 경유 · 거리만 포함"
                                                            : "끄면 개인용 · 차계부 제외"),
                                   isOn: $isBusiness)
                } else {
                    Text("휴게소는 개인 경유지로 추가하고 기존 차계부 설정은 유지해요.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                // 취소를 왼쪽에 나란히 둬 한 손으로 바로 누를 수 있게 한다(0.7.121).
                HStack(spacing: 10) {
                    DriveSecondaryButton(title: "취소") {
                        onCancel()
                    }
                    .frame(width: 96)
                    DrivePrimaryButton(title: role == .waypoint ? "경유지로 추가" :
                                       (prompt.source == .manualSearch ? "목적지 설정 및 차량 전송" : "새 목적지로 설정"),
                                       tint: DriveTheme.blue) {
                        onConfirm(role, isBusiness ? .business : .personal)
                    }
                }
            }
            .padding(18)
            .background(DriveTheme.card)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(DriveTheme.stroke, lineWidth: 1)
            )
            .padding(.horizontal, 18)
        }
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - 내비 모드 목적지 검색 시트 (0.7.118)

/// 내비 모드 좌하단 원형 검색 버튼(0.7.145)으로 여는 목적지 선택 시트.
/// 기존 목적지 탭의 검색·집/회사·최근 전송 장소를 그대로 쓸 수 있게 간추렸다.
/// 장소를 고르면 닫히면서 경유지 여부·업무용/개인용 팝업이 뜬다.
struct NaviDestinationSearchSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var kakaoSafety = KakaoSafetyService.shared
    @State private var keyword = ""
    @State private var results: [DestinationPlace] = []
    @State private var searching = false
    @State private var didSearch = false
    @FocusState private var searchFocused: Bool

    private var hasSearchKey: Bool { !model.kakaoKey.isEmpty }
    private var searchEnabled: Bool {
        !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && hasSearchKey && !searching
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text("내비 목적지")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(DriveTheme.textPrimary)
                    Spacer(minLength: 8)
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .padding(8)
                            .background(DriveTheme.cardRaised)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("닫기")
                }
                searchBar
                homeCompanyRow
                if didSearch { resultsSection }
                recentSection
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .background(DriveTheme.background.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { searchFocused = true }
        }
    }

    // MARK: 검색

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DriveTheme.textTertiary)
                TextField("장소·주소 검색", text: $keyword)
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
                        didSearch = false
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
    }

    private func runSearch() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, hasSearchKey, !searching else { return }
        searchFocused = false
        searching = true
        didSearch = true
        Task {
            let found = await model.searchPlaces(keyword: trimmed)
            results = found
            searching = false
        }
    }

    // MARK: 집·회사

    private var homeCompanyRow: some View {
        HStack(spacing: 10) {
            homeCompanyCard(title: "집", icon: .home, kind: .home, place: model.homePlace)
            homeCompanyCard(title: "회사", icon: .company, kind: .company, place: model.companyPlace)
        }
    }

    private func homeCompanyCard(title: String, icon: DestinationIcon,
                                 kind: StopKind, place: DestinationPlace?) -> some View {
        Button {
            guard let place else { return }
            pick(place, kind: kind)
        } label: {
            DestinationIconView(icon: icon, size: 44)
                .frame(maxWidth: .infinity)
                .frame(height: 66)
                .background(DriveTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(place == nil)
        .opacity(place == nil ? 0.45 : 1)
        .accessibilityLabel(title)
    }

    // MARK: 검색 결과

    @ViewBuilder
    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(searching ? "검색 중…" : (results.isEmpty ? "검색 결과가 없습니다" : "검색 결과 \(results.count)"))
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(DriveTheme.textSecondary)
            if !results.isEmpty {
                VStack(spacing: 0) {
                    ForEach(results) { place in
                        Button {
                            pick(place, kind: .place)
                        } label: {
                            resultRow(place)
                        }
                        .buttonStyle(.plain)
                        if place.id != results.last?.id {
                            Rectangle()
                                .fill(DriveTheme.stroke)
                                .frame(height: 1)
                                .padding(.leading, 54)
                        }
                    }
                }
                .background(DriveTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resultRow(_ place: DestinationPlace) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DriveTheme.cardRaised)
                Image(systemName: "mappin")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: 최근 전송

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.recentSendRecords.isEmpty {
                Text("최근 목적지")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(DriveTheme.textSecondary)
                VStack(spacing: 0) {
                    ForEach(model.recentSendRecords.prefix(5)) { record in
                        Button {
                            pick(record.place, kind: record.kind)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: record.isWaypoint ? "arrow.triangle.turn.up.right.diamond" : "mappin")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(DriveTheme.blue)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.placeName)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(DriveTheme.textPrimary)
                                        .lineLimit(1)
                                    Text(record.purpose.label + (record.address.isEmpty ? "" : " · \(record.address)"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(DriveTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if record.id != model.recentSendRecords.prefix(5).last?.id {
                            Rectangle()
                                .fill(DriveTheme.stroke)
                                .frame(height: 1)
                                .padding(.leading, 46)
                        }
                    }
                }
                .background(DriveTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    /// 장소를 골랐다: 시트를 닫고 경유지 여부·업무용/개인용 팝업을 띄운다.
    private func pick(_ place: DestinationPlace, kind: StopKind) {
        kakaoSafety.presentNaviPlacePrompt(place: place, suggestedRole: .destination, kind: kind)
        dismiss()
    }
}
