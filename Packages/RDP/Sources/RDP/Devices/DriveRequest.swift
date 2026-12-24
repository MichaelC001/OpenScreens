import Foundation

/// What the server asks of a drive: the requests of [MS-RDPEFS] 2.2.3.3.
enum DriveRequest: Equatable {
    case create(Create)
    case close
    case read(length: Int, offset: UInt64)
    /// `offset` is nil to write at the end of the file, wherever that is.
    case write(Data, offset: UInt64?)
    case control(code: UInt32)
    case queryVolume(UInt32)
    case setVolume(UInt32, length: UInt32)
    case queryInformation(UInt32)
    case setInformation(UInt32, Data)
    /// The first file of a directory that `pattern` matches, or with none
    /// the next after the last one given.
    case queryDirectory(UInt32, pattern: String?)
    case notifyChange
    case lock(Lock)
    /// Something that is not in the protocol.
    case unknown

    struct Create: Equatable {
        var path = ""
        var access: UInt32 = 0
        var attributes: UInt32 = 0
        var disposition = Disposition.open
        var options: UInt32 = 0
    }

    /// What is to happen when the file is there, and when it is not.
    enum Disposition: UInt32 {
        case supersede, open, create, openIf, overwrite, overwriteIf
    }

    struct Lock: Equatable {
        enum Operation: UInt32 { case shared = 2, exclusive, unlock, unlockMultiple }
        var operation: Operation
        /// Whether to wait for whoever holds the range.
        var waits: Bool
        var ranges: [Range]

        struct Range: Equatable {
            var offset: UInt64
            var length: UInt64
        }
    }

    /// Reads what follows the header of a request.
    static func parse(major: UInt32, minor: UInt32, _ r: inout WireReader) throws -> DriveRequest {
        switch major {
        case 0x00:
            let access = try r.u32le("a create request")
            _ = try r.u64le()                       // the size to make room for
            let attributes = try r.u32le()
            _ = try r.u32le()                       // how it may be shared
            let disposition = try r.u32le()
            let options = try r.u32le()
            let path = try Self.path(&r, count: Int(try r.u32le()))
            guard let disposition = Disposition(rawValue: disposition) else { return .unknown }
            return .create(Create(
                path: path, access: access, attributes: attributes, disposition: disposition, options: options))
        case 0x02:
            return .close
        case 0x03:
            let length = Int(try r.u32le("a read request"))
            return .read(length: length, offset: try r.u64le())
        case 0x04:
            let length = Int(try r.u32le("a write request"))
            let offset = try r.u64le()
            try r.skip(20)
            return .write(Data(try r.bytes(length, "the data to write")), offset: offset == .max ? nil : offset)
        case 0x05:
            return .queryInformation(try r.u32le("a query"))
        case 0x06:
            let kind = try r.u32le("file information to set")
            let length = Int(try r.u32le())
            try r.skip(24)
            return .setInformation(kind, Data(try r.bytes(length)))
        case 0x0A:
            return .queryVolume(try r.u32le("a volume query"))
        case 0x0B:
            let kind = try r.u32le("volume information to set")
            return .setVolume(kind, length: try r.u32le())
        case 0x0C where minor == 1:
            let kind = try r.u32le("a directory query")
            let isFirst = try r.u8() != 0
            let count = Int(try r.u32le())
            try r.skip(23)
            guard isFirst else { return .queryDirectory(kind, pattern: nil) }
            let path = try Self.path(&r, count: count)
            // Where to look is the directory that was opened; what to look
            // for is what comes last.
            let pattern = path.split(omittingEmptySubsequences: false) { $0 == "\\" || $0 == "/" }.last.map(String.init) ?? ""
            return .queryDirectory(kind, pattern: pattern.isEmpty ? "*" : pattern)
        case 0x0C where minor == 2:
            return .notifyChange
        case 0x0E:
            _ = try r.u32le("a control request")
            _ = try r.u32le()
            return .control(code: try r.u32le())
        case 0x11:
            let operation = try r.u32le("a lock request")
            let flags = try r.u32le()
            let count = Int(try r.u32le())
            try r.skip(20)
            guard let operation = Lock.Operation(rawValue: operation), count <= r.remaining / 16 else { return .unknown }
            var ranges: [Lock.Range] = []
            for _ in 0..<count {
                let length = try r.u64le()
                ranges.append(Lock.Range(offset: try r.u64le(), length: length))
            }
            return .lock(Lock(operation: operation, waits: flags & 1 != 0, ranges: ranges))
        default:
            return .unknown
        }
    }

    /// Text with a null at its end, which is not always all there.
    private static func path(_ r: inout WireReader, count: Int) throws -> String {
        try r.utf16le(byteCount: min(count, r.remaining), "a path")
    }

    /// In short, for the log. What is in a file is nobody's business.
    var summary: String {
        switch self {
        case .create(let create): "create \(create.path) \(create.disposition) access \(String(create.access, radix: 16)) options \(String(create.options, radix: 16))"
        case .read(let length, let offset): "read \(length) at \(offset)"
        case .write(let data, let offset): "write \(data.count) at \(offset.map(String.init) ?? "the end")"
        case .setInformation(let kind, let data): "setInformation \(kind), \(data.count) bytes"
        default: "\(self)"
        }
    }

    /// The answer to a request that could not be met. It has the fields the
    /// server looks for all the same.
    func failure(_ status: FileStatus) -> DriveAnswer {
        switch self {
        case .setInformation(_, let data): .length(data.count, status)
        case .setVolume(_, let length): .length(Int(length), status)
        default: .length(0, status)
        }
    }
}

/// The answer to a request: how it went, and what follows that in the message.
struct DriveAnswer: Equatable {
    var status = FileStatus.success
    var body = Data()

    /// An answer with a length and nothing that it is the length of.
    ///
    /// The byte behind it is optional padding by [MS-RDPEFS], and none in
    /// practice: Windows takes an answer about a folder that is shorter for
    /// a broken one, and lets go of all drives.
    static func length(_ length: Int, _ status: FileStatus = .success) -> DriveAnswer {
        var w = WireWriter(capacity: 5)
        w.u32le(UInt32(length))
        w.u8(0)
        return DriveAnswer(status: status, body: w.data)
    }

    /// A structure the server asked for, behind its length.
    static func buffer(_ write: (inout WireWriter) -> Void) -> DriveAnswer {
        var content = WireWriter(capacity: 128)
        write(&content)
        var w = WireWriter(capacity: content.count + 4)
        w.u32le(UInt32(content.count))
        w.bytes(content.data)
        return DriveAnswer(body: w.data)
    }
}
