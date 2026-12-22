#if os(macOS)

import Foundation
import Synchronization
import Testing
@testable import OpenScreensCore
@testable import OpenScreensUI

extension SSHTests {
    /// What the Files window does when its connection is lost: the computer
    /// went to sleep, the network changed, or an iPhone put the app away.
    @MainActor
    @Suite("The Files window and its connection", .timeLimit(.minutes(1)))
    struct FileBrowserConnectionTests {

        private func waitUntil(
            timeout: Duration = .seconds(20), _ condition: () async -> Bool
        ) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if await condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return await condition()
        }

        private func isIdle(_ browser: FileBrowser) -> Bool {
            browser.phase == .ready && !browser.isLoading && !browser.path.isEmpty
                && !browser.transfers.contains(where: \.isActive)
        }

        /// A browser of the server's files, signed in with a saved password.
        private func open(_ server: SFTPTestServer) async throws -> FileBrowser {
            let credentials = CredentialStore(storage: InMemorySecretStorage())
            var computer = Computer(name: "Test", host: "127.0.0.1", kind: .other)
            computer.ssh.isEnabled = true
            computer.ssh.port = server.port
            computer.ssh.username = "tester"
            try credentials.setPassword("anything", for: computer.id, kind: .ssh)
            let browser = FileBrowser(
                computer: computer, credentials: credentials,
                sshKeys: SSHKeyStore(storage: InMemorySecretStorage()),
                knownHosts: KnownHostsStore(fileURL: nil))
            browser.start()
            try #require(await waitUntil {
                if case .hostKey = browser.phase { return true }
                return false
            })
            browser.answerHostKey(trust: true)
            return browser
        }

        private func loseConnection(of browser: FileBrowser, to server: SFTPTestServer) async throws {
            let lost = try #require(browser.sftp)
            await server.dropConnections()
            try #require(await waitUntil { await lost.ending != nil })
        }

        private func files(_ names: [String], in directory: TemporaryDirectory) throws -> [URL] {
            try names.map { name in
                let url = directory.file(name)
                try Data(name.utf8).write(to: url)
                return url
            }
        }

        /// Everything asked of the window after that failed, Refresh as well,
        /// until it was closed and opened again.
        @Test func aConnectionThatIsLostIsMadeAgain() async throws {
            try await SFTPTestServer.run { server in
                let folder = server.volume.addDirectory("Documents")
                let browser = try await open(server)
                defer { browser.close() }
                try #require(await waitUntil { isIdle(browser) })
                browser.go(to: folder)
                try #require(await waitUntil { browser.path == folder && isIdle(browser) })

                try await loseConnection(of: browser, to: server)
                server.volume.addFile("notes.txt", in: folder)
                browser.refresh()

                #expect(await waitUntil { browser.items.map(\.name) == ["notes.txt"] && isIdle(browser) })
                #expect(browser.path == folder)
                #expect(browser.errorMessage == nil)
                #expect(server.connectionCount == 2)
            }
        }

        /// Nothing of it had been copied, so it does not have to fail.
        @Test func aCopyAskedForAfterTheLossIsMadeOverTheNextConnection() async throws {
            let local = try TemporaryDirectory()
            let picked = try files(["one.txt"], in: local)
            try await SFTPTestServer.run { server in
                let browser = try await open(server)
                defer { browser.close() }
                try #require(await waitUntil { isIdle(browser) })

                try await loseConnection(of: browser, to: server)
                browser.upload(picked)

                #expect(await waitUntil { isIdle(browser) && browser.sftp != nil })
                #expect(browser.transfers.map(\.state) == [.finished])
                #expect(server.volume.contents(of: "/one.txt") == Data("one.txt".utf8))
            }
        }

        /// The one under way fails, and the ones behind it did as well.
        @Test func copiesThatWaitGoOnOverTheNextConnection() async throws {
            let local = try TemporaryDirectory()
            let picked = try files(["one.txt", "two.txt", "three.txt"], in: local)
            let creations = Tally()
            try await SFTPTestServer.run(script: { request in
                // The server says nothing to the first.
                guard case .open(_, _, let flags, _) = request, flags.contains(.create) else { return .serve }
                return creations.next() == 1 ? .ignore : .serve
            }) { server in
                let browser = try await open(server)
                defer { browser.close() }
                try #require(await waitUntil { isIdle(browser) })
                browser.upload(picked)
                try #require(await waitUntil { creations.value == 1 })

                await server.dropConnections()

                #expect(await waitUntil { isIdle(browser) && browser.sftp != nil })
                try #require(browser.transfers.count == 3)
                if case .failed = browser.transfers[0].state {} else {
                    Issue.record("the first is \(browser.transfers[0].state)")
                }
                #expect(browser.transfers.dropFirst().map(\.state) == [.finished, .finished])
                #expect(server.volume.contents(of: "/three.txt") == Data("three.txt".utf8))
            }
        }

        /// A server that hangs up before it was any use is not called again
        /// until the user says so, and then it is.
        @Test func aConnectionThatNeverWorkedIsLeftToTryAgain() async throws {
            let answers = Mutex(false)
            try await SFTPTestServer.run(script: { request in
                guard case .opendir = request, !answers.withLock({ $0 }) else { return .serve }
                return .ignore
            }) { server in
                server.volume.addFile("notes.txt")
                let browser = try await open(server)
                defer { browser.close() }
                try #require(await server.waitForRequests {
                    $0.contains { if case .opendir = $0 { true } else { false } }
                })

                await server.dropConnections()

                #expect(await waitUntil {
                    if case .failed = browser.phase { return true }
                    return false
                })
                #expect(server.connectionCount == 1)

                answers.withLock { $0 = true }
                browser.start()
                #expect(await waitUntil { browser.items.map(\.name) == ["notes.txt"] && isIdle(browser) })
            }
        }
    }
}

#endif
