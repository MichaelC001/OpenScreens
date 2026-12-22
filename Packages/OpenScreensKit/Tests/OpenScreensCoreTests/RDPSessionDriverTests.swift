import Foundation
import RFBProtocol
import RFBTransport
import Synchronization
import Testing
@testable import OpenScreensCore

/// How a Remote Desktop session starts and stops under the engine's.
@Suite struct RDPSessionDriverTests {

    /// Whoever asks for a session can change their mind before it has begun
    /// to start.
    @Test func aSessionStoppedBeforeItStartsDoesNotConnect() async {
        let dials = Mutex(0)
        let context = ForeignSessionContext(
            host: "windows-pc", port: 3389, username: "someone", password: "secret",
            pixelFormat: .bgra8888, certificateValidationHandler: nil,
            openConnection: {
                dials.withLock { $0 += 1 }
                throw VNCProtocolError.timeout
            })
        let driver = RDPSessionDriver(
            context: context, options: RDPSessionOptions(clientName: "Test", keyboardLayout: 0x0409))
        await driver.stop()

        let events = Mutex<[SessionEvent]>([])
        await #expect(throws: VNCProtocolError.connectionClosed) {
            try await driver.start { event in events.withLock { $0.append(event) } }
        }
        #expect(dials.withLock { $0 } == 0)
        // The engine ends its own stream of events with this one.
        let last = events.withLock { $0.last }
        guard case .disconnected? = last else {
            Issue.record("the last event was \(String(describing: last))")
            return
        }
    }
}
