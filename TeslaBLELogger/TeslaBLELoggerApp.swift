import SwiftUI

@main
struct TeslaBLELoggerApp: App {
    init() {
        // 계기판 스타일(0.8.8): 예전에 골라 둔 "classic" 값을 기본 노출값으로 마이그레이션.
        DriveSettings.migrateLegacySpeedClusterStyle()
        // 정션뷰 비율별 설정(0.7.113): 0.7.112 공용 키 값을 비율별 키로 한 번 복사.
        DriveSettings.migrateJunctionAspectSettingsIfNeeded()
        // 차선 안내 가로 위치 기본값을 정중앙(0)으로(0.7.140): 예전 기본값 -24만 0으로 한 번 옮긴다.
        DriveSettings.migrateLaneOffsetCenterIfNeeded()
        // IMG_9695 구도(0.7.142): 차선·정션뷰 저장값을 한 번 새 기본값으로 맞춘다.
        DriveSettings.migrateIMG9695LayoutIfNeeded()
    }

    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                // 단축어·자동화에서 drivelog://start 를 열면 기록을 시작한다.
                .onOpenURL { url in
                    model.handleOpenURL(url)
                }
                // 앱을 열거나 포그라운드로 올라올 때, 설정이 켜져 있으면 알아서 연결·기록을 시작한다.
                // PiP는 주행 중(D·R 또는 기록 중)일 때만 준비·표시한다(PiPManager가 판단).
                .onChange(of: scenePhase) { phase in
                    // 0.7.144: 백그라운드 주차 대기 중에는 위치 업데이트를 멈추도록 위치 프로필을 조정한다.
                    model.handleScenePhase(isForeground: phase != .background)
                    if phase == .active {
                        model.autoStartLogging()
                        // 다이나믹 아일랜드·앱 아이콘으로 복귀하면 남아 있는 PiP를 닫고 다시 무장한다(0.7.131).
                        PiPManager.shared.appDidBecomeActive()
                    } else if phase == .inactive {
                        // 홈·다른 앱으로 나가는 순간 PiP를 띄운다(자동 시작 보조, 주행 중에만).
                        PiPManager.shared.appWillResignActive()
                    }
                }
        }
    }
}
