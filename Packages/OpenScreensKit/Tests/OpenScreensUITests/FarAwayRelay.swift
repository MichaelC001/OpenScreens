#if os(macOS)
import Foundation
import Network

/// Carries connections to a port of this Mac the way a network does that is
/// far away: what is sent arrives half a round trip later, in both
/// directions, and what comes from the server passes no faster than the
/// narrowest place on the way.
///
/// It loses nothing and its delay never varies, so it says what a distance
/// costs and not how a session does on a bad network.
nonisolated final class FarAwayRelay: Sendable {
    /// The port to connect to instead of the server's own.
    let port: Int
    private let listener: NWListener

    /// - Parameter megabitsPerSecond: How much passes the narrowest place,
    ///   which has room for 256 KB to wait in front of it. Nil if there is no
    ///   such place.
    init(to serverPort: Int, roundTrip: Duration, megabitsPerSecond: Double? = nil) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "openscreens.lab.relay")
        listener.newConnectionHandler = { client in
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let server = NWConnection(
                host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(serverPort))!,
                using: NWParameters(tls: nil, tcp: tcp))
            client.start(queue: queue)
            server.start(queue: queue)
            Self.carry(from: client, to: server, delay: roundTrip / 2, bytesPerSecond: nil)
            Self.carry(from: server, to: client, delay: roundTrip / 2, bytesPerSecond: megabitsPerSecond.map { $0 * 1_000_000 / 8 })
        }
        let (ready, continuation) = AsyncThrowingStream<Int, any Error>.makeStream()
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: continuation.yield(Int(listener?.port?.rawValue ?? 0))
            case .failed(let error): continuation.finish(throwing: error)
            default: break
            }
        }
        listener.start(queue: queue)
        var iterator = ready.makeAsyncIterator()
        port = try await iterator.next() ?? 0
        self.listener = listener
    }

    func stop() {
        listener.cancel()
    }

    private static func carry(
        from source: NWConnection, to sink: NWConnection, delay: Duration, bytesPerSecond: Double?
    ) {
        typealias Piece = (at: ContinuousClock.Instant, data: Data?)
        let arrived = AsyncStream<Piece>.makeStream()
        let onTheWay = AsyncStream<Piece>.makeStream()
        // What there is no room for is not read, and waits with whoever sent
        // it, as it does when the queue in front of a narrow place is full.
        let room = AsyncStream<Void>.makeStream()
        for _ in 0..<(bytesPerSecond == nil ? 64 : 4) { room.continuation.yield() }

        Task {
            for await _ in room.stream {
                let (data, isLast) = await withCheckedContinuation { next in
                    source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isLast, error in
                        next.resume(returning: (data, isLast || error != nil))
                    }
                }
                if let data { arrived.continuation.yield((.now, data)) }
                guard !isLast else { break }
            }
            arrived.continuation.yield((.now, nil))
        }
        Task {
            // When the narrowest place has let through what came before.
            var free = ContinuousClock.now
            for await (at, data) in arrived.stream {
                free = max(free, at)
                if let data, let bytesPerSecond { free += .seconds(Double(data.count) / bytesPerSecond) }
                try? await Task.sleep(until: free, tolerance: .zero)
                onTheWay.continuation.yield((free + delay, data))
                room.continuation.yield()
                if data == nil { break }
            }
        }
        Task {
            for await (at, data) in onTheWay.stream {
                try? await Task.sleep(until: at, tolerance: .zero)
                guard let data else { break }
                sink.send(content: data, completion: .idempotent)
            }
            // Nothing more comes this way.
            sink.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        }
    }
}
#endif
