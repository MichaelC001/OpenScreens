import RFBProtocol
import XCTest
@testable import RFBTransport

/// What a server that can change the size of its desktop answers when it is
/// asked to. Yes, no and "later" all come in the form its own layout has.
final class DesktopSizeAnswerTests: XCTestCase {
    /// - Parameters:
    ///   - reason: 0 for a change of the server's own, 1 for an answer.
    ///   - status: 0 when it is so, 1 when it is not allowed, 4 when it is
    ///     passed on to whoever can do it.
    private static func layout(
        reason: Int = 0, status: Int = 0, width: Int, height: Int, screen: Int = 7
    ) -> Data {
        var rectangle = Data()
        for value in [reason, status, width, height] { rectangle += ServerScript.uint16(value) }
        rectangle += ServerScript.uint32(Int(UInt32(bitPattern: Encoding.extendedDesktopSize.rawValue)))
        rectangle += Data([1, 0, 0, 0])
        rectangle += ServerScript.uint32(screen)
        for value in [0, 0, width, height] { rectangle += ServerScript.uint16(value) }
        rectangle += ServerScript.uint32(0)
        return ServerScript.update([rectangle])
    }

    private static func request(width: UInt16, height: UInt16, screen: UInt32 = 7) -> Data {
        ClientMessage.setDesktopSize(SetDesktopSizeRequest(
            width: width, height: height,
            screens: [SetDesktopSizeScreen(id: screen, width: width, height: height)])).serialize()
    }

    /// Asks a desktop of 1280 × 800 for one of 1000 × 700, has the server
    /// send `answer`, and asks for 900 × 600 then. Returns the widths of the
    /// layouts that were reported, and what was sent.
    private func layouts(answering answer: Data) async throws -> (widths: [UInt16], sent: Data) {
        let server = ScriptedRFBConnection()
        await server.enqueueServerBytes(
            ServerScript.signIn(width: 1280, height: 800) + Self.layout(width: 1280, height: 800))
        let session = TransportSession(host: "test", port: 5900, password: "", connection: server)
        try await session.connect()
        let events = Task { await session.eventsUntilTheEnd() }
        try await everythingIsRead(from: server)
        try await session.requestStandardDesktopSize(pixelWidth: 1000, pixelHeight: 700)
        await server.enqueueServerBytes(answer)
        try await everythingIsRead(from: server)
        try await session.requestStandardDesktopSize(pixelWidth: 900, pixelHeight: 600)
        let sent = await server.sentBytes()
        await session.disconnect()
        let widths = await events.value.compactMap { event -> UInt16? in
            if case .desktopLayout(let layout) = event { layout.screens.first?.width } else { nil }
        }
        return (widths, sent)
    }

    private func everythingIsRead(from server: ScriptedRFBConnection) async throws {
        for _ in 0..<500 {
            if await server.unreadByteCount() == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(40))
    }

    /// wayvnc 0.9 puts what it was asked for into its refusal, not what it
    /// has. Taken for the desktop, the pointer was placed on one of that size.
    func testASizeThatIsTurnedDownIsNotTakenForTheDesktop() async throws {
        let (widths, sent) = try await layouts(
            answering: Self.layout(reason: 1, status: 1, width: 1000, height: 700, screen: 9))
        XCTAssertEqual(widths, [1280])
        XCTAssertNotNil(sent.range(of: Self.request(width: 1000, height: 700)))
        XCTAssertNotNil(
            sent.range(of: Self.request(width: 900, height: 600)),
            "The screen to change is the one the server has, not the one in its refusal")
    }

    /// This is how it says yes: the answer first, and its layout once the
    /// desktop has the size.
    func testASizeThatIsPassedOnIsTakenOnceItIsThere() async throws {
        let (widths, _) = try await layouts(
            answering: Self.layout(reason: 1, status: 4, width: 1000, height: 700)
                + Self.layout(width: 1000, height: 700))
        XCTAssertEqual(widths, [1280, 1000])
    }
}
