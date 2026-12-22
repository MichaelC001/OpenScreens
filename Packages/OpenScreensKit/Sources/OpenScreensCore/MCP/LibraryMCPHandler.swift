import Foundation

/// Handles Model Context Protocol (JSON-RPC 2.0) requests against the saved
/// library.
///
/// The handler never touches `CredentialStore` or `SSHKeyStore`: passwords and
/// private keys cannot leave through it. Nor can it have the app send one
/// somewhere else: a computer that has a password stays where it is. Every
/// tool call also refuses to run while the app is locked.
@MainActor
public final class LibraryMCPHandler {
    public static let protocolVersion = "2025-03-26"

    private let library: LibraryStore
    private let settings: AppSettings
    private let hasPassword: @MainActor (Computer.ID) -> Bool
    private let isLocked: @MainActor () -> Bool
    private let openLink: @MainActor (AppLink) -> Void
    private let serverVersion: String

    /// - Parameter hasPassword: Whether a password is saved for a computer,
    ///   or may be. That is all the handler is told of passwords.
    public init(
        library: LibraryStore,
        settings: AppSettings,
        hasPassword: @escaping @MainActor (Computer.ID) -> Bool,
        isLocked: @escaping @MainActor () -> Bool = { false },
        openLink: @escaping @MainActor (AppLink) -> Void = { _ in },
        serverVersion: String = AppVersion.current?.description ?? "1.7.0"
    ) {
        self.library = library
        self.settings = settings
        self.hasPassword = hasPassword
        self.isLocked = isLocked
        self.openLink = openLink
        self.serverVersion = serverVersion
    }

    /// Handles one raw JSON-RPC 2.0 message. Returns `nil` for JSON-RPC
    /// notifications (messages without an `id`), which require no reply.
    public func handleMessage(_ data: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encodeJSON(errorResponse(id: NSNull(), code: -32700, message: "Parse error"))
        }
        let id = object["id"]
        guard id.map(Self.isRequestID) ?? true else {
            return encodeJSON(errorResponse(id: NSNull(), code: -32600, message: "Invalid Request"))
        }
        guard (object["jsonrpc"] as? String) == "2.0",
              let method = object["method"] as? String else {
            return encodeJSON(errorResponse(
                id: id ?? NSNull(), code: -32600, message: "Invalid Request"))
        }

        let params = object["params"] as? [String: Any] ?? [:]

        // Notifications carry no `id` and expect no response body.
        if id == nil {
            return nil
        }
        let replyID = id!

        switch method {
        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": Self.protocolVersion,
                "capabilities": [
                    "tools": [:] as [String: Any],
                ],
                "serverInfo": [
                    "name": "OpenScreens",
                    "version": serverVersion,
                ],
            ]
            return encodeJSON(successResponse(id: replyID, result: result))

        case "ping":
            return encodeJSON(successResponse(id: replyID, result: [:] as [String: Any]))

        case "tools/list":
            return encodeJSON(successResponse(id: replyID, result: ["tools": Self.toolDefinitions]))

        case "tools/call":
            guard let name = params["name"] as? String else {
                return encodeJSON(errorResponse(id: replyID, code: -32602, message: "Missing tool name"))
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let result = callTool(name: name, arguments: arguments)
            return encodeJSON(successResponse(id: replyID, result: result))

        default:
            return encodeJSON(errorResponse(
                id: replyID, code: -32601, message: "Method not found: \(method)"))
        }
    }

    /// What a request may call itself: a string, a number or nothing.
    ///
    /// The answer repeats it, and not all that can be read can be written.
    /// A number too large to be one reads as infinity, and writing that ends
    /// the app.
    private static func isRequestID(_ value: Any) -> Bool {
        switch value {
        case is String, is NSNull: true
        case let number as NSNumber: number.doubleValue.isFinite
        default: false
        }
    }

    // MARK: - Tool dispatch

    private func callTool(name: String, arguments: [String: Any]) -> [String: Any] {
        if isLocked() {
            return toolError("OpenScreens is locked. Unlock the app before accessing the library.")
        }
        switch name {
        case "list_computers":
            return listComputers(arguments)
        case "search_computers":
            return searchComputers(arguments)
        case "list_groups":
            return listGroups()
        case "open_session":
            return openSession(arguments)
        case "add_computer":
            return addComputer(arguments)
        case "edit_computer":
            return editComputer(arguments)
        default:
            return toolError("Unknown tool: \(name)")
        }
    }

    private func listComputers(_ args: [String: Any]) -> [String: Any] {
        var matches = library.computers
        if let groupFilter = trimmedString(args["group"]) {
            if let group = resolveGroup(groupFilter) {
                matches = matches.filter { library.group(of: $0)?.id == group.id }
            } else {
                matches = []
            }
        }
        if let tagFilter = trimmedString(args["tag"]) {
            matches = matches.filter { computer in
                computer.tags.contains { $0.caseInsensitiveCompare(tagFilter) == .orderedSame }
            }
        }
        if args["favorites_only"] as? Bool == true {
            matches = matches.filter(\.isFavorite)
        }
        return toolJSON([
            "computers": matches.map(computerDictionary),
            "count": matches.count,
        ])
    }

    private func searchComputers(_ args: [String: Any]) -> [String: Any] {
        guard let query = trimmedString(args["query"]) else {
            return toolError("Provide a non-empty 'query' string.")
        }
        let matches = library.computers.filter { computer in
            let groupName = library.group(of: computer)?.name ?? ""
            return computer.name.localizedCaseInsensitiveContains(query)
                || computer.host.localizedCaseInsensitiveContains(query)
                || (computer.username?.localizedCaseInsensitiveContains(query) ?? false)
                || computer.notes.localizedCaseInsensitiveContains(query)
                || groupName.localizedCaseInsensitiveContains(query)
                || computer.tags.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return toolJSON([
            "query": query,
            "computers": matches.map(computerDictionary),
            "count": matches.count,
        ])
    }

    private func listGroups() -> [String: Any] {
        let groups: [[String: Any]] = library.groups.map { group in
            [
                "id": group.id.uuidString,
                "name": group.name,
                "tags": library.groupTags(for: group.id),
                "computerCount": library.computers(in: group.id).count,
            ]
        }
        return toolJSON([
            "groups": groups,
            "globalTags": library.globalTags,
        ])
    }

    private func openSession(_ args: [String: Any]) -> [String: Any] {
        if let rawID = trimmedString(args["id"]) {
            guard let id = UUID(uuidString: rawID),
                  let computer = library.computer(id) else {
                return toolError("No saved computer with id '\(rawID)'.")
            }
            openLink(.computer(computer.id))
            return toolJSON([
                "opened": true,
                "computer": computerDictionary(computer),
            ])
        }

        if let nameOrHost = trimmedString(args["computer"]) ?? trimmedString(args["name"]) {
            if let exact = library.computers.first(where: {
                $0.displayName.caseInsensitiveCompare(nameOrHost) == .orderedSame
                    || $0.host.caseInsensitiveCompare(nameOrHost) == .orderedSame
            }) {
                openLink(.computer(exact.id))
                return toolJSON([
                    "opened": true,
                    "computer": computerDictionary(exact),
                ])
            }
            return toolError("No saved computer matching '\(nameOrHost)'.")
        }

        if let address = trimmedString(args["address"]) {
            guard let target = ConnectionTarget(text: address) else {
                return toolError("Invalid connection address '\(address)'.")
            }
            // Strip any embedded password if a vnc://user:pass@host link was supplied.
            var sanitized = target
            sanitized.password = nil
            openLink(.target(sanitized))
            return toolJSON([
                "opened": true,
                "address": sanitized.host,
                "port": sanitized.port,
            ])
        }

        return toolError("Specify 'id', 'computer', or 'address'.")
    }

    private func addComputer(_ args: [String: Any]) -> [String: Any] {
        guard let host = trimmedString(args["host"]) else {
            return toolError("'host' is required.")
        }
        let given: (kind: ComputerKind?, remoteProtocol: ScreenSharingProtocol?, port: Int?, tags: [String]?)
        do {
            given = (
                try kind(in: args), try remoteProtocol(in: args), try port(in: args),
                try tags(in: args, "tags"))
        } catch {
            return toolError(error.message)
        }
        // Remote Desktop is Windows' own, where nothing else is said.
        let kind = given.kind ?? (given.remoteProtocol == .rdp ? .windows : .mac)
        if kind.isApple, given.remoteProtocol == .rdp {
            return toolError(Self.macsUseVNC)
        }
        let remoteProtocol = given.remoteProtocol ?? .suggested(for: kind)
        let port = given.port ?? remoteProtocol.defaultPort

        var groupID: UUID?
        if let groupRef = trimmedString(args["group"]) {
            if let existing = resolveGroup(groupRef) {
                groupID = existing.id
            } else {
                let created = library.addGroup(named: groupRef)
                groupID = created.id
            }
        }

        let tags = given.tags ?? []
        let groupOnlyTags = args["group_tags"] as? Bool ?? false
        if groupOnlyTags, let groupID {
            for tag in tags {
                library.addGroupTag(tag, to: groupID)
            }
        }

        let baseSettings = kind.isApple
            ? settings.defaultConnection
            : ConnectionSettings.defaults(for: kind)
        let computer = Computer(
            name: trimmedString(args["name"]) ?? "",
            host: host,
            port: port,
            username: trimmedString(args["username"]),
            kind: kind,
            remoteProtocol: remoteProtocol,
            groupID: groupID,
            isFavorite: args["is_favorite"] as? Bool ?? false,
            tags: tags,
            notes: (args["notes"] as? String) ?? "",
            settings: baseSettings)

        let saved = library.add(computer)
        return toolJSON(["computer": computerDictionary(saved)])
    }

    private func editComputer(_ args: [String: Any]) -> [String: Any] {
        guard let rawID = trimmedString(args["id"]),
              let id = UUID(uuidString: rawID),
              var computer = library.computer(id) else {
            return toolError("Provide a valid saved computer 'id'.")
        }

        // Everything is read before anything is changed, so a request with a
        // mistake in it changes nothing. A client may name every field and
        // give null for the ones it means to leave: null is left alone.
        // Taking something away is asked for with an empty string or list.
        let saved = computer
        let given: (kind: ComputerKind?, remoteProtocol: ScreenSharingProtocol?, port: Int?)
        let tags: (all: [String]?, added: [String], removed: [String])
        do {
            given = (try kind(in: args), try remoteProtocol(in: args), try port(in: args))
            tags = (
                try self.tags(in: args, "tags"),
                try self.tags(in: args, "add_tags") ?? [],
                try self.tags(in: args, "remove_tags") ?? [])
        } catch {
            return toolError(error.message)
        }

        if let name = args["name"] as? String {
            computer.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let host = args["host"] as? String {
            let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return toolError("'host' cannot be empty.") }
            computer.host = trimmed
        }
        if let kind = given.kind {
            computer.kind = kind
        }
        if computer.kind.isApple {
            if given.remoteProtocol == .rdp { return toolError(Self.macsUseVNC) }
            computer.remoteProtocol = .vnc
        } else if let remoteProtocol = given.remoteProtocol {
            computer.remoteProtocol = remoteProtocol
        }
        if let port = given.port {
            computer.port = port
        } else if saved.port == saved.remoteProtocol.defaultPort {
            // The port follows unless it was set to something else, as it
            // does in the app.
            computer.port = computer.remoteProtocol.defaultPort
        }
        guard Self.isReached(computer, as: saved) || !hasPassword(id) else {
            return toolError(
                "OpenScreens keeps a password for this computer, and would send it to wherever the "
                    + "computer is reached. Its host, port and protocol can only be changed in OpenScreens.")
        }
        if let username = args["username"] as? String {
            computer.username = trimmedString(username)
        }
        if let isFavorite = args["is_favorite"] as? Bool {
            computer.isFavorite = isFavorite
        }
        if let notes = args["notes"] as? String {
            computer.notes = notes
        }
        if let group = args["group"] as? String {
            if let groupRef = trimmedString(group) {
                let target = resolveGroup(groupRef) ?? library.addGroup(named: groupRef)
                computer.groupID = target.id
            } else {
                computer.groupID = nil
            }
        }
        if let all = tags.all {
            computer.tags = all
        }
        for tag in tags.added
        where !computer.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            computer.tags.append(tag)
        }
        computer.tags.removeAll { existing in
            tags.removed.contains { $0.caseInsensitiveCompare(existing) == .orderedSame }
        }
        if args["group_tags"] as? Bool == true, let groupID = computer.groupID {
            for tag in tags.added.isEmpty ? computer.tags : tags.added {
                library.addGroupTag(tag, to: groupID)
            }
        }

        library.update(computer)
        guard let updated = library.computer(id) else {
            return toolError("Computer could not be updated.")
        }
        return toolJSON(["computer": computerDictionary(updated)])
    }

    /// Whether a password saved for `saved` would go to the same place, to
    /// be given in the same way, after it was changed to `computer`.
    private static func isReached(_ computer: Computer, as saved: Computer) -> Bool {
        computer.host == saved.host && computer.port == saved.port
            && computer.remoteProtocol == saved.remoteProtocol
    }

    // MARK: - Formatting and parsing

    /// Safe public representation of a computer. Never includes credentials.
    private func computerDictionary(_ computer: Computer) -> [String: Any] {
        var dict: [String: Any] = [
            "id": computer.id.uuidString,
            "name": computer.name,
            "displayName": computer.displayName,
            "host": computer.host,
            "port": computer.port,
            "kind": computer.kind.rawValue,
            "protocol": computer.remoteProtocol.rawValue,
            "isFavorite": computer.isFavorite,
            "tags": computer.tags,
            "notes": computer.notes,
            "usesSSH": computer.ssh.isEnabled,
        ]
        if let username = computer.username {
            dict["username"] = username
        }
        if let group = library.group(of: computer) {
            dict["groupID"] = group.id.uuidString
            dict["groupName"] = group.name
        }
        if let lastConnected = computer.lastConnectedAt {
            dict["lastConnectedAt"] = ISO8601DateFormatter().string(from: lastConnected)
        }
        return dict
    }

    private func resolveGroup(_ reference: String) -> ComputerGroup? {
        if let id = UUID(uuidString: reference), let byID = library.group(id) {
            return byID
        }
        return library.groups.first { $0.name.caseInsensitiveCompare(reference) == .orderedSame }
    }

    private func trimmedString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What is wrong with the arguments of a call, in words for whoever made it.
    private struct ArgumentError: Error {
        var message: String
        init(_ message: String) { self.message = message }
    }

    private static let macsUseVNC = "A Mac shares its screen over VNC. Use 'vnc', or another kind."

    /// An argument that was given: not left out, and not null.
    private func given(_ args: [String: Any], _ name: String) -> Any? {
        args[name].flatMap { $0 is NSNull ? nil : $0 }
    }

    private func kind(in args: [String: Any]) throws(ArgumentError) -> ComputerKind? {
        guard let value = given(args, "kind") else { return nil }
        guard let text = value as? String else { throw ArgumentError("'kind' must be a string.") }
        guard let raw = trimmedString(text) else { return nil }
        guard let kind = parseKind(raw) else {
            throw ArgumentError(
                "Unknown kind '\(raw)'. Use 'mac', 'windows', 'linux', 'raspberryPi' or 'other'.")
        }
        return kind
    }

    private func remoteProtocol(in args: [String: Any]) throws(ArgumentError) -> ScreenSharingProtocol? {
        guard let value = given(args, "protocol") else { return nil }
        guard let text = value as? String else { throw ArgumentError("'protocol' must be a string.") }
        guard let raw = trimmedString(text) else { return nil }
        guard let remoteProtocol = parseProtocol(raw) else {
            throw ArgumentError("Unknown protocol '\(raw)'. Use 'vnc' or 'rdp'.")
        }
        return remoteProtocol
    }

    private func port(in args: [String: Any]) throws(ArgumentError) -> Int? {
        guard let value = given(args, "port") else { return nil }
        guard let port = value as? Int, (1...65535).contains(port) else {
            throw ArgumentError("'port' must be a number between 1 and 65535.")
        }
        return port
    }

    /// The tags under `name`, or `nil` when it was not given. Something that
    /// is not a list of tags is refused: read as an empty one, it would take
    /// away every tag there is.
    private func tags(in args: [String: Any], _ name: String) throws(ArgumentError) -> [String]? {
        guard let value = given(args, name) else { return nil }
        let raw: [String]
        if let list = value as? [String] {
            raw = list
        } else if let text = value as? String {
            raw = Computer.tags(from: text)
        } else {
            throw ArgumentError("'\(name)' must be a list of strings.")
        }
        var seen: Set<String> = []
        var result: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private func parseKind(_ raw: String) -> ComputerKind? {
        switch raw.lowercased() {
        case "mac", "macos": .mac
        case "windows", "win", "pc": .windows
        case "linux": .linux
        case "raspberrypi", "raspberry_pi", "pi": .raspberryPi
        case "other": .other
        default: ComputerKind(rawValue: raw)
        }
    }

    private func parseProtocol(_ raw: String) -> ScreenSharingProtocol? {
        switch raw.lowercased() {
        case "vnc": .vnc
        case "rdp": .rdp
        default: nil
        }
    }

    private func toolJSON(_ payload: [String: Any]) -> [String: Any] {
        let data = (try? JSONSerialization.data(
            withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        let text = String(decoding: data, as: UTF8.self)
        return [
            "content": [
                ["type": "text", "text": text],
            ],
            "isError": false,
        ]
    }

    private func toolError(_ message: String) -> [String: Any] {
        [
            "content": [
                ["type": "text", "text": message],
            ],
            "isError": true,
        ]
    }

    private func successResponse(id: Any, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": code, "message": message],
        ]
    }

    private func encodeJSON(_ object: [String: Any]) -> Data {
        // Asked for what cannot be written, it does not throw: it ends the app.
        guard JSONSerialization.isValidJSONObject(object) else {
            return Data(#"{"error":{"code":-32603,"message":"Internal error"},"id":null,"jsonrpc":"2.0"}"#.utf8)
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    // MARK: - Tool schemas

    private static let toolDefinitions: [[String: Any]] = [
        [
            "name": "list_computers",
            "description": "List saved computers in the OpenScreens library with their groups and tags. Passwords are never returned.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "group": ["type": "string", "description": "Optional group name or UUID to filter by."],
                    "tag": ["type": "string", "description": "Optional tag name to filter by."],
                    "favorites_only": ["type": "boolean", "description": "Return only favorited computers."],
                ],
            ],
        ],
        [
            "name": "search_computers",
            "description": "Search saved computers by name, address, user name, group, tags or notes. Passwords are never returned.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Search text."],
                ],
                "required": ["query"],
            ],
        ],
        [
            "name": "list_groups",
            "description": "List saved groups with their group-scoped tags and computer counts, along with global tags.",
            "inputSchema": [
                "type": "object",
                "properties": [:] as [String: Any],
            ],
        ],
        [
            "name": "open_session",
            "description": "Open a remote session in OpenScreens to a saved computer (by id or name/host) or an address.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "UUID of a saved computer."],
                    "computer": ["type": "string", "description": "Name or host of a saved computer."],
                    "address": ["type": "string", "description": "Host name, IP address, or vnc:///rdp:// link."],
                ],
            ],
        ],
        [
            "name": "add_computer",
            "description": "Add a computer to the OpenScreens library, including group and tags. Passwords are never stored or returned via MCP.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "Display name."],
                    "host": ["type": "string", "description": "Host name or IP address."],
                    "port": ["type": "integer", "description": "TCP port (defaults to 5900 for VNC, 3389 for RDP)."],
                    "username": ["type": "string", "description": "Optional sign-in account name."],
                    "kind": ["type": "string", "enum": ["mac", "windows", "linux", "raspberryPi", "other"], "description": "Defaults to 'mac', or to 'windows' with protocol 'rdp'."],
                    "protocol": ["type": "string", "enum": ["vnc", "rdp"], "description": "Defaults to 'rdp' for Windows and 'vnc' for the rest. A Mac uses 'vnc'."],
                    "group": ["type": "string", "description": "Group name or UUID (created if not found)."],
                    "tags": ["type": "array", "items": ["type": "string"], "description": "Tags to assign."],
                    "group_tags": ["type": "boolean", "description": "Also register assigned tags as group-scoped tags on the group."],
                    "notes": ["type": "string"],
                    "is_favorite": ["type": "boolean"],
                ],
                "required": ["host"],
            ],
        ],
        [
            "name": "edit_computer",
            "description": "Edit an existing computer in the OpenScreens library, including its group and tags. Passwords are never stored or returned via MCP. The host, port and protocol of a computer OpenScreens keeps a password for can only be changed in OpenScreens.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "UUID of the computer to edit."],
                    "name": ["type": "string"],
                    "host": ["type": "string"],
                    "port": ["type": "integer"],
                    "username": ["type": "string", "description": "Account name, or empty string to clear."],
                    "kind": ["type": "string", "enum": ["mac", "windows", "linux", "raspberryPi", "other"]],
                    "protocol": ["type": "string", "enum": ["vnc", "rdp"]],
                    "group": ["type": "string", "description": "Group name or UUID, or empty string to ungroup."],
                    "tags": ["type": "array", "items": ["type": "string"], "description": "Replace the full tag list."],
                    "add_tags": ["type": "array", "items": ["type": "string"], "description": "Add tags without removing existing ones."],
                    "remove_tags": ["type": "array", "items": ["type": "string"], "description": "Remove matching tags."],
                    "group_tags": ["type": "boolean", "description": "Also register added tags as group-scoped tags on the computer's group."],
                    "notes": ["type": "string"],
                    "is_favorite": ["type": "boolean"],
                ],
                "required": ["id"],
            ],
        ],
    ]
}
