import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Screen-space check and correction for a map SDK's fit result. Coordinates are
/// local map points, not geographic data; no provider or vehicle requests.
enum RouteViewportFit {
    static let padding: CGFloat = 44

    static func needsCorrection(_ route: CGRect, in viewport: CGRect) -> Bool {
        guard isFinite(route), isFinite(viewport), viewport.width > padding * 2,
              viewport.height > padding * 2 else { return true }
        let usable = viewport.insetBy(dx: padding - 4, dy: padding - 4)
        return route.minX < usable.minX || route.maxX > usable.maxX
            || route.minY < usable.minY || route.maxY > usable.maxY
            || abs(route.midX - viewport.midX) > 6
            || abs(route.midY - viewport.midY) > 6
    }

    /// Zoom change relative to the current camera. At zoom +1, the
    /// same map geometry is twice as large in screen points.
    static func zoomDelta(_ route: CGRect, in viewport: CGRect) -> Double? {
        guard isFinite(route), isFinite(viewport),
              viewport.width > padding * 2, viewport.height > padding * 2,
              route.width > 0 || route.height > 0 else { return nil }
        let widthRatio = route.width > 0 ? (viewport.width - padding * 2) / route.width : .infinity
        let heightRatio = route.height > 0 ? (viewport.height - padding * 2) / route.height : .infinity
        let scale = min(widthRatio, heightRatio)
        guard scale.isFinite, scale > 0 else { return nil }
        return log2(Double(scale))
    }

    private static func isFinite(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.minX.isFinite
            && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
    }
}
