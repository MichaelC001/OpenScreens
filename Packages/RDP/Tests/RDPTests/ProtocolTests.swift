import Foundation
import Testing
@testable import RDP

private func hex(_ string: String) -> [UInt8] { Array(Data(hex: string)!) }

@Suite("Connection PDUs")
struct ConnectionPDUTests {

    /// The performance flags close the extended part of the client info,
    /// just before the length of an auto-reconnect cookie, which is none.
    private func performanceFlags(_ experience: RDPExperience) -> UInt32 {
        var configuration = RDPConfiguration(host: "pc", username: "user", password: "")
        configuration.experience = experience
        let info = ClientData.clientInfo(configuration: configuration, autoLogon: false)
        let at = info.count - 6
        #expect(info[info.count - 2] == 0 && info[info.count - 1] == 0)
        return UInt32(info[at]) | UInt32(info[at + 1]) << 8 | UInt32(info[at + 2]) << 16 | UInt32(info[at + 3]) << 24
    }

    @Test func aDesktopAsAtTheComputerKeepsItsLookAndSmoothsText() {
        // ENABLE_FONT_SMOOTHING and ENABLE_DESKTOP_COMPOSITION, nothing left out.
        #expect(performanceFlags(RDPExperience()) == 0x180)
    }

    @Test func eachPartOfTheLookLeftOutIsAFlagOfItsOwn() {
        #expect(performanceFlags(RDPExperience(wallpaper: false)) == 0x181)
        #expect(performanceFlags(RDPExperience(windowContentsWhileDragging: false)) == 0x182)
        #expect(performanceFlags(RDPExperience(animations: false)) == 0x184)
        #expect(performanceFlags(RDPExperience(visualStyles: false)) == 0x188)
        #expect(performanceFlags(RDPExperience(fontSmoothing: false)) == 0x100)
        #expect(performanceFlags(RDPExperience(desktopComposition: false)) == 0x080)
        let plain = RDPExperience(
            wallpaper: false, windowContentsWhileDragging: false, animations: false,
            visualStyles: false, fontSmoothing: false, desktopComposition: false)
        #expect(performanceFlags(plain) == 0x00F)
    }

    @Test func theConnectionRequestAsksForTLSAndNLA() {
        let request = Array(X224.connectionRequest(cookie: "user", protocols: [.ssl, .hybrid, .hybridEx]))
        let cookie = Array("Cookie: mstshash=user\r\n".utf8)
        // TPKT, X.224 CR, the cookie, RDP_NEG_REQ for SSL | HYBRID | HYBRID_EX.
        #expect(request == [0x03, 0x00, 0x00, UInt8(4 + 7 + cookie.count + 8),
                            UInt8(6 + cookie.count + 8), 0xE0, 0, 0, 0, 0, 0]
                + cookie + [0x01, 0x00, 0x08, 0x00, 0x0B, 0x00, 0x00, 0x00])
    }

    @Test func theConfirmSaysWhatTheServerChose() throws {
        let selected = Data(hex("0ed00000123400020f080008000000"))
        #expect(try X224.parseConnectionConfirm(selected) == .selected(.hybridEx, flags: X224.ResponseFlags(rawValue: 0x0F)))
        let failed = Data(hex("0ed000001234000300080005000000"))
        #expect(try X224.parseConnectionConfirm(failed) == .failed(.hybridRequired))
        let old = Data(hex("06d00000123400"))
        #expect(try X224.parseConnectionConfirm(old) == .noNegotiation)
    }

    @Test func connectInitialIsBERWrappedGCC() throws {
        let gcc = MCS.conferenceCreateRequest(clientData: [1, 2, 3])
        // T.124 identifier, then a connect PDU ending in the client data.
        #expect(Array(gcc.prefix(7)) == [0x00, 0x05, 0x00, 0x14, 0x7C, 0x00, 0x01])
        #expect(Array(gcc.suffix(4)) == [3, 1, 2, 3])
        let initial = try ASN1.parse(Data(MCS.connectInitial(gccUserData: gcc)))
        #expect(initial.tag == .application(101))
        let fields = try initial.children()
        #expect(fields.count == 7)
        #expect(Array(try fields[6].octets()) == gcc)
    }

    @Test func theServerDataComesOutOfTheConnectResponse() throws {
        // SC_CORE (version, requested protocols, early capabilities: skip
        // channel joins), SC_SECURITY (none), SC_NET (I/O 1003, two channels).
        var blocks = WireWriter()
        blocks.u16le(0x0C01); blocks.u16le(16); blocks.u32le(0x0008_0004); blocks.u32le(0x0B); blocks.u32le(0x08)
        blocks.u16le(0x0C02); blocks.u16le(12); blocks.u32le(0); blocks.u32le(0)
        blocks.u16le(0x0C03); blocks.u16le(12); blocks.u16le(1003); blocks.u16le(2); blocks.u16le(1004); blocks.u16le(1005)
        let blockBytes = Array(blocks.data)
        let gcc: [UInt8] = [0x00, 0x05, 0x00, 0x14, 0x7C, 0x00, 0x01]
            + PER.length(14 + blockBytes.count)
            + [0x14, 0x76, 0x0A, 0x01, 0x01, 0x00, 0x01, 0xC0, 0x00, 0x4D, 0x63, 0x44, 0x6E]
            + PER.length(blockBytes.count) + blockBytes
        let response = ASN1.element(.application(102), ASN1.enumerated(0) + ASN1.integer(0)
            + ASN1.sequence([ASN1.integer(34), ASN1.integer(3), ASN1.integer(0), ASN1.integer(1),
                             ASN1.integer(0), ASN1.integer(1), ASN1.integer(65528), ASN1.integer(2)])
            + ASN1.octetString(gcc))
        let server = try ServerData.parse(try MCS.parseConnectResponse(Data(response)))
        #expect(server.ioChannel == 1003)
        #expect(server.channelIDs == [1004, 1005])
        #expect(server.skipsChannelJoin)
        #expect(server.encryptionMethod == 0)
    }

    @Test func domainPDUsAreReadByTheirType() throws {
        #expect(try MCS.parseDomainPDU(Data([0x2E, 0x00, 0x00, 0x06])) == .attachUserConfirm(result: 0, user: 1007))
        #expect(try MCS.parseDomainPDU(Data([0x3E, 0x00, 0x00, 0x06, 0x03, 0xEB, 0x03, 0xEB])) == .channelJoinConfirm(result: 0, channel: 1003))
        #expect(try MCS.parseDomainPDU(Data([0x68, 0x00, 0x01, 0x03, 0xEB, 0x70, 0x02, 0xAA, 0xBB])) == .sendDataIndication(channel: 1003, data: Data([0xAA, 0xBB])))
        #expect(try MCS.parseDomainPDU(Data([0x21, 0x80])) == .disconnectProviderUltimatum(reason: 3))
        #expect(MCS.sendDataRequest(user: 1007, channel: 1003, [9]) == [0x64, 0x00, 0x06, 0x03, 0xEB, 0x70, 0x01, 9])
    }

    /// Users count from 1001, which this one goes past the end of.
    @Test func aUserWithTooHighANumberIsRefused() {
        #expect(throws: RDPError.malformed("the user id 66536")) {
            try MCS.parseDomainPDU(Data([0x2E, 0x00, 0xFF, 0xFF]))
        }
    }

    @Test func framesAreCutFromWhatHasArrived() throws {
        var buffer = Data([0x03, 0x00, 0x00, 0x07, 0x02, 0xF0, 0x80, 0x00, 0x05])
        #expect(try PDUFramer.nextFrame(in: &buffer) == .tpkt(Data([0x02, 0xF0, 0x80])))
        // A fast-path PDU of five bytes, of which two have arrived.
        #expect(try PDUFramer.nextFrame(in: &buffer) == nil)
        buffer.append(contentsOf: [0xAA, 0xBB, 0xCC])
        #expect(try PDUFramer.nextFrame(in: &buffer) == .fastPath(header: 0x00, body: Data([0xAA, 0xBB, 0xCC])))
        #expect(buffer.isEmpty)
        // A two-byte length.
        buffer = Data([0x00, 0x80, 0x05, 1, 2])
        #expect(try PDUFramer.nextFrame(in: &buffer) == .fastPath(header: 0x00, body: Data([1, 2])))
    }

    @Test func whatHasBeenTakenIsDroppedThoughSomethingIsAlwaysLeft() {
        let sent = (0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        var waiting = Data(), taken: [UInt8] = []
        for start in stride(from: 0, to: sent.count, by: 1000) {
            waiting.append(arrived: sent[start..<(start + 1000)])
            let count = waiting.count - 300
            taken += waiting.prefix(count)
            waiting.removeFirst(count)
        }
        #expect(waiting.startIndex < 3000)
        #expect(taken + waiting == sent)
    }

    @Test func licensingIsToldFromADemandActive() throws {
        // A licensing error alert: SEC_LICENSE_PKT, then the preamble.
        #expect(Licensing.isLicensing(Data([0x80, 0x00, 0x00, 0x00, 0xFF, 0x03, 0x10, 0x00])))
        // A Demand Active whose length has the licensing bit set.
        #expect(!Licensing.isLicensing(Data([0x80, 0x01, 0x11, 0x00, 0xEA, 0x03])))
        #expect(try Licensing.parse(Data(hex("80000000ff03100007000000020000000400000000"))) == .done)
        #expect(try Licensing.parse(Data(hex("8000000001030000"))) == .licenceRequested)
    }

    @Test func aDemandActiveGivesTheDesktopAndWhatTheServerTakes() throws {
        var capabilities = WireWriter()
        capabilities.u16le(0x0001); capabilities.u16le(24)    // general
        capabilities.zeros(10); capabilities.u16le(0x0001); capabilities.zeros(6); capabilities.u8(1); capabilities.u8(1)
        capabilities.u16le(0x0002); capabilities.u16le(28)    // bitmap
        capabilities.u16le(32); capabilities.zeros(6); capabilities.u16le(1920); capabilities.u16le(1080); capabilities.zeros(12)
        capabilities.u16le(0x000D); capabilities.u16le(8)     // input
        capabilities.u16le(0x0035); capabilities.u16le(0)
        capabilities.u16le(0x001E); capabilities.u16le(8)     // frame acknowledge
        capabilities.u32le(2)
        var body = WireWriter()
        body.u32le(0x0001_03EA)
        body.u16le(4); body.u16le(UInt16(capabilities.count + 4))
        body.bytes(Array("RDP\0".utf8))
        body.u16le(4); body.u16le(0)
        body.bytes(capabilities.data)
        body.u32le(0)
        let pdu = SharePDU.control(.demandActive, source: 1002, Array(body.data))
        guard case .demandActive(let demand) = try SharePDU.parse(Data(pdu)).first else {
            Issue.record("not a Demand Active")
            return
        }
        #expect(demand.shareID == 0x0001_03EA)
        #expect(demand.capabilities.desktopWidth == 1920)
        #expect(demand.capabilities.desktopHeight == 1080)
        #expect(demand.capabilities.supportsFastPathOutput)
        #expect(demand.capabilities.takesFastPathInput)
        #expect(demand.capabilities.takesUnicode)
        #expect(demand.capabilities.supportsFrameAcknowledge)
    }

    @Test func theClientCapabilitiesAreWellFormed() throws {
        let (count, bytes) = Capabilities.client(width: 1280, height: 720, keyboardLayout: 0x041F)
        var r = WireReader(Data(bytes))
        var seen = 0
        while !r.isAtEnd {
            _ = try r.u16le()
            let length = Int(try r.u16le())
            #expect(length >= 4)
            try r.skip(length - 4)
            seen += 1
        }
        #expect(seen == count)
    }

    @Test func clientDataSaysWhatTheClientIs() throws {
        let configuration = RDPConfiguration(
            host: "pc", username: "u", password: "p", clientName: "Burak's iPhone with a long name",
            desktopWidth: 1001, desktopHeight: 700, desktopScaleFactor: 200, deviceScaleFactor: 180)
        let blocks = ClientData.blocks(configuration: configuration, selectedProtocol: .hybridEx, channels: [.clipboard, .dynamic])
        var r = WireReader(Data(blocks))
        #expect(try r.u16le() == 0xC001)
        let coreLength = Int(try r.u16le())
        _ = try r.u32le()
        #expect(try r.u16le() == 1000)                 // even
        #expect(try r.u16le() == 700)
        try r.skip(coreLength - 12)
        var types: [UInt16] = []
        while !r.isAtEnd {
            types.append(try r.u16le())
            try r.skip(Int(try r.u16le()) - 4)
        }
        #expect(types == [0xC004, 0xC002, 0xC003])
    }

    @Test func accountNamesSplitTheWayWindowsReadsThem() {
        func account(_ name: String) -> (String, String) {
            let parts = RDPConfiguration(host: "h", username: name, password: "").account
            return (parts.domain, parts.user)
        }
        #expect(account("burak") == ("", "burak"))
        #expect(account("OFFICE\\burak") == ("OFFICE", "burak"))
        #expect(account("burak@example.com") == ("", "burak@example.com"))
        #expect(account("MicrosoftAccount\\me@outlook.com") == ("MicrosoftAccount", "me@outlook.com"))
    }
}

@Suite("Updates")
struct UpdateTests {

    @Test func fragmentsAreJoinedBeforeTheyAreRead() throws {
        // A pointer position update in two fragments: first, then last.
        var reader = Update.FastPathReader()
        let first = Data([0x28, 0x02, 0x00, 0x10, 0x00])
        let last = Data([0x18, 0x02, 0x00, 0x20, 0x00])
        #expect(try reader.read(first).isEmpty)
        guard case .pointerPosition(let x, let y)? = try reader.read(last).first else {
            Issue.record("no pointer position")
            return
        }
        #expect((x, y) == (16, 32))
    }

    /// All the parts there are count, whatever they are parts of.
    @Test func partsAreKeptUpToWhatTheServerWasTold() throws {
        var reader = Update.FastPathReader()
        reader.makeRoom(forUpdatesOf: 100_000)
        let part = Data(count: 60_000)
        func send(_ kind: UInt8, code: UInt8) throws {
            var w = WireWriter()
            w.u8(kind << 4 | code); w.u16le(UInt16(part.count)); w.bytes(part)
            _ = try reader.read(w.data)
        }
        try send(2, code: 0x4)
        try send(2, code: 0x9)
        // With these two, 19 fit in 100,000 bytes and a megabyte.
        for _ in 0..<17 { try send(3, code: 0x4) }
        #expect(throws: RDPError.malformed("an update of more than 1148576 bytes")) { try send(3, code: 0x4) }
    }

    @Test func aBitmapUpdateCarriesItsRectangles() throws {
        var w = WireWriter()
        w.u16le(1); w.u16le(1)                                  // bitmap, one rectangle
        w.u16le(10); w.u16le(20); w.u16le(13); w.u16le(21)      // 4 by 2 at 10, 20
        w.u16le(4); w.u16le(2); w.u16le(32); w.u16le(0x0401); w.u16le(3)
        w.bytes([0x20, 0, 0])
        guard case .bitmaps(let bitmaps)? = try Update.parseFastPath(code: 0x1, w.data).first else {
            Issue.record("not a bitmap update")
            return
        }
        #expect(bitmaps.count == 1)
        #expect(bitmaps[0].destination == RDPRect(x: 10, y: 20, width: 4, height: 2))
        #expect(bitmaps[0].compressed)
        #expect(bitmaps[0].data == Data([0x20, 0, 0]))
    }

    @Test func framesAreMarked() throws {
        var w = WireWriter()
        w.u16le(0x0004); w.u16le(1); w.u32le(7)
        guard case .frameMarker(let begins, let frame)? = try Update.parseFastPath(code: 0x4, w.data).first else {
            Issue.record("not a frame marker")
            return
        }
        #expect(!begins)
        #expect(frame == 7)
    }
}

@Suite("Framebuffer")
struct FramebufferTests {

    @Test func tilesThatTouchBecomeOneRectangle() {
        var framebuffer = Framebuffer(width: 128, height: 128)
        let tile = [UInt8](repeating: 9, count: 64 * 64 * 4)
        framebuffer.blit(tile, sourceWidth: 64, to: RDPRect(x: 0, y: 0, width: 64, height: 64))
        framebuffer.blit(tile, sourceWidth: 64, to: RDPRect(x: 64, y: 0, width: 64, height: 64))
        let damage = framebuffer.takeDamage()
        #expect(damage.map(\.0) == [RDPRect(x: 0, y: 0, width: 128, height: 64)])
        #expect(damage[0].1.count == 128 * 64 * 4)
        #expect(framebuffer.takeDamage().isEmpty)
    }

    @Test func aBitmapIsClippedToTheDesktop() {
        var framebuffer = Framebuffer(width: 10, height: 10)
        let tile = [UInt8](repeating: 1, count: 8 * 8 * 4)
        framebuffer.blit(tile, sourceWidth: 8, to: RDPRect(x: 6, y: 6, width: 8, height: 8))
        #expect(framebuffer.takeDamage().map(\.0) == [RDPRect(x: 6, y: 6, width: 4, height: 4)])
        #expect(framebuffer.pixels[(9 * 10 + 9) * 4] == 1)
        #expect(framebuffer.pixels[(5 * 10 + 5) * 4] == 0)
    }

    @Test func aCopyOverlappingItselfMovesThePicture() {
        var framebuffer = Framebuffer(width: 4, height: 4)
        let column = [UInt8](repeating: 7, count: 1 * 4 * 4)
        framebuffer.blit(column, sourceWidth: 1, to: RDPRect(x: 0, y: 0, width: 1, height: 4))
        framebuffer.copy(from: RDPRect(x: 0, y: 0, width: 3, height: 4), toX: 1, toY: 0)
        #expect(framebuffer.pixels[(0 * 4 + 1) * 4] == 7)
        #expect(framebuffer.pixels[(0 * 4 + 2) * 4] == 0)
    }
}

@Suite("Static channels")
struct ChannelMessageTests {

    @Test func aMessageIsPutTogetherFromItsChunks() {
        var messages = ChannelMessages()
        #expect(messages.add(Data([1, 2]), total: 5, flags: 0x01, on: 1004) == nil)
        #expect(messages.add(Data([9]), total: 1, flags: 0x03, on: 1005)?.data == Data([9]))
        #expect(messages.add(Data([3, 4]), total: 5, flags: 0, on: 1004) == nil)
        let whole = messages.add(Data([5]), total: 5, flags: 0x02, on: 1004)
        #expect(whole?.data == Data([1, 2, 3, 4, 5]))
        #expect(whole?.isCutShort == false)
        #expect(messages.unfinished.isEmpty)
    }

    /// Whether the server says beforehand how long it will be, or not.
    @Test(arguments: [1000, 1])
    func ofAMessageTooLongOnlyTheBeginningIsKept(total: Int) {
        var messages = ChannelMessages()
        messages.longest = 100
        #expect(messages.add(Data(count: 60), total: total, flags: 0x01, on: 1004) == nil)
        for _ in 0..<20 { #expect(messages.add(Data(count: 60), total: total, flags: 0, on: 1004) == nil) }
        #expect(messages.unfinished[1004]!.data.count <= 120)
        #expect(messages.add(Data(count: 60), total: total, flags: 0x02, on: 1004)?.isCutShort == true)
        // The next one is whole again.
        #expect(messages.add(Data(count: 60), total: 60, flags: 0x03, on: 1004)?.isCutShort == false)
    }
}

@Suite("Clipboard channel")
struct ClipboardChannelTests {

    private static func pdu(_ type: UInt16, flags: UInt16 = 0, _ body: [UInt8] = []) -> Data {
        var w = WireWriter()
        w.u16le(type); w.u16le(flags); w.u32le(UInt32(body.count)); w.bytes(body)
        return w.data
    }

    @Test func whenTheServerIsReadyTheClientSaysWhatItHas() throws {
        var clipboard = ClipboardChannel(channel: 1004)
        _ = try clipboard.receive(Self.pdu(0x0007, [1, 0, 0, 0, 1, 0, 12, 0, 2, 0, 0, 0, 2, 0, 0, 0]))
        _ = clipboard.offer(text: "Hello\nworld")
        let (replies, text) = try clipboard.receive(Self.pdu(0x0001))
        #expect(text == nil)
        #expect(replies.count == 2)
        #expect(Array(replies[0].prefix(2)) == [0x07, 0x00])                       // capabilities
        #expect(Array(replies[1].prefix(2)) == [0x02, 0x00])                       // format list
        #expect(Array(replies[1].suffix(6)) == [13, 0, 0, 0, 0, 0])                // CF_UNICODETEXT, no name

        // The server pastes: it gets the text, with Windows line ends.
        let (answer, _) = try clipboard.receive(Self.pdu(0x0004, [13, 0, 0, 0]))
        #expect(Array(answer[0].prefix(4)) == [0x05, 0x00, 0x01, 0x00])
        #expect(Array(answer[0].dropFirst(8)) == "Hello\r\nworld".utf16LEBytesWithNull)
    }

    @Test func textCopiedOnTheServerIsFetchedAndRead() throws {
        var clipboard = ClipboardChannel(channel: 1004)
        _ = try clipboard.receive(Self.pdu(0x0007, [1, 0, 0, 0, 1, 0, 12, 0, 2, 0, 0, 0, 2, 0, 0, 0]))
        // A long-name format list with a private format and CF_UNICODETEXT.
        var list = WireWriter()
        list.u32le(0xC0FE); list.bytes("Private".utf16LEBytesWithNull)
        list.u32le(13); list.u16le(0)
        let (replies, _) = try clipboard.receive(Self.pdu(0x0002, Array(list.data)))
        #expect(Array(replies[0].prefix(4)) == [0x03, 0x00, 0x01, 0x00])           // OK
        #expect(Array(replies[1]) == [0x04, 0x00, 0x00, 0x00, 4, 0, 0, 0, 13, 0, 0, 0])
        let (_, text) = try clipboard.receive(Self.pdu(0x0005, flags: 1, "ş\r\nğ".utf16LEBytesWithNull))
        #expect(text == "ş\nğ")
    }

    @Test func aTextThatCameCutShortIsNotTaken() throws {
        var clipboard = ClipboardChannel(channel: 1004)
        let list = Self.pdu(0x0002, [13, 0, 0, 0] + [UInt8](repeating: 0, count: 32))
        _ = try clipboard.receive(list)
        let beginning = Self.pdu(0x0005, flags: 1, "The first half".utf16LEBytesWithNull)
        #expect(try clipboard.receive(beginning, isCutShort: true).text == nil)
        // The one copied after it is.
        _ = try clipboard.receive(list)
        #expect(try clipboard.receive(Self.pdu(0x0005, flags: 1, "whole".utf16LEBytesWithNull)).text == "whole")
    }

    /// Someone copies again on the PC before the first text is here.
    @Test func bothOfTwoQuickCopiesArrive() throws {
        var clipboard = ClipboardChannel(channel: 1004)
        let list = Self.pdu(0x0002, [13, 0, 0, 0] + [UInt8](repeating: 0, count: 32))
        #expect(try clipboard.receive(list).replies.count == 2)
        #expect(try clipboard.receive(list).replies.count == 2)
        #expect(try clipboard.receive(Self.pdu(0x0005, flags: 1, "first".utf16LEBytesWithNull)).text == "first")
        #expect(try clipboard.receive(Self.pdu(0x0005, flags: 1, "second".utf16LEBytesWithNull)).text == "second")
        // Nobody asked for this one.
        #expect(try clipboard.receive(Self.pdu(0x0005, flags: 1, "third".utf16LEBytesWithNull)).text == nil)
    }

    /// The first text was gone by the time it was asked for.
    @Test func aCopyThatFailsDoesNotTakeTheNextOneWithIt() throws {
        var clipboard = ClipboardChannel(channel: 1004)
        func list(_ format: UInt8) -> Data { Self.pdu(0x0002, [format, 0, 0, 0] + [UInt8](repeating: 0, count: 32)) }
        _ = try clipboard.receive(list(13))
        _ = try clipboard.receive(list(1))
        #expect(try clipboard.receive(Self.pdu(0x0005, flags: 2)).text == nil)
        #expect(try clipboard.receive(Self.pdu(0x0005, flags: 1, Array("plain".utf8) + [0])).text == "plain")
    }
}

@Suite("Dynamic channels")
struct DynamicChannelTests {

    @Test func displayControlOpensAndTakesALayout() throws {
        var channels = DynamicChannels(channel: 1005)
        // Capabilities: version 3; the answer stays at 2, without compression.
        #expect(try channels.receive(Data([0x50, 0x00, 0x03, 0x00, 0, 0, 0, 0, 0, 0, 0, 0])) == [.reply([0x50, 0x00, 0x02, 0x00])])
        // The server creates display control on channel 3.
        let create = Data([0x10, 0x03] + Array(DynamicChannels.displayControlName.utf8) + [0])
        #expect(try channels.receive(create) == [
            .reply([0x10, 0x03, 0, 0, 0, 0]), .opened(DynamicChannels.displayControlName),
        ])
        // Another channel is turned down.
        let other = Data([0x10, 0x04] + Array("AUDIO_INPUT".utf8) + [0])
        #expect(try channels.receive(other) == [
            .reply([0x10, 0x04, 0x01, 0x00, 0x00, 0xC0]), .refused("AUDIO_INPUT"),
        ])

        channels.wantLayout(width: 1441, height: 900, scalePercent: 200, deviceScale: 180)
        #expect(channels.takeLayoutMessages().isEmpty, "not until the server says what it takes")
        var caps = WireWriter()
        caps.u32le(5); caps.u32le(20); caps.u32le(16); caps.u32le(8192); caps.u32le(8192)
        _ = try channels.receive(Data([0x30, 0x03]) + caps.data)
        #expect(channels.displayControlIsOpen)
        let messages = channels.takeLayoutMessages()
        #expect(messages.count == 1)
        var r = WireReader(Data(messages[0].dropFirst(2)))
        #expect(try r.u32le() == 2)
        #expect(try r.u32le() == 56)
        try r.skip(8)
        #expect(try r.u32le() == 1)                     // primary
        try r.skip(8)
        #expect(try r.u32le() == 1440)                  // even
        #expect(try r.u32le() == 900)
        try r.skip(12)
        #expect(try r.u32le() == 200)
        #expect(try r.u32le() == 180)
        #expect(channels.takeLayoutMessages().isEmpty, "the same layout is not sent twice")
    }

    @Test func aDisplayControlMessageMayComeInParts() throws {
        var channels = DynamicChannels(channel: 1005)
        _ = try channels.receive(Data([0x10, 0x03] + Array(DynamicChannels.displayControlName.utf8) + [0]))
        var caps = WireWriter()
        caps.u32le(5); caps.u32le(20); caps.u32le(16); caps.u32le(8192); caps.u32le(8192)
        _ = try channels.receive(Data([0x20, 0x03, 20]) + caps.data.prefix(9))
        #expect(!channels.displayControlIsOpen)
        _ = try channels.receive(Data([0x30, 0x03]) + caps.data.dropFirst(9))
        #expect(channels.displayControlIsOpen)

        // One of 4 GB is not waited for, and on a channel that is not open
        // nothing is.
        let endless: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3]
        #expect(throws: RDPError.malformed("a dynamic channel message of 4294967295 bytes")) {
            try channels.receive(Data([0x28, 0x03] + endless))
        }
        #expect(try channels.receive(Data([0x28, 0x09] + endless)).isEmpty)
    }

    @Test func aServerMaySayItTakesAnySize() throws {
        var channels = DynamicChannels(channel: 1005)
        _ = try channels.receive(Data([0x10, 0x03] + Array(DynamicChannels.displayControlName.utf8) + [0]))
        var caps = WireWriter()
        caps.u32le(5); caps.u32le(20); caps.u32le(.max); caps.u32le(.max); caps.u32le(.max)
        _ = try channels.receive(Data([0x30, 0x03]) + caps.data)
        channels.wantLayout(width: 8192, height: 8192, scalePercent: 100, deviceScale: 100)
        var r = WireReader(Data(try #require(channels.takeLayoutMessages().first).dropFirst(2)))
        try r.skip(28)
        #expect(try r.u32le() == 8192)
        #expect(try r.u32le() == 8192)
    }
    /// With another channel there is one to tell them apart by.
    @Test func aChannelThatIsListenedToHandsItsMessagesOver() throws {
        var channels = DynamicChannels(channel: 1005, listeners: ["AUDIO_INPUT"])
        #expect(try channels.receive(Data([0x11, 0x01, 0x02] + Array("AUDIO_INPUT".utf8) + [0])) == [
            .reply([0x11, 0x01, 0x02, 0, 0, 0, 0]), .opened("AUDIO_INPUT"),
        ])
        #expect(try channels.receive(Data([0x31, 0x01, 0x02, 7, 8])) == [.message("AUDIO_INPUT", Data([7, 8]))])
        // In parts, and more in the last one than was said.
        #expect(try channels.receive(Data([0x25, 0x01, 0x02, 4, 0, 1, 2])).isEmpty)
        #expect(try channels.receive(Data([0x31, 0x01, 0x02, 3, 4, 5])) == [.message("AUDIO_INPUT", Data([1, 2, 3, 4]))])
        #expect(!channels.displayControlIsOpen)

        #expect(try channels.receive(Data([0x41, 0x01, 0x02])) == [.reply([0x41, 0x01, 0x02]), .closed("AUDIO_INPUT")])
        #expect(try channels.receive(Data([0x31, 0x01, 0x02, 7, 8])).isEmpty)
        #expect(channels.message([1, 2, 3], on: "AUDIO_INPUT").isEmpty)
    }

    /// One part takes 1,600 bytes with its header.
    @Test(arguments: [1, 1595, 1596, 1597, 3190, 10_000])
    func aLongMessageIsSentInParts(count: Int) throws {
        var channels = DynamicChannels(channel: 1005, listeners: ["AUDIO_INPUT"])
        _ = try channels.receive(Data([0x10, 0x07] + Array("AUDIO_INPUT".utf8) + [0]))
        let message = (0..<count).map { UInt8(truncatingIfNeeded: $0) }
        let parts = channels.message(message, on: "AUDIO_INPUT")
        #expect(parts.allSatisfy { $0.count <= 1600 && $0[1] == 7 })
        if parts.count == 1 {
            #expect(parts[0].first == 0x30)
            #expect(Array(parts[0].dropFirst(2)) == message)
        } else {
            #expect(count > 1590)
            #expect(parts[0].first == 0x28)
            #expect(Array(parts[0][2..<6]) == [UInt8(count & 0xFF), UInt8(count >> 8), 0, 0])
            #expect(parts.dropFirst().allSatisfy { $0.first == 0x30 })
            #expect(parts[0].dropFirst(6) + parts.dropFirst().flatMap { $0.dropFirst(2) } == message[...])
        }
    }
}
