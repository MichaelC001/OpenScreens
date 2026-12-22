import Foundation
import NIOCore
import NIOEmbedded
import NIOPosix
import NIOSSL
import RDPTools
import Testing
@testable import RDP

/// TLS run over a byte stream, against a TLS server on loopback.
@Suite("TLS over a stream")
struct TLSStreamTests {

    /// Answers whatever it is sent, inside TLS.
    private final class Echo: ChannelInboundHandler, Sendable {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer
        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            context.writeAndFlush(data, promise: nil)
        }
    }

    private func startServer() async throws -> any Channel {
        let certificate = try NIOSSLCertificate(bytes: Array(TestCertificate.certificatePEM.utf8), format: .pem)
        let key = try NIOSSLPrivateKey(bytes: Array(TestCertificate.privateKeyPEM.utf8), format: .pem)
        let context = try NIOSSLContext(configuration: .makeServerConfiguration(
            certificateChain: [.certificate(certificate)], privateKey: .privateKey(key)))
        return try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
                    try channel.pipeline.syncOperations.addHandler(Echo())
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
    }

    @Test func aHandshakeGivesTheCertificateAndCarriesData() async throws {
        let server = try await startServer()
        defer { server.close(promise: nil) }
        let port = try #require(server.localAddress?.port)
        let socket = try await SocketByteStream.connect(host: "127.0.0.1", port: port)
        let tls = try TLSStream(over: socket, serverName: "openscreens-test")
        try await tls.handshake()

        let chain = await tls.peerCertificates
        #expect(chain.count == 1)
        // An RSA key: the DER of RSAPublicKey, a sequence.
        let key = try Certificate.subjectPublicKey(fromDER: chain[0])
        #expect(key.first == 0x30)
        #expect(try Certificate.channelBindingsHash(forDER: chain[0]).count == 16)

        let message = Data("Hello over TLS, ş ğ ü".utf8)
        try await tls.send(message)
        var echoed = Data()
        while echoed.count < message.count {
            echoed.append(try await tls.read(upTo: 1024))
        }
        #expect(echoed == message)

        // Closing does not wait on the server's own close.
        let started = ContinuousClock.now
        await tls.close()
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func rsaKeyTransportIsTLS12() async throws {
        let server = try await startServer()
        defer { server.close(promise: nil) }
        let port = try #require(server.localAddress?.port)
        let socket = try await SocketByteStream.connect(host: "127.0.0.1", port: port)
        let tls = try TLSStream(over: socket, serverName: nil, keyExchange: .rsaKeyTransport)
        try await tls.handshake()
        try await tls.send(Data([1, 2, 3]))
        #expect(try await tls.read(upTo: 3) == Data([1, 2, 3]))
        await tls.close()
    }

    /// Something that may be gone.
    private final class Weakly<Value: AnyObject>: @unchecked Sendable {
        weak var value: Value?
    }

    /// TLS waits for the other side's goodbye, on a timer, and what is waited
    /// for is kept.
    @Test func aClosedStreamIsLetGoOf() async throws {
        let server = try await startServer()
        defer { server.close(promise: nil) }
        let port = try #require(server.localAddress?.port)
        let channel = Weakly<NIOAsyncTestingChannel>()
        do {
            let socket = try await SocketByteStream.connect(host: "127.0.0.1", port: port)
            let tls = try TLSStream(over: socket, serverName: nil)
            try await tls.handshake()
            channel.value = await tls.channel
            #expect(channel.value != nil)
            await tls.close()
        }
        #expect(await comesTrue(within: .seconds(2)) { channel.value == nil })
    }

    @Test func aRefusedCertificateLeavesNothingBehind() async throws {
        let (clientEnd, serverEnd) = TestStream.pair()
        let server = TestServer(serverEnd)
        let accepting = Task { try await server.accept() }
        let channel = Weakly<NIOAsyncTestingChannel>()
        let asking = Weakly<RDPClient>()
        do {
            let client = RDPClient(configuration: .test, dial: { clientEnd }, trust: { _ in
                channel.value = await (asking.value?.stream as? TLSStream)?.channel
                #expect(channel.value != nil)
                return false
            })
            asking.value = client
            await #expect(throws: RDPError.certificateRejected) { try await client.connect() }
        }
        #expect(await comesTrue(within: .seconds(2)) { channel.value == nil })
        #expect(await clientEnd.outgoing.isClosed)
        _ = await accepting.result
    }

    @Test func whatHasBeenReadIsNotKept() async throws {
        let server = try await startServer()
        defer { server.close(promise: nil) }
        let port = try #require(server.localAddress?.port)
        let tls = try TLSStream(over: try await SocketByteStream.connect(host: "127.0.0.1", port: port), serverName: nil)
        try await tls.handshake()
        let message = Data(repeating: 7, count: 50_000)
        for _ in 0..<20 {
            try await tls.send(message)
            var count = 0
            while count < message.count { count += try await tls.read(upTo: 4096).count }
        }
        // `Data` counts from where it began, and what was before its start
        // is still in memory.
        #expect(await tls.plaintext.startIndex < 100_000)
        await tls.close()
    }
}
