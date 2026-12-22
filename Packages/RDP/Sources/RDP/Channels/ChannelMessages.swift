import Foundation

/// Puts the messages of the static virtual channels together from the chunks
/// they come in.
struct ChannelMessages {

    struct Message {
        var data = Data()
        /// It was longer than what is kept, and `data` is only its beginning.
        var isCutShort = false
    }

    /// The longest message kept. The clipboard brings a text of any length in
    /// one; this is a text of 33 million characters.
    var longest = 64 << 20

    /// What has come of the message on each channel.
    private(set) var unfinished: [UInt16: Message] = [:]

    /// Takes a chunk, and gives the message it is the last of.
    ///
    /// `total` is how long the server says the message will be.
    mutating func add(_ chunk: Data, total: Int, flags: UInt32, on channel: UInt16) -> Message? {
        var message = unfinished.removeValue(forKey: channel) ?? Message()
        if flags & 0x01 != 0 {
            message = Message()
            message.data.reserveCapacity(min(total, 1 << 20))
        }
        if !message.isCutShort { message.data.append(chunk) }
        if max(total, message.data.count) > longest { message.isCutShort = true }
        if flags & 0x02 != 0 { return message }
        unfinished[channel] = message
        return nil
    }
}
