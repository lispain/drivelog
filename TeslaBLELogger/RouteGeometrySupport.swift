import Foundation

/// Provider-neutral route comparisons. Distances are to the *line segments*, not
/// nearest vertices, so differently sampled versions of the same road still match.
enum RouteGeometrySupport {
    typealias Point = (lat: Double, lon: Double, alongM: Double)

    private struct XY {
        let x: Double
        let y: Double
    }

    private struct Bounds {
        let minX: Double
        let minY: Double
        let maxX: Double
        let maxY: Double

        init(_ a: XY, _ b: XY) {
            minX = min(a.x, b.x); minY = min(a.y, b.y)
            maxX = max(a.x, b.x); maxY = max(a.y, b.y)
        }

        init(_ a: Bounds, _ b: Bounds) {
            minX = min(a.minX, b.minX); minY = min(a.minY, b.minY)
            maxX = max(a.maxX, b.maxX); maxY = max(a.maxY, b.maxY)
        }

        func lowerBoundSquared(to p: XY) -> Double {
            let dx = max(0, max(minX - p.x, p.x - maxX))
            let dy = max(0, max(minY - p.y, p.y - maxY))
            return dx * dx + dy * dy
        }
    }

    private struct Segment {
        let a: XY
        let b: XY
        var bounds: Bounds { Bounds(a, b) }
        func distanceSquared(to p: XY) -> Double {
            let dx = b.x - a.x, dy = b.y - a.y
            let lengthSquared = dx * dx + dy * dy
            let t = lengthSquared > 0
                ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
                : 0
            let x = p.x - (a.x + t * dx), y = p.y - (a.y + t * dy)
            return x * x + y * y
        }
    }

    /// Balanced bounding-volume hierarchy. Exact nearest-segment search prunes
    /// boxes farther than the best distance already found; no vertex decimation.
    private indirect enum SegmentIndex {
        case leaf(Bounds, [Segment])
        case branch(Bounds, SegmentIndex, SegmentIndex)

        var bounds: Bounds {
            switch self {
            case .leaf(let box, _), .branch(let box, _, _): return box
            }
        }

        static func make(_ segments: [Segment]) -> SegmentIndex {
            let box = segments.dropFirst().reduce(segments[0].bounds) { Bounds($0, $1.bounds) }
            if segments.count <= 8 { return .leaf(box, segments) }
            let xAxis = box.maxX - box.minX >= box.maxY - box.minY
            let sorted = segments.sorted {
                xAxis ? ($0.a.x + $0.b.x < $1.a.x + $1.b.x)
                      : ($0.a.y + $0.b.y < $1.a.y + $1.b.y)
            }
            let middle = sorted.count / 2
            return .branch(box, make(Array(sorted[..<middle])), make(Array(sorted[middle...])))
        }

        func nearestSquared(to p: XY, best: Double) -> Double {
            guard bounds.lowerBoundSquared(to: p) < best else { return best }
            switch self {
            case .leaf(_, let segments):
                return segments.reduce(best) { min($0, $1.distanceSquared(to: p)) }
            case .branch(_, let lhs, let rhs):
                let leftFirst = lhs.bounds.lowerBoundSquared(to: p) <= rhs.bounds.lowerBoundSquared(to: p)
                let first = leftFirst ? lhs : rhs
                let second = leftFirst ? rhs : lhs
                return second.nearestSquared(to: p, best: first.nearestSquared(to: p, best: best))
            }
        }
    }

    private static func valid(_ p: Point) -> Bool {
        p.lat.isFinite && p.lon.isFinite && p.alongM.isFinite
            && (-90.0...90.0).contains(p.lat) && (-180.0...180.0).contains(p.lon)
    }

    /// Local equirectangular projection is appropriate for road comparisons in Korea.
    /// Invalid geometry is not treated as a match.
    static func distances(from points: [Point], to other: [Point]) -> [Double] {
        guard let origin = other.first, valid(origin), other.allSatisfy(valid) else {
            return points.map { _ in .infinity }
        }
        let mPerLat = 111_320.0
        let mPerLon = mPerLat * max(0.01, cos(origin.lat * .pi / 180))
        func xy(_ p: Point) -> XY {
            XY(x: (p.lon - origin.lon) * mPerLon, y: (p.lat - origin.lat) * mPerLat)
        }

        let projected = other.map(xy)
        let segments: [Segment]
        if projected.count == 1 {
            segments = [Segment(a: projected[0], b: projected[0])]
        } else {
            segments = zip(projected, projected.dropFirst()).map { Segment(a: $0.0, b: $0.1) }
        }
        let index = SegmentIndex.make(segments)
        return points.map { p in
            guard valid(p) else { return .infinity }
            return sqrt(index.nearestSquared(to: xy(p), best: .infinity))
        }
    }

    /// RAM-only comparison against the selected preview, never evidence for a
    /// vehicle command. Near a line does not identify a road or lane.
    struct PreviewAdherence {
        private let origin: Point
        private let index: SegmentIndex
        init?(_ points: [Point]) {
            guard points.count >= 2, points.count <= 50_000,
                  let first = points.first, points.allSatisfy(RouteGeometrySupport.valid) else { return nil }
            origin = first
            let scale = 111_320 * max(0.01, cos(first.lat * .pi / 180))
            let xy = points.map { XY(x: ($0.lon - first.lon) * scale, y: ($0.lat - first.lat) * 111_320) }
            index = .make(zip(xy, xy.dropFirst()).map { Segment(a: $0.0, b: $0.1) })
        }
        func observation(lat: Double, lon: Double, accuracy: Double) -> String {
            guard lat.isFinite, lon.isFinite, (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon),
                  accuracy.isFinite, accuracy > 0, accuracy <= 15 else { return "미확인" }
            let scale = 111_320 * max(0.01, cos(origin.lat * .pi / 180))
            let point = XY(x: (lon - origin.lon) * scale, y: (lat - origin.lat) * 111_320)
            let distance = sqrt(index.nearestSquared(to: point, best: .infinity))
            guard distance.isFinite else { return "미확인" }
            if distance + accuracy <= 25 { return "선택 경로 근접 · 동일 도로 미확정" }
            if distance - accuracy > 60 { return "선택 경로 이탈 가능" }
            return "선택 경로 일치 미확인"
        }
    }

    /// Uniform arclength sampling (including endpoints), interpolated along the
    /// original route. Use this as query points, while keeping target vertices intact.
    static func sampled(_ points: [Point], step: Double = 60) -> [Point] {
        guard let first = points.first, let last = points.last,
              points.allSatisfy(valid), step.isFinite, step > 0,
              zip(points, points.dropFirst()).allSatisfy({ $0.0.alongM <= $0.1.alongM })
        else { return [] }
        if points.count == 1 { return points }
        let length = last.alongM - first.alongM
        guard length.isFinite, length > 0 else { return [first, last] }

        // Bound pathological input while retaining regular samples for real routes.
        let actualStep = max(step, length / 20_000)
        let count = Int((length / actualStep).rounded(.down))
        var result: [Point] = [first]
        var segment = 0
        for i in 1...max(1, count) {
            let target = first.alongM + Double(i) * actualStep
            guard target < last.alongM else { break }
            while segment + 1 < points.count - 1, points[segment + 1].alongM < target {
                segment += 1
            }
            let a = points[segment], b = points[segment + 1]
            let delta = b.alongM - a.alongM
            guard delta > 0 else { continue }
            let t = min(1, max(0, (target - a.alongM) / delta))
            result.append((lat: a.lat + t * (b.lat - a.lat),
                           lon: a.lon + t * (b.lon - a.lon), alongM: target))
        }
        result.append(last)
        return result
    }

    /// Return continuous separated runs indexed into the supplied query points.
    /// The length gate avoids pinning an isolated GNSS/provider geometry wobble.
    static func runs(points: [Point], distances: [Double],
                     minSeparation: Double = 60, minLength: Double = 100) -> [ClosedRange<Int>] {
        guard points.count == distances.count, points.count >= 2,
              minSeparation.isFinite, minLength.isFinite, minSeparation > 0, minLength > 0,
              points.allSatisfy(valid),
              zip(points, points.dropFirst()).allSatisfy({ $0.0.alongM <= $0.1.alongM })
        else { return [] }
        var result: [ClosedRange<Int>] = []
        var start: Int?
        for i in points.indices {
            if distances[i].isFinite && distances[i] >= minSeparation {
                if start == nil { start = i }
            } else if let s = start {
                if points[i - 1].alongM - points[s].alongM >= minLength { result.append(s...(i - 1)) }
                start = nil
            }
        }
        if let s = start, points[points.count - 1].alongM - points[s].alongM >= minLength {
            result.append(s...(points.count - 1))
        }
        return result
    }

    /// A reroute with an equivalent ETA can still take a different road. Check
    /// sustained lateral deviation in both directions, plus isolated large peaks.
    static func isFaithful(_ base: [Point], _ candidate: [Point]) -> Bool {
        guard base.count >= 2, candidate.count >= 2,
              let baseStart = base.first, let baseEnd = base.last,
              let candidateStart = candidate.first, let candidateEnd = candidate.last,
              baseEnd.alongM > baseStart.alongM, candidateEnd.alongM > candidateStart.alongM
        else { return false }
        func matches(_ a: [Point], _ b: [Point]) -> Bool {
            let queries = sampled(a, step: 40)
            guard queries.count >= 2 else { return false }
            let ds = distances(from: queries, to: b)
            guard ds.allSatisfy({ $0.isFinite && $0 <= 180 }) else { return false }
            return runs(points: queries, distances: ds, minSeparation: 35, minLength: 60).isEmpty
        }
        return matches(base, candidate) && matches(candidate, base)
    }

    /// Stricter same-path comparison for toll quotes from different providers.
    /// Nearest-distance shape alone can confuse reverse order and loops; compare
    /// normalized progress and reject material length/endpoint differences.
    static func orderedTollGeometryMatches(_ base: [Point], _ candidate: [Point]) -> Bool {
        guard let a0 = base.first, let a1 = base.last,
              let b0 = candidate.first, let b1 = candidate.last,
              a1.alongM > a0.alongM, b1.alongM > b0.alongM else { return false }
        let aLength = a1.alongM - a0.alongM, bLength = b1.alongM - b0.alongM
        guard abs(aLength - bLength) <= max(75, min(180, aLength * 0.005)),
              isFaithful(base, candidate) else { return false }
        let step = max(40.0, aLength / 2000)
        for p in sampled(base, step: step) {
            let fraction = (p.alongM - a0.alongM) / aLength
            guard let q = point(at: b0.alongM + fraction * bLength, in: candidate),
                  let separation = distances(from: [p], to: [q]).first, separation <= 120 else { return false }
        }
        return true
    }

    /// A synthetic pin is sent as a standalone destination, not just a via.
    /// Check the whole ordered leg and endpoint, not merely matching ETA or
    /// a section of shared line. Map evidence is not Tesla navigation proof.
    static func standaloneLegMatches(_ expected: [Point], _ actual: [Point]) -> Bool {
        guard let a = expected.first, let b = expected.last,
              let c = actual.first, let d = actual.last,
              distances(from: [a], to: [c]).first.map({ $0 <= 25 }) == true,
              distances(from: [b], to: [d]).first.map({ $0 <= 25 }) == true else { return false }
        return orderedTollGeometryMatches(expected, actual)
    }

    // MARK: - 0.8.58 단독 간선 국소 경계·via 보조 확인 (비식별 수치)

    /// 0.8.58: destination 단독 호출의 끝점이 기준 경로(출발→핀)에서 어떻게 어긋났는지 잰다.
    /// 측방(옆 차로 스냅)·길이방향(다른 노드)·진행 방향 차이와 끝점 직전 본선의 최대 이탈.
    struct EndpointSnap: Equatable {
        let totalGapM: Double
        let lateralM: Double
        let longitudinalM: Double
        let directionDeltaDegrees: Double?
        let bodyMaxDeviationM: Double
    }

    private struct PolylineProjection {
        let alongM: Double
        let distanceM: Double
    }

    /// 점을 경로선(선분)에 투영한 누적 거리와 수직 거리.
    private static func project(_ p: Point, onto path: [Point]) -> PolylineProjection? {
        guard path.count >= 2, valid(p), path.allSatisfy(valid), let origin = path.first else { return nil }
        let metersPerLat = 111_320.0
        let metersPerLon = metersPerLat * max(0.01, cos(origin.lat * .pi / 180))
        let px = (p.lon - origin.lon) * metersPerLon
        let py = (p.lat - origin.lat) * metersPerLat
        var best: (distanceSquared: Double, alongM: Double)?
        for (a, b) in zip(path, path.dropFirst()) {
            let ax = (a.lon - origin.lon) * metersPerLon, ay = (a.lat - origin.lat) * metersPerLat
            let bx = (b.lon - origin.lon) * metersPerLon, by = (b.lat - origin.lat) * metersPerLat
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            let t: Double = lengthSquared > 0
                ? min(1, max(0, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
                : 0
            let x = px - (ax + t * dx), y = py - (ay + t * dy)
            let d2 = x * x + y * y
            guard d2.isFinite else { continue }
            if best == nil || d2 < best!.distanceSquared {
                best = (d2, a.alongM + t * (b.alongM - a.alongM))
            }
        }
        guard let best else { return nil }
        return PolylineProjection(alongM: best.alongM, distanceM: sqrt(best.distanceSquared))
    }

    private static func tailBearing(_ points: [Point], spanM: Double) -> Double? {
        guard let first = points.first, let last = points.last,
              last.alongM > first.alongM, spanM.isFinite, spanM > 0 else { return nil }
        let span = min(spanM, (last.alongM - first.alongM) * 0.5)
        guard span > 0, let from = point(at: last.alongM - span, in: points) else { return nil }
        let metersPerLat = 111_320.0
        let metersPerLon = metersPerLat * max(0.01, cos(last.lat * .pi / 180))
        let dx = (last.lon - from.lon) * metersPerLon
        let dy = (last.lat - from.lat) * metersPerLat
        guard hypot(dx, dy) >= 5 else { return nil }
        let degrees = atan2(dx, dy) * 180 / .pi
        guard degrees.isFinite else { return nil }
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    static func directionDifferenceDegrees(_ a: Double, _ b: Double) -> Double {
        let difference = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(difference, 360 - difference)
    }

    /// 0.8.58: 카카오 destination 단독 호출의 끝점이 기준 경로에서 측방으로 스냅된 경계 오차인지
    /// 잴 수 있는 수치. 임계값 판정은 호출 쪽(StandaloneBoundaryPolicy)이 한다.
    static func endpointSnap(expected: [Point], actual: [Point],
                             tailM: Double = 150, bodyMarginM: Double = 150) -> EndpointSnap? {
        guard expected.count >= 2, actual.count >= 2,
              let eStart = expected.first, let eEnd = expected.last, let aEnd = actual.last,
              expected.allSatisfy(valid), actual.allSatisfy(valid),
              eEnd.alongM > eStart.alongM, aEnd.alongM > actual[0].alongM else { return nil }
        guard let projection = project(aEnd, onto: expected),
              let totalGap = distances(from: [eEnd], to: [aEnd]).first, totalGap.isFinite else { return nil }
        let delta: Double?
        if let expectedBearing = tailBearing(expected, spanM: tailM),
           let actualBearing = tailBearing(actual, spanM: tailM) {
            delta = directionDifferenceDegrees(expectedBearing, actualBearing)
        } else {
            delta = nil
        }
        // 끝점 직전의 본선(끝점 bodyMarginM 전까지)이 기준 경로에서 얼마나 벗어났는지.
        let bodyQueries = sampled(actual, step: 40).filter { $0.alongM <= aEnd.alongM - bodyMarginM }
        let bodyDistances = distances(from: bodyQueries, to: expected)
        let bodyMax = bodyQueries.isEmpty ? Double.infinity : (bodyDistances.max() ?? Double.infinity)
        return EndpointSnap(totalGapM: totalGap, lateralM: projection.distanceM,
                            longitudinalM: projection.alongM - eEnd.alongM,
                            directionDeltaDegrees: delta, bodyMaxDeviationM: bodyMax)
    }

    private static func prefixUpTo(alongM: Double, in points: [Point]) -> [Point]? {
        guard let first = points.first, let last = points.last,
              alongM.isFinite, first.alongM < alongM, alongM <= last.alongM,
              let cut = point(at: alongM, in: points) else { return nil }
        var result = points.filter { $0.alongM < alongM }
        result.append(cut)
        return result.count >= 2 ? result : nil
    }

    /// 0.8.58: 카카오 단독 간선 `via` 보조 확인.
    /// `viaRoute`는 출발→핀(waypoint)→너머 목적지 응답이다. 기준 핀(기준 경로 끝점)에 가장
    /// 가까운 지점까지의 앞부분이 expected와 같은 본선·같은 진행 방향(≤45°)인지 대조한다.
    /// 후보 선정 보조로만 쓰며 단독 간선/전체 경로 검증을 대체하지 않는다.
    static func viaApproachConfirms(expected: [Point], viaRoute: [Point], pinToleranceM: Double) -> Bool {
        guard expected.count >= 2, viaRoute.count >= 2,
              let eStart = expected.first, let eEnd = expected.last,
              pinToleranceM.isFinite, pinToleranceM > 0,
              expected.allSatisfy(valid), viaRoute.allSatisfy(valid) else { return false }
        guard let projection = project(eEnd, onto: viaRoute),
              projection.distanceM <= pinToleranceM,
              let prefix = prefixUpTo(alongM: projection.alongM, in: viaRoute),
              let prefixStart = prefix.first, let prefixEnd = prefix.last else { return false }
        let expectedLength = eEnd.alongM - eStart.alongM
        let prefixLength = prefixEnd.alongM - prefixStart.alongM
        guard expectedLength > 0, prefixLength > 100,
              abs(expectedLength - prefixLength) <= max(75, min(180, expectedLength * 0.005)),
              orderedTollGeometryMatches(expected, prefix) else { return false }
        guard let expectedBearing = tailBearing(expected, spanM: 150),
              let viaBearing = tailBearing(prefix, spanM: 150) else { return false }
        return directionDifferenceDegrees(expectedBearing, viaBearing) <= 45
    }

    /// 0.8.59: 자동 전환(단일 `destination` 전송) 교차 검증용 다른 제공자 단독 응답 확인.
    /// `expected`는 출발 노드→핀 기준 간선, `destinationRoute`는 같은 출발에서 핀만 목적지로
    /// 받은 다른 제공자(네이버) 경로다. 출발점 일치(≤25m), 핀 투영·끝점 근접(≤pinToleranceM),
    /// 같은 본선의 순서 있는 형상(길이 허용·isFaithful), 끝 방향 ≤45°를 모두 만족해야 한다.
    static func crossProviderDestinationConfirms(expected: [Point], destinationRoute: [Point],
                                                 pinToleranceM: Double) -> Bool {
        guard expected.count >= 2, destinationRoute.count >= 2,
              let eStart = expected.first, let eEnd = expected.last,
              let aStart = destinationRoute.first, let aEnd = destinationRoute.last,
              pinToleranceM.isFinite, pinToleranceM > 0,
              expected.allSatisfy(valid), destinationRoute.allSatisfy(valid) else { return false }
        guard distances(from: [eStart], to: [aStart]).first.map({ $0.isFinite && $0 <= 25 }) == true,
              let projection = project(eEnd, onto: destinationRoute),
              projection.distanceM.isFinite, projection.distanceM <= pinToleranceM,
              let endGap = distances(from: [eEnd], to: [aEnd]).first,
              endGap.isFinite, endGap <= pinToleranceM else { return false }
        let expectedLength = eEnd.alongM - eStart.alongM
        let actualLength = aEnd.alongM - aStart.alongM
        guard expectedLength > 0, actualLength > 0,
              abs(expectedLength - actualLength) <= max(75, min(180, expectedLength * 0.005)),
              orderedTollGeometryMatches(expected, destinationRoute) else { return false }
        guard let expectedBearing = tailBearing(expected, spanM: 150),
              let actualBearing = tailBearing(destinationRoute, spanM: 150) else { return false }
        return directionDifferenceDegrees(expectedBearing, actualBearing) <= 45
    }

    /// Cartographic sampling can drift gradually over a long trip. This is not
    /// sufficient by itself for a toll quote: the caller must also establish the
    /// selected provider's standard total and matched, in-order tollgate anchors.
    static func corroboratedTollGeometryMatches(_ base: [Point], _ candidate: [Point]) -> Bool {
        guard let a0 = base.first, let a1 = base.last, let b0 = candidate.first, let b1 = candidate.last,
              a1.alongM > a0.alongM, b1.alongM > b0.alongM else { return false }
        let al = a1.alongM - a0.alongM, bl = b1.alongM - b0.alongM
        let diff = abs(al - bl)
        guard diff <= max(180, min(1000, al * 0.004)),
              distances(from: [a0], to: [b0]).first.map({ $0 <= 60 }) == true,
              distances(from: [a1], to: [b1]).first.map({ $0 <= 60 }) == true,
              isFaithful(base, candidate) else { return false }
        let tolerance = min(400, 120 + diff)
        func ordered(_ a: [Point], _ b: [Point], _ al: Double, _ bl: Double) -> Bool {
            guard let start = a.first, let target = b.first else { return false }
            for p in sampled(a, step: max(40, al / 2000)) {
                let f = (p.alongM - start.alongM) / al
                guard let q = point(at: target.alongM + f * bl, in: b),
                      distances(from: [p], to: [q]).first.map({ $0 <= tolerance }) == true else { return false }
            }
            return true
        }
        return ordered(base, candidate, al, bl) && ordered(candidate, base, bl, al)
    }

    struct BranchCandidate {
        let alongM: Double
        let score: Double
        let radiusM: Double
        let requirements: [Int]
    }

    /// First cover the earliest uncovered divergence; one pin may cover multiple
    /// pairwise comparisons. Reserve spacing using actual arrival radii.
    static func selectBranchIndices(_ candidates: [BranchCandidate], orderedRequirements: [Int],
                                    cap: Int, early: Bool) -> [Int] {
        guard cap > 0 else { return [] }
        var selected: [Int] = []
        var remaining = Set(orderedRequirements)
        for id in orderedRequirements where remaining.contains(id) {
            guard selected.count < cap else { break }
            let eligible = candidates.indices.filter { i in
                let pin = candidates[i]
                return pin.requirements.contains(id) && !selected.contains { j in
                    let existing = candidates[j]
                    return abs(existing.alongM - pin.alongM) < max(180, existing.radiusM + pin.radiusM + 100)
                }
            }
            guard let best = eligible.min(by: { i, j in
                let lhs = candidates[i], rhs = candidates[j]
                let left = lhs.score + (early ? lhs.alongM * 0.012 : 0)
                let right = rhs.score + (early ? rhs.alongM * 0.012 : 0)
                return left == right ? lhs.alongM < rhs.alongM : left < right
            }) else { continue }
            selected.append(best)
            remaining.subtract(candidates[best].requirements)
        }
        return selected
    }

    /// Try removing redundant automatic pins in reverse order, but never remove
    /// the only pin covering a known alternative. Caller must revalidate geometry,
    /// duration, remaining pin proximity and applicable tolls before accepting.
    static func removableBranchIndices(_ candidates: [BranchCandidate]) -> [Int] {
        let required = Set(candidates.flatMap(\.requirements))
        return candidates.indices.reversed().filter { index in
            Set(candidates.indices.filter { $0 != index }.flatMap { candidates[$0].requirements }) == required
        }
    }

    /// Interpolate on the selected polyline, not the nearest (possibly sparse) vertex.
    /// Caller may reuse this for turn checks and candidate/previous-anchor separation.
    static func point(at alongM: Double, in points: [Point]) -> Point? {
        guard alongM.isFinite, let first = points.first, let last = points.last,
              valid(first), valid(last), first.alongM <= alongM, alongM <= last.alongM else { return nil }
        var lower = 0, upper = points.count - 1
        while upper - lower > 1 {
            let mid = lower + (upper - lower) / 2
            guard valid(points[mid]) else { return nil }
            if points[mid].alongM < alongM { lower = mid } else { upper = mid }
        }
        let a = points[lower], b = points[upper]
        guard valid(a), valid(b), a.alongM <= alongM && alongM <= b.alongM else { return nil }
        let gap = b.alongM - a.alongM
        if gap == 0 { return a }
        let t = (alongM - a.alongM) / gap
        return (a.lat + t * (b.lat - a.lat), a.lon + t * (b.lon - a.lon), alongM)
    }

    /// Partial response: retain only safe divergent pins. A returned route that
    /// misses a pin is evidence against keeping that pin; no response is not
    /// evidence of a match. A caller must label either result as unverified.
    static func partialBranchIndices(_ pins: [BranchCandidate], requeryDistances: [Double]?) -> [Int] {
        if let requeryDistances, requeryDistances.count != pins.count { return [] }
        return pins.indices.filter { i in
            let pin = pins[i]
            guard pin.alongM.isFinite, pin.radiusM.isFinite, (35...10_000).contains(pin.radiusM),
                  !pin.requirements.isEmpty else { return false }
            guard let distances = requeryDistances else { return true }
            let d = distances[i]
            return d.isFinite && d >= 0 && d <= min(25, pin.radiusM / 2)
        }
    }

    struct PartialSummary {
        let requirements: Int
        let count: Int
        let proximityChecked: Bool
    }

    /// Prefer concrete pin-proximity evidence, then broader coverage. More pins
    /// can add constraints but only where they were independently geometry-safe.
    static func prefersPartial(_ lhs: PartialSummary, to rhs: PartialSummary) -> Bool {
        if lhs.proximityChecked != rhs.proximityChecked { return lhs.proximityChecked }
        if lhs.requirements != rhs.requirements { return lhs.requirements > rhs.requirements }
        return lhs.count > rhs.count
    }

    /// Branch pins must remain active until the location is actually inside
    /// their exclusive corridor, with allowance for measured location accuracy.
    static func branchSwitchRadius(separationM: Double, maximumM: Double = 90,
                                   minimumM: Double = 35, previousAnchorDistanceM: Double? = nil) -> Double? {
        guard separationM.isFinite, separationM > 0,
              maximumM.isFinite, minimumM.isFinite, minimumM >= 35,
              maximumM >= minimumM, maximumM <= 10_000 else { return nil }
        var radius = min(maximumM, separationM * 0.45)
        if let anchor = previousAnchorDistanceM {
            guard anchor.isFinite, anchor > 0 else { return nil }
            radius = min(radius, anchor * 0.45)
        }
        return radius >= minimumM ? radius : nil
    }

    static func branchSwitchReached(distanceM: Double, accuracyM: Double, radiusM: Double) -> Bool {
        guard distanceM.isFinite, distanceM >= 0,
              accuracyM.isFinite, accuracyM >= 0,
              radiusM.isFinite, radiusM >= 35, radiusM <= 10_000,
              accuracyM <= min(25, radiusM * 0.5) else { return false }
        return distanceM + accuracyM <= radiusM
    }
}

/// The map may show the original provider route when the auto-pin requery
/// cannot reproduce it. Pricing must use the stops that produced that map,
/// not the still-unverified stops proposed for the vehicle.
enum TollPreviewRouteBasis: Equatable {
    case original, validated
    func waypoints<Stop>(original: [Stop], merged: [Stop]) -> [Stop] {
        self == .original ? original : merged
    }
    /// Only a zero explicitly returned for the displayed route can bypass the
    /// SDK comparison: a discount cannot reduce a zero toll further.
    static func requiresSDKQuote(displayedFare: Int?) -> Bool {
        displayedFare != 0
    }

    /// Missing fare on a requery is not a quote for the original route.
    func fare(original: Int?, validated: Int?) -> Int? {
        let amount = self == .original ? original : validated
        return amount.flatMap { $0 >= 0 ? $0 : nil }
    }
}

/// Policy estimate is separate from an SDK quote and never a payment record.
/// Source: Toll Road Act enforcement decree art. 8; national expressways only,
/// 2027 rate is 20% for eligible registered EV electronic payment.
enum NationalEVTollPolicy {
    struct Gate: Equatable {
        let standardWon: Int
        let sdkEVWon: Int
        let verifiedNational: Bool
    }
    struct Estimate: Equatable {
        let currentWon: Int?
        let confirmedGateCount: Int
        let chargeCount: Int
        let suspectedOldRate: Bool
    }

    static func is2027(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar.component(.year, from: date) == 2027
    }

    static func resembles2026(standard: Int, ev: Int, at date: Date) -> Bool {
        guard is2027(date), standard >= 1_000, standard <= 10_000_000, ev >= 0, ev < standard else { return false }
        // Provider can round slightly, but don't treat any discount as evidence.
        return abs(Double(ev) - Double(standard) * 0.7) <= 10
    }

    static func gateEstimate(_ gate: Gate, at date: Date) -> Int? {
        guard is2027(date), gate.verifiedNational, gate.standardWon > 0,
              gate.standardWon <= 10_000_000, gate.sdkEVWon > 0,
              gate.sdkEVWon < gate.standardWon else { return nil }
        // A positive SDK EV adjustment consistent with the old or current national
        // rate corroborates the gate match, not eligibility alone.
        let standard = Double(gate.standardWon), electric = Double(gate.sdkEVWon)
        guard abs(electric - standard * 0.7) <= 10 || abs(electric - standard * 0.8) <= 10 else { return nil }
        return Int((standard * 0.8).rounded())
    }

    static func evaluate(standard: Int?, electric: Int, gates: [Gate], at date: Date) -> Estimate {
        let chargeGates = gates.filter { $0.standardWon > 0 || $0.sdkEVWon > 0 }
        let confirmed = chargeGates.compactMap { gateEstimate($0, at: date) }
        let suspectedOld = standard.map { resembles2026(standard: $0, ev: electric, at: date) } == true
            || chargeGates.contains { resembles2026(standard: $0.standardWon, ev: $0.sdkEVWon, at: date) }
        let valid = gates.allSatisfy { (0...10_000_000).contains($0.standardWon) && (0...10_000_000).contains($0.sdkEVWon) }
        let standardSum = valid ? gates.reduce(0) { $0 + $1.standardWon } : -1
        let electricSum = valid ? gates.reduce(0) { $0 + $1.sdkEVWon } : -1
        let complete = is2027(date) && valid && !chargeGates.isEmpty
            && confirmed.count == chargeGates.count
            && standard == standardSum && electric == electricSum
        return Estimate(currentWon: complete ? confirmed.reduce(0, +) : nil,
                        confirmedGateCount: confirmed.count, chargeCount: chargeGates.count,
                        suspectedOldRate: suspectedOld)
    }

    struct CatalogGate: Decodable {
        let name: String
        let routeNo: String
        let routeName: String
        let lat: Double
        let lon: Double
    }

    static func normalizedGateName(_ value: String) -> String {
        var s = value.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        for suffix in ["요금소", "영업소", "TG"] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count))
            break
        }
        return s
    }

    static func normalizedRoadName(_ value: String) -> String {
        var s = value.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "·" && $0 != "ㆍ" && $0 != "~" }
        // Official RDF uses direction suffix A/B after the national route name.
        if s.hasSuffix("선A") || s.hasSuffix("선B") { s.removeLast() }
        for suffix in ["고속도로", "고속국도", "선"] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count))
            break
        }
        return s
    }

    /// Require exact normalized gate name, unique nearby official coordinate
    /// AND a corroborating exact national-road name reported by the SDK.
    /// Coordinate/road type alone do not prove EV eligibility.
    static func verifiedNationalGate(name: String, roadName: String?, lat: Double, lon: Double,
                                     catalog: [CatalogGate]) -> Bool {
        let normalized = normalizedGateName(name)
        guard !normalized.isEmpty, let roadName, !normalizedRoadName(roadName).isEmpty,
              lat.isFinite, lon.isFinite, (33...39).contains(lat), (124...132).contains(lon) else { return false }
        let query: RouteGeometrySupport.Point = (lat: lat, lon: lon, alongM: 0)
        let matches = catalog.filter {
            let knownAliases: [String: Set<String>] = [
                // Explicit old/current names confirmed in the EX national route list:
                // https://www.ex.co.kr/portal/biz/highwayGuide/routeInfoN.do
                "012": ["88올림픽", "광주대구"],
                "020": ["대구포항", "새만금포항"],
                "025": ["호남", "논산천안"],
                "030": ["당진상주", "당진영덕"],
                "035": ["중부", "통영대전", "대전통영", "중부선대전통영"],
                "040": ["평택음성", "평택제천"],
                "060": ["서울춘천", "서울양양"],
                "065": ["동해", "울산포항"],
                "100": ["서울외곽순환", "수도권제1순환"],
                "451": ["중부내륙의지", "중부내륙지선"],
                "551": ["중앙지선", "중앙의지선"]
            ]
            let road = normalizedRoadName(roadName)
            let roadMatches = normalizedRoadName($0.routeName) == road ||
                knownAliases[$0.routeNo]?.contains(road) == true
            guard normalizedGateName($0.name) == normalized,
                  !$0.routeNo.isEmpty, roadMatches else { return false }
            let point: RouteGeometrySupport.Point = (lat: $0.lat, lon: $0.lon, alongM: 0)
            return RouteGeometrySupport.distances(from: [query], to: [point]).first.map { $0 <= 150 } == true
        }
        return matches.count == 1
    }
}

extension RouteGeometrySupport {
    struct RoadSpan {
        let name: String
        let startM: Double
        let endM: Double
        let highway: Bool
    }

    struct HighwayAnchorWindow: Equatable {
        let name: String
        let range: ClosedRange<Double>
        let preferLate: Bool
    }

    /// A long named motorway is a route constraint even if both map providers
    /// happen to select it. Prefer an early anchor and when needed an exit-side anchor, not
    /// fixed-distance pins across unrelated streets. Never replace manual stops.
    static func highwayAnchorWindows(roads: [RoadSpan], routeLength: Double,
                                     manualStops: [Double]) -> [HighwayAnchorWindow] {
        guard routeLength.isFinite, routeLength > 0 else { return [] }
        var corridors: [RoadSpan] = []
        var current: RoadSpan?
        for road in roads.filter({ $0.startM.isFinite && $0.endM.isFinite }).sorted(by: { $0.startM < $1.startM }) {
            guard road.startM.isFinite, road.endM.isFinite, road.startM >= 0,
                  road.endM > road.startM, road.endM <= routeLength + 50 else { continue }
            guard road.highway, !road.name.isEmpty else {
                if let current { corridors.append(current) }
                current = nil
                continue
            }
            if let prior = current, prior.name == road.name,
               road.startM <= prior.endM + 120 {
                current = RoadSpan(name: prior.name, startM: prior.startM,
                                   endM: max(prior.endM, road.endM), highway: true)
            } else {
                if let current { corridors.append(current) }
                current = road
            }
        }
        if let current { corridors.append(current) }
        return corridors.flatMap { corridor -> [HighwayAnchorWindow] in
            let length = corridor.endM - corridor.startM
            guard length >= 6000 else { return [] }
            func window(_ start: Double, _ end: Double, preferLate: Bool = false) -> HighwayAnchorWindow? {
                let low = max(1500, start)
                let high = min(routeLength - 1500, end)
                guard high - low >= 200 else { return nil }
                let range = low...high
                guard !manualStops.contains(where: { range.contains($0) }) else { return nil }
                return HighwayAnchorWindow(name: corridor.name, range: range, preferLate: preferLate)
            }
            let early = window(corridor.startM + 500, corridor.startM + min(4000, length * 0.45))
            // A distant target can allow the car to leave the motorway and
            // re-enter later. Preserve the chosen mainline near the planned
            // exit as well, when a substantial corridor actually ends before
            // the final destination. Existing pins/manual stops satisfy this.
            let exit = length >= 12_000 && corridor.endM <= routeLength - 500
                ? window(corridor.endM - 3500, corridor.endM - 500, preferLate: true) : nil
            return [early, exit].compactMap { $0 }
        }
    }
}

/// Private, bounded geometry for an already validated, automatic routing pin.
/// Only the approach corridor is stored; never used for manual/rest stops.
struct BranchHandoffCorridor: Codable, Equatable {
    struct Node: Codable, Equatable {
        let lat: Double
        let lon: Double
        let alongM: Double
        var point: RouteGeometrySupport.Point { (lat, lon, alongM) }
    }
    let pin: Node
    let runs: [[Node]]
    /// Shared motorway anchors need additional, current road-name corroboration.
    /// Distinct branches have independently compared geometry instead.
    let requiredRoadName: String?
    // Legacy saved plans decode nil: they must not silently retain close-range automation.
    var minimumAheadM: Double? = nil
    /// Set only after every selected incoming/outgoing independent map leg
    /// has been checked. Legacy 275 pins lack this proof and require replan.
    var standaloneValidated: Bool? = nil

    var isReadyForAutomaticHandoff: Bool {
        guard standaloneValidated == true, hasVerifiedMinimumLead,
              let minimum = minimumAheadM, let maximum = policyMaximumM else { return false }
        for run in runs {
            var start: Double?
            for node in run {
                let remaining = pin.alongM - node.alongM
                let direct = Self.distanceFromPin(node.point, pin: pin.point)
                if remaining >= minimum + 20, remaining <= maximum,
                   direct >= minimum + 20, direct <= maximum {
                    if start == nil { start = node.alongM }
                    if let start, node.alongM - start >= 80 { return true }
                } else { start = nil }
            }
        }
        return false
    }

    static func minimumLead(highway: Bool) -> Double { highway ? 2_000 : 1_000 }
    static func maximumLead(highway: Bool) -> Double { highway ? 5_000 : 2_000 }

    var policyMaximumM: Double? {
        guard hasVerifiedMinimumLead, let minimumAheadM else { return nil }
        return Self.maximumLead(highway: minimumAheadM == 2_000)
    }

    /// A close straight-line fix can precede a winding route's approach.
    /// This is a transient observation, never a permanent passed-window latch.
    static func isDirectlyTooClose(_ meters: Double, accuracyM: Double, minimumM: Double) -> Bool {
        meters.isFinite && meters >= 0 && accuracyM.isFinite && accuracyM > 0 && accuracyM <= 15
            && minimumM.isFinite && meters + accuracyM < minimumM
    }

    var hasVerifiedMinimumLead: Bool {
        guard let minimumAheadM, minimumAheadM == 1_000 || minimumAheadM == 2_000 else { return false }
        return runs.contains { run in
            guard let first = run.first, let last = run.last,
                  last.alongM - first.alongM >= 80 else { return false }
            return run.allSatisfy { pin.alongM - $0.alongM >= minimumAheadM }
        }
    }

    static func distanceAllowsHandoff(_ meters: Double, accuracyM: Double,
                                      minimumM: Double, maximumM: Double) -> Bool {
        meters.isFinite && accuracyM.isFinite && accuracyM > 0 && accuracyM <= 15
            && minimumM.isFinite && (minimumM == 1_000 || minimumM == 2_000)
            && maximumM.isFinite && meters - accuracyM >= minimumM
            && meters + accuracyM <= maximumM
    }

    static func distanceFromPin(_ point: RouteGeometrySupport.Point, pin: RouteGeometrySupport.Point) -> Double {
        let latitude = (point.lat + pin.lat) / 2
        return hypot((point.lon - pin.lon) * 111_320 * cos(latitude * .pi / 180),
                     (point.lat - pin.lat) * 111_320)
    }

    static func make(points: [RouteGeometrySupport.Point], eligible: [Bool],
                     pin: RouteGeometrySupport.Point, maximumAheadM: Double,
                     requiredRoadName: String? = nil, minimumAheadM: Double = 100) -> BranchHandoffCorridor? {
        guard points.count == eligible.count, maximumAheadM.isFinite, minimumAheadM.isFinite, minimumAheadM >= 100, maximumAheadM >= minimumAheadM + 120,
              pin.alongM.isFinite else { return nil }
        var runs: [[Node]] = []
        var run: [Node] = []
        func flush() {
            if let first = run.first, let last = run.last, last.alongM - first.alongM >= 80 {
                runs.append(run)
            }
            run = []
        }
        for (index, p) in points.enumerated() {
            let remain = pin.alongM - p.alongM
            guard eligible[index], remain.isFinite, remain >= minimumAheadM + (minimumAheadM >= 1000 ? 20 : 0), remain <= min(maximumAheadM, 10_000),
                  (minimumAheadM < 1000 || distanceFromPin(p, pin: pin) >= minimumAheadM + 20),
                  p.lat.isFinite, p.lon.isFinite, abs(p.lat) <= 90, abs(p.lon) <= 180 else {
                flush(); continue
            }
            // Do not accept the earlier/later traversal of a loop or a nearby
            // switchback as proof of this stop's approach.
            let lonScale = 111_320 * max(0.01, cos(p.lat * .pi / 180))
            let nearOtherTraversal = points.contains { other in
                guard abs(other.alongM - p.alongM) > 200 else { return false }
                let dy = (other.lat - p.lat) * 111_320
                guard abs(dy) <= 45 else { return false }
                let dx = (other.lon - p.lon) * lonScale
                return hypot(dx, dy) <= 45
            }
            guard !nearOtherTraversal else { flush(); continue }
            if let last = run.last, p.alongM - last.alongM > 60 || p.alongM <= last.alongM { flush() }
            run.append(Node(lat: p.lat, lon: p.lon, alongM: p.alongM))
        }
        flush()
        guard !runs.isEmpty else { return nil }
        return BranchHandoffCorridor(pin: Node(lat: pin.lat, lon: pin.lon, alongM: pin.alongM),
                                     runs: Array(runs.prefix(8)), requiredRoadName: requiredRoadName, minimumAheadM: minimumAheadM)
    }

    /// Nearest-line distance alone accepts an opposite-direction traversal or
    /// a loop returning to a pin. Match ordered, directed segments, including
    /// the pin itself. Reject ambiguous repeated traversals instead of guessing.
    private func orderedApproachMatches(_ nodes: [Node], path: [RouteGeometrySupport.Point]) -> Bool {
        guard nodes.count >= 2, path.count >= 2 else { return false }
        func project(_ node: Node, heading: Double?) -> Double? {
            let lonScale = 111_320 * max(0.01, cos(node.lat * .pi / 180))
            var candidates: [(along: Double, distance: Double, heading: Double)] = []
            for (a, b) in zip(path, path.dropFirst()) {
                let span = b.alongM - a.alongM
                guard span > 0 else { continue }
                let ax = (a.lon - node.lon) * lonScale, ay = (a.lat - node.lat) * 111_320
                let dx = (b.lon - a.lon) * lonScale, dy = (b.lat - a.lat) * 111_320
                let squared = dx * dx + dy * dy
                guard squared.isFinite, squared > 0 else { continue }
                let t = max(0, min(1, -(ax * dx + ay * dy) / squared))
                let distance = hypot(ax + t * dx, ay + t * dy)
                guard distance <= 20 else { continue }
                candidates.append((a.alongM + t * span, distance,
                    (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)))
            }
            guard let best = candidates.filter({ candidate in heading.map { Self.directionDifference(candidate.heading, $0) <= 45 } ?? true })
                    .min(by: { $0.distance < $1.distance }),
                  !candidates.contains(where: { abs($0.along - best.along) > 80 && $0.distance <= best.distance + 10 }) else { return nil }
            return best.along
        }
        var previous: Double?
        for i in nodes.indices {
            let a = nodes[max(0, i - 1)], b = nodes[min(nodes.count - 1, i + 1)]
            let dx = (b.lon - a.lon) * 111_320 * cos(nodes[i].lat * .pi / 180)
            let dy = (b.lat - a.lat) * 111_320
            let heading = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            guard let along = project(nodes[i], heading: heading),
                  previous.map({ along >= $0 - 5 }) ?? true else { return false }
            previous = along
        }
        guard let previous, let pinAlong = project(pin, heading: nil),
              let last = nodes.last else { return false }
        let expected = pin.alongM - last.alongM
        return pinAlong > previous && abs((pinAlong - previous) - expected) <= max(120, expected * 0.15)
    }

    /// Only forward corridor segments after the preceding planned stop are
    /// eligible. Check them against the same provider's validated re-route.
    func validated(after previousAlongM: Double, against path: [RouteGeometrySupport.Point]) -> BranchHandoffCorridor? {
        let kept = runs.compactMap { run -> [Node]? in
            let nodes = run.filter { $0.alongM >= previousAlongM + 80 }
            guard let first = nodes.first, let last = nodes.last, last.alongM - first.alongM >= 80,
                  orderedApproachMatches(nodes, path: path) else { return nil }
            return nodes
        }
        return kept.isEmpty ? nil : BranchHandoffCorridor(pin: pin, runs: kept, requiredRoadName: requiredRoadName, minimumAheadM: minimumAheadM)
    }

    func matchesPin(lat: Double, lon: Double) -> Bool {
        abs(lat - pin.lat) <= 0.000005 && abs(lon - pin.lon) <= 0.000005
    }

    struct Fix {
        let lat: Double
        let lon: Double
        let accuracyM: Double
        let timestamp: Date
        let course: Double?
    }

    private struct Projection {
        let run: Int
        let alongM: Double
        let offsetM: Double
        let heading: Double
    }

    private static func directionDifference(_ a: Double, _ b: Double) -> Double {
        let difference = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(difference, 360 - difference)
    }

    private func projection(_ fix: Fix, maximumAheadM: Double) -> Projection? {
        guard runs.count <= 8, runs.flatMap({ $0 }).count <= 260,
              fix.lat.isFinite, fix.lon.isFinite, abs(fix.lat) <= 90, abs(fix.lon) <= 180,
              fix.accuracyM.isFinite, fix.accuracyM > 0, fix.accuracyM <= 15,
              maximumAheadM.isFinite, maximumAheadM > 0 else { return nil }
        let lonScale = 111_320 * max(0.01, cos(fix.lat * .pi / 180))
        let latScale = 111_320.0
        var candidates: [Projection] = []
        for (runID, run) in runs.enumerated() {
            for (a, b) in zip(run, run.dropFirst()) {
                let span = b.alongM - a.alongM
                guard span > 0, span <= 60 else { continue }
                let ax = (a.lon - fix.lon) * lonScale, ay = (a.lat - fix.lat) * latScale
                let dx = (b.lon - a.lon) * lonScale, dy = (b.lat - a.lat) * latScale
                let length2 = dx * dx + dy * dy
                guard length2.isFinite, length2 >= 1 else { continue }
                let t = -(ax * dx + ay * dy) / length2
                guard t.isFinite, t >= 0, t <= 1 else { continue }
                let offset = hypot(ax + t * dx, ay + t * dy)
                let along = a.alongM + span * t
                let remain = pin.alongM - along
                guard offset + fix.accuracyM <= 25, remain >= (minimumAheadM ?? 100), remain <= maximumAheadM else { continue }
                let heading = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
                candidates.append(.init(run: runID, alongM: along, offsetM: offset, heading: heading))
            }
        }
        guard let best = candidates.min(by: { $0.offsetM < $1.offsetM }),
              !candidates.contains(where: { abs($0.alongM - best.alongM) > 80 && $0.offsetM <= best.offsetM + fix.accuracyM }) else { return nil }
        if let course = fix.course, course.isFinite, course >= 0, course < 360,
           Self.directionDifference(course, best.heading) > 40 { return nil }
        return best
    }

    /// Only distinct, fresh raw GPS measurements can confirm forward motion.
    /// Callers key this to one transmitted stop and never mix phone/car fixes.
    struct Tracker {
        private var first: (fix: Fix, projection: Projection)?
        private var lastSeenAt: Date?
        private(set) var decision = "초기 상태"
        mutating func reset() { first = nil; lastSeenAt = nil; decision = "초기화" }
        // Same stop: a hard failure clears proof, but never makes an already
        // processed raw GPS timestamp new again. Full reset only for a new key.
        mutating func invalidate(fixTimestamp: Date? = nil, now: Date = Date()) {
            first = nil
            if let fixTimestamp, (-0.5...3.0).contains(now.timeIntervalSince(fixTimestamp)),
               lastSeenAt.map({ fixTimestamp > $0 }) ?? true { lastSeenAt = fixTimestamp }
            decision = "초기화"
        }

        // The road check comes AFTER timestamp deduplication. A timer may repeat
        // an old raw fix while the SDK has already matched a newer position.
        // Only fresh distinct fixes are evaluated and can authorize handoff.
        mutating func observe(_ fix: Fix, corridor: BranchHandoffCorridor,
                              now: Date, maximumAheadM: Double, roadMatches: @autoclosure () -> Bool) -> Bool {
            let age = now.timeIntervalSince(fix.timestamp)
            guard age >= -0.5, age <= 3 else { invalidate(); decision = "GPS 오래됨 · 초기화"; return false }
            if let lastSeenAt, fix.timestamp <= lastSeenAt { decision = "중복/과거 GPS · 무시"; return false }
            lastSeenAt = fix.timestamp
            guard corridor.requiredRoadName == nil || roadMatches() else {
                first = nil; decision = "신규 GPS 도로 대조 미확인 · 초기화"; return false
            }
            guard let projection = corridor.projection(fix, maximumAheadM: maximumAheadM) else {
                first = nil; decision = "검증 접근/방향 불일치 · 초기화"; return false
            }
            guard let prior = first else { first = (fix, projection); decision = "첫 정상 GPS"; return false }
            let elapsed = fix.timestamp.timeIntervalSince(prior.fix.timestamp)
            let advance = projection.alongM - prior.projection.alongM
            guard elapsed > 0, elapsed <= 8, projection.run == prior.projection.run, advance >= -5 else {
                first = (fix, projection); decision = "이전 증거 만료/불일치 · 재시작"; return false
            }
            let dx = (fix.lon - prior.fix.lon) * 111_320 * cos(fix.lat * .pi / 180)
            let dy = (fix.lat - prior.fix.lat) * 111_320
            let movement = hypot(dx, dy)
            let threshold = max(15, fix.accuracyM + prior.fix.accuracyM + 4)
            guard advance >= threshold, elapsed >= 0.5, movement >= threshold else { decision = "전진 증거 대기"; return false }
            let heading = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            guard advance <= elapsed * 60, movement <= elapsed * 60,
                  BranchHandoffCorridor.directionDifference(heading, projection.heading) <= 45,
                  abs(movement - advance) <= max(30, advance * 0.5) else {
                first = (fix, projection); decision = "진행 방향/거리 불일치 · 재시작"; return false
            }
            invalidate()
            decision = "서로 다른 전방 GPS 확인 완료"
            return true
        }
    }
}

/// Preserve explicit manual stops and their send mode when no automatic pin
/// survived planning, or when the driver declines the automatic pins.
enum RoutePreviewSendPolicy {
    /// - `automaticAutoSwitchAllowed`(0.8.59): 자동 핀이 `via`로만 승인돼 네이버 단독
    ///   `destination` 교차검증을 통과하지 못한 경우 false다. 핀은 그대로 표시·전송하되
    ///   자동 전환(`sendDestination` 단일 핀)은 쓰지 않고 전체 경유지 일괄 전송
    ///   (`sendDestinations`)으로만 보낸다(수동 유지).
    static func selection<Stop>(
        manual: [Stop], merged: [Stop], automaticPinCount: Int, includeAutomatic: Bool,
        manualAutoSwitch: Bool, manualSwitchKm: Double, automaticSwitchKm: Double,
        perStopSwitchKm: [Double], automaticAutoSwitchAllowed: Bool = true
    ) -> (waypoints: [Stop], autoSwitch: Bool, switchKm: Double, perStopSwitchKm: [Double]?) {
        if includeAutomatic && automaticPinCount > 0 {
            if automaticAutoSwitchAllowed {
                return (merged, true, automaticSwitchKm, perStopSwitchKm)
            }
            return (merged, false, automaticSwitchKm, perStopSwitchKm)
        }
        return (manual, manualAutoSwitch, manualSwitchKm, nil)
    }
}
