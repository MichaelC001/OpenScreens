import Foundation
import RFBProtocol
import RFBTransport

/// The bytes a server sends, for tests that have no use for the details of
/// signing in.
enum ServerScript {
    static func uint16(_ value: Int) -> Data {
        Data([UInt8(value >> 8 & 0xff), UInt8(value & 0xff)])
    }

    static func uint32(_ value: Int) -> Data {
        uint16(value >> 16) + uint16(value)
    }

    /// All a server without a password says until its first update.
    static func signIn(width: Int = 64, height: Int = 48) -> Data {
        ProtocolVersion.v3_8.wireBytes()
            + Data([1, SecurityType.none.rawValue])
            + uint32(0)
            + uint16(width) + uint16(height)
            + PixelFormat.bgra8888.wireBytes()
            + uint32(0)
    }

    static func update(_ rectangles: [Data], announcing count: Int? = nil) -> Data {
        Data([0, 0]) + uint16(count ?? rectangles.count) + rectangles.reduce(Data(), +)
    }

    static func rectangle(
        _ encoding: Encoding, width: Int = 0, height: Int = 0, payload: Data = Data()
    ) -> Data {
        uint32(0) + uint16(width) + uint16(height)
            + uint32(Int(UInt32(bitPattern: encoding.rawValue))) + payload
    }

    static let bell = Data([2])

    static func cutText(_ text: String) -> Data {
        Data([3, 0, 0, 0]) + uint32(text.utf8.count) + Data(text.utf8)
    }

    /// The person at the Mac ended the session.
    static let endedAtTheMac = Data([0x14, 0]) + uint16(4) + uint16(1) + uint16(1)
}

extension TransportSession {
    /// Everything that is reported until the session ends, taking updates as
    /// whoever shows them does.
    func eventsUntilTheEnd() async -> [SessionEvent] {
        var all: [SessionEvent] = []
        for await event in events {
            all.append(event)
            if case .framebufferUpdate = event { try? await finishFramebufferUpdate() }
        }
        return all
    }
}

/// Runs `operation`, and gives up on it after `limit`.
func atMost<Value: Sendable>(
    _ limit: Duration, _ operation: @escaping @Sendable () async -> Value
) async -> Value? {
    await withTaskGroup(of: Value?.self) { group in
        group.addTask { await operation() }
        group.addTask {
            try? await Task.sleep(for: limit)
            return nil
        }
        defer { group.cancelAll() }
        return await group.next() ?? nil
    }
}
