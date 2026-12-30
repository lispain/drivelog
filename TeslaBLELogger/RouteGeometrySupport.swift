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
            return runs(points: queries, distances: ds).isEmpty
        }
        return matches(base, candidate) && matches(candidate, base)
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

    /// Branch pins must remain active until the location is actually inside
    /// their exclusive corridor, with allowance for measured location accuracy.
    static func branchSwitchRadius(separationM: Double, maximumM: Double = 90,
                                   minimumM: Double = 35) -> Double? {
        guard separationM.isFinite, separationM > 0,
              maximumM.isFinite, minimumM.isFinite, minimumM >= 35,
              maximumM >= minimumM, maximumM <= 10_000 else { return nil }
        let radius = min(maximumM, separationM * 0.45)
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
