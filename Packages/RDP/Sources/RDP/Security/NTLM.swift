import Foundation

/// The client side of NTLM version 2 ([MS-NLMP]), which CredSSP signs in
/// with: three messages to prove the password without sending it, and then
/// sealing, which protects the messages CredSSP sends after them.
///
/// Only what CredSSP needs is here: NTLMv2 with extended session security,
/// 128-bit keys and key exchange, which is what every Windows since Vista
/// asks for.
struct NTLMClient {

    struct Flags: OptionSet {
        let rawValue: UInt32
        static let unicode = Flags(rawValue: 0x0000_0001)
        static let requestTarget = Flags(rawValue: 0x0000_0004)
        static let sign = Flags(rawValue: 0x0000_0010)
        static let seal = Flags(rawValue: 0x0000_0020)
        static let ntlm = Flags(rawValue: 0x0000_0200)
        static let alwaysSign = Flags(rawValue: 0x0000_8000)
        static let extendedSessionSecurity = Flags(rawValue: 0x0008_0000)
        static let targetInfo = Flags(rawValue: 0x0080_0000)
        static let version = Flags(rawValue: 0x0200_0000)
        static let key128 = Flags(rawValue: 0x2000_0000)
        static let keyExchange = Flags(rawValue: 0x4000_0000)
        static let key56 = Flags(rawValue: 0x8000_0000)

        static let requested: Flags = [
            .unicode, .requestTarget, .sign, .seal, .ntlm, .alwaysSign,
            .extendedSessionSecurity, .targetInfo, .version, .key128, .keyExchange, .key56,
        ]
    }

    /// AV_PAIR identifiers of the target information a challenge carries.
    enum AVPair: UInt16 {
        case end = 0
        case nbComputerName = 1
        case nbDomainName = 2
        case dnsComputerName = 3
        case dnsDomainName = 4
        case dnsTreeName = 5
        case flags = 6
        case timestamp = 7
        case singleHost = 8
        case targetName = 9
        case channelBindings = 10
    }

    static let signature: [UInt8] = Array("NTLMSSP".utf8) + [0]
    /// Windows 10, as the version this client says it follows.
    static let version: [UInt8] = [10, 0, 0x61, 0x4A, 0, 0, 0, 0x0F]

    let user: String
    let domain: String
    let password: String
    let workstation: String

    private(set) var negotiateMessage: [UInt8] = []
    private(set) var challengeMessage: [UInt8] = []
    private(set) var negotiatedFlags: Flags = []
    /// What the server said its name was, for showing the user.
    private(set) var serverNames: [AVPair: String] = [:]

    private var clientSigningKey: [UInt8] = []
    private var serverSigningKey: [UInt8] = []
    private var clientSealing: RC4?
    private var serverSealing: RC4?
    private var clientSequence: UInt32 = 0
    private var serverSequence: UInt32 = 0

    /// For tests: fixed values in place of the random ones.
    var fixedClientChallenge: [UInt8]?
    var fixedSessionKey: [UInt8]?
    var fixedTimestamp: UInt64?

    init(user: String, domain: String, password: String, workstation: String) {
        self.user = user
        self.domain = domain
        self.password = password
        self.workstation = workstation
    }

    // MARK: Messages

    mutating func negotiate() -> [UInt8] {
        var w = WireWriter(capacity: 40)
        w.bytes(Self.signature)
        w.u32le(1)
        w.u32le(Flags.requested.rawValue)
        // No domain or workstation is supplied here; they come with the
        // authentication.
        w.zeros(8)
        w.zeros(8)
        w.bytes(Self.version)
        negotiateMessage = Array(w.data)
        return negotiateMessage
    }

    struct Challenge {
        var flags: Flags
        var serverChallenge: [UInt8]
        var targetInfo: [(id: UInt16, value: [UInt8])]
    }

    static func parseChallenge(_ message: [UInt8]) throws -> Challenge {
        var r = WireReader(Data(message))
        guard Array(try r.bytes(8, "the NTLM signature")) == signature,
              try r.u32le("the NTLM message type") == 2 else {
            throw RDPError.malformed("the server's NTLM challenge is not one")
        }
        _ = try r.u16le(); _ = try r.u16le(); _ = try r.u32le()  // target name
        let flags = Flags(rawValue: try r.u32le("the NTLM flags"))
        let serverChallenge = Array(try r.bytes(8, "the server challenge"))
        try r.skip(8)
        var targetInfo: [(UInt16, [UInt8])] = []
        if flags.contains(.targetInfo) {
            let length = Int(try r.u16le())
            _ = try r.u16le()
            let offset = Int(try r.u32le())
            guard offset >= 0, length >= 0, offset + length <= message.count else {
                throw RDPError.truncated("the NTLM target information")
            }
            var info = WireReader(Data(message[offset..<offset + length]))
            while !info.isAtEnd {
                let id = try info.u16le("an AV pair")
                let size = Int(try info.u16le("an AV pair"))
                if id == AVPair.end.rawValue { break }
                targetInfo.append((id, Array(try info.bytes(size, "an AV pair"))))
            }
        }
        return Challenge(flags: flags, serverChallenge: serverChallenge, targetInfo: targetInfo)
    }

    /// The NT hash keyed with the user and domain: what NTLMv2 proves
    /// knowledge of.
    static func ntowfv2(password: String, user: String, domain: String) -> [UInt8] {
        let ntHash = MD4.hash(password.utf16LEBytes)
        return Hash.hmacMD5(key: ntHash, (user.uppercased() + domain).utf16LEBytes)
    }

    /// Answers the server's challenge.
    ///
    /// - Parameters:
    ///   - channelBindings: The MD5 of the TLS channel bindings, which ties
    ///     this sign-in to the TLS connection it is made over.
    ///   - targetName: The service principal name, `TERMSRV/host`.
    mutating func authenticate(
        challenge message: [UInt8], channelBindings: [UInt8]?, targetName: String?
    ) throws -> [UInt8] {
        challengeMessage = message
        let challenge = try Self.parseChallenge(message)
        negotiatedFlags = challenge.flags
        guard challenge.flags.contains(.extendedSessionSecurity) || challenge.flags.contains(.ntlm) else {
            throw RDPError.unsupported("the server's NTLM does not offer NTLMv2")
        }

        for pair in challenge.targetInfo {
            guard let id = AVPair(rawValue: pair.id) else { continue }
            switch id {
            case .nbComputerName, .nbDomainName, .dnsComputerName, .dnsDomainName:
                serverNames[id] = String.decodingUTF16LE(Data(pair.value))
            default:
                break
            }
        }

        // The target information goes back with the response, with what this
        // client adds to it.
        var timestamp: [UInt8]?
        var pairs: [(UInt16, [UInt8])] = []
        var avFlags: UInt32 = 0
        for pair in challenge.targetInfo {
            switch pair.id {
            case AVPair.timestamp.rawValue:
                timestamp = pair.value
                pairs.append(pair)
            case AVPair.flags.rawValue where pair.value.count == 4:
                avFlags = UInt32(pair.value[0]) | UInt32(pair.value[1]) << 8
                    | UInt32(pair.value[2]) << 16 | UInt32(pair.value[3]) << 24
            case AVPair.channelBindings.rawValue, AVPair.targetName.rawValue:
                break
            default:
                pairs.append(pair)
            }
        }
        // With a timestamp the server can check a MIC, and says it has one.
        let sendsMIC = timestamp != nil
        if sendsMIC { avFlags |= 0x0000_0002 }
        if avFlags != 0 {
            var value = WireWriter(capacity: 4)
            value.u32le(avFlags)
            pairs.append((AVPair.flags.rawValue, Array(value.data)))
        }
        pairs.append((AVPair.channelBindings.rawValue, channelBindings ?? [UInt8](repeating: 0, count: 16)))
        if let targetName {
            pairs.append((AVPair.targetName.rawValue, targetName.utf16LEBytes))
        }
        var serverName = WireWriter(capacity: 256)
        for (id, value) in pairs {
            serverName.u16le(id)
            serverName.u16le(UInt16(value.count))
            serverName.bytes(value)
        }
        serverName.u32le(0)  // MsvAvEOL

        let time: [UInt8] = timestamp ?? {
            var w = WireWriter(capacity: 8)
            w.u64le(fixedTimestamp ?? Self.fileTime(Date()))
            return Array(w.data)
        }()
        let clientChallenge = fixedClientChallenge ?? Hash.random(8)

        let responseKey = Self.ntowfv2(password: password, user: user, domain: domain)
        let (ntProof, ntResponse) = Self.v2Response(
            responseKey: responseKey, serverChallenge: challenge.serverChallenge,
            clientChallenge: clientChallenge, time: time, serverName: Array(serverName.data))
        let lmResponse: [UInt8] = sendsMIC
            ? [UInt8](repeating: 0, count: 24)
            : Self.lmv2Response(
                responseKey: responseKey, serverChallenge: challenge.serverChallenge,
                clientChallenge: clientChallenge)

        let keyExchangeKey = Hash.hmacMD5(key: responseKey, ntProof)
        let exportedSessionKey: [UInt8]
        let encryptedSessionKey: [UInt8]
        if challenge.flags.contains(.keyExchange) {
            exportedSessionKey = fixedSessionKey ?? Hash.random(16)
            var rc4 = RC4(key: keyExchangeKey)
            encryptedSessionKey = rc4.process(exportedSessionKey)
        } else {
            exportedSessionKey = keyExchangeKey
            encryptedSessionKey = []
        }

        // The message, with its MIC zero for now.
        let domainBytes = domain.utf16LEBytes
        let userBytes = user.utf16LEBytes
        let workstationBytes = workstation.utf16LEBytes
        let headerLength = 88
        var payload: [UInt8] = []
        func field(_ bytes: [UInt8], into w: inout WireWriter) throws {
            guard let length = UInt16(exactly: bytes.count) else {
                throw RDPError.malformed("an NTLM answer with a field of \(bytes.count) bytes")
            }
            w.u16le(length)
            w.u16le(length)
            w.u32le(UInt32(headerLength + payload.count))
            payload += bytes
        }
        var w = WireWriter(capacity: 512)
        w.bytes(Self.signature)
        w.u32le(3)
        try field(lmResponse, into: &w)
        try field(ntResponse, into: &w)
        try field(domainBytes, into: &w)
        try field(userBytes, into: &w)
        try field(workstationBytes, into: &w)
        try field(encryptedSessionKey, into: &w)
        w.u32le(challenge.flags.rawValue)
        w.bytes(Self.version)
        let micOffset = w.count
        w.zeros(16)
        w.bytes(payload)
        var authenticate = Array(w.data)

        if sendsMIC {
            let mic = Hash.hmacMD5(key: exportedSessionKey, negotiateMessage, challengeMessage, authenticate)
            authenticate.replaceSubrange(micOffset..<micOffset + 16, with: mic)
        }

        deriveKeys(exportedSessionKey, flags: challenge.flags)
        return authenticate
    }

    /// NTProofStr and the whole NTLMv2 response that starts with it.
    static func v2Response(
        responseKey: [UInt8], serverChallenge: [UInt8], clientChallenge: [UInt8],
        time: [UInt8], serverName: [UInt8]
    ) -> (proof: [UInt8], response: [UInt8]) {
        var temp: [UInt8] = [0x01, 0x01, 0, 0, 0, 0, 0, 0]
        temp += time
        temp += clientChallenge
        temp += [0, 0, 0, 0]
        temp += serverName
        temp += [0, 0, 0, 0]
        let proof = Hash.hmacMD5(key: responseKey, serverChallenge, temp)
        return (proof, proof + temp)
    }

    static func lmv2Response(responseKey: [UInt8], serverChallenge: [UInt8], clientChallenge: [UInt8]) -> [UInt8] {
        Hash.hmacMD5(key: responseKey, serverChallenge, clientChallenge) + clientChallenge
    }

    /// Windows time: hundreds of nanoseconds since 1601.
    static func fileTime(_ date: Date) -> UInt64 {
        let seconds = date.timeIntervalSince1970 + 11_644_473_600
        return UInt64(max(0, seconds) * 10_000_000)
    }

    // MARK: Sealing

    mutating func deriveKeys(_ sessionKey: [UInt8], flags: Flags) {
        negotiatedFlags = flags
        func magic(_ text: String) -> [UInt8] { Array(text.utf8) + [0] }
        clientSigningKey = Hash.md5(sessionKey, magic("session key to client-to-server signing key magic constant"))
        serverSigningKey = Hash.md5(sessionKey, magic("session key to server-to-client signing key magic constant"))
        let sealKey: [UInt8]
        if flags.contains(.key128) {
            sealKey = sessionKey
        } else if flags.contains(.key56) {
            sealKey = Array(sessionKey.prefix(7))
        } else {
            sealKey = Array(sessionKey.prefix(5))
        }
        clientSealing = RC4(key: Hash.md5(sealKey, magic("session key to client-to-server sealing key magic constant")))
        serverSealing = RC4(key: Hash.md5(sealKey, magic("session key to server-to-client sealing key magic constant")))
        clientSequence = 0
        serverSequence = 0
    }

    /// Encrypts a message for the server: the 16-byte signature, then the
    /// message, as CredSSP carries it.
    mutating func seal(_ message: [UInt8]) throws -> [UInt8] {
        guard var rc4 = clientSealing else { throw RDPError.malformed("NTLM sealing before sign-in") }
        let sealed = rc4.process(message)
        var sequence = WireWriter(capacity: 4)
        sequence.u32le(clientSequence)
        var checksum = Array(Hash.hmacMD5(key: clientSigningKey, Array(sequence.data), message).prefix(8))
        if negotiatedFlags.contains(.keyExchange) {
            checksum = rc4.process(checksum)
        }
        clientSealing = rc4
        clientSequence &+= 1
        return [1, 0, 0, 0] + checksum + Array(sequence.data) + sealed
    }

    /// Decrypts and checks a message from the server.
    mutating func unseal(_ sealedMessage: [UInt8]) throws -> [UInt8] {
        guard sealedMessage.count >= 16, var rc4 = serverSealing else {
            throw RDPError.malformed("a sealed NTLM message is too short")
        }
        let signature = Array(sealedMessage.prefix(16))
        let message = rc4.process(sealedMessage.dropFirst(16))
        var sequence = WireWriter(capacity: 4)
        sequence.u32le(serverSequence)
        var checksum = Array(Hash.hmacMD5(key: serverSigningKey, Array(sequence.data), message).prefix(8))
        if negotiatedFlags.contains(.keyExchange) {
            checksum = rc4.process(checksum)
        }
        let expected = [1, 0, 0, 0] + checksum + Array(sequence.data)
        guard expected == signature else {
            throw RDPError.serverIdentityMismatch
        }
        serverSealing = rc4
        serverSequence &+= 1
        return message
    }
}
