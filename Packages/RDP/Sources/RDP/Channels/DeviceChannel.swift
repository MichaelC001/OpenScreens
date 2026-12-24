import Foundation

/// The channel this device's folders are shared over ([MS-RDPEFS]): each one
/// is a drive to the server, which sends its requests about files here.
struct DeviceChannel {
    let channel: UInt16
    private let clientName: String

    /// Whether the server takes devices now. It does once it has said what
    /// it can do and, where it tells of it, somebody has signed in.
    private(set) var takesDevices = false
    /// Whether it can take folders at all. A PC that is told not to by its
    /// administrator leaves them out of what it says it can do.
    private(set) var takesFolders = false
    private var tellsOfSignIn = false
    private var isSignedIn = false
    private var isConfirmed = false

    enum Event: Equatable {
        case reply([UInt8])
        /// The server starts from the beginning, and knows of no device yet.
        case restarted
        /// It takes devices from now on.
        case ready
        /// Whether it has taken one.
        case answered(device: UInt32, status: FileStatus)
        case request(DriveRequest, device: UInt32, file: UInt32, completion: UInt32)
    }

    private static let core: UInt16 = 0x4472
    private enum Packet: UInt16 {
        case serverAnnounce = 0x496E
        case clientIDConfirm = 0x4343
        case clientName = 0x434E
        case deviceListAnnounce = 0x4441
        case deviceReply = 0x6472
        case request = 0x4952
        case completion = 0x4943
        case serverCapability = 0x5350
        case clientCapability = 0x4350
        case deviceListRemove = 0x444D
        case signedIn = 0x554C
    }

    /// Version 1.13, in which a write may be to the end of a file.
    private static let version: (major: UInt16, minor: UInt16) = (1, 13)

    init(channel: UInt16, clientName: String) {
        self.channel = channel
        self.clientName = clientName
    }

    private static func pdu(_ packet: Packet, _ body: (inout WireWriter) -> Void = { _ in }) -> [UInt8] {
        var w = WireWriter(capacity: 64)
        w.u16le(core)
        w.u16le(packet.rawValue)
        body(&w)
        return Array(w.data)
    }

    mutating func receive(_ message: Data) throws -> [Event] {
        var r = WireReader(message)
        // The other component there is has to do with printers.
        guard try r.u16le("a device message") == Self.core, let packet = Packet(rawValue: try r.u16le()) else { return [] }
        switch packet {
        case .serverAnnounce:
            _ = try r.u16le("the version of device sharing")
            let minor = try r.u16le()
            let id = try r.u32le()
            takesDevices = false
            isSignedIn = false
            isConfirmed = false
            return [.restarted, .reply(Self.pdu(.clientIDConfirm) { w in
                w.u16le(Self.version.major)
                w.u16le(Self.version.minor)
                // Servers older than this want a number made up here.
                w.u32le(minor >= 12 ? id : UInt32.random(in: 1...UInt32.max))
            }), .reply(Self.pdu(.clientName) { w in
                let name = clientName.utf16LEBytesWithNull
                w.u32le(1)                  // Unicode
                w.u32le(0)
                w.u32le(UInt32(name.count))
                w.bytes(name)
            })]

        case .serverCapability:
            let count = Int(try r.u16le("the capabilities of device sharing"))
            _ = try r.u16le()
            takesFolders = false
            tellsOfSignIn = false
            for _ in 0..<count where r.remaining >= 8 {
                let type = try r.u16le()
                let length = Int(try r.u16le())
                guard length >= 8 else { throw RDPError.malformed("a device capability of \(length) bytes") }
                var set = try r.sub(length - 4, "a device capability")
                switch type {
                case 0x0001:
                    try set.skip(4 + 8 + 4 + 8)
                    tellsOfSignIn = try set.u32le() & 0x04 != 0
                case 0x0004:
                    takesFolders = true
                default:
                    break
                }
            }
            return [.reply(capabilities())] + readiness()

        case .clientIDConfirm:
            isConfirmed = true
            return readiness()

        case .signedIn:
            isSignedIn = true
            return readiness()

        case .deviceReply:
            let device = try r.u32le("the answer about a device")
            return [.answered(device: device, status: FileStatus(try r.u32le()))]

        case .request:
            let device = try r.u32le("a request about a file")
            let file = try r.u32le()
            let completion = try r.u32le()
            let major = try r.u32le()
            let minor = try r.u32le()
            let request = try DriveRequest.parse(major: major, minor: minor, &r)
            return [.request(request, device: device, file: file, completion: completion)]

        case .clientName, .deviceListAnnounce, .completion, .clientCapability, .deviceListRemove:
            return []
        }
    }

    private mutating func readiness() -> [Event] {
        guard !takesDevices, isConfirmed, isSignedIn || !tellsOfSignIn else { return [] }
        takesDevices = true
        return [.ready]
    }

    private func capabilities() -> [UInt8] {
        Self.pdu(.clientCapability) { w in
            w.u16le(2)
            w.u16le(0)
            // In general
            w.u16le(0x0001)
            w.u16le(44)
            w.u32le(2)
            w.u32le(0)                      // the operating system, which nobody reads
            w.u32le(0)
            w.u16le(Self.version.major)
            w.u16le(Self.version.minor)
            w.u32le(0x0000_FFFF & ~0xC000)  // every request but those about security
            w.u32le(0)
            w.u32le(0x0000_0007)            // devices come and go, and a sign-in is told of
            w.u32le(0x0000_0001)            // several reads and writes at once
            w.u32le(0)
            w.u32le(0)                      // none is needed to sign in with
            // Folders, with names as long as they are
            w.u16le(0x0004)
            w.u16le(8)
            w.u32le(2)
        }
    }

    /// Tells the server of folders to show as drives.
    static func announce(_ folders: [(device: UInt32, name: String, shortName: String)]) -> [UInt8] {
        pdu(.deviceListAnnounce) { w in
            w.u32le(UInt32(folders.count))
            for folder in folders {
                w.u32le(0x0000_0008)        // a file system
                w.u32le(folder.device)
                w.bytes(folder.shortName.utf8)
                w.zeros(8 - folder.shortName.utf8.count)
                // In full. [MS-RDPEFS] has it as Unicode, by which it means
                // UTF-16 everywhere else. Windows reads UTF-8 here, and of
                // anything else the first letter.
                let name = Array(folder.name.utf8) + [0]
                w.u32le(UInt32(name.count))
                w.bytes(name)
            }
        }
    }

    static func remove(_ devices: [UInt32]) -> [UInt8] {
        pdu(.deviceListRemove) { w in
            w.u32le(UInt32(devices.count))
            devices.forEach { w.u32le($0) }
        }
    }

    /// The answer to a request.
    static func completion(device: UInt32, completion: UInt32, _ answer: DriveAnswer) -> [UInt8] {
        pdu(.completion) { w in
            w.u32le(device)
            w.u32le(completion)
            w.u32le(answer.status.code)
            w.bytes(answer.body)
        }
    }

    /// The name in short, for servers that take no other, as xrdp does: seven
    /// letters, and none twice.
    static func shortName(of name: String, besides taken: [String]) -> String {
        let plain = name.folding(options: .diacriticInsensitive, locale: nil)
        let short = String(plain.map { $0.isASCII && $0.isLetter || $0.isNumber && $0.isASCII || "-_.".contains($0) ? $0 : "_" }.prefix(7))
        guard taken.contains(short) else { return short }
        return (2...).lazy.map { "\(short.prefix(7 - "\($0)".count))\($0)" }.first { !taken.contains($0) }!
    }

    /// A name for a drive, without what the server would refuse it for.
    static func driveName(_ name: String) -> String {
        let name = String(name.map { "<>\"/\\|:*?".contains($0) || $0.isNewline ? "_" : $0 })
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Folder" : String(name.prefix(64))
    }
}
