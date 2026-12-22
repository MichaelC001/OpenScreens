import RFBProtocol
import RFBTransport

/// What the other computer was last told is held down: keys, mouse buttons
/// and fingers.
///
/// Not every server lets go of what a viewer held when the viewer leaves. A
/// letter then goes on repeating, or every click is a Command-click, until
/// someone at that computer presses the same key and lets go of it. So this
/// is kept from what was sent, which is all the other side knows, and used
/// to let go of it.
struct HeldInput: Sendable {
    private enum Key: Equatable {
        case keysym(UInt32)
        case position(UInt16)
    }

    private var keys: [(key: Key, release: ClientInputEvent)] = []
    /// Where the pointer is, while a button is down.
    private var pressedPointer: (x: UInt16, y: UInt16)?
    private var touch: AppleDirectTouch?

    var isEmpty: Bool {
        keys.isEmpty && pressedPointer == nil && touch == nil
    }

    /// Takes note of an event that is being sent.
    mutating func note(_ event: SessionInputEvent) {
        switch event {
        case .key(let isDown, let keysym):
            note(.keysym(keysym), isDown: isDown, release: .key(downFlag: false, key: keysym))
        case .physicalKey(let isDown, let keysym, let keyCode):
            note(
                .position(keyCode), isDown: isDown,
                release: .physicalKey(downFlag: false, key: keysym, keyCode: keyCode))
        case .pointer(let buttonMask, let x, let y):
            pressedPointer = buttonMask == 0 ? nil : (x, y)
        case .directTouch(let contacts):
            touch = contacts.contacts.contains { $0.phase == .touching } ? contacts : nil
        case .pause, .scroll, .gesture, .trackpadGesture, .clipboard, .fileTransfer, .clipboardRequest,
             .sharedClipboard, .curtain, .keyboardInputSource:
            break
        }
    }

    private mutating func note(_ key: Key, isDown: Bool, release: ClientInputEvent) {
        if !isDown {
            keys.removeAll { $0.key == key }
        } else if !keys.contains(where: { $0.key == key }) {
            keys.append((key, release))
        }
    }

    /// Lets go of all of it, what was pressed last first, so that a letter
    /// goes up before the Command key it was pressed with.
    func release(on transport: TransportSession) async {
        if let touch {
            let lifted = touch.contacts.map { contact in
                var contact = contact
                if contact.phase == .touching { contact.phase = .cancelled }
                return contact
            }
            if let cancelled = AppleDirectTouch(displayID: touch.displayID, contacts: lifted) {
                try? await transport.sendDirectTouch(cancelled)
            }
        }
        var releases = keys.reversed().map(\.release)
        if let pressedPointer {
            releases.append(.pointer(buttonMask: 0, x: pressedPointer.x, y: pressedPointer.y))
        }
        try? await transport.sendInputEvents(releases)
    }
}

extension Task where Failure == Never {
    /// Waits for the task to be done, but no longer than `limit`. The task
    /// itself is left to go on.
    func wait(atMost limit: Duration) async {
        let (done, signal) = AsyncStream<Void>.makeStream()
        let timer = Task<Void, Never> {
            try? await Task<Never, Never>.sleep(for: limit)
            signal.finish()
        }
        Task<Void, Never> {
            _ = await self.value
            signal.finish()
        }
        for await _ in done {}
        timer.cancel()
    }
}
