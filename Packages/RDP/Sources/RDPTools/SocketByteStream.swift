import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import RDP

/// A TCP connection as an ``RDPByteStream``, for the probe and for tests.
/// The apps bring their own, which may be an SSH tunnel.
public final class SocketByteStream: RDPByteStream, @unchecked Sendable {

    private let channel: any Channel
    private let bridge: Bridge

    public static func connect(host: String, port: Int) async throws -> SocketByteStream {
        let bridge = Bridge()
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .channelOption(ChannelOptions.tcpOption(.tcp_nodelay), value: 1)
            .connectTimeout(.seconds(10))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(bridge)
                }
            }
            .connect(host: host, port: port)
            .get()
        return SocketByteStream(channel: channel, bridge: bridge)
    }

    init(channel: any Channel, bridge: Bridge) {
        self.channel = channel
        self.bridge = bridge
    }

    public func read(upTo maxCount: Int) async throws -> Data {
        try await bridge.read(upTo: maxCount)
    }

    public func send(_ data: Data) async throws {
        var buffer = channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        try await channel.writeAndFlush(buffer).get()
    }

    public func close() async {
        try? await channel.close().get()
    }

    /// Hands bytes from the event loop to whoever is reading, in order.
    final class Bridge: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer

        private struct State {
            var buffer = Data()
            var waiter: (continuation: CheckedContinuation<Data, any Error>, maxCount: Int)?
            var closed = false
        }

        private let state = NIOLockedValueBox(State())

        func channelRead(context _: ChannelHandlerContext, data: NIOAny) {
            var buffer = unwrapInboundIn(data)
            guard let bytes = buffer.readBytes(length: buffer.readableBytes), !bytes.isEmpty else { return }
            let delivery: (CheckedContinuation<Data, any Error>, Data)? = state.withLockedValue { state in
                state.buffer.append(arrived: bytes)
                guard let waiter = state.waiter else { return nil }
                state.waiter = nil
                let count = min(waiter.maxCount, state.buffer.count)
                let chunk = Data(state.buffer.prefix(count))
                state.buffer.removeFirst(count)
                return (waiter.continuation, chunk)
            }
            if let (continuation, chunk) = delivery { continuation.resume(returning: chunk) }
        }

        func channelInactive(context: ChannelHandlerContext) {
            finish()
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error _: any Error) {
            finish()
            context.close(promise: nil)
        }

        private func finish() {
            let waiter = state.withLockedValue { state -> CheckedContinuation<Data, any Error>? in
                state.closed = true
                defer { state.waiter = nil }
                return state.waiter?.continuation
            }
            waiter?.resume(throwing: RDPError.connectionClosed)
        }

        func read(upTo maxCount: Int) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                let immediate: Result<Data, any Error>? = state.withLockedValue { state in
                    if !state.buffer.isEmpty {
                        let count = min(maxCount, state.buffer.count)
                        let chunk = Data(state.buffer.prefix(count))
                        state.buffer.removeFirst(count)
                        return .success(chunk)
                    }
                    if state.closed { return .failure(RDPError.connectionClosed) }
                    state.waiter = (continuation, maxCount)
                    return nil
                }
                if let immediate { continuation.resume(with: immediate) }
            }
        }
    }
}
