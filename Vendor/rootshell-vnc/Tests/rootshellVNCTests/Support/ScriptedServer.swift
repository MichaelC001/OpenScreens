import Foundation
import RFBProtocol
import RFBTransport

/// The other end of a connection, in memory: a VNC server that signs anyone
/// in and keeps what it was sent.
actor ScriptedServer: RFBConnection {
    private var bytes: Data
    private var offset = 0
    private var readers: [CheckedContinuation<Void, Never>] = []
    private var stalledSenders: [CheckedContinuation<Void, Never>] = []
    private var takesWhatIsSent = true
    private var hasEnded = false
    private(set) var isClosed = false
    private(set) var sent = Data()

    init(_ bytes: Data = ScriptedServer.handshake()) {
        self.bytes = bytes
    }

    /// A server that wants no password and shows a small desktop.
    static func handshake(width: UInt16 = 64, height: UInt16 = 48) -> Data {
        var data = ProtocolVersion.v3_8.wireBytes()
        data.append(contentsOf: [1, SecurityType.none.rawValue])
        data.append(contentsOf: [0, 0, 0, 0])
        for value in [width, height] {
            data.append(contentsOf: [UInt8(value >> 8), UInt8(value & 0xff)])
        }
        data.append(PixelFormat.bgra8888.wireBytes())
        data.append(contentsOf: [0, 0, 0, 4])
        data.append(Data("test".utf8))
        return data
    }

    /// A server that turns the viewer away once it has signed in.
    static func refusal() -> Data {
        var data = ProtocolVersion.v3_8.wireBytes()
        data.append(contentsOf: [1, SecurityType.none.rawValue])
        data.append(contentsOf: [0, 0, 0, 1, 0, 0, 0, 2])
        data.append(Data("no".utf8))
        return data
    }

    // MARK: What a test does to it

    func say(_ data: Data) {
        bytes.append(data)
        wake()
    }

    /// The server goes away.
    func leave() {
        hasEnded = true
        wake()
    }

    /// Nothing more is taken from the client, as when the network has gone.
    func stopTaking() {
        takesWhatIsSent = false
    }

    /// The keys and buttons it was sent, in order: `+61` for `a` going down,
    /// `-61` for it coming up, `*1` for a pointer with the first button down.
    func input() -> [String] {
        var input: [String] = []
        var rest = sent[...]
        // The version, the security type and ClientInit come first.
        rest = rest.dropFirst(12 + 1 + 1)
        while let type = rest.first {
            let length: Int
            switch type {
            case 0: length = 20
            case 2:
                guard rest.count >= 4 else { return input }
                let count = Int(rest[rest.startIndex + 2]) << 8 | Int(rest[rest.startIndex + 3])
                length = 4 + count * 4
            case 3: length = 10
            case 4: length = 8
            case 5: length = 6
            default: return input + ["?\(type)"]
            }
            guard rest.count >= length else { return input }
            let message = [UInt8](rest.prefix(length))
            if type == 4 {
                let key = message[4...].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                input.append((message[1] == 0 ? "-" : "+") + String(key, radix: 16))
            } else if type == 5 {
                input.append("*\(message[1])")
            }
            rest = rest.dropFirst(length)
        }
        return input
    }

    // MARK: RFBConnection

    func connect() async throws {
        if isClosed { throw VNCProtocolError.connectionClosed }
    }

    func read(exactly count: Int) async throws -> Data {
        while bytes.count - offset < count { try await waitForMore() }
        return take(count)
    }

    func read(upTo maxCount: Int) async throws -> Data {
        while bytes.count == offset { try await waitForMore() }
        return take(min(maxCount, bytes.count - offset))
    }

    func send(_ data: Data) async throws {
        if isClosed { throw VNCProtocolError.connectionClosed }
        while !takesWhatIsSent, !isClosed {
            await withCheckedContinuation { stalledSenders.append($0) }
        }
        if isClosed { throw VNCProtocolError.connectionClosed }
        sent.append(data)
    }

    func close() {
        isClosed = true
        wake()
        let senders = stalledSenders
        stalledSenders = []
        for sender in senders { sender.resume() }
    }

    func setDisconnectHandler(_ handler: (@Sendable (VNCProtocolError) -> Void)?) {}

    private func waitForMore() async throws {
        if isClosed || hasEnded { throw VNCProtocolError.connectionClosed }
        await withCheckedContinuation { readers.append($0) }
        if isClosed { throw VNCProtocolError.connectionClosed }
    }

    private func wake() {
        let waiting = readers
        readers = []
        for reader in waiting { reader.resume() }
    }

    private func take(_ count: Int) -> Data {
        defer { offset += count }
        return bytes.subdata(in: offset..<(offset + count))
    }
}

/// Waits for something to come true, looking often.
@MainActor
func eventually(
    within limit: Duration = .seconds(5), _ condition: @MainActor () async -> Bool
) async -> Bool {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}
