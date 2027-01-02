import CoreLocation
import Foundation

/// 차량 위치가 없을 때 쓸 폰 GPS. 백그라운드 위치 모드와 함께 쓴다.
/// 0.7.144: 주행·기록 중에만 최고 정확도(BestForNavigation, 필터 없음, 자동 일시정지 끔)를 쓰고,
/// 앱을 보기만 하는 대기 상태에서는 10m 정확도·10m 필터로 낮춰 배터리 소모를 줄인다.
final class LocationManager: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var lastLocation: CLLocation?
    var onLocation: ((CLLocation) -> Void)?
    /// 지금 위치 업데이트를 돌리고 있는지.
    private(set) var isUpdating = false
    /// 마지막으로 적용한 프로필(활성 여부·정밀 여부). 같은 설정이면 다시 건드리지 않는다.
    private var configuredActive = false
    private var configuredHigh: Bool?
    /// 마지막으로 적용한 자동 일시정지 허용 값(0.7.147).
    private var configuredPause: Bool?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
    }

    var routeLocationPermissionDenied: Bool {
        manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted
    }

    var routeLocationReducedAccuracy: Bool {
        manager.accuracyAuthorization == .reducedAccuracy
    }

    func requestPermission() {
        // 0.8.10: 위치 권한은 '앱을 사용하는 동안'만 요청한다.
        // 주행·기록·안내가 켜진 뒤에는 백그라운드 위치 모드(allowsBackgroundLocationUpdates)로
        // 화면이 꺼지거나 다른 앱을 써도 위치를 계속 받는다.
        manager.requestWhenInUseAuthorization()
    }

    /// 위치 업데이트를 켜거나 끄고, 필요 정밀도에 맞춰 CLLocationManager 설정을 바꾼다.
    /// - active == false: 위치 업데이트를 완전히 멈춘다(백그라운드 주차 대기 등).
    /// - highAccuracy == true: 주행·기록·경로 안내용. 예전과 같은 최고 정확도·필터 없음·자동 일시정지 끔.
    /// - highAccuracy == false: 화면의 거리 표시·검색용. 10m 정확도·10m 필터·정지 시 자동 일시정지 허용.
    /// - allowAutoPause: 저정밀(대기) 모드에서 정지 시 자동 일시정지를 허용할지.
    ///   앱이 앞에 있을 때만 허용하고, 백그라운드 유지 중에는 false로 둬서 iOS가 앱을 잠들게 두지 않는다(0.7.147).
    func configure(active: Bool, highAccuracy: Bool, allowAutoPause: Bool = false) {
        if !active {
            if configuredActive || isUpdating {
                manager.stopUpdatingLocation()
            }
            isUpdating = false
            configuredActive = false
            configuredHigh = nil
            configuredPause = nil
            return
        }
        let pauseAutomatically = !highAccuracy && allowAutoPause
        if configuredActive, configuredHigh == highAccuracy, configuredPause == pauseAutomatically,
           isUpdating { return }
        let desired: CLLocationAccuracy = highAccuracy ? kCLLocationAccuracyBestForNavigation
                                                       : kCLLocationAccuracyNearestTenMeters
        let filter: CLLocationDistance = highAccuracy ? kCLDistanceFilterNone : 10
        let activity: CLActivityType = highAccuracy ? .automotiveNavigation : .other
        if manager.desiredAccuracy != desired { manager.desiredAccuracy = desired }
        if manager.distanceFilter != filter { manager.distanceFilter = filter }
        if manager.activityType != activity { manager.activityType = activity }
        if manager.pausesLocationUpdatesAutomatically != pauseAutomatically {
            manager.pausesLocationUpdatesAutomatically = pauseAutomatically
        }
        // 정밀 모드로 올라올 때 이전에 일시정지(pause)됐을 수 있으니 start로 다시 깨운다.
        manager.startUpdatingLocation()
        isUpdating = true
        configuredActive = true
        configuredHigh = highAccuracy
        configuredPause = pauseAutomatically
    }

    /// 승인 상태가 바뀌어도 백그라운드 위치 수신 설정이 풀리지 않게 다시 보장한다(0.7.147).
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedAlways || status == .authorizedWhenInUse {
            if !manager.allowsBackgroundLocationUpdates {
                manager.allowsBackgroundLocationUpdates = true
            }
            if configuredActive { manager.startUpdatingLocation() }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 오래됐거나 정확도가 나쁜 좌표가 현위치를 튀게 하지 않게 거른다.
        // (desiredAccuracy는 이미 내비용 최고 정확도, 거리 필터 없음)
        let now = Date()
        let previous = lastLocation
        let usable = locations.filter { location in
            location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= 100
                && BLELocationFix.usable(age: now.timeIntervalSince(location.timestamp), accuracy: location.horizontalAccuracy, maxAge: 10)
                && (previous.map { location.timestamp > $0.timestamp } ?? true)
        }
        guard let location = usable.last else { return }
        lastLocation = location
        onLocation?(location)
    }
}
