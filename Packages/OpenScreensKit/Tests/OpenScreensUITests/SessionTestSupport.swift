import CoreGraphics
import Darwin
import Foundation
import OpenScreensCore
import RFBTestServer
import Testing
@testable import OpenScreensUI

/// What tests of a session have in common: a model that touches neither the
/// disk nor the keychain, a server to connect to and a way to wait.
enum SessionTesting {

    /// - Parameter proStore: Where OpenScreens Pro is sold, for an app that
    ///   sells it. Nil is an app that has everything.
    static func model(
        library: LibraryStore? = nil, storage: any SecretStorage = InMemorySecretStorage(),
        tailscale: TailscaleDirectory? = nil, proStore: (any ProStore)? = nil
    ) throws -> AppModel {
        // Named by a path in the temporary directory: a plain name would
        // become a file in ~/Library/Preferences for every run.
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        return AppModel(
            library: library ?? LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: AppSettings(defaults: defaults),
            credentials: CredentialStore(storage: storage),
            tailscale: tailscale,
            proStore: proStore)
    }

    /// A server on this Mac, showing the test card.
    static func server(port: UInt16 = 0, password: String? = nil) throws -> RFBTestServer {
        RFBTestServer(
            image: try #require(DemoDesktop.testCard()),
            configuration: .init(port: port, password: password))
    }

    /// The same, listening, at a port another server may have only just
    /// been stopped at, which takes a moment to be free.
    static func serve(at port: UInt16, password: String? = nil) async throws -> RFBTestServer {
        var triesLeft = 100
        while true {
            let server = try server(port: port, password: password)
            do {
                try await server.start()
                return server
            } catch where triesLeft > 0 {
                triesLeft -= 1
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// Whether the session has a picture, asked for once more where it has
    /// none. A test about a locked device keeps every session of this process
    /// from showing anything meanwhile, and what a still screen sent then it
    /// does not send again.
    static func hasPicture(_ session: RemoteSession) -> Bool {
        if session.screenshot() != nil { return true }
        session.deviceWasUnlocked()
        return false
    }

    /// Whether a session is connected and has done what it does then, such as
    /// keeping the password that was right. It hears of the connection a
    /// moment after the engine has it, and on a busy computer that is long
    /// enough for a test to look in between.
    static func isUp(_ session: RemoteSession) -> Bool {
        session.phase == .connected && session.connectedAt != nil
    }

    static func computer(port: UInt16, kind: ComputerKind = .other) -> Computer {
        Computer(
            name: "Test", host: "127.0.0.1", port: Int(port), kind: kind,
            settings: .defaults(for: kind))
    }

    static func waitUntil(
        timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// The key events a server received, as `+keysym` and `-keysym`.
    static func keys(from server: RFBTestServer) -> [String] {
        server.events.compactMap { event -> String? in
            guard case .key(let keysym, let isDown) = event else { return nil }
            return "\(isDown ? "+" : "-")\(String(keysym, radix: 16))"
        }
    }
}

extension RemoteSession {
    var hasFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    var isAskingToSignIn: Bool {
        if case .awaitingCredentials = phase { return true }
        return false
    }
}

/// A port of this Mac's that nothing answers at, so that a connection to it
/// is refused.
///
/// From outside the range the system picks ports from for whoever does not
/// ask for one, so that nothing else running here is given it meanwhile.
func closedPort() throws -> UInt16 {
    for _ in 0..<100 {
        let candidate = UInt16.random(in: 20_000...48_000)
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = candidate.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let isFree = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        if isFree { return candidate }
    }
    Issue.record("no free port was found")
    return 1
}
