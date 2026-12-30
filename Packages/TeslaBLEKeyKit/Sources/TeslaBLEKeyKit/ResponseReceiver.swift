import Foundation
#if !COCOAPODS
import TeslaBLEKeyKitCore
#endif

final class ResponseReceiver {
    let key: ReceiverKey
    let requestID: Data
    let sentAt: Date
    let requiresAuthenticatedPayload: Bool
    var antiReplay = SlidingWindow()

    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<UniversalMessage_RoutableMessage, Error>.Continuation?
    private let stream: AsyncThrowingStream<UniversalMessage_RoutableMessage, Error>
    private weak var dispatcher: TeslaDispatcher?

    init(key: ReceiverKey, requestID: Data, dispatcher: TeslaDispatcher, requiresAuthenticatedPayload: Bool = false) {
        self.requiresAuthenticatedPayload = requiresAuthenticatedPayload
        self.key = key
        self.requestID = requestID
        self.sentAt = Date()
        self.dispatcher = dispatcher
        var localContinuation: AsyncThrowingStream<UniversalMessage_RoutableMessage, Error>.Continuation?
        self.stream = AsyncThrowingStream { continuation in
            localContinuation = continuation
        }
        self.continuation = localContinuation
    }

    func messages() -> AsyncThrowingStream<UniversalMessage_RoutableMessage, Error> {
        stream
    }

    func yield(_ message: UniversalMessage_RoutableMessage) {
        lock.withLock {
            continuation?.yield(message)
        }
    }

    func fail(_ error: Error) {
        lock.withLock { continuation?.finish(throwing: error); continuation = nil }
    }

    func close() {
        dispatcher?.close(self)
        lock.withLock {
            continuation?.finish()
            continuation = nil
        }
    }

    func expired(maxLatency: TimeInterval) -> Bool {
        Date().timeIntervalSince(sentAt) > maxLatency
    }
}

struct ReceiverKey: Hashable, Sendable {
    var address: Data
    var uuid: Data
    var domain: TeslaDomain
}

extension AsyncThrowingStream {
    func firstValue(timeout: TimeInterval) async throws -> Element {
        try await withTimeout(seconds: timeout) {
            var iterator = self.makeAsyncIterator()
            guard let value = try await iterator.next() else {
                throw TeslaError.notConnected
            }
            return value
        }
    }
}

