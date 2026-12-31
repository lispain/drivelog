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
    @State private var recenterRequest = 0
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
                              clientID: key, style: style, recenterRequest: recenterRequest) { naverFailed = true }
                    .id(key)
            } else {
                kakaoMap
            }
            #else
            kakaoMap
            #endif
            if !key.isEmpty {
                Menu {
                    if useNaver {
                        Button("전체 경로 보기") { recenterRequest += 1 }
                    }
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
    var recenterRequest: Int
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
        view.cancelFit()
        view.map.removeCameraDelegate(delegate: coordinator)
        view.map.removeLoadDelegate(delegate: coordinator)
        coordinator.clear()
        if NMFAuthManager.shared().delegate === coordinator {
            NMFAuthManager.shared().delegate = nil
        }
    }

    final class MapContainer: UIView {
        let map = NMFMapView(frame: .zero)
        private var routeBounds: NMGLatLngBounds?
        private var userMovedMap = false
        private var lastSize: CGSize = .zero
        private var generation = 0
        private var fitWork: DispatchWorkItem?
        private var didApplyNativeFit = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            map.frame = bounds
            map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // The entire clipped map rectangle is visible; no asymmetric content inset.
            map.contentInset = .zero
            addSubview(map)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Fit against the actual SDK view, not a provisional sheet frame.
            map.frame = bounds
            map.layoutIfNeeded()
            let size = map.bounds.size
            if abs(size.width - lastSize.width) > 1 || abs(size.height - lastSize.height) > 1 {
                lastSize = size
                refitToRoute()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { refitToRoute() } else { cancelFit() }
        }

        func setRoute(_ points: [NMGLatLng]) {
            if let south = points.map(\.lat).min(), let north = points.map(\.lat).max(),
               let west = points.map(\.lng).min(), let east = points.map(\.lng).max() {
                routeBounds = NMGLatLngBounds(southWest: NMGLatLng(lat: south, lng: west),
                                              northEast: NMGLatLng(lat: north, lng: east))
            } else {
                routeBounds = nil
            }
            userMovedMap = false
            refitToRoute()
        }

        func userDidMoveMap() {
            userMovedMap = true
            cancelFit()
        }

        func resetRouteView() {
            userMovedMap = false
            refitToRoute()
        }

        func cancelFit() {
            generation += 1
            fitWork?.cancel()
            fitWork = nil
        }

        /// Debounce sheet layout, then validate screen-space bounds. A first map
        /// load can occur after layout; the load delegate starts a fresh fit.
        func refitToRoute() {
            guard !userMovedMap, routeBounds != nil, window != nil else { return }
            cancelFit()
            didApplyNativeFit = false
            let token = generation
            scheduleFit(token: token, delay: 0.15, attempt: 0)
        }

        private func scheduleFit(token: Int, delay: TimeInterval, attempt: Int) {
            let work = DispatchWorkItem { [weak self] in
                self?.fitToRoute(token: token, attempt: attempt)
            }
            fitWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        private func fitToRoute(token: Int, attempt: Int) {
            guard token == generation, !userMovedMap, window != nil,
                  let routeBounds, attempt < 6 else { return }
            let viewport = map.bounds
            let ready = viewport.width > 100 && viewport.height > 100
                && abs(map.mapWidth - Double(viewport.width)) < 2
                && abs(map.mapHeight - Double(viewport.height)) < 2
            guard ready else {
                scheduleFit(token: token, delay: 0.25, attempt: attempt + 1)
                return
            }
            // The first move uses the SDK's native bounds fit. Later attempts
            // verify its result and explicitly correct target and zoom if needed.
            if !didApplyNativeFit {
                didApplyNativeFit = true
                map.moveCamera(NMFCameraUpdate(fit: routeBounds, padding: RouteViewportFit.padding))
                scheduleFit(token: token, delay: 0.30, attempt: attempt + 1)
                return
            }
            let shown = map.projection.viewBounds(from: routeBounds)
            if !RouteViewportFit.needsCorrection(shown, in: viewport) { return }
            if let delta = RouteViewportFit.zoomDelta(shown, in: viewport),
               shown.midX.isFinite, shown.midY.isFinite {
                let center = map.projection.latlng(from: CGPoint(x: shown.midX, y: shown.midY))
                let zoom = min(map.maxZoomLevel, max(map.minZoomLevel, map.cameraPosition.zoom + delta))
                if CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: center.lat, longitude: center.lng)),
                   zoom.isFinite {
                    map.moveCamera(NMFCameraUpdate(position: NMFCameraPosition(center, zoom: zoom)))
                } else {
                    map.moveCamera(NMFCameraUpdate(fit: routeBounds, padding: RouteViewportFit.padding))
                }
            } else {
                map.moveCamera(NMFCameraUpdate(fit: routeBounds, padding: RouteViewportFit.padding))
            }
            scheduleFit(token: token, delay: 0.30, attempt: attempt + 1)
        }
    }

    @MainActor final class Coordinator: NSObject, NMFAuthManagerDelegate, NMFMapViewCameraDelegate, NMFMapViewLoadDelegate {
        weak var container: MapContainer?
        private var cameraDelegateAdded = false
        static var configuredID = ""
        var parent: NaverRouteMap
        var active = false
        private var paths: [NMFPath] = []
        private var markers: [NMFMarker] = []
        private var geometrySignature: Int?
        private var selectedSignature: String?
        private var lastRecenterRequest = 0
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

        // SDK layout/content-padding/location changes are not user gestures.
        func mapView(_ mapView: NMFMapView, cameraIsChangingByReason reason: Int) {
            if reason == NMFMapChangedByGesture || reason == NMFMapChangedByControl {
                container?.userDidMoveMap()
            }
        }

        func mapViewDidFinishLoadingMap(_ mapView: NMFMapView) {
            guard active else { return }
            container?.refitToRoute()
        }

        func update(_ view: MapContainer) {
            container = view
            if !cameraDelegateAdded {
                cameraDelegateAdded = true
                view.map.addCameraDelegate(delegate: self)
                view.map.addLoadDelegate(delegate: self)
            }
            let map = view.map
            let type: NMFMapType = parent.style == "satellite" ? .satellite : (parent.style == "basic" ? .basic : .hybrid)
            if map.mapType != type {
                map.mapType = type
                view.refitToRoute()
            }
            if lastRecenterRequest != parent.recenterRequest {
                lastRecenterRequest = parent.recenterRequest
                view.resetRouteView()
            }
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
                let points = (parent.candidates.flatMap { $0.points + $0.autoWaypoints } + [parent.destination])
                    .filter { CLLocationCoordinate2DIsValid($0) }.map(Self.coordinate)
                view.setRoute(points)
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
