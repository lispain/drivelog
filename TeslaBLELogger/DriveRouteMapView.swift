import SwiftUI
import CoreLocation
import UIKit
#if canImport(NMapsMap)
import NMapsMap
#endif

/// Presentation-only map switch; route selection, sending and Kakao safety guidance are unchanged.
struct DriveRouteMapView: View {
    var candidates: [RouteCandidateOverlay]
    var selectedID: String
    var destination: CLLocationCoordinate2D
    var nativeAppKey: String = ""
    var naverClientID: String = ""
    var unavailableHint: String? = nil

    @AppStorage("driveRouteMapStyle") private var style = "hybrid"
    @State private var naverFailed = false
    private var key: String { naverClientID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var useNaver: Bool {
        #if canImport(NMapsMap)
        return !key.isEmpty && style != "kakao" && !naverFailed
        #else
        return false
        #endif
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            #if canImport(NMapsMap)
            if useNaver {
                NaverRouteMap(candidates: candidates, selectedID: selectedID, destination: destination,
                              clientID: key, style: style) { naverFailed = true }
                    .id(key)
            } else {
                kakaoMap
            }
            #else
            kakaoMap
            #endif
            if !key.isEmpty {
                Menu {
                    Button("네이버 하이브리드") { style = "hybrid"; naverFailed = false }
                    Button("네이버 위성") { style = "satellite"; naverFailed = false }
                    Button("네이버 일반") { style = "basic"; naverFailed = false }
                    Button("카카오 지도") { style = "kakao"; naverFailed = false }
                } label: {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
                }
                .accessibilityLabel("지도 유형 변경")
                .padding(10)
            }
            if naverFailed {
                Text("네이버 지도 인증 실패 · 카카오 전환")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(.black.opacity(0.8), in: Capsule())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: key) { _ in naverFailed = false }
    }

    private var kakaoMap: some View {
        RouteCompareMapView(candidates: candidates, selectedID: selectedID, destination: destination,
                            nativeAppKey: nativeAppKey, unavailableHint: unavailableHint)
    }
}

#if canImport(NMapsMap)
private struct NaverRouteMap: UIViewRepresentable {
    var candidates: [RouteCandidateOverlay]
    var selectedID: String
    var destination: CLLocationCoordinate2D
    var clientID: String
    var style: String
    var onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MapContainer {
        let manager = NMFAuthManager.shared()
        context.coordinator.parent = self
        manager.delegate = context.coordinator
        context.coordinator.active = true
        if Coordinator.configuredID != clientID || manager.authState != .authorized {
            manager.client = NMFNcpKeyClient(ncpKeyId: clientID)
            Coordinator.configuredID = clientID
        }
        let view = MapContainer(frame: .zero)
        context.coordinator.update(view)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak coordinator = context.coordinator] in
            guard let coordinator, coordinator.active,
                  NMFAuthManager.shared().authState != .authorized else { return }
            coordinator.parent.onFailure()
        }
        return view
    }

    func updateUIView(_ view: MapContainer, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update(view)
    }

    static func dismantleUIView(_ view: MapContainer, coordinator: Coordinator) {
        coordinator.active = false
        coordinator.clear()
        if NMFAuthManager.shared().delegate === coordinator {
            NMFAuthManager.shared().delegate = nil
        }
    }

    final class MapContainer: UIView {
        let map = NMFMapView(frame: .zero)
        /// 전체 경로(세 후보+핀+목적지) 맞춤용 좌표. 한 번 쓰고 버리지 않는다:
        /// 팝업이 열리는 동안 지도 크기가 여러 번 바뀌므로, 최종 크기가 될 때까지
        /// 크기 변화마다 다시 맞춰 전체 경로가 가운데에 오게 한다.
        var fitPoints: [NMGLatLng] = []
        /// 사용자가 직접 지도를 움직였으면 강제로 되돌리지 않는다.
        var userMovedMap = false
        private var lastFitSize: CGSize = .zero
        override init(frame: CGRect) {
            super.init(frame: frame)
            map.frame = bounds
            map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(map)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
        override func layoutSubviews() {
            super.layoutSubviews()
            fitToRouteIfNeeded()
        }
        /// 후보 선택이 바뀌었을 때 전체 경로를 다시 가운데에 맞춘다(사용자가 움직인 뒤에는 제외).
        func refitToRoute() {
            guard !userMovedMap else { return }
            lastFitSize = .zero
            setNeedsLayout()
            layoutIfNeeded()
        }
        private func fitToRouteIfNeeded() {
            guard !fitPoints.isEmpty, !userMovedMap,
                  bounds.width > 100, bounds.height > 100,
                  abs(bounds.width - lastFitSize.width) > 1
                    || abs(bounds.height - lastFitSize.height) > 1 else { return }
            lastFitSize = bounds.size
            let fit = NMGLatLngBounds(latLngs: fitPoints)
            map.moveCamera(NMFCameraUpdate(fit: fit, padding: 44))
        }
    }

    @MainActor final class Coordinator: NSObject, NMFAuthManagerDelegate, NMFMapViewCameraDelegate {
        weak var container: MapContainer?
        private var cameraDelegateAdded = false
        static var configuredID = ""
        var parent: NaverRouteMap
        var active = false
        private var paths: [NMFPath] = []
        private var markers: [NMFMarker] = []
        private var geometrySignature: Int?
        private var selectedSignature: String?
        init(_ parent: NaverRouteMap) { self.parent = parent }

        nonisolated func authorized(_ state: NMFAuthState, error: (any Error)?) {
            guard error != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, self.active else { return }
                self.parent.onFailure()
            }
        }

        func clear() {
            paths.forEach { $0.mapView = nil }
            markers.forEach { $0.mapView = nil }
            paths.removeAll()
            markers.removeAll()
        }

        /// 개발자 호출이 아닌 카메라 이동(사용자 제스처 등)은 사용자가 지도를 움직인 것으로 본다.
        func mapView(_ mapView: NMFMapView, cameraIsChangingByReason reason: Int) {
            if reason != NMFMapChangedByDeveloper {
                container?.userMovedMap = true
            }
        }

        func update(_ view: MapContainer) {
            container = view
            if !cameraDelegateAdded {
                cameraDelegateAdded = true
                view.map.addCameraDelegate(delegate: self)
            }
            let map = view.map
            let type: NMFMapType = parent.style == "satellite" ? .satellite : (parent.style == "basic" ? .basic : .hybrid)
            if map.mapType != type { map.mapType = type }
            var hash = Hasher()
            hash.combine(parent.destination.latitude)
            hash.combine(parent.destination.longitude)
            for option in parent.candidates {
                hash.combine(option.id)
                hash.combine(option.points.count)
                for p in option.points + option.autoWaypoints {
                    hash.combine(p.latitude); hash.combine(p.longitude)
                }
            }
            let signature = hash.finalize()
            let geometryChanged = signature != geometrySignature
            guard geometryChanged || selectedSignature != parent.selectedID else { return }
            geometrySignature = signature
            selectedSignature = parent.selectedID
            clear()
            let selected = parent.candidates.first { $0.id == parent.selectedID } ?? parent.candidates.first
            let ordered = parent.candidates.filter { $0.id != selected?.id } + (selected.map { [$0] } ?? [])
            for option in ordered {
                let coordinates = option.points.filter { CLLocationCoordinate2DIsValid($0) }.map(Self.coordinate)
                guard coordinates.count >= 2, let path = NMFPath(points: coordinates) else { continue }
                let isSelected = option.id == selected?.id
                path.color = KakaoRecommendedRoutePlanner.fixedUIColor(for: option.id)
                path.width = isSelected ? 8 : 4
                // 위성 지도 위에서도 노랑·초록·보라 선이 묻히지 않게 어두운 외곽선을 두른다.
                path.outlineWidth = isSelected ? 2 : 1
                path.outlineColor = UIColor.black.withAlphaComponent(0.55)
                path.zIndex = isSelected ? 2 : 1
                path.mapView = map
                paths.append(path)
            }
            if let selected {
                if let origin = selected.points.first {
                    pin(origin, color: .systemBlue, symbol: "circle.fill", size: 22, on: map)
                }
                for point in selected.autoWaypoints {
                    pin(point, color: .systemOrange, symbol: "mappin", size: 32, on: map)
                }
            }
            pin(parent.destination, color: .systemRed, symbol: "flag.fill", size: 34, on: map)
            if geometryChanged {
                view.fitPoints = (parent.candidates.flatMap { $0.points + $0.autoWaypoints } + [parent.destination])
                    .filter { CLLocationCoordinate2DIsValid($0) }.map(Self.coordinate)
                view.userMovedMap = false
                view.refitToRoute()
            } else {
                // 후보 선택만 바뀐 경우에도 전체 경로가 가운데에 유지되게 다시 맞춘다.
                view.refitToRoute()
            }
        }

        private static func coordinate(_ p: CLLocationCoordinate2D) -> NMGLatLng {
            NMGLatLng(lat: p.latitude, lng: p.longitude)
        }

        private func pin(_ point: CLLocationCoordinate2D, color: UIColor, symbol: String,
                         size: CGFloat, on map: NMFMapView) {
            guard CLLocationCoordinate2DIsValid(point) else { return }
            let marker = NMFMarker()
            marker.position = Self.coordinate(point)
            let bitmap = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
                let rect = CGRect(x: 1, y: 1, width: size - 2, height: size - 2)
                color.setFill()
                UIBezierPath(ovalIn: rect).fill()
                UIColor.white.setStroke()
                let border = UIBezierPath(ovalIn: rect)
                border.lineWidth = 1.5
                border.stroke()
                UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.48, weight: .bold))?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
                    .draw(in: CGRect(x: size * 0.25, y: size * 0.25, width: size * 0.5, height: size * 0.5))
            }
            marker.iconImage = NMFOverlayImage(image: bitmap)
            marker.anchor = CGPoint(x: 0.5, y: 0.5)
            marker.width = size
            marker.height = size
            marker.mapView = map
            markers.append(marker)
        }
    }
}
#endif
