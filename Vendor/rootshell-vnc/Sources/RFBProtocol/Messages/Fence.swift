import Foundation

/// A mark in the stream of messages, for a server to learn when the client
/// has taken everything that came before it.
///
/// It comes as a request (message type 248) and is sent back with the same
/// payload. From the time that takes, a server that sends updates without
/// being asked for each one finds out how many the connection and the client
/// can take.
public struct Fence: Sendable, Equatable {
    public static let messageType: UInt8 = 248
    /// What follows the message type, up to the payload.
    public static let headerSize = 8
    public static let maximumPayloadSize = 64

    /// The answer is wanted once everything before the fence has been taken.
    public static let blockBefore: UInt32 = 1 << 0
    /// Nothing after the fence is to be looked at before it is answered.
    public static let blockAfter: UInt32 = 1 << 1
    /// Set in a request, and not in the answer to one.
    public static let request: UInt32 = 1 << 31

    public var flags: UInt32
    public var payload: Data

    public init(flags: UInt32, payload: Data) {
        self.flags = flags
        self.payload = payload
    }

    /// The answer to this fence by a client that handles one message after
    /// another, or nil when none is wanted.
    ///
    /// The flags such a client keeps to are the two about order. The others
    /// are left out of the answer, which is how the server learns that they
    /// are not known here.
    public var answer: Fence? {
        guard flags & Self.request != 0, payload.count <= Self.maximumPayloadSize else { return nil }
        return Fence(flags: flags & (Self.blockBefore | Self.blockAfter), payload: payload)
    }
}
