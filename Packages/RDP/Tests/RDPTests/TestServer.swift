import Foundation
import NIOCore
import NIOEmbedded
import NIOSSL
@testable import RDP

/// One direction of a connection kept in memory, which a test can hold up.
actor TestLane {
    private var chunks: [Data] = []
    private var reader: CheckedContinuation<Void, Never>?
    private var writers: [CheckedContinuation<Void, Never>] = []
    private var isHeldUp = false
    private(set) var isClosed = false
    /// What whoever still uses it once it is closed is told.
    private var closingError: any Error = RDPError.connectionClosed
    /// How much has been written to it.
    private(set) var byteCount = 0

    func write(_ data: Data) async throws {
        while isHeldUp, !isClosed {
            await withCheckedContinuation { writers.append($0) }
        }
        guard !isClosed else { throw closingError }
        byteCount += data.count
        chunks.append(data)
        wakeReader()
    }

    func read(upTo maxCount: Int) async throws -> Data {
        while chunks.isEmpty {
            guard !isClosed else { throw closingError }
            await withCheckedContinuation { reader = $0 }
        }
        let first = chunks.removeFirst()
        guard first.count > maxCount else { return first }
        chunks.insert(Data(first.dropFirst(maxCount)), at: 0)
        return Data(first.prefix(maxCount))
    }

    /// From now on nothing written gets through, as when the other side has
    /// stopped reading.
    func holdUp() { isHeldUp = true }

    func letThrough() {
        isHeldUp = false
        wakeWriters()
    }

    func close(with error: any Error = RDPError.connectionClosed) {
        if !isClosed { closingError = error }
        isClosed = true
        wakeReader()
        wakeWriters()
    }

    private func wakeReader() {
        reader?.resume()
        reader = nil
    }

    private func wakeWriters() {
        let waiting = writers
        writers.removeAll()
        for writer in waiting { writer.resume() }
    }
}

/// One end of a connection kept in memory.
final class TestStream: RDPByteStream {
    let incoming: TestLane
    let outgoing: TestLane

    init(incoming: TestLane, outgoing: TestLane) {
        self.incoming = incoming
        self.outgoing = outgoing
    }

    static func pair() -> (client: TestStream, server: TestStream) {
        let up = TestLane(), down = TestLane()
        return (TestStream(incoming: down, outgoing: up), TestStream(incoming: up, outgoing: down))
    }

    func read(upTo maxCount: Int) async throws -> Data { try await incoming.read(upTo: maxCount) }
    func send(_ data: Data) async throws { try await outgoing.write(data) }
    func close() async {
        await incoming.close()
        await outgoing.close()
    }
}

/// A Remote Desktop server kept in memory. It has TLS, but no Network Level
/// Authentication, takes in whoever connects, and then sends what a test
/// tells it to.
actor TestServer {

    /// Something the client sent once TLS was up.
    enum Received {
        /// Fast-path input: how many events, and their bytes.
        case input(count: Int, events: [UInt8])
        /// Part of a message on a static virtual channel.
        case chunk(channel: UInt16, total: Int, flags: UInt32, bytes: [UInt8])
        case shareData(type: UInt8, body: [UInt8])
        case other([UInt8])
    }

    static let ioChannel: UInt16 = 1003
    static let clipboardChannel: UInt16 = 1004
    static let dynamicChannel: UInt16 = 1005
    static let soundChannel: UInt16 = 1006
    static let deviceChannel: UInt16 = 1007
    private static let channels = [
        "cliprdr": clipboardChannel, "drdynvc": dynamicChannel, "rdpsnd": soundChannel, "rdpdr": deviceChannel,
    ]
    private static let shareID: UInt32 = 0x0001_03EA

    let stream: TestStream
    private let channel = NIOAsyncTestingChannel()
    private var plaintext = Data()
    /// The chunk size its virtual channel capability announces.
    private let chunkSize: UInt32
    /// The client info, which carries the password.
    private(set) var clientInfo: [UInt8] = []
    private var lastTurn: Task<Void, Never>?

    init(_ stream: TestStream, chunkSize: UInt32 = 1600) {
        self.stream = stream
        self.chunkSize = chunkSize
    }

    /// What the client sends next. A test that has failed no longer waits for
    /// its server, which would go on waiting for the client for good.
    private func receive(upTo maxCount: Int) async throws -> Data {
        try await withTaskCancellationHandler {
            try await stream.read(upTo: maxCount)
        } onCancel: { [stream] in
            Task { await stream.close() }
        }
    }

    // MARK: Taking a client in

    /// Everything from the client's first packet to the active session.
    func accept(width: Int = 640, height: Int = 480, likeWindows: Bool = false) async throws {
        try await acceptConnectionRequest()
        try await startTLS(likeWindows: likeWindows)
        try await acceptAccount()
        // Licensing: STATUS_VALID_CLIENT.
        try await sendIO([0x80, 0, 0, 0, 0xFF, 3, 16, 0, 7, 0, 0, 0, 2, 0, 0, 0, 4, 0, 0, 0])
        try await activate(width: width, height: height)
        _ = try await next()                                    // the first Synchronize event
    }

    /// Sets the channels up and takes the client info.
    func acceptAccount() async throws {
        guard case .other(let initial) = try await next() else { throw RDPError.malformed("no MCS Connect Initial") }
        try await sendX224(Self.connectResponse(channels: Self.channelNames(in: initial)))
        _ = try await next()                                    // Erect Domain Request
        _ = try await next()                                    // Attach User Request
        try await sendX224([0x2E, 0, 0, 6])
        guard case .other(let info) = try await next() else { throw RDPError.malformed("no client info") }
        clientInfo = info
    }

    /// Reads the X.224 connection request and answers that it is to be TLS,
    /// or another kind of security.
    func acceptConnectionRequest(selecting security: X224.Protocols = .ssl) async throws {
        var request = Data()
        while try PDUFramer.nextFrame(in: &request) == nil {
            request.append(try await receive(upTo: 4096))
        }
        try await stream.send(Data([3, 0, 0, 19, 14, 0xD0, 0, 0, 0, 0, 0, 2, 0, 8, 0, UInt8(security.rawValue), 0, 0, 0]))
    }

    func startTLS(likeWindows: Bool = false) async throws {
        let certificatePEM = likeWindows ? TestCertificate.LikeWindows.certificatePEM : TestCertificate.certificatePEM
        let keyPEM = likeWindows ? TestCertificate.LikeWindows.privateKeyPEM : TestCertificate.privateKeyPEM
        let certificate = try NIOSSLCertificate(bytes: Array(certificatePEM.utf8), format: .pem)
        let key = try NIOSSLPrivateKey(bytes: Array(keyPEM.utf8), format: .pem)
        let context = try NIOSSLContext(configuration: .makeServerConfiguration(
            certificateChain: [.certificate(certificate)], privateKey: .privateKey(key)))
        let channel = self.channel
        try await channel.testingEventLoop.executeInContext {
            try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
            channel.connect(to: try SocketAddress(ipAddress: "127.0.0.1", port: 3389), promise: nil)
        }
        await channel.testingEventLoop.run()
    }

    /// The exchange that makes a session active: at its start, and again when
    /// the desktop has been given another size. Gives the input that was
    /// still on its way.
    @discardableResult
    func activate(width: Int, height: Int) async throws -> [UInt8] {
        try await sendDemandActive(width: width, height: height)
        var input: [UInt8] = []
        // Confirm Active, Synchronize, Control twice, Font List.
        for _ in 0..<5 {
            while case .input(_, let events) = try await next() { input += events }
        }
        try await sendShareData(.fontMap, [0, 0, 0, 0, 3, 0, 4, 0])
        return input
    }

    func sendDemandActive(width: Int, height: Int) async throws {
        var sets = WireWriter()
        sets.u16le(0x0001); sets.u16le(24)       // general: fast-path output
        sets.zeros(10); sets.u16le(0x0001); sets.zeros(6); sets.u8(1); sets.u8(1)
        sets.u16le(0x0002); sets.u16le(28)       // bitmap
        sets.u16le(32); sets.zeros(6); sets.u16le(UInt16(width)); sets.u16le(UInt16(height)); sets.zeros(12)
        sets.u16le(0x000D); sets.u16le(8)        // input: scan codes, Unicode, fast path
        sets.u16le(0x0035); sets.u16le(0)
        sets.u16le(0x0014); sets.u16le(12)       // virtual channel
        sets.u32le(0); sets.u32le(chunkSize)
        sets.u16le(0x001E); sets.u16le(8)        // frame acknowledge
        sets.u32le(2)
        var body = WireWriter()
        body.u32le(Self.shareID)
        body.u16le(4); body.u16le(UInt16(sets.count + 4))
        body.bytes(Array("RDP\0".utf8))
        body.u16le(5); body.u16le(0)
        body.bytes(sets.data)
        try await sendIO(SharePDU.control(.demandActive, source: SharePDU.serverChannel, Array(body.data)))
    }

    func sendDeactivateAll() async throws {
        try await sendIO(SharePDU.control(.deactivateAll, source: SharePDU.serverChannel, [0xEA, 3, 1, 0, 0, 0]))
    }

    // MARK: Sending

    func sendShareData(_ type: SharePDU.DataType, _ body: [UInt8]) async throws {
        try await sendIO(SharePDU.data(type, shareID: Self.shareID, source: SharePDU.serverChannel, body))
    }

    func sendIO(_ payload: [UInt8]) async throws { try await sendX224(Self.indication(Self.ioChannel, payload)) }

    /// A message on a static virtual channel, in one chunk.
    func sendMessage(on channel: UInt16, _ message: [UInt8]) async throws {
        try await sendChunk(on: channel, total: message.count, flags: 0x03, message)
    }

    func sendChunk(on channel: UInt16, total: Int, flags: UInt32, _ bytes: [UInt8]) async throws {
        var w = WireWriter()
        w.u32le(UInt32(total)); w.u32le(flags); w.bytes(bytes)
        try await sendX224(Self.indication(channel, Array(w.data)))
    }

    /// Fast-path output holding the updates given, each by its code.
    func sendUpdates(_ updates: [(code: UInt8, body: [UInt8])]) async throws {
        var body = WireWriter()
        for update in updates {
            body.u8(update.code); body.u16le(UInt16(update.body.count)); body.bytes(update.body)
        }
        let length = body.count + 3
        try await send([0x00, 0x80 | UInt8(length >> 8), UInt8(length & 0xFF)] + body.data)
    }

    /// One update in as many parts as it takes.
    func sendInParts(code: UInt8, _ body: [UInt8]) async throws {
        var rest = body[...]
        var isFirst = true
        while !rest.isEmpty {
            let part = rest.prefix(16_000)
            rest = rest.dropFirst(16_000)
            let kind: UInt8 = isFirst ? 2 : (rest.isEmpty ? 1 : 3)
            try await sendUpdates([(code | kind << 4, Array(part))])
            isFirst = false
        }
    }

    /// A pointer of one pixel.
    func sendPointer(cacheIndex: UInt16, bitsPerPixel: UInt16 = 32) async throws {
        var body = WireWriter()
        body.u16le(bitsPerPixel); body.u16le(cacheIndex); body.zeros(4)
        body.u16le(1); body.u16le(1); body.u16le(2); body.u16le(4)
        body.bytes([1, 2, 3, 0xFF, 0, 0])
        try await sendUpdates([(0xB, Array(body.data))])
    }

    /// One bitmap at the top left of the desktop.
    func sendBitmap(
        width: Int, height: Int, bitsPerPixel: Int, compressed: Bool, _ data: [UInt8]
    ) async throws {
        var body = WireWriter()
        body.u16le(1); body.u16le(1)                            // bitmaps, one of them
        body.u16le(0); body.u16le(0); body.u16le(UInt16(width - 1)); body.u16le(UInt16(height - 1))
        body.u16le(UInt16(width)); body.u16le(UInt16(height)); body.u16le(UInt16(bitsPerPixel))
        body.u16le(compressed ? 0x0401 : 0); body.u16le(UInt16(data.count))
        body.bytes(data)
        try await sendUpdates([(0x1, Array(body.data))])
    }

    /// Surface commands, one or more of which make an update of code 4: the
    /// start or the end of a frame, and pixels as they are.
    static func frameMarker(begins: Bool, _ frame: UInt32) -> [UInt8] {
        var w = WireWriter()
        w.u16le(0x0004); w.u16le(begins ? 0 : 1); w.u32le(frame)
        return Array(w.data)
    }

    static func surfaceBits(_ rect: RDPRect, bgra: [UInt8]) -> [UInt8] {
        var w = WireWriter()
        w.u16le(0x0001)
        w.u16le(UInt16(rect.x)); w.u16le(UInt16(rect.y))
        w.u16le(UInt16(rect.x + rect.width)); w.u16le(UInt16(rect.y + rect.height))
        w.u8(32); w.zeros(3)
        w.u16le(UInt16(rect.width)); w.u16le(UInt16(rect.height)); w.u32le(UInt32(bgra.count))
        w.bytes(bgra)
        return Array(w.data)
    }

    func sendX224(_ payload: [UInt8]) async throws { try await send(Array(X224.data(payload))) }

    func send(_ bytes: [UInt8]) async throws {
        try await inTurn { [channel] in
            try await channel.writeOutbound(ByteBuffer(bytes: bytes))
            await channel.testingEventLoop.run()
            try await self.drain()
        }
    }

    // MARK: Receiving

    /// The next thing the client sent.
    func next() async throws -> Received {
        while true {
            if let frame = try PDUFramer.nextFrame(in: &plaintext) { return try Self.read(frame) }
            let chunk = try await receive(upTo: 1 << 20)
            try await inTurn { [channel] in
                try await channel.writeInbound(ByteBuffer(bytes: chunk))
                await channel.testingEventLoop.run()
                while let decrypted = try await channel.readInbound(as: ByteBuffer.self) {
                    await self.append(decrypted)
                }
                try await self.drain()
            }
        }
    }

    private func append(_ decrypted: ByteBuffer) { plaintext.append(contentsOf: decrypted.readableBytesView) }

    private static func read(_ frame: PDUFramer.Frame) throws -> Received {
        switch frame {
        case .fastPath(let header, let body):
            var r = WireReader(body)
            let inHeader = Int(header >> 2) & 0x0F
            let count = inHeader == 0 ? Int(try r.u8()) : inHeader
            return .input(count: count, events: Array(r.rest()))
        case .tpkt(let packet):
            let payload = try X224.parseData(packet)
            var r = WireReader(payload)
            guard try r.u8() == 0x64 else { return .other(Array(payload)) }   // Send Data Request
            _ = try r.u16be()
            let channel = try r.u16be()
            _ = try r.u8()
            var length = Int(try r.u8())
            if length & 0x80 != 0 { length = (length & 0x7F) << 8 | Int(try r.u8()) }
            let data = try r.bytes(length)
            guard channel == ioChannel else {
                var chunk = WireReader(data)
                let total = Int(try chunk.u32le()), flags = try chunk.u32le()
                return .chunk(channel: channel, total: total, flags: flags, bytes: Array(chunk.rest()))
            }
            if case .data(let type, let body)? = try? SharePDU.parse(data).first {
                return .shareData(type: type, body: Array(body))
            }
            return .other(Array(data))
        }
    }

    /// The next whole message on a static virtual channel. What comes on
    /// others meanwhile is not looked at.
    func nextMessage(on channel: UInt16) async throws -> [UInt8] {
        var message: [UInt8] = []
        while true {
            guard case .chunk(channel, let total, let flags, let bytes) = try await next() else { continue }
            if flags & 0x01 != 0 { message = [] }
            message += bytes
            if flags & 0x02 != 0 {
                guard message.count == total else { throw RDPError.malformed("a message of \(total) bytes with \(message.count)") }
                return message
            }
        }
    }

    // MARK: TLS

    /// One thing at a time touches TLS, so that what it writes goes out in
    /// the order it was written.
    private func inTurn(_ work: @escaping @Sendable () async throws -> Void) async throws {
        let before = lastTurn
        let turn = Task {
            await before?.value
            try await work()
        }
        lastTurn = Task { _ = await turn.result }
        try await turn.value
    }

    private func drain() async throws {
        while let buffer = try await channel.readOutbound(as: ByteBuffer.self) {
            try await stream.send(Data(buffer.readableBytesView))
        }
    }

    // MARK: PDUs

    static func indication(_ channel: UInt16, _ payload: [UInt8]) -> [UInt8] {
        [0x68, 0, 1, UInt8(channel >> 8), UInt8(channel & 0xFF), 0x70] + PER.length(payload.count) + payload
    }

    /// The static channels the client asks for, in its order.
    static func channelNames(in connectInitial: [UInt8]) -> [String] {
        for start in connectInitial.indices.dropLast(8) where connectInitial[start] == 0x03 && connectInitial[start + 1] == 0xC0 {
            let length = Int(connectInitial[start + 2]) | Int(connectInitial[start + 3]) << 8
            let count = Int(connectInitial[start + 4])
            guard length == 8 + 12 * count, start + length <= connectInitial.count else { continue }
            return (0..<count).map { index in
                let name = connectInitial[(start + 8 + 12 * index)...].prefix(8).prefix { $0 != 0 }
                return String(decoding: name, as: UTF8.self)
            }
        }
        return []
    }

    /// No encryption, no channel joins, the I/O channel and those asked for.
    private static func connectResponse(channels names: [String]) -> [UInt8] {
        var blocks = WireWriter()
        blocks.u16le(0x0C01); blocks.u16le(16); blocks.u32le(0x0008_0004); blocks.u32le(1); blocks.u32le(8)
        blocks.u16le(0x0C02); blocks.u16le(12); blocks.u32le(0); blocks.u32le(0)
        let padding = names.count % 2
        blocks.u16le(0x0C03); blocks.u16le(UInt16(8 + 2 * (names.count + padding)))
        blocks.u16le(ioChannel); blocks.u16le(UInt16(names.count))
        for name in names { blocks.u16le(channels[name] ?? 0) }
        blocks.zeros(2 * padding)
        let conference: [UInt8] = [0x14, 0x76, 0x0A, 0x01, 0x01, 0x00, 0x01, 0xC0, 0x00] + Array("McDn".utf8)
            + PER.length(blocks.count) + blocks.data
        let parameters = ASN1.sequence([34, 3, 0, 1, 0, 1, 65528, 2].map(ASN1.integer))
        return ASN1.element(
            .application(102),
            ASN1.enumerated(0) + ASN1.integer(0) + parameters
                + ASN1.octetString([0x00] + PER.objectIdentifier(PER.t124Identifier)
                    + PER.length(conference.count) + conference))
    }
}

/// Holds up whoever comes to it until it is opened.
actor TestGate {
    private var isOpen = false
    private(set) var hasBeenReached = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        hasBeenReached = true
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        isOpen = true
        for visitor in waiting { visitor.resume() }
        waiting.removeAll()
    }
}

/// Follows a client's events, which only one loop can.
actor TestEvents {
    private(set) var all: [RDPEvent] = []
    private(set) var haveEnded = false

    init(of client: RDPClient) {
        Task {
            for await event in client.events { await self.note(event) }
            await self.finish()
        }
    }

    private func note(_ event: RDPEvent) { all.append(event) }
    private func finish() { haveEnded = true }

    /// Whether an event that `match` takes has come, waiting for it.
    func include(within limit: Duration = .seconds(10), _ match: @Sendable (RDPEvent) -> Bool) async -> Bool {
        await comesTrue(within: limit) { await self.all.contains(where: match) }
    }

    /// Why the session ended, once it has.
    func end(within limit: Duration = .seconds(10)) async -> RDPError? {
        _ = await include(within: limit) { if case .ended = $0 { true } else { false } }
        guard case .ended(let error)? = all.last else { return nil }
        return error
    }
}

/// Something that may be gone.
final class Weakly<Value: AnyObject>: @unchecked Sendable {
    weak var value: Value?
}

/// Waits for something to be so, and says whether it came to be.
func comesTrue(
    within limit: Duration = .seconds(10), _ condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while true {
        if await condition() { return true }
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
}

extension RDPConfiguration {
    /// Someone the test server takes in: with no password, it is not asked
    /// for a sign-in before the session.
    static let test = RDPConfiguration(host: "openscreens-test", username: "someone", password: "")
}

/// A session that is up: a client, and the server it is connected to.
struct TestSession {
    let client: RDPClient
    let server: TestServer
    let events: TestEvents
    /// The client's end of the connection.
    let stream: TestStream

    static func start(
        width: Int = 640, height: Int = 480, chunkSize: UInt32 = 1600, devices: RDPDevices = RDPDevices()
    ) async throws -> TestSession {
        let (clientEnd, serverEnd) = TestStream.pair()
        let server = TestServer(serverEnd, chunkSize: chunkSize)
        let client = RDPClient(configuration: .test, devices: devices, dial: { clientEnd }, trust: { _ in true })
        let events = TestEvents(of: client)
        async let accepted: Void = server.accept(width: width, height: height)
        try await client.connect()
        try await accepted
        return TestSession(client: client, server: server, events: events, stream: clientEnd)
    }
}
