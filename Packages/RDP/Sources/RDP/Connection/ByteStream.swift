import Foundation
import NIOCore
import NIOEmbedded
import NIOSSL
import NIOTLS

/// A reliable, ordered byte stream to the server: a socket, or a channel of
/// an SSH tunnel. The app provides it; the client never dials by itself.
public protocol RDPByteStream: Sendable {
    /// At least one byte and at most `maxCount`. Throws at the end of the
    /// stream.
    func read(upTo maxCount: Int) async throws -> Data
    func send(_ data: Data) async throws
    /// Idempotent. Releases a read that is waiting.
    func close() async
}

extension Data {
    /// Adds what has just arrived to what is still to be read.
    ///
    /// Taking bytes off the front of a `Data` only moves where it begins. They
    /// stay in memory before it, and a session would keep all it had ever
    /// received. They are dropped once there are more of them than are left.
    package mutating func append(arrived bytes: some Sequence<UInt8>) {
        if startIndex > count { self = Data(self) }
        append(contentsOf: bytes)
    }
}

/// TLS over another byte stream.
///
/// RDP starts TLS in the middle of a connection, after a first exchange in
/// the clear, and the connection may be an SSH tunnel rather than a socket.
/// So TLS is not the socket's: BoringSSL (through swift-nio-ssl) runs in a
/// channel of its own here, fed with the bytes the stream below reads, and
/// what it writes is sent down the stream in the order it was written.
actor TLSStream: RDPByteStream {

    /// Which key exchange to offer.
    ///
    /// The certificate Windows makes for Remote Desktop may be used for
    /// encrypting a key and not for signing one, and BoringSSL holds a server
    /// to that. Such a server can only be reached with RSA key transport,
    /// TLS 1.2 at most; anything else is offered the modern suites first.
    enum KeyExchange: Sendable {
        case modern
        case rsaKeyTransport
    }

    /// Whether a TLS failure was BoringSSL refusing the certificate's key
    /// usage, which the other key exchange gets round.
    static func isKeyUsageFailure(_ error: any Error) -> Bool {
        guard case RDPError.tlsFailed(let reason) = error else { return false }
        return reason.contains("KEY_USAGE_BIT_INCORRECT")
    }

    private let lower: any RDPByteStream
    let channel = NIOAsyncTestingChannel()
    private let events = TLSEventRecorder()
    private let context: NIOSSLContext
    private let serverName: String?
    private(set) var plaintext = Data()
    private var lastSend: Task<Void, any Error>?
    private var isClosed = false
    /// TLS state is touched by one operation at a time, so what it writes
    /// goes out in the order it wrote it.
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// The certificates the server presented, its own first, in DER.
    private(set) var peerCertificates: [Data] = []

    init(over lower: any RDPByteStream, serverName: String?, keyExchange: KeyExchange = .modern) throws {
        self.lower = lower
        var configuration = TLSConfiguration.makeClientConfiguration()
        if keyExchange == .rsaKeyTransport {
            configuration.maximumTLSVersion = .tlsv12
            configuration.cipherSuiteValues = [
                .TLS_RSA_WITH_AES_256_GCM_SHA384, .TLS_RSA_WITH_AES_128_GCM_SHA256,
                .TLS_RSA_WITH_AES_256_CBC_SHA, .TLS_RSA_WITH_AES_128_CBC_SHA,
            ]
        }
        // Every RDP server has a certificate nobody signed, unless an
        // administrator gave it one. Whether to trust it is the user's to
        // say once the handshake is done, before anything is sent over it;
        // the verification callback only keeps the chain.
        configuration.certificateVerification = .noHostnameVerification
        context = try NIOSSLContext(configuration: configuration)
        self.serverName = serverName.flatMap(Self.sniName)
    }

    /// SNI takes host names only, never addresses.
    private static func sniName(_ host: String) -> String? {
        let trimmed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if trimmed.contains(":") { return nil }
        let parts = trimmed.split(separator: ".")
        if parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) { return nil }
        return trimmed.isEmpty ? nil : trimmed
    }

    private func lock() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func unlock() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }

    /// Runs the handshake to its end.
    func handshake() async throws {
        let context = self.context, serverName = self.serverName, events = self.events
        let channel = self.channel
        await lock()
        do {
            try await channel.testingEventLoop.executeInContext {
                let handler = try NIOSSLClientHandler(
                    context: context,
                    serverHostname: serverName,
                    customVerificationCallback: { certificates, promise in
                        events.certificates = certificates.compactMap { try? Data($0.toDERBytes()) }
                        promise.succeed(.certificateVerified)
                    })
                try channel.pipeline.syncOperations.addHandler(handler)
                try channel.pipeline.syncOperations.addHandler(events)
                // The channel stands for the stream below; connecting it is
                // what sets the handshake off.
                channel.connect(to: try SocketAddress(ipAddress: "127.0.0.1", port: 3389), promise: nil)
            }
            await channel.testingEventLoop.run()
            try await drainOutbound()
            unlock()
        } catch {
            unlock()
            throw RDPError.tlsFailed(String(describing: error))
        }
        while !events.handshakeCompleted {
            try check()
            let incoming = try await lower.read(upTo: 32 * 1024)
            try await feed(incoming)
        }
        try check()
        peerCertificates = events.certificates
        try await lastSend?.value
    }

    private func check() throws {
        if let error = events.error {
            throw RDPError.tlsFailed(String(describing: error))
        }
    }

    /// Bytes from below: decrypted, and whatever TLS answers sent on.
    private func feed(_ data: Data) async throws {
        await lock()
        defer { unlock() }
        var buffer = channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        do {
            try await channel.writeInbound(buffer)
            // Work TLS has put off, such as finishing the handshake once the
            // certificate was looked at, runs here.
            await channel.testingEventLoop.run()
        } catch {
            throw RDPError.tlsFailed(String(describing: error))
        }
        try check()
        while let decrypted = try await channel.readInbound(as: ByteBuffer.self) {
            plaintext.append(arrived: decrypted.readableBytesView)
        }
        try await drainOutbound()
    }

    /// Queues what TLS has written to go down the stream, after whatever it
    /// wrote before. Called with the lock held.
    private func drainOutbound() async throws {
        var out = Data()
        while let buffer = try await channel.readOutbound(as: ByteBuffer.self) {
            out.append(contentsOf: buffer.readableBytesView)
        }
        guard !out.isEmpty else { return }
        let previous = lastSend
        let lower = self.lower
        lastSend = Task {
            _ = try await previous?.value
            try await lower.send(out)
        }
    }

    func read(upTo maxCount: Int) async throws -> Data {
        while plaintext.isEmpty {
            guard !isClosed else { throw RDPError.connectionClosed }
            try check()
            let incoming = try await lower.read(upTo: 64 * 1024)
            try await feed(incoming)
        }
        let count = min(maxCount, plaintext.count)
        let result = Data(plaintext.prefix(count))
        plaintext.removeFirst(count)
        return result
    }

    func send(_ data: Data) async throws {
        guard !isClosed else { throw RDPError.connectionClosed }
        await lock()
        let sent: Task<Void, any Error>?
        do {
            var buffer = channel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            try await channel.writeOutbound(buffer)
            await channel.testingEventLoop.run()
            try check()
            try await drainOutbound()
            sent = lastSend
            unlock()
        } catch {
            unlock()
            throw error as? RDPError ?? RDPError.tlsFailed(String(describing: error))
        }
        try await sent?.value
    }

    func close() async {
        guard !isClosed else { return }
        isClosed = true
        await lock()
        // close_notify, if it can still be sent. TLS that has failed has
        // nothing more to say.
        let channel = self.channel
        try? await channel.testingEventLoop.executeInContext {
            channel.close(promise: nil)
        }
        if events.error == nil { try? await drainOutbound() }
        // TLS now waits for the server's own, for five seconds by a clock that
        // only this moves, and is kept in memory until then. The stream below
        // is closed instead, which is the end of the connection either way.
        await channel.testingEventLoop.advanceTime(by: .seconds(10))
        unlock()
        if let lastSend {
            // A short while for what is queued, and no longer: a server that
            // has stopped reading must not hold the close up. What is stuck
            // on its way down the stream is only let go by closing that.
            let lower = self.lower
            let limit = Task {
                try await Task.sleep(for: .milliseconds(300))
                await lower.close()
            }
            _ = try? await lastSend.value
            limit.cancel()
        }
        await lower.close()
    }
}

/// Keeps what TLS reports as it happens inside the embedded channel.
private final class TLSEventRecorder: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    var handshakeCompleted = false
    var error: (any Error)?
    var certificates: [Data] = []

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case TLSUserEvent.handshakeCompleted = event {
            handshakeCompleted = true
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if self.error == nil { self.error = error }
    }
}

/// Cuts whole PDUs out of the bytes read so far: TPKT-framed slow-path
/// PDUs and fast-path ones, which the first byte tells apart, and the
/// DER-encoded messages of CredSSP.
enum PDUFramer {

    enum Frame: Equatable {
        /// A TPKT packet, without its four-byte header.
        case tpkt(Data)
        /// A fast-path PDU: its header byte and what follows the length.
        case fastPath(header: UInt8, body: Data)
    }

    /// The next whole PDU in `buffer`, which it is removed from, or nil when
    /// more has to be read first.
    static func nextFrame(in buffer: inout Data) throws -> Frame? {
        guard buffer.count >= 2 else { return nil }
        let start = buffer.startIndex
        let first = buffer[start]
        if first == 0x03 {
            guard buffer.count >= 4 else { return nil }
            let length = Int(buffer[start + 2]) << 8 | Int(buffer[start + 3])
            guard length >= 4 else { throw RDPError.malformed("a TPKT of \(length) bytes") }
            guard buffer.count >= length else { return nil }
            let packet = Data(buffer[(start + 4)..<(start + length)])
            buffer.removeFirst(length)
            return .tpkt(packet)
        }
        guard first & 0x03 == 0 else {
            throw RDPError.malformed(String(format: "a PDU starts with 0x%02x", first))
        }
        let length1 = buffer[start + 1]
        var headerLength = 2
        var length = Int(length1)
        if length1 & 0x80 != 0 {
            guard buffer.count >= 3 else { return nil }
            length = Int(length1 & 0x7F) << 8 | Int(buffer[start + 2])
            headerLength = 3
        }
        guard length >= headerLength else { throw RDPError.malformed("a fast-path PDU of \(length) bytes") }
        guard buffer.count >= length else { return nil }
        let body = Data(buffer[(start + headerLength)..<(start + length)])
        buffer.removeFirst(length)
        return .fastPath(header: first, body: body)
    }

    /// The next whole DER value in `buffer`, or nil when more is needed.
    static func nextDER(in buffer: inout Data) throws -> Data? {
        guard let total = ASN1.Reader.encodedLength(of: buffer) else { return nil }
        guard total > 0, total < 1 << 20 else {
            throw RDPError.malformed("a CredSSP message of \(total) bytes")
        }
        guard buffer.count >= total else { return nil }
        let value = Data(buffer.prefix(total))
        buffer.removeFirst(total)
        return value
    }
}
