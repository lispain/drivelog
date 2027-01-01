import SwiftUI

// MARK: - 계기판을 보면서 직접 조절하는 배치 편집 화면

/// 편집기에서 직접 드래그·모서리 핸들로 다루는 아이콘 하나(0.7.129).
/// 아이콘을 탭해 이름 확인 팝업에서 승인한 대상만 조절된다.
enum GuideEditTarget: Hashable {
    case junction(JunctionAspectKind)
    case lane
    case camera(CameraAlertKind)
    /// FSD(Assisted Driving) 배지(0.8.24). 위치만 옮기고 크기는 바꾸지 않는다.
    case assistedDriving

    /// 확인 팝업과 상단 패널에 보여 주는 아이콘 이름.
    var label: String {
        switch self {
        case .junction(let kind): return "정션뷰(\(kind.label))"
        case .lane: return "차선 안내"
        case .camera(let kind): return kind == .sectionAvg ? "구간 평균속도" : kind.label
        case .assistedDriving: return "Assisted Driving"
        }
    }

    /// 모서리 핸들로 크기를 조절할 수 있는 항목인지. Assisted Driving 배지는 위치만 옮긴다(0.8.24).
    var supportsResize: Bool {
        if case .assistedDriving = self { return false }
        return true
    }
}

private enum GuideLayoutEditorSpace {
    static let name = "guideLayoutEditor"
}

private struct GuideDragBaseline {
    var preset: String
    var offsetX: Double
    var offsetY: Double
}

/// 아이콘 모서리 크기 조절 손잡이의 크기(0.7.130).
/// 점은 15pt로 작게 보이지만 손가락 터치 영역은 34×34pt로 넉넉히 잡는다.
private enum GuideResizeHandleStyle {
    static let touchSize: CGFloat = 34
    static let dotSize: CGFloat = 15
}

/// 선택한 아이콘 테두리 모서리에 붙는 크기 조절 손잡이(0.7.130).
/// 두 손가락 핀치 대신 이 손잡이를 끌어 아이콘 크기를 조절한다.
private struct GuideResizeHandleDot: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(DriveTheme.blue)
                .frame(width: GuideResizeHandleStyle.dotSize, height: GuideResizeHandleStyle.dotSize)
                .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                .shadow(color: Color.black.opacity(0.35), radius: 3, x: 0, y: 1)
        }
        .frame(width: GuideResizeHandleStyle.touchSize, height: GuideResizeHandleStyle.touchSize)
        .contentShape(Rectangle())
    }
}

/// 모서리 손잡이 드래그를 시작할 때의 기준값(0.7.130).
private struct GuideResizeBaseline {
    var startScale: Double
    var anchor: CGPoint
    var startDistance: CGFloat
}

/// 배경 목업의 계기판 원 영역을 편집기 좌표로 재기 위한 PreferenceKey.
private struct GuideEditorGaugeFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 배경 목업 속도 블록("120" + "km/h")의 최하단 y를 편집기 좌표로 읽는 PreferenceKey(0.7.139).
private struct GuideEditorSpeedBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next != 0 { value = next }
    }
}

/// 샘플 단속 아이콘 종류별 최하단 y를 편집기 좌표로 읽는 PreferenceKey(0.7.139).
private struct GuideEditorCameraBottomKey: PreferenceKey {
    static var defaultValue: [CameraAlertKind: CGFloat] = [:]
    static func reduce(value: inout [CameraAlertKind: CGFloat],
                       nextValue: () -> [CameraAlertKind: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// 설정 화면의 "계기판 보면서 직접 조절" 버튼으로 여는 전체 화면 편집기.
/// 실제 계기판 레이아웃(상단 상태·TBT 배너·속도 표시·배터리·구간 카드·하단 탭바)을
/// 배경으로 깔고, 그 위에 샘플 정션뷰·샘플 10차선 안내·단속 아이콘을 실제 주행 화면과 같은 계산으로 띄운다.
/// 아이콘을 탭하면 이름 확인 팝업이 뜨고, 승인(확인)한 아이콘만 손가락 드래그(위치)와
/// 모서리 핸들 드래그(크기)로 조절할 수 있다. 변경은 즉시 저장된다.
struct GuideLayoutEditorView: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(DriveSettingsKey.guideSampleAspect) private var aspectRaw = JunctionAspectKind.landscape.rawValue
    @AppStorage(DriveSettingsKey.junctionGuideEnabled) private var junctionEnabled = true
    @AppStorage(DriveSettingsKey.laneGuideEnabled) private var laneEnabled = true
    @AppStorage(DriveSettingsKey.laneGuidePreset) private var lanePreset = RouteGuideMetrics.defaultLanePreset
    @AppStorage(DriveSettingsKey.laneGuideOffsetX) private var laneOffsetX = RouteGuideMetrics.defaultLaneOffsetX
    @AppStorage(DriveSettingsKey.laneGuideOffsetY) private var laneOffsetY = RouteGuideMetrics.defaultLaneOffsetY
    @AppStorage(DriveSettingsKey.laneGuideScale) private var laneScale = RouteGuideMetrics.defaultLaneScale
    // 0.8.24: Assisted Driving 배지 위치(게이지 정사각 중심 기준 오프셋). 드래그하면 바로 저장된다.
    @AppStorage(DriveSettingsKey.assistedDrivingBadgeOffsetX)
    private var assistedOffsetX = AssistedDrivingBadgeMetrics.defaultOffsetX
    @AppStorage(DriveSettingsKey.assistedDrivingBadgeOffsetY)
    private var assistedOffsetY = AssistedDrivingBadgeMetrics.defaultOffsetY
    @AppStorage(DriveSettingsKey.assistedDrivingBadgeScale)
    private var assistedScale = AssistedDrivingBadgeMetrics.defaultScale

    // 선택된 정션뷰 비율의 값. 비율을 바꾸면 그 비율에 저장된 값을 다시 읽는다.
    @State private var junctionPreset = RouteGuideMetrics.defaultJunctionPreset
    @State private var junctionOffsetX = RouteGuideMetrics.defaultJunctionOffsetX
    @State private var junctionOffsetY = RouteGuideMetrics.defaultJunctionOffsetY(.landscape)
    @State private var junctionScale = RouteGuideMetrics.defaultJunctionScale(.landscape)

    // 선택된 단속 아이콘 종류의 값. 종류를 바꾸면 그 종류에 저장된 값을 다시 읽는다.
    @State private var cameraKind: CameraAlertKind = .general
    @State private var cameraScale = DriveSettings.defaultCameraPlacement(.general).scale
    @State private var cameraOffsetX = DriveSettings.defaultCameraPlacement(.general).dx
    @State private var cameraOffsetY = DriveSettings.defaultCameraPlacement(.general).dy
    /// 배경 목업에서 잰 계기관 원 영역(편집기 좌표). 단속 아이콘을 실제와 같은 자리에 놓는 데 쓴다.
    @State private var gaugeFrame: CGRect = .zero
    /// 아이콘 조절 중 가로 정렬 점선을 그릴 기준 y: 속도 블록 최하단과 단속 종류별 하단(0.7.139).
    @State private var speedBottomY: CGFloat = 0
    @State private var cameraBottomY: [CameraAlertKind: CGFloat] = [:]

    /// 이름 확인 팝업에서 승인해 지금 드래그·모서리 핸들로 조절 중인 아이콘.
    @State private var confirmedTarget: GuideEditTarget?
    /// 이름 확인 팝업을 띄울 후보 아이콘.
    @State private var pendingTarget: GuideEditTarget?
    @State private var dragBaseline: GuideDragBaseline?
    @State private var resizeBaseline: GuideResizeBaseline?
    @State private var controlsCollapsed = false
    @State private var didLoadJunction = false

    private var aspectKind: JunctionAspectKind {
        JunctionAspectKind.normalized(aspectRaw)
    }

    /// 조절 박스가 아래쪽(탭바 바로 위)에 오는지(0.7.138).
    /// 정션뷰를 조절할 때는 위쪽에 두고, 차선 안내·단속 아이콘을 조절할 때는
    /// 화면 아래쪽으로 내려 조절 중인 아이콘을 가리지 않게 한다. 미선택 상태는 위쪽.
    private var controlBarAtBottom: Bool {
        guard let target = confirmedTarget else { return false }
        switch target {
        case .junction: return false
        case .lane, .camera, .assistedDriving: return true
        }
    }

    private var controlBarAlignment: Alignment {
        controlBarAtBottom ? .bottom : .top
    }

    /// 조절 막대 아래 도움말. Assisted Driving 배지는 위치만 옮길 수 있다.
    private var controlHint: String {
        guard let target = confirmedTarget else {
            return "계기판 위 아이콘·배지를 탭하면 이름을 확인한 뒤, 끌어 옮기고 모서리 점을 끌어 크기를 조절할 수 있어요."
        }
        if !target.supportsResize {
            return "‘\(target.label)’ 배지만 움직여요. 끌어서 옮기고, 가운데 가이드에 가까워지면 스냅돼요. 크기는 아래 슬라이더로 조절해요."
        }
        return "‘\(target.label)’ 아이콘만 움직여요. 아이콘을 끌어 옮기고, 모서리 점을 끌어 크기를 조절해요."
    }

    private var aspectBinding: Binding<JunctionAspectKind> {
        Binding(get: { aspectKind }, set: { newKind in
            guard newKind != aspectKind else { return }
            aspectRaw = newKind.rawValue
            loadJunctionSettings(for: newKind)
        })
    }

    var body: some View {
        GeometryReader { geo in
            let tabBarHeight: CGFloat = 49
            let previewSize = CGSize(width: geo.size.width,
                                     height: max(geo.size.height - tabBarHeight, 1))
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    GuideEditorDashboardBackdrop()
                        .frame(width: previewSize.width, height: previewSize.height)
                    overlayPreview(containerSize: previewSize)
                    // 아이콘을 조절 중일 때만 속도 최하단·단속 아이콘 하단 정렬 점선을 덮어 그린다(0.7.139).
                    if confirmedTarget != nil {
                        alignmentGuideOverlay(previewSize: previewSize)
                    }
                }
                .frame(width: previewSize.width, height: previewSize.height)
                .coordinateSpace(name: GuideLayoutEditorSpace.name)
                .onPreferenceChange(GuideEditorGaugeFrameKey.self) { frame in
                    if frame != gaugeFrame { gaugeFrame = frame }
                }
                .onPreferenceChange(GuideEditorSpeedBottomKey.self) { y in
                    if y != speedBottomY { speedBottomY = y }
                }
                .onPreferenceChange(GuideEditorCameraBottomKey.self) { bottoms in
                    if bottoms != cameraBottomY { cameraBottomY = bottoms }
                }
                .clipped()
                // 조절 박스 위치(0.7.138): 정션뷰를 조절할 때는 위쪽(0.7.133),
                // 차선 안내·단속 아이콘을 조절할 때는 탭바 바로 위 아래쪽으로 옮긴다.
                // 선택이 바뀔 때 애니메이션으로 위/아래를 전환한다.
                .overlay(alignment: controlBarAlignment) {
                    controlBar
                }
                .animation(.easeInOut(duration: 0.2), value: controlBarAtBottom)
                GuideEditorTabBar()
                    .frame(height: tabBarHeight)
            }
        }
        .background(DriveTheme.background.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .alert(confirmAlertTitle, isPresented: confirmAlertPresented, presenting: pendingTarget) { target in
            Button("취소", role: .cancel) { }
            Button("조절하기") {
                dragBaseline = nil
                resizeBaseline = nil
                // 구간단속 두 파트(평균속도 상자·구간 표지판) 중 다른 쪽을 골랐으면
                // 그 파트의 저장된 설정을 불러와 편집 대상으로 바꾼다(0.7.130).
                if case .camera(let kind) = target, kind != cameraKind {
                    cameraKind = kind
                    loadCameraSettings(for: kind)
                }
                withAnimation(.easeInOut(duration: 0.2)) {
                    confirmedTarget = target
                }
            }
        } message: { target in
            Text(target.supportsResize
                 ? "확인을 누르면 이 아이콘만 손가락으로 끌어 옮기고, 모서리 점을 끌어 크기를 조절할 수 있어요."
                 : "확인을 누르면 이 배지만 손가락으로 끌어 옮길 수 있어요.")
        }
        .onAppear {
            guard !didLoadJunction else { return }
            didLoadJunction = true
            // 0.7.112의 샘플 비율 값 "wide"도 새 값으로 정리한다.
            if aspectRaw != aspectKind.rawValue { aspectRaw = aspectKind.rawValue }
            loadJunctionSettings(for: aspectKind)
            loadCameraSettings(for: cameraKind)
        }
    }

    // MARK: 이름 확인 팝업

    private var confirmAlertTitle: String {
        guard let target = pendingTarget else { return "" }
        return "‘\(target.label)’ \(target.supportsResize ? "아이콘" : "배지")를 조절할까요?"
    }

    private var confirmAlertPresented: Binding<Bool> {
        Binding(get: { pendingTarget != nil },
                set: { if !$0 { pendingTarget = nil } })
    }

    /// 아직 승인되지 않은 아이콘을 탭·드래그하면 바로 움직이지 않고 이름 확인 팝업을 띄운다.
    private func requestConfirmation(for target: GuideEditTarget) {
        guard confirmedTarget != target else { return }
        guard pendingTarget != target else { return }
        dragBaseline = nil
        resizeBaseline = nil
        pendingTarget = target
    }

    // MARK: 배경 위 샘플 오버레이

    @ViewBuilder
    private func overlayPreview(containerSize: CGSize) -> some View {
        ZStack {
            // 실제 주행 화면과 같은 순서로 겹친다: 게이지 안쪽 단속 아이콘 위에
            // 정션뷰·차선 안내 오버레이가 올라간다.
            cameraSample(containerSize: containerSize)
            if junctionEnabled {
                junctionSample(containerSize: containerSize)
            }
            if laneEnabled {
                laneSample(containerSize: containerSize)
            }
            // 0.8.24: Assisted Driving 배지는 마지막(맨 위)에 두어 다른 오버레이와 겹쳐도 탭해 고를 수 있게 한다.
            assistedDrivingSample()
        }
        .frame(width: containerSize.width, height: containerSize.height)
    }

    /// 배경 게이지 정사각의 정중앙을 기준으로 저장된 오프셋 위치에 Assisted Driving 배지 샘플을 띄운다.
    /// 실사용(`DashboardView.gauge`의 `AssistedDrivingBadgeOverlay`)과 같은 뷰·오프셋 계산을 쓴다.
    @ViewBuilder
    private func assistedDrivingSample() -> some View {
        if gaugeFrame.width > 1, gaugeFrame.height > 1 {
            let target = GuideEditTarget.assistedDriving
            AssistedDrivingBadge(scale: assistedScale)
                .overlay {
                    if confirmedTarget == target {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(DriveTheme.blue, style: StrokeStyle(lineWidth: 2.5, dash: [7, 5]))
                            .padding(-3)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { requestConfirmation(for: target) }
                .gesture(dragGesture(for: target, containerSize: CGSize(width: gaugeFrame.width,
                                                                      height: gaugeFrame.height)))
                .offset(x: CGFloat(AssistedDrivingBadgeMetrics.clampOffsetX(assistedOffsetX)),
                        y: CGFloat(AssistedDrivingBadgeMetrics.clampOffsetY(assistedOffsetY)))
                .frame(width: gaugeFrame.width, height: gaugeFrame.height, alignment: .center)
                .position(x: gaugeFrame.midX, y: gaugeFrame.midY)
        }
    }

    private func junctionSample(containerSize: CGSize) -> some View {
        let image = SampleGuideContent.junctionImage(aspect: aspectKind.rawValue)
        let width = RouteGuideMetrics.junctionWidth(containerSize: containerSize,
                                                    image: image,
                                                    scale: junctionScale)
        let target = GuideEditTarget.junction(aspectKind)
        return JunctionGuideCard(image: image, width: width, isSample: true)
            .overlay {
                if confirmedTarget == target {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(DriveTheme.blue, style: StrokeStyle(lineWidth: 2.5, dash: [7, 5]))
                        .padding(-3)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .onTapGesture { requestConfirmation(for: target) }
            .gesture(dragGesture(for: target, containerSize: containerSize))
            .overlay {
                if confirmedTarget == target {
                    resizeHandleOverlay(for: target)
                }
            }
            .offset(x: RouteGuideMetrics.xOffset(junctionOffsetX),
                    y: RouteGuideMetrics.yOffset(containerSize: containerSize,
                                                 preset: junctionPreset,
                                                 offsetY: junctionOffsetY))
    }

    private func laneSample(containerSize: CGSize) -> some View {
        let target = GuideEditTarget.lane
        return LaneGuideView(lanes: SampleGuideContent.sampleLaneInfos,
                             scale: CGFloat(RouteGuideMetrics.clampScale(laneScale)),
                             isSample: true)
            .overlay {
                if confirmedTarget == target {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(DriveTheme.blue, style: StrokeStyle(lineWidth: 2.5, dash: [7, 5]))
                        .padding(-3)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .onTapGesture { requestConfirmation(for: target) }
            .gesture(dragGesture(for: target, containerSize: containerSize))
            .overlay {
                if confirmedTarget == target {
                    resizeHandleOverlay(for: target)
                }
            }
            .offset(x: RouteGuideMetrics.xOffset(laneOffsetX),
                    y: RouteGuideMetrics.yOffset(containerSize: containerSize,
                                                 preset: lanePreset,
                                                 offsetY: laneOffsetY))
    }

    // MARK: 가로 정렬 가이드 점선 (0.7.139)

    /// 아이콘 조절 중에 화면 좌우 끝까지 속도 최하단·단속 아이콘 하단 점선을 그리고,
    /// 화면 세로 정중앙(x = 너비/2)을 위끝~아래끝으로 잇는 세로 점선을 함께 그린다(0.7.140).
    /// 터치는 받지 않아 드래그·탭을 방해하지 않는다.
    private func alignmentGuideOverlay(previewSize: CGSize) -> some View {
        // 배지 중심이 가운데에 스냅되면 가이드가 굵고 밝게 강조된다(0.8.27).
        let badgeCenteredX = confirmedTarget == .assistedDriving && assistedOffsetX == 0
        let badgeCenteredY = confirmedTarget == .assistedDriving && assistedOffsetY == 0
        let centerLineColor: Color = badgeCenteredX
            ? DriveTheme.green
            : (confirmedTarget == .lane || confirmedTarget == .assistedDriving)
                ? DriveTheme.blue.opacity(0.9)
                : Color.white.opacity(0.3)
        let centerLineWidth: CGFloat = badgeCenteredX ? 2.5
            : (confirmedTarget == .lane || confirmedTarget == .assistedDriving) ? 1.5 : 1
        return ZStack(alignment: .topLeading) {
            guideDashedVerticalLine(x: previewSize.width / 2,
                                    color: centerLineColor,
                                    height: previewSize.height,
                                    lineWidth: centerLineWidth)
            if confirmedTarget == .assistedDriving, gaugeFrame.height > 1 {
                guideDashedLine(y: gaugeFrame.midY,
                                color: badgeCenteredY ? DriveTheme.green : DriveTheme.blue.opacity(0.9),
                                width: previewSize.width)
            }
            if speedBottomY > 0 {
                guideDashedLine(y: speedBottomY,
                                color: Color.white.opacity(0.45),
                                width: previewSize.width)
            }
            ForEach(displayedCameraKinds, id: \.self) { kind in
                if let bottom = cameraBottomY[kind] {
                    let color = kind == .sectionAvg
                        ? DriveTheme.orange.opacity(0.85)
                        : DriveTheme.blue.opacity(0.85)
                    guideDashedLine(y: bottom, color: color, width: previewSize.width)
                }
            }
        }
        .frame(width: previewSize.width, height: previewSize.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func guideDashedLine(y: CGFloat, color: Color, width: CGFloat) -> some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 0.5))
            path.addLine(to: CGPoint(x: width, y: 0.5))
        }
        .stroke(color, style: StrokeStyle(lineWidth: 1, lineCap: .butt, dash: [5, 4]))
        .frame(width: width, height: 1, alignment: .leading)
        .offset(y: max(0, y - 0.5))
        .allowsHitTesting(false)
    }

    /// 화면 위끝~아래끝을 잇는 세로 정렬 점선(0.7.140).
    private func guideDashedVerticalLine(x: CGFloat, color: Color, height: CGFloat,
                                         lineWidth: CGFloat = 1) -> some View {
        Path { path in
            path.move(to: CGPoint(x: lineWidth / 2, y: 0))
            path.addLine(to: CGPoint(x: lineWidth / 2, y: height))
        }
        .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt, dash: [5, 4]))
        .frame(width: lineWidth, height: height, alignment: .topLeading)
        .offset(x: max(0, x - lineWidth / 2))
        .allowsHitTesting(false)
    }

    /// 캔버스에 띄울 단속 아이콘 종류. 구간단속(평균속도 상자·구간 표지판)은 두 파트를 함께 띄워
    /// 서로 겹치지 않게 보면서 각각 탭해 조절할 수 있다(0.7.130).
    private var displayedCameraKinds: [CameraAlertKind] {
        switch cameraKind {
        case .section, .sectionAvg: return [.sectionAvg, .section]
        default: return [cameraKind]
        }
    }

    /// 배경 게이지의 우하단에 실제 계기판과 같은 종류·크기·오프셋으로 단속 아이콘 샘플을 띄운다.
    @ViewBuilder
    private func cameraSample(containerSize: CGSize) -> some View {
        if gaugeFrame.width > 1, gaugeFrame.height > 1 {
            ForEach(displayedCameraKinds, id: \.self) { kind in
                cameraSampleIcon(kind: kind, containerSize: containerSize)
            }
        }
    }

    private func cameraSampleIcon(kind: CameraAlertKind, containerSize: CGSize) -> some View {
        let target = GuideEditTarget.camera(kind)
        // 지금 편집 중인 종류는 실시간 @State 값을, 함께 보여 주는 다른 파트는 저장된 값을 쓴다.
        let placement: CameraAlertPlacement
        if kind == cameraKind {
            placement = CameraAlertPlacement(scale: cameraScale, dx: cameraOffsetX, dy: cameraOffsetY)
        } else {
            placement = DriveSettings.cameraPlacement(kind)
        }
        let scale = CameraAlertMetrics.clampScale(placement.scale)
        let diameter = kind.baseDiameter * CGFloat(scale) / 100
        return cameraSampleIconView(kind: kind, diameter: diameter)
            .overlay {
                if confirmedTarget == target {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(DriveTheme.blue, style: StrokeStyle(lineWidth: 2.5, dash: [7, 5]))
                        .padding(-3)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { requestConfirmation(for: target) }
            .gesture(dragGesture(for: target, containerSize: containerSize))
            .overlay {
                if confirmedTarget == target {
                    resizeHandleOverlay(for: target)
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: GuideEditorCameraBottomKey.self,
                        value: [kind: proxy.frame(in: .named(GuideLayoutEditorSpace.name)).maxY])
                }
            )
            .padding(.trailing, cameraTrailingPadding(kind))
            .padding(.bottom, cameraBottomPadding(kind))
            .offset(x: CGFloat(CameraAlertMetrics.clampOffsetX(placement.dx)),
                    y: CGFloat(CameraAlertMetrics.clampOffsetY(placement.dy)))
            .frame(width: gaugeFrame.width, height: gaugeFrame.height, alignment: .bottomTrailing)
            .position(x: gaugeFrame.midX, y: gaugeFrame.midY)
    }

    /// 실제 주행 화면(`DashboardView.gauge`)의 단속 아이콘 여백과 같은 값으로 맞춘다(0.7.138).
    private func cameraTrailingPadding(_ kind: CameraAlertKind) -> CGFloat {
        switch kind {
        case .section, .sectionAvg: return 4
        case .general, .backward: return 5
        case .limitSign: return 2
        }
    }

    private func cameraBottomPadding(_ kind: CameraAlertKind) -> CGFloat {
        kind == .limitSign ? 2 : 18
    }

    /// 단속 종류별 샘플 모양(0.7.130: 구간단속은 평균속도 상자와 구간 표지판을 분리).
    @ViewBuilder
    private func cameraSampleIconView(kind: CameraAlertKind, diameter: CGFloat) -> some View {
        switch kind {
        case .sectionAvg:
            CameraSectionAvgBox(avgSpeedKmh: 68, diameter: diameter)
        case .section:
            CameraAlertIcon(
                limitKmh: 60,
                distanceM: 360.0,
                isSection: true,
                isBackward: false,
                diameter: diameter,
                showsSectionHeader: false
            )
        case .backward:
            CameraAlertIcon(limitKmh: 60, distanceM: 74.0, isBackward: true, diameter: diameter)
        case .general:
            CameraAlertIcon(limitKmh: 60, distanceM: 74.0, diameter: diameter)
        case .limitSign:
            CameraAlertIcon(limitKmh: 60, diameter: diameter)
        }
    }

    // MARK: 손가락 드래그 · 모서리 핸들 (이름 확인 팝업에서 승인한 아이콘만)

    private func dragGesture(for target: GuideEditTarget, containerSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(GuideLayoutEditorSpace.name))
            .onChanged { value in
                // 아직 확인하지 않은 아이콘이면 움직이지 않고 이름 확인 팝업을 띄운다.
                guard confirmedTarget == target else {
                    requestConfirmation(for: target)
                    return
                }
                if dragBaseline == nil {
                    dragBaseline = GuideDragBaseline(preset: currentPreset(target),
                                                     offsetX: currentOffsetX(target),
                                                     offsetY: currentOffsetY(target))
                }
                guard let base = dragBaseline else { return }
                if case .camera = target {
                    let newX = CameraAlertMetrics.clampOffsetX(base.offsetX + Double(value.translation.width))
                    let newY = CameraAlertMetrics.clampOffsetY(base.offsetY + Double(value.translation.height))
                    applyPosition(target, preset: base.preset, offsetX: newX, offsetY: newY)
                    return
                }
                // 0.8.24: Assisted Driving 배지는 게이지 정사각 중심 기준 오프셋으로 자유롭게 옮긴다.
                if target == .assistedDriving {
                    var newX = AssistedDrivingBadgeMetrics.clampOffsetX(base.offsetX + Double(value.translation.width))
                    var newY = AssistedDrivingBadgeMetrics.clampOffsetY(base.offsetY + Double(value.translation.height))
                    // 가운데 맞추기 스냅(0.8.27): 중심 ±8pt 안이면 정확히 가운데로 붙는다.
                    if abs(newX) <= 8 { newX = 0 }
                    if abs(newY) <= 8 { newY = 0 }
                    applyPosition(target, preset: base.preset, offsetX: newX, offsetY: newY)
                    return
                }
                var newOffsetX = Double(RouteGuideMetrics.xOffset(base.offsetX + Double(value.translation.width)))
                // 차선 안내는 손가락으로 정중앙을 맞추기 쉽게 ±6pt 안이면 0으로 스냅한다(0.7.140).
                if target == .lane, abs(newOffsetX) <= 6 { newOffsetX = 0 }
                let baseY = containerSize.height * (RouteOverlayPreset.fraction(base.preset) - 0.5)
                    + CGFloat(base.offsetY)
                let targetY = baseY + value.translation.height
                let descriptor = RouteGuideMetrics.descriptor(forCenterYOffset: targetY,
                                                              containerHeight: containerSize.height)
                applyPosition(target,
                              preset: descriptor.preset,
                              offsetX: newOffsetX,
                              offsetY: descriptor.offsetY)
            }
            .onEnded { _ in
                dragBaseline = nil
            }
    }

    /// 선택한 아이콘 테두리 네 모서리에 크기 조절 손잡이를 띄운다(0.7.130).
    /// 손잡이는 아이콘 바깥으로 절반(17pt) 나오므로, 오버레이 영역을 그만큼 넓혀
    /// 터치 영역이 잘리지 않게 한다.
    @ViewBuilder
    private func resizeHandleOverlay(for target: GuideEditTarget) -> some View {
        GeometryReader { proxy in
            let inset = GuideResizeHandleStyle.touchSize / 2
            let frame = proxy.frame(in: .named(GuideLayoutEditorSpace.name))
            let center = CGPoint(x: frame.midX, y: frame.midY)
            // 단속 아이콘은 게이지 우하단 기준으로 배치돼 크기가 바뀌면 우하단 모서리가 고정된다.
            // 그래서 단속 아이콘은 반대편 모서리를, 중심 기준으로 커지는 정션뷰·차선 안내는
            // 아이콘 중심을 크기 기준점으로 삼는다.
            let usesOppositeCorner = resizeAnchorUsesOppositeCorner(target)
            let topLeft = CGPoint(x: frame.minX + inset, y: frame.minY + inset)
            let topRight = CGPoint(x: frame.maxX - inset, y: frame.minY + inset)
            let bottomLeft = CGPoint(x: frame.minX + inset, y: frame.maxY - inset)
            let bottomRight = CGPoint(x: frame.maxX - inset, y: frame.maxY - inset)
            ZStack {
                resizeHandle(for: target, anchor: usesOppositeCorner ? bottomRight : center)
                    .position(x: inset, y: inset)
                resizeHandle(for: target, anchor: usesOppositeCorner ? bottomLeft : center)
                    .position(x: proxy.size.width - inset, y: inset)
                resizeHandle(for: target, anchor: usesOppositeCorner ? topRight : center)
                    .position(x: inset, y: proxy.size.height - inset)
                resizeHandle(for: target, anchor: usesOppositeCorner ? topLeft : center)
                    .position(x: proxy.size.width - inset, y: proxy.size.height - inset)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .padding(-GuideResizeHandleStyle.touchSize / 2)
    }

    private func resizeAnchorUsesOppositeCorner(_ target: GuideEditTarget) -> Bool {
        if case .camera = target { return true }
        return false
    }

    private func resizeHandle(for target: GuideEditTarget, anchor: CGPoint) -> some View {
        GuideResizeHandleDot()
            .highPriorityGesture(resizeDragGesture(for: target, anchor: anchor))
    }

    /// 모서리 손잡이를 끌면 기준점(중심 또는 반대편 모서리)에서 손가락까지의 거리 변화 비율로
    /// 크기를 실시간 조절한다(0.7.130). 본체 드래그(위치 이동)와 겹치지 않게
    /// 손잡이 제스처를 우선순위로 분리했다.
    private func resizeDragGesture(for target: GuideEditTarget, anchor: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(GuideLayoutEditorSpace.name))
            .onChanged { value in
                guard confirmedTarget == target else { return }
                if resizeBaseline == nil {
                    let start = distance(value.startLocation, anchor)
                    guard start > 1 else { return }
                    dragBaseline = nil
                    resizeBaseline = GuideResizeBaseline(startScale: currentScale(target),
                                                         anchor: anchor,
                                                         startDistance: start)
                }
                guard let base = resizeBaseline else { return }
                let current = distance(value.location, base.anchor)
                applyScale(target, value: base.startScale * Double(current / base.startDistance))
            }
            .onEnded { _ in
                resizeBaseline = nil
            }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = Double(a.x - b.x)
        let dy = Double(a.y - b.y)
        return CGFloat((dx * dx + dy * dy).squareRoot())
    }

    private func currentPreset(_ target: GuideEditTarget) -> String {
        switch target {
        case .junction: return junctionPreset
        case .lane: return lanePreset
        case .camera: return "bottom"
        case .assistedDriving: return "center"
        }
    }

    private func currentOffsetX(_ target: GuideEditTarget) -> Double {
        switch target {
        case .junction: return junctionOffsetX
        case .lane: return laneOffsetX
        case .camera: return cameraOffsetX
        case .assistedDriving: return assistedOffsetX
        }
    }

    private func currentOffsetY(_ target: GuideEditTarget) -> Double {
        switch target {
        case .junction: return junctionOffsetY
        case .lane: return laneOffsetY
        case .camera: return cameraOffsetY
        case .assistedDriving: return assistedOffsetY
        }
    }

    private func currentScale(_ target: GuideEditTarget) -> Double {
        switch target {
        case .junction: return RouteGuideMetrics.clampScale(junctionScale)
        case .lane: return RouteGuideMetrics.clampScale(laneScale)
        case .camera: return CameraAlertMetrics.clampScale(cameraScale)
        case .assistedDriving: return 1
        }
    }

    /// 드래그 결과를 저장한다. 세로 위치는 가장 가까운 프리셋(상단/중단/하단)과
    /// 남은 오프셋으로 나눠 저장해, 어느 프리셋에서 출발해도 화면 끝까지 옮길 수 있다.
    private func applyPosition(_ target: GuideEditTarget, preset: String,
                               offsetX: Double, offsetY: Double) {
        switch target {
        case .junction:
            junctionPreset = preset
            junctionOffsetX = offsetX
            junctionOffsetY = offsetY
            persistJunction()
        case .lane:
            lanePreset = preset
            laneOffsetX = offsetX
            laneOffsetY = offsetY
        case .camera:
            cameraOffsetX = CameraAlertMetrics.clampOffsetX(offsetX)
            cameraOffsetY = CameraAlertMetrics.clampOffsetY(offsetY)
            persistCamera()
        case .assistedDriving:
            assistedOffsetX = AssistedDrivingBadgeMetrics.clampOffsetX(offsetX)
            assistedOffsetY = AssistedDrivingBadgeMetrics.clampOffsetY(offsetY)
        }
    }

    private func applyScale(_ target: GuideEditTarget, value: Double) {
        switch target {
        case .junction:
            junctionScale = roundedScale(RouteGuideMetrics.clampScale(value), step: 0.01)
            persistJunction()
        case .lane:
            laneScale = roundedScale(RouteGuideMetrics.clampScale(value), step: 0.01)
        case .camera:
            cameraScale = roundedScale(CameraAlertMetrics.clampScale(value),
                                       step: CameraAlertMetrics.scaleStep)
            persistCamera()
        case .assistedDriving:
            break
        }
    }

    /// 모서리 드래그로 나온 크기를 일정 단위(정션뷰·차선 0.01, 단속 1%)로 부드럽게 반올림한다.
    private func roundedScale(_ value: Double, step: Double) -> Double {
        guard step > 0 else { return value }
        return (value / step).rounded() * step
    }

    // MARK: 저장 (선택된 정션뷰 비율·단속 종류의 키에 바로 반영)

    private func loadJunctionSettings(for kind: JunctionAspectKind) {
        let defaults = UserDefaults.standard
        junctionPreset = defaults.string(forKey: DriveSettingsKey.junctionGuidePresetKey(kind))
            ?? RouteGuideMetrics.defaultJunctionPreset
        junctionOffsetX = (defaults.object(forKey: DriveSettingsKey.junctionGuideOffsetXKey(kind)) as? NSNumber)?.doubleValue
            ?? RouteGuideMetrics.defaultJunctionOffsetX
        junctionOffsetY = (defaults.object(forKey: DriveSettingsKey.junctionGuideOffsetYKey(kind)) as? NSNumber)?.doubleValue
            ?? RouteGuideMetrics.defaultJunctionOffsetY(kind)
        junctionScale = (defaults.object(forKey: DriveSettingsKey.junctionGuideScaleKey(kind)) as? NSNumber)?.doubleValue
            ?? RouteGuideMetrics.defaultJunctionScale(kind)
    }

    private func persistJunction() {
        let defaults = UserDefaults.standard
        let kind = aspectKind
        defaults.set(junctionPreset, forKey: DriveSettingsKey.junctionGuidePresetKey(kind))
        defaults.set(junctionOffsetX, forKey: DriveSettingsKey.junctionGuideOffsetXKey(kind))
        defaults.set(junctionOffsetY, forKey: DriveSettingsKey.junctionGuideOffsetYKey(kind))
        defaults.set(junctionScale, forKey: DriveSettingsKey.junctionGuideScaleKey(kind))
    }

    private func loadCameraSettings(for kind: CameraAlertKind) {
        let placement = DriveSettings.cameraPlacement(kind)
        cameraScale = placement.scale
        cameraOffsetX = placement.dx
        cameraOffsetY = placement.dy
    }

    private func persistCamera() {
        DriveSettings.saveCameraPlacement(
            CameraAlertPlacement(scale: cameraScale, dx: cameraOffsetX, dy: cameraOffsetY),
            for: cameraKind)
    }

    /// 확인된 아이콘 하나만 기본값으로 되돌린다.
    private func resetConfirmedTarget() {
        guard let target = confirmedTarget else { return }
        switch target {
        case .junction(let kind):
            DriveSettings.resetJunctionAspect(kind)
            if kind == aspectKind { loadJunctionSettings(for: kind) }
        case .lane:
            lanePreset = RouteGuideMetrics.defaultLanePreset
            laneOffsetX = RouteGuideMetrics.defaultLaneOffsetX
            laneOffsetY = RouteGuideMetrics.defaultLaneOffsetY
            laneScale = RouteGuideMetrics.defaultLaneScale
        case .camera(let kind):
            DriveSettings.resetCameraPlacement(kind)
            if kind == cameraKind { loadCameraSettings(for: kind) }
        case .assistedDriving:
            DriveSettings.resetAssistedDrivingBadgePlacement()
            assistedOffsetX = AssistedDrivingBadgeMetrics.defaultOffsetX
            assistedOffsetY = AssistedDrivingBadgeMetrics.defaultOffsetY
            assistedScale = AssistedDrivingBadgeMetrics.defaultScale
        }
    }

    // MARK: 상단 컨트롤 바

    private var aspectValueBinding: Binding<String> {
        Binding(get: { aspectKind.rawValue },
                set: { raw in
                    let newKind = JunctionAspectKind.normalized(raw)
                    guard newKind != aspectKind else { return }
                    // 샘플이 다른 비율로 바뀌므로 그 아이콘은 다시 확인을 받는다.
                    if let target = confirmedTarget, case .junction = target { confirmedTarget = nil }
                    aspectBinding.wrappedValue = newKind
                })
    }

    private var cameraKindBinding: Binding<String> {
        Binding(get: { cameraKind.rawValue },
                set: { raw in
                    let newKind = CameraAlertKind(rawValue: raw) ?? .general
                    guard newKind != cameraKind else { return }
                    // 샘플이 다른 단속 종류로 바뀌므로 그 아이콘은 다시 확인을 받는다.
                    if let target = confirmedTarget, case .camera = target { confirmedTarget = nil }
                    cameraKind = newKind
                    loadCameraSettings(for: newKind)
                })
    }

    @ViewBuilder
    private var controlBar: some View {
        if controlsCollapsed {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { controlsCollapsed = false }
                } label: {
                    Label("조절 막대 펼치기", systemImage: "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.blue)
                }
                .buttonStyle(.plain)
                if let target = confirmedTarget {
                    Text(target.label)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("완료") { dismiss() }
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(DriveTheme.blue)
                    .clipShape(Capsule())
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(DriveTheme.card.opacity(0.96))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.top, controlBarAtBottom ? 0 : 8)
            .padding(.bottom, controlBarAtBottom ? 8 : 0)
        } else {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(confirmedTarget == nil ? DriveTheme.textTertiary : DriveTheme.blue)
                        .frame(width: 7, height: 7)
                    Text(confirmedTarget.map { "\($0.label) 조절 중" } ?? "아이콘을 탭해서 선택하세요")
                        .font(.system(size: 14, weight: .heavy))
                        .foregroundStyle(confirmedTarget == nil ? DriveTheme.textSecondary : DriveTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 8)
                }
                if junctionEnabled {
                    HStack(spacing: 8) {
                        Text("정션뷰")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(DriveTheme.textTertiary)
                            .frame(width: 38, alignment: .leading)
                        GuideEditorSegmented(options: JunctionAspectKind.options,
                                             selection: aspectValueBinding)
                    }
                }
                HStack(spacing: 8) {
                    Text("단속")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(DriveTheme.textTertiary)
                        .frame(width: 38, alignment: .leading)
                    GuideEditorSegmented(options: CameraAlertKind.allCases.map { (value: $0.rawValue, label: $0.label) },
                                         selection: cameraKindBinding)
                }
                if confirmedTarget == .assistedDriving {
                    HStack(spacing: 8) {
                        Text("배지 크기")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(DriveTheme.textTertiary)
                        Slider(value: $assistedScale,
                               in: AssistedDrivingBadgeMetrics.scaleRange,
                               step: 0.05)
                        Text("\(Int((AssistedDrivingBadgeMetrics.clampScale(assistedScale) * 100).rounded()))%")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                HStack(spacing: 12) {
                    Button("이 아이콘 기본값으로") { resetConfirmedTarget() }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(confirmedTarget == nil ? DriveTheme.textTertiary : DriveTheme.textSecondary)
                        .disabled(confirmedTarget == nil)
                        .buttonStyle(.plain)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { controlsCollapsed = true }
                    } label: {
                        Label("막대 접기", systemImage: "chevron.up")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DriveTheme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 8)
                    Button("완료") { dismiss() }
                        .font(.system(size: 14, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(DriveTheme.blue)
                        .clipShape(Capsule())
                        .buttonStyle(.plain)
                }
                Text(controlHint)
                    .font(.system(size: 11))
                    .foregroundStyle(DriveTheme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(DriveTheme.card.opacity(0.97))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.4), radius: 12, x: 0, y: 4)
            .padding(.horizontal, 12)
            .padding(.top, controlBarAtBottom ? 0 : 8)
            .padding(.bottom, controlBarAtBottom ? 8 : 0)
        }
    }
}

/// 편집기 상단 컨트롤 바의 작은 세그먼트.
private struct GuideEditorSegmented: View {
    let options: [(value: String, label: String)]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { selection = option.value }
                } label: {
                    Text(option.label)
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .foregroundStyle(selection == option.value ? Color.white : DriveTheme.textSecondary)
                        .background(selection == option.value ? DriveTheme.blue : DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 배경: 실제 계기판과 같은 레이아웃의 정적 목업

/// DashboardView의 계기판 구성(TBT 배너·속도 표시·배터리·구간 카드)을
/// 샘플 값으로 그대로 재현한 배경. 터치는 받지 않는다.
private struct GuideEditorDashboardBackdrop: View {
    var body: some View {
        // 0.7.141: 실사용 대시보드(DashboardView.dashboardContent)와 같은 공용 뷰·같은 치수·
        // 같은 간격으로 그린다. 두 화면이 따로 놀지 않도록 여기서는 새로 그리지 않고 공용
        // 컴포넌트(DashboardChrome.swift)만 조합한다.
        VStack(spacing: DashboardMetrics.sectionSpacing) {
            // 0.8.25: 실사용과 같이 맨 윗줄 상태줄을 없애고 TBT 카드를 맨 위로 올린다.
            // 없앤 상태줄 높이(24pt)만큼을 카드 아래에 그대로 둬서, 게이지와 그 게이지 기준으로
            // 잡는 단속 아이콘·Assisted Driving 배치의 편집기 좌표가 실사용과 1pt도 어긋나지 않는다.
            destinationCard
                .frame(height: DashboardMetrics.destinationSlotHeight, alignment: .top)
            DashboardStatusLineSpacer()
            VStack(spacing: DashboardMetrics.sectionSpacing) {
                gauge
                batteryRow
                tripSummaryCard
                footer
            }
        }
        .padding(.horizontal, DashboardMetrics.horizontalPadding)
        .padding(.top, DashboardMetrics.topPadding)
        .padding(.bottom, DashboardMetrics.bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DriveTheme.background)
        .allowsHitTesting(false)
    }

    private var destinationCard: some View {
        // 샘플 값. 실제 주행 카드와 같은 공용 카드라 거리 글자·안내 줄 수·그다음 안내 유무가
        // 달라도 파란 영역 150pt·하단 바 46pt가 고정되어 아래 배치가 1pt도 변하지 않는다.
        DashboardDestinationCardView(
            nextSymbol: "arrow.turn.up.left",
            nextDistanceText: "120 m",
            nextGuidance: "좌회전",
            secondSymbol: "arrow.up",
            secondDistanceText: "350 m",
            secondGuidance: "직진",
            destinationName: "강남역",
            detailLabel: "상세",
            summaryText: "14:32 도착 · 8.4 km")
    }

    private var gauge: some View {
        ZStack {
            // 실제 계기판처럼 투명 바탕으로 정사각 프레임을 채운다(단속 아이콘 기준 영역 유지).
            Color.clear
            DashboardSpeedCluster(highlightedGear: "D", speedText: "120", speedColor: Color.white)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: GuideEditorSpeedBottomKey.self,
                            value: proxy.frame(in: .named(GuideLayoutEditorSpace.name)).maxY)
                    }
                )
        }
        .aspectRatio(1, contentMode: .fit)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: GuideEditorGaugeFrameKey.self,
                                       value: proxy.frame(in: .named(GuideLayoutEditorSpace.name)))
            }
        )
        .padding(.horizontal, 38)
    }

    private var batteryRow: some View {
        DashboardBatteryRowView(percent: 78, rangeKm: 312)
    }

    private var tripSummaryCard: some View {
        DashboardTripSummaryCardView(distanceText: "12.4 km",
                                     durationText: "00:18",
                                     odometerText: "167,610")
    }

    private var footer: some View {
        Text("배치 편집 화면이에요. 아래 막대를 접으면 화면 맨 아래까지 옮길 수 있어요.")
            .font(.system(size: 12))
            .foregroundStyle(DriveTheme.textTertiary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

private struct GuideEditorTabBar: View {
    var body: some View {
        HStack(spacing: 0) {
            tabItem("주행", icon: "car.fill", selected: true)
            tabItem("목적지", icon: "location.north.fill", selected: false)
            tabItem("주행기록", icon: "list.bullet", selected: false)
            tabItem("설정", icon: "key.fill", selected: false)
        }
        .padding(.top, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.55))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
        .allowsHitTesting(false)
    }

    private func tabItem(_ title: String, icon: String, selected: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
            Text(title)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(selected ? DriveTheme.blue : DriveTheme.textTertiary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
