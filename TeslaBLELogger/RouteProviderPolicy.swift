import Foundation

/// The initial comparison can fall back to an available engine, but an ETA for
/// an explicitly selected route must not silently change to another engine.
enum RouteProviderPolicy {
    static func candidates<Provider>(preferred: Provider, alternate: Provider,
                                     allowFallback: Bool, isReady: (Provider) -> Bool) -> [Provider] {
        let ordered = allowFallback ? [preferred, alternate] : [preferred]
        return ordered.filter(isReady)
    }
}
