import Foundation
import SwiftUI

// MARK: - 주행기록 데이터 모델
//
// 차량 BLE로 기록한 주행 구간(기어 P → D/R → P)을 날짜별로 모아 보여 준다.
// 구간 이름은 전송 기록·집/회사 좌표로 추정해 채우고, 좌표만 남은 구간은
// 화면에서 후보를 골라 채울 수 있다(자동 확정은 하지 않는다).
// 보관은 이번 달을 포함한 최근 3개월만 한다. 그보다 오래된 구간은 자동 삭제된다.

struct TripHistoryLeg: Identifiable, Codable, Equatable {
    var id = UUID()
    var vehicleName: String = "모델Y"
    var startAt: Date
    var endAt: Date
    var fromName: String
    var toName: String
    var fromLatitude: Double?
    var fromLongitude: Double?
    var toLatitude: Double?
    var toLongitude: Double?
    var distanceKm: Double
    var userEdited: Bool = false
    var mergedGroupId: UUID?

    var dateKey: String { TripHistoryStore.dateKey(for: startAt) }
}

private struct TripHistoryState: Codable {
    var legs: [TripHistoryLeg] = []
}

// MARK: - 저장소와 로직

@MainActor
final class TripHistoryStore: ObservableObject {
    @Published var legs: [TripHistoryLeg] = []
    @Published var statusText: String = ""

    private let stateURL: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        stateURL = documents.appendingPathComponent("trip-history-state.json")
        load()
    }

    // MARK: 날짜/이름 유틸

    /// 0.7.185: 구간마다 DateFormatter를 새로 만들지 않고 재사용한다.
    /// nonisolated라 백그라운드에서도 불릴 수 있어 락으로 보호한다(HighwayRestService 패턴).
    nonisolated private static let dateKeyLock = NSLock()
    nonisolated private static let dateKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    nonisolated static func dateKey(for date: Date) -> String {
        dateKeyLock.lock()
        defer { dateKeyLock.unlock() }
        return dateKeyFormatter.string(from: date)
    }

    /// dateKey("yyyy-MM-dd")를 다시 날짜로 되돌린다. 같은 포매터를 락으로 보호해 재사용한다(0.7.185).
    nonisolated static func date(fromDateKey dateKey: String) -> Date? {
        dateKeyLock.lock()
        defer { dateKeyLock.unlock() }
        return dateKeyFormatter.date(from: dateKey)
    }

    static func monthKey(year: Int, month: Int) -> String {
        String(format: "%04d-%02d", year, month)
    }

    // MARK: 보관 기간 (최근 3개월)

    /// 보관 개월 수. 이번 달을 포함해 최근 3개월만 남긴다.
    static let retentionMonths = 3

    /// 보관 시작 시각. 이번 달 1일에서 (보관 개월 수 - 1)개월을 거슬러 간 달의 1일 00:00(한국 시간).
    /// 예: 2026년 12월이면 2026-10-01 00:00 이후 구간만 보관한다.
    static func retentionCutoff(now: Date = Date()) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        let startOfMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        return calendar.date(byAdding: .month, value: -(retentionMonths - 1), to: startOfMonth) ?? startOfMonth
    }

    /// 보관 기간이 지난 구간을 지운다. 지운 개수를 돌려준다. 저장은 호출한 쪽에서 한다.
    @discardableResult
    func pruneExpired(now: Date = Date()) -> Int {
        let cutoff = Self.retentionCutoff(now: now)
        let before = legs.count
        legs.removeAll { $0.startAt < cutoff }
        return before - legs.count
    }

    nonisolated static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let earth = 6371000.0
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return earth * 2 * atan2(sqrt(a), sqrt(1 - a))
    }

    /// "위도, 경도" 형태의 좌표 문자열이면 좌표로 읽는다.
    nonisolated static func parseCoordinate(_ text: String) -> (lat: Double, lon: Double)? {
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]),
              (33...39).contains(lat), (124...132).contains(lon) else { return nil }
        return (lat, lon)
    }

    private func load() {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(TripHistoryState.self, from: data) else { return }
        legs = state.legs
        // 앱을 켤 때 보관 기간이 지난 구간을 지우고, 지웠으면 파일에도 반영한다.
        if pruneExpired() > 0 { save() }
    }

    func save() {
        let state = TripHistoryState(legs: legs)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    // MARK: 자체 기록 구간 동기화 + 전송 기록 이름 연결

    /// 앱이 기록한 구간을 주행기록으로 가져온다.
    /// 중복 구간(같은 날짜, 시작 2분 이내, 거리 0.2km 이내)은 건너뛴다.
    @discardableResult
    func sync(appLegs: [TripLeg], sends: [SendRecord],
              home: DestinationPlace?, company: DestinationPlace?) -> Int {
        let cutoff = Self.retentionCutoff()
        var added = 0
        for appLeg in appLegs.sorted(by: { $0.startAt < $1.startAt }) {
            // 보관 기간이 지난 구간은 다시 가져오지 않는다.
            if appLeg.startAt < cutoff { continue }
            let duplicate = legs.contains { leg in
                leg.dateKey == Self.dateKey(for: appLeg.startAt)
                    && abs(leg.startAt.timeIntervalSince(appLeg.startAt)) <= 120
                    && abs(leg.distanceKm - appLeg.distanceKm) <= 0.2
            }
            if duplicate { continue }
            let fromName = resolveName(latitude: appLeg.startLatitude, longitude: appLeg.startLongitude,
                                       sends: sends, home: home, company: company)
            let toName = resolveName(latitude: appLeg.endLatitude, longitude: appLeg.endLongitude,
                                     sends: sends, home: home, company: company)
            legs.append(TripHistoryLeg(
                vehicleName: appLeg.vehicleName,
                startAt: appLeg.startAt, endAt: appLeg.endAt,
                fromName: fromName, toName: toName,
                fromLatitude: appLeg.startLatitude, fromLongitude: appLeg.startLongitude,
                toLatitude: appLeg.endLatitude, toLongitude: appLeg.endLongitude,
                distanceKm: appLeg.distanceKm))
            added += 1
        }
        legs.sort { $0.startAt < $1.startAt }
        // 동기화할 때마다(주행기록 탭을 열 때마다) 만료 구간도 함께 정리한다.
        pruneExpired()
        linkNames(sends: sends, home: home, company: company)
        save()
        return added
    }

    private func resolveName(latitude: Double?, longitude: Double?,
                             sends: [SendRecord],
                             home: DestinationPlace?, company: DestinationPlace?) -> String {
        guard let latitude, let longitude else { return "위치 미상" }
        if let home, Self.distanceMeters(lat1: latitude, lon1: longitude,
                                         lat2: home.latitude, lon2: home.longitude) <= 1500 {
            return "집"
        }
        if let company, Self.distanceMeters(lat1: latitude, lon1: longitude,
                                            lat2: company.latitude, lon2: company.longitude) <= 1500 {
            return "회사"
        }
        // 전송 기록 중 가장 가까운 도착지 이름
        var best: (name: String, meters: Double)?
        for send in sends {
            let meters = Self.distanceMeters(lat1: latitude, lon1: longitude,
                                             lat2: send.latitude, lon2: send.longitude)
            if meters <= 2000, best == nil || meters < best!.meters {
                best = (send.placeName, meters)
            }
        }
        if let best { return best.name }
        return String(format: "%.2f, %.2f", latitude, longitude)
    }

    /// 좌표만 남은 구간 끝점의 이름을 전송 기록·집/회사로 채운다.
    /// 사용자가 직접 고친 구간(userEdited)은 건드리지 않는다.
    func linkNames(sends: [SendRecord],
                   home: DestinationPlace?, company: DestinationPlace?) {
        for index in legs.indices where !legs[index].userEdited {
            if Self.isCoordinateOnlyName(legs[index].fromName),
               let lat = legs[index].fromLatitude, let lon = legs[index].fromLongitude {
                legs[index].fromName = resolveName(latitude: lat, longitude: lon,
                                                   sends: sends, home: home, company: company)
            }
            if Self.isCoordinateOnlyName(legs[index].toName),
               let lat = legs[index].toLatitude, let lon = legs[index].toLongitude {
                legs[index].toName = resolveName(latitude: lat, longitude: lon,
                                                 sends: sends, home: home, company: company)
            }
        }
    }

    nonisolated static func isCoordinateOnlyName(_ name: String) -> Bool {
        name.trimmingCharacters(in: .whitespaces) == "위치 미상"
            || parseCoordinate(name) != nil
    }

    // MARK: 구간 편집

    func updateLeg(_ leg: TripHistoryLeg) {
        guard let index = legs.firstIndex(where: { $0.id == leg.id }) else { return }
        var edited = leg
        edited.userEdited = true
        legs[index] = edited
        save()
    }

    func deleteLeg(id: UUID) {
        legs.removeAll { $0.id == id }
        save()
    }

    /// 기록기에서 지운 구간과 같은 구간(시작 2분 이내·거리 0.2km 이내)을 함께 지운다.
    func removeLegs(matching appLegs: [TripLeg]) {
        guard !appLegs.isEmpty else { return }
        legs.removeAll { leg in
            appLegs.contains { appLeg in
                leg.dateKey == Self.dateKey(for: appLeg.startAt)
                    && abs(leg.startAt.timeIntervalSince(appLeg.startAt)) <= 120
                    && abs(leg.distanceKm - appLeg.distanceKm) <= 0.2
            }
        }
        save()
    }

    /// 중간 정차로 쪼개진 구간들을 하나로 합친다. 요약에서 한 구간으로 취급한다.
    func mergeLegs(ids: Set<UUID>) {
        guard ids.count >= 2 else { return }
        let groupId = UUID()
        for index in legs.indices where ids.contains(legs[index].id) {
            legs[index].mergedGroupId = groupId
        }
        save()
    }

    func unmergeLeg(id: UUID) {
        guard let groupId = legs.first(where: { $0.id == id })?.mergedGroupId else { return }
        for index in legs.indices where legs[index].mergedGroupId == groupId {
            legs[index].mergedGroupId = nil
        }
        save()
    }

    /// 합친 구간을 하나로 접은 목록. 요약 숫자용.
    func effectiveLegs(_ source: [TripHistoryLeg]) -> [TripHistoryLeg] {
        var result: [TripHistoryLeg] = []
        var seenGroups = Set<UUID>()
        for leg in source.sorted(by: { $0.startAt < $1.startAt }) {
            guard let groupId = leg.mergedGroupId else {
                result.append(leg)
                continue
            }
            if seenGroups.contains(groupId) { continue }
            seenGroups.insert(groupId)
            let group = source.filter { $0.mergedGroupId == groupId }
                .sorted { $0.startAt < $1.startAt }
            guard let first = group.first, let last = group.last else { continue }
            var merged = first
            merged.endAt = last.endAt
            merged.toName = last.toName
            merged.toLatitude = last.toLatitude
            merged.toLongitude = last.toLongitude
            merged.distanceKm = group.reduce(0) { $0 + $1.distanceKm }
            result.append(merged)
        }
        return result.sorted { $0.startAt < $1.startAt }
    }

    func legs(year: Int, month: Int) -> [TripHistoryLeg] {
        let prefix = Self.monthKey(year: year, month: month)
        let cutoff = Self.retentionCutoff()
        return legs.filter { $0.dateKey.hasPrefix(prefix) && $0.startAt >= cutoff }
            .sorted { $0.startAt < $1.startAt }
    }
}

// MARK: - 주행기록 탭 (월 요약 · 날짜별 구간)

struct TripHistoryView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var coordinateAddresses: [String: String] = [:]
    private var store: TripHistoryStore { model.tripHistory }
    @State private var year: Int
    @State private var month: Int
    @State private var mergeSelection: Set<UUID> = []
    @State private var expandedLegs: Set<UUID> = []
    /// 주행기록 섹션 접기/펴기. 화면에 들어오면 접힌 상태로 시작한다.
    @State private var tripsExpanded = false

    /// 0.7.185: 날짜 머리말·시각 표시마다 DateFormatter를 새로 만들지 않고 재사용한다.
    private static let dayTitleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "M월 d일 (E)"
        return formatter
    }()
    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private struct LegDay: Identifiable {
        var id: String { dateKey }
        let dateKey: String
        let legs: [TripHistoryLeg]
    }

    init() {
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        _year = State(initialValue: calendar.component(.year, from: now))
        _month = State(initialValue: calendar.component(.month, from: now))
    }

    private var monthLegs: [TripHistoryLeg] { store.legs(year: year, month: month) }
    /// 합쳐진 구간을 하나로 접은 목록. 요약 숫자는 이 기준으로 센다.
    private var effectiveLegs: [TripHistoryLeg] { store.effectiveLegs(monthLegs) }
    private var driveDays: Int {
        Set(effectiveLegs.map { $0.dateKey }).count
    }
    private var totalKm: Double {
        effectiveLegs.reduce(0) { $0 + $1.distanceKm }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    monthBar
                    recordSection
                    statusMessage
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 30)
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) { mergeBar }
            .onAppear { refresh() }
        }
        .environment(\.colorScheme, .dark)
    }

    private func refresh() {
        let added = store.sync(appLegs: model.legs, sends: model.userSendRecords,
                               home: model.homePlace, company: model.companyPlace)
        if added > 0 {
            store.statusText = "새 구간 \(added)개를 가져왔어요"
        }
    }

    // MARK: 머리말 · 월 이동

    private var header: some View {
        DriveScreenHeader(title: "주행기록", subtitle: "최근 3개월 주행 구간을 날짜별로 보여줘요")
    }

    private var monthBar: some View {
        HStack(spacing: 10) {
            Text("\(String(year))년 \(String(month))월")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
            Spacer(minLength: 8)
            monthSwitcher
        }
    }

    private var monthSwitcher: some View {
        HStack(spacing: 18) {
            Button { moveMonth(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { moveMonth(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func moveMonth(_ delta: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        guard let current = calendar.date(from: DateComponents(year: year, month: month)),
              let moved = calendar.date(byAdding: .month, value: delta, to: current) else { return }
        // 보관 범위(이번 달 포함 최근 3개월) 밖으로는 이동하지 않는다.
        let cutoff = TripHistoryStore.retentionCutoff()
        let now = Date()
        let startOfNow = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        guard moved >= cutoff, moved <= startOfNow else { return }
        year = calendar.component(.year, from: moved)
        month = calendar.component(.month, from: moved)
        mergeSelection = []
        expandedLegs = []
    }

    // MARK: 주행기록 (원본 구간)

    private var recordSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            collapsibleSectionHeader(
                "주행기록",
                subtitle: "기록한 모든 구간",
                summary: "\(monthLegs.count)건 · \(String(format: "%.1f km", totalKm)) · \(driveDays)일",
                isExpanded: tripsExpanded
            ) {
                withAnimation(.easeInOut(duration: 0.2)) { tripsExpanded.toggle() }
            }
            if tripsExpanded {
                HStack(spacing: 8) {
                    DriveStatTile(value: "\(monthLegs.count)건", label: "전체 구간")
                    DriveStatTile(value: String(format: "%.1f km", totalKm), label: "총 주행거리")
                    DriveStatTile(value: "\(driveDays)일", label: "운행 일수")
                }
                legList
            }
        }
    }

    /// 접고 펼 수 있는 섹션 머리말. 접혀 있을 때는 건수·요약을 보여 주고, 탭하면 펼쳐진다.
    private func collapsibleSectionHeader(_ title: String, subtitle: String,
                                          summary: String, isExpanded: Bool,
                                          onToggle: @escaping () -> Void) -> some View {
        Button(action: onToggle) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(DriveTheme.textPrimary)
                    Text(isExpanded ? subtitle : summary)
                        .font(.system(size: isExpanded ? 12 : 13,
                                      weight: isExpanded ? .regular : .semibold))
                        .foregroundStyle(isExpanded ? DriveTheme.textSecondary : DriveTheme.blue)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.textTertiary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .frame(width: 32, height: 32)
                    .background(DriveTheme.card)
                    .clipShape(Circle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 날짜별 주행 구간

    private var dayGroups: [LegDay] {
        let sorted = monthLegs.sorted { $0.startAt > $1.startAt }
        var keys: [String] = []
        var map: [String: [TripHistoryLeg]] = [:]
        for leg in sorted {
            if map[leg.dateKey] == nil {
                keys.append(leg.dateKey)
                map[leg.dateKey] = []
            }
            map[leg.dateKey]?.append(leg)
        }
        return keys.map { LegDay(dateKey: $0, legs: map[$0] ?? []) }
    }

    @ViewBuilder
    private var legList: some View {
        if monthLegs.isEmpty {
            DriveCard(spacing: 6) {
                Text("이 달 주행기록이 없어요")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Text("주행 탭에서 기록을 시작하면 기어 P → D/R 구간이 자동으로 주행기록에 쌓여요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
        } else {
            // 이 달 주행구간 목록은 약 5개 항목 높이만 보이고, 나머지는 이 영역 안에서 스크롤한다.
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(dayGroups) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(dayTitle(group.dateKey))
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(DriveTheme.textPrimary)
                            ForEach(group.legs) { leg in
                                legCard(leg)
                            }
                        }
                    }
                }
                .padding(.trailing, 2)
                .padding(.bottom, 4)
            }
            .frame(height: 360)
        }
    }

    private func dayTitle(_ dateKey: String) -> String {
        guard let date = TripHistoryStore.date(fromDateKey: dateKey) else { return dateKey }
        return Self.dayTitleFormatter.string(from: date)
    }

    private func legCard(_ leg: TripHistoryLeg) -> some View {
        let expanded = expandedLegs.contains(leg.id)
        let mergeSelected = mergeSelection.contains(leg.id)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    Text("\(leg.fromName) → \(leg.toName)")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .lineLimit(expanded ? 3 : 1)
                    Spacer(minLength: 6)
                    Text(String(format: "%.1f km", leg.distanceKm))
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .lineLimit(1)
                }
                Text(legDetail(leg))
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .lineLimit(2)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expanded {
                        expandedLegs.remove(leg.id)
                    } else {
                        expandedLegs.insert(leg.id)
                    }
                }
            }
            if needsCoordinateHelp(leg) {
                coordinateHelp(leg)
            }
            if expanded {
                legControls(leg)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(mergeSelected ? DriveTheme.blue : Color.clear, lineWidth: 1.5)
        )
    }

    private func legDetail(_ leg: TripHistoryLeg) -> String {
        var parts = ["\(clockText(leg.startAt)) 출발", "\(clockText(leg.endAt)) 도착"]
        if leg.mergedGroupId != nil { parts.append("합쳐진 구간") }
        return parts.joined(separator: " · ")
    }

    private func clockText(_ date: Date) -> String {
        Self.clockFormatter.string(from: date)
    }

    // MARK: 좌표 구간 추정 · 카카오맵 경로
    // 출발/도착 중 한곳이라도 좌표만 있으면 1km 안의 전송 기록·기존 구간·집/회사에서
    // 추정 장소를 보여주고(자동 확정은 안 함, 탭하면 채움), 카카오맵 경로 보기를 제공한다.

    private struct CoordinateEndpoint {
        let isDeparture: Bool
        let name: String
        let latitude: Double?
        let longitude: Double?
        var label: String { isDeparture ? "출발지" : "도착지" }
    }

    private func isCoordinateOnlyName(_ name: String) -> Bool {
        TripHistoryStore.isCoordinateOnlyName(name)
    }

    private func endpointCoordinate(name: String, latitude: Double?,
                                    longitude: Double?) -> (lat: Double, lon: Double)? {
        if let latitude, let longitude { return (latitude, longitude) }
        return TripHistoryStore.parseCoordinate(name)
    }

    private func coordinateEndpoints(_ leg: TripHistoryLeg) -> [CoordinateEndpoint] {
        var endpoints: [CoordinateEndpoint] = []
        if isCoordinateOnlyName(leg.fromName) {
            let coord = endpointCoordinate(name: leg.fromName,
                                           latitude: leg.fromLatitude, longitude: leg.fromLongitude)
            endpoints.append(CoordinateEndpoint(isDeparture: true, name: leg.fromName,
                                                latitude: coord?.lat, longitude: coord?.lon))
        }
        if isCoordinateOnlyName(leg.toName) {
            let coord = endpointCoordinate(name: leg.toName,
                                           latitude: leg.toLatitude, longitude: leg.toLongitude)
            endpoints.append(CoordinateEndpoint(isDeparture: false, name: leg.toName,
                                                latitude: coord?.lat, longitude: coord?.lon))
        }
        return endpoints
    }

    private func needsCoordinateHelp(_ leg: TripHistoryLeg) -> Bool {
        !coordinateEndpoints(leg).isEmpty
    }

    /// 1km 안의 알려진 장소 후보. 전송 기록, 기존 구간의 이름, 집/회사에서 모은다.
    private func estimateCandidates(_ endpoint: CoordinateEndpoint) -> [(name: String, meters: Double)] {
        guard let lat = endpoint.latitude, let lon = endpoint.longitude else { return [] }
        var best: [String: Double] = [:]
        func add(name: String, latitude: Double?, longitude: Double?) {
            guard let latitude, let longitude else { return }
            guard !name.isEmpty, !isCoordinateOnlyName(name) else { return }
            let meters = TripHistoryStore.distanceMeters(lat1: lat, lon1: lon,
                                                         lat2: latitude, lon2: longitude)
            guard meters <= 1000 else { return }
            if best[name] == nil || meters < best[name]! { best[name] = meters }
        }
        // 차에서 자동 수신한 목적지(isCarAuto)는 사용자가 보낸 기록이 아니므로 뺀다(0.8.9).
        for send in model.userSendRecords {
            add(name: send.placeName, latitude: send.latitude, longitude: send.longitude)
        }
        if let home = model.homePlace {
            add(name: "집", latitude: home.latitude, longitude: home.longitude)
        }
        if let company = model.companyPlace {
            add(name: "회사", latitude: company.latitude, longitude: company.longitude)
        }
        for other in store.legs {
            add(name: other.fromName, latitude: other.fromLatitude, longitude: other.fromLongitude)
            add(name: other.toName, latitude: other.toLatitude, longitude: other.toLongitude)
        }
        return best.map { (name: $0.key, meters: $0.value) }
            .sorted { $0.meters < $1.meters }
            .prefix(3)
            .map { $0 }
    }

    private func fillEstimate(_ leg: TripHistoryLeg, endpoint: CoordinateEndpoint, name: String) {
        var edited = leg
        if endpoint.isDeparture {
            edited.fromName = name
        } else {
            edited.toName = name
        }
        store.updateLeg(edited)
    }

    private func addressKey(_ leg: TripHistoryLeg, _ endpoint: CoordinateEndpoint) -> String {
        "\(leg.id.uuidString)-\(endpoint.isDeparture ? "from" : "to")"
    }

    private func loadCoordinateAddresses(_ leg: TripHistoryLeg) async {
        guard !model.kakaoKey.isEmpty else { return }
        for endpoint in coordinateEndpoints(leg) {
            let key = addressKey(leg, endpoint)
            guard coordinateAddresses[key] == nil,
                  let lat = endpoint.latitude, let lon = endpoint.longitude else { continue }
            if let address = try? await KakaoPlaceSearch.reverseAddress(
                latitude: lat, longitude: lon, apiKey: model.kakaoKey) {
                coordinateAddresses[key] = address
            }
        }
    }

    @ViewBuilder
    private func coordinateHelp(_ leg: TripHistoryLeg) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(coordinateEndpoints(leg), id: \.isDeparture) { endpoint in
                let candidates = estimateCandidates(endpoint)
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(endpoint.label) 좌표로 기록됨")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DriveTheme.textSecondary)
                    if candidates.isEmpty {
                        Text("1km 안에 추정할 만한 장소가 없어요")
                            .font(.system(size: 12))
                            .foregroundStyle(DriveTheme.textTertiary)
                    } else {
                        ForEach(candidates, id: \.name) { candidate in
                            Button {
                                fillEstimate(leg, endpoint: endpoint, name: candidate.name)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "mappin.and.ellipse")
                                        .font(.system(size: 12, weight: .bold))
                                    Text("\(candidate.name) 근처로 추정 · \(Int(candidate.meters.rounded()))m")
                                        .font(.system(size: 13, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text("채우기")
                                        .font(.system(size: 12, weight: .bold))
                                }
                                .foregroundStyle(DriveTheme.blue)
                                .padding(.horizontal, 10)
                                .frame(height: 36)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(DriveTheme.card)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if let address = coordinateAddresses[addressKey(leg, endpoint)] {
                        Text("주소: \(address)")
                            .font(.system(size: 12))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .lineLimit(2)
                    }
                }
            }
            Button {
                openKakaoRoute(leg)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "map")
                        .font(.system(size: 13, weight: .bold))
                    Text("카카오맵에서 경로 보기")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(DriveTheme.blue)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DriveTheme.cardRaised)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: leg.id) { await loadCoordinateAddresses(leg) }
    }

    /// 이름만 있는 쪽은 카카오 검색으로 좌표를 찾아 양쪽 다 좌표로 경로를 연다.
    private func resolvedCoordinate(name: String, latitude: Double?, longitude: Double?,
                                    near: (lat: Double, lon: Double)?) async -> (lat: Double, lon: Double)? {
        if let coord = endpointCoordinate(name: name, latitude: latitude, longitude: longitude) {
            return coord
        }
        if name == "집", let home = model.homePlace {
            return (home.latitude, home.longitude)
        }
        if name == "회사", let company = model.companyPlace {
            return (company.latitude, company.longitude)
        }
        guard !model.kakaoKey.isEmpty,
              let places = try? await KakaoPlaceSearch.search(
                keyword: name, apiKey: model.kakaoKey, near: near),
              !places.isEmpty else { return nil }
        if let near {
            let closest = places.min { a, b in
                TripHistoryStore.distanceMeters(lat1: near.lat, lon1: near.lon,
                                                lat2: a.latitude, lon2: a.longitude)
                    < TripHistoryStore.distanceMeters(lat1: near.lat, lon1: near.lon,
                                                      lat2: b.latitude, lon2: b.longitude)
            }
            if let closest { return (closest.latitude, closest.longitude) }
        }
        return (places[0].latitude, places[0].longitude)
    }

    private func openKakaoRoute(_ leg: TripHistoryLeg) {
        Task {
            let fromKnown = endpointCoordinate(name: leg.fromName,
                                               latitude: leg.fromLatitude, longitude: leg.fromLongitude)
            let toKnown = endpointCoordinate(name: leg.toName,
                                             latitude: leg.toLatitude, longitude: leg.toLongitude)
            guard let from = await resolvedCoordinate(name: leg.fromName,
                                                      latitude: leg.fromLatitude,
                                                      longitude: leg.fromLongitude,
                                                      near: toKnown),
                  let to = await resolvedCoordinate(name: leg.toName,
                                                    latitude: leg.toLatitude,
                                                    longitude: leg.toLongitude,
                                                    near: fromKnown) else {
                store.statusText = "경로 좌표를 찾지 못했어요. 카카오 키를 확인하세요"
                return
            }
            let fromText = String(format: "%.6f,%.6f", from.lat, from.lon)
            let toText = String(format: "%.6f,%.6f", to.lat, to.lon)
            if let appURL = URL(string: "kakaomap://route?sp=\(fromText)&ep=\(toText)&by=CAR") {
                openURL(appURL) { accepted in
                    if !accepted {
                        let fromName = isCoordinateOnlyName(leg.fromName) ? "출발지" : leg.fromName
                        let toName = isCoordinateOnlyName(leg.toName) ? "목적지" : leg.toName
                        let encodedFrom = fromName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fromName
                        let encodedTo = toName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? toName
                        if let webURL = URL(string: "https://map.kakao.com/link/from/\(encodedFrom),\(fromText)/to/\(encodedTo),\(toText)") {
                            openURL(webURL)
                        }
                    }
                }
            }
        }
    }

    // MARK: 구간 수정

    @ViewBuilder
    private func legControls(_ leg: TripHistoryLeg) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("출발지", text: fromNameBinding(leg))
                .autocorrectionDisabled()
                .driveField()
            TextField("도착지", text: toNameBinding(leg))
                .autocorrectionDisabled()
                .driveField()
            HStack(spacing: 8) {
                Button {
                    toggleMerge(leg)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mergeSelection.contains(leg.id)
                              ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 12, weight: .bold))
                        Text(mergeSelection.contains(leg.id) ? "합치기 선택됨" : "합치기 선택")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(mergeSelection.contains(leg.id)
                                     ? DriveTheme.blue : DriveTheme.textSecondary)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                if leg.mergedGroupId != nil {
                    Button {
                        store.unmergeLeg(id: leg.id)
                    } label: {
                        Text("합치기 취소")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DriveTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    store.deleteLeg(id: leg.id)
                    mergeSelection.remove(leg.id)
                } label: {
                    Text("구간 삭제")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DriveTheme.red)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 2)
    }

    private func toggleMerge(_ leg: TripHistoryLeg) {
        withAnimation(.easeInOut(duration: 0.15)) {
            if mergeSelection.contains(leg.id) {
                mergeSelection.remove(leg.id)
            } else {
                mergeSelection.insert(leg.id)
            }
        }
    }

    @ViewBuilder
    private var mergeBar: some View {
        if mergeSelection.count >= 2 {
            HStack(spacing: 12) {
                Text("구간 \(mergeSelection.count)개 선택")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Button("선택 해제") {
                    withAnimation { mergeSelection = [] }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DriveTheme.textSecondary)
                .buttonStyle(.plain)
                Button {
                    store.mergeLegs(ids: mergeSelection)
                    mergeSelection = []
                } label: {
                    Text("합치기")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .background(DriveTheme.blue)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(DriveTheme.cardRaised)
            .overlay(alignment: .top) {
                Rectangle().fill(DriveTheme.stroke).frame(height: 1)
            }
        }
    }

    private func fromNameBinding(_ leg: TripHistoryLeg) -> Binding<String> {
        Binding(get: { leg.fromName }, set: { newValue in
            var edited = leg
            edited.fromName = newValue
            store.updateLeg(edited)
        })
    }

    private func toNameBinding(_ leg: TripHistoryLeg) -> Binding<String> {
        Binding(get: { leg.toName }, set: { newValue in
            var edited = leg
            edited.toName = newValue
            store.updateLeg(edited)
        })
    }

    @ViewBuilder
    private var statusMessage: some View {
        if !store.statusText.isEmpty {
            Text(store.statusText)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
