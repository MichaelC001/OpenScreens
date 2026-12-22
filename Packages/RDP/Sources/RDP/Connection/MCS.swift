import Foundation

/// T.125 Multipoint Communication Service: the channels RDP's traffic is
/// sent on, and the connect PDUs that carry GCC's conference data, which is
/// where client and server describe themselves to each other.
enum MCS {

    static let userIDBase = 1001

    // MARK: Connect

    static func connectInitial(gccUserData: [UInt8]) -> [UInt8] {
        func parameters(_ values: [Int]) -> [UInt8] {
            ASN1.sequence(values.map(ASN1.integer))
        }
        let contents: [[UInt8]] = [
            ASN1.octetString([0x01]),
            ASN1.octetString([0x01]),
            ASN1.boolean(true),
            parameters([34, 2, 0, 1, 0, 1, 65535, 2]),
            parameters([1, 1, 1, 1, 0, 1, 1056, 2]),
            parameters([65535, 64535, 65535, 1, 0, 1, 65535, 2]),
            ASN1.octetString(gccUserData),
        ]
        return ASN1.element(.application(101), contents.flatMap { $0 })
    }

    /// The GCC Conference Create Request around the client's data blocks.
    static func conferenceCreateRequest(clientData: [UInt8]) -> [UInt8] {
        var connectPDU: [UInt8] = [0x00, 0x08]
        connectPDU += PER.numericString("1", minimum: 1)
        connectPDU += [0x00]          // padding
        connectPDU += [0x01]          // one set of user data
        connectPDU += [0xC0]          // value present, h221NonStandard
        connectPDU += PER.octetString(Array("Duca".utf8), minimum: 4)
        connectPDU += PER.length(clientData.count)
        connectPDU += clientData
        return [0x00] + PER.objectIdentifier(PER.t124Identifier) + PER.length(connectPDU.count) + connectPDU
    }

    /// The server's data blocks, out of its Connect Response.
    static func parseConnectResponse(_ data: Data) throws -> Data {
        let response = try ASN1.parse(data)
        guard response.tag == .application(102) else {
            throw RDPError.malformed("the server did not answer with an MCS Connect Response")
        }
        let fields = try response.children()
        guard fields.count >= 4 else { throw RDPError.truncated("the MCS Connect Response") }
        let result = try fields[0].integerValue()
        guard result == 0 else {
            throw RDPError.malformed("the server refused the MCS connection (result \(result))")
        }
        let gcc = try fields[3].octets()

        var per = PER.Reader(gcc)
        _ = try per.choice()
        try per.objectIdentifier(expecting: PER.t124Identifier)
        _ = try per.length()
        _ = try per.choice()                      // conferenceCreateResponse
        _ = try per.integer16(minimum: 1001)      // node
        _ = try per.integer()                     // tag
        _ = try per.enumerated()                  // result
        _ = try per.numberOfSets()
        _ = try per.choice()
        let key = try per.octetString(minimum: 4)
        guard Array(key) == Array("McDn".utf8) else {
            throw RDPError.malformed("the conference response is not from an RDP server")
        }
        let length = try per.length()
        let blocks = per.rest()
        guard blocks.count >= length else { throw RDPError.truncated("the server's data blocks") }
        return Data(blocks.prefix(length))
    }

    // MARK: Domain PDUs

    static let erectDomainRequest: [UInt8] = [0x04, 0x01, 0x00, 0x01, 0x00]
    static let attachUserRequest: [UInt8] = [0x28]

    static func channelJoinRequest(user: UInt16, channel: UInt16) -> [UInt8] {
        [0x38] + PER.integer16(Int(user), minimum: userIDBase) + [UInt8(channel >> 8), UInt8(channel & 0xFF)]
    }

    static func sendDataRequest(user: UInt16, channel: UInt16, _ payload: [UInt8]) -> [UInt8] {
        [0x64] + PER.integer16(Int(user), minimum: userIDBase)
            + [UInt8(channel >> 8), UInt8(channel & 0xFF), 0x70]
            + PER.length(payload.count) + payload
    }

    enum DomainPDU: Equatable {
        case attachUserConfirm(result: Int, user: UInt16?)
        case channelJoinConfirm(result: Int, channel: UInt16)
        case sendDataIndication(channel: UInt16, data: Data)
        case disconnectProviderUltimatum(reason: Int)
        case other(Int)
    }

    static func parseDomainPDU(_ data: Data) throws -> DomainPDU {
        var r = WireReader(data)
        let first = try r.u8("an MCS PDU")
        let type = Int(first >> 2)
        switch type {
        case 11:
            let result = Int(try r.u8("the attach result"))
            guard first & 0x02 != 0 else { return .attachUserConfirm(result: result, user: nil) }
            let id = Int(try r.u16be("the user id")) + userIDBase
            guard let user = UInt16(exactly: id) else { throw RDPError.malformed("the user id \(id)") }
            return .attachUserConfirm(result: result, user: user)
        case 15:
            let result = Int(try r.u8("the join result"))
            _ = try r.u16be("the initiator")
            let requested = try r.u16be("the requested channel")
            let channel = first & 0x02 != 0 && r.remaining >= 2 ? try r.u16be() : requested
            return .channelJoinConfirm(result: result, channel: channel)
        case 26:
            _ = try r.u16be("the initiator")
            let channel = try r.u16be("the channel")
            _ = try r.u8("the priority")
            var length = Int(try r.u8("the data length"))
            if length & 0x80 != 0 {
                length = (length & 0x7F) << 8 | Int(try r.u8("the data length"))
            }
            return .sendDataIndication(channel: channel, data: try r.bytes(length, "MCS data"))
        case 8:
            // The reason straddles the first two bytes.
            let second = r.isAtEnd ? 0 : try r.u8()
            return .disconnectProviderUltimatum(reason: Int(first & 0x01) << 1 | Int(second >> 7))
        default:
            return .other(type)
        }
    }
}

/// What the server said about itself in the conference response.
struct ServerData {
    var version: UInt32 = 0
    var earlyCapabilityFlags: UInt32 = 0
    var encryptionMethod: UInt32 = 0
    var ioChannel: UInt16 = 1003
    var channelIDs: [UInt16] = []
    var messageChannel: UInt16?

    var skipsChannelJoin: Bool { earlyCapabilityFlags & 0x08 != 0 }

    static func parse(_ blocks: Data) throws -> ServerData {
        var result = ServerData()
        var r = WireReader(blocks)
        while r.remaining >= 4 {
            let type = try r.u16le("a server data block")
            let length = Int(try r.u16le("a server data block"))
            guard length >= 4 else { throw RDPError.malformed("a server data block of \(length) bytes") }
            var block = try r.sub(length - 4, "a server data block")
            switch type {
            case 0x0C01:
                result.version = try block.u32le()
                if block.remaining >= 4 { _ = try block.u32le() }
                if block.remaining >= 4 { result.earlyCapabilityFlags = try block.u32le() }
            case 0x0C02:
                result.encryptionMethod = try block.u32le()
            case 0x0C03:
                result.ioChannel = try block.u16le()
                let count = Int(try block.u16le())
                for _ in 0..<count { result.channelIDs.append(try block.u16le()) }
            case 0x0C04:
                result.messageChannel = try block.u16le()
            default:
                break
            }
        }
        return result
    }
}
