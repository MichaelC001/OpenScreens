import Foundation
import Testing
@testable import RDP

private func hex(_ string: String) -> [UInt8] { Array(Data(hex: string)!) }

@Suite("Hashes")
struct HashTests {

    @Test func md4MatchesRFC1320() {
        #expect(MD4.hash([UInt8]()) == hex("31d6cfe0d16ae931b73c59d7e0c089c0"))
        #expect(MD4.hash(Array("a".utf8)) == hex("bde52cb31de33e46245e05fbdbd6fb24"))
        #expect(MD4.hash(Array("abc".utf8)) == hex("a448017aaf21d8525fc10ae87aa6729d"))
        #expect(MD4.hash(Array("message digest".utf8)) == hex("d9130a8164549fe818874806e1c7014b"))
        #expect(MD4.hash(Array("12345678901234567890123456789012345678901234567890123456789012345678901234567890".utf8))
            == hex("e33b4ddc9c38f2199c3e7b164fcc0536"))
    }

    @Test func rc4MatchesItsTestVectors() {
        var rc4 = RC4(key: Array("Key".utf8))
        #expect(rc4.process(Array("Plaintext".utf8)) == hex("bbf316e8d940af0ad3"))
        var wiki = RC4(key: Array("Wiki".utf8))
        #expect(wiki.process(Array("pedia".utf8)) == hex("1021bf0420"))
    }

    @Test func rc4KeepsItsKeystreamFromOneCallToTheNext() {
        var whole = RC4(key: Array("Secret".utf8))
        var split = RC4(key: Array("Secret".utf8))
        let text = Array("Attack at dawn".utf8)
        #expect(whole.process(text) == split.process(text.prefix(5)) + split.process(text.dropFirst(5)))
    }
}

/// The NTLMv2 example of [MS-NLMP] 4.2.4.
@Suite("NTLM")
struct NTLMTests {

    let serverChallenge = hex("0123456789abcdef")
    let clientChallenge = hex("aaaaaaaaaaaaaaaa")
    let time = [UInt8](repeating: 0, count: 8)
    /// MsvAvNbDomainName "Domain", MsvAvNbComputerName "Server", MsvAvEOL.
    let serverName = hex("02000c0044006f006d00610069006e0001000c0053006500720076006500720000000000")

    @Test func theResponseKeyIsNTOWFv2() {
        #expect(NTLMClient.ntowfv2(password: "Password", user: "User", domain: "Domain")
            == hex("0c868a403bfd7a93a3001ef22ef02e3f"))
    }

    @Test func theLMv2ResponseMatchesTheSpecification() {
        let key = NTLMClient.ntowfv2(password: "Password", user: "User", domain: "Domain")
        #expect(NTLMClient.lmv2Response(responseKey: key, serverChallenge: serverChallenge, clientChallenge: clientChallenge)
            == hex("86c35097ac9cec102554764a57cccc19aaaaaaaaaaaaaaaa"))
    }

    @Test func theProofAndTheSessionKeyMatchTheSpecification() {
        let key = NTLMClient.ntowfv2(password: "Password", user: "User", domain: "Domain")
        let (proof, response) = NTLMClient.v2Response(
            responseKey: key, serverChallenge: serverChallenge,
            clientChallenge: clientChallenge, time: time, serverName: serverName)
        #expect(proof == hex("68cd0ab851e51c96aabc927bebef6a1c"))
        #expect(response.count == 16 + 28 + serverName.count + 4)

        let sessionBaseKey = Hash.hmacMD5(key: key, proof)
        #expect(sessionBaseKey == hex("8de40ccadbc14a82f15cb0ad0de95ca3"))
        var rc4 = RC4(key: sessionBaseKey)
        #expect(rc4.process([UInt8](repeating: 0x55, count: 16)) == hex("c5dad2544fc9799094ce1ce90bc9d03e"))
    }

    @Test func sealingMatchesTheSpecification() throws {
        var ntlm = NTLMClient(user: "User", domain: "Domain", password: "Password", workstation: "COMPUTER")
        ntlm.deriveKeys([UInt8](repeating: 0x55, count: 16), flags: NTLMClient.Flags.requested)
        let plaintext = "Plaintext".utf16LEBytes
        let sealed = try ntlm.seal(plaintext)
        #expect(Array(sealed.prefix(16)) == hex("010000007fb38ec5c55d497600000000"))
        #expect(Array(sealed.dropFirst(16)) == hex("54e50165bf1936dc996020c1811b0f06fb5f"))
    }

    @Test func aWholeExchangeSealsBothWays() throws {
        // A challenge with a timestamp, as Windows sends it.
        var challenge = WireWriter()
        challenge.bytes(NTLMClient.signature)
        challenge.u32le(2)
        challenge.u16le(0); challenge.u16le(0); challenge.u32le(56)
        challenge.u32le(NTLMClient.Flags.requested.rawValue)
        challenge.bytes(serverChallenge)
        challenge.zeros(8)
        let info = hex("01000c0053006500720076006500720007000800000000000000000000000000")
        challenge.u16le(UInt16(info.count)); challenge.u16le(UInt16(info.count)); challenge.u32le(56)
        challenge.bytes(NTLMClient.version)
        challenge.bytes(info)

        var client = NTLMClient(user: "User", domain: "", password: "Password", workstation: "MAC")
        _ = client.negotiate()
        let authenticate = try client.authenticate(
            challenge: Array(challenge.data), channelBindings: nil, targetName: "TERMSRV/server")
        #expect(Array(authenticate.prefix(8)) == NTLMClient.signature)
        #expect(client.serverNames[.nbComputerName] == "Server")
        // With a timestamp the LM response is all zeros and a MIC is set.
        let mic = authenticate[72..<88]
        #expect(mic.contains { $0 != 0 })

        let first = try client.seal(Array("one".utf8))
        let second = try client.seal(Array("one".utf8))
        #expect(first != second, "the keystream and the sequence number move on")
    }

    /// What the server says of itself goes back in the answer, which is then
    /// longer than its field can say.
    @Test func aChallengeTooLongToAnswerIsRefused() {
        let name = [UInt8](repeating: 0x41, count: 65_500)
        var challenge = WireWriter()
        challenge.bytes(NTLMClient.signature)
        challenge.u32le(2)
        challenge.u16le(0); challenge.u16le(0); challenge.u32le(56)
        challenge.u32le(NTLMClient.Flags.requested.rawValue)
        challenge.bytes(serverChallenge)
        challenge.zeros(8)
        let length = UInt16(name.count + 8)
        challenge.u16le(length); challenge.u16le(length); challenge.u32le(56)
        challenge.bytes(NTLMClient.version)
        challenge.u16le(NTLMClient.AVPair.nbComputerName.rawValue); challenge.u16le(UInt16(name.count))
        challenge.bytes(name)
        challenge.u32le(0)

        var client = NTLMClient(user: "User", domain: "", password: "Password", workstation: "MAC")
        _ = client.negotiate()
        #expect(throws: RDPError.self) {
            try client.authenticate(
                challenge: Array(challenge.data), channelBindings: nil, targetName: "TERMSRV/server")
        }
    }
}

@Suite("CredSSP")
struct CredSSPTests {

    @Test func aRequestSurvivesEncodingAndDecoding() throws {
        let request = CredSSP.Request(
            version: 6, negoToken: [1, 2, 3], authInfo: nil,
            pubKeyAuth: [4, 5], errorCode: 0xC000_006D, clientNonce: [UInt8](repeating: 9, count: 32))
        let decoded = try CredSSP.Request.decode(Data(request.encoded()))
        #expect(decoded == request)
    }

    @Test func theFirstRequestIsWhatWindowsExpects() {
        // TSRequest { version 6, negoTokens { { [0] 'aabb' } } }
        let encoded = CredSSP.Request(version: 6, negoToken: [0xAA, 0xBB]).encoded()
        #expect(encoded == hex("3011a003020106a10a30083006a0040402aabb"))
    }

    @Test func passwordCredentialsAreTSCredentials() throws {
        let encoded = CredSSP.passwordCredentials(domain: "", user: "u", password: "p")
        let outer = try ASN1.parse(Data(encoded))
        let fields = try outer.children()
        #expect(try fields[0].unwrapped().integerValue() == 1)
        let inner = try ASN1.parse(try fields[1].unwrapped().octets()).children()
        #expect(Array(try inner[1].unwrapped().octets()) == [0x75, 0x00])
        #expect(Array(try inner[2].unwrapped().octets()) == [0x70, 0x00])
    }

    @Test func versionFiveAndLaterBindTheKeyWithANonce() {
        let key: [UInt8] = [0x30, 0x01, 0x02]
        let nonce = [UInt8](repeating: 1, count: 32)
        #expect(CredSSP.clientKeyBinding(publicKey: key, nonce: nonce, version: 4) == key)
        #expect(CredSSP.clientKeyBinding(publicKey: key, nonce: nonce, version: 6).count == 32)
        #expect(CredSSP.expectedServerKeyBinding(publicKey: key, nonce: nonce, version: 4) == [0x31, 0x01, 0x02])
    }
}

@Suite("ASN.1 and PER")
struct EncodingTests {

    @Test func integersUseTheFewestBytesThatKeepTheSign() {
        #expect(ASN1.integer(0) == [0x02, 0x01, 0x00])
        #expect(ASN1.integer(127) == [0x02, 0x01, 0x7F])
        #expect(ASN1.integer(128) == [0x02, 0x02, 0x00, 0x80])
        #expect(ASN1.integer(65535) == [0x02, 0x03, 0x00, 0xFF, 0xFF])
        #expect(ASN1.integer(-1) == [0x02, 0x01, 0xFF])
        #expect(ASN1.integer(Int(Int32(bitPattern: 0xC000_006D))) == [0x02, 0x04, 0xC0, 0x00, 0x00, 0x6D])
    }

    @Test func applicationTagsAboveThirtyTakeTwoBytes() {
        #expect(ASN1.Tag.application(101).encoded == [0x7F, 0x65])
        #expect(ASN1.Tag.application(102).encoded == [0x7F, 0x66])
    }

    @Test func longLengthsAreWrittenAndRead() throws {
        let contents = [UInt8](repeating: 7, count: 300)
        let encoded = ASN1.octetString(contents)
        #expect(Array(encoded.prefix(4)) == [0x04, 0x82, 0x01, 0x2C])
        #expect(ASN1.Reader.encodedLength(of: Data(encoded.prefix(4))) == encoded.count)
        #expect(Array(try ASN1.parse(Data(encoded)).octets()) == contents)
    }

    /// Read off a stream, more was waited for as long as more came.
    @Test func aTagNumberThatDoesNotEndIsRefused() throws {
        var arrived = Data([0x3F] + [UInt8](repeating: 0x81, count: 5))
        #expect(throws: RDPError.self) { try PDUFramer.nextDER(in: &arrived) }
        arrived = Data([0x3F, 0x81, 0x81, 0x81])
        #expect(try PDUFramer.nextDER(in: &arrived) == nil)
    }

    @Test func perLengthsAndStrings() {
        #expect(PER.length(5) == [5])
        #expect(PER.length(0x12A) == [0x81, 0x2A])
        #expect(PER.numericString("1", minimum: 1) == [0x00, 0x10])
        #expect(PER.octetString(Array("Duca".utf8), minimum: 4) == [0x00, 0x44, 0x75, 0x63, 0x61])
    }
}
