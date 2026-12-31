import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main struct RouteViewportSmoke {
    static func main() {
        let viewport = CGRect(x: 0, y: 0, width: 360, height: 340)
        let centered = CGRect(x: 66, y: 44, width: 228, height: 252)
        let clipped = CGRect(x: 270, y: 155, width: 100, height: 259)
        let offCenter = CGRect(x: 120, y: 120, width: 60, height: 60)
        precondition(!RouteViewportFit.needsCorrection(centered, in: viewport))
        precondition(RouteViewportFit.needsCorrection(clipped, in: viewport))
        precondition(RouteViewportFit.needsCorrection(offCenter, in: viewport))
        let resized = CGRect(x: 0, y: 0, width: 360, height: 280)
        precondition(RouteViewportFit.needsCorrection(centered, in: resized))
        let wide = CGRect(x: 0, y: 130, width: 544, height: 80)
        precondition(abs((RouteViewportFit.zoomDelta(wide, in: viewport) ?? 0) + 1) < 0.0001)
        let vertical = CGRect(x: 180, y: -82, width: 0, height: 504)
        precondition(abs((RouteViewportFit.zoomDelta(vertical, in: viewport) ?? 0) + 1) < 0.0001)
        precondition(RouteViewportFit.zoomDelta(.zero, in: viewport) == nil)
        precondition(RouteViewportFit.needsCorrection(.null, in: viewport))
        print("PASS: route viewport clipping, center, resize, zoom and invalid geometry")
    }
}
