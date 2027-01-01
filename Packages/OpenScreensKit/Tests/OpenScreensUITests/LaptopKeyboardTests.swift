import CoreGraphics
import Foundation
import OpenScreensCore
import RFBTestServer
import Testing
@testable import OpenScreensUI

/// The laptop deck's keyboard, typed on with fingers that come down and go
/// up on its keys, against the loopback test server: a PC, which is sent
/// the keysyms the keys stand for.
@Suite(.serialized)
struct LaptopKeyboardTests {
    /// The keys the tests press, each with a place of its own.
    private static let keys: [LaptopKey] = [
        .letter("a"), .letter("b"), .letter("c"), .pair("1", "!"),
        .modifier("shiftLeft", .leftShift, "⇧", "shift", width: 2.3, alignment: .bottomLeading),
        .modifier("commandLeft", .leftCommand, "⌘", "command", width: 1.25, alignment: .center),
        LaptopKey(id: "fn", legend: .symbol("globe", caption: "fn"), action: .fn),
        LaptopKey(id: "caps", legend: .single("caps lock"), action: .capsLock, width: 1.8),
    ]

    private func makeKeyboard() async throws -> (LaptopKeyboardInput, RemoteSession, RFBTestServer, AppModel) {
        let image = try #require(DemoDesktop.testCard())
        let server = RFBTestServer(image: image)
        let port = try await server.start()
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: AppSettings(defaults: defaults),
            credentials: CredentialStore(storage: InMemorySecretStorage()))
        let computer = model.library.add(Computer(
            name: "Test", host: "127.0.0.1", port: Int(port), kind: .other,
            settings: .defaults(for: .other)))
        let session = model.sessions.open(computer)
        session.viewport.viewSize = CGSize(width: 640, height: 400)
        session.start()
        let input = LaptopKeyboardInput(session: session)
        for (index, key) in Self.keys.enumerated() {
            input.setFrame(CGRect(x: index * 50, y: 0, width: 40, height: 40), for: key)
        }
        return (input, session, server, model)
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    /// The key events a server received, as `+keysym` and `-keysym`.
    private func keys(from server: RFBTestServer) -> [String] {
        server.events.compactMap { event -> String? in
            guard case .key(let keysym, let isDown) = event else { return nil }
            return "\(isDown ? "+" : "-")\(String(keysym, radix: 16))"
        }
    }

    /// ⌘ under one finger and C under another is one shortcut, ⌘C, which on
    /// a PC is Control-C.
    @Test func aModifierHeldWhileAKeyIsTappedIsOneShortcut() async throws {
        let (input, session, server, model) = try await makeKeyboard()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        #expect(await waitUntil { SessionTesting.isUp(session) })

        input.touchDown("commandLeft")
        input.touchDown("c")
        input.touchUp("c")
        input.touchUp("commandLeft")

        #expect(await server.waitForEvents { $0.contains(.key(keysym: Keysym.controlLeft, isDown: false)) })
        #expect(keys(from: server) == ["+ffe3", "+63", "-63", "-ffe3"])
        // Used for a shortcut, it is not left holding on for the next key.
        #expect(session.latchedModifiers.isEmpty)
    }

    /// One hand is often on the trackpad: a modifier tapped by itself holds
    /// on for the next key, and only that one.
    @Test func aModifierTappedByItselfHoldsOnForTheNextKey() async throws {
        let (input, session, server, model) = try await makeKeyboard()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        #expect(await waitUntil { SessionTesting.isUp(session) })

        input.touchDown("shiftLeft")
        input.touchUp("shiftLeft")
        #expect(session.latchedModifiers == .shift)
        // The tap itself is Shift pressed and let go.
        #expect(await server.waitForEvents { $0.contains(.key(keysym: Keysym.shiftLeft, isDown: false)) })
        server.clearEvents()
        input.touchDown("a")
        input.touchUp("a")
        input.touchDown("b")
        input.touchUp("b")

        #expect(await server.waitForEvents { $0.contains(.key(keysym: 0x62, isDown: false)) })
        #expect(keys(from: server) == ["+ffe1", "+41", "-41", "-ffe1", "+62", "-62"])
        #expect(session.latchedModifiers.isEmpty)
    }

    /// With no function row, fn and the number row are F1 to F12, and the
    /// number row by itself is the numbers.
    @Test func fnAndTheNumberRowAreTheFunctionKeys() async throws {
        let (input, session, server, model) = try await makeKeyboard()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        #expect(await waitUntil { SessionTesting.isUp(session) })

        input.touchDown("fn")
        input.touchDown("1")
        input.touchUp("1")
        input.touchUp("fn")
        input.touchDown("1")
        input.touchUp("1")
        input.touchDown("shiftLeft")
        input.touchDown("1")
        input.touchUp("1")
        input.touchUp("shiftLeft")

        #expect(await server.waitForEvents { $0.contains(.key(keysym: Keysym.shiftLeft, isDown: false)) })
        #expect(keys(from: server) == [
            "+ffbe", "-ffbe",                  // F1
            "+31", "-31",                      // 1
            "+ffe1", "+21", "-21", "-ffe1",    // ⇧1 is !
        ])
    }

    /// Keys a finger is still on when the deck goes away are let go of, on
    /// the other computer too.
    @Test func keysHeldWhenTheKeyboardGoesAwayAreLetGo() async throws {
        let (input, session, server, model) = try await makeKeyboard()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        #expect(await waitUntil { SessionTesting.isUp(session) })

        input.touchDown("commandLeft")
        input.touchDown("c")
        input.releaseAll()

        #expect(await server.waitForEvents { $0.contains(.key(keysym: Keysym.controlLeft, isDown: false)) })
        #expect(keys(from: server) == ["+ffe3", "+63", "-63", "-ffe3"])
        #expect(input.pressedKeys.isEmpty)
        #expect(input.heldModifiers.isEmpty)
    }

    /// Caps Lock turned on at the laptop keyboard is turned off when the
    /// keyboard goes away. It used to stay on: on a Mac, which is sent Caps
    /// Lock as a key held down, everything typed after it came out in
    /// capitals with no key on the screen showing why.
    @Test func capsLockIsTurnedOffWhenTheKeyboardGoesAway() async throws {
        let (input, session, server, model) = try await makeKeyboard()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        #expect(await waitUntil { SessionTesting.isUp(session) })

        input.touchDown("caps")
        input.touchUp("caps")
        #expect(input.capsLockIsOn)
        input.touchDown("a")
        input.touchUp("a")
        input.releaseAll()
        #expect(!input.capsLockIsOn)
        input.touchDown("a")
        input.touchUp("a")

        #expect(await server.waitForEvents { $0.contains(.key(keysym: 0x61, isDown: false)) })
        #expect(keys(from: server) == ["+41", "-41", "+61", "-61"])
    }
}
