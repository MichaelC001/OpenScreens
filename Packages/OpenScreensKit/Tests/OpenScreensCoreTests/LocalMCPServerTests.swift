import Foundation
import Network
import Testing
@testable import OpenScreensCore

@MainActor
@Suite("Local MCP server")
struct LocalMCPServerTests {

    private func makeFixture(
        hasPassword: @escaping @MainActor (Computer.ID) -> Bool = { _ in false },
        locked: @escaping @MainActor () -> Bool = { false },
        onOpen: @escaping @MainActor (AppLink) -> Void = { _ in }
    ) throws -> (LibraryStore, LibraryMCPHandler) {
        let scratch = try ScratchDirectory()
        let defaults = try #require(UserDefaults(suiteName: scratch.file("MCPSettings").path))
        let settings = AppSettings(defaults: defaults)
        let store = LibraryStore(fileURL: nil, backupsDirectory: nil)
        let handler = LibraryMCPHandler(
            library: store,
            settings: settings,
            hasPassword: hasPassword,
            isLocked: locked,
            openLink: onOpen,
            serverVersion: "1.7.0")
        return (store, handler)
    }

    private func call(
        _ handler: LibraryMCPHandler,
        method: String,
        params: [String: Any] = [:],
        id: Any? = 1
    ) throws -> [String: Any]? {
        var request: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { request["id"] = id }
        let data = try JSONSerialization.data(withJSONObject: request)
        guard let reply = handler.handleMessage(data) else { return nil }
        return try JSONSerialization.jsonObject(with: reply) as? [String: Any]
    }

    private func toolPayload(_ response: [String: Any]?) throws -> (isError: Bool, text: String, json: [String: Any]?) {
        let result = try #require(response?["result"] as? [String: Any])
        let isError = result["isError"] as? Bool ?? false
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        let json = text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return (isError, text, json)
    }

    @Test func initializeAndToolsListAdvertiseSupportedTools() throws {
        let (_, handler) = try makeFixture()
        let initReply = try #require(try call(handler, method: "initialize"))
        let initResult = try #require(initReply["result"] as? [String: Any])
        #expect(initResult["protocolVersion"] as? String == LibraryMCPHandler.protocolVersion)
        let info = try #require(initResult["serverInfo"] as? [String: Any])
        #expect(info["name"] as? String == "OpenScreens")

        // Notifications return no response body.
        #expect(try call(handler, method: "notifications/initialized", id: nil) == nil)

        let listReply = try #require(try call(handler, method: "tools/list"))
        let tools = try #require((listReply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names == [
            "list_computers", "search_computers", "list_groups",
            "open_session", "add_computer", "edit_computer",
        ])
    }

    @Test func listSearchAddEditAndOpenWorkWithoutExposingPasswords() throws {
        var openedLinks: [AppLink] = []
        let (store, handler) = try makeFixture(onOpen: { openedLinks.append($0) })

        // Add via MCP with group + group-scoped tags
        let addReply = try call(handler, method: "tools/call", params: [
            "name": "add_computer",
            "arguments": [
                "name": "SQL Primary",
                "host": "sql-01.internal",
                "kind": "windows",
                "protocol": "rdp",
                "username": "dbadmin",
                "group": "Servers",
                "tags": ["SQL", "Backup"],
                "group_tags": true,
                "notes": "Main billing database",
                "password": "should-never-be-stored-or-echoed",
            ],
        ])
        let added = try toolPayload(addReply)
        #expect(!added.isError)
        #expect(!added.text.contains("should-never-be-stored-or-echoed"))
        #expect(!added.text.lowercased().contains("password"))
        let addedComputerRaw = added.json?["computer"] as? [String: Any]
        let addedComputer = try #require(addedComputerRaw)
        let addedID = try #require(addedComputer["id"] as? String)
        #expect(addedComputer["port"] as? Int == 3389)
        #expect(addedComputer["groupName"] as? String == "Servers")
        #expect(addedComputer["tags"] as? [String] == ["SQL", "Backup"])

        // Group-scoped tags were registered on the Servers group.
        let groupsReply = try call(handler, method: "tools/call", params: [
            "name": "list_groups",
            "arguments": [:] as [String: Any],
        ])
        let groupsPayload = try toolPayload(groupsReply)
        let groupsRaw = groupsPayload.json?["groups"] as? [[String: Any]]
        let groups = try #require(groupsRaw)
        #expect(groups.count == 1)
        #expect(groups.first?["tags"] as? [String] == ["Backup", "SQL"])
        #expect((groupsPayload.json?["globalTags"] as? [String])?.isEmpty == true)

        // Search finds it by group name and tag.
        let searchReply = try call(handler, method: "tools/call", params: [
            "name": "search_computers",
            "arguments": ["query": "backup"],
        ])
        let searchPayload = try toolPayload(searchReply)
        #expect(searchPayload.json?["count"] as? Int == 1)

        // Edit adds and removes tags.
        let editReply = try call(handler, method: "tools/call", params: [
            "name": "edit_computer",
            "arguments": [
                "id": addedID,
                "add_tags": ["Print"],
                "remove_tags": ["Backup"],
                "is_favorite": true,
            ],
        ])
        let edited = try toolPayload(editReply)
        #expect(!edited.isError)
        let editedComputerRaw = edited.json?["computer"] as? [String: Any]
        let editedComputer = try #require(editedComputerRaw)
        #expect(editedComputer["tags"] as? [String] == ["SQL", "Print"])
        #expect(editedComputer["isFavorite"] as? Bool == true)

        // List filtered by favorites & tag.
        let listReply = try call(handler, method: "tools/call", params: [
            "name": "list_computers",
            "arguments": ["group": "Servers", "tag": "print", "favorites_only": true],
        ])
        let listPayload = try toolPayload(listReply)
        #expect(listPayload.json?["count"] as? Int == 1)

        // Open session by id and by address (stripping any password in URL).
        let openReply = try call(handler, method: "tools/call", params: [
            "name": "open_session",
            "arguments": ["id": addedID],
        ])
        #expect(try !toolPayload(openReply).isError)
        let expectedUUID = try #require(UUID(uuidString: addedID))
        #expect(openedLinks == [.computer(expectedUUID)])

        let openAddressReply = try call(handler, method: "tools/call", params: [
            "name": "open_session",
            "arguments": ["address": "vnc://alice:topsecret@studio.local"],
        ])
        #expect(try !toolPayload(openAddressReply).isError)
        #expect(openedLinks.count == 2)
        if case .target(let target) = openedLinks.last {
            #expect(target.host == "studio.local")
            #expect(target.password == nil)
        } else {
            Issue.record("Expected target link")
        }
        #expect(store.computers.count == 1)
    }

    private func callTool(
        _ handler: LibraryMCPHandler, _ name: String, _ arguments: [String: Any]
    ) throws -> (isError: Bool, text: String, json: [String: Any]?) {
        try toolPayload(try call(handler, method: "tools/call", params: ["name": name, "arguments": arguments]))
    }

    /// The password would go to whatever answers at the new address, and the
    /// next call can open a session to it.
    @Test(arguments: [
        ["host": "elsewhere.example"], ["port": "5901"], ["protocol": "rdp"], ["kind": "mac"],
    ])
    func aComputerWithASavedPasswordStaysWhereItIs(change: [String: String]) throws {
        var withPassword: Set<Computer.ID> = []
        let (store, handler) = try makeFixture(hasPassword: { withPassword.contains($0) })
        var computer = store.add(Computer(
            name: "Server", host: "server.local", port: 3389, username: "admin", kind: .windows, remoteProtocol: .rdp))
        if change["protocol"] != nil {
            store.update(computer.id) {
                $0.kind = .linux
                $0.remoteProtocol = .vnc
            }
            computer = try #require(store.computer(computer.id))
        }
        withPassword = [computer.id]
        var arguments: [String: Any] = change
        if let port = change["port"] { arguments["port"] = Int(port) }
        arguments["id"] = computer.id.uuidString
        arguments["notes"] = "moved"

        let refused = try callTool(handler, "edit_computer", arguments)
        #expect(refused.isError)
        #expect(store.computer(computer.id) == computer)

        // What has nothing to do with where it is can be changed.
        let renamed = try callTool(handler, "edit_computer", [
            "id": computer.id.uuidString, "name": "Main server", "username": "root",
            "host": computer.host, "port": computer.port,
        ])
        #expect(!renamed.isError)
        #expect(store.computer(computer.id)?.name == "Main server")
        #expect(store.computer(computer.id)?.host == computer.host)

        // With no password to send, so can the rest.
        withPassword = []
        #expect(try !callTool(handler, "edit_computer", arguments).isError)
        #expect(store.computer(computer.id)?.notes == "moved")
    }

    @Test func aKeychainThatCannotBeReadMayHoldAPassword() throws {
        struct Unreadable: SecretStorage {
            func data(account: String) throws -> Data? { throw SecretStorageError(status: errSecInteractionNotAllowed) }
            func set(_ data: Data?, account: String) throws {}
            func accounts() throws -> [String] { [] }
        }
        let id = UUID()
        #expect(CredentialStore(storage: Unreadable()).mayHavePassword(for: id))
        let credentials = CredentialStore(storage: InMemorySecretStorage())
        #expect(!credentials.mayHavePassword(for: id))
        try credentials.setPassword("secret", for: id, kind: .ssh)
        #expect(credentials.mayHavePassword(for: id))
        #expect(!credentials.mayHavePassword(for: UUID()))
    }

    /// Some clients name every field a tool has, and give null for the ones
    /// they were not asked about.
    @Test func whatIsGivenAsNullOrIsNoListIsNotTakenAway() throws {
        let (store, handler) = try makeFixture()
        let group = store.addGroup(named: "Servers")
        let computer = store.add(Computer(
            name: "Server", host: "server.local", port: 5905, username: "admin", kind: .linux,
            groupID: group.id, tags: ["SQL", "Prod"], notes: "rack 4"))
        let edited = try callTool(handler, "edit_computer", [
            "id": computer.id.uuidString, "notes": "rack 5",
            "name": NSNull(), "host": NSNull(), "port": NSNull(), "username": NSNull(), "kind": NSNull(),
            "protocol": NSNull(), "group": NSNull(), "tags": NSNull(), "add_tags": NSNull(),
            "remove_tags": NSNull(), "is_favorite": NSNull(),
        ])
        #expect(!edited.isError)
        var expected = computer
        expected.notes = "rack 5"
        expected.modifiedAt = try #require(store.computer(computer.id)).modifiedAt
        #expect(store.computer(computer.id) == expected)

        for mistake: [String: Any] in [
            ["tags": ["design", 2026] as [Any]], ["tags": 7], ["add_tags": ["a": "b"]], ["port": "5900"], ["port": 0],
            ["kind": "toaster"], ["protocol": "telnet"], ["host": "  "],
        ] {
            let refused = try callTool(
                handler, "edit_computer",
                mistake.merging(["id": computer.id.uuidString, "notes": "changed"]) { a, _ in a })
            #expect(refused.isError, "\(mistake)")
            #expect(store.computer(computer.id) == expected, "\(mistake)")
        }

        // Taking away is asked for in so many words.
        let emptied = try callTool(handler, "edit_computer", [
            "id": computer.id.uuidString, "username": "", "group": "", "tags": [String](),
        ])
        #expect(!emptied.isError)
        #expect(store.computer(computer.id)?.username == nil)
        #expect(store.computer(computer.id)?.groupID == nil)
        #expect(store.computer(computer.id)?.tags == [])
    }

    @Test func aRemoteDesktopComputerIsAddedAsOne() throws {
        let (store, handler) = try makeFixture()
        let added = try callTool(handler, "add_computer", ["host": "pc.local", "protocol": "rdp"])
        #expect(!added.isError)
        let computer = try #require(store.computers.first)
        #expect(computer.kind == .windows)
        #expect(computer.remoteProtocol == .rdp)
        #expect(computer.port == 3389)

        for mistake: [String: Any] in [
            ["kind": "toaster"], ["kind": "mac", "protocol": "rdp"], ["protocol": "telnet"], ["port": 70_000],
            ["tags": [1, 2]],
        ] {
            let refused = try callTool(
                handler, "add_computer", mistake.merging(["host": "x.local", "group": "New"]) { a, _ in a })
            #expect(refused.isError, "\(mistake)")
        }
        #expect(store.computers.count == 1)
        #expect(store.groups.isEmpty)

        // The usual port goes with the protocol, and any other stays.
        #expect(try !callTool(handler, "edit_computer", ["id": computer.id.uuidString, "protocol": "vnc"]).isError)
        #expect(store.computer(computer.id)?.port == 5900)
        #expect(try !callTool(handler, "edit_computer", ["id": computer.id.uuidString, "port": 5907]).isError)
        #expect(try !callTool(handler, "edit_computer", ["id": computer.id.uuidString, "protocol": "rdp"]).isError)
        #expect(store.computer(computer.id)?.port == 5907)
        #expect(try !callTool(handler, "edit_computer", ["id": computer.id.uuidString, "kind": "mac"]).isError)
        #expect(store.computer(computer.id)?.remoteProtocol == .vnc)
    }

    /// The answer repeats what the request calls itself. A number that is
    /// too large reads as infinity, which cannot be written back.
    @Test(arguments: ["-1e309", "[1]", "{}"])
    func aRequestThatCannotBeAnsweredByNameIsRefused(id: String) throws {
        let (_, handler) = try makeFixture(locked: { true })
        for method in ["ping", "initialize", "nonsense"] {
            let reply = try #require(handler.handleMessage(
                Data("{\"jsonrpc\":\"2.0\",\"method\":\"\(method)\",\"id\":\(id)}".utf8)))
            let object = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
            #expect((object["error"] as? [String: Any])?["code"] as? Int == -32600)
            #expect(object["id"] is NSNull)
        }
        #expect(handler.handleMessage(Data("{\"id\":\(id)}".utf8)) != nil)
    }

    @Test func lockedAppRefusesToolCallsWithoutLeakingData() throws {
        var locked = true
        let (store, handler) = try makeFixture(locked: { locked })
        store.add(Computer(name: "Secret Mac", host: "secret.local", tags: ["Private"]))

        let reply = try call(handler, method: "tools/call", params: [
            "name": "list_computers",
            "arguments": [:] as [String: Any],
        ])
        let payload = try toolPayload(reply)
        #expect(payload.isError)
        #expect(!payload.text.contains("Secret Mac"))
        #expect(!payload.text.contains("secret.local"))

        locked = false
        let unlockedReply = try call(handler, method: "tools/call", params: [
            "name": "list_computers",
            "arguments": [:] as [String: Any],
        ])
        let unlocked = try toolPayload(unlockedReply)
        #expect(!unlocked.isError)
        #expect(unlocked.text.contains("Secret Mac"))
    }

    @Test func hostAndOriginChecksAllowOnlyLoopback() {
        #expect(LocalMCPServer.isAllowedLoopbackHost("127.0.0.1:27182"))
        #expect(LocalMCPServer.isAllowedLoopbackHost("localhost:27182"))
        #expect(LocalMCPServer.isAllowedLoopbackHost("[::1]:27182"))
        #expect(LocalMCPServer.isAllowedLoopbackHost("localhost"))
        #expect(!LocalMCPServer.isAllowedLoopbackHost(nil))
        #expect(!LocalMCPServer.isAllowedLoopbackHost("evil.example:27182"))
        #expect(!LocalMCPServer.isAllowedLoopbackHost("127.0.0.1.evil.example"))

        #expect(LocalMCPServer.isAllowedLoopbackOrigin("http://127.0.0.1:3000"))
        #expect(LocalMCPServer.isAllowedLoopbackOrigin("http://localhost:8080"))
        #expect(!LocalMCPServer.isAllowedLoopbackOrigin("https://evil.example"))
    }

    @Test func loopbackHTTPServerServesJSONRPCAndRejectsReboundHost() async throws {
        let (store, handler) = try makeFixture()
        store.add(Computer(name: "Studio", host: "studio.local", tags: ["Work"]))
        let server = LocalMCPServer(handler: handler)
        server.start(port: 0)
        defer { server.stop() }

        let deadline = ContinuousClock.now + .seconds(5)
        while server.listeningPort == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let port = try #require(server.listeningPort)
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))

        // Valid POST /mcp initialize
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_computers","arguments":{}}}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        let body = String(decoding: data, as: UTF8.self)
        #expect(body.contains("Studio"))

        // GET /mcp -> 405 Method Not Allowed
        var getRequest = URLRequest(url: url)
        getRequest.httpMethod = "GET"
        let (_, getResponse) = try await URLSession.shared.data(for: getRequest)
        #expect((getResponse as? HTTPURLResponse)?.statusCode == 405)

        // DNS rebinding attempt with foreign Host header -> 403 Forbidden
        let rawResponse = try await sendRawHTTP(
            port: port,
            request: "POST /mcp HTTP/1.1\r\nHost: evil.example\r\nContent-Length: 2\r\n\r\n{}")
        #expect(rawResponse.hasPrefix("HTTP/1.1 403 Forbidden"))
    }

    private func listening(_ server: LocalMCPServer) async throws -> UInt16 {
        server.start(port: 0)
        let deadline = ContinuousClock.now + .seconds(5)
        while server.listeningPort == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(server.listeningPort)
    }

    /// How a connection that says `text` and then waits comes to an end.
    private func ending(ofConnectionTo port: UInt16, saying text: String?) async throws -> Duration {
        let connection = NWConnection(
            host: .ipv4(.loopback), port: try #require(NWEndpoint.Port(rawValue: port)), using: .tcp)
        defer { connection.cancel() }
        let started = ContinuousClock.now
        await withCheckedContinuation { (ended: CheckedContinuation<Void, Never>) in
            connection.start(queue: DispatchQueue(label: "LocalMCPServerTests.ending"))
            if let text {
                connection.send(content: Data(text.utf8), completion: .idempotent)
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in ended.resume() }
        }
        return ContinuousClock.now - started
    }

    /// A program that connects and says nothing, or not all of it, would
    /// otherwise be waited for until the app quits.
    @Test(arguments: [nil, "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: 40\r\n\r\n{"])
    func aRequestThatDoesNotComeIsNotWaitedFor(saying text: String?) async throws {
        let (_, handler) = try makeFixture()
        let server = LocalMCPServer(handler: handler, patience: 0.15)
        let port = try await listening(server)
        defer { server.stop() }
        let waited = try await ending(ofConnectionTo: port, saying: text)
        #expect(waited > .milliseconds(100))
        #expect(waited < .seconds(5))
    }

    @Test func onlySoManyConnectionsAreHeldAtOnce() async throws {
        let (_, handler) = try makeFixture()
        let server = LocalMCPServer(handler: handler, patience: 30, maximumConnections: 4)
        let port = try await listening(server)
        defer { server.stop() }
        let silent = (0..<4).map { _ in
            NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        }
        defer { silent.forEach { $0.cancel() } }
        for connection in silent {
            connection.start(queue: .global())
            // Something has to be said for the connection to be known to be there.
            connection.send(content: Data("P".utf8), completion: .idempotent)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await ending(ofConnectionTo: port, saying: "P") < .seconds(5))

        // Room is made again when they go.
        silent.forEach { $0.cancel() }
        try await Task.sleep(for: .milliseconds(200))
        let answer = try await sendRawHTTP(
            port: port, request: "GET /mcp HTTP/1.1\r\nHost: localhost\r\n\r\n")
        #expect(answer.hasPrefix("HTTP/1.1 405"))
    }

    private func sendRawHTTP(port: UInt16, request: String) async throws -> String {
        let nwPort = try #require(NWEndpoint.Port(rawValue: port))
        let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "LocalMCPServerTests.raw")
        defer { connection.cancel() }

        final class OneShot: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<String, Error>?

            init(_ continuation: CheckedContinuation<String, Error>) {
                self.continuation = continuation
            }

            func finish(_ result: Result<String, Error>) {
                let pending = lock.withLock { () -> CheckedContinuation<String, Error>? in
                    let current = continuation
                    continuation = nil
                    return current
                }
                pending?.resume(with: result)
            }
        }

        return try await withCheckedThrowingContinuation { continuation in
            let shot = OneShot(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: Data(request.utf8), completion: .contentProcessed { error in
                        if let error {
                            shot.finish(.failure(error))
                            return
                        }
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, receiveError in
                            if let receiveError {
                                shot.finish(.failure(receiveError))
                            } else {
                                shot.finish(.success(String(decoding: data ?? Data(), as: UTF8.self)))
                            }
                        }
                    })
                case .failed(let error):
                    shot.finish(.failure(error))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }
}
