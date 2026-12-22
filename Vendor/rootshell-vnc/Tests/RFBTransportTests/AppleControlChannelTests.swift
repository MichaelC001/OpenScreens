import XCTest
@testable import RFBProtocol
@testable import RFBTransport

/// In High Performance the picture travels beside the connection, which
/// carries the clipboard, the shape of the pointer and files in encrypted
/// records. Something in one of them that cannot be read must not be the end
/// of all of those.
final class AppleControlChannelTests: XCTestCase {
    private func makeSession() -> TransportSession {
        TransportSession(
            host: "test", port: 5900, password: "",
            preferredEncodings: [.appleH264, .appleMultiVariantScreenshare, .zlib, .raw],
            connection: ScriptedRFBConnection())
    }

    /// Feeds the records one after another, as they are read, whatever comes
    /// of each.
    private func events(of records: [Data]) async -> [SessionEvent] {
        let session = makeSession()
        for record in records { try? await session.ingestAppleDecryptedRFBPayload(record) }
        await session.disconnect()
        var events: [SessionEvent] = []
        for await event in session.events { events.append(event) }
        return events
    }

    private func texts(in events: [SessionEvent]) -> [String] {
        events.compactMap {
            if case .clipboardContent(let content) = $0 { return content.plainText }
            return nil
        }
    }

    private func updates(in events: [SessionEvent]) -> [[Encoding]] {
        events.compactMap {
            if case .framebufferUpdate(let rects) = $0 { return rects.map(\.0.encoding) }
            return nil
        }
    }

    func testWhatCannotBeReadIsNotTheEndOfTheClipboard() async {
        let few = Data(count: 16)
        let unreadable: [(String, Data)] = [
            ("an encoding nobody knows", ServerScript.update([
                ServerScript.rectangle(.unknown(-999), width: 4, height: 4, payload: few),
            ])),
            ("Tight, which is not read here", ServerScript.update([
                ServerScript.rectangle(.tight, width: 4, height: 4, payload: few),
            ])),
            ("a kind of message nobody knows", ServerScript.bell + Data([0x51, 1, 2, 3])),
            ("text of 3 GB", Data([3, 0, 0, 0]) + ServerScript.uint32(0xc000_0000) + few),
            ("a clipboard of 3 GB", Data([31, 0, 0, 0]) + ServerScript.uint32(0)
                + ServerScript.uint32(0xc000_0000) + ServerScript.uint32(0xc000_0000) + few),
            ("a picture of 17 GB", ServerScript.update([
                ServerScript.rectangle(.raw, width: 0xffff, height: 0xffff, payload: few),
            ])),
        ]
        for (what, record) in unreadable {
            let events = await events(of: [record, ServerScript.cutText("one"), ServerScript.cutText("two")])
            XCTAssertEqual(texts(in: events), ["one", "two"], what)
        }
    }

    /// Adaptive DCT is on the list of what is taken here, and says how long
    /// it is. LastRect ends an update that announced more.
    func testWhatIsTakenHereIsRead() async {
        let records = [
            ServerScript.update([
                ServerScript.rectangle(
                    .appleMultiVariantScreenshare, width: 4, height: 4,
                    payload: ServerScript.uint32(5) + Data(count: 5)),
                ServerScript.rectangle(.desktopSize, width: 80, height: 60),
            ]) + ServerScript.cutText("one"),
            ServerScript.update([
                ServerScript.rectangle(.desktopSize, width: 64, height: 48),
                ServerScript.rectangle(.lastRect),
            ], announcing: 0xffff) + ServerScript.cutText("two"),
        ]
        let events = await events(of: records)
        XCTAssertEqual(updates(in: events), [[.appleMultiVariantScreenshare, .desktopSize], [.desktopSize]])
        XCTAssertEqual(texts(in: events), ["one", "two"])
    }

    /// The shape of the pointer came first, and was read. It also has to be
    /// passed on for the next one to be asked for.
    func testWhatWasReadBeforeItIsPassedOn() async {
        let events = await events(of: [ServerScript.update([
            ServerScript.rectangle(.unknown(1104), payload: ServerScript.uint32(7) + ServerScript.uint32(0)),
            ServerScript.rectangle(.unknown(-999), width: 4, height: 4, payload: Data(count: 16)),
        ])])
        XCTAssertEqual(updates(in: events), [[.unknown(1104)]])
    }

    /// Until all of an update is here it is read again with each record, and
    /// what it asks for was done again each time.
    func testAnUpdateInSeveralRecordsIsActedOnOnce() async {
        let displays = appleDisplayInfo2TestPayload(displays: [
            AppleDisplayInfo(displayIndex: 1, originX: 0, originY: 0, width: 1920, height: 1080, flags: 0),
        ])
        let update = ServerScript.update([
            ServerScript.rectangle(.unknown(1105), payload: displays),
            ServerScript.rectangle(
                .unknown(1104), payload: ServerScript.uint32(7) + ServerScript.uint32(300) + Data(count: 300)),
        ])
        let events = await events(of: [
            update.prefix(update.count - 200),
            update.suffix(200).prefix(100),
            update.suffix(100) + ServerScript.cutText("after"),
        ])
        let layouts = events.filter { if case .appleDisplayLayout = $0 { true } else { false } }
        XCTAssertEqual(layouts.count, 1)
        XCTAssertEqual(updates(in: events), [[.unknown(1105), .unknown(1104)]])
        XCTAssertEqual(texts(in: events), ["after"])
    }

    /// A picture was copied that is larger than what is taken here, in as
    /// many records as it takes.
    func testAClipboardThatIsTooLargeIsPassedOver() async {
        let message = Data([31, 0, 0, 0]) + ServerScript.uint32(0)
            + ServerScript.uint32(195_000_000) + ServerScript.uint32(1000) + Data(repeating: 3, count: 1000)
        let events = await events(of: [
            ServerScript.cutText("before") + message.prefix(16 + 100),
            message.dropFirst(16 + 100).prefix(400),
            message.dropFirst(16 + 500) + ServerScript.cutText("after"),
            ServerScript.cutText("later"),
        ])
        XCTAssertEqual(texts(in: events), ["before", "after", "later"])
    }
}
